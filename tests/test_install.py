"""install.sh / uninstall.sh against a throwaway HOME: they must merge, never clobber."""

import json
import os
import re
import stat
import subprocess
import tempfile
import unittest

from helpers import ROOT

INSTALL = os.path.join(ROOT, "install.sh")
UNINSTALL = os.path.join(ROOT, "uninstall.sh")

FOREIGN = {"type": "command", "command": "/usr/local/bin/my-own-stop-hook"}


class InstallCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        self.settings = os.path.join(self.home, ".claude", "settings.json")
        self.config = os.path.join(self.home, ".config", "claude-notify", "config.env")
        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": self.home,
            "XDG_CONFIG_HOME": os.path.join(self.home, ".config"),
            "XDG_RUNTIME_DIR": os.path.join(self.home, "run"),
            "CLAUDE_SETTINGS": self.settings,
            # Explicit, so a config.env in the working copy is never touched by a test run.
            "CLAUDE_NOTIFY_CONFIG": self.config,
        }

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, script, *args):
        result = subprocess.run([script, *args], env=self.env, capture_output=True,
                                text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def install(self, *args):
        return self.run_script(INSTALL, "--no-start", *args)

    def load_settings(self):
        with open(self.settings) as fh:
            return json.load(fh)

    def our_commands(self, event):
        return [h["command"] for entry in self.load_settings().get("hooks", {}).get(event, [])
                for h in entry["hooks"] if "/bin/notify.sh" in h["command"]]

    def config_value(self, key):
        with open(self.config) as fh:
            match = re.search(r'^%s="(.*)"$' % key, fh.read(), re.M)
        return match.group(1) if match else None


class Install(InstallCase):
    def test_creates_a_private_config_with_a_token(self):
        self.install()
        self.assertEqual(stat.S_IMODE(os.stat(self.config).st_mode), 0o600)
        self.assertRegex(self.config_value("TOKEN"), r"^[A-Za-z0-9_-]{24,}$")

    def test_registers_all_three_hooks(self):
        self.install()
        self.assertEqual(self.our_commands("UserPromptSubmit"), [ROOT + "/bin/notify.sh start"])
        self.assertEqual(self.our_commands("Stop"), [ROOT + "/bin/notify.sh done"])
        self.assertEqual(self.our_commands("Notification"), [ROOT + "/bin/notify.sh input"])

    def test_keeps_the_users_own_hooks_and_settings(self):
        os.makedirs(os.path.dirname(self.settings))
        with open(self.settings, "w") as fh:
            json.dump({"model": "opus", "hooks": {"Stop": [{"hooks": [FOREIGN]}]}}, fh)
        self.install()
        data = self.load_settings()
        self.assertEqual(data["model"], "opus")
        self.assertIn({"hooks": [FOREIGN]}, data["hooks"]["Stop"])
        self.assertEqual(len(self.our_commands("Stop")), 1)

    def test_rerun_is_idempotent_and_keeps_the_token(self):
        self.install()
        token = self.config_value("TOKEN")
        self.install()
        self.assertEqual(self.config_value("TOKEN"), token)
        self.assertEqual(len(self.our_commands("Stop")), 1)

    def test_replaces_hooks_left_by_an_older_install_path(self):
        os.makedirs(os.path.dirname(self.settings))
        old = {"type": "command", "command": "/old/place/claude-notify/bin/notify.sh done"}
        with open(self.settings, "w") as fh:
            json.dump({"hooks": {"Stop": [{"hooks": [old]}]}}, fh)
        self.install()
        self.assertEqual(self.our_commands("Stop"), [ROOT + "/bin/notify.sh done"])

    def test_adds_a_token_to_a_config_from_before_tokens_existed(self):
        os.makedirs(os.path.dirname(self.config))
        with open(self.config, "w") as fh:
            fh.write('WS_PORT="22323"\nMIN_SECONDS="5"\n')
        self.install()
        self.assertTrue(self.config_value("TOKEN"))
        self.assertEqual(self.config_value("MIN_SECONDS"), "5")

    def test_port_option_updates_the_config(self):
        self.install("--port", "24000")
        self.assertEqual(self.config_value("WS_PORT"), "24000")

    def test_no_hooks_leaves_settings_alone(self):
        self.install("--no-hooks")
        self.assertFalse(os.path.exists(self.settings))
        self.assertTrue(os.path.exists(self.config))

    def test_backs_up_settings_before_writing(self):
        os.makedirs(os.path.dirname(self.settings))
        with open(self.settings, "w") as fh:
            fh.write("{}")
        self.install()
        backups = [f for f in os.listdir(os.path.dirname(self.settings))
                   if f.startswith("settings.json.bak-")]
        self.assertEqual(len(backups), 1)


class Uninstall(InstallCase):
    def test_removes_only_our_hooks(self):
        os.makedirs(os.path.dirname(self.settings))
        with open(self.settings, "w") as fh:
            json.dump({"hooks": {"Stop": [{"hooks": [FOREIGN]}]}}, fh)
        self.install()
        self.run_script(UNINSTALL)
        data = self.load_settings()
        self.assertEqual(data["hooks"], {"Stop": [{"hooks": [FOREIGN]}]})

    def test_drops_the_hooks_key_when_nothing_is_left(self):
        self.install()
        self.run_script(UNINSTALL)
        self.assertNotIn("hooks", self.load_settings())

    def test_keeps_the_config(self):
        self.install()
        self.run_script(UNINSTALL)
        self.assertTrue(os.path.exists(self.config))


if __name__ == "__main__":
    unittest.main()
