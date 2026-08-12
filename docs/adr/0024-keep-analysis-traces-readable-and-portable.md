# Keep analysis traces readable and portable

Analysis traces remain human-readable JSON without application-level encryption so they can be inspected independently, opened from Finder, converted, and audited after the application changes. Secrets and explicitly sensitive fields are redacted, local protection relies on macOS permissions and FileVault, and sharing creates a separately redacted export bundle, accepting exposure on an unlocked account in exchange for durable portability and avoiding application-key loss.
