# How it works

```mermaid
sequenceDiagram
    participant CC as Claude Code (dev host)
    participant H as notify.sh hook
    participant S as notify server (127.0.0.1:22323)
    participant E as extension (laptop)
    participant OS as OS notification centre

    E->>S: WebSocket ?token=… over the SSH local forward
    S-->>E: {"event":"hello"}
    loop every 20 s
        E->>S: {"event":"keepalive"} (keeps the MV3 service worker alive)
        S-->>E: ping (notices a browser that vanished)
    end
    CC->>H: UserPromptSubmit → notify.sh start
    Note over H: records the start time per session
    CC->>H: Stop → notify.sh done
    Note over H: turn ran ≥ MIN_SECONDS?
    H->>S: POST /notify (Bearer token), fire and forget
    S-->>E: {"title","body","subtitle","event"}
    E->>OS: chrome.notifications.create
```

## The pieces

| Piece | Runs on | Job |
|---|---|---|
| `bin/notify.sh` | dev host, as a Claude Code hook | Turn a hook event into a POST, or stay quiet |
| `server/notify-server.py` | dev host | Loopback HTTP + WebSocket server, broadcast to every connected browser |
| `extension/` | laptop, in the browser | Hold a WebSocket to the forwarded port, raise desktop notifications |
| `tunnel/*`, `setup.ps1` | laptop | Keep `ssh -L 22323:127.0.0.1:22323 dev-host` up across reboots |
| `setup.sh`, `setup.ps1` | laptop | Do all of the above in one command |

## Design decisions

### Why a browser extension

The notification has to be raised on the laptop, and the dev host cannot reach the laptop:
it usually sits behind NAT, a VPN or a jump host. So the laptop has to open the connection.
That leaves two options: a native agent on each OS (launchd + `osascript`, a Windows
service, `notify-send`…), or something that already runs everywhere and can show
notifications. A browser extension gives a single code path for macOS, Windows and Linux,
installs without admin rights, and uses the OS's own notification centre with its focus
modes. The trade-off: when the browser is closed, nothing arrives.

An earlier version used SSH → `osascript` on the Mac. It worked, but it was macOS-only and
needed the dev host to reach the laptop, so it was dropped in favour of this single path.

### Why an SSH local forward

The SSH access is already there and already authenticated. The forward is opened by the
laptop, so no inbound port has to be opened anywhere, and the server can bind to loopback
only. `ExitOnForwardFailure=yes` plus `ServerAliveInterval` and a supervisor (launchd
`KeepAlive`, systemd `Restart=always`, a scheduled task with restarts) bring it back after
sleep, network changes and dev host reboots.

### Keeping an MV3 service worker alive

Manifest V3 service workers are terminated after about 30 seconds without events, which
would normally rule out a long-lived socket. Since Chrome 116, sending or receiving a
WebSocket *message* resets that timer (hence `minimum_chrome_version: 116`). Ping and pong
frames do not count: the browser's network stack answers them and the worker never sees
them. So the worker sends a tiny text message every 20 seconds itself — Chrome's documented
pattern — and the server reads and ignores it. The server's own pings only detect a browser
that vanished without closing (a sleeping laptop, a dropped forward). A `chrome.alarms` alarm
every 30 seconds is the backstop: if the worker was killed anyway (browser restart,
suspended laptop), the alarm wakes it and it reconnects with exponential backoff.

The keepalive goes from the extension to the server, not the other way, for compatibility as
well: an extension older than the server would show any unexpected text message as a
notification.

The reconnect logic guards against a subtle leak: when a socket is replaced, the old one's
`onclose` can fire *after* the new socket has been stored, and would null it out, orphaning a
live connection that the server keeps broadcasting to. Every handler therefore checks that
it still belongs to the current socket, and a deliberate teardown detaches the handlers
before closing.

### Who may talk to the server

A loopback port on the laptop is reachable from every browser tab, so "it's only on
127.0.0.1" is not a security boundary. Two checks close it:

1. **Origin.** Browsers attach an `Origin` header to every WebSocket handshake and every
   cross-site request, and a page cannot forge it. The server refuses any request whose
   origin is not `chrome-extension://…`, and sends no CORS headers. Tools like `curl` and
   the hook send no `Origin` at all.
2. **Token.** On a dev host shared with other users, anyone could connect to a loopback
   port. `install.sh` generates a random token; hooks send it as a bearer token, the
   extension as a query parameter (browsers cannot set headers on a WebSocket handshake).
   Comparison is constant-time. The hook passes the token through the environment, not
   argv, because `ps` shows every process's arguments to every user.

A wrong token gets a completed handshake followed by close code **4401**, not an HTTP 401: a
browser reports every failed handshake as the same opaque error, and "wrong token" deserves
a better message than "nothing is listening".

### Hooks must never cost a turn

Every path in `notify.sh` exits 0. The POST runs in a detached background subshell with a
3-second timeout, so a dead server, a dropped forward or a closed laptop are invisible to
Claude Code. With no config file the hook is a no-op, so a vendored copy is harmless on a
machine where nobody set it up.

### A server with no dependencies

The server implements the small part of RFC 6455 it needs — the handshake, framing in both
directions, masking, ping/pong and close — on top of `socket` and `threading`. It runs on any
Python 3.9+ that ships with the dev host, with nothing to `pip install`. Each connection has
a send lock, because the broadcast, the pinger and ping replies write from different
threads, and two interleaved `sendall()` calls would corrupt the stream.

Anything that can reach a loopback port can misbehave, so every resource is bounded: client
frames and request bodies are capped at 64 KiB (checked against the declared length before
anything is read); a request head must arrive within 5 seconds in total, so a client that
drips one byte at a time cannot hold a thread; at most 32 connections may be in the
handshake at once; and a browser that stops reading is dropped after a 5-second send timeout
instead of stalling the broadcast for everyone else. The accept loop survives running out of
file descriptors by backing off instead of exiting.

### Where the config lives

`~/.config/claude-notify/config.env`, outside the project. The Claude Code plugin is
installed into a versioned cache directory that is replaced on every update, so a config
kept next to the code would be lost; the plugin's hooks and a server started from a separate
checkout also need to agree on one file, so that location always wins. A `config.env` in the
project folder, where 1.0 kept it, is read only when the shared one does not exist, and
`install.sh` moves it over. Edits go through one helper that rewrites a single key whatever
its quoting, through a temporary file and a rename.

Runtime files — the pid file, the server log and the hooks' per-session timestamps — live in
`$XDG_RUNTIME_DIR/claude-notify`, or `~/.local/state/claude-notify` where that is not set,
created `0700` and refused if it turns out to be a symlink or someone else's. A predictable
path under a shared `/tmp` would let another user plant a symlink where the log is written.

### Who owns the server process

The server writes its own pid file once it has bound the port. Two `serverctl.sh ensure`
calls racing at session start therefore cannot leave a pid file pointing at the loser, which
exits as soon as its `bind()` fails. With the systemd unit installed, `serverctl.sh`
delegates start, stop, restart and logs to `systemctl --user` and `journalctl`, so the two
never fight over the port. On a host shared with other users, a port taken by someone else's
server is reported with the fix (`install.sh --port N`) instead of failing silently.
