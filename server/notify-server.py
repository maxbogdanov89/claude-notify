#!/usr/bin/env python3
"""claude-notify loopback server.

Bridges the hook (which runs on this host) and a browser extension (which runs on your
laptop and reaches this port through an SSH local forward). Standard library only.

One port speaks two protocols:

  POST /notify   {"title":..., "body":..., "subtitle":..., "event":...}  -> 200
                 broadcast to every connected browser
  GET  /health                          -> 200 {"clients":N,"host":...,"pid":...,"version":...}
  GET  /?token=...  with Upgrade: websocket                             -> WebSocket stream

Who may talk to it:

  * Only the loopback interface by default. The port reaches your laptop through SSH, never
    through a network interface.
  * No web page. A browser sends an Origin header with every WebSocket handshake and every
    cross-site request, and loopback ports are reachable from any tab — so any request that
    carries an Origin other than a browser extension's is refused outright.
  * With TOKEN set in config.env, only holders of it: POST /notify needs
    "Authorization: Bearer <token>", and a WebSocket needs ?token=<token>. On a host shared
    with other users, that is what keeps them from reading or forging your notifications.

  * No DNS-rebinding page: the Host header must name the loopback interface.

The server pings every WebSocket every PING_SECONDS and forgets a browser it has heard
nothing from — no pong, no keepalive — for STALE_SECONDS. Through an SSH forward the TCP
peer is the local sshd, which keeps accepting bytes for a laptop that went to sleep, so a
failed send alone would take minutes to notice. The pings do not keep the
extension alive: pings are answered inside the browser's network stack and never reach the
service worker. The extension does that itself by sending a small text message every 20s,
which the server reads and ignores.

Robustness against a misbehaving local client: a request head and a request body must each
arrive within REQUEST_SECONDS in total; when MAX_PENDING connections are still waiting for
theirs, the oldest one is closed to make room, so idle connections cannot lock anyone out;
frames and bodies are capped at MAX_MESSAGE; and a browser that stops reading is dropped
after SEND_TIMEOUT instead of stalling delivery to everyone else.

Usage:  notify-server.py [--config PATH] [--port 22323] [--host 127.0.0.1] [--pid-file PATH]
"""

import argparse
import base64
import collections
import hashlib
import hmac
import json
import os
import signal
import socket
import struct
import sys
import threading
import time
from urllib.parse import parse_qs, urlsplit

__version__ = "1.2.1"

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
PING_SECONDS = 20
STALE_SECONDS = 2 * PING_SECONDS + 5   # silence after which a browser is presumed gone
MAX_MESSAGE = 64 * 1024          # request bodies and client frames; notifications are tiny
MAX_PENDING = 32                 # connections still in the handshake / a plain HTTP request
MAX_CLIENTS = 16                 # authorised browsers
REQUEST_SECONDS = 5              # the whole head, and then the whole body, within this
SEND_TIMEOUT = 5                 # a browser that does not take a frame within this is dropped
EXTENSION_ORIGIN = "chrome-extension://"
LOOPBACK_HOSTS = {"127.0.0.1", "localhost", "[::1]"}

# Close codes. 4000-4999 are reserved for applications; 4401 mirrors HTTP 401 so the
# extension can tell "wrong token" from "nobody listening".
CLOSE_NORMAL = 1000
CLOSE_TOO_BIG = 1009
CLOSE_TRY_LATER = 1013
CLOSE_BAD_TOKEN = 4401

clients = []
clients_lock = threading.Lock()


def log(msg):
    sys.stderr.write("[%s] %s\n" % (time.strftime("%H:%M:%S"), msg))
    sys.stderr.flush()


def load_config(path):
    """Read KEY="value" lines from a shell-style config.env. Missing file -> {}."""
    values = {}
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, _, value = line.partition("=")
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                    value = value[1:-1]
                values[key.strip()] = value
    except OSError:
        pass
    return values


# ── WebSocket framing ────────────────────────────────────────────────────────

def ws_frame(payload: bytes, opcode: int = 0x1) -> bytes:
    """Server -> client frame. Server frames are never masked."""
    header = bytearray([0x80 | opcode])
    n = len(payload)
    if n < 126:
        header.append(n)
    elif n < 65536:
        header.append(126)
        header += struct.pack(">H", n)
    else:
        header.append(127)
        header += struct.pack(">Q", n)
    return bytes(header) + payload


def ws_close_frame(code: int, reason: str = "") -> bytes:
    return ws_frame(struct.pack(">H", code) + reason.encode("utf-8"), 0x8)


class FrameTooBig(Exception):
    pass


