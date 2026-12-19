import Foundation
import IncrementalParsing
import Grammar

/// Evidence produced by an incremental LR execution.
public struct LRIncrementalRuntimeResult: Sendable {
    public let result: LRRuntimeResult
    public let resumedAtToken: Int
    public let reusedFrameCount: Int
    public let reusedStateCount: Int
    public let reusedNodeCount: Int
    public let artifactIdentity: IncrementalArtifactIdentity
    public let evidence: IncrementalExecutionEvidence
    public let grammarTransition: GrammarEngineTransition?

    public init(
        result: LRRuntimeResult,
        resumedAtToken: Int,
        reusedFrameCount: Int,
        reusedStateCount: Int = 0,
        reusedNodeCount: Int = 0,
        artifactIdentity: IncrementalArtifactIdentity,
        evidence: IncrementalExecutionEvidence,
        grammarTransition: GrammarEngineTransition? = nil
    ) {
        self.result = result
        self.resumedAtToken = resumedAtToken
        self.reusedFrameCount = reusedFrameCount
        self.reusedStateCount = reusedStateCount
        self.reusedNodeCount = reusedNodeCount
        self.artifactIdentity = artifactIdentity
        self.evidence = evidence
        self.grammarTransition = grammarTransition
    }

    /// Compatibility initializer for clients that constructed the Phase 6
    /// result directly. Runtime-produced values always carry exact identity.
    @available(*, deprecated, message: "Use runtime-produced results with exact artifact identity and evidence.")
    public init(
        result: LRRuntimeResult,
        resumedAtToken: Int,
        reusedFrameCount: Int
    ) {
        self.init(
            result: result,
            resumedAtToken: resumedAtToken,
            reusedFrameCount: reusedFrameCount,
            artifactIdentity: .init(
                id: "lr.runtime-table.unspecified",
                revision: 0,
                fingerprint: "unspecified"),
            evidence: .init(
                strategy: resumedAtToken > 0 ? .incremental : .full,
                measurements: [.init(
                    dimension: .init(rawValue: "lrTraceFrames"),
                    reused: reusedFrameCount,
                    rebuilt: max(0, result.frames.count - reusedFrameCount),
                    strategy: "prefix-replay")]))
    }
}

public extension LRParser {
    /// Exports the generated automaton into the canonical runtime table used
    /// by `LRIncrementalRuntime`. This is the adoption boundary for language
    /// packages: generated LR state stays owned by LR-Parsing.
    func incrementalRuntimeTable() -> LRRuntimeTable {
        let automaton = generate()
        let productions = automaton.productions
            .sorted { $0.identity < $1.identity }
            .map { artifact in
                LRRuntimeTable.Production(
                    identity: artifact.identity.rawValue,
                    lhs: artifact.production.goal.name,
                    rhs: artifact.production.rule.map(\.lrSymbolName))
            }

        struct CellKey: Hashable { let state: Int; let symbol: String }
        var actions: [CellKey: Set<LRRuntimeTable.Action>] = [:]
        var terminals = Set<String>(["$"])
        for (state, row) in automaton.actionTable {
            for (terminal, action) in row {
                let symbol = terminal.lrSymbolName
                terminals.insert(symbol)
                let runtimeAction: LRRuntimeTable.Action = switch action {
                case .shift(let target): .shift(target)
                case .reduce(let production): .reduce(production.lrArtifactID.rawValue)
                case .accept: .accept
                }
                actions[.init(state: state, symbol: symbol), default: []]
                    .insert(runtimeAction)
            }
        }
        for (state, row) in automaton.gotoTable {
            for (nonterminal, target) in row {
                actions[.init(state: state, symbol: nonterminal.name), default: []]
                    .insert(.goTo(target))
            }
        }
        func actionKey(_ action: LRRuntimeTable.Action) -> String {
            switch action {
            case .shift(let state): "0:\(state)"
            case .reduce(let production): "1:\(production)"
            case .accept: "2"
            case .goTo(let state): "3:\(state)"
            }
        }
        let cells = actions.map { key, values in
            LRRuntimeTable.Cell(
                state: key.state, symbol: key.symbol,
                actions: values.sorted { actionKey($0) < actionKey($1) })
        }.sorted { ($0.state, $0.symbol) < ($1.state, $1.symbol) }
        return LRRuntimeTable(
            terminals: terminals.sorted(), productions: productions, cells: cells,
            stateIdentities: Dictionary(uniqueKeysWithValues:
                automaton.states.map { ($0.id, $0.identity.rawValue) }),
            grammarFingerprint: incrementalGrammarFingerprint)
    }
}

