import Contacts
import ContactsUI
import MessageUI
import SwiftUI

/// Pick people from Contacts, add their names to the list, and send one
/// group text with the invite link.
struct InviteView: View {
    @EnvironmentObject private var sync: CloudSync
    @Environment(\.dismiss) private var dismiss
    let group: GiftGroup

    @State private var url: URL?
    @State private var loading = true
    @State private var problem: String?
    @State private var picked: [PickedContact] = []
    @State private var addNames = true

    struct PickedContact: Identifiable, Hashable {
        var id: String
        var name: String
        var phone: String
    }

    var body: some View {
        NavigationStack {
            Form {
                if loading {
                    HStack { ProgressView(); Text("Making the invite link…") }
                } else if let problem {
                    Text(problem).foregroundStyle(.red)
                    Button("Try again") { Task { await load() } }
                } else if let url {
                    if let code {
                        Section {
                            Text(JoinCode.display(code))
                                .font(.title.monospaced().bold())
                                .frame(maxWidth: .infinity)
                        } header: {
                            Text("Join code")
                        } footer: {
                            Text("It goes in the text. Change it or turn it off under Organizer.")
                        }
                    }
                    Section {
                        Button { pickContacts() } label: { Label("Pick from Contacts", systemImage: "person.crop.circle.badge.plus") }
                        ForEach(picked) { c in
                            VStack(alignment: .leading) {
                                Text(c.name)
                                Text(c.phone).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { picked.remove(atOffsets: $0) }
                        if !picked.isEmpty {
                            Toggle("Add their names to the list", isOn: $addNames)
                        }
                    } footer: {
                        Text("The app only sees the people you pick, not your whole address book.")
                    }

                    Section {
                        Button {
                            send(url)
                        } label: {
                            Label(picked.isEmpty ? "Send a text" : "Text \(picked.count) \(picked.count == 1 ? "person" : "people")",
                                  systemImage: "message.fill")
                        }
                        ShareLink(item: url, message: Text(message(url))) {
                            Label("Share another way", systemImage: "square.and.arrow.up")
                        }
                        Button { UIPasteboard.general.url = url } label: {
                            Label("Copy the link", systemImage: "doc.on.doc")
                        }
                    } footer: {
                        Text("Anyone with this link can join the list, so only send it to the people you're inviting. "
                             + "They'll need an iPhone with the Secret Santa app.")
                    }
                }
            }
            .navigationTitle("Invite people")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        problem = nil
        do {
            url = try await sync.inviteURL(for: group)
            if sync.group(group.id)?.joinCode == nil { try? await sync.setJoinCode(custom: nil, for: group) }
        } catch { problem = "Couldn't make the invite link. Check that you're online and signed in to iCloud. (\(error.localizedDescription))" }
        loading = false
    }

    private var code: String? { sync.group(group.id)?.joinCode }

    private func message(_ url: URL) -> String {
        var s = "You're invited to \(group.title)! 🎁 Get the Secret Santa app on your iPhone"
        if let code { s += ", open it and enter your join code: \(JoinCode.display(code)). Or tap" }
        else { s += ", then tap" }
        return s + " this link to join and add your wish list: \(url.absoluteString)"
    }

    private func pickContacts() {
        let picker = CNContactPickerViewController()
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        let delegate = ContactPickerDelegate { contacts in
            let new = contacts.compactMap { c -> PickedContact? in
                let numbers = c.phoneNumbers
                let mobile = numbers.first { $0.label == CNLabelPhoneNumberMobile || $0.label == CNLabelPhoneNumberiPhone }
                guard let phone = (mobile ?? numbers.first)?.value.stringValue else { return nil }
                let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                return PickedContact(id: c.identifier, name: name.isEmpty ? phone : name, phone: phone)
            }
            for c in new where !picked.contains(where: { $0.id == c.id }) { picked.append(c) }
        }
        picker.delegate = delegate
        Presenter.retain(delegate, with: picker)
        Presenter.present(picker)
    }

    private func send(_ url: URL) {
        if addNames && !picked.isEmpty, let g = sync.group(group.id) {
            sync.addNames(picked.map(\.name), in: g)
        }
        guard MFMessageComposeViewController.canSendText() else {
            UIPasteboard.general.string = message(url)
            problem = nil
            Presenter.alert("This device can't send texts. The invite is copied, so you can paste it anywhere.")
            return
        }
        let vc = MFMessageComposeViewController()
        vc.recipients = picked.map(\.phone)
        vc.body = message(url)
        let delegate = MessageDelegate()
        vc.messageComposeDelegate = delegate
        Presenter.retain(delegate, with: vc)
        Presenter.present(vc)
    }
}

// MARK: - UIKit bits

private final class ContactPickerDelegate: NSObject, CNContactPickerDelegate {
    let done: ([CNContact]) -> Void
    init(done: @escaping ([CNContact]) -> Void) { self.done = done }
    func contactPicker(_ picker: CNContactPickerViewController, didSelect contacts: [CNContact]) { done(contacts) }
}

private final class MessageDelegate: NSObject, MFMessageComposeViewControllerDelegate {
    func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                      didFinishWith result: MessageComposeResult) {
        controller.dismiss(animated: true)
    }
}

/// Presents UIKit screens over whatever SwiftUI is showing (SwiftUI sheets
/// and the Contacts picker don't mix well).
enum Presenter {
    private static var retained: [ObjectIdentifier: AnyObject] = [:]

    static func retain(_ object: AnyObject, with vc: UIViewController) {
        retained[ObjectIdentifier(vc)] = object
    }

    static func present(_ vc: UIViewController) {
        guard let top = topController() else { return }
        top.present(vc, animated: true)
    }

    static func alert(_ text: String) {
        let a = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a)
    }

    private static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