def ws_read_frame(sock, limit=MAX_MESSAGE):
    """Client -> server frame. Returns (opcode, payload) or None when the peer is gone.

    Raises FrameTooBig before reading a payload larger than `limit`, so a misbehaving
    client cannot make the server allocate whatever length it claims.
    """
    def recv_exact(n):
        buf = b""
        while len(buf) < n:
            try:
                chunk = sock.recv(n - len(buf))
            except socket.timeout:
                # The socket's timeout exists for sends. A quiet browser is normal, and giving
                # up halfway through a frame would desynchronise the stream.
                continue
            if not chunk:
                return None
            buf += chunk
        return buf

    head = recv_exact(2)
    if not head:
        return None
    opcode = head[0] & 0x0F
    masked = head[1] & 0x80
    length = head[1] & 0x7F
    if length == 126:
        ext = recv_exact(2)
        if not ext:
            return None
        length = struct.unpack(">H", ext)[0]
    elif length == 127:
        ext = recv_exact(8)
        if not ext:
            return None
        length = struct.unpack(">Q", ext)[0]
    if length > limit:
        raise FrameTooBig(length)
    mask = recv_exact(4) if masked else None
    if masked and mask is None:
        return None
    payload = recv_exact(length) if length else b""
    if payload is None:
        return None
    if mask:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return opcode, payload


def ws_accept_key(key: str) -> str:
    return base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()


class Client:
    """One browser connection. Frames come from three threads — the broadcast, the pinger
    and the socket's own reader answering pings — so every write goes through one lock;
    two interleaved sendall() calls would corrupt the stream. The socket has SEND_TIMEOUT, so
    a client that stops reading raises instead of holding the lock forever."""

    def __init__(self, sock, addr):
        self.sock = sock
        self.addr = addr
        self.lock = threading.Lock()
        self.last_seen = time.monotonic()   # any frame from the browser, pongs included

    def send(self, data: bytes):
        with self.lock:
            self.sock.sendall(data)

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def drop(client):
    with clients_lock:
        if client in clients:
            clients.remove(client)
    client.close()


# ── Broadcast ────────────────────────────────────────────────────────────────

def broadcast(message: dict) -> int:
    data = ws_frame(json.dumps(message).encode("utf-8"))
    with clients_lock:
        targets = list(clients)
    delivered = 0
    for client in targets:
        try:
            client.send(data)
            delivered += 1
        except OSError:
            drop(client)
    log("notify %r -> %d client(s)" % (str(message.get("body"))[:80], delivered))
    return delivered


def pinger():
    frame = ws_frame(b"", 0x9)
    while True:
        time.sleep(PING_SECONDS)
        with clients_lock:
            targets = list(clients)
        now = time.monotonic()
        for client in targets:
            if now - client.last_seen > STALE_SECONDS:
                log("browser from %s silent for %ds, dropped" % (
                    client.addr[0], now - client.last_seen))
                drop(client)
                continue
            try:
                client.send(frame)
            except OSError:
                drop(client)


# ── HTTP ─────────────────────────────────────────────────────────────────────

def read_request(sock):
    """Reads the request head. The deadline covers the whole head, not each recv(), so a
    client dripping one byte at a time cannot hold the connection open."""
    deadline = time.monotonic() + REQUEST_SECONDS
    buf = b""
    while b"\r\n\r\n" not in buf:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None, None, b""
        sock.settimeout(remaining)
        chunk = sock.recv(4096)
        if not chunk:
            return None, None, b""
        buf += chunk
        if len(buf) > MAX_MESSAGE:
            return None, None, b""
    head, _, rest = buf.partition(b"\r\n\r\n")
    lines = head.decode("latin-1").split("\r\n")
    request_line = lines[0]
    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, _, v = line.partition(":")
            headers[k.strip().lower()] = v.strip()
    return request_line, headers, rest


def http_reply(sock, status, body=b"", ctype="application/json"):
    # Deliberately no Access-Control-Allow-Origin: no web page has any business reading
    # these responses.
    sock.sendall(
        ("HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n"
         "Connection: close\r\n\r\n" % (status, ctype, len(body))).encode() + body
    )


def host_allowed(headers):
    """Only the loopback names. A page that rebinds its own domain to 127.0.0.1 still sends
    its domain as Host, and must not be able to read even /health. The port is not compared:
    a forward may map any laptop port onto the server's."""
    host = headers.get("host", "")
    name = host.rsplit(":", 1)[0] if not host.endswith("]") else host
    return name.lower() in LOOPBACK_HOSTS


def token_matches(expected, given):
    if not expected:
        return True
    return hmac.compare_digest(expected.encode("utf-8"), (given or "").encode("utf-8"))


