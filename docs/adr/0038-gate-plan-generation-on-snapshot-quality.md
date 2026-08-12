# Gate plan generation on snapshot quality

Reference-plan generation requires an eligible analysis snapshot with ordered unique timestamps, valid OHLC values, acceptable freshness, and continuity consistent with the market session calendar. A failed quality gate still permits chart inspection but ends in a data-quality no-plan outcome before model analysis, trading availability for protection against structurally misleading inputs that happen to contain enough rows.
