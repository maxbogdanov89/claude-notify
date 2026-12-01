# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.1.0] - 2026-12-01

### Security
- The server refuses every request that carries a browser `Origin` other than an extension's.
  Before, any web page open on the laptop could open a WebSocket to the forwarded port and
  read your notifications, or POST its own, because loopback ports are reachable from every
  tab and the server answered with `Access-Control-Allow-Origin: *`.
- Access token. `install.sh` generates one per install; hooks send it as a bearer token, the
  extension as `?token=`. On a host shared with other users, they can no longer read or forge
  your notifications. Configs from 1.0 get a token added on the next `install.sh` run.
- Request bodies and client frames are capped at 64 KiB; an oversized frame closes the
  socket with 1009 before its payload is read.

### Added
- Claude Code plugin `remote-notify`: `/plugin install remote-notify --marketplace
  maxbogdanov89/claude-notify` registers the hooks, and a `SessionStart` hook starts the
  server. `setup.sh --plugin` / `setup.ps1 -Plugin` install the rest without touching
  `settings.json`.
- `setup.sh` / `setup.ps1` hand the port and token to the extension through
  `extension/config.local.json` — nothing to type into the options page.
- Token field on the options page; a wrong token is reported as such (close code 4401)
  instead of looking like a dead tunnel.
- `serverctl.sh enable | disable` installs a systemd user unit for the server;
  `serverctl.sh token` prints the token; `serverctl.sh ensure` starts it quietly.
- `notify-server.py --config` and `--version`; `/health` reports the version and whether a
  token is required.
- `install.sh --port N` and `--no-start`.
- Test suite (stdlib `unittest`: framing, server, hook, installer), CI on Linux, macOS and
  Windows, and lint for shell, Python, JavaScript and PowerShell.

### Changed
- The config lives in `~/.config/claude-notify/config.env` (or `$CLAUDE_NOTIFY_CONFIG`).
  A `config.env` in the project folder from 1.0 is still read.
- Writes to a WebSocket are serialised per connection; the broadcast, the pinger and the
  ping replies could previously interleave frames on the same socket.
- The server echoes a close frame, as RFC 6455 asks.
- The extension resets its reconnect backoff only once the server has accepted the
  connection, not on every TCP open.

### Fixed
- `setup.ps1` was saved as UTF-8 without a BOM and contained em dashes. Windows PowerShell
  5.1 reads such a file in the ANSI code page, where one of those bytes is a curly quote that
  PowerShell treats as a string delimiter. The script is pure ASCII now.

### Removed
- `pull.sh`. Clone the repository on the laptop and pull from GitHub instead.

## [1.0.0] - 2026-09-18

### Added
- Hooks for `UserPromptSubmit`, `Stop` and `Notification` that post to a loopback server;
  turns shorter than `MIN_SECONDS` stay quiet, and the "waiting for you" notification shows
  Claude's own reason.
- Standard-library WebSocket + HTTP server with a 20 s ping that keeps the MV3 service worker
  alive.
- Chromium MV3 extension with connection status, an independent tunnel probe and a local
  test notification.
- `setup.sh` (macOS, Linux) and `setup.ps1` (Windows): one command from the laptop sets up
  both machines, including a port forward that survives reboots (launchd, systemd, scheduled
  task).

[Unreleased]: https://github.com/maxbogdanov89/claude-notify/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/maxbogdanov89/claude-notify/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/maxbogdanov89/claude-notify/releases/tag/v1.0.0
