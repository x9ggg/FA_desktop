# Retry only output-contract failures

An analysis run may automatically retry at most twice and only for output-contract defects such as malformed JSON, missing required fields, or invalid enum values; every attempt and correction prompt remains visible and traced. Analysis conflicts, model confidence, and program safety vetoes never trigger a retry, and exhausted retries end in terminal failure without a synthesized plan, preventing retries from becoming answer shopping.
