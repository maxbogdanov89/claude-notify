"""bin/serverctl.sh against a throwaway HOME: lifecycle, port clashes, token rotation."""

import json
import os
import re
import socket
import subprocess
import tempfile
import time
import unittest
import urllib.error
import urllib.request

from helpers import ROOT, free_port

SERVERCTL = os.path.join(ROOT, "bin", "serverctl.sh")
NOTIFY = os.path.join(ROOT, "bin", "notify.sh")


class ServerctlCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        self.run_dir = os.path.join(self.home, "run")
        os.mkdir(self.run_dir, 0o700)
        self.port = free_port()
        self.config = os.path.join(self.home, "config.env")
        with open(self.config, "w") as fh:
            fh.write('WS_PORT="%d"\nTOKEN="first-token"\n' % self.port)
        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": self.home,
            "XDG_RUNTIME_DIR": self.run_dir,
            "XDG_CONFIG_HOME": os.path.join(self.home, ".config"),
            "CLAUDE_NOTIFY_CONFIG": self.config,
        }

    def tearDown(self):
        self.ctl("stop")
        self.tmp.cleanup()

    def ctl(self, *args):
        return subprocess.run([SERVERCTL, *args], env=self.env, capture_output=True,
                              text=True, timeout=30)

    def post(self, token):
        req = urllib.request.Request(
            "http://127.0.0.1:%d/notify" % self.port, data=b'{"body": "x"}',
            headers={"Authorization": "Bearer " + token})
        try:
            with urllib.request.urlopen(req, timeout=5) as res:
                return res.status
        except urllib.error.HTTPError as err:
            return err.code

    @property
    def pid_file(self):
        return os.path.join(self.run_dir, "claude-notify", "server.pid")


class Lifecycle(ServerctlCase):
    def test_start_status_stop(self):
        result = self.ctl("start")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        with open(self.pid_file) as fh:
            pid = int(fh.read())
        self.assertIn("pid %d" % pid, self.ctl("status").stdout)
        self.assertEqual(self.ctl("stop").returncode, 0)
        self.assertNotEqual(self.ctl("status").returncode, 0)
        self.assertFalse(os.path.exists(self.pid_file))

    def test_ensure_is_silent_and_starts_only_once(self):
        first = self.ctl("ensure")
        self.assertEqual((first.returncode, first.stdout, first.stderr), (0, "", ""))
        with open(self.pid_file) as fh:
            pid = fh.read()
        self.ctl("ensure")
        with open(self.pid_file) as fh:
            self.assertEqual(fh.read(), pid)

    def test_concurrent_ensures_leave_one_server_that_stop_can_find(self):
        procs = [subprocess.Popen([SERVERCTL, "ensure"], env=self.env) for _ in range(4)]
        for proc in procs:
            proc.wait(timeout=30)
        self.assertIn("running", self.ctl("status").stdout)
        self.ctl("stop")
        time.sleep(0.3)
        with socket.socket() as probe:
            self.assertNotEqual(probe.connect_ex(("127.0.0.1", self.port)), 0)


class PortClash(ServerctlCase):
    def test_a_port_held_by_someone_else_is_reported(self):
        with socket.socket() as squatter:
            squatter.bind(("127.0.0.1", self.port))
            squatter.listen(1)
            result = self.ctl("start")
            ensure = self.ctl("ensure")
        self.assertEqual(result.returncode, 1)
        self.assertIn("already taken", result.stderr)
        self.assertIn("--port", result.stderr)
        self.assertEqual((ensure.returncode, ensure.stdout), (0, ""))


class RotateToken(ServerctlCase):
    def test_the_old_token_stops_working(self):
        self.ctl("start")
        self.assertEqual(self.post("first-token"), 200)
        result = self.ctl("rotate-token")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        new = re.search(r"new token: (\S+)", result.stdout).group(1)
        self.assertNotEqual(new, "first-token")
        self.assertEqual(self.ctl("token").stdout.strip(), new)
        self.assertEqual(self.post("first-token"), 401)
        self.assertEqual(self.post(new), 200)
        self.assertEqual(os.stat(self.config).st_mode & 0o777, 0o600)


class PrivateDir(ServerctlCase):
    """Another user who can write where the runtime files go must not get to plant them."""

    def test_a_symlinked_runtime_dir_is_refused(self):
        target = os.path.join(self.home, "elsewhere")
        os.mkdir(target)
        os.symlink(target, os.path.join(self.run_dir, "claude-notify"))
        result = self.ctl("start")
        self.assertEqual(result.returncode, 1)
        self.assertIn("refusing", result.stderr)
        self.assertEqual(os.listdir(target), [])

    def test_the_hook_stays_quiet_and_writes_nothing_there(self):
        target = os.path.join(self.home, "elsewhere")
        os.mkdir(target)
        os.symlink(target, os.path.join(self.run_dir, "claude-notify"))
        result = subprocess.run([NOTIFY, "start"], input=json.dumps({"session_id": "s"}),
                                env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        self.assertEqual(os.listdir(target), [])

    def test_runtime_dir_is_private(self):
        self.ctl("start")
        mode = os.stat(os.path.join(self.run_dir, "claude-notify")).st_mode & 0o777
        self.assertEqual(mode, 0o700)


if __name__ == "__main__":
    unittest.main()
