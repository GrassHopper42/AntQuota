# AntQuota

AntQuota is a macOS menu bar app for monitoring AI coding assistant quota usage. The first implementation is a fixture-backed vertical slice for Claude Code and Codex usage states, alert threshold evaluation, and local notification plumbing.

## Current Scope

- SwiftUI `MenuBarExtra` shell for macOS 14+
- `AntQuotaCore` models for providers, evidence levels, snapshots, failures, display state, and alert events
- Highest-risk menu bar summary across Claude Code and Codex
- Warning and critical threshold settings stored in `UserDefaults`
- Background refresh scheduler with a 60 second minimum interval and exponential backoff support
- Local notification delivery for warning, critical, exhausted, recovery, stale, and repeated collector-failure events
- Local JSON quota sources with fixture fallback
- Codex rate-limit usage from local Codex session JSONL files
- Latest successful non-fixture snapshots persisted under `~/Library/Application Support/AntQuota/Snapshots/latest.json`
- Real Claude Code account quota/session-limit source is intentionally unresolved because it is not exposed by Claude Code CLI or individual-account public APIs

## Build

```sh
swift build --product AntQuota
```

## Test

```sh
swift test
```

## Run

```sh
swift run AntQuota
```

The app currently displays fixture data when no local source exists. `swift run` starts the menu bar UI without notification delivery because it is not an `.app` bundle; bundled app builds enable threshold alerts. Snapshot persistence and file watching are tracked in `TODOS.md`.

## Local JSON Sources

AntQuota reads normalized local quota snapshots from:

- `~/Library/Application Support/AntQuota/Sources/claude-code.json`
- `~/Library/Application Support/AntQuota/Sources/codex.json`

Example:

```json
{
  "provider": "claudeCode",
  "usedTokens": 780000,
  "tokenLimit": 1000000,
  "resetAt": "2027-01-15T10:30:00Z",
  "observedAt": "2027-01-15T09:00:00Z",
  "evidence": "live"
}
```

`percentUsed` may be supplied instead of `usedTokens` and `tokenLimit`. Sources older than five minutes are shown as stale. Local JSON files override built-in collectors, so they are useful for testing.

## Built-In Sources

Codex usage is read from `~/.codex/sessions/**/*.jsonl` by scanning recent session files for `payload.rate_limits`. AntQuota uses the highest used percent from the primary and secondary windows and shows the matching reset time.
