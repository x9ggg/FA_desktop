# Pause the provider on rate limits

Superseded by ADR-0055.

When a provider reports quota exhaustion or rate limiting, Finance Agent honors its retry interval and pauses that provider, showing the reason and known recovery time while stopping continuous tracking and new analysis for affected bindings. Market refresh may resume after the wait period, but the application neither switches provider nor backfills missed analysis runs. This prevents hidden provenance changes and unapproved model spending during recovery.
