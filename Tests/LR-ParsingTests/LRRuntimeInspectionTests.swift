import IncrementalParsing
import Testing
@testable import LR_Parsing

@Suite("Native LR inspection projection")
struct LRRuntimeInspectionTests {
    private let table = LRRuntimeTable(
        terminals: ["a", "b", "c", "$"],
        productions: [.init(identity: "1", lhs: "S", rhs: ["a", "b"]),
                      .init(identity: "2", lhs: "S", rhs: ["a", "c"])],
        cells: [.init(state: 0, symbol: "a", actions: [.shift(1)]),
                .init(state: 0, symbol: "S", actions: [.goTo(4)]),
                .init(state: 1, symbol: "b", actions: [.shift(2)]),
                .init(state: 1, symbol: "c", actions: [.shift(3)]),
                .init(state: 2, symbol: "$", actions: [.reduce("1")]),
                .init(state: 3, symbol: "$", actions: [.reduce("2")]),
                .init(state: 4, symbol: "$", actions: [.accept])])

    @Test func structuredKindsAndLegacyDefaultsKeepExactDisplayValues() {
        let kinds: [LRRuntimeFrame.Kind] = [.shift, .reduce, .accept, .unknown,
                                          .error, .recovery, .conflict, .limit]
        let frames = kinds.enumerated().map { index, kind in
            LRRuntimeFrame(stack: Array(repeating: "I0", count: index * 2 + 1),
                remainingInput: [], action: "opaque detail \(index)", state: index,
                kind: kind, tokenIndex: index == 3 ? nil : index)
        }
        let result = LRRuntimeResult(tree: nil, frames: frames, outcome: .accepted,
            diagnostics: [], checkpoints: [])
        let view = LRRuntimeInspection(result)
        #expect(view.trace.map(\.action) == [.shift, .reduce, .accept, .error,
                                            .error, .error, .error, .error])
        #expect(view.trace.map(\.id) == Array(1...8))
        #expect(view.trace.map(\.tokenIndex) == [0, 1, 2, 0, 4, 5, 6, 7])
        #expect(view.trace.map(\.state) == Array(0...7))
        #expect(view.trace.map(\.stackDepth) == Array(1...8))
        #expect(view.trace.map(\.detail) == (0...7).map { "opaque detail \($0)" })
        #expect(view.accepted && view.consumedTokenCount == 1)
        #expect(view.configurationCount == 8 && view.maximumFrontierSize == 8)
        let empty = LRRuntimeInspection(LRRuntimeResult(tree: nil, frames: [],
            outcome: .rejected(message: "empty", expected: []), diagnostics: [], checkpoints: []))
        #expect(!empty.accepted && empty.trace.isEmpty)
        #expect(empty.consumedTokenCount == 0 && empty.configurationCount == 0 && empty.maximumFrontierSize == 0)
    }

    @Test func actualExecutionOutcomesKeepOperationalFailuresDistinct() {
        let accepted = LRTableRuntime.parse(["a", "b"], table: table)
        let rejected = LRTableRuntime.parse(["unknown"], table: table)
        let conflictTable = LRRuntimeTable(terminals: table.terminals, productions: table.productions,
            cells: [.init(state: 0, symbol: "a", actions: [.shift(1), .shift(2)])] + table.cells.dropFirst())
        let conflict = LRTableRuntime.parse(["a", "b"], table: conflictTable)
        let limited = LRTableRuntime.parse(["a", "b"], table: table, stepLimit: 1)
        #expect(accepted.outcome == .accepted)
        #expect(conflict.outcome == .conflict(state: 0, symbol: "a"))
        #expect(limited.outcome == .looping)
        #expect(LRRuntimeInspection(accepted).accepted)
        #expect(LRRuntimeInspection(accepted).consumedTokenCount == 2)
        for failed in [rejected, conflict, limited] {
            let view = LRRuntimeInspection(failed)
            #expect(!view.accepted && view.trace.last?.action == .error)
            #expect(view.configurationCount == failed.frames.count)
            #expect(view.trace.last?.detail == failed.frames.last?.action)
            #expect(!view.trace.contains { $0.action == .reuse })
        }
    }

    @Test func resumedTraceAddsOneMarkerWithoutCountingItAsParserWork() {
        let session = LRIncrementalRuntime()
        _ = session.parse(["a", "b"], table: table)
        let warm = session.parse(["a", "c"], table: table)
        let before = warm.result
        let view = LRRuntimeInspection(warm)
        let cold = LRRuntimeInspection(LRTableRuntime.parse(["a", "c"], table: table))
        #expect(warm.resumedAtToken == 1)
        #expect(view.trace.first == .init(id: 0, action: .reuse, tokenIndex: 1,
            state: 1, detail: "native LR stack checkpoint", stackDepth: warm.reusedStateCount))
        #expect(Array(view.trace.dropFirst()) == cold.trace)
        #expect(view.configurationCount == cold.configurationCount)
        #expect(view.configurationCount == view.trace.count - 1)
        #expect(view.consumedTokenCount == cold.consumedTokenCount)
        #expect(view.maximumFrontierSize == cold.maximumFrontierSize)
        #expect(warm.result == before)
        session.reset()
        #expect(!LRRuntimeInspection(session.parse(["a", "c"], table: table)).trace.contains { $0.action == .reuse })
    }

    @Test func missingLegacyCheckpointKeepsConservativeStateFallback() {
        let raw = LRRuntimeResult(tree: nil, frames: [], outcome: .accepted,
            diagnostics: [], checkpoints: [])
        let execution = LRIncrementalRuntimeResult(result: raw, resumedAtToken: 2,
            reusedFrameCount: 0, reusedStateCount: 5,
            artifactIdentity: .init(id: "inspection-test", revision: 0, fingerprint: "test"),
            evidence: .init(strategy: .full))
        let view = LRRuntimeInspection(execution)
        #expect(view.trace == [.init(id: 0, action: .reuse, tokenIndex: 2, state: 0,
            detail: "native LR stack checkpoint", stackDepth: 5)])
        #expect(view.accepted && view.configurationCount == 0 && view.consumedTokenCount == 0)
        #expect(view.maximumFrontierSize == 0)
    }
}