class Server:
    def __init__(self, token=""):
        self.token = token
        # Connections still waiting for their request, oldest first.
        self.pending = collections.OrderedDict()
        self.pending_lock = threading.Lock()

    def serve(self, srv, stopping):
        while not stopping.is_set():
            try:
                sock, addr = srv.accept()
            except socket.timeout:
                continue   # wakes up every second to look at `stopping`; see main()
            except OSError as exc:
                # EMFILE and friends: wait for connections to drain instead of dying.
                log("accept failed: %s" % exc)
                time.sleep(0.5)
                continue
            # Full: the oldest waiting connection makes room. Refusing the new one instead
            # would let anyone holding MAX_PENDING idle sockets lock everybody out.
            evicted = None
            with self.pending_lock:
                if len(self.pending) >= MAX_PENDING:
                    evicted, _ = self.pending.popitem(last=False)
                self.pending[sock] = None
            if evicted is not None:
                try:
                    evicted.shutdown(socket.SHUT_RDWR)   # its handler's recv() returns now
                except OSError:
                    pass
            try:
                threading.Thread(target=self.handle, args=(sock, addr), daemon=True).start()
            except RuntimeError as exc:
                log("cannot start a thread: %s" % exc)
                self.done_waiting(sock)
                sock.close()

    def done_waiting(self, sock):
        with self.pending_lock:
            self.pending.pop(sock, None)

    def handle(self, sock, addr):
        """Counts as pending until the request is answered or the socket has become an
        authorised WebSocket, which then lives outside the cap."""
        def release():
            self.done_waiting(sock)

        try:
            request_line, headers, rest = read_request(sock)
            if not request_line:
                sock.close()
                return
            method, _, tail = request_line.partition(" ")
            target = urlsplit(tail.split(" ")[0])
            path = target.path

            sock.settimeout(SEND_TIMEOUT)
            origin = headers.get("origin")
            if origin is not None and not origin.startswith(EXTENSION_ORIGIN):
                log("refused origin %r" % origin[:100])
                http_reply(sock, "403 Forbidden", b'{"error":"origin not allowed"}')
                sock.close()
                return
            if not host_allowed(headers):
                log("refused host %r" % headers.get("host", "")[:100])
                http_reply(sock, "403 Forbidden", b'{"error":"host not allowed"}')
                sock.close()
                return

            if headers.get("upgrade", "").lower() == "websocket":
                given = parse_qs(target.query).get("token", [""])[0]
                self.websocket(sock, addr, headers, token_matches(self.token, given), release)
                return

            if method == "POST" and path == "/notify":
                self.notify(sock, headers, rest)
                return

            if method == "GET" and path == "/health":
                with clients_lock:
                    n = len(clients)
                # The hostname is here so a /health check from a laptop can tell whether it
                # is talking to the dev host through the forward, or to a stray local server
                # that grabbed the same port. That distinction is invisible otherwise.
                http_reply(sock, "200 OK", json.dumps({
                    "clients": n,
                    "host": socket.gethostname(),
                    "pid": os.getpid(),
                    "version": __version__,
                    "auth": bool(self.token),
                }).encode())
                sock.close()
                return

            http_reply(sock, "404 Not Found", b'{"error":"not found"}')
            sock.close()
        except Exception as exc:  # one bad connection must never take the server down
            log("connection error: %s" % exc)
            try:
                sock.close()
            except OSError:
                pass
        finally:
            release()

    def notify(self, sock, headers, rest):
        auth = headers.get("authorization", "")
        given = auth[7:] if auth.lower().startswith("bearer ") else ""
        if not token_matches(self.token, given):
            http_reply(sock, "401 Unauthorized", b'{"error":"bad token"}')
            sock.close()
            return
        try:
            length = int(headers.get("content-length", "0") or 0)
        except ValueError:
            length = -1
        if length < 0 or length > MAX_MESSAGE:
            http_reply(sock, "413 Payload Too Large", b'{"error":"too large"}')
            sock.close()
            return
        body = rest
        deadline = time.monotonic() + REQUEST_SECONDS
        while len(body) < length:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                http_reply(sock, "408 Request Timeout", b'{"error":"body too slow"}')
                sock.close()
                return
            sock.settimeout(remaining)
            try:
                chunk = sock.recv(length - len(body))
            except socket.timeout:
                continue
            if not chunk:
                break
            body += chunk
        sock.settimeout(SEND_TIMEOUT)
        try:
            message = json.loads(body.decode("utf-8") or "{}")
            if not isinstance(message, dict):
                raise ValueError("not an object")
        except ValueError:
            http_reply(sock, "400 Bad Request", b'{"error":"bad json"}')
            sock.close()
            return
        delivered = broadcast(message)
        http_reply(sock, "200 OK", json.dumps({"ok": True, "delivered": delivered}).encode())
        sock.close()

    def websocket(self, sock, addr, headers, authorized, release):
        key = headers.get("sec-websocket-key", "")
        if not key:
            http_reply(sock, "400 Bad Request", b'{"error":"missing Sec-WebSocket-Key"}')
            sock.close()
            return
        sock.sendall(
            ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
             "Connection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n"
             % ws_accept_key(key)).encode()
        )
        if not authorized:
            # Finish the handshake and close with a distinct code rather than answering 401:
            # a browser reports every failed handshake as the same opaque error, and "wrong
            # token" deserves a better message than "nothing is listening".
            log("browser from %s refused: bad token" % addr[0])
            try:
                sock.sendall(ws_close_frame(CLOSE_BAD_TOKEN, "invalid token"))
            finally:
                sock.close()
            return

        client = Client(sock, addr)
        with clients_lock:
            full = len(clients) >= MAX_CLIENTS
            if not full:
                clients.append(client)
            total = len(clients)
        if full:
            log("browser from %s refused: %d clients already" % (addr[0], total))
            try:
                sock.sendall(ws_close_frame(CLOSE_TRY_LATER, "too many clients"))
            finally:
                sock.close()
            return
        release()
        log("browser connected from %s (%d total)" % (addr[0], total))
        try:
            client.send(ws_frame(json.dumps(
                {"event": "hello", "title": "claude-notify", "body": "connected",
                 "version": __version__}
            ).encode()))
            while True:
                frame = ws_read_frame(sock)
                if frame is None:
                    break
                opcode, payload = frame
                client.last_seen = time.monotonic()
                if opcode == 0x8:      # close: echo it, as RFC 6455 asks
                    client.send(ws_close_frame(CLOSE_NORMAL))
                    break
                if opcode == 0x9:      # ping -> pong
                    client.send(ws_frame(payload, 0xA))
                # Text frames are the extension's keepalives: read and ignored.
        except FrameTooBig:
            try:
                client.send(ws_close_frame(CLOSE_TOO_BIG, "message too big"))
            except OSError:
                pass
        except OSError:
            pass
        drop(client)
        with clients_lock:
            left = len(clients)
        log("browser disconnected (%d left)" % left)


