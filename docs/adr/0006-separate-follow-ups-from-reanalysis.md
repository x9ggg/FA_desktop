# Separate follow-ups from reanalysis

A follow-up remains grounded in the immutable snapshot and outputs of its parent analysis run, while any request that incorporates newly closed bars creates a separate reanalysis run that may reference the earlier run. The product will not silently refresh market data inside a follow-up, trading conversational convenience for unambiguous provenance and preventing one conversation from mixing incompatible market states.