extension LRRuntimeTable {
    /// Exact, deterministic identity of a persisted runtime table. The framed
    /// representation is intentionally retained rather than process-randomized
    /// `Hashable` output, so identity is stable across executions.
    public var incrementalArtifactIdentity: IncrementalArtifactIdentity {
        .init(
            id: "lr.runtime-table",
            revision: 0,
            fingerprint: stableIncrementalFingerprint)
    }

    private var stableIncrementalFingerprint: String {
        func frame(_ value: String) -> String { "\(value.utf8.count):\(value)" }
        func action(_ value: Action) -> String {
            switch value {
            case .shift(let state): return "shift:\(state)"
            case .reduce(let production): return "reduce:\(frame(production))"
            case .accept: return "accept"
            case .goTo(let state): return "goto:\(state)"
            }
        }
        let terminalPart = terminals.map(frame).joined()
        let productionPart = productions.map {
            frame($0.identity) + frame($0.lhs) + $0.rhs.map(frame).joined()
        }.joined(separator: "|")
        let cellPart = cells.map {
            "\($0.state):" + frame($0.symbol) + $0.actions.map(action).map(frame).joined()
        }.joined(separator: "|")
        let states = stateIdentities.sorted { $0.key < $1.key }.map {
            "\($0.key):\(frame($0.value))"
        }.joined(separator: "|")
        return "lr-runtime-table-v2;G\(frame(grammarFingerprint ?? "unbound"));T\(frame(terminalPart));P\(frame(productionPart));C\(frame(cellPart));S\(frame(states))"
    }
}

/// Owns the previous deterministic LR execution and resumes from the newest
/// checkpoint whose complete token prefix is unchanged.
///
/// Checkpoints contain the real LR state, symbol and syntax-node stacks. No
/// reductions are reconstructed by a client and no parser-external cache is
/// involved.
public final class LRIncrementalRuntime: @unchecked Sendable {
    private var previousTokens: [String] = []
    private var previousResult: LRRuntimeResult?
    private var previousTable: TableIdentity?
    private var previousWasForced = false

    public init() {}

    public func reset() {
        previousTokens = []
        previousResult = nil
        previousTable = nil
        previousWasForced = false
    }

