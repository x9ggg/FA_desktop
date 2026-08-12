# Require a bar-based holding horizon

Every reference trading plan declares a maximum holding horizon in bars for replay evaluation. A replay position that reaches the horizon without touching TP1 or the stop becomes timed-out and is excluded from profit/loss labeling, using bar count rather than wall-clock time to keep the rule meaningful across timeframes and prevent permanently open samples.
