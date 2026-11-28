import SwiftUI

/// Organizer controls: page title, theme, date, budget, invites, the list,
/// families and the draw.
struct OrganizerView: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    let groupID: String
    @State private var newFamily = ""
    @State private var newName = ""
    @State private var drawMessage: String?
    @State private var confirmDraw = false
    @State private var confirmRedo = false
    @State private var confirmNextYear = false
    @State private var confirmDelete = false
    @State private var inviting = false
    @State private var customCode = ""
    @State private var codeMessage: String?
    @State private var codeBusy = false
    @State private var composing = false
    @State private var openedWith: GiftGroup?

    var body: some View {
        NavigationStack {
            if let g = sync.group(groupID) {
                form(g)
                    .navigationTitle("Organizer")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                    .sheet(isPresented: $inviting) { InviteView(group: g) }
                    .sheet(isPresented: $composing) { ComposeMessageView(group: g) }
                    .onAppear {
                        if openedWith == nil { openedWith = g }
                        if CloudSync.demo && CloudSync.demoScreen == "invite" {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { inviting = true }
                        }
                    }
                    .onDisappear {
                        if let old = openedWith, let now = sync.group(groupID) { sync.announceChanges(from: old, to: now) }
                    }
            } else {
                Text("This gift exchange is gone.")
            }
        }
    }

    private func setting<T>(_ g: GiftGroup, _ key: WritableKeyPath<GiftGroup, T>) -> Binding<T> {
        Binding(get: { sync.group(groupID)?[keyPath: key] ?? g[keyPath: key] },
                set: { v in
                    guard let now = sync.group(groupID) else { return }
                    sync.updateSettings(now) { $0[keyPath: key] = v }
                })
    }

    @ViewBuilder
    private func form(_ g: GiftGroup) -> some View {
        Form {
            Section("Page") {
                TextField("Title", text: setting(g, \.title))
                Picker("Theme", selection: setting(g, \.theme)) {
                    ForEach(AppTheme.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Exchange date", isOn: Binding(
                    get: { g.exchangeDate != nil },
                    set: { on in sync.updateSettings(g) { $0.exchangeDate = on ? defaultDate : nil } }))
                if g.exchangeDate != nil {
                    DatePicker("Date", selection: Binding(get: { g.exchangeDate ?? defaultDate },
                                                          set: { d in sync.updateSettings(g) { $0.exchangeDate = d } }),
                               displayedComponents: .date)
                }
                TextField("Budget (e.g. $50)", text: setting(g, \.budget))
            }

            Section {
                Button { inviting = true } label: { Label("Invite people", systemImage: "message") }
                Button { composing = true } label: { Label("Send a notification", systemImage: "bell.badge") }
                    .disabled(sync.everyoneElse(in: g).isEmpty)
                Toggle("List is open", isOn: setting(g, \.listOpen))
                    .disabled(g.drawn)
            } header: {
                Text("Invites and the list")
            } footer: {
                Text(g.listOpen
                     ? "People can add their names. Close the list when everyone's in, then draw."
                     : "Nobody new can add a name. Open it again if someone's missing.")
            }

            Section {
                if let code = g.joinCode {
                    LabeledContent("Code", value: JoinCode.display(code))
                        .font(.body.monospaced())
                } else {
                    Text("Off. People can still join with the link.").foregroundStyle(.secondary)
                }
                Button(g.joinCode == nil ? "Make a code" : "New random code") {
                    codeTask { try await sync.setJoinCode(custom: nil, for: g) }
                }
                HStack {
                    TextField("Or type your own (e.g. DUCKETT2026)", text: $customCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button("Use") {
                        let c = customCode
                        codeTask { try await sync.setJoinCode(custom: c, for: g); customCode = "" }
                    }
                    .disabled(JoinCode.normalize(customCode).count < JoinCode.minLength)
                }
                if g.joinCode != nil {
                    Button("Turn off the code", role: .destructive) {
                        codeTask { await sync.turnOffJoinCode(for: g) }
                    }
                }
                if codeBusy { ProgressView() }
                if let codeMessage { Text(codeMessage).foregroundStyle(.secondary) }
            } header: {
                Text("Join code")
            } footer: {
                Text("People type this in the app instead of tapping the link. A code you make up yourself "
                     + "is easier to guess, so turn it off once everyone has joined.")
            }

            Section {
                ForEach(g.people) { p in PersonRow(group: g, person: p) }
                    .onDelete { idx in
                        guard !g.drawn else { return }
                        for i in idx { sync.removePerson(g.people[i], in: g) }
                    }
                HStack {
                    TextField("Add a name", text: $newName)
                    Button("Add") { sync.addNames([newName], in: g); newName = "" }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("People (\(g.people.count))")
            } footer: {
                Text("Names you add here show up under \"I'm already on the list\" for that person to tap. "
                     + "Everyone has to open the invite on their phone before the draw.")
            }

            Section {
                ForEach(g.families) { f in
                    HStack {
                        TextField("Family name", text: Binding(get: { f.name },
                                                               set: { sync.renameFamily(f, to: $0, in: g) }))
                        Spacer()
                        Text("\(g.people.filter { $0.familyID == f.id }.count)").foregroundStyle(.secondary)
                    }
                }
                .onDelete { idx in for i in idx { sync.deleteFamily(g.families[i], in: g) } }
                HStack {
                    TextField("New family (e.g. The Ducketts)", text: $newFamily)
                    Button("Add") { sync.addFamily(newFamily, in: g); newFamily = "" }
                        .disabled(newFamily.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if g.families.count >= 2 {
                    Toggle("Keep families apart", isOn: setting(g, \.separateFamilies))
                }
            } header: {
                Text("Families (optional)")
            } footer: {
                Text(g.families.count >= 2
                     ? (g.separateFamilies
                        ? "Nobody draws someone from their own family."
                        : "Anyone can draw anyone, family or not (never themselves).")
                     : "One group of people works fine. Add two or more families if people "
                       + "shouldn't draw someone from their own family.")
            }

            Section {
                if g.round > 1 {
                    Toggle("Avoid last year's matches", isOn: setting(g, \.avoidLastYear))
                }
                if g.drawn {
                    Label("Names are drawn", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    Button("Redo the draw") { confirmRedo = true }
                    Button("Start next year") { confirmNextYear = true }
                } else {
                    Button("Draw names") { confirmDraw = true }
                        .disabled(g.listOpen)
                }
                if let drawMessage { Text(drawMessage).foregroundStyle(.secondary) }
            } header: {
                Text("The draw")
            } footer: {
                Text(g.drawn
                     ? "Each person's match is locked to their own phone. Not even this phone can read them."
                     : (g.listOpen ? "Close the list first." : "Your phone draws the names and sends each person their match."))
            }

            Section {
                Button("Delete this gift exchange", role: .destructive) { confirmDelete = true }
            }
        }
        .confirmationDialog("Draw names now?", isPresented: $confirmDraw, titleVisibility: .visible) {
            Button("Draw names") {
                do { drawMessage = try sync.runDraw(g) ?? "Done! Everyone gets a notification." }
                catch { drawMessage = error.localizedDescription }
            }
        } message: { Text("Everyone gets a notification to see who they're buying for.") }
        .confirmationDialog("Redo the draw?", isPresented: $confirmRedo, titleVisibility: .visible) {
            Button("Clear the draw", role: .destructive) { sync.clearDraw(g); drawMessage = nil }
        } message: { Text("Everyone's current match goes away. You can change the list and draw again.") }
        .confirmationDialog("Start next year?", isPresented: $confirmNextYear, titleVisibility: .visible) {
            Button("Start next year") { sync.startNextYear(g); drawMessage = nil }
        } message: { Text("Keeps the people and wish lists, clears this year's draw and opens the list.") }
        .confirmationDialog("Delete this gift exchange?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete for everyone", role: .destructive) { sync.deleteGroup(g); dismiss() }
        } message: { Text("It's removed from everyone's phone. This can't be undone.") }
    }

    private func codeTask(_ work: @escaping () async throws -> Void) {
        codeBusy = true
        codeMessage = nil
        Task {
            do { try await work() } catch { codeMessage = error.localizedDescription }
            codeBusy = false
        }
    }

    private var defaultDate: Date {
        let cal = Calendar.current
        let year = cal.component(.year, from: .now)
        return cal.date(from: DateComponents(year: year, month: 12, day: 24)) ?? .now
    }
}

private struct PersonRow: View {
    @EnvironmentObject private var sync: CloudSync
    let group: GiftGroup
    let person: Person

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(person.name)
                Spacer()
                Text(person.hasJoined ? "joined" : "not joined yet")
                    .font(.caption)
                    .foregroundStyle(person.hasJoined ? .green : .orange)
            }
            if !group.families.isEmpty {
                Picker("Family", selection: Binding(get: { person.familyID ?? "" },
                                                    set: { sync.setFamily($0.isEmpty ? nil : $0, for: person, in: group) })) {
                    Text("None").tag("")
                    ForEach(group.families) { Text($0.name).tag($0.id) }
                }
                .font(.subheadline)
            }
        }
    }
}

/// Organizer: a notification to everyone or to picked people. It also shows
/// in the app under "From the organizer".
struct ComposeMessageView: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    let group: GiftGroup
    @State private var text = ""
    @State private var everyone = true
    @State private var picked: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section("Message") {
                    TextField("e.g. Reminder: the exchange is at Grandma's at 6!", text: $text, axis: .vertical)
                        .lineLimit(3...8)
                }
                Section("Send to") {
                    Toggle("Everyone", isOn: $everyone)
                    if !everyone {
                        ForEach(group.people.filter { sync.everyoneElse(in: group).contains($0.id) }) { p in
                            Button {
                                if picked.contains(p.id) { picked.remove(p.id) } else { picked.insert(p.id) }
                            } label: {
                                HStack {
                                    Text(p.name).foregroundStyle(.primary)
                                    Spacer()
                                    if picked.contains(p.id) { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Send a notification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        sync.sendMessage(text, to: everyone ? [] : Array(picked), in: group)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!everyone && picked.isEmpty))
                }
            }
        }
    }
}