    public func parse(
        _ tokens: [String],
        table: LRRuntimeTable,
        grammarChange: GrammarChangeSet? = nil,
        forcing forcedChoice: (state: Int, symbol: String, action: LRRuntimeTable.Action)? = nil,
        stepLimit: Int = 1_000,
        recovery: LRRuntimeRecovery = .disabled
    ) -> LRIncrementalRuntimeResult {
        let tableIdentity = TableIdentity(table)
        let artifactIdentity = table.incrementalArtifactIdentity
        let sourceArtifact = previousTable?.artifactIdentity
        var decision = reuseDecision(
            tableIdentity: tableIdentity,
            forcedChoice: forcedChoice,
            grammarChange: grammarChange)
        let knownTerminals = Set(table.terminals.filter { $0 != "$" })
        if decision.result != nil,
           recovery.maximumDiagnostics == 0,
           tokens.contains(where: { !knownTerminals.contains($0) }) {
            decision = .unavailable(.init(
                code: "lr.unknownTerminalPreflight",
                detail: "Unknown-terminal validation completes before the LR stack machine starts."))
        }
        let reusableResult = decision.result
        let commonPrefix = reusableResult == nil
            ? 0
            : zip(previousTokens, tokens).prefix { $0 == $1 }.count
        let candidate = reusableResult?.checkpoints
            .filter {
                $0.tokenIndex <= commonPrefix && $0.steps < stepLimit
                    && decision.canRelocate(states: $0.states)
            }
            .max { $0.tokenIndex < $1.tokenIndex }

        // Checkpoint zero represents a clean parse, not useful state reuse.
        let checkpoint: LRRuntimeCheckpoint?
        if let candidate, candidate.tokenIndex > 0 {
            checkpoint = decision.relocated(candidate)
        } else {
            checkpoint = nil
        }
        let prefixFrames: [LRRuntimeFrame]
        if let checkpoint, let reusableResult {
            let newInput = tokens + ["$"]
            let oldInputCount = previousTokens.count + 1
            prefixFrames = reusableResult.frames.prefix(checkpoint.frameCount).map { frame in
                let consumed = max(0, oldInputCount - frame.remainingInput.count)
                return .init(
                    stack: frame.stack,
                    remainingInput: consumed <= newInput.count
                        ? Array(newInput.dropFirst(consumed)) : [],
                    action: frame.action,
                    state: decision.relocated(state: frame.state),
                    symbol: frame.symbol,
                    productionIdentity: frame.productionIdentity, kind: frame.kind, tokenIndex: frame.tokenIndex)
            }
        } else {
            prefixFrames = []
        }

        let parsed = LRTableRuntime.parse(
            tokens,
            table: table,
            forcing: forcedChoice,
            stepLimit: stepLimit,
            recovery: recovery,
            resuming: checkpoint,
            prefixFrames: prefixFrames
        )
        let result: LRRuntimeResult
        if let checkpoint, let reusableResult {
            result = .init(
                tree: parsed.tree,
                frames: parsed.frames,
                outcome: parsed.outcome,
                diagnostics: parsed.diagnostics,
                recoveryEdits: parsed.recoveryEdits,
                checkpoints: reusableResult.checkpoints.filter {
                    $0.tokenIndex < checkpoint.tokenIndex
                } + parsed.checkpoints)
        } else {
            result = parsed
        }
        var evidence = executionEvidence(
            decision: decision,
            checkpoint: checkpoint,
            prefixFrames: prefixFrames,
            result: result)

        let requestedGrammarMeasurement = grammarChange.map { change in
            ReuseMeasurement(
                dimension: .grammarProductions,
                reused: change.retainedProductionIDs.count,
                rebuilt: change.addedProductionIDs.count,
                removed: change.removedProductionIDs.count,
                strategy: decision.isGrammarIncremental
                    ? "stable-lr-state-correspondence"
                    : "grammar-transition-restart")
        }
        if sourceArtifact?.fingerprint != artifactIdentity.fingerprint,
           let requestedGrammarMeasurement,
           !evidence.measurements.contains(where: {
               $0.dimension == .grammarProductions
           }) {
            evidence = .init(
                strategy: evidence.strategy, fallback: evidence.fallback,
                measurements: evidence.measurements + [requestedGrammarMeasurement])
        }

        let grammarTransition: GrammarEngineTransition?
        if let change = grammarChange, let sourceArtifact,
           sourceArtifact.fingerprint != artifactIdentity.fingerprint,
           evidence.measurements.contains(where: {
               $0.dimension == .grammarProductions
           }) {
            grammarTransition = GrammarEngineTransition(
                engineID: "lr", sourceArtifact: sourceArtifact,
                targetArtifact: artifactIdentity,
                appliedIncrementally: decision.isGrammarIncremental
                    && evidence.strategy == .incremental,
                requiresRetokenization: change.requiresRetokenization,
                evidence: evidence)
        } else {
            grammarTransition = nil
        }

        previousTokens = tokens
        previousResult = result
        previousTable = tableIdentity
        previousWasForced = forcedChoice != nil
        return .init(
            result: result,
            resumedAtToken: checkpoint?.tokenIndex ?? 0,
            reusedFrameCount: prefixFrames.count,
            reusedStateCount: checkpoint?.states.count ?? 0,
            reusedNodeCount: checkpoint?.nodes.count ?? 0,
            artifactIdentity: artifactIdentity,
            evidence: evidence,
            grammarTransition: grammarTransition
        )
    }

