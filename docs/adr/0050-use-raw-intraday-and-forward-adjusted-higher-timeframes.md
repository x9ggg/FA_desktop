# Use raw intraday and forward-adjusted higher-timeframe equity prices

Equity intraday series default to raw as-traded prices, while daily and higher series default to forward-adjusted history anchored to the latest market price so corporate actions do not create false price-action gaps. The adjustment policy is visible, immutable within a series binding, and part of calibration-cohort identity; users may explicitly choose raw higher-timeframe data when a provider supports it. This preserves actionable current levels while preventing mixed-adjustment statistics.
