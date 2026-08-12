# Derive intervals only within one provider

When a provider lacks a requested native interval, Finance Agent may deterministically aggregate closed lower-timeframe bars from that same provider using a known trading calendar and a versioned aggregation rule. The resulting series is visibly marked as derived and records its source interval; interpolation and cross-provider assembly are forbidden. Insufficient bars or uncertain session boundaries make the requested interval ineligible for analysis, trading best-effort availability for reproducible bar identity.
