import CloudKit
import CryptoKit
import XCTest
@testable import Secret_Santa

final class DrawEngineTests: XCTestCase {
    private func check(_ pairs: [String: String], _ people: [String]) {
        XCTAssertEqual(Set(pairs.keys), Set(people), "everyone gives")
        XCTAssertEqual(Set(pairs.values), Set(people), "everyone receives once")
        for (g, r) in pairs { XCTAssertNotEqual(g, r, "never yourself") }
    }

    func testOneGroupNoFamilies() throws {
        let people = ["a", "b", "c", "d", "e"]
        for _ in 0..<50 {
            let r = try DrawEngine.draw(people: people, familyOf: [:], separateFamilies: true).get()
            check(r.pairs, people)
        }
    }

    func testTwoPeopleSwap() throws {
        let r = try DrawEngine.draw(people: ["a", "b"], familyOf: [:], separateFamilies: true).get()
        XCTAssertEqual(r.pairs, ["a": "b", "b": "a"])
    }

    func testOnePersonFails() {
        XCTAssertEqual(DrawEngine.draw(people: ["a"], familyOf: [:], separateFamilies: true),
                       .failure(.notEnoughPeople))
    }

    /// Everyone in one family: the rule can't apply, so the app turns it off
    /// (GiftGroup.familyRuleActive) and the draw works.
    func testSingleFamilyStillDraws() throws {
        let people = ["a", "b", "c", "d"]
        let fam = Dictionary(uniqueKeysWithValues: people.map { ($0, "f1") })
        XCTAssertEqual(DrawEngine.draw(people: people, familyOf: fam, separateFamilies: true),
                       .failure(.familyTooBig(familyID: "f1", count: 4, total: 4)))
        let r = try DrawEngine.draw(people: people, familyOf: fam, separateFamilies: false).get()
        check(r.pairs, people)
    }

    func testFamiliesKeptApart() throws {
        let fam = ["a1": "A", "a2": "A", "b1": "B", "b2": "B", "c1": "C", "c2": "C"]
        let people = Array(fam.keys)
        for _ in 0..<100 {
            let r = try DrawEngine.draw(people: people, familyOf: fam, separateFamilies: true).get()
            check(r.pairs, people)
            for (g, rcv) in r.pairs { XCTAssertNotEqual(fam[g], fam[rcv]) }
        }
    }

    /// With the box unticked, family members can draw each other.
    func testFamilyRuleOffAllowsSameFamily() throws {
        let fam = ["a1": "A", "a2": "A", "b1": "B", "b2": "B"]
        let people = Array(fam.keys)
        var sawSameFamily = false
        for _ in 0..<200 {
            let r = try DrawEngine.draw(people: people, familyOf: fam, separateFamilies: false).get()
            check(r.pairs, people)
            if r.pairs.contains(where: { fam[$0.key] == fam[$0.value] }) { sawSameFamily = true }
        }
        XCTAssertTrue(sawSameFamily)
    }

    func testAvoidsLastYear() throws {
        let people = ["a", "b", "c", "d", "e", "f"]
        let last = ["a": "b", "b": "c", "c": "d", "d": "e", "e": "f", "f": "a"]
        for _ in 0..<50 {
            let r = try DrawEngine.draw(people: people, familyOf: [:], separateFamilies: true, avoid: last).get()
            check(r.pairs, people)
            XCTAssertFalse(r.repeatsLastYear)
            for (g, rcv) in r.pairs { XCTAssertNotEqual(last[g], rcv) }
        }
    }

    func testFallsBackWhenLastYearCantBeAvoided() throws {
        // Two people: the only draw is last year's.
        let r = try DrawEngine.draw(people: ["a", "b"], familyOf: [:], separateFamilies: true,
                                    avoid: ["a": "b", "b": "a"]).get()
        XCTAssertTrue(r.repeatsLastYear)
    }

    func testFamilyRuleActiveOnlyWithTwoFamilies() {
        var g = GiftGroup(zoneID: CKRecordZone.ID(zoneName: "z", ownerName: CKCurrentUserDefaultName))
        g.families = [Family(id: "f1", name: "One"), Family(id: "f2", name: "Two")]
        g.people = [Person(id: "p1", name: "A", familyID: "f1"), Person(id: "p2", name: "B", familyID: "f1")]
        XCTAssertFalse(g.familyRuleActive, "two families exist but only one has people")
        g.people.append(Person(id: "p3", name: "C", familyID: "f2"))
        XCTAssertTrue(g.familyRuleActive)
        g.separateFamilies = false
        XCTAssertFalse(g.familyRuleActive, "organizer unticked the box")
    }
}

