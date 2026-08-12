# Use a credential-free provider portfolio

The supported market-data provider portfolio is Eastmoney, Tencent Finance, Sina Finance, and Binance—all credential-free and free to register. A-share, Hong Kong, and US equities each have a primary source and at least one backup source; crypto continues through Binance public klines. This supersedes ADR-0046 and ADR-0047, trading the Official trust tier of Twelve Data and Tushare Pro for zero-registration availability across the three equity markets that previously had no usable keyless source. Every new adapter is labeled Unofficial under ADR-0045; Official-first sorting (ADR-0043 / ADR-0051) remains in force for any future Official source. Automatic failover stays forbidden (ADR-0010 / ADR-0041 / ADR-0048): a backup is only an explicit Series Switch target when the primary fails.

This supersedes ADR-0046 and ADR-0047.
