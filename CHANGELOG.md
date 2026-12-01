# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.2.2] - 2026-12-01

### Fixed
- The server could ignore SIGTERM and keep running: its handler raised `SystemExit`, and
  when the signal landed inside a weakref or garbage-collection callback Python printed the
  exception and dropped it. The handler now only sets a flag that the accept loop checks
  every second; Ctrl-C works the same way.

## [1.2.1] - 2026-12-01

### Fixed
- The extension icon showed only its top half: it was a headless-Chrome screenshot of a
  window smaller than Chrome allows. It is now the 512 px icon shrunk to 128 px
  (`docs/assets/src/png-shrink.py`).

## [1.2.0] - 2026-12-01

Hardening from an independent review of 1.1.0.

### Security
- Runtime files (pid file, server log, the hooks' per-session timestamps) moved from
  predictable paths under `/tmp` to a per-user `0700` directory — `$XDG_RUNTIME_DIR` or
  `~/.local/state` — that is refused if it is a symlink or owned by someone else. On a shared
  host another user could pre-create the old paths and redirect writes. The macOS tunnel log
  moved to `~/Library/Logs`.
- DNS rebinding: requests whose `Host` is not `127.0.0.1`, `localhost` or `[::1]` get 403.
- Resource limits: a request head and a request body must each arrive within 5 s in total,
  at most 32 connections wait for their request at once (a new one evicts the oldest, so idle
  sockets cannot lock the hooks out), at most 16 browsers may be connected, and the accept
  loop backs off instead of exiting when file descriptors run out.
- A browser that has sent nothing for 45 s — no keepalive, no pong — is dropped, so a
  vanished laptop does not hold one of the 16 slots.
- A browser that stops reading is dropped after a 5 s send timeout; before, it froze delivery
  to every other browser.
- `install.sh` and `uninstall.sh` touch only hook items whose command is exactly this
  project's `bin/notify.sh start|done|input`. Before, they removed any hook group that
  mentioned a `bin/notify.sh`, including other tools' hooks sharing the group.
- `setup.ps1` no longer copies the laptop's `extension\config.local.json` (with the token) to
  the dev host.
- Logged notification bodies are truncated to 80 characters.

### Added
- `serverctl.sh rotate-token`: new token, server restarted, old token refused at once.
- The options page shows where the port and the token come from, and **Use the values from
  setup** drops manual overrides.
- `notify-server.py --pid-file`, written once the port is bound and removed on exit.

### Changed
- The extension keeps its service worker alive by sending a small text message every 20 s.
  Server pings never reached the worker, so they could not do that; they now only detect
  browsers that vanished.
- With the systemd unit installed, `serverctl.sh start|stop|restart|log` go through
  `systemctl --user` and `journalctl`; before, `install.sh` could not restart a
  systemd-managed server and the old token stayed live.
- A port held by another program or another user's server is reported, with the fix
  (`install.sh --port N`), instead of the start failing silently.
- `~/.config/claude-notify/config.env` now wins over a `config.env` in the project, and
  `install.sh` moves a pre-1.1 project config there, so the plugin's hooks and a checkout
  always read the same file.
- Config edits (`install.sh`, `rotate-token`) rewrite one key whatever its quoting and add it
  when missing; `install.sh --port` used to do nothing on a config without a `WS_PORT` line.
  Variables such as `TOKEN` exported in the environment no longer leak into the config.
- Extension overrides are stored only when they differ from `config.local.json`, so
  re-running setup takes effect; the port moved from `storage.sync` to `storage.local`.
- `setup.sh` stops at the first failing step. `setup.ps1` judges `ssh`/`scp` by exit code
  (Windows PowerShell 5.1 turned any stderr line into a terminating error) and runs the
  forward in a hidden PowerShell loop that brings it back 15 s after it drops.
- On its first start, 1.2 drops port and token values that 1.1's options page saved next to
  a `config.local.json`; 1.1 stored them on every Save, and they would have shadowed every
  later setup run. Without the file, saved values are kept.
- `settings.json` and `config.env` symlinked from a dotfiles repository stay symlinks; the
  target is rewritten.
- The Windows forward logs to `%LOCALAPPDATA%\claude-notify\tunnel.log`.
- `uninstall.sh` refuses arguments, so `uninstall.sh --help` prints help instead of
  uninstalling.
- The server handles SIGTERM from its first line and wakes from `accept()` every second, so
  it always exits and removes its pid file; a signal delivered to another thread could leave
  it running.
- Hook commands are shell-quoted, so a project path with spaces works.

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

[Unreleased]: https://github.com/maxbogdanov89/claude-notify/compare/v1.2.2...HEAD
[1.2.2]: https://github.com/maxbogdanov89/claude-notify/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/maxbogdanov89/claude-notify/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/maxbogdanov89/claude-notify/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/maxbogdanov89/claude-notify/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/maxbogdanov89/claude-notify/releases/tag/v1.0.0
