# Never rewrite historical trace files

Every analysis trace file carries an immutable schema version, and newer applications adapt existing schemas only in memory rather than rewriting files in place. A user-requested conversion produces a new copy that records the source file, source hash, and conversion version, preserving original hashes and historical evidence at the cost of maintaining read adapters for supported schema versions.
