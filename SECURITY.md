# Security policy

## Reporting a vulnerability

Please report security issues privately through
[GitHub's private vulnerability reporting](https://github.com/maxbogdanov89/claude-notify/security/advisories/new),
not in a public issue. You can expect a first reply within a week. Fixes are released as a
patch version and credited in the changelog unless you prefer otherwise.

Supported: the latest release.

## Threat model

claude-notify moves short pieces of text — a title, the project folder name and a sentence
such as "Claude needs your permission to use Bash" — from a dev host to a desktop
notification. What it protects against:

| Who | Could, without protection | Mitigation |
|---|---|---|
| Any web page open on the laptop | Connect to the forwarded loopback port, read every notification, or show its own (a phishing notification that looks like Claude) | Requests with a non-extension `Origin` are refused with 403; no CORS headers are sent |
| A page using DNS rebinding | Point its own domain at `127.0.0.1` and read `/health` as same-origin | The `Host` header must be `127.0.0.1`, `localhost` or `[::1]`, or the request is refused with 403 |
| Another user on a shared dev host | Connect to the loopback port to read or forge notifications | Per-install random token: bearer token on `POST /notify`, query parameter on the WebSocket, compared in constant time |
| Another user reading process lists | Learn the token from a command line | The token travels in the environment, never in argv; `config.env` is created `0600` |
| Another user with write access to `/tmp` | Plant a symlink where the server log or the hooks' state is written | Runtime files live in a per-user `0700` directory (`$XDG_RUNTIME_DIR` or `~/.local/state`), refused if it is a symlink or not yours |
| Another user's hooks with yours | Remove each other's hooks while installing | `install.sh` / `uninstall.sh` only touch hook items whose command is exactly this project's `bin/notify.sh start\|done\|input` |
| The network | Reach the server at all | It binds to `127.0.0.1` only; the laptop reaches it through SSH |
| A misbehaving local client | Exhaust memory, threads or file descriptors; stall delivery | Bodies and frames capped at 64 KiB, checked before reading; request heads must arrive within 5 s; at most 32 connections in the handshake; a browser that stops reading is dropped after 5 s |

Out of scope: anyone who already runs code as your user on either machine. They can read
`config.env` and the extension's storage, or simply your Claude Code session.

The token protects notification text, not anything more valuable: the server cannot run
commands, read files or reach Claude Code — it only relays the text it is given.

## If you suspect a leaked token

```bash
~/claude-notify/bin/serverctl.sh rotate-token   # new token, server restarted, old one dead
```

Then update the extension: re-run `setup.sh` from the laptop, or paste the printed token into
the options page.
