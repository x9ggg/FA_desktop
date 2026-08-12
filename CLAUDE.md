# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

FA_desktop (product name "Finance Agent") is a macOS desktop app: a price-action AI decision-support
tool for discretionary traders. It reads K-line (candlestick) data from a confirmed market-data provider,
sends structured numeric tables and pre-computed geometric features (never screenshots/images) to an LLM
for a two-stage analysis (market diagnosis → trading decision), overlays entry/stop/take-profit reference
levels on the chart, and supports free-form follow-up questions after analysis. It never connects to a
broker and never places orders — output is analysis only.

Swift 6 + SwiftUI, macOS 14+, **zero third-party dependencies** (pure SwiftPM + system frameworks:
SwiftUI/AppKit/Foundation/Security).

## Essential docs — read before non-trivial work

- **`docs/DEV.md`** (Chinese) — the primary engineering reference: architecture layers, data flow,
  cross-layer contracts, mandatory business invariants, extension points ("how to add a provider/sidebar
  page"), full module map with per-file responsibilities, provider capability matrix, self-test coverage,
  and performance gotchas already hit once. Read it before touching `AI/`, `Data/`, or `ViewModels/`.
- **`CONTEXT.md`** — domain glossary (English) defining terms like Analysis Conclusion, Reference Trading
  Plan, Market Data Provider, Provider Trust Tier, Analysis Run, Calibration Cohort. Use these terms
  exactly; don't drift to synonyms the glossary avoids.
- **`docs/adr/`** — ~59 ADRs recording binding product/architecture decisions (plan lifecycle, provider
  trust tiers, trace immutability, replay semantics, calibration rules, etc.). Read ADRs relevant to the
  area you're changing; if a change would contradict one, flag it explicitly rather than silently
  overriding it.
- **`README.md`** (Chinese) — user-facing product documentation (UI walkthrough, shortcuts, terminology
  for end users). Useful for understanding what a feature is supposed to look like from the outside.
- **`AGENTS.md`** → `docs/agents/` — per-repo conventions the engineering skills read: where issues are
  tracked (`issue-tracker.md`), the triage label vocabulary (`triage-labels.md`), and how to consume the
  domain docs (`domain.md`). These live only in `AGENTS.md`, not duplicated here.

`docs/DEV.md`'s module map predates some newer files (multi-provider market data in `Data/Providers/`,
`ForecastConflict.swift`, `MarketCycleClassifier.swift`, `ModelComparison.swift`, `PlanReplayEngine.swift`,
`ReferencePlanContract.swift`, `DataQualityGate.swift`, `IntervalDerivation.swift`,
`MarketDataCoordination.swift`, `MarketSeriesIdentity.swift`, `TradingCalendar.swift`, and several
`Records/` files) — check ADRs 0040+ for the multi-provider and replay/calibration design these implement.

## Commands

```bash
swift build                          # debug build
swift run FinanceAgent               # build + launch (fastest dev loop)
swift run FinanceAgent --selftest    # 23 offline core-logic self-checks, no network, seconds
swift test                           # run the XCTest suite in Tests/FinanceAgentTests
swift test --filter TestClassName    # run a single test file/class
swift test --filter TestClassName/testMethodName   # run a single test method
./Scripts/build_app.sh release       # release build → hand-assembled .app → ad-hoc codesign → dist/
```

Before considering any change to `AI/`, `Data/`, or invariant-related code done, run
`swift run FinanceAgent --selftest` — all 23 checks must pass.

