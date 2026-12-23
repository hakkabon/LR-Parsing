/// Compact inspection actions. Operational failures retain their precise
/// LRRuntimeOutcome; the display trace groups their frames under `error`.
public enum LRRuntimeInspectionAction: String, Sendable {
    case shift, reduce, accept, error, reuse
}

public struct LRRuntimeInspectionEvent: Sendable, Equatable, Identifiable {
    public let id: Int
    public let action: LRRuntimeInspectionAction
    public let tokenIndex: Int
    public let state: Int
    public let detail: String
    public let stackDepth: Int

    public init(id: Int, action: LRRuntimeInspectionAction, tokenIndex: Int,
                state: Int, detail: String, stackDepth: Int) {
        self.id = id; self.action = action; self.tokenIndex = tokenIndex
        self.state = state; self.detail = detail; self.stackDepth = stackDepth
    }
}

/// A language-independent view of one completed native execution. Construct it
/// once per inspection request; it owns no parser, cache or source projection.
/// The synthetic reuse marker is display-only and never counts as native work.
public struct LRRuntimeInspection: Sendable, Equatable {
    public let accepted: Bool
    public let consumedTokenCount: Int
    public let configurationCount: Int
    public let maximumFrontierSize: Int
    public let trace: [LRRuntimeInspectionEvent]

    public init(_ result: LRRuntimeResult) {
        self.init(result: result, resumedAtToken: 0, reusedStateCount: 0)
    }

    public init(_ execution: LRIncrementalRuntimeResult) {
        self.init(result: execution.result, resumedAtToken: execution.resumedAtToken,
                  reusedStateCount: execution.reusedStateCount)
    }

    private init(result: LRRuntimeResult, resumedAtToken: Int, reusedStateCount: Int) {
        var events = result.frames.enumerated().map { index, frame in
            let action: LRRuntimeInspectionAction = switch frame.kind {
            case .shift: .shift
            case .reduce: .reduce
            case .accept: .accept
            case .unknown, .error, .recovery, .conflict, .limit: .error
            }
            return LRRuntimeInspectionEvent(id: index + 1, action: action,
                tokenIndex: frame.tokenIndex ?? 0, state: frame.state,
                detail: frame.action, stackDepth: frame.stateStackDepth)
        }
        if resumedAtToken > 0 {
            let checkpoint = result.checkpoints.first { $0.tokenIndex == resumedAtToken }
            events.insert(.init(id: 0, action: .reuse, tokenIndex: resumedAtToken,
                state: checkpoint?.states.last ?? 0, detail: "native LR stack checkpoint",
                stackDepth: reusedStateCount), at: 0)
        }
        trace = events
        accepted = result.outcome == .accepted
        consumedTokenCount = result.frames.lazy.filter { $0.kind == .shift }
            .compactMap { $0.tokenIndex.map { $0 + 1 } }.max() ?? 0
        configurationCount = result.frames.count
        maximumFrontierSize = result.frames.lazy.map(\.stateStackDepth).max() ?? 0
    }
}
