# Exclude unresolved path ambiguity from calibration

When OHLC bars touch mutually exclusive stop and target levels without revealing which came first, replay first attempts resolution from lower-timeframe data and otherwise records path ambiguity rather than assigning a win or loss. Ambiguous samples are excluded from win-rate calibration but included in replay-coverage reporting, accepting fewer labeled samples to avoid systematic optimistic or conservative fabrication.
