# claude-notify

Desktop notifications for Claude Code when Claude runs on a **remote host** — a dev server, a
VM, a container — and you watch it from a terminal or IDE on your laptop.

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

Claude Code hooks fire on three events. A small script turns them into a notification and
hands it to a transport:

| Hook | Meaning |
|---|---|
| `UserPromptSubmit` | records when the turn started |
| `Stop` | the turn finished — "Task finished" |
| `Notification` | Claude is waiting for you — "Needs your input" |

Transports:

- **`ssh`** — opens a short SSH connection to your Mac and runs
  `osascript -e 'display notification ...'`. A real Notification Center entry.
- **`ws`** — hands the message to a tiny local server that a browser extension reads.
  No inbound SSH on your machine. (See `extension/`.)

A finished turn is announced only if it ran at least `MIN_SECONDS` (60 by default), so short
exchanges stay quiet. The notification subtitle is the project folder name, so parallel
sessions are distinguishable.

Everything is fire-and-forget with a 4-second connect timeout and always exits 0: a sleeping
laptop, a dropped tunnel or a stopped server can never delay or fail a turn. With no
`config.env` the hooks are a silent no-op, so the same checkout is harmless on a machine
where nobody set it up.

## Install

### From your laptop, one command (recommended)

Clone this repo **on your laptop** and point it at the dev host. It sets up both machines:
copies itself over, registers the hooks, writes the config, starts the server, authorises the
notification key, installs the tunnel so it comes back after a reboot, and drops the browser
extension where you can load it.

macOS / Linux laptop:

```bash
git clone <this> ~/claude-notify && cd ~/claude-notify
./setup.sh <dev-host>            # --dry-run first if you want to see the plan
```

Windows laptop (needs the built-in OpenSSH client):

```powershell
git clone <this> $env:USERPROFILE\claude-notify; cd $env:USERPROFILE\claude-notify
.\setup.ps1 <dev-host>          # -DryRun to see the plan
```

`<dev-host>` is anything `ssh` already reaches — a `Host` alias from your ssh config, or
`user@host`. If `ssh <dev-host> true` does not work without a prompt, fix that first;
everything else builds on it.

Options: `--transport ws|ssh|both`, `--remote-dir`, `--local-port`, `--remote-port`,
`--extension-dir`, `--dry-run` (PowerShell: `-LocalPort`, `-ExtensionDir`, `-DryRun`).

Windows gets the browser transport only — the other one raises notifications with macOS's
`osascript`, which has no Windows equivalent.

### Or by hand, on the dev host

```bash
git clone <this> ~/claude-notify
~/claude-notify/install.sh
```

The installer creates `config.env`, generates `~/.ssh/claude_notify`, registers the hooks in
`~/.claude/settings.json` (merging — it will not clobber hooks you already have) and prints
the laptop-side steps with your public key already filled in. Fill `MAC_USER` in `config.env`,
then:

```bash
~/claude-notify/selftest.sh
```

It checks config, key, reachability and sends one real notification.

## Reaching your Mac

Pick the line that matches your network and set it in `config.env`.

**Direct** — the host can reach your Mac by address:

```
MAC_HOST="192.168.1.50"
MAC_SSH_PORT="22"
```

**Through a gateway** — routable, but only via a jump host:

```
MAC_HOST="192.168.1.50"
MAC_SSH_JUMP="you@gateway.example"
```

**Reverse tunnel** — the usual case: your Mac reaches the dev host, but not the other way
round (NAT, VPN, a jump host in between). The Mac forwards its own sshd to a loopback port
on the dev host:

```
MAC_HOST="127.0.0.1"
MAC_SSH_PORT="22322"
```

On the Mac, add `RemoteForward` to the `Host` entry you already use for the dev box:

```
Host dev-box
    HostName 10.0.0.17
    User you
    ProxyJump you@gateway          # only if you go through one
    RemoteForward 22322 localhost:22
    ServerAliveInterval 30
    ServerAliveCountMax 3
    ExitOnForwardFailure yes
```

and keep `ssh -N dev-box` running. To survive reboots, save this as
`~/Library/LaunchAgents/com.local.dev-tunnel.plist` and
`launchctl load -w ~/Library/LaunchAgents/com.local.dev-tunnel.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.local.dev-tunnel</string>
    <key>ProgramArguments</key>
    <array><string>/usr/bin/ssh</string><string>-N</string><string>dev-box</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardErrorPath</key><string>/tmp/dev-tunnel.err</string>
</dict>
</plist>
```

## Browser extension (no inbound SSH on your laptop)

If you would rather not enable Remote Login, use the `ws` transport instead. Nothing connects
*to* your laptop: your laptop reaches out, over the SSH session you already have.

```
hook -> transports/ws-push.sh -> server/notify-server.py (dev host, 127.0.0.1:22323)
                                          |
                          SSH local forward from your laptop
                                          |
                            browser extension -> desktop notification
```

**1. On the dev host**

