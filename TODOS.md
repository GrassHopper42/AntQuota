# TODOs

## Evaluate file watching after provider source paths are verified

**What:** Evaluate FSEvents or file-specific watching for real Claude/Codex provider sources after their stable local paths are verified.

**Why:** A menu bar quota app should not scan logs constantly. File watching may reduce wakeups and disk reads, but only after we know which files or directories are stable enough to watch.

**Pros:** Keeps future real collectors efficient and avoids naive tight polling.

**Cons:** Adds macOS-specific complexity and permission edge cases if introduced too early.

**Context:** `/plan-eng-review` chose conservative scheduler defaults: manual refresh, popover-open refresh, background interval of at least 60 seconds, and exponential backoff on repeated failures. FSEvents/file watching is still deferred until real file source paths are stable.

**Depends on / blocked by:** dogfooding the Claude Code status line source path and Codex session scan path.