Gotchas:
- **Don't run `swift build` concurrently in the background** while doing other work. SwiftPM's `.build`
  holds a build lock; parallel builds corrupt `DerivedSources/resource_bundle_accessor.swift` ("missing
  inputs"). Fix by `touch Package.swift` to force re-planning.
- `swift test` (XCTest, in `Tests/FinanceAgentTests/`) and `--selftest` (`Sources/FinanceAgent/Util/SelfTest.swift`)
  are separate and cover different things — formal/offline-fixture tests vs. fast startup-path sanity
  checks. New XCTest cases go in the matching test file; if a case needs to run at startup too, also
  register it in `runSelfTests()`.
- `Scripts/build_app.sh` hand-builds the `.app` bundle (no `xcodebuild`): copies the binary + SwiftPM
  resource bundle, writes `Info.plist`, ad-hoc `codesign`s. Bundle ID / version live in that script.

## Architecture (see `docs/DEV.md` §二/三 for full detail and diagrams)

Three layers, one-directional data flow, connected only through a handful of contract types:

```
Views (SwiftUI)  ⇄  ViewModels (@MainActor orchestration)  →  Data (actor) / AI (orchestration + LLM client)  →  Records (disk)
```

- **Data** (`Data/`): market-data provider abstraction. `MarketDataSource` is the pull-model protocol
  (`connect/subscribe/latestSnapshot(n)/unsubscribe/setExchange`) — ViewModels depend only on this
  protocol, so swapping/adding a provider never touches UI. Multiple REST-polling providers (Eastmoney,
  Tencent, Sina, Binance) plus a self-implemented TradingView WebSocket client
  (`TradingViewClient.swift`) coexist; providers are never merged or auto-failed-over (ADR-0041) —
  switching providers is an explicit user action that expires the current Reference Trading Plan.
- **AI** (`AI/`): the two-stage orchestrator (`TwoStageOrchestrator.swift`) runs preflight data-gate →
  stage 1 (market diagnosis, streamed) → validation/normalization → strategy routing → stage 2 (trading
  decision, streamed, prefix-chained on DeepSeek) → validation/normalization → disk write. Provider
  capability differences (thinking-mode dialect, max-token field, prefix-cache support) are centralized in
  `ProviderProfile.swift`.
- **ViewModels** (`ViewModels/`): `WorkbenchViewModel` is the global `@MainActor` orchestration hub
  (connect/subscribe/refresh loop, close-wait countdown, analysis lifecycle side effects). Model JSON →
  UI parsing happens in exactly one place: `AnalysisPresentation.swift` — if a model output field name
  changes, that's the only file to touch.
- **Records** (`Records/`): analysis traces and follow-ups are written immutably (ADR-0005, ADR-0025);
  API keys are recursively masked before any disk write or log (`Util/MaskSecret` equivalent +
  `Records/PendingWriter.swift`).

## Non-negotiable invariants (see `docs/DEV.md` §四 for the full list with rationale)

These aren't style — violating them produces silently wrong analysis, not a crash. The self-test suite
guards them; read `Util/SelfTest.swift` before changing related code.

1. **Arrays are newest-first**: `bars[0]` is the most recent bar. `seq=1` is the most recent *closed*
   bar; `seq=0` is the still-forming bar.
2. **The AI only ever sees closed bars.** The analysis snapshot drops the forming bar; it exists only in
   the live chart frame (rendered as a hollow/dashed candle). While the chart is frozen for analysis, the
   forming bar is hidden so on-screen `#1` matches the model's `K1`.
3. **Indicator warmup**: every fetch pulls `n + 50 + 5` bars; EMA20/ATR14 are computed over the full
   range then truncated to the first `n` — skipping this produces `NaN` at K1. `indicatorWarmupBars = 50`
   in `Data/DataContracts.swift`.
4. **Time is rendered in UTC wall-clock, never converted to local timezone** (`Util/TimeFormat.swift`
   fixes `TimeZone(identifier: "UTC")` — intentional, not a bug).
5. **The two-stage system prompt must be byte-identical between calls** — this is what makes DeepSeek's
   KV prefix cache work. Nothing that goes into the system-prompt assembly may contain timestamps, random
   values, or non-deterministically-ordered serialization.
6. **Never send sampling params** (`temperature`/`top_p`/`presence_penalty`/`frequency_penalty`) —
   incompatible with thinking mode; `LLMClient` must never include them.
7. **Recursively mask API keys before every disk write and log line.**
8. **"No order" invariant**: when `order_type == "不下单"` (no order), all four prices, direction, and
   estimated win rate must be `null`. Enforced by schema validation, `Stage2Normalizer`, and a UI
   threshold — three independent layers.
9. **Bar-close countdown uses a modulo algorithm** (`remainder = (now - ts_open) % duration`) to survive
   provider timezone quirks; monthly (`1M`) bars use calendar-month logic instead of a duration regex.

## Extension points (see `docs/DEV.md` §五 for step-by-step instructions)

- **Add an LLM provider**: `AI/ProviderProfile.swift` (`ProviderKind` case + capability matrix in
  `make(kind:model:)` + detection in `detect`), extend `ThinkingStyle`/`thinkingFields` in
  `AI/LLMClient.swift` if the thinking-param shape is new, add a self-test case. Settings UI needs no
  change (it enumerates `ProviderKind` automatically).
- **Add a market-data provider**: implement `MarketDataSource`; preserve newest-first ordering, `seq`
  numbering, millisecond timestamps, and "only the latest bar can be forming."
- **Change the tables sent to the model**: `AI/KlineTableRenderer.swift` (K-line table) and
  `AI/KlineFeatures.swift` (per-bar geometric features). Column names/widths/decimal places are bound to
  the prose in `Resources/prompts/` and `Resources/prompts_internal/` — changing one side without the
  other makes the model misread columns.
- **Add a sidebar page**: add a case to `WorkbenchViewModel.SidebarTab`, render it in
  `Views/Sidebar/SidebarTabsView.swift`. Programmatic tab switches should reference the case name, not
  the raw `Int` value.

## UI/perf constraints already learned the hard way (see `docs/DEV.md` §九)

- **Never render large streamed/prompt text with SwiftUI `Text`** — prompts run 40-50K characters and
  `Text` + `fixedSize` + `textSelection` lays out the whole thing on the main thread and hangs the UI.
  Use `Views/Components/MonoTextView.swift` (an `NSTextView` wrapper with non-contiguous layout instead).
- **Streamed text must be appended incrementally, never replaced wholesale** (`MonoRichTextView` tracks
  already-rendered UTF-16 length and only appends the new tail) — full replacement is O(n²) and clears
  the user's text selection on every chunk.
- **Status line must only be written through `setStatus`/`clearStatusError`/`reportFailure`** on
  `WorkbenchViewModel` — direct assignment bypasses the severity/suppression logic that stops per-second
  refresh messages from clobbering a real error.
- **`followupStreaming` may only be cleared by the follow-up task itself** on completion
  (`stream.endFollowup()`) — clearing it early lets a second follow-up race the first against the same
  `FreeChatSession` (why that type is an `actor`, not a `class`).

## Prompt resources

`Sources/FinanceAgent/Resources/prompts/` (~29 files) is a price-action strategy knowledge base treated
as a stable prompt asset. `Resources/prompts_internal/` (~22 files) holds output-contract, terminology,
and stance-guidance prompt fragments used at runtime. Both are SwiftPM `.copy()` resources (see
`Package.swift`) — changes here directly change what the model is told, with no code recompilation logic
in between.
