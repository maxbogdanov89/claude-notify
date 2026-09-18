#!/usr/bin/env python3
"""claude-notify loopback server.

Bridges the hook (which runs on this host) and a browser extension (which runs on your
laptop and reaches this port through an SSH local forward). Standard library only.

One port speaks two protocols:

  POST /notify   {"title":..., "body":..., "subtitle":..., "event":...}  -> 204
                 broadcast to every connected browser
  GET  /health                          -> 200 {"clients":N,"host":...,"pid":...}
  GET  /  with Upgrade: websocket                                       -> WebSocket stream

The server pings each WebSocket every PING_SECONDS. That is not just a liveness check: an
MV3 service worker is killed after ~30s idle, and WebSocket activity resets that timer, so
the ping is what keeps the extension alive without polling.

Usage:  notify-server.py [--port 22323] [--host 127.0.0.1]
"""

import argparse
import base64
import hashlib
import json
import os
import socket
import struct
import sys
import threading
import time

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
PING_SECONDS = 20

clients = []
clients_lock = threading.Lock()


def log(msg):
    sys.stderr.write("[%s] %s\n" % (time.strftime("%H:%M:%S"), msg))
    sys.stderr.flush()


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


def ws_read_frame(sock):
    """Client -> server frame. Returns (opcode, payload) or None when the peer is gone."""
    def recv_exact(n):
        buf = b""
        while len(buf) < n:
            chunk = sock.recv(n - len(buf))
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
    mask = recv_exact(4) if masked else None
    if masked and mask is None:
        return None
    payload = recv_exact(length) if length else b""
    if payload is None:
        return None
    if mask:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return opcode, payload


# ── Broadcast ────────────────────────────────────────────────────────────────

def broadcast(message: dict):
    data = ws_frame(json.dumps(message).encode("utf-8"))
    dead = []
    with clients_lock:
        targets = list(clients)
    for sock in targets:
        try:
            sock.sendall(data)
        except Exception:
            dead.append(sock)
    if dead:
        with clients_lock:
            for sock in dead:
                if sock in clients:
                    clients.remove(sock)
                try:
                    sock.close()
                except Exception:
                    pass
    log("notify %r -> %d client(s)" % (message.get("body"), len(targets) - len(dead)))


def pinger():
    while True:
        time.sleep(PING_SECONDS)
        with clients_lock:
            targets = list(clients)
        for sock in targets:
            try:
                sock.sendall(ws_frame(b"", 0x9))  # ping
            except Exception:
                with clients_lock:
                    if sock in clients:
                        clients.remove(sock)


# ── Connection handling ──────────────────────────────────────────────────────

def read_request(sock):
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(4096)
        if not chunk:
            return None, None, b""
        buf += chunk
        if len(buf) > 64 * 1024:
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
    sock.sendall(
        ("HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n"
         "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
         % (status, ctype, len(body))).encode() + body
    )


def handle(sock, addr):
    try:
        sock.settimeout(10)
        request_line, headers, rest = read_request(sock)
        if not request_line:
            sock.close()
            return
        method, _, tail = request_line.partition(" ")
        path = tail.split(" ")[0]

        if headers.get("upgrade", "").lower() == "websocket":
            key = headers.get("sec-websocket-key", "")
            accept = base64.b64encode(
                hashlib.sha1((key + WS_GUID).encode()).digest()
            ).decode()
            sock.sendall(
                ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                 "Connection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n" % accept).encode()
            )
            sock.settimeout(None)
            with clients_lock:
                clients.append(sock)
            log("browser connected from %s (%d total)" % (addr[0], len(clients)))
            sock.sendall(ws_frame(json.dumps(
                {"event": "hello", "title": "claude-notify", "body": "connected"}
            ).encode()))
            try:
                while True:
                    frame = ws_read_frame(sock)
                    if frame is None:
                        break
                    opcode, payload = frame
                    if opcode == 0x8:      # close
                        break
                    if opcode == 0x9:      # ping -> pong
                        sock.sendall(ws_frame(payload, 0xA))
            except Exception:
                pass
            with clients_lock:
                if sock in clients:
                    clients.remove(sock)
            log("browser disconnected (%d left)" % len(clients))
            sock.close()
            return

        if method == "POST" and path.startswith("/notify"):
            length = int(headers.get("content-length", "0") or 0)
            body = rest
            while len(body) < length:
                chunk = sock.recv(length - len(body))
                if not chunk:
                    break
                body += chunk
            try:
                message = json.loads(body.decode("utf-8") or "{}")
            except Exception:
                http_reply(sock, "400 Bad Request", b'{"error":"bad json"}')
                sock.close()
                return
            broadcast(message)
            http_reply(sock, "200 OK", b'{"ok":true}')
            sock.close()
            return

        if method == "GET" and path.startswith("/health"):
            with clients_lock:
                n = len(clients)
            # The hostname is here so a /health check from a laptop can tell whether it is
            # talking to the dev host through the forward, or to a stray local server that
            # grabbed the same port. That distinction is invisible otherwise.
            http_reply(sock, "200 OK", json.dumps({
                "clients": n,
                "host": socket.gethostname(),
                "pid": os.getpid(),
            }).encode())
            sock.close()
            return

        http_reply(sock, "404 Not Found", b'{"error":"not found"}')
        sock.close()
    except Exception as exc:
        log("connection error: %s" % exc)
        try:
            sock.close()
        except Exception:
            pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int,
                    default=int(os.environ.get("WS_PORT", "22323")))
    args = ap.parse_args()

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(16)
    log("listening on %s:%d" % (args.host, args.port))

    threading.Thread(target=pinger, daemon=True).start()
    try:
        while True:
            sock, addr = srv.accept()
            threading.Thread(target=handle, args=(sock, addr), daemon=True).start()
    except KeyboardInterrupt:
        log("bye")


if __name__ == "__main__":
    main()
