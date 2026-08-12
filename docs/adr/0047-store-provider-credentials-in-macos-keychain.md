# Store provider credentials in macOS Keychain

Superseded by ADR-0054.

Provider API keys and tokens are stored only in macOS Keychain and never in readable JSON, application logs, analysis traces, or exports. Settings show only configured state and provide connectivity testing, replacement, and deletion; readable records retain a non-secret provider request summary for provenance. This preserves inspectable analysis files while preventing those files from becoming a credential store.