final class MatchCryptoTests: XCTestCase {
    func testOnlyTheGiverCanOpen() throws {
        let giver = Curve25519.KeyAgreement.PrivateKey()
        let other = Curve25519.KeyAgreement.PrivateKey()
        let sealed = try MatchCrypto.seal(receiverID: "person-42", giverID: "person-1",
                                          to: giver.publicKey.rawRepresentation)
        XCTAssertEqual(try MatchCrypto.open(sealed, giverID: "person-1", with: giver), "person-42")
        XCTAssertThrowsError(try MatchCrypto.open(sealed, giverID: "person-1", with: other))
        // A match copied onto someone else's record doesn't open either.
        XCTAssertThrowsError(try MatchCrypto.open(sealed, giverID: "person-2", with: giver))
    }

    func testRecordRoundTrip() {
        let zone = CKRecordZone.ID(zoneName: "z", ownerName: CKCurrentUserDefaultName)
        var p = Person(id: "person-1", name: "Max and Lindsay", familyID: "family-1")
        p.wishes = [WishItem(text: "Socks", link: "amzn.to/x")]
        p.claimedBy = "_abc"
        p.publicKey = Data([1, 2, 3])
        let r = CKRecord(recordType: CloudSync.Rec.person, recordID: CKRecord.ID(recordName: p.id, zoneID: zone))
        RecordMapping.write(p, to: r)
        XCTAssertEqual(RecordMapping.person(r), p)
        XCTAssertEqual(p.wishes[0].url?.absoluteString, "https://amzn.to/x")

        var g = GiftGroup(zoneID: zone)
        g.title = "Duckett Family Secret Santa"
        g.separateFamilies = false
        g.listOpen = false
        g.round = 3
        let gr = CKRecord(recordType: CloudSync.Rec.group, recordID: CKRecord.ID(recordName: "group", zoneID: zone))
        RecordMapping.write(g, to: gr)
        let back = RecordMapping.group(zoneID: zone, groupRecord: gr, others: [r])
        XCTAssertEqual(back.title, g.title)
        XCTAssertFalse(back.separateFamilies)
        XCTAssertFalse(back.listOpen)
        XCTAssertEqual(back.round, 3)
        XCTAssertEqual(back.people, [p])
        XCTAssertTrue(back.isOrganizer)
    }
}

final class JoinCodeTests: XCTestCase {
    func testNormalizeAndDisplay() {
        XCTAssertEqual(JoinCode.normalize(" santa-2026 "), "SANTA2026")
        XCTAssertEqual(JoinCode.normalize("1234 5678"), "12345678")
        XCTAssertEqual(JoinCode.display("12345678"), "1234 5678")
        XCTAssertEqual(JoinCode.display("DUCKETT2026"), "DUCKETT2026")
        let r = JoinCode.random()
        XCTAssertEqual(r.count, 8)
        XCTAssertTrue(r.allSatisfy(\.isNumber))
    }
}

final class NoticeTests: XCTestCase {
    func testMessageAudience() {
        let all = GroupMessage(id: "m1", text: "hi", to: [], sentAt: .now)
        let some = GroupMessage(id: "m2", text: "hi", to: ["p1"], sentAt: .now)
        XCTAssertTrue(all.isFor("p9"))
        XCTAssertTrue(some.isFor("p1"))
        XCTAssertFalse(some.isFor("p2"))
        XCTAssertFalse(some.isFor(nil))
    }

    func testPrefsDefaultOn() {
        UserDefaults.standard.removeObject(forKey: "notice.wish")
        XCTAssertTrue(NoticePrefs.isOn(.wish))
        NoticePrefs.set(.wish, false)
        XCTAssertFalse(NoticePrefs.isOn(.wish))
        UserDefaults.standard.removeObject(forKey: "notice.wish")
    }

    @MainActor
    func testAnnounceSkipsUnchangedSettings() {
        // Same settings -> no notice; this only checks it doesn't crash or post with no sync.
        let g = GiftGroup(zoneID: CKRecordZone.ID(zoneName: "z", ownerName: CKCurrentUserDefaultName))
        CloudSync(enabled: false).announceChanges(from: g, to: g)
    }
}
