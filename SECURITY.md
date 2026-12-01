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
| Another user on a shared dev host | Connect to the loopback port to read or forge notifications | Per-install random token: bearer token on `POST /notify`, query parameter on the WebSocket, compared in constant time |
| Another user reading process lists | Learn the token from a command line | The token travels in the environment, never in argv; `config.env` is created `0600` |
| The network | Reach the server at all | It binds to `127.0.0.1` only; the laptop reaches it through SSH |
| A misbehaving client | Exhaust memory with a huge declared frame | Bodies and frames capped at 64 KiB, checked before reading |

Out of scope: anyone who already runs code as your user on either machine. They can read
`config.env` and the extension's storage, or simply your Claude Code session.

The token protects notification text, not anything more valuable: the server cannot run
commands, read files or reach Claude Code — it only relays the text it is given.

## If you suspect a leaked token

```bash
sed -i 's/^TOKEN=.*/TOKEN=""/' ~/.config/claude-notify/config.env
~/claude-notify/install.sh --no-hooks     # generates a new token and restarts the server
```

Then update the extension: re-run `setup.sh` from the laptop, or paste the output of
`bin/serverctl.sh token` into the options page.
