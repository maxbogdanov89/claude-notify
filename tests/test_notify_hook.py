"""bin/notify.sh as Claude Code runs it: a JSON payload on stdin, one argument per event."""

import json
import os
import subprocess
import tempfile
import time
import unittest

from helpers import ROOT, CaptureServer, free_port

NOTIFY = os.path.join(ROOT, "bin", "notify.sh")


class HookCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        self.config = os.path.join(self.home, "config.env")
        self.state = os.path.join(self.home, "tmp")
        os.mkdir(self.state)

    def tearDown(self):
        self.tmp.cleanup()

    def write_config(self, port, token="hook-token", min_seconds=60):
        with open(self.config, "w") as fh:
            fh.write('WS_PORT="%d"\nTOKEN="%s"\nMIN_SECONDS="%d"\n'
                     'TITLE="Claude Code"\nTEXT_DONE="Task finished"\n'
                     'TEXT_INPUT="Needs your input"\n' % (port, token, min_seconds))

    def run_hook(self, event, payload, config=None):
        env = {
            "PATH": os.environ["PATH"],
            "HOME": self.home,
            "XDG_RUNTIME_DIR": self.state,
            "CLAUDE_NOTIFY_CONFIG": config or self.config,
        }
        started = time.time()
        result = subprocess.run([NOTIFY, event], input=json.dumps(payload).encode(),
                                env=env, capture_output=True, timeout=10)
        return result, time.time() - started

    def stamp_path(self, session):
        return os.path.join(self.state, "claude-notify", session + ".start")


class NoConfig(HookCase):
    def test_is_a_silent_no_op(self):
        with CaptureServer() as capture:
            result, _ = self.run_hook("done", {"session_id": "s"},
                                      config=os.path.join(self.home, "missing.env"))
            time.sleep(0.5)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout + result.stderr, b"")
        self.assertEqual(capture.requests, [])


class Events(HookCase):
    def test_done_posts_title_body_and_project_folder(self):
        with CaptureServer() as capture:
            self.write_config(capture.port)
            result, _ = self.run_hook("done", {"session_id": "s1", "cwd": "/work/shop"})
            requests = capture.wait(1)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["path"], "/notify")
        self.assertEqual(requests[0]["json"], {"title": "Claude Code", "body": "Task finished",
                                               "subtitle": "shop", "event": "done"})

    def test_token_is_sent_as_a_bearer_header(self):
        with CaptureServer() as capture:
            self.write_config(capture.port, token="abc123")
            self.run_hook("done", {"session_id": "s", "cwd": "/x"})
            requests = capture.wait(1)
        self.assertEqual(requests[0]["headers"].get("Authorization"), "Bearer abc123")

    def test_input_shows_claudes_own_reason(self):
        with CaptureServer() as capture:
            self.write_config(capture.port)
            self.run_hook("input", {"session_id": "s", "cwd": "/x",
                                    "message": "Claude needs your permission to use Bash"})
            requests = capture.wait(1)
        self.assertEqual(requests[0]["json"]["body"], "Claude needs your permission to use Bash")
        self.assertEqual(requests[0]["json"]["event"], "input")

    def test_input_without_a_message_falls_back_to_the_configured_text(self):
        with CaptureServer() as capture:
            self.write_config(capture.port)
            self.run_hook("input", {"session_id": "s", "cwd": "/x"})
            requests = capture.wait(1)
        self.assertEqual(requests[0]["json"]["body"], "Needs your input")

    def test_garbage_payload_still_notifies(self):
        with CaptureServer() as capture:
            self.write_config(capture.port)
            env_payload = "not json at all"
            env = {"PATH": os.environ["PATH"], "HOME": self.home, "XDG_RUNTIME_DIR": self.state,
                   "CLAUDE_NOTIFY_CONFIG": self.config}
            result = subprocess.run([NOTIFY, "done"], input=env_payload.encode(), env=env,
                                    capture_output=True, timeout=10)
            requests = capture.wait(1)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(requests[0]["json"]["body"], "Task finished")


class MinSeconds(HookCase):
    def test_a_short_turn_stays_quiet(self):
        with CaptureServer() as capture:
            self.write_config(capture.port, min_seconds=60)
            self.run_hook("start", {"session_id": "quick", "cwd": "/x"})
            self.assertTrue(os.path.exists(self.stamp_path("quick")))
            self.run_hook("done", {"session_id": "quick", "cwd": "/x"})
            time.sleep(0.7)
        self.assertEqual(capture.requests, [])
        self.assertFalse(os.path.exists(self.stamp_path("quick")))

    def test_a_long_turn_is_announced(self):
        with CaptureServer() as capture:
            self.write_config(capture.port, min_seconds=60)
            self.run_hook("start", {"session_id": "long", "cwd": "/x"})
            with open(self.stamp_path("long"), "w") as fh:
                fh.write(str(int(time.time()) - 120))
            self.run_hook("done", {"session_id": "long", "cwd": "/x"})
            requests = capture.wait(1)
        self.assertEqual(len(requests), 1)

    def test_sessions_are_timed_independently(self):
        with CaptureServer() as capture:
            self.write_config(capture.port, min_seconds=60)
            self.run_hook("start", {"session_id": "a", "cwd": "/x"})
            self.run_hook("start", {"session_id": "b", "cwd": "/x"})
            with open(self.stamp_path("a"), "w") as fh:
                fh.write(str(int(time.time()) - 120))
            self.run_hook("done", {"session_id": "b", "cwd": "/x"})
            self.run_hook("done", {"session_id": "a", "cwd": "/a-project"})
            requests = capture.wait(1)
            time.sleep(0.5)
        self.assertEqual([r["json"]["subtitle"] for r in requests], ["a-project"])

    def test_start_itself_never_notifies(self):
        with CaptureServer() as capture:
            self.write_config(capture.port)
            self.run_hook("start", {"session_id": "s", "cwd": "/x"})
            time.sleep(0.5)
        self.assertEqual(capture.requests, [])


class NeverBlocksTheTurn(HookCase):
    def test_server_down_exits_0_immediately(self):
        self.write_config(free_port())
        result, elapsed = self.run_hook("done", {"session_id": "s", "cwd": "/x"})
        self.assertEqual(result.returncode, 0)
        self.assertLess(elapsed, 2.0)


if __name__ == "__main__":
    unittest.main()
