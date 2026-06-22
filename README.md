# AntQuota

AntQuota is a macOS menu bar app for monitoring AI coding assistant quota usage. The current implementation monitors Claude Code account quota via Claude Code status line data, Codex rate-limit usage from local session files, alert threshold evaluation, and local notification plumbing.

## Current Scope

- SwiftUI `MenuBarExtra` shell for macOS 14+
- `AntQuotaCore` models for providers, evidence levels, snapshots, failures, display state, and alert events
- Highest-risk menu bar summary across Claude Code and Codex
- Warning and critical threshold settings stored in `UserDefaults`
- Background refresh scheduler with a 60 second minimum interval and exponential backoff support
- Local notification delivery for warning, critical, exhausted, recovery, stale, and repeated collector-failure events
- Local JSON quota sources for provider integrations
- Claude Code account quota/session-limit ingestion through a status line helper
- Codex rate-limit usage from local Codex session JSONL files
- Latest successful non-fixture snapshots persisted under `~/Library/Application Support/AntQuota/Snapshots/latest.json`
- Historical non-fixture snapshots retained under `~/Library/Application Support/AntQuota/Snapshots/history.json`
- Compact history summary and clear-local-data controls in the menu bar popover
- No synthetic quota fixtures in normal app fallback paths

## Build

```sh
swift build --product AntQuota
swift build -c release --product antquota-claude-statusline
swift build --product antquota-setup-claude
```

Build a local macOS app bundle:

```sh
scripts/build-app.sh
```

The app bundle is written to:

```text
dist/AntQuota.app
```

The bundle includes the `antquota-claude-statusline` helper in `Contents/MacOS` and is ad-hoc signed for local development. It runs as a menu bar app without a Dock icon.

## Test

```sh
swift test
```

## Run

```sh
swift run AntQuota
```

`swift run` starts the menu bar UI without notification delivery because it is not an `.app` bundle; bundled app builds enable threshold alerts. If no provider source exists yet, AntQuota shows a source-missing state instead of guessed usage.

Run the local app bundle:

```sh
open dist/AntQuota.app
```

## Claude Code Account Quota

Claude Code exposes Claude.ai subscription rate-limit usage to status line commands. For Pro/Max subscribers, the `rate_limits` object can include:

- `five_hour.used_percentage` and `five_hour.resets_at`
- `seven_day.used_percentage` and `seven_day.resets_at`

Open AntQuota and click **Connect Claude** in the popover. The app updates `~/.claude/settings.json`, backs up an existing settings file before writing, and preserves an existing `statusLine.command` by generating a wrapper script.

From a source checkout, the button builds the release status line helper first. The CLI setup path remains available:

```sh
swift run antquota-setup-claude
```

Setup:

- builds the release `antquota-claude-statusline` helper
- reads `~/.claude/settings.json`
- backs up the existing settings file before writing
- installs AntQuota directly when no status line exists
- preserves an existing `statusLine.command` by generating a wrapper script

Claude Code only supports one `statusLine.command`. If you already have one, AntQuota does not replace it; setup writes `~/.claude/antquota-statusline-wrapper.sh`, sends the status line JSON to AntQuota in the background, and then runs your existing command with the same input.

Manual setup is still possible, but prefer `swift run antquota-setup-claude` so existing status line commands are not accidentally hidden.

After the next Claude Code API response, the helper writes only normalized quota data to:

```text
~/Library/Application Support/AntQuota/Sources/claude-code.json
```

This is account quota data reported by Claude Code, not per-session token telemetry. It refreshes when an active Claude Code session runs the status line command; no separate Claude Code session is required solely for AntQuota.

## Local JSON Sources

AntQuota reads normalized local quota snapshots from:

- `~/Library/Application Support/AntQuota/Sources/claude-code.json`
- `~/Library/Application Support/AntQuota/Sources/codex.json`

Example:

```json
{
  "provider": "claudeCode",
  "observedAt": "2027-01-15T09:00:00Z",
  "evidence": "live",
  "windows": [
    {
      "kind": "five_hour",
      "percentUsed": 0.28,
      "resetAt": "2027-01-15T12:00:00Z"
    },
    {
      "kind": "seven_day",
      "percentUsed": 0.64,
      "resetAt": "2027-01-21T09:00:00Z"
    }
  ]
}
```

`percentUsed` may be supplied instead of `windows`, or `usedTokens` and `tokenLimit` may be supplied to compute it. Sources older than five minutes are shown as stale. Local JSON files override built-in collectors, so they are useful for testing.

## Built-In Sources

Codex usage is read from `~/.codex/sessions/**/*.jsonl` by scanning recent session files for `payload.rate_limits`. AntQuota uses the highest used percent from the primary and secondary windows and shows the matching reset time.

## Snapshot Retention

AntQuota persists successful non-fixture snapshots locally:

- `Snapshots/latest.json` keeps the latest snapshot per provider for restart continuity.
- `Snapshots/history.json` keeps detailed snapshots for 14 days, then provider/day aggregates for up to 90 days.

Fixture, unknown, and missing-source states are not written to snapshot storage.

The popover History section shows provider-level sample counts, latest observed usage, and retained max usage. Clear local data removes provider source JSON files plus latest/history snapshot files while keeping Claude Code status line setup intact.
