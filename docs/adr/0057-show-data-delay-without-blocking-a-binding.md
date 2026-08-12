# Show data delay without blocking a binding

Capture delay from a Market Data Provider is a visible fact on Provider Candidate Summary cards and is recorded in Snapshot Provenance, the typed Reference Trading Plan, and Plan Replay outcomes. It never blocks Series Binding confirmation and never by itself produces a Data-Quality No-Plan or otherwise prevents Reference Trading Plan generation. The product trades the pre-emptive safety of refusing delayed feeds for the availability of intraday analysis on markets whose unofficial sources commonly deliver delayed quotes (notably Hong Kong and US equities), and compensates with post-hoc attribution under ADR-0058 so Calibration Cohorts can later be stratified by delay when systematic bias appears.

## Relation to ADR-0038

ADR-0038 still gates plan generation on snapshot quality: ordered unique timestamps, valid OHLC geometry, Market Data Freshness under the trading calendar, expected-session continuity, and sufficient closed-bar sample size remain mandatory. This decision only lifts pre-emptive blocking on **capture delay / feed delay** as a quality criterion; it does not weaken those other structural checks. A high `captureDelaySeconds` is shown and stored, not converted into a Data-Quality Issue.
