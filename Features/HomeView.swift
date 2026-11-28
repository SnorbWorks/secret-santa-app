import CloudKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var sync: CloudSync
    @State private var path: [String] = CloudSync.demo && CloudSync.demoScreen != "home"
        ? ["group-demo-1|" + CKCurrentUserDefaultName] : []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch sync.accountStatus {
                case .available, .couldNotDetermine:
                    HomeView()
                default:
                    ICloudNeeded()
                }
            }
            .navigationDestination(for: String.self) { GroupView(groupID: $0) }
        }
        .tint(AppTheme.christmas.style.secondAccent)
        .preferredColorScheme(.dark)
        .alert("Something went wrong", isPresented: Binding(get: { sync.lastError != nil },
                                                             set: { if !$0 { sync.lastError = nil } })) {
            Button("OK") { sync.lastError = nil }
        } message: {
            Text(sync.lastError ?? "")
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var sync: CloudSync
    @State private var creating = false
    @State private var settings = false
    private let theme = AppTheme.christmas

    var body: some View {
        ZStack {
            theme.style.background
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "gift.fill")
                        .font(.system(size: 60))
                        .foregroundStyle(theme.style.secondAccent)
                        .padding(.top, 24)
                    Text("Secret Santa")
                        .font(theme.style.titleFont)
                        .foregroundStyle(.white)

                    if sync.groups.isEmpty { JoinByCodeCard(theme: theme) }

                    ForEach(sync.groups) { g in
                        NavigationLink(value: g.id) { GroupRow(group: g) }
                    }

                    Button { creating = true } label: {
                        Label("Start a new gift exchange", systemImage: "plus")
                    }
                    .buttonStyle(ThemedButtonStyle(color: theme.style.accent))

                    if !sync.groups.isEmpty { JoinByCodeCard(theme: theme) }
                }
                .padding()
                .foregroundStyle(.white)
            }
            .refreshable { await sync.fetchNow() }
        }
        .sheet(isPresented: $creating) { CreateGroupSheet() }
        .sheet(isPresented: $settings) { NotificationSettingsView() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Label("Notifications", systemImage: "bell") }
            }
        }
        .onAppear { if !CloudSync.demo { Notifier.askPermission() } }
    }
}

private struct GroupRow: View {
    @EnvironmentObject private var sync: CloudSync
    let group: GiftGroup

    var body: some View {
        Card(theme: group.theme) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.title).font(.headline)
                    Text(status).font(.subheadline).foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                if group.isOrganizer {
                    Text("Organizer")
                        .font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(group.theme.style.secondAccent.opacity(0.3), in: Capsule())
                }
                Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.5))
            }
        }
        .foregroundStyle(.white)
    }

    private var status: String {
        if group.drawn { return "Names are drawn" }
        let n = group.people.count
        return "\(n) \(n == 1 ? "name" : "names") · " + (group.listOpen ? "list open" : "list closed")
    }
}

struct CreateGroupSheet: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    @State private var title = "Our Family Secret Santa"
    @State private var myName = ""
    @State private var takingPart = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Name of the gift exchange") {
                    TextField("Our Family Secret Santa", text: $title)
                }
                Section {
                    Toggle("I'm taking part too", isOn: $takingPart)
                    if takingPart {
                        TextField("Your name (e.g. Max and Lindsay)", text: $myName)
                            .textContentType(.name)
                    }
                } footer: {
                    Text("You'll be the organizer: you invite people, close the list and draw the names. "
                         + "Your phone locks each match so only the person who drew it can see it, even you.")
                }
            }
            .navigationTitle("New gift exchange")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        sync.createGroup(title: title, myName: takingPart ? myName : nil)
                        dismiss()
                    }
                    .disabled(takingPart && myName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct ICloudNeeded: View {
    var body: some View {
        ZStack {
            AppTheme.christmas.style.background
            Card(theme: .christmas) {
                Text("Sign in to iCloud").font(.title2.bold())
                Text("Secret Santa keeps your gift exchanges in iCloud so everyone's phones stay in step. "
                     + "Open Settings, tap your name at the top, and sign in with your Apple Account. "
                     + "Make sure iCloud Drive is on.")
                    .foregroundStyle(.white.opacity(0.85))
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(ThemedButtonStyle(color: AppTheme.christmas.style.accent))
            }
            .foregroundStyle(.white)
            .padding()
        }
    }
}

/// "Joining a gift list?" Type the code from the invite text, or tap the
/// suggestion iOS shows above the keyboard when the text just arrived.
struct JoinByCodeCard: View {
    @EnvironmentObject private var sync: CloudSync
    let theme: AppTheme
    @State private var code = ""
    @State private var working = false
    @State private var message: String?
    @FocusState private var focused: Bool

    var body: some View {
        Card(theme: theme) {
            Text("Joining a gift list?").font(.headline)
            Text("Enter the code from your invite text. Or tap the link in the text again.")
                .foregroundStyle(.white.opacity(0.8))
            HStack {
                TextField("", text: $code, prompt: Text("Code").foregroundStyle(.white.opacity(0.5)))
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.title3.monospaced())
                    .focused($focused)
                    .submitLabel(.join)
                    .onSubmit(join)
                    .padding(12)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                Button(action: join) {
                    if working { ProgressView().tint(.white) } else { Text("Join") }
                }
                .frame(width: 80)
                .buttonStyle(ThemedButtonStyle(color: theme.style.accent))
                .disabled(working || JoinCode.normalize(code).isEmpty)
            }
            if let message { Text(message).foregroundStyle(theme.style.secondAccent) }
        }
    }

    private func join() {
        focused = false
        working = true
        message = nil
        Task {
            do {
                let title = try await sync.join(code: code)
                message = "You're in! Open \(title) above to add your name."
                code = ""
            } catch {
                message = error.localizedDescription
            }
            working = false
        }
    }
}

/// Per-phone notification switches. All on unless the person turns them off.
struct NotificationSettingsView: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    @State private var prefs: [NoticeKind: Bool] = [:]
    @State private var systemOn = true

    var body: some View {
        NavigationStack {
            Form {
                if !systemOn {
                    Section {
                        Text("Notifications are off for Secret Santa in iOS Settings, so none of these will show.")
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }
                Section {
                    ForEach(NoticeKind.allCases) { k in
                        Toggle(isOn: Binding(get: { prefs[k] ?? true }, set: { prefs[k] = $0; NoticePrefs.set(k, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.label)
                                Text(k.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("These are for this phone only.")
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                for k in NoticeKind.allCases { prefs[k] = NoticePrefs.isOn(k) }
                systemOn = await Notifier.systemAllowed()
            }
            .onDisappear { Task { await sync.syncNoticeSubscriptions() } }
        }
    }
}
