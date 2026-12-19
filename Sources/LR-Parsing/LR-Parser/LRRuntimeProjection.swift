import IncrementalParsing
import Parser

public enum LRRuntimeProjectionError: Error, Sendable, Equatable {
    case missingOrInvalidTokenExtent
}
public extension LRRuntimeNode {
    /// Use original token coordinates, including zero-width recovery/epsilon anchors.
    /// Legacy nodes without extents cannot safely supply source positions.
    func syntaxTree(sourceMap: ParseRecoverySourceMap,
                    terminalKind: (String) -> String = { $0 }) throws -> LanguageSyntaxNode<String> {
        guard let tokenRange, let range = sourceMap.sourceRange(
            leftExtent: tokenRange.lowerBound, rightExtent: tokenRange.upperBound) else {
            throw LRRuntimeProjectionError.missingOrInvalidTokenExtent
        }
        return LanguageSyntaxNode(kind: productionIdentity == nil ? terminalKind(symbol) : symbol,
            range: range, origin: isMissing ? .recovered : .source,
            children: try children.map { try $0.syntaxTree(sourceMap: sourceMap, terminalKind: terminalKind) })
    }
}
public extension LRRuntimeTable {
    /// Bounded heuristic budget, not a completeness guarantee. Exhaustion is operational.
    func recommendedStepLimit(tokenCount: Int) -> Int {
        let cap = 1_000_000
        let count = min(cap, max(0, tokenCount)) + 1
        let cost = max(16, min(cap / 4, productions.count) * 4)
        return max(1_000, min(cap, count > cap / cost ? cap : count * cost))
    }
}
