# Store each analysis run immutably

Every submitted analysis creates a uniquely identified, immutable analysis run whose trace retains the snapshot identity, application and model configuration, prompts or their reproducible content, retries, program overrides, and terminal status, including failure or cancellation. Re-analysis creates a new run that may reference the run it supersedes, and follow-ups append linked events rather than rewriting history, accepting additional storage and identity management in exchange for trustworthy provenance.
