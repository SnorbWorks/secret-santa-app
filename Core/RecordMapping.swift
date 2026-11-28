import CloudKit
import Foundation

/// CloudKit records <-> the app's types. Record names inside a group's zone:
/// "group" (settings), "family-<uuid>", "person-<uuid>", "match-<giver id>".
enum RecordMapping {
    static let groupRecordName = "group"

    static func group(zoneID: CKRecordZone.ID, groupRecord g: CKRecord, others: [CKRecord]) -> GiftGroup {
        var out = GiftGroup(zoneID: zoneID)
        out.title = g["title"] as? String ?? out.title
        out.theme = AppTheme(rawValue: g["theme"] as? String ?? "") ?? .christmas
        out.exchangeDate = g["exchangeDate"] as? Date
        out.budget = g["budget"] as? String ?? ""
        out.listOpen = bool(g["listOpen"], default: true)
        out.separateFamilies = bool(g["separateFamilies"], default: true)
        out.avoidLastYear = bool(g["avoidLastYear"], default: true)
        out.drawn = bool(g["drawn"], default: false)
        out.round = (g["round"] as? Int) ?? 1
        out.joinCode = g["joinCode"] as? String

        for r in others {
            switch r.recordType {
            case CloudSync.Rec.family:
                out.families.append(Family(id: r.recordID.recordName, name: r["name"] as? String ?? ""))
            case CloudSync.Rec.person:
                out.people.append(person(r))
            case CloudSync.Rec.match:
                if let giver = r["giverID"] as? String,
                   let eph = r["ephemeralKey"] as? Data, let box = r["box"] as? Data {
                    out.matches.append(Match(giverID: giver, round: (r["round"] as? Int) ?? 1,
                                             sealed: SealedMatch(ephemeralKey: eph, box: box)))
                }
            case CloudSync.Rec.message:
                out.messages.append(GroupMessage(id: r.recordID.recordName, text: r["text"] as? String ?? "",
                                                 to: r["to"] as? [String] ?? [],
                                                 sentAt: r["sentAt"] as? Date ?? r.creationDate ?? .distantPast))
            default:
                break
            }
        }
        out.messages.sort { $0.sentAt > $1.sentAt }
        out.families.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        out.people.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return out
    }

    static func person(_ r: CKRecord) -> Person {
        var p = Person(id: r.recordID.recordName, name: r["name"] as? String ?? "")
        p.familyID = r["familyID"] as? String
        p.claimedBy = r["claimedBy"] as? String
        p.publicKey = r["publicKey"] as? Data
        if let json = r["wishes"] as? String, let data = json.data(using: .utf8) {
            p.wishes = (try? JSONDecoder().decode([WishItem].self, from: data)) ?? []
        }
        return p
    }

    static func write(_ g: GiftGroup, to r: CKRecord) {
        r["title"] = g.title
        r["theme"] = g.theme.rawValue
        r["exchangeDate"] = g.exchangeDate
        r["budget"] = g.budget
        r["listOpen"] = g.listOpen ? 1 : 0
        r["separateFamilies"] = g.separateFamilies ? 1 : 0
        r["avoidLastYear"] = g.avoidLastYear ? 1 : 0
        r["drawn"] = g.drawn ? 1 : 0
        r["round"] = g.round
        r["joinCode"] = g.joinCode
    }

    static func write(_ p: Person, to r: CKRecord) {
        r["name"] = p.name
        r["familyID"] = p.familyID
        r["claimedBy"] = p.claimedBy
        r["publicKey"] = p.publicKey
        let data = (try? JSONEncoder().encode(p.wishes)) ?? Data("[]".utf8)
        r["wishes"] = String(data: data, encoding: .utf8)
    }

    private static func bool(_ v: CKRecordValue?, default d: Bool) -> Bool {
        guard let n = v as? Int else { return d }
        return n != 0
    }
}
