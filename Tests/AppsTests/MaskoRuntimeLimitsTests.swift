import Foundation
import Testing
@testable import masko

/// Pins the identifier rule the local HTTP routes apply to app and input ids.
@Suite("MaskoRuntimeLimits")
struct MaskoRuntimeLimitsTests {
    @Test func sharedIdentifierRejectsReservedPrefixAndBadShapes() {
        #expect(MaskoRuntimeLimits.isValidSharedIdentifier("boop"))
        #expect(MaskoRuntimeLimits.isValidSharedIdentifier("held-ambient"))
        #expect(MaskoRuntimeLimits.isValidSharedIdentifier("behavior::working"))
        #expect(!MaskoRuntimeLimits.isValidSharedIdentifier(""))
        #expect(!MaskoRuntimeLimits.isValidSharedIdentifier("__masko-internal"))
        #expect(!MaskoRuntimeLimits.isValidSharedIdentifier("has spaces"))
        #expect(!MaskoRuntimeLimits.isValidSharedIdentifier(String(repeating: "k", count: 65)))
    }
}