```bash
sed -i 's/^TRANSPORT=.*/TRANSPORT="ws"/' config.env   # or "both"
bin/serverctl.sh start
```

`serverctl.sh` takes `start | stop | restart | status | log`. To survive a reboot, save this
as `~/.config/systemd/user/claude-notify.service` and
`systemctl --user enable --now claude-notify`:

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

**2. Forward the port from your laptop**

The browser has to reach the notify server, and the server deliberately binds to loopback
only — an unauthenticated "show this text" endpoint has no business listening on a network
interface. So the browser gets there through a forward over SSH you already have.

The quick check, in a terminal on the laptop:

```
ssh -N -L 22323:127.0.0.1:22323 <dev-host>
```

To set it up once and forget it, copy `mac/` to the laptop and run:

```
./install-tunnel.sh <dev-host> [--local-port 22323] [--remote-port 22322] [--no-remote]
```

It installs a launchd agent that keeps the tunnel up across reboots, sleep and network
changes, starts it, and verifies the port answers. `<dev-host>` is any target `ssh` already
reaches — a `Host` block or `user@host`. Your `~/.ssh/config` is not modified: the forwards
live in the agent's command line, so `./uninstall-tunnel.sh` removes every trace. Pass
`--no-remote` to skip the reverse tunnel if you only want the browser transport.

Either way, confirm from the laptop: `curl http://127.0.0.1:22323/health` should answer
`{"clients": 0}`. **If it answers from a terminal on the dev host instead, that proves
nothing** — that is the server replying to itself.

If your IDE connects to the dev host over SSH (JetBrains Remote Development, VS Code Remote),
check whether it can forward the port for you — both have port-forwarding UIs, and a port
forwarded by the IDE needs no separate process at all. Note that only the *local* forward can
be done that way; the reverse tunnel used by the `ssh` transport cannot.

**3. Load the extension**

Copy `extension/` to the laptop first — the browser's file picker cannot see the dev host:

```
rm -rf ~/claude-notify-extension                       # see the note below
scp -r you@dev-host:~/claude-notify/extension ~/claude-notify-extension
```

`scp -r` into a directory that already exists puts the copy *inside* it
(`~/claude-notify-extension/extension`), and the browser quietly keeps running the old files
— which looks exactly like "my fix did not work". Delete the destination first, or copy to a
fresh path.

`chrome://extensions` → Developer mode on → **Load unpacked** → pick the copied folder.
Chrome will ask once for permission to show notifications. The port is configurable on the
extension's options page if 22323 is taken.

Works in any Chromium browser — Chrome, Edge, Brave, Arc, Vivaldi. Firefox needs a small
manifest change (MV2-style `background.scripts`), not done here.

**Trade-offs versus the ssh transport**

| | `ssh` | `ws` |
|---|---|---|
| On your laptop | Remote Login on, key authorised | nothing system-level |
| Persistent tunnel | reverse (`-R`) | forward (`-L`) |
| Works when | the laptop is awake | the browser is running |
| Notification is attributed to | Script Editor | your browser |
| Extra moving part | — | a server process + an unpacked extension |

Unpacked extensions make Chrome show a "Disable developer mode extensions" bubble at every
start. Pack it (`chrome://extensions` → Pack extension) or push it via enterprise policy if
that bothers you.

## Gotchas worth knowing

- Notifications raised by `osascript` are attributed to **Script Editor** in
  System Settings → Notifications, not to your IDE. If nothing appears, that is the first
  place to look.
- The notification key must be authorised on the **Mac itself**, not on a jump host you
  happen to be logged into. `grep -c claude-notify ~/.ssh/authorized_keys` on the Mac.
- Remote Login must be on: System Settings → General → Sharing.
- If the Mac user is not logged in at the console, plain `osascript` cannot reach the GUI
  session; the transport already retries through `launchctl asuser`.

## Hardening

The key is dedicated to this one purpose. To make it useless for anything else, restrict it
in `authorized_keys`:

```
command="/usr/bin/osascript -e 'display notification \"Claude Code\"'",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty ssh-ed25519 AAAA... claude-notify@host
```

That fixes the wording but limits the key to exactly one action.

## Layout

```
bin/notify.sh                 hook entrypoint (start | done | input)
bin/serverctl.sh              start/stop the notify server
transports/ssh-osascript.sh   SSH + osascript
transports/ws-push.sh         hand off to the local notify server
server/notify-server.py       loopback server the browser extension reads
extension/                    browser extension
config.env.example            copy to config.env (git-ignored)
setup.sh / setup.ps1          run on your LAPTOP: sets up both machines end to end
install.sh / uninstall.sh     run on the DEV HOST: register / remove the hooks
mac/install-tunnel.sh         launchd agent that keeps the tunnels up (run on the Mac)
selftest.sh                   end-to-end check
```

## Uninstall

```bash
~/claude-notify/uninstall.sh   # removes the hooks; leaves config.env and the key
```