    private func reuseDecision(
        tableIdentity: TableIdentity,
        forcedChoice: (state: Int, symbol: String, action: LRRuntimeTable.Action)?,
        grammarChange: GrammarChangeSet?
    ) -> ReuseDecision {
        guard let previousTable, let previousResult else { return .initial }
        guard forcedChoice == nil else {
            return .unavailable(.init(
                code: "lr.forcedChoice",
                detail: "A forced conflict choice requires execution from the initial state."))
        }
        guard !previousWasForced else {
            return .unavailable(.init(
                code: "lr.previousForcedChoice",
                detail: "State produced by a forced conflict choice is not a reusable deterministic baseline."))
        }
        guard previousResult.diagnostics.isEmpty,
              previousResult.outcome == .accepted else {
            return .unavailable(.invalidPreviousResult)
        }
        if previousTable != tableIdentity {
            guard let grammarChange,
                  previousTable.grammarFingerprint == grammarChange.sourceFingerprint,
                  tableIdentity.grammarFingerprint == grammarChange.targetFingerprint,
                  !grammarChange.requiresRetokenization else {
                return .unavailable(.incompatibleArtifact)
            }
            let targetByIdentity = Dictionary(uniqueKeysWithValues:
                tableIdentity.stateIdentities.map { ($0.value, $0.key) })
            let mapping = Dictionary(uniqueKeysWithValues:
                previousTable.stateIdentities.compactMap { state, identity in
                    targetByIdentity[identity].map { (state, $0) }
                })
            guard !mapping.isEmpty else {
                return .unavailable(.incompatibleArtifact)
            }
            return .candidate(
                previousResult, stateMapping: mapping,
                grammarMeasurement: .init(
                    dimension: .grammarProductions,
                    reused: grammarChange.retainedProductionIDs.count,
                    rebuilt: grammarChange.addedProductionIDs.count,
                    removed: grammarChange.removedProductionIDs.count,
                    strategy: "stable-lr-state-correspondence"))
        }
        return .candidate(
            previousResult, stateMapping: nil, grammarMeasurement: nil)
    }

    private func executionEvidence(
        decision: ReuseDecision,
        checkpoint: LRRuntimeCheckpoint?,
        prefixFrames: [LRRuntimeFrame],
        result: LRRuntimeResult
    ) -> IncrementalExecutionEvidence {
        let rebuiltFrames = max(0, result.frames.count - prefixFrames.count)
        let reusedStates = checkpoint?.states.count ?? 0
        let rebuiltStates = max(
            0, (result.checkpoints.last?.states.count ?? 0) - reusedStates)
        var measurements: [ReuseMeasurement] = [
            .init(
                dimension: .parserStates,
                reused: reusedStates,
                rebuilt: rebuiltStates,
                strategy: "resident-lr-stack-entries"),
            .init(
                dimension: .init(rawValue: "lrTraceFrames"),
                reused: prefixFrames.count,
                rebuilt: rebuiltFrames,
                strategy: "prefix-replay")
        ]
        if let grammarMeasurement = decision.grammarMeasurement {
            measurements.append(grammarMeasurement)
        }
        if checkpoint != nil {
            return .init(strategy: .incremental, measurements: measurements)
        }
        switch decision {
        case .initial:
            return .init(strategy: .full, measurements: measurements)
        case .candidate:
            return .init(
                strategy: .fallback,
                fallback: .missingCheckpoint,
                measurements: measurements)
        case .unavailable(let reason):
            return .init(
                strategy: .fallback,
                fallback: reason,
                measurements: measurements)
        }
    }

