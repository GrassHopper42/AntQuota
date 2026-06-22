# AntQuota

AntQuota is a macOS menu bar app for monitoring AI coding assistant quota usage. The first implementation is a fixture-backed vertical slice for Claude Code and Codex usage states, alert threshold evaluation, and local notification plumbing.

## Current Scope

- SwiftUI `MenuBarExtra` shell for macOS 14+
- `AntQuotaCore` models for providers, evidence levels, snapshots, failures, display state, and alert events
- Highest-risk menu bar summary across Claude Code and Codex
- Warning and critical threshold settings stored in `UserDefaults`
- Background refresh scheduler with a 60 second minimum interval and exponential backoff support
- Local notification delivery for warning, critical, exhausted, recovery, stale, and repeated collector-failure events
- Fixture data only; real Claude/Codex collectors are intentionally deferred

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

The app currently displays fixture data: Claude Code at 78% live usage and Codex as an unknown source. `swift run` starts the menu bar UI without notification delivery because it is not an `.app` bundle; bundled app builds enable threshold alerts. Real local collectors, snapshot persistence, and file watching are tracked in `TODOS.md`.
