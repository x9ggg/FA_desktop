# Make trace retention explicit and user-controlled

Status: superseded by ADR-0037

Complete analysis traces are retained permanently by default, while users may opt into an age-based retention policy that deletes only unpinned runs older than the configured number of days. Runs with realized trade outcomes are pinned automatically, cleanup previews its scope and leaves a log, and deleted runs leave their calibration cohorts, accepting storage-management complexity to prevent silent loss of provenance or evidence built from records that no longer exist.
