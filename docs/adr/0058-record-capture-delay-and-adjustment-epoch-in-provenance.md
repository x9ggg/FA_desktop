# Record capture delay and adjustment epoch in provenance

Snapshot Provenance (ADR-0053) stores two additional optional fields: capture delay at fetch time, and the forward-adjustment epoch (the calendar identity of the newest bar when a forward-adjusted series was pulled). Both are nil when unknown and must never be invented as zero or a sentinel date. Plan Replay evaluates only bars already held for that Analysis Run—live subsequent bars from the confirmed Series Binding's refresh stream, or bars stored with the Analysis Snapshot—and never re-fetches provider history for a forward-adjusted series, because corporate actions rewrite historical OHLC and would make the same Reference Trading Plan produce different Primary Replay P&L before and after an ex-date. The two fields trade a few bytes of storage for post-hoc attribution when delayed quotes or adjustment rewrites matter.

This extends ADR-0053.
