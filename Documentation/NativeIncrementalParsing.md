# Phase 10: Native LR adoption

Phase 10 makes deterministic LR checkpoint reuse a first-class implementation
of the shared incremental-parsing contracts. LR stack, symbol, and partial-tree
state remain private to LR-Parsing; the shared package receives only snapshots,
transitions, stable artifact identity, and parser-neutral operational evidence.

## Reuse boundary

`LRIncrementalRuntime` records a checkpoint immediately after every shifted
token. A checkpoint contains the consumed token index, execution step, complete
LR state and symbol stacks, partial syntax-node stack, and trace-frame boundary.
For a later token stream, the runtime resumes at the newest checkpoint at or
before the unchanged token prefix. Reductions at that cursor are replayed
because they depend on the new lookahead.

Checkpoint zero is deliberately treated as a full execution: it contains no
useful prior work. Reuse is also rejected when the table changes, the previous
execution rejected, recovered, conflicted, or looped, or either execution uses
a forced conflict decision. In each case the normal runtime starts at state zero
and reports a stable fallback reason.

With recovery disabled, unknown-terminal rejection occurs in the runtime's
global input preflight before any stack instruction executes. That path also
reports a fallback instead of claiming that a selected checkpoint was used.

## Shared evidence

Every result carries:

- an exact, deterministic, process-stable runtime-table identity;
- full, incremental, or fallback execution strategy;
- resident LR stack entries reused and rebuilt;
- trace frames reused and rebuilt;
- the engine-specific fallback reason when reuse was unsafe.

The runtime continues using its full structural table identity for the actual
reuse decision. The public fingerprint is evidence for clients and experiment
correlation, not a substitute for engine validation.

## Session adapter

`LRIncrementalParser` conforms to `IncrementalParsing.IncrementalParser` and
accepts a caller-owned tokenizer. This keeps language rules out of LR-Parsing.
The convenience whitespace tokenizer exists for table-level experiments only.
When a caller withholds either the previous result or the exact `SourceChange`,
the adapter resets and performs a full parse as required by the shared contract.

## Correctness gate

Differential campaigns construct a fresh LR parser at every source revision and
compare complete runtime results—tree, trace, outcome, diagnostics, and native
checkpoints—with the stateful execution. Targeted tests also cover artifact
replacement, invalid prior results, forced decisions, explicit full replacement,
and truthful operational evidence.

## Runtime inspection

`LRRuntimeInspection` accepts either an `LRRuntimeResult` or an
`LRIncrementalRuntimeResult`. It projects their existing data without parsing,
changing a runtime cache, or reconstructing source text. Keep the full runtime
outcome alongside this display view: conflict, rejection and budget exhaustion
remain distinct even though their display actions normalize to `error`.

```swift
let execution = session.parse(tokens, table: table)
let inspection = LRRuntimeInspection(execution)
let rows = inspection.trace
```

Native frames have display IDs starting at 1. Incremental results with a positive
resumed token get one leading `reuse` marker with ID 0, checkpoint state (or the
legacy fallback 0), reused-state depth and the resumed token index. This marker
is not another parser frame and never increases `configurationCount`.

The recognition statistics preserve the existing runtime inspection convention:
acceptance comes from the outcome; consumed count is the greatest shifted cursor
plus one (or zero); configuration count is the native frame count; and
`maximumFrontierSize` is the maximum LR state-stack depth (or zero). These cursor
and stack units are not UTF-16 offsets or projected CST-node counts. Recovery
coordinates remain owned by runtime/source-mapping APIs. Unknown legacy frames
are displayed as errors, without interpreting their human-readable action text.

`LRRuntimeInspectionEvent` is a shared display value, not a second runtime-frame
hierarchy. PL/0 keeps its public trace spellings as aliases and retains ownership
of source/token-name projection and its combined multi-engine artifact.

Release validation passes **11 XCTest tests and 133 Swift Testing tests**.
Inspection regressions cover every structured frame kind, legacy missing cursor
and checkpoint data, actual acceptance/rejection/conflict/budget outcomes, and
cold/resumed trace identity without counting the synthetic marker as parser work.
The PL/0 adopter passes 249 release tests plus its optimized stdio workflow,
including public aliases, unchanged evidence units and invalid-source reset.
