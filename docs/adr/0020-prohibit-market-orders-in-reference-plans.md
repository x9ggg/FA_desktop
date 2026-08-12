# Prohibit market orders in reference plans

Reference trading plans permit only limit or breakout entries with explicit trigger prices; market orders are prohibited because analysis is grounded in a closed-bar snapshot and completes after non-trivial model latency without executable quotes or slippage protection. An immediate-entry thesis becomes an immediate opportunity notice requiring the trader to recheck current price and is excluded from replay, sacrificing one plan category for stable semantics and safer provenance.
