import Foundation
import XCTest

// Property testing without a dependency: a seeded generator, a few value
// generators, and `forAll`, which runs a rule on many generated inputs.
//
// Deterministic by default: every property runs on the same fixed seed list,
// so the suite never flakes. On failure the message names the case seed and
// the input; replay that one case with
//   PROPERTY_REPLAY=<case seed> swift test --filter <test name>
// and widen a run with PROPERTY_RUNS=<count>. The property and invariant
// suites (PropertySuite) start real servers, processes and long sequences,
// so an everyday `swift test` skips them; `SLOW_PROPERTIES=1 swift test`
// (what CI runs) runs everything at full size.

/// SplitMix64: tiny, fast and good enough to spread test inputs.
struct SplitMix64: RandomNumberGenerator {
    private(set) var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// One well mixed value for a (seed, index) pair: the seed of one case.
    static func mix(_ seed: UInt64, _ index: Int) -> UInt64 {
        var rng = SplitMix64(seed: seed ^ (UInt64(truncatingIfNeeded: index) &* 0xD6E8_FEB8_6659_FD93))
        return rng.next()
    }
}

/// Value generators over one seeded stream.
struct Gen {
    var rng: SplitMix64

    init(seed: UInt64) { rng = SplitMix64(seed: seed) }

    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &rng) }
    mutating func int(_ range: Range<Int>) -> Int { Int.random(in: range, using: &rng) }
    mutating func double(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &rng) }
    mutating func bool(_ probability: Double = 0.5) -> Bool { Double.random(in: 0..<1, using: &rng) < probability }

    mutating func pick<T>(_ values: [T]) -> T {
        precondition(!values.isEmpty, "pick needs at least one value")
        return values[int(0..<values.count)]
    }

    mutating func optional<T>(_ probability: Double = 0.5, _ make: (inout Gen) -> T) -> T? {
        bool(probability) ? make(&self) : nil
    }

    mutating func array<T>(_ count: ClosedRange<Int>, _ make: (inout Gen) -> T) -> [T] {
        (0..<int(count)).map { _ in make(&self) }
    }

    mutating func shuffled<T>(_ values: [T]) -> [T] { values.shuffled(using: &rng) }

    /// A random subset of `values`, in their order.
    mutating func subset<T>(_ values: [T]) -> [T] { values.filter { _ in bool() } }

    /// Cuts `count` items into consecutive chunk sizes that add up to it.
    mutating func cuts(of count: Int, maxPieces: Int = 8) -> [Int] {
        guard count > 0 else { return [] }
        var sizes: [Int] = []
        var left = count
        while left > 0 {
            let size = sizes.count >= maxPieces - 1 ? left : int(1...left)
            sizes.append(size)
            left -= size
        }
        return sizes
    }

    // MARK: Strings

    static let lowercase = Array("abcdefghijklmnopqrstuvwxyz")
    static let alphanumeric = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    /// Characters a shell, JSON, TOML or YAML treats specially.
    static let special: [Character] = [
        " ", "\t", "\n", "\r", "'", "\"", "\\", "$", "`", "!", "&", ";", "|", "<", ">",
        "(", ")", "{", "}", "[", "]", "*", "?", "~", "#", "%", "^", "=", ":", ",", "/", "-", "."
    ]
    /// No U+FEFF: JSONSerialization drops it at the start of a string.
    static let unicode: [Character] = ["é", "ß", "€", "中", "文", "😀", "👩‍💻", "ﬁ", "\u{301}", "\u{2028}", "\u{200B}"]

    mutating func string(_ length: ClosedRange<Int> = 0...12, from alphabet: [Character] = Gen.alphanumeric) -> String {
        String((0..<int(length)).map { _ in pick(alphabet) })
    }

    /// Mostly plain characters with some shell, quote and Unicode ones.
    mutating func nastyString(_ length: ClosedRange<Int> = 0...16) -> String {
        String((0..<int(length)).map { _ -> Character in
            switch int(0..<10) {
            case 0...4: return pick(Gen.alphanumeric)
            case 5...7: return pick(Gen.special)
            default: return pick(Gen.unicode)
            }
        })
    }

    mutating func identifier(_ length: ClosedRange<Int> = 1...10) -> String {
        string(length, from: Gen.lowercase)
    }

    /// An absolute file path with plain, spaced or odd segment names.
    mutating func path(segments: ClosedRange<Int> = 1...4) -> String {
        "/" + array(segments) { g -> String in
            g.bool(0.7) ? g.identifier() : g.string(1...8, from: Gen.alphanumeric + [" ", "-", "_", ".", "'", "é"])
        }.map { $0 == "." || $0 == ".." ? "d" : $0 }.joined(separator: "/")
    }

    // MARK: JSON-ish trees

    /// A JSON value (as JSONSerialization gives it) up to `depth` levels deep.
    mutating func json(depth: Int = 3) -> Any {
        let leafOnly = depth <= 0
        switch int(0..<(leafOnly ? 5 : 7)) {
        case 0: return NSNull()
        case 1: return bool()
        case 2: return int(-1_000...1_000)
        case 3: return Double(int(-400...400)) / 4
        case 4: return nastyString()
        case 5: return array(0...4) { $0.json(depth: depth - 1) }
        default: return jsonObject(depth: depth - 1)
        }
    }

    mutating func jsonObject(depth: Int = 2, keys: ClosedRange<Int> = 0...4) -> [String: Any] {
        var object: [String: Any] = [:]
        for _ in 0..<int(keys) {
            object[identifier()] = json(depth: depth)
        }
        return object
    }

    // MARK: Events

    /// A sequence of `count` values picked from `alphabet`.
    mutating func events<T>(_ alphabet: [T], count: ClosedRange<Int> = 0...20) -> [T] {
        array(count) { $0.pick(alphabet) }
    }
}

