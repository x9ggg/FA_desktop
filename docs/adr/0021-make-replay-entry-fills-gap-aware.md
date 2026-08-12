# Make replay entry fills gap-aware

Replay distinguishes planned entry from hypothetical fill: a limit entry that opens through the limit at a more favorable price fills at that opening price, while a breakout entry that opens beyond its trigger fills at the adverse opening price; ordinary intrabar touches fill at the planned price. Both values remain in the trace, avoiding impossible price improvement for breakout gaps while preserving legitimate limit-order improvement.
