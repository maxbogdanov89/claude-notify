# claude-notify

[![CI](https://github.com/maxbogdanov89/claude-notify/actions/workflows/ci.yml/badge.svg)](https://github.com/maxbogdanov89/claude-notify/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/maxbogdanov89/claude-notify)](https://github.com/maxbogdanov89/claude-notify/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Desktop notifications for [Claude Code](https://docs.claude.com/en/docs/claude-code) running
on a remote host** — a dev server, a VM, a container — while you watch it from an IDE or a
terminal on your laptop. Works on macOS, Windows and Linux, and needs nothing installed on
your laptop except a Chromium browser.

![A Claude Code turn on a remote host ends; a desktop notification appears on the laptop](docs/assets/hero.png)

> Unofficial community project, not affiliated with or endorsed by Anthropic.

## Why

Claude Code can tell you when a turn finishes, but every built-in channel goes through the
terminal: OSC 9, OSC 777 or the bell. In a JetBrains IDE terminal, in many IDE integrations
and across most SSH/tmux setups, those sequences never reach your desktop, and the
notification is silently lost. When Claude works for ten minutes on a remote box, you either
keep checking the window or miss the moment it asks for permission.

claude-notify takes the terminal out of the picture:

```mermaid
flowchart LR
    subgraph dev["Dev host"]
        CC["Claude Code"] -- "hook: Stop / Notification" --> H["notify.sh"]
        H -- "POST /notify" --> S["notify server<br/>127.0.0.1:22323"]
    end
    subgraph laptop["Your laptop"]
        E["browser extension"] --> N["desktop notification"]
    end
    S <-- "WebSocket over an SSH local forward" --> E
```

Nothing connects *to* your laptop. It reaches out over the SSH access you already have, and
the server listens on loopback only.

## Features

- **Finished turns and prompts that wait for you.** "Task finished" when a turn ran longer
  than a minute (configurable); "Claude needs your permission to use Bash" — Claude's own
  wording — the moment it stops to ask, kept on screen until you dismiss it.
- **One notification per project.** The subtitle is the project folder, so parallel sessions
  stay distinguishable.
- **One command from the laptop.** `setup.sh` / `setup.ps1` install the hooks and the server
  on the dev host, set up a port forward that survives reboots (launchd, systemd or a
  scheduled task), and hand the access token to the extension.
- **Never in the way.** Hooks are fire-and-forget with a short timeout and always exit 0: a
  stopped server or a closed laptop never delays or fails a turn.
- **Locked down.** Loopback only, web pages refused by `Origin`, an access token for
  everything else — see [SECURITY.md](SECURITY.md).
- **No dependencies.** Bash and the Python 3 standard library on the dev host; a browser on
  the laptop.

## Quick start

On your **laptop**, with a host that `ssh` already reaches without a password prompt:

macOS / Linux:

```bash
git clone https://github.com/maxbogdanov89/claude-notify.git ~/claude-notify
cd ~/claude-notify
./setup.sh my-dev-box             # a Host alias from ~/.ssh/config, or user@host
```

Windows (built-in OpenSSH client, Windows 10 1809+):

```powershell
git clone https://github.com/maxbogdanov89/claude-notify.git $env:USERPROFILE\claude-notify
cd $env:USERPROFILE\claude-notify
.\setup.ps1 my-dev-box
```

Then load the extension: `chrome://extensions` → **Developer mode** → **Load unpacked** →
the `extension` folder of that clone. Chrome, Edge, Brave, Arc and Vivaldi all work.

Check it end to end from the dev host:

```bash
ssh my-dev-box ~/claude-notify/selftest.sh
```

Add `--dry-run` (`-DryRun`) to see the plan first. Other options: `--remote-dir`, `--port`,
`--plugin`.

### As a Claude Code plugin

If you prefer Claude Code's plugin manager to own the hooks, install them as a plugin on the
dev host:

```
/plugin install remote-notify --marketplace maxbogdanov89/claude-notify
```

(on Claude Code older than 2.1.275: `/plugin marketplace add maxbogdanov89/claude-notify`,
then `/plugin install remote-notify@maxbogdanov89`.)

Then run the laptop side with `./setup.sh my-dev-box --plugin` (`.\setup.ps1 my-dev-box
-Plugin`): it installs the server, the port forward and the extension config, and leaves
`settings.json` alone. The plugin's `SessionStart` hook keeps the server running.

### By hand

On the dev host: `git clone … ~/claude-notify && ~/claude-notify/install.sh`. It writes the
config, registers the hooks and starts the server, then prints the laptop-side steps: the
port forward, the extension, and the token to paste into the extension's options page.

## Configuration

`~/.config/claude-notify/config.env` on the dev host (`$CLAUDE_NOTIFY_CONFIG` overrides it):

| Key | Default | Meaning |
|---|---|---|
| `WS_PORT` | `22323` | Loopback port of the server; the forward and the extension use the same one |
| `TOKEN` | generated | Shared secret between hooks, server and extension |
| `MIN_SECONDS` | `60` | A finished turn is announced only if it ran at least this long; `0` announces every turn |
| `TITLE` | `Claude Code` | Notification title |
| `TEXT_DONE` | `Task finished` | Body of the "turn finished" notification |
| `TEXT_INPUT` | `Needs your input` | Fallback body when Claude does not say why it is waiting |

After changing `WS_PORT` or `TOKEN` by hand, run `bin/serverctl.sh restart`. To replace the
token, `bin/serverctl.sh rotate-token` does both.

On a dev host shared with other people, each user needs a port of their own:
`install.sh --port 22324` (and `setup.sh <host> --port 22324` on the laptop). A port that is
already taken is reported when the server starts.

## Day-to-day

| Where | Command | What it does |
|---|---|---|
| dev host | `bin/serverctl.sh status` | Is the server up, how many browsers are connected |
| dev host | `bin/serverctl.sh enable` | Run the server as a systemd user unit, across reboots |
| dev host | `bin/serverctl.sh token` | Print the token for the extension's options page |
| dev host | `bin/serverctl.sh rotate-token` | Replace the token; the old one stops working at once |
| dev host | `selftest.sh` | Config, hooks, server, browser, and one real notification |
| laptop | `curl http://127.0.0.1:22323/health` | Is the forward up, and which host answers |
| laptop | extension options page | Connection state, tunnel probe, test notification |

Nothing arrives? [docs/troubleshooting.md](docs/troubleshooting.md) walks through it.
How the pieces fit and why they are built this way: [docs/how-it-works.md](docs/how-it-works.md).

## Uninstall

```bash
~/claude-notify/uninstall.sh       # dev host: removes the hooks, stops the server
tunnel/uninstall-macos.sh          # Mac:     removes the launchd agent
tunnel/uninstall-linux.sh          # Linux:   removes the systemd unit
# Windows: Unregister-ScheduledTask -TaskName claude-notify-tunnel -Confirm:$false
#          Remove-Item -Recurse $env:LOCALAPPDATA\claude-notify
```

Then remove the extension in `chrome://extensions`. Plugin users: `/plugin uninstall
remote-notify`.

## Development

```bash
make test      # python3 -m unittest — no dependencies
make lint      # shellcheck, ruff, eslint, claude plugin validate
make package   # dist/claude-notify-extension-<version>.zip
```

CI runs the tests on Linux and macOS and lints the PowerShell installer on Windows. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
