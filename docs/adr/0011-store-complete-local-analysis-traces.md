# Store complete local analysis traces

Each analysis run stores the complete snapshot, exact prompts sent, provider reasoning stream, raw responses, validation and retries, program overrides, and final outputs locally, plus hashes for integrity verification. API keys, authentication material, and explicitly sensitive fields are redacted and traces are not uploaded automatically, accepting greater local storage and privacy responsibility in exchange for reproducibility after prompts, models, or application code change.
