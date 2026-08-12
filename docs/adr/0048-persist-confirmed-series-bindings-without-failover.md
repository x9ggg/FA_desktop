# Persist confirmed series bindings without failover

Finance Agent remembers each confirmed mapping from a user input alias and timeframe to its series binding and may restore it when the application reopens. The active provider and trust tier remain visible; if that provider becomes unavailable, refresh stops and the user must explicitly select a replacement. This reduces repeated selection without turning saved preferences into authorization for silent failover.
