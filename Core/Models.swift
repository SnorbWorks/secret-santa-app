import CloudKit
import Foundation

/// One gift exchange. In iCloud it's a record zone in the organizer's private
/// database, shared with everyone they invite (a zone-wide CKShare).
struct GiftGroup: Identifiable, Equatable {
    var zoneID: CKRecordZone.ID
    var id: String { zoneID.zoneName + "|" + zoneID.ownerName }

    var title = "Our Secret Santa"
    var theme: AppTheme = .christmas
    var exchangeDate: Date?
    var budget = ""
    var listOpen = true
    /// The organizer's checkbox. It only counts when there are two or more families.
    var separateFamilies = true
    var avoidLastYear = true
    var drawn = false
    /// Goes up by one each "Start next year", so last year's draw can be avoided.
    var round = 1
    /// The join code people can type instead of tapping the link (nil = off).
    var joinCode: String?

    var people: [Person] = []
    var families: [Family] = []
    var matches: [Match] = []
    var messages: [GroupMessage] = []

    /// The organizer owns the zone. Everyone else reached it through the share.
    var isOrganizer: Bool { zoneID.ownerName == CKCurrentUserDefaultName }

    func person(_ id: String) -> Person? { people.first { $0.id == id } }
    func family(_ id: String?) -> Family? { families.first { $0.id == id } }

    /// Families that actually have someone in them.
    var usedFamilyCount: Int { Set(people.compactMap { p in p.familyID.flatMap { family($0) }?.id }).count }

    /// "Never your own family" applies only with 2+ families and the box ticked.
    var familyRuleActive: Bool { separateFamilies && usedFamilyCount > 1 }

    func me(userName: String?) -> Person? {
        guard let userName else { return nil }
        return people.first { $0.claimedBy == userName }
    }
}

struct Family: Identifiable, Equatable, Hashable {
    var id: String
    var name: String
}

struct WishItem: Codable, Equatable, Hashable, Identifiable {
    var id = UUID().uuidString
    var text: String
    var link: String = ""

    var url: URL? {
        let s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let full = s.lowercased().hasPrefix("http") ? s : "https://" + s
        return URL(string: full)
    }
}

struct Person: Identifiable, Equatable {
    var id: String
    var name: String
    var familyID: String?
    var wishes: [WishItem] = []
    /// The iCloud user who said "this is me" (their user record name).
    var claimedBy: String?
    /// Their phone's public key. The draw locks their match with it.
    var publicKey: Data?

    var hasJoined: Bool { claimedBy != nil && publicKey != nil }
}

/// A giver's match, locked so only the giver's phone can read it.
struct Match: Identifiable, Equatable {
    var id: String { giverID }
    var giverID: String
    var round: Int
    var sealed: SealedMatch
}

/// Look and feel the organizer picks. Add a case here (and its colors and
/// background in Features/Theme) to add a theme.
enum AppTheme: String, CaseIterable, Identifiable {
    case christmas

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .christmas: return "Christmas"
        }
    }
}
