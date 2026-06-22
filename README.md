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
- Claude Code token and cost usage from a local OTLP/HTTP receiver
- Latest successful non-fixture snapshots persisted under `~/Library/Application Support/AntQuota/Snapshots/latest.json`
- Real Claude Code session-limit percentage remains deferred because Claude Code's public telemetry exposes usage metrics, not subscription quota windows

## Build

```sh
swift build --product AntQuota
swift build --product antquota-claude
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

Claude Code usage can be received through OpenTelemetry. Start AntQuota first, then launch Claude Code through the wrapper:

```sh
swift run antquota-claude
```

The wrapper sets the required OTLP/HTTP JSON environment and then replaces itself with `claude`, passing through any arguments. Set `ANTQUOTA_CLAUDE_BIN=/path/to/claude` if `claude` is not on `PATH`, or `ANTQUOTA_OTLP_ENDPOINT=http://127.0.0.1:4318` to override the receiver endpoint.

Equivalent manual environment:

```sh
export CLAUDE_CODE_ENABLE_TELEMETRY=1
export OTEL_METRICS_EXPORTER=otlp
export OTEL_LOGS_EXPORTER=otlp
export OTEL_EXPORTER_OTLP_PROTOCOL=http/json
export OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318
claude
```

AntQuota accepts `POST /v1/metrics` and ignores `POST /v1/logs` on `127.0.0.1:4318`. Claude OTel snapshots show observed tokens and cost as live local telemetry. They do not include a reliable session-limit percentage or reset time, so threshold alerts still require a local JSON source or a future source that exposes those quota windows.
