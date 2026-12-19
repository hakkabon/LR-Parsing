# Native runtime artifacts

Changes are based on published LR-Parsing 0.8.2, commit a437134.

Native nodes retain original significant-token extents; inserted terminals are
zero-width. `syntaxTree(sourceMap:terminalKind:)` uses an identity source map over
original tokens, rejecting absent metadata instead of inventing source offsets.
Empty productions retain boundary anchors, including EOF. Reused nodes are mapped
through current source coordinates after trivia or lexeme-width edits.

Frames expose typed kinds and execution cursor indices. Clients need not parse
human-readable action text. Checkpoint replay preserves this metadata. Replayed
prefix frames are retained history; reused/rebuilt work is reported separately.

`recommendedStepLimit(tokenCount:)` is a bounded heuristic capped at one million
steps, with overflow-safe arithmetic. It is not a completeness guarantee for
arbitrary grammars. Exhaustion is `.looping` with a `.limit` frame, not a syntax
repair. The runtime's existing default remains 1,000 steps.

PL/0 projects a single native execution for both cold and warm LR artifacts.
Its reference editing CST, recovery, semantics and compiler remain unchanged.

Release candidates: LR-Parsing 0.8.3 followed by PL0-LanguageKit 0.18.2.
Parser 0.12.4 is already published. ModEdit retains local candidate overrides;
its public pins remain unchanged. Nothing is committed or published here.
