import IncrementalParsing
import Parser
import Testing
@testable import LR_Parsing

@Suite("Native LR artifact metadata")
struct LRNativeProjectionTests {
    private let table = LRRuntimeTable(terminals: ["a", "$"],
        productions: [.init(identity: "s", lhs: "S", rhs: ["a"])], cells: [
            .init(state: 0, symbol: "a", actions: [.shift(1)]),
            .init(state: 0, symbol: "S", actions: [.goTo(2)]),
            .init(state: 1, symbol: "$", actions: [.reduce("s")]),
            .init(state: 2, symbol: "$", actions: [.accept])])

    @Test func framesAndSourceMappingAreNative() throws {
        let result = LRTableRuntime.parse(["a"], table: table)
        #expect(result.frames.map(\.kind) == [.shift, .reduce, .accept])
        #expect(result.frames.map(\.tokenIndex) == [0, 1, 1])
        let map = try ParseRecoverySourceMap(originalTokenRanges: [.init(4, 5)], endOfInputOffset: 8)
        let tree = try #require(result.tree)
        #expect(tree.tokenRange == 0..<1)
        let projected = try tree.syntaxTree(sourceMap: map)
        #expect(projected.range == .init(4, 5))
    }
    @Test func replayRetainsMetadata() {
        let runtime = LRIncrementalRuntime()
        let first = runtime.parse(["a"], table: table)
        let next = runtime.parse(["a"], table: table)
        #expect(next.resumedAtToken == 1)
        #expect(next.result.tree == first.result.tree)
        #expect(next.result.frames == first.result.frames)
    }
    @Test func budgetIsOperationalAndOverflowSafe() {
        let result = LRTableRuntime.parse(["a"], table: table, stepLimit: 0)
        #expect(result.outcome == .looping)
        #expect(result.frames.last?.kind == .limit)
        #expect(result.diagnostics.isEmpty)
        #expect(table.recommendedStepLimit(tokenCount: Int.max) == 1_000_000)
    }
    @Test func recoveryKeepsOriginalCoordinates() throws {
        let deleted = LRTableRuntime.parse(["x", "a"], table: table, recovery: .init(maximumDiagnostics: 1))
        #expect(deleted.outcome == .accepted)
        #expect(deleted.tree?.children.first?.tokenRange == 1..<2)
        let inserted = LRTableRuntime.parse([], table: table, recovery: .init(maximumDiagnostics: 1, preferredInsertions: ["a"]))
        let missing = try #require(inserted.tree?.children.first)
        #expect(missing.tokenRange == 0..<0)
        let map = try ParseRecoverySourceMap(originalTokenRanges: [], endOfInputOffset: 2)
        let projection = try missing.syntaxTree(sourceMap: map)
        #expect(projection.origin == .recovered)
        #expect(projection.range == .init(2, 2))
    }
    @Test func emptyProductionKeepsItsEOFCaretAnchor() throws {
        let empty = LRRuntimeTable(terminals: ["$"],
            productions: [.init(identity: "e", lhs: "S", rhs: [])], cells: [
                .init(state: 0, symbol: "$", actions: [.reduce("e")]),
                .init(state: 0, symbol: "S", actions: [.goTo(1)]),
                .init(state: 1, symbol: "$", actions: [.accept])])
        let result = LRTableRuntime.parse([], table: empty)
        let tree = try #require(result.tree)
        #expect(tree.tokenRange == 0..<0)
        let map = try ParseRecoverySourceMap(originalTokenRanges: [], endOfInputOffset: 8)
        let projection = try tree.syntaxTree(sourceMap: map)
        #expect(projection.kind == "S")
        #expect(projection.range == .init(8, 8))
    }

    @Test func absentMetadataIsRejected() throws {
        let map = try ParseRecoverySourceMap(originalTokenRanges: [], endOfInputOffset: 0)
        #expect(throws: LRRuntimeProjectionError.missingOrInvalidTokenExtent) {
            try LRRuntimeNode(symbol: "S", children: []).syntaxTree(sourceMap: map)
        }
    }
    @Test func emptyCheckpointDoesNotCrashDiagnosticRendering() {
        let checkpoint = LRRuntimeCheckpoint(tokenIndex: 0, steps: 0, states: [], symbols: [], nodes: [], frameCount: 0)
        let result = LRTableRuntime.parse(["a"], table: table, resuming: checkpoint)
        #expect(result.frames.last?.kind == .error)
        #expect(result.frames.last?.stateStackDepth == 0)
    }
}
