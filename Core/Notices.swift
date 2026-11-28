import CloudKit
import Foundation
import UIKit
import UserNotifications

/// Push notifications, delivered by iCloud even when the app is closed.
///
/// A notice is a small record in the app's iCloud **public** database with an
/// `audience` list of keys. Each phone saves query subscriptions for the keys
/// it cares about, and iCloud pushes a visible notification whenever a notice
/// for one of them is created:
///
/// - `p:<person id>`  updates and messages from the organizer to that person
/// - `w:<person id>`  that person added gift ideas. Only the phone that drew
///                     them subscribes, so it stays secret who that is.
/// - `o:<group zone>` someone joined (the organizer's phone)
///
/// Keys are random ids, so nobody can look up notices that aren't theirs.
enum NoticeKind: String, CaseIterable, Identifiable {
    case update, message, wish, join
    var id: String { rawValue }

    var label: String {
        switch self {
        case .update: return "Updates from the organizer"
        case .message: return "Messages from the organizer"
        case .wish: return "Your person's gift ideas"
        case .join: return "When people join (organizers)"
        }
    }

    var detail: String {
        switch self {
        case .update: return "Names drawn, date or budget changed, the list opening or closing."
        case .message: return "Notes the organizer sends to everyone or to you."
        case .wish: return "When the person you're buying for adds gift ideas."
        case .join: return "When someone joins a list you organize."
        }
    }
}

/// This phone's choices. Everything is on until the person turns it off.
enum NoticePrefs {
    static func isOn(_ k: NoticeKind) -> Bool {
        UserDefaults.standard.object(forKey: "notice." + k.rawValue) as? Bool ?? true
    }
    static func set(_ k: NoticeKind, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "notice." + k.rawValue)
    }
}

/// A message from the organizer, kept in the group so it also shows in the app.
struct GroupMessage: Identifiable, Equatable {
    var id: String
    var text: String
    /// Person ids. Empty means everyone.
    var to: [String]
    var sentAt: Date

    func isFor(_ personID: String?) -> Bool {
        to.isEmpty || (personID.map { to.contains($0) } ?? false)
    }
}

enum Notices {
    static let recordType = "Notice"
    static let subscriptionPrefix = "notice-"
}

extension CloudSync {
    // MARK: Sending

    /// Write one notice to the public database. Failures only get logged:
    /// a missed notification shouldn't block the change itself.
    func postNotice(_ kind: NoticeKind, title: String, body: String, audience: [String]) {
        guard !audience.isEmpty else { return }
        let rec = CKRecord(recordType: Notices.recordType)
        rec["kind"] = kind.rawValue
        rec["audience"] = audience
        rec["title"] = title
        rec["body"] = body
        Task {
            do { _ = try await container.publicCloudDatabase.save(rec) }
            catch { log.error("notice: \(error.localizedDescription)") }
        }
    }

    /// Everyone in the group except this phone's own person.
    func everyoneElse(in g: GiftGroup) -> [String] {
        let me = g.me(userName: userName)?.id
        return g.people.map(\.id).filter { $0 != me }
    }

    /// Organizer: tell people about a change.
    func announce(_ g: GiftGroup, _ body: String, to people: [String]? = nil) {
        postNotice(.update, title: g.title, body: body, audience: (people ?? everyoneElse(in: g)).map { "p:" + $0 })
    }

    /// Organizer: after editing settings, one notice that sums up what changed.
    func announceChanges(from old: GiftGroup, to new: GiftGroup) {
        guard new.isOrganizer else { return }
        var parts: [String] = []
        if old.title != new.title { parts.append("It's now called \(new.title).") }
        if old.exchangeDate != new.exchangeDate {
            parts.append(new.exchangeDate.map { "The exchange is on \($0.formatted(date: .long, time: .omitted))." }
                         ?? "The exchange date was removed.")
        }
        if old.budget != new.budget {
            parts.append(new.budget.isEmpty ? "There's no set budget now." : "The budget is \(new.budget).")
        }
        if old.listOpen != new.listOpen, !new.drawn {
            parts.append(new.listOpen ? "The list is open again." : "The list is closed. Names will be drawn soon.")
        }
        if !parts.isEmpty { announce(new, parts.joined(separator: " ")) }
    }

