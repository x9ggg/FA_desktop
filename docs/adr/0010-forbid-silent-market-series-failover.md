# Forbid silent market-series failover

Automatic probing discovers candidate market series, but analysis uses only a user-confirmed series binding. If that series fails, the product stops and asks for an explicit series switch rather than silently selecting another provider or exchange; the switch expires the old plan and subsequent analysis creates a new run, trading uninterrupted refresh for stable price, session, and bar provenance.
