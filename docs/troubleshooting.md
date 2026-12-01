# Troubleshooting

Work from the dev host outwards. Each step rules out one link of the chain.

## 1. On the dev host: `selftest.sh`

```bash
~/claude-notify/selftest.sh
```

It checks the config, the token, the hooks, the server and whether a browser is attached,
then sends one real notification. The first `FAIL` is where to look.

## 2. On the laptop: is the forward up?

```bash
curl http://127.0.0.1:22323/health
```

```json
{"clients": 1, "host": "my-dev-box", "pid": 12345, "version": "1.2.0", "auth": true}
```

- **Connection refused** — the forward is down. Check whatever holds it:
  - macOS: `tail ~/Library/Logs/com.claude-notify.tunnel.err`
  - Linux: `systemctl --user status claude-notify-tunnel.service`
  - Windows: `Get-Content $env:LOCALAPPDATA\claude-notify\tunnel.log -Tail 20` (what ssh
    said each time it exited); the task itself is `claude-notify-tunnel` in Task Scheduler
  - or run it in the foreground to see ssh's own error:
    `ssh -N -L 22323:127.0.0.1:22323 my-dev-box`
- **`host` is your laptop's name** — a stray notify server is running *on the laptop* and
  holds the port, so the forward cannot bind and the extension talks to a server nobody ever
  posts to. Stop it: `bin/serverctl.sh stop` on the laptop.
- **`"clients": 0`** — the forward works, but the extension is not connected: see step 3.

Running the same `curl` on the dev host proves nothing about the forward: that is the server
answering itself.

## 3. In the browser: the options page

`chrome://extensions` → claude-notify → **Details** → **Extension options**.

- **Service worker: connected** — the extension holds a socket. If notifications still do
  not appear, press **Send test notification**: it is raised locally, without the server. If
  even that does not show, the OS is suppressing your browser's notifications — on macOS:
  System Settings → Notifications → your browser; on Windows: Settings → System →
  Notifications; also check Focus / Do Not Disturb.
- **tunnel: … token was rejected** — the token in the extension does not match the dev
  host's. Print the right one with `bin/serverctl.sh token` on the dev host and paste it, or
  re-run `setup.sh`.
- **tunnel: nothing listening** — back to step 2.
- **Port or token "set on this page"** but setup has since changed them — press **Use the
  values from setup** to drop the manual override.
- **service worker not responding** — click **service worker** on the extension's card in
  `chrome://extensions` and read its Console; a startup error there is why it never
  connects.

## "port … is already taken"

`bin/serverctl.sh start` found something else listening on the port — most often another
user on the same dev host running claude-notify on the default one. Pick a free port for
yourself on both ends:

```bash
~/claude-notify/install.sh --port 22324                 # dev host
./setup.sh my-dev-box --port 22324                      # laptop
```

## The extension and the project are on different machines

If you installed by hand on the dev host, the browser's file picker cannot see that folder.
Copy the extension over first, into a path that does **not** exist yet:

```bash
rm -rf ~/claude-notify-extension
scp -r my-dev-box:~/claude-notify/extension ~/claude-notify-extension
```

`scp -r` into a directory that already exists puts the copy *inside* it
(`~/claude-notify-extension/extension`), and the browser quietly keeps running the old
files — which looks exactly like "my fix did not work". Simpler still: clone the repository
on the laptop and run `setup.sh` from there.

## Notifications arrive twice

The hooks are registered twice — usually once by `install.sh` in `~/.claude/settings.json`
and once by the plugin or a project's `.claude/settings.json`. Keep one: `uninstall.sh`
removes the `settings.json` entries, or `/plugin uninstall remote-notify` removes the
plugin's.

A second open copy of the options page or a leftover socket also counts as a client;
`/health` shows how many there are.

## Finished turns never notify, prompts do

That is `MIN_SECONDS` at work: turns shorter than 60 seconds stay quiet. Set it to `0` in the
config to hear about every turn.

## Is it really the terminal?

The reason this project exists is that terminal notifications get lost. You can confirm that
for your setup by writing the escape sequences straight to Claude's terminal:

```bash
pts=$(readlink /proc/<claude-pid>/fd/1)     # e.g. /dev/pts/3
printf '\033]9;probe\007' > "$pts"           # OSC 9   (the "iterm2" channel)
printf '\033]777;notify;t;probe\007' > "$pts"
printf '\a' > "$pts"                         # bell
```

Hook processes have no controlling terminal, so `/dev/tty` does not work for this. If none
of the three produce anything on your desktop, the terminal is swallowing them, and
claude-notify is the way around it.

## Unpacked extension warning

Chrome shows a "Disable developer mode extensions" bubble at start-up for unpacked
extensions. Pack the extension (`make package`, or `chrome://extensions` → Pack extension)
or install it through enterprise policy if that bothers you.
