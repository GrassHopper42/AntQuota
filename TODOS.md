# TODOs

## Add history UI and clear-data controls

**What:** Add UI for historical provider usage plus a clear-local-data control.

**Why:** AntQuota now stores detailed non-fixture snapshots for 14 days and daily aggregates for 90 days. The data is not yet visible in the popover, and a local-first app needs an explicit way to clear retained files.

**Pros:** Makes retained history useful while keeping privacy controls explicit.

**Cons:** Adds UI complexity to a compact menu bar surface.

**Context:** The current retention file is `~/Library/Application Support/AntQuota/Snapshots/history.json`. It intentionally excludes fixture, unknown, and missing-source states.

**Depends on / blocked by:** dogfooding history retention with real Claude status line and Codex session snapshots.

## Evaluate file watching after provider source paths are verified

**What:** Evaluate FSEvents or file-specific watching for real Claude/Codex provider sources after their stable local paths are verified.

**Why:** A menu bar quota app should not scan logs constantly. File watching may reduce wakeups and disk reads, but only after we know which files or directories are stable enough to watch.

**Pros:** Keeps future real collectors efficient and avoids naive tight polling.

**Cons:** Adds macOS-specific complexity and permission edge cases if introduced too early.

**Context:** `/plan-eng-review` chose conservative scheduler defaults: manual refresh, popover-open refresh, background interval of at least 60 seconds, and exponential backoff on repeated failures. FSEvents/file watching is still deferred until real file source paths are stable.

**Depends on / blocked by:** dogfooding the Claude Code status line source path and Codex session scan path.
