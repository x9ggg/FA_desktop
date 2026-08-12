# Separate plan replay from realized trades

Status: superseded by ADR-0037

Outcome measurement distinguishes deterministic plan replay from realized user trading: replay applies declared assumptions to later market data, while a realized trade requires user-entered or broker-imported execution evidence. Calibration always names its outcome source and never presents replay performance as user performance, accepting two parallel result models to avoid fabricating fills, slippage, position size, or exits the product cannot observe.