    /// Organizer: a message to everyone (`to` empty) or to picked people.
    func sendMessage(_ text: String, to: [String], in g: GiftGroup) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard g.isOrganizer, !t.isEmpty else { return }
        edit(CKRecord.ID(recordName: "message-" + UUID().uuidString, zoneID: g.zoneID), type: Rec.message) {
            $0["text"] = t
            $0["to"] = to
            $0["sentAt"] = Date()
        }
        let people = to.isEmpty ? everyoneElse(in: g) : to
        postNotice(.message, title: "Message: \(g.title)", body: t, audience: people.map { "p:" + $0 })
    }

    // MARK: Receiving: this phone's subscriptions

    /// The subscriptions this phone should have right now, by id.
    private func wantedSubscriptions() -> [String: NSPredicate] {
        var out: [String: NSPredicate] = [:]
        func add(_ key: String, kind: NoticeKind) {
            guard NoticePrefs.isOn(kind) else { return }
            let id = Notices.subscriptionPrefix + kind.rawValue + "-" + key
            out[id] = NSPredicate(format: "audience CONTAINS %@ AND kind == %@", key, kind.rawValue)
        }
        for g in groups {
            if let me = g.me(userName: userName) {
                add("p:" + me.id, kind: .update)
                add("p:" + me.id, kind: .message)
                if case .buyingFor(let them) = myMatch(in: g) { add("w:" + them.id, kind: .wish) }
            }
            if g.isOrganizer { add("o:" + g.zoneID.zoneName, kind: .join) }
        }
        return out
    }

    /// Bring this phone's iCloud subscriptions in line with its groups and
    /// settings. Cheap to call often: it only talks to iCloud when something changed.
    func syncNoticeSubscriptions() async {
        guard accountStatus == .available, userName != nil else { return }
        let wanted = wantedSubscriptions()
        let have = Set(UserDefaults.standard.stringArray(forKey: "noticeSubscriptions") ?? [])
        let add = wanted.filter { !have.contains($0.key) }
        let remove = have.subtracting(wanted.keys)
        guard !add.isEmpty || !remove.isEmpty else { return }

        let subs: [CKSubscription] = add.map { id, predicate in
            let s = CKQuerySubscription(recordType: Notices.recordType, predicate: predicate,
                                        subscriptionID: id, options: [.firesOnRecordCreation])
            let info = CKSubscription.NotificationInfo()
            info.titleLocalizationKey = "NOTICE_TITLE"
            info.titleLocalizationArgs = ["title"]
            info.alertLocalizationKey = "NOTICE_BODY"
            info.alertLocalizationArgs = ["body"]
            info.soundName = "default"
            info.shouldSendContentAvailable = true   // also wakes the app to pull the change
            s.notificationInfo = info
            return s
        }
        do {
            let (saved, deleted) = try await container.publicCloudDatabase
                .modifySubscriptions(saving: subs, deleting: Array(remove))
            var now = have
            for (id, r) in saved { if case .success = r { now.insert(id) } }
            for (id, r) in deleted {
                switch r {
                case .success: now.remove(id)
                case .failure(let e as CKError) where e.code == .unknownItem: now.remove(id)
                case .failure: break
                }
            }
            UserDefaults.standard.set(Array(now), forKey: "noticeSubscriptions")
            for (id, r) in saved {
                if case .failure(let e) = r { log.error("subscription \(id): \(e.localizedDescription)") }
            }
        } catch {
            log.error("subscriptions: \(error.localizedDescription)")
        }
    }
}

/// System permission. Asked once; the in-app switches can't override "off" in iOS Settings.
@MainActor
enum Notifier {
    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func systemAllowed() async -> Bool {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        return s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
    }
}