    private enum ReuseDecision {
        case initial
        case candidate(
            LRRuntimeResult,
            stateMapping: [Int: Int]?,
            grammarMeasurement: ReuseMeasurement?)
        case unavailable(IncrementalFallbackReason)

        var result: LRRuntimeResult? {
            if case .candidate(let result, _, _) = self { return result }
            return nil
        }

        var grammarMeasurement: ReuseMeasurement? {
            if case .candidate(_, _, let measurement) = self { return measurement }
            return nil
        }

        var isGrammarIncremental: Bool { grammarMeasurement != nil }

        func canRelocate(states: [Int]) -> Bool {
            guard case .candidate(_, let mapping?, _) = self else { return true }
            return states.allSatisfy { mapping[$0] != nil }
        }

        func relocated(state: Int) -> Int {
            guard case .candidate(_, let mapping?, _) = self else { return state }
            return mapping[state] ?? state
        }

        func relocated(_ checkpoint: LRRuntimeCheckpoint) -> LRRuntimeCheckpoint {
            .init(
                tokenIndex: checkpoint.tokenIndex, steps: checkpoint.steps,
                states: checkpoint.states.map(relocated(state:)),
                symbols: checkpoint.symbols, nodes: checkpoint.nodes,
                frameCount: checkpoint.frameCount)
        }
    }

    private struct TableIdentity: Hashable {
        let terminals: [String]
        let productions: [LRRuntimeTable.Production]
        let cells: [LRRuntimeTable.Cell]
        let stateIdentities: [Int: String]
        let grammarFingerprint: String?
        let artifactIdentity: IncrementalArtifactIdentity
        init(_ table: LRRuntimeTable) {
            terminals = table.terminals
            productions = table.productions
            cells = table.cells
            stateIdentities = table.stateIdentities
            grammarFingerprint = table.grammarFingerprint
            artifactIdentity = table.incrementalArtifactIdentity
        }
    }
}

public enum LRIncrementalParserError: Error, Equatable, Sendable {
    case transitionDoesNotProduceSnapshot
}

/// Shared-contract adapter around the native checkpoint runtime. Tokenization
/// remains caller-owned so the LR engine does not acquire a language policy.
public struct LRIncrementalParser: IncrementalParser, Sendable {
    public typealias Tokenizer = @Sendable (SourceSnapshot) throws -> [String]

    private let table: LRRuntimeTable
    private let tokenizer: Tokenizer
    private let stepLimit: Int
    private let recovery: LRRuntimeRecovery
    private var runtime = LRIncrementalRuntime()

    public init(
        table: LRRuntimeTable,
        stepLimit: Int = 1_000,
        recovery: LRRuntimeRecovery = .disabled,
        tokenizer: @escaping Tokenizer
    ) {
        self.table = table
        self.stepLimit = stepLimit
        self.recovery = recovery
        self.tokenizer = tokenizer
    }

    /// Convenience for token-oriented experiments whose terminals are
    /// separated by Unicode whitespace.
    public init(
        whitespaceSeparated table: LRRuntimeTable,
        stepLimit: Int = 1_000,
        recovery: LRRuntimeRecovery = .disabled
    ) {
        self.init(table: table, stepLimit: stepLimit, recovery: recovery) {
            $0.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
    }

    public mutating func parse(
        _ snapshot: SourceSnapshot,
        previous: LRIncrementalRuntimeResult?,
        change: SourceChange?
    ) throws -> LRIncrementalRuntimeResult {
        if let change, change.after != snapshot {
            throw LRIncrementalParserError.transitionDoesNotProduceSnapshot
        }
        // Reuse requires both the prior public result and its exact transition.
        // Withholding either is the shared contract's explicit full-parse path.
        if previous == nil || change == nil { runtime.reset() }
        return runtime.parse(
            try tokenizer(snapshot),
            table: table,
            stepLimit: stepLimit,
            recovery: recovery)
    }
}
