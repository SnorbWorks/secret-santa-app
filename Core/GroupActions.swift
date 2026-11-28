import CloudKit
import Foundation

struct SantaError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ m: String) { message = m }
}

/// Everything people and the organizer can do. Each one edits records through
/// CloudSync, which saves them on the phone and queues them for iCloud.
extension CloudSync {
    private func rid(_ name: String, _ g: GiftGroup) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: g.zoneID) }
    private var groupName: String { RecordMapping.groupRecordName }

    func group(_ id: String) -> GiftGroup? { groups.first { $0.id == id } }

    // MARK: Organizer: groups and settings

    /// Makes a new group in this person's iCloud. They're the organizer.
    @discardableResult
    func createGroup(title: String, myName: String?) -> String {
        let zoneID = CKRecordZone.ID(zoneName: "group-" + UUID().uuidString, ownerName: CKCurrentUserDefaultName)
        createZone(zoneID)
        var g = GiftGroup(zoneID: zoneID)
        g.title = clean(title).isEmpty ? "Our Secret Santa" : clean(title)
        edit(rid(groupName, g), type: Rec.group) { RecordMapping.write(g, to: $0) }
        if let myName, !clean(myName).isEmpty, let made = group(g.id) {
            _ = try? addMe(name: myName, in: made)
        }
        return g.id
    }

    func updateSettings(_ g: GiftGroup, _ change: (inout GiftGroup) -> Void) {
        var copy = g
        change(&copy)
        edit(rid(groupName, g), type: Rec.group) { RecordMapping.write(copy, to: $0) }
    }

    func deleteGroup(_ g: GiftGroup) {
        guard g.isOrganizer else { return }
        delete(CKRecord.ID(recordName: "history-" + g.zoneID.zoneName, zoneID: Self.vaultZone))
        removeZone(g.zoneID)
    }

    func leaveGroup(_ g: GiftGroup) {
        guard !g.isOrganizer else { return }
        removeZone(g.zoneID)
    }

    // MARK: Families

    func addFamily(_ name: String, in g: GiftGroup) {
        let n = clean(name)
        guard !n.isEmpty else { return }
        edit(rid("family-" + UUID().uuidString, g), type: Rec.family) { $0["name"] = n }
    }

    func renameFamily(_ f: Family, to name: String, in g: GiftGroup) {
        edit(rid(f.id, g), type: Rec.family) { $0["name"] = clean(name) }
    }

    func deleteFamily(_ f: Family, in g: GiftGroup) {
        for p in g.people where p.familyID == f.id { setFamily(nil, for: p, in: g) }
        delete(rid(f.id, g))
    }

    func setFamily(_ familyID: String?, for p: Person, in g: GiftGroup) {
        var copy = p
        copy.familyID = familyID
        save(copy, in: g)
    }

    // MARK: People

    private func save(_ p: Person, in g: GiftGroup) {
        edit(rid(p.id, g), type: Rec.person) { RecordMapping.write(p, to: $0) }
    }

    private func checkNewName(_ name: String, in g: GiftGroup) throws -> String {
        let n = clean(name)
        guard !n.isEmpty else { throw SantaError("Type a name first.") }
        if g.people.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            throw SantaError("\(n) is already on the list. If that's you, tap \"I'm already on the list\".")
        }
        return n
    }

    /// "I'm new here": add a name and mark it as this phone's person.
    @discardableResult
    func addMe(name: String, in g: GiftGroup) throws -> Person {
        guard g.listOpen || g.isOrganizer else { throw SantaError("The list is closed. Ask the organizer to open it.") }
        guard g.me(userName: userName) == nil else { throw SantaError("You're already on this list.") }
        var p = Person(id: "person-" + UUID().uuidString, name: try checkNewName(name, in: g))
        try claimFields(&p, in: g)
        save(p, in: g)
        noticeJoined(p, g)
        return p
    }

    /// "I'm already on the list": the organizer typed this name in; this phone takes it.
    func claim(_ p: Person, in g: GiftGroup) throws {
        guard p.claimedBy == nil || p.claimedBy == userName else {
            throw SantaError("\(p.name) is already taken on another phone. Ask the organizer if that's a mistake.")
        }
        guard g.me(userName: userName) == nil else { throw SantaError("You're already on this list.") }
        var copy = p
        try claimFields(&copy, in: g)
        save(copy, in: g)
        noticeJoined(copy, g)
    }

    private func noticeJoined(_ p: Person, _ g: GiftGroup) {
        guard !g.isOrganizer else { return }
        postNotice(.join, title: g.title, body: "\(p.name) joined the list.", audience: ["o:" + g.zoneID.zoneName])
    }

    private func claimFields(_ p: inout Person, in g: GiftGroup) throws {
        guard let userName else { throw SantaError("Still connecting to iCloud. Try again in a moment.") }
        p.claimedBy = userName
        p.publicKey = KeyStore.keyOrNew(for: KeyStore.account(group: g, personID: p.id)).publicKey.rawRepresentation
    }

    /// Organizer: add names (typed, or picked from Contacts) for people to claim later.
    func addNames(_ names: [String], in g: GiftGroup) {
        var taken = Set(g.people.map { $0.name.lowercased() })
        for raw in names {
            let n = clean(raw)
            guard !n.isEmpty, !taken.contains(n.lowercased()) else { continue }
            taken.insert(n.lowercased())
            save(Person(id: "person-" + UUID().uuidString, name: n), in: g)
        }
    }

    func rename(_ p: Person, to name: String, in g: GiftGroup) {
        var copy = p
        copy.name = clean(name)
        guard !copy.name.isEmpty else { return }
        save(copy, in: g)
    }

    func removePerson(_ p: Person, in g: GiftGroup) {
        guard !g.drawn else { return }
        delete(rid(p.id, g))
    }

    func setWishes(_ wishes: [WishItem], for p: Person, in g: GiftGroup) {
        var copy = p
        copy.wishes = wishes.filter { !clean($0.text).isEmpty || !clean($0.link).isEmpty }
        save(copy, in: g)
        // Only new ideas count, and only the phone that drew this person is listening.
        let oldIDs = Set(p.wishes.map(\.id))
        let added = copy.wishes.filter { !oldIDs.contains($0.id) }
        if !added.isEmpty, g.drawn {
            let what = added.count == 1
                ? "a gift idea: \(added[0].text.isEmpty ? (added[0].url?.host ?? "a link") : added[0].text)"
                : "\(added.count) gift ideas"
            postNotice(.wish, title: g.title, body: "\(copy.name) added \(what)", audience: ["w:" + p.id])
        }
    }

    // MARK: The draw

    /// Organizer only. Runs on this phone, locks each match to its giver's
    /// phone, and saves the locked matches to the group.
    /// Returns a note to show (or nil).
    @discardableResult
    func runDraw(_ g: GiftGroup) throws -> String? {
        guard g.isOrganizer else { throw SantaError("Only the organizer can draw names.") }
        guard !g.listOpen else { throw SantaError("Close the list first, so nobody is added after the draw.") }
        guard g.people.count >= 2 else { throw SantaError("There need to be at least two names to draw.") }
        let waiting = g.people.filter { !$0.hasJoined }.map(\.name)
        if !waiting.isEmpty {
            throw SantaError("These people haven't opened their invite in the app yet, so their match "
                             + "can't be locked to their phone: " + waiting.joined(separator: ", ")
                             + ". Ask them to tap the link, or remove them.")
        }

        let familyOf = Dictionary(uniqueKeysWithValues: g.people.compactMap { p in p.familyID.map { (p.id, $0) } })
        let avoid = g.avoidLastYear ? lastPairs(g, round: g.round - 1) : [:]
        let result: DrawEngine.Result
        switch DrawEngine.draw(people: g.people.map(\.id), familyOf: familyOf,
                               separateFamilies: g.familyRuleActive, avoid: avoid) {
        case .success(let r):
            result = r
        case .failure(.notEnoughPeople):
            throw SantaError("There need to be at least two names to draw.")
        case .failure(.familyTooBig(let fid, let count, let total)):
            let name = g.family(fid)?.name ?? "One"
            throw SantaError("The \(name) family has \(count) of the \(total) names, more than half, so some of "
                             + "them would have to buy for their own family. Add people to other families, "
                             + "or untick \"Keep families apart\".")
        case .failure(.noFairDraw):
            throw SantaError("Couldn't find a fair draw with these families. Try adding names or families.")
        }

        // Lock every match before saving any, so a bad key can't leave half a draw.
        var sealed: [(String, SealedMatch)] = []
        for (giver, receiver) in result.pairs {
            guard let key = g.person(giver)?.publicKey else { throw SantaError("Missing a phone key.") }
            sealed.append((giver, try MatchCrypto.seal(receiverID: receiver, giverID: giver, to: key)))
        }
        for m in g.matches { delete(rid("match-" + m.giverID, g)) }
        for (giver, s) in sealed {
            edit(rid("match-" + giver, g), type: Rec.match) {
                $0["giverID"] = giver
                $0["round"] = g.round
                $0["ephemeralKey"] = s.ephemeralKey
                $0["box"] = s.box
            }
        }
        savePairs(result.pairs, g, round: g.round)
        updateSettings(g) { $0.drawn = true; $0.listOpen = false }
        announce(g, "Names are drawn! Open the app to see who you're buying for. 🎁")
        return result.repeatsLastYear
            ? "Couldn't keep everyone away from last year's person, so a few may repeat." : nil
    }

    /// Organizer: undo the draw for this year (to add someone, say).
    func clearDraw(_ g: GiftGroup) {
        for m in g.matches { delete(rid("match-" + m.giverID, g)) }
        updateSettings(g) { $0.drawn = false }
        announce(g, "The organizer is redoing the draw. You'll get a new match soon.")
    }

    /// Organizer: same people next year. Clears the draw and reopens the list.
    func startNextYear(_ g: GiftGroup) {
        for m in g.matches { delete(rid("match-" + m.giverID, g)) }
        updateSettings(g) { $0.drawn = false; $0.listOpen = true; $0.round += 1 }
        announce(g, "A new year of Secret Santa! The list is open, so check your wish list. 🎄")
    }

    // MARK: Reading your match

    enum MyMatch: Equatable {
        case notDrawn
        case notOnList
        case buyingFor(Person)
        /// The match exists but this phone doesn't have the key (new phone, other Apple Account).
        case cantOpen
    }

    func myMatch(in g: GiftGroup) -> MyMatch {
        guard let me = g.me(userName: userName) else { return .notOnList }
        if let demo = demoMatch[g.id], let them = g.person(demo) { return .buyingFor(them) }
        guard g.drawn, let m = g.matches.first(where: { $0.giverID == me.id && $0.round == g.round }) else {
            return .notDrawn
        }
        guard let key = KeyStore.key(for: KeyStore.account(group: g, personID: me.id)),
              let rid = try? MatchCrypto.open(m.sealed, giverID: me.id, with: key),
              let them = g.person(rid) else { return .cantOpen }
        return .buyingFor(them)
    }

    // MARK: Last year's draw (organizer's private "vault" zone, never shared)

    private var historyType: String { Rec.history }

    private func historyID(_ g: GiftGroup) -> CKRecord.ID {
        CKRecord.ID(recordName: "history-" + g.zoneID.zoneName, zoneID: Self.vaultZone)
    }

    private func lastPairs(_ g: GiftGroup, round: Int) -> [String: String] {
        guard let json = record(historyID(g))?["pairs"] as? String,
              let all = try? JSONDecoder().decode([String: [String: String]].self, from: Data(json.utf8))
        else { return [:] }
        return all[String(round)] ?? [:]
    }

    private func savePairs(_ pairs: [String: String], _ g: GiftGroup, round: Int) {
        createZone(Self.vaultZone)
        var all: [String: [String: String]] = [:]
        if let json = record(historyID(g))?["pairs"] as? String,
           let old = try? JSONDecoder().decode([String: [String: String]].self, from: Data(json.utf8)) {
            all = old.filter { (Int($0.key) ?? 0) >= round - 1 }   // only last year is ever needed
        }
        all[String(round)] = pairs
        let json = String(data: (try? JSONEncoder().encode(all)) ?? Data(), encoding: .utf8)
        edit(historyID(g), type: historyType) { $0["pairs"] = json }
    }

    private func clean(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