def main(argv=None):
    ap = argparse.ArgumentParser(description="claude-notify loopback server")
    ap.add_argument("--config", help="config.env to read WS_PORT and TOKEN from")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, help="overrides WS_PORT from the config")
    ap.add_argument("--pid-file", help="written once the port is bound, removed on exit")
    ap.add_argument("--version", action="version", version="%(prog)s " + __version__)
    args = ap.parse_args(argv)

    config = load_config(args.config) if args.config else {}
    port = args.port or int(config.get("WS_PORT") or 22323)
    token = config.get("TOKEN", "")

    # Before anything else: a SIGTERM that arrived before the handler existed would kill the
    # process without the cleanup below. The handler only sets a flag. Raising SystemExit
    # from it is not reliable: Python runs a handler wherever the main thread happens to be,
    # and an exception raised inside a weakref or GC callback is printed and dropped, so
    # the server went on running.
    stopping = threading.Event()

    def stop(*_):
        stopping.set()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((args.host, port))
    except OSError as exc:
        log("cannot listen on %s:%d: %s" % (args.host, port, exc))
        sys.exit(1)
    srv.listen(16)
    # The accept loop wakes up every second to look at the flag. The kernel may also deliver
    # SIGTERM to another thread and leave accept() asleep; the timeout covers that too.
    srv.settimeout(1)
    log("claude-notify %s listening on %s:%d (%s)" % (
        __version__, args.host, port,
        "token required" if token else "NO TOKEN — any local user can connect"))

    try:
        # Written only after bind() succeeded: of two servers racing for the port, the one
        # that lost exits before it could overwrite the winner's PID.
        if args.pid_file:
            with open(args.pid_file, "w") as fh:
                fh.write("%d\n" % os.getpid())
        threading.Thread(target=pinger, daemon=True).start()
        Server(token).serve(srv, stopping)
        log("bye")
    finally:
        if args.pid_file:
            try:
                with open(args.pid_file) as fh:
                    mine = fh.read().strip() == str(os.getpid())
                if mine:
                    os.unlink(args.pid_file)
            except OSError:
                pass


if __name__ == "__main__":
    main()
