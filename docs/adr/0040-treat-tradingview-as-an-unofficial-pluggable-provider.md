# Treat TradingView as an unofficial pluggable provider

Superseded by ADR-0042.

TradingView is described as an unofficial compatibility integration rather than an official or guaranteed market-data service, and Finance Agent supports multiple providers through adapters that preserve each provider's symbols, sessions, adjustments, latency, and limitations. A TradingView protocol or access failure is surfaced as a provider failure and stops analysis for that binding, trading a single seamless feed for honest provenance and replaceability.
