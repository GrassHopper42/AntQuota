# TODOs

## Add historical snapshot retention after latest-cache dogfooding

**What:** Add historical retention for provider quota snapshots after the latest-snapshot cache proves the schema.

**Why:** Historical usage, 14-day detailed retention, 90-day aggregates, and clear-all-data behavior need storage. AntQuota now persists only the latest successful non-fixture snapshot per provider, which is enough for restart continuity but not trend views.

**Pros:** Keeps the current vertical slice small while preserving the approved design's storage requirement.

**Cons:** Dogfooding will not have history until this lands.

**Context:** The approved design doc originally allowed SwiftData or SQLite for snapshot storage. `/plan-eng-review` decided to defer durable history until real sources were known. The latest-cache file should be treated as a schema probe before adding a retention database.

**Depends on / blocked by:** validated retention schema and a decision on whether token/cost-only Claude OTel snapshots are useful enough for history before session-limit windows are available.

## Evaluate file watching after provider source paths are verified

**What:** Evaluate FSEvents or file-specific watching for real Claude/Codex provider sources after their stable local paths are verified.

**Why:** A menu bar quota app should not scan logs constantly. File watching may reduce wakeups and disk reads, but only after we know which files or directories are stable enough to watch.

**Pros:** Keeps future real collectors efficient and avoids naive tight polling.

**Cons:** Adds macOS-specific complexity and permission edge cases if introduced too early.

**Context:** `/plan-eng-review` chose conservative scheduler defaults: manual refresh, popover-open refresh, background interval of at least 60 seconds, and exponential backoff on repeated failures. AntQuota now opens a loopback-only OTLP receiver for Claude telemetry; FSEvents/file watching is still deferred until real file source paths are stable.

**Depends on / blocked by:** Claude Code source inventory beyond OTel and sanitized provider parser.