/// Thrown by `expect` so a property can stop at its first broken rule.
struct PropertyFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "") throws {
    if try !condition() { throw PropertyFailure(message: message()) }
}

func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: @autoclosure () -> String = "") throws {
    if lhs != rhs { throw PropertyFailure(message: "\(lhs) != \(rhs) \(message())") }
}

enum PropertySeeds {
    /// The fixed seed list every property uses unless replaying.
    static let standard: [UInt64] = [0x5EED_0001, 0xC0FF_EE42, 0x0BAD_CAFE]

    static var replay: UInt64? {
        guard let raw = ProcessInfo.processInfo.environment["PROPERTY_REPLAY"] else { return nil }
        return raw.hasPrefix("0x") ? UInt64(raw.dropFirst(2), radix: 16) : UInt64(raw)
    }

    /// True when `SLOW_PROPERTIES` is set: every property runs its full
    /// requested count and every exhaustive check its full bound.
    static var slow: Bool {
        ProcessInfo.processInfo.environment["SLOW_PROPERTIES"] != nil
    }

    /// `PROPERTY_RUNS` when set. Otherwise the requested count with
    /// `SLOW_PROPERTIES`, and a quarter of it (at least 10) by default, so an
    /// everyday `swift test` stays fast.
    static func runs(_ requested: Int) -> Int {
        if let forced = ProcessInfo.processInfo.environment["PROPERTY_RUNS"].flatMap(Int.init) {
            return forced
        }
        if slow || requested <= 10 { return requested }
        return max(10, requested / 4)
    }

    /// The length bound of an exhaustive check: `fast` by default, `full`
    /// with `SLOW_PROPERTIES`.
    static func bound(fast: Int, full: Int) -> Int {
        slow ? full : fast
    }

    /// Every (case seed) to run: `runs` cases spread over the seed list.
    static func caseSeeds(runs: Int, seeds: [UInt64]) -> [UInt64] {
        if let replay { return [replay] }
        let total = Self.runs(runs)
        return (0..<total).map { index in
            SplitMix64.mix(seeds[index % seeds.count], index / seeds.count)
        }
    }
}

private func describeFailure(_ seed: UInt64, _ input: Any, _ error: Error, _ name: String) -> String {
    var shown = String(describing: input)
    if shown.count > 4_000 { shown = String(shown.prefix(4_000)) + "..." }
    return """
    Property \(name) failed: \(error)
      case seed: 0x\(String(seed, radix: 16)) (replay: PROPERTY_REPLAY=0x\(String(seed, radix: 16)))
      input: \(shown)
    """
}

/// Checks `property` on `runs` generated inputs. Stops at the first failure
/// and reports its seed and input so it can be replayed.
func forAll<T>(
    _ name: String = #function,
    runs: Int = 200,
    seeds: [UInt64] = PropertySeeds.standard,
    file: StaticString = #filePath,
    line: UInt = #line,
    generate: (inout Gen) -> T,
    property: (T) throws -> Void
) {
    for seed in PropertySeeds.caseSeeds(runs: runs, seeds: seeds) {
        var gen = Gen(seed: seed)
        let input = generate(&gen)
        do {
            try property(input)
        } catch {
            XCTFail(describeFailure(seed, input, error, name), file: file, line: line)
            return
        }
    }
}

/// `forAll` for properties that await (main actor stores, async channels).
func forAllAsync<T>(
    _ name: String = #function,
    runs: Int = 100,
    seeds: [UInt64] = PropertySeeds.standard,
    file: StaticString = #filePath,
    line: UInt = #line,
    generate: (inout Gen) -> T,
    property: (T) async throws -> Void
) async {
    for seed in PropertySeeds.caseSeeds(runs: runs, seeds: seeds) {
        var gen = Gen(seed: seed)
        let input = generate(&gen)
        do {
            try await property(input)
        } catch {
            XCTFail(describeFailure(seed, input, error, name), file: file, line: line)
            return
        }
    }
}

/// Base of the property and invariant suites: skipped unless
/// `SLOW_PROPERTIES` is set, so an everyday `swift test` stays fast. CI sets
/// it and runs them in full.
class PropertySuite: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(PropertySeeds.slow, "property suite: run with SLOW_PROPERTIES=1")
        try super.setUpWithError()
    }
}
