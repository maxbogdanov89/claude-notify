# claude-notify

Desktop notifications for Claude Code when Claude runs on a **remote host** — a dev server, a
VM, a container — and you watch it from a terminal or IDE on your laptop.

Works on macOS, Windows and Linux: the notification is raised by a browser extension, so the
only thing that has to exist on your machine is a Chromium browser.

## Why this exists

Claude Code can notify you when a turn finishes, but every built-in channel talks to the
terminal: OSC 9 (`iterm2`), OSC 777, or the bell. `preferredNotifChannel: "auto"` picks the
method from the terminal's name and only knows `Apple_Terminal`, `iTerm.app`, `kitty` and
`ghostty` — anything else resolves to `no_method_available`, and the notification is built
and silently dropped.

That is what happens in a JetBrains IDE terminal (`JetBrains-JediTerm`), in many IDE
integrations, and over most SSH/tmux setups: the sequences are swallowed somewhere between
the remote process and your desktop. Setting the channel by hand does not help if the
emulator ignores the escape codes — verify before you believe it, by writing the sequence
straight to the terminal:

```bash
printf '\033]9;probe\007' > /dev/pts/N     # OSC 9   (the "iterm2" channel)
printf '\033]777;notify;t;probe\007' > /dev/pts/N
printf '\a' > /dev/pts/N                   # bell
```

(`N` from `readlink /proc/<claude-pid>/fd/1`. Hook child processes have no controlling tty,
so `/dev/tty` will not work.)

If none of them produce anything, this project is the way around: it leaves the terminal out
of it entirely.

## How it works

```
Claude Code hook  ->  notify server (dev host, 127.0.0.1:22323)
                              |
                   SSH local forward from your laptop
                              |
                browser extension  ->  desktop notification
```

Nothing connects *to* your laptop — it reaches out, over SSH you already have. The server
binds to loopback only: an unauthenticated "show this text" endpoint has no business
listening on a network interface.

Claude Code hooks fire on three events:

| Hook | Meaning |
|---|---|
| `UserPromptSubmit` | records when the turn started |
| `Stop` | the turn finished — "Task finished" |
| `Notification` | Claude is waiting for you — a permission prompt, or a question it asked. The notification carries Claude's own reason ("Claude needs your permission to use Bash", "Claude needs your input") and sticks until you dismiss it |

A finished turn is announced only if it ran at least `MIN_SECONDS` (60 by default), so short
exchanges stay quiet. The subtitle is the project folder name, so parallel sessions are
distinguishable.

Everything is fire-and-forget with a short timeout and always exits 0: a stopped server, a
dropped tunnel or a closed laptop can never delay or fail a turn. With no `config.env` the
hooks are a silent no-op, so the same checkout is harmless on a machine where nobody set it
up.

## Install

### From your laptop, one command (recommended)

Clone this repo **on your laptop** and point it at the dev host. It sets up both machines:
copies itself over, registers the hooks, starts the server, installs the port forward so it
comes back after a reboot, and drops the extension where you can load it.

macOS / Linux:

```bash
git clone <this> ~/claude-notify && cd ~/claude-notify
./setup.sh <dev-host>            # --dry-run first if you want to see the plan
```

Windows (needs the built-in OpenSSH client, Windows 10 1809+):

```powershell
git clone <this> $env:USERPROFILE\claude-notify; cd $env:USERPROFILE\claude-notify
.\setup.ps1 <dev-host>           # -DryRun to see the plan
```

`<dev-host>` is anything `ssh` already reaches — a `Host` alias from your ssh config, or
`user@host`. If `ssh <dev-host> true` does not work without a prompt, fix that first;
everything else builds on it.

Options: `--remote-dir`, `--port`, `--dry-run`
(PowerShell: `-RemoteDir`, `-LocalPort`, `-DryRun`).

### Or by hand, on the dev host

```bash
git clone <this> ~/claude-notify
~/claude-notify/install.sh
```

It creates `config.env`, registers the hooks in `~/.claude/settings.json` (merging — it will
not clobber hooks you already have), starts the server and prints the laptop-side steps.

## The port forward

The browser reaches the server through SSH. **`setup.sh` and `setup.ps1` do this for you** —
they install the forward for your OS and then verify it actually answers before reporting
success. The rest of this section is for setting it up by hand, or for understanding what
they installed.

- **macOS** — `tunnel/install-macos.sh <dev-host> [--port N]` installs a launchd agent that
  keeps the forward up across reboots, sleep and network changes. Your `~/.ssh/config` is not
  modified; the forward lives in the agent's command line, so `tunnel/uninstall-macos.sh`
  removes every trace.
- **Windows** — `setup.ps1` registers a scheduled task that runs at logon and restarts the
  forward if it drops.
