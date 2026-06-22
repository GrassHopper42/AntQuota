# TODOs

## Add local snapshot persistence after provider fixtures

**What:** Add local snapshot persistence for provider quota snapshots after real Claude/Codex fixtures prove the schema.

**Why:** Historical usage, 14-day detailed retention, 90-day aggregates, and clear-all-data behavior need storage. The first PR intentionally uses in-memory snapshots plus `UserDefaults`/`AppStorage` settings so the schema is not locked before real sources are known.

**Pros:** Keeps the first vertical slice small while preserving the approved design's storage requirement.

**Cons:** Version 1 dogfooding will not have history until this lands.

**Context:** The approved design doc originally allowed SwiftData or SQLite for snapshot storage. `/plan-eng-review` decided to defer persistence from the first PR and add it after the fixture provider and at least one real provider fixture exist.

**Depends on / blocked by:** At least one real Claude/Codex provider parser producing the normalized local JSON source format.

## Evaluate file watching after provider source paths are verified

**What:** Evaluate FSEvents or file-specific watching for real Claude/Codex provider sources after their stable local paths are verified.

**Why:** A menu bar quota app should not scan logs constantly. File watching may reduce wakeups and disk reads, but only after we know which files or directories are stable enough to watch.

**Pros:** Keeps future real collectors efficient and avoids naive tight polling.

**Cons:** Adds macOS-specific complexity and permission edge cases if introduced too early.

**Context:** `/plan-eng-review` chose conservative first-PR scheduler defaults: manual refresh, popover-open refresh, background interval of at least 60 seconds, exponential backoff on repeated failures, and no network by default. FSEvents/file watching is explicitly deferred until real source paths exist.

**Depends on / blocked by:** Claude/Codex source inventory and sanitized provider parsers.
