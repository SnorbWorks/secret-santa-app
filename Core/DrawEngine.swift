import Foundation

/// The draw, run on the organizer's phone. Same rules as the family website:
/// everyone buys for one person and is bought for once, never yourself, never
/// your own family when that rule is on, and not last year's person if possible.
enum DrawEngine {
    enum Failure: Error, Equatable {
        case notEnoughPeople
        case familyTooBig(familyID: String, count: Int, total: Int)
        case noFairDraw
    }

    struct Result: Equatable {
        var pairs: [String: String]   // giver -> receiver
        /// True when last year's matches couldn't all be avoided.
        var repeatsLastYear: Bool
    }

    /// - Parameters:
    ///   - people: person ids.
    ///   - familyOf: person id -> family id. Only used when `separateFamilies` is true.
    ///     A person with no family counts as a family of one.
    ///   - avoid: giver -> last year's receiver.
    static func draw<R: RandomNumberGenerator>(
        people: [String],
        familyOf: [String: String],
        separateFamilies: Bool,
        avoid: [String: String] = [:],
        rng: inout R
    ) -> Swift.Result<Result, Failure> {
        guard people.count >= 2 else { return .failure(.notEnoughPeople) }

        // With the family rule off, everyone is their own "family".
        let fam: [String: String] = Dictionary(uniqueKeysWithValues: people.map {
            ($0, separateFamilies ? (familyOf[$0] ?? "solo:" + $0) : "solo:" + $0)
        })

        var sizes: [String: Int] = [:]
        for p in people { sizes[fam[p]!, default: 0] += 1 }
        if let (big, count) = sizes.max(by: { $0.value < $1.value }), count * 2 > people.count {
            return .failure(.familyTooBig(familyID: big, count: count, total: people.count))
        }

        if !avoid.isEmpty, let pairs = search(people, fam, sizes, avoid, &rng) {
            return .success(Result(pairs: pairs, repeatsLastYear: false))
        }
        if let pairs = search(people, fam, sizes, [:], &rng) {
            return .success(Result(pairs: pairs, repeatsLastYear: !avoid.isEmpty))
        }
        return .failure(.noFairDraw)
    }

    static func draw(people: [String], familyOf: [String: String], separateFamilies: Bool,
                     avoid: [String: String] = [:]) -> Swift.Result<Result, Failure> {
        var rng = SystemRandomNumberGenerator()
        return draw(people: people, familyOf: familyOf, separateFamilies: separateFamilies,
                    avoid: avoid, rng: &rng)
    }

    /// Backtracking search, biggest families choosing first, restarting with a
    /// fresh shuffle if one attempt takes too long.
    private static func search<R: RandomNumberGenerator>(
        _ people: [String], _ fam: [String: String], _ sizes: [String: Int],
        _ avoid: [String: String], _ rng: inout R
    ) -> [String: String]? {
        func ok(_ g: String, _ r: String) -> Bool {
            g != r && fam[g] != fam[r] && avoid[g] != r
        }
        for _ in 0..<20 {
            var givers = people.shuffled(using: &rng)
            givers.sort { sizes[fam[$0]!]! > sizes[fam[$1]!]! }
            var left = Set(people)
            var pairs: [String: String] = [:]
            var budget = 50_000
            var timedOut = false

            func place(_ i: Int) -> Bool {
                if i == givers.count { return true }
                budget -= 1
                if budget < 0 { timedOut = true; return false }
                let g = givers[i]
                for r in left.filter({ ok(g, $0) }).shuffled(using: &rng) {
                    pairs[g] = r
                    left.remove(r)
                    if place(i + 1) { return true }
                    if timedOut { return false }
                    left.insert(r)
                    pairs[g] = nil
                }
                return false
            }

            if place(0) { return pairs }
            if !timedOut { return nil }   // searched everything: no fair draw
        }
        return nil
    }
}
