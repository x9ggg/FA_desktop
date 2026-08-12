# Never merge or fail over market-data providers within a binding

Each series binding uses exactly one resolved market series from exactly one market-data provider. Finance Agent may discover candidates and compare provider quality side by side, but it never splices bars, averages prices, or automatically fails over between providers. Changing provider is an explicit series switch that creates a new analysis run and a separate calibration cohort, trading seamless continuity for auditable provenance and comparable replay statistics.
