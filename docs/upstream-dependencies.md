# Upstream Dependencies & PR Inventory

This document tracks the upstream changes that the `core-driver-split`, `completion`, and `project-model` language server branches rely on, along with their blocking status.

## 1. `hylo-new` (pinned via `tothambrus11/hylo-new` `lsp-integration`, tag `lsp-integration-v8`; summary in `tothambrus11/hylo-new#23`)

### Blocking (required for correctness, WebAssembly, or sound completion)

| Branch / Concern | Upstream / Fork PR | Status | Notes |
|---|---|---|---|
| `no-new-on-ill-typed-qualification` | `hylo-lang/hylo-new#712` | **Merged upstream** | Stops typing `new` on ill-typed qualifications. |
| `wasm-smoke-test-stack` | `hylo-lang/hylo-new#720` | **Merged upstream** | Links the front-end Wasm smoke test with an 8 MiB stack. |
| `member-import-visibility` | `hylo-lang/hylo-new#721` | **Merged upstream** | Enables `MemberImportVisibility` in `Package.swift`. |
| `reject-static-variable-on-instance` | `hylo-lang/hylo-new#719` | **Open upstream** | Rejects selecting static variables on instances. |
| `enumerate-names-and-members` | `tothambrus11/hylo-new#44` | **Draft PR on fork** | Enumerates visible names and selectable members, looks up members by name (`members(named:of:visibleFrom:)`), makes these queries public on `Typer` so one typer answers a whole completion request, omits parser-synthesized variables, and guards `cache.sourceToImports[f.offset]` / `cache.sourceToExtensions[f.offset]` on `f.module == module`. |
| `infer-argument-expected-types` | `tothambrus11/hylo-new#45` | **Draft PR on fork** | Infers expected argument types across overloads; solutions are pruned on penalties as in type checking. |
| `implicit-qualification-from-context` | `tothambrus11/hylo-new#43` | **Draft PR on fork** | Infers implicit qualifications (`.m`) from context. |
| `known-implementation-query` | `tothambrus11/hylo-new#41` | **Draft PR on fork** | Queries witness tables without trapping on ill-formed conformances (`implementations(maybeDefinedBy:)`, public `WitnessTable.member(implementing:)`). |
| `diagnose-unqualified-new` | `tothambrus11/hylo-new#42` | **Draft PR on fork** | Diagnoses bare `new` instead of trapping in `Typer`. |
| `frontend-with-foundation-essentials` | `hylo-lang/hylo-new` (`v0.0.11`) | **Merged upstream** | Keeps `FrontEnd` linking with `FoundationEssentials` only, makes `Program.assignScopes(_:)` synchronous, and pins `hylo-lang/BigInt` + `Archivist` main. |

### Non-blocking / Defensive `hylo-new` Issues

| Branch / Concern | Status | Notes |
|---|---|---|
| `typer-cache-resize-safety` (`tothambrus11/hylo-new#46`) | **Draft PR on fork** | Checks `moduleToIdentifierToDeclaration.count` and `sourceToImports.count` in `Typer.init` and rebuilds `Memos` if counts differ (with unit tests in `TyperCacheTests.swift`). |
| Errored-dependency lazy typing (`Typer.swift:1287`) | **Open to verify upstream** | `assert(d.module == module, "dependency is not typed")` is debug-only and compiles out in release/Wasm builds. Needs a debug+release property test confirming typing a dependent of a module with errors never traps or mutates the dependency module. |
| Archive format versioning (`VariableDeclaration.swift`, `Driver.swift:375-381`) | **Non-blocking** | `hylo-new` does not yet version `.hylomodule` archive layouts; adding `isSynthesized` to `VariableDeclaration` shifts its binary layout for pre-existing disk caches. |
| `memoize-inapplicable-extensions` (performance) | **Non-blocking** (see `notes/rework/completion-performance.md`) | ~3× typing speedup by memoizing `nil` results in `Typer.applies(_:to:in:)`. |

## 2. External Swift Dependencies (Workarounds Removable Once Upstreamed)

| Package | Needed Upstream / Fork Change | Blocking? | Current Workaround |
|---|---|---|---|
| `ChimeHQ/LanguageServerProtocol` | Add `workspace/diagnostic`, `workspace/diagnostic/refresh`, `workspace.diagnostics.refreshSupport`, public `Unregistration.init`, and fix `unregisterations` JSON key spelling (LSP 3.17). Also WASI patches (`hylo-lang/LanguageServerProtocol#1`). | **Non-blocking** (WASI patches are blocking for Wasm builds) | `DataChannel+Bypass.swift` in `hylo-language-server` and `WorkspaceDiagnostic.swift` in core; `isDiagnosticRefreshSupported` currently approximates `workspace.diagnostics.refreshSupport` via `textDocument?.diagnostic != nil`. |
| `ChimeHQ/LanguageServer` | Dispatch `workspace/diagnostic` requests and support sending `workspace/diagnostic/refresh` and `client/unregisterCapability`. | **Non-blocking** | `DataChannel+Bypass.swift` intercepts and sends these messages around `LanguageServer`. |
| `ChimeHQ/JSONRPC` | Guard stdio data channel on Dispatch availability (`hylo-lang/JSONRPC#1`). | **Blocking for Wasm** | Draft PR on `hylo-lang/JSONRPC#1`. |
| `attaswift/BigInt` | Depend on `FoundationEssentials` only (`attaswift/BigInt#144`). | **Resolved via `hylo-lang/BigInt`** | Upstream `hylo-new` (`v0.0.11`) already pins `hylo-lang/BigInt` (`ddf7f7e9`). |
