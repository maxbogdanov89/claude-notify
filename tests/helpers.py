"""Shared test helpers: a server under test, a minimal WebSocket client, a capture server."""

import base64
import importlib.util
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

if os.environ.get("CI"):
    # A hung socket in CI would otherwise burn the whole job timeout with no clue where.
    # This prints every thread's stack and exits instead.
    import faulthandler
    faulthandler.dump_traceback_later(300, exit=True)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(ROOT, "server", "notify-server.py")


def load_server_module():
    """Import server/notify-server.py, whose file name is not a valid module name."""
    spec = importlib.util.spec_from_file_location("notify_server", SERVER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for_port(port, timeout=5.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return
        except OSError:
            time.sleep(0.05)
    raise TimeoutError("nothing listening on %d" % port)


class ServerProcess:
    """Runs the real server as a subprocess on a free port, with its own config file."""

    def __init__(self, token="", args=()):
        self.token = token
        self.args = list(args)
        self.port = free_port()
        self.dir = tempfile.TemporaryDirectory()
        self.config = os.path.join(self.dir.name, "config.env")
        with open(self.config, "w") as fh:
            fh.write('WS_PORT="%d"\nTOKEN="%s"\n' % (self.port, token))

    def __enter__(self):
        # The log goes to a file: a pipe nobody drains fills up and blocks the server.
        self.log = open(os.path.join(self.dir.name, "server.log"), "wb")
        self.proc = subprocess.Popen(
            [sys.executable, SERVER, "--config", self.config, *self.args],
            stdout=subprocess.DEVNULL, stderr=self.log)
        wait_for_port(self.port)
        return self

    def read_log(self):
        self.log.flush()
        with open(self.log.name, errors="replace") as fh:
            return fh.read()

    def __exit__(self, *exc):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.log.close()
        self.dir.cleanup()

    def request(self, method, path, body=None, headers=None, timeout=5):
        """Returns (status, parsed JSON body)."""
        req = urllib.request.Request(
            "http://127.0.0.1:%d%s" % (self.port, path),
            data=body, method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as res:
                return res.status, json.loads(res.read() or b"null")
        except urllib.error.HTTPError as err:
            return err.code, json.loads(err.read() or b"null")

    def notify(self, message, token=None, timeout=5):
        headers = {"Content-Type": "application/json"}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        return self.request("POST", "/notify", json.dumps(message).encode(), headers, timeout)

    def health(self):
        return self.request("GET", "/health")[1]


class WSClient:
    """Just enough of RFC 6455 to test the server: handshake, masked writes, frame reads."""

    def __init__(self, port, token="", origin=None, rcvbuf=None):
        self.sock = socket.socket()
        if rcvbuf:
            # Set before connecting, so the window the server sees is small from the start.
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, rcvbuf)
        self.sock.settimeout(5)
        self.sock.connect(("127.0.0.1", port))
        key = base64.b64encode(os.urandom(16)).decode()
        query = "?token=" + token if token else ""
        lines = ["GET /%s HTTP/1.1" % query, "Host: 127.0.0.1:%d" % port,
                 "Upgrade: websocket", "Connection: Upgrade",
                 "Sec-WebSocket-Key: " + key, "Sec-WebSocket-Version: 13"]
        if origin:
            lines.append("Origin: " + origin)
        self.sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.sock.recv(1)
            if not chunk:
                break
            head += chunk
        self.status_line = head.split(b"\r\n", 1)[0].decode()
        self.key = key
        self.headers = head.decode("latin-1")

    @property
    def upgraded(self):
        return " 101 " in self.status_line

    def recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("closed")
            buf += chunk
        return buf

    def read_frame(self):
        """Returns (opcode, payload). Server frames are never masked."""
        b0, b1 = self.recv_exact(2)
        length = b1 & 0x7F
        if length == 126:
            length = struct.unpack(">H", self.recv_exact(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self.recv_exact(8))[0]
        return b0 & 0x0F, self.recv_exact(length)

    def read_json(self):
        opcode, payload = self.read_frame()
        while opcode == 0x9:            # skip server pings
            opcode, payload = self.read_frame()
        assert opcode == 0x1, "expected a text frame, got opcode %d" % opcode
        return json.loads(payload)

    def send_frame(self, payload, opcode=0x1, declared_length=None):
        mask = os.urandom(4)
        n = len(payload) if declared_length is None else declared_length
        head = bytearray([0x80 | opcode])
        if n < 126:
            head.append(0x80 | n)
        elif n < 65536:
            head.append(0x80 | 126)
            head += struct.pack(">H", n)
        else:
            head.append(0x80 | 127)
            head += struct.pack(">Q", n)
        body = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(bytes(head) + mask + body)

    def close(self):
        self.sock.close()


class CaptureServer:
    """Stands in for the notify server: records every POST it receives."""

    def __init__(self):
        self.requests = []
        captured = self.requests

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                captured.append({"path": self.path, "headers": dict(self.headers),
                                 "json": json.loads(body)})
                self.send_response(200)
                self.end_headers()

            def log_message(self, *args):
                pass

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.httpd.server_address[1]

    def __enter__(self):
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()

    def wait(self, count=1, timeout=5.0):
        deadline = time.time() + timeout
        while len(self.requests) < count and time.time() < deadline:
            time.sleep(0.05)
        return self.requests
