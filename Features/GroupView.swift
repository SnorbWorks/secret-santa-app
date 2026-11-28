import SwiftUI

/// What everyone sees in a group: join, your match, your wish list, who's on the list.
/// The organizer also gets the Organizer button.
struct GroupView: View {
    @EnvironmentObject private var sync: CloudSync
    let groupID: String
    @State private var showOrganizer = false
    @State private var editingWishes = false

    var body: some View {
        if let g = sync.group(groupID) {
            content(g)
        } else {
            ZStack {
                AppTheme.christmas.style.background
                Text("This gift exchange is gone. The organizer may have deleted it.")
                    .foregroundStyle(.white).padding()
            }
        }
    }

    private func content(_ g: GiftGroup) -> some View {
        let style = g.theme.style
        let me = g.me(userName: sync.userName)
        return ZStack {
            style.background
            ScrollView {
                VStack(spacing: 16) {
                    header(g)
                    if me == nil {
                        JoinCard(group: g)
                    } else {
                        MatchCard(group: g)
                        if let me {
                            Card(theme: g.theme) {
                                HStack {
                                    Text("Your wish list").font(.headline)
                                    Spacer()
                                    Button(me.wishes.isEmpty ? "Add ideas" : "Edit") { editingWishes = true }
                                        .foregroundStyle(style.secondAccent)
                                }
                                if me.wishes.isEmpty {
                                    Text("Add a few gift ideas so your Secret Santa knows what you'd like.")
                                        .foregroundStyle(.white.opacity(0.75))
                                } else {
                                    WishListDisplay(wishes: me.wishes, theme: g.theme)
                                }
                            }
                        }
                    }
                    MessagesCard(group: g, me: me)
                    PeopleCard(group: g)
                }
                .padding()
                .foregroundStyle(style.text)
            }
            .refreshable { await sync.fetchNow() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if g.isOrganizer {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showOrganizer = true } label: { Label("Organizer", systemImage: "slider.horizontal.3") }
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .sheet(isPresented: $showOrganizer) { OrganizerView(groupID: groupID) }
        .onAppear {
            if CloudSync.demo {
                showOrganizer = ["organizer", "invite"].contains(CloudSync.demoScreen)
                editingWishes = CloudSync.demoScreen == "wishlist"
            }
        }
        .sheet(isPresented: $editingWishes) {
            if let me { WishListEditor(group: g, person: me) }
        }
    }

    private func header(_ g: GiftGroup) -> some View {
        VStack(spacing: 6) {
            Image(systemName: g.theme.style.symbol)
                .font(.system(size: 44))
                .foregroundStyle(g.theme.style.secondAccent)
            Text(g.title)
                .font(g.theme.style.titleFont)
                .multilineTextAlignment(.center)
            HStack(spacing: 14) {
                if let d = g.exchangeDate {
                    Label(d.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                }
                if !g.budget.isEmpty { Label(g.budget, systemImage: "gift") }
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.8))
        }
        .padding(.top, 8)
    }
}

/// "I'm new here" / "I'm already on the list".
private struct JoinCard: View {
    @EnvironmentObject private var sync: CloudSync
    let group: GiftGroup
    @State private var mode = 0
    @State private var name = ""
    @State private var problem: String?

    var unclaimed: [Person] { group.people.filter { $0.claimedBy == nil } }

    var body: some View {
        Card(theme: group.theme) {
            Text("Join the list").font(.headline)
            if !group.listOpen && unclaimed.isEmpty {
                Text("The list is closed. Ask the organizer to open it if you'd like to join.")
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                Picker("", selection: $mode) {
                    Text("I'm new here").tag(0)
                    Text("I'm already on the list").tag(1)
                }
                .pickerStyle(.segmented)

                if mode == 0 {
                    if group.listOpen {
                        TextField("", text: $name, prompt: Text("Your name (e.g. Max and Lindsay)")
                            .foregroundStyle(.white.opacity(0.5)))
                            .textContentType(.name)
                            .padding(12)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        Button("Add my name") {
                            do { try sync.addMe(name: name, in: group); problem = nil }
                            catch { problem = error.localizedDescription }
                        }
                        .buttonStyle(ThemedButtonStyle(color: group.theme.style.accent))
                    } else {
                        Text("The list is closed to new names.").foregroundStyle(.white.opacity(0.8))
                    }
                } else if unclaimed.isEmpty {
                    Text("Everyone on the list has already joined. If your name is missing, tap \"I'm new here\".")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    Text("Tap your name:").foregroundStyle(.white.opacity(0.8))
                    ForEach(unclaimed) { p in
                        Button(p.name) {
                            do { try sync.claim(p, in: group); problem = nil }
                            catch { problem = error.localizedDescription }
                        }
                        .buttonStyle(ThemedButtonStyle(color: .white.opacity(0.18)))
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(group.theme.style.secondAccent) }
        }
    }
}

/// The reveal.
private struct MatchCard: View {
    @EnvironmentObject private var sync: CloudSync
    let group: GiftGroup

    var body: some View {
        Card(theme: group.theme) {
            switch sync.myMatch(in: group) {
            case .notDrawn, .notOnList:
                Text("You're on the list ✅").font(.headline)
                Text(group.listOpen
                     ? "Names get drawn after the organizer closes the list. You'll get a notification."
                     : "The list is closed. Names will be drawn soon, and you'll get a notification.")
                    .foregroundStyle(.white.opacity(0.8))
            case .buyingFor(let them):
                Text("You're buying for").font(.headline).foregroundStyle(.white.opacity(0.8))
                Text(them.name)
                    .font(.system(size: 36, weight: .heavy, design: .serif))
                    .foregroundStyle(group.theme.style.secondAccent)
                if !group.budget.isEmpty || group.exchangeDate != nil {
                    Text([group.budget.isEmpty ? nil : "Budget \(group.budget)",
                          group.exchangeDate.map { "Exchange \($0.formatted(date: .long, time: .omitted))" }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
                Divider().overlay(.white.opacity(0.3))
                if them.wishes.isEmpty {
                    Text("\(them.name) hasn't added gift ideas yet. You'll get a notification when they do.")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    Text("Their gift ideas").font(.headline)
                    WishListDisplay(wishes: them.wishes, theme: group.theme)
                }
            case .cantOpen:
                Text("Names are drawn").font(.headline)
                Text("This phone can't open your match. Make sure you're signed in with the same Apple Account "
                     + "you joined with, and that iCloud Keychain is on.")
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

private struct PeopleCard: View {
    @EnvironmentObject private var sync: CloudSync
    let group: GiftGroup

    var body: some View {
        Card(theme: group.theme) {
            Text("On the list (\(group.people.count))").font(.headline)
            if group.people.isEmpty {
                Text("Nobody yet.").foregroundStyle(.white.opacity(0.7))
            }
            ForEach(sections, id: \.0) { title, people in
                if let title { Text(title).font(.subheadline.bold()).foregroundStyle(.white.opacity(0.7)) }
                ForEach(people) { p in
                    HStack {
                        Text(p.name)
                        if p.claimedBy == sync.userName { Text("(you)").foregroundStyle(.white.opacity(0.6)) }
                        Spacer()
                        if !p.hasJoined {
                            Text("not joined yet").font(.caption).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
            }
        }
    }

    /// Grouped by family once there are families.
    private var sections: [(String?, [Person])] {
        guard !group.families.isEmpty else { return [(nil, group.people)] }
        var out: [(String?, [Person])] = group.families.compactMap { f in
            let ps = group.people.filter { $0.familyID == f.id }
            return ps.isEmpty ? nil : (f.name, ps)
        }
        let loose = group.people.filter { group.family($0.familyID) == nil }
        if !loose.isEmpty { out.append(("No family yet", loose)) }
        return out
    }
}

struct WishListDisplay: View {
    let wishes: [WishItem]
    let theme: AppTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(wishes) { w in
                if let url = w.url {
                    Link(destination: url) {
                        Label(w.text.isEmpty ? (url.host ?? "Link") : w.text, systemImage: "link")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color(red: 0.12, green: 0.5, blue: 0.3),
                                        in: RoundedRectangle(cornerRadius: 10))
                    }
                    .foregroundStyle(.white)
                } else {
                    Label(w.text, systemImage: "gift")
                }
            }
        }
    }
}

/// Messages from the organizer meant for this person (or everyone).
private struct MessagesCard: View {
    let group: GiftGroup
    let me: Person?

    var mine: [GroupMessage] {
        group.messages.filter { group.isOrganizer || $0.isFor(me?.id) }.prefix(10).map { $0 }
    }

    var body: some View {
        if !mine.isEmpty {
            Card(theme: group.theme) {
                Text("From the organizer").font(.headline)
                ForEach(mine) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.text)
                        Text(m.sentAt.formatted(date: .abbreviated, time: .shortened)
                             + (group.isOrganizer && !m.to.isEmpty
                                ? " · to " + m.to.compactMap { group.person($0)?.name }.joined(separator: ", ")
                                : ""))
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
    }
}