- **Linux** — `tunnel/install-linux.sh <dev-host> [--port N]` installs a systemd user unit
  with `Restart=always`, enables it and starts it. `--dry-run` prints the unit without
  writing anything; `tunnel/uninstall-linux.sh` removes it. Add
  `loginctl enable-linger $USER` if you want the forward up while you are not logged in.

If your IDE connects to the dev host over SSH (JetBrains Remote Development, VS Code Remote),
its port-forwarding UI can hold the port instead — then there is no separate process at all,
and the forward lives exactly as long as the remote project is open.

For a one-off check, without installing anything:

```bash
ssh -N -L 22323:127.0.0.1:22323 <dev-host>
```

Confirm from the **laptop**: `curl http://127.0.0.1:22323/health` answers with the machine
that replied:

```json
{"clients": 0, "host": "dev-host-name", "pid": 12345}
```

Check the `host` field. If it is your laptop's own name, a stray notify server is running
locally and has taken the port — the forward cannot bind, and the extension talks to that
local server, which nobody ever pushes to. Stop it with `bin/serverctl.sh stop` on the laptop.
Running the same check from a terminal on the dev host proves nothing: that is the server
replying to itself.

## The extension

**If the project folder is on the same machine as the browser** — which it is when you ran
`setup.sh` / `setup.ps1` from your laptop — point the browser straight at it, no copying:

```
chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  <project>/extension
```

After you pull changes to the project, press **Reload** on the extension's card and you are
up to date.

**If Claude Code and the browser are on different machines** — you installed by hand on the
dev host — copy the folder over first, because the browser's file picker cannot see the dev
host:

```bash
rm -rf ~/claude-notify-extension
scp -r <dev-host>:~/claude-notify/extension ~/claude-notify-extension
```

Copy into a path that does not exist yet. `scp -r` into a directory that already exists puts
the copy *inside* it (`~/claude-notify-extension/extension`), and the browser quietly keeps
running the old files — which looks exactly like "my fix did not work". Then load
`~/claude-notify-extension`, and re-run the copy plus **Reload** whenever the extension
changes.

Works in Chrome, Edge, Brave, Arc, Vivaldi. Firefox would need an MV2-style manifest, not
done here.

The options page shows what is going on, which is where to look first when nothing arrives:

- **Service worker** — `connected`, or the last error.
- **tunnel** — an independent probe opened from the page itself, so it separates "the forward
  is down" from "the worker is down".
- **Send test notification** — raised locally, in the browser, bypassing the socket entirely.
  If this does not appear, the OS is suppressing your browser's notifications and nothing
  else in this project can help.

## Keeping the server up

`bin/serverctl.sh start | stop | restart | status | log`.

To survive a reboot of the dev host, save this as
`~/.config/systemd/user/claude-notify.service` and `systemctl --user enable --now claude-notify`:

```ini
[Unit]
Description=claude-notify server

[Service]
ExecStart=%h/claude-notify/server/notify-server.py --port 22323
Restart=always

[Install]
WantedBy=default.target
```

(`loginctl enable-linger $USER` if you want it up while you are not logged in.)

## Gotchas worth knowing

- **MV3 service workers are killed after ~30s idle**, which would normally make a long-lived
  socket impossible. WebSocket activity resets that timer, so the server pings every 20s
  specifically to keep the worker alive. Without that ping the extension would go quiet after
  half a minute. An alarm every 30s is the backstop for a worker that was killed anyway.
- Unpacked extensions make Chrome show a "Disable developer mode extensions" bubble at every
  start. Pack it (`chrome://extensions` → Pack extension) or push it via enterprise policy if
  that bothers you.
- Notifications stop at the browser: if the browser is closed, nothing arrives. That is the
  trade for needing nothing system-level on your laptop.

## Layout

```
setup.sh / setup.ps1          run on your LAPTOP: sets up both machines end to end
pull.sh                       run on your LAPTOP: refresh the project from the dev host
install.sh / uninstall.sh     run on the DEV HOST: register / remove the hooks
selftest.sh                   end-to-end check, run on the dev host
bin/notify.sh                 hook entrypoint (start | done | input)
bin/serverctl.sh              start/stop the notify server
server/notify-server.py       loopback WebSocket + HTTP server, standard library only
extension/                    the browser extension
tunnel/install-macos.sh       launchd agent that keeps the forward up (run on a Mac)
tunnel/install-linux.sh       systemd user unit, same job (run on a Linux laptop)
config.env.example            copy to config.env (git-ignored)
```

## Uninstall

```bash
~/claude-notify/uninstall.sh          # dev host: removes the hooks
~/claude-notify/bin/serverctl.sh stop # dev host: stops the server
tunnel/uninstall-macos.sh             # Mac:     removes the launchd agent
tunnel/uninstall-linux.sh             # Linux:   removes the systemd unit
# Windows: Unregister-ScheduledTask -TaskName claude-notify-tunnel -Confirm:$false
```

Plus: remove the extension in `chrome://extensions`.
