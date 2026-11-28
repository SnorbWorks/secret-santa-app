import CloudKit
import Foundation

/// Join codes: a short code in the invite text that people can type (or let
/// iOS suggest from the text) instead of tapping the link.
///
/// The code lives in the app's iCloud **public** database as a record named
/// "code-<CODE>" that holds the group's invite link. Any copy of the app can
/// look a code up; only the organizer who made it can change or delete it.
/// Record names are unique, so two groups can never share a code.
enum JoinCode {
    static let recordType = "JoinCode"
    static let minLength = 6

    /// Upper case letters and digits only, so "santa-2026" and "SANTA 2026" match.
    static func normalize(_ s: String) -> String {
        String(s.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }

    /// Eight digits: hard to guess, and iOS offers digit codes from new texts above the keyboard.
    static func random() -> String {
        (0..<8).map { _ in String(Int.random(in: 0...9)) }.joined()
    }

    /// "12345678" shows as "1234 5678".
    static func display(_ code: String) -> String {
        guard code.count == 8, code.allSatisfy(\.isNumber) else { return code }
        return code.prefix(4) + " " + code.suffix(4)
    }

    static func recordID(_ code: String) -> CKRecord.ID { CKRecord.ID(recordName: "code-" + code) }
}

extension CloudSync {
    /// Organizer: turn the code on with the organizer's own code, or a random
    /// one when `custom` is nil.
    func setJoinCode(custom: String?, for g: GiftGroup) async throws {
        guard g.isOrganizer else { return }
        let url = try await inviteURL(for: g)
        let db = container.publicCloudDatabase
        var chosen: String?

        if let custom {
            let code = JoinCode.normalize(custom)
            guard code.count >= JoinCode.minLength else {
                throw SantaError("Codes need at least \(JoinCode.minLength) letters or numbers.")
            }
            if code == g.joinCode { return }
            guard try await claim(code, url: url, title: g.title, in: db) else {
                throw SantaError("Someone else is already using \(code). Try a different code.")
            }
            chosen = code
        } else {
            for _ in 0..<5 {
                let code = JoinCode.random()
                if try await claim(code, url: url, title: g.title, in: db) { chosen = code; break }
            }
            guard chosen != nil else { throw SantaError("Couldn't make a code. Try again.") }
        }

        if let old = g.joinCode, old != chosen { await deleteCodeRecord(old, in: db) }
        guard let now = group(g.id) else { return }
        updateSettings(now) { $0.joinCode = chosen }
    }

    /// Organizer: stop the code working (the link still works).
    func turnOffJoinCode(for g: GiftGroup) async {
        guard g.isOrganizer, let old = g.joinCode else { return }
        await deleteCodeRecord(old, in: container.publicCloudDatabase)
        if let now = group(g.id) { updateSettings(now) { $0.joinCode = nil } }
    }

    /// Anyone: join a group by its code. Returns the group's title.
    func join(code raw: String) async throws -> String {
        let code = JoinCode.normalize(raw)
        guard !code.isEmpty else { throw SantaError("Type the code from your invite text.") }
        let rec: CKRecord
        do {
            rec = try await container.publicCloudDatabase.record(for: JoinCode.recordID(code))
        } catch let e as CKError where e.code == .unknownItem {
            throw SantaError("No gift list has that code. Check the code in your text, or ask the organizer.")
        }
        guard let link = rec["shareURL"] as? String, let url = URL(string: link) else {
            throw SantaError("That code isn't working. Ask the organizer for a new one.")
        }
        let metadata = try await container.shareMetadata(for: url)
        let title = rec["title"] as? String ?? "the gift list"
        guard try await acceptOrThrow(metadata) else {
            throw SantaError("That's your own gift list. You're the organizer.")
        }
        return title
    }

    /// Creates code-<CODE> if nobody has it. False if it's taken.
    private func claim(_ code: String, url: URL, title: String, in db: CKDatabase) async throws -> Bool {
        let rec = CKRecord(recordType: JoinCode.recordType, recordID: JoinCode.recordID(code))
        rec["shareURL"] = url.absoluteString
        rec["title"] = title
        let (saved, _) = try await db.modifyRecords(saving: [rec], deleting: [], savePolicy: .ifServerRecordUnchanged)
        switch saved[rec.recordID] {
        case .success:
            return true
        case .failure(let e as CKError) where e.code == .serverRecordChanged:
            return false
        case .failure(let e):
            throw e
        case nil:
            return false
        }
    }

    private func deleteCodeRecord(_ code: String, in db: CKDatabase) async {
        _ = try? await db.modifyRecords(saving: [], deleting: [JoinCode.recordID(code)])
    }
}
