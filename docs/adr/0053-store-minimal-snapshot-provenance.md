# Store minimal snapshot provenance

Each analysis JSON stores the exact normalized closed bars supplied to the model together with provider, trust tier, instrument, timeframe, adjustment policy, request time, and adapter version. It does not store raw API responses, response checksums, or a separate market-response archive. This keeps records directly readable and compact while preserving the evidence needed to reconstruct what the model actually saw.
