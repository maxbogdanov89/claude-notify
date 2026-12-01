"""install.sh / uninstall.sh against a throwaway HOME: they must merge, never clobber."""

import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest

from helpers import ROOT, free_port

INSTALL = os.path.join(ROOT, "install.sh")
UNINSTALL = os.path.join(ROOT, "uninstall.sh")

FOREIGN = {"type": "command", "command": "/usr/local/bin/my-own-stop-hook"}


class InstallCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = self.tmp.name
        self.settings = os.path.join(self.home, ".claude", "settings.json")
        self.config = os.path.join(self.home, ".config", "claude-notify", "config.env")
        # Never the default port: uninstall.sh stops whatever claude-notify server answers
        # on the configured one, and on a developer's machine that is their real server.
        self.port = free_port()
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
        # Without a config the scripts fall back to the default port, so anything but a fresh
        # install gets one pointing at this test's own port.
        if not os.path.exists(self.config) and os.path.basename(script) != "install.sh":
            os.makedirs(os.path.dirname(self.config), exist_ok=True)
            with open(self.config, "w") as fh:
                fh.write('WS_PORT="%d"\n' % self.port)
        if os.path.exists(self.config):
            self.assertNotEqual(self.config_value("WS_PORT"), "22323",
                                "a test would act on the real server's port")
        result = subprocess.run([script, *args], env=self.env, capture_output=True,
                                text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def install(self, *args):
        port = () if "--port" in args else ("--port", str(self.port))
        return self.run_script(INSTALL, "--no-start", *port, *args)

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
            fh.write('WS_PORT="23999"\nMIN_SECONDS="5"\n')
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

    def test_help_and_unknown_options_change_nothing(self):
        self.install()
        before = self.load_settings()
        for args in (["--help"], ["-h"], ["--dry-run"]):
            result = subprocess.run([UNINSTALL, *args], env=self.env, capture_output=True,
                                    text=True, timeout=30)
            self.assertIn(result.returncode, (0, 2), args)
            self.assertEqual(self.load_settings(), before, args)

    def test_keeps_the_config(self):
        self.install()
        self.run_script(UNINSTALL)
        self.assertTrue(os.path.exists(self.config))


class OnlyOurHooks(InstallCase):
    """Another tool may ship its own bin/notify.sh; only items that are ours are touched."""

    def write_settings(self, data):
        os.makedirs(os.path.dirname(self.settings), exist_ok=True)
        with open(self.settings, "w") as fh:
            json.dump(data, fh)

    def test_a_different_notify_sh_survives_install_and_uninstall(self):
        other_dir = os.path.join(self.home, "other-tool", "bin")
        os.makedirs(other_dir)
        other = {"type": "command", "command": os.path.join(other_dir, "notify.sh") + " done"}
        flags = {"type": "command", "command": "/opt/x/bin/notify.sh --slack"}
        open(os.path.join(other_dir, "notify.sh"), "w").close()
        self.write_settings({"hooks": {"Stop": [{"hooks": [other]}, {"hooks": [flags]}]}})
        self.install()
        self.assertIn({"hooks": [other]}, self.load_settings()["hooks"]["Stop"])
        self.run_script(UNINSTALL)
        self.assertEqual(self.load_settings()["hooks"],
                         {"Stop": [{"hooks": [other]}, {"hooks": [flags]}]})

    def test_a_shared_group_keeps_its_other_hooks_and_matcher(self):
        ours = {"type": "command", "command": ROOT + "/bin/notify.sh input"}
        group = {"matcher": "permission_prompt", "hooks": [FOREIGN, ours]}
        self.write_settings({"hooks": {"Notification": [group]}})
        self.run_script(UNINSTALL)
        self.assertEqual(self.load_settings()["hooks"]["Notification"],
                         [{"matcher": "permission_prompt", "hooks": [FOREIGN]}])

    def test_a_project_path_with_spaces_is_quoted(self):
        self.install()
        command = self.our_commands("Stop")[0]
        self.assertEqual(command, ROOT + "/bin/notify.sh done" if " " not in ROOT
                         else "'%s/bin/notify.sh' done" % ROOT)


class Symlinks(InstallCase):
    """settings.json and config.env are often symlinks into a dotfiles repository."""

    def link(self, path, target_name, text):
        target = os.path.join(self.home, "dotfiles", target_name)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(target, "w") as fh:
            fh.write(text)
        os.symlink(target, path)
        return target

    def test_settings_symlink_survives_install_and_uninstall(self):
        target = self.link(self.settings, "settings.json", '{"model": "opus"}')
        self.install()
        self.assertTrue(os.path.islink(self.settings))
        with open(target) as fh:
            self.assertIn("/bin/notify.sh", fh.read())
        self.run_script(UNINSTALL)
        self.assertTrue(os.path.islink(self.settings))
        with open(target) as fh:
            self.assertEqual(json.load(fh), {"model": "opus"})

    def test_config_symlink_survives_a_token_being_added(self):
        target = self.link(self.config, "config.env", 'WS_PORT="23999"\n')
        self.install("--port", "24002")
        self.assertTrue(os.path.islink(self.config))
        with open(target) as fh:
            text = fh.read()
        self.assertIn('WS_PORT="24002"', text)
        self.assertIn("TOKEN=", text)


class ConfigEdits(InstallCase):
    def write_config(self, text):
        os.makedirs(os.path.dirname(self.config), exist_ok=True)
        with open(self.config, "w") as fh:
            fh.write(text)

    def test_a_token_in_single_quotes_is_kept(self):
        self.write_config("TOKEN='abcdef'\n")
        self.install()
        with open(self.config) as fh:
            self.assertIn("TOKEN='abcdef'", fh.read())

    def test_port_is_added_when_the_config_has_no_port_line(self):
        self.write_config('TOKEN="abcdef"\n# comment\n')
        self.install("--port", "24001")
        with open(self.config) as fh:
            text = fh.read()
        self.assertIn("# comment", text)
        self.assertEqual(self.config_value("WS_PORT"), "24001")
        self.assertEqual(self.config_value("TOKEN"), "abcdef")

    def test_an_exported_token_does_not_count_as_configured(self):
        self.write_config('WS_PORT="23999"\n')
        self.env["TOKEN"] = "from-the-environment"
        self.install()
        self.assertNotEqual(self.config_value("TOKEN"), "from-the-environment")
        self.assertTrue(self.config_value("TOKEN"))


class LegacyConfig(InstallCase):
    """A pre-1.1 install kept config.env in the project; the plugin looks in ~/.config."""

    def setUp(self):
        super().setUp()
        self.project = os.path.join(self.home, "project")
        os.mkdir(self.project)
        for name in ("install.sh", "config.env.example"):
            shutil.copy2(os.path.join(ROOT, name), self.project)
        shutil.copytree(os.path.join(ROOT, "bin"), os.path.join(self.project, "bin"))
        shutil.copytree(os.path.join(ROOT, "server"), os.path.join(self.project, "server"))
        del self.env["CLAUDE_NOTIFY_CONFIG"]

    def test_install_moves_it_to_the_shared_location(self):
        legacy = os.path.join(self.project, "config.env")
        with open(legacy, "w") as fh:
            fh.write('WS_PORT="23000"\nTOKEN="old-secret"\n')
        self.run_script(os.path.join(self.project, "install.sh"), "--no-start", "--no-hooks")
        self.assertFalse(os.path.exists(legacy))
        self.assertEqual(self.config_value("TOKEN"), "old-secret")
        self.assertEqual(self.config_value("WS_PORT"), "23000")
        self.assertEqual(stat.S_IMODE(os.stat(self.config).st_mode), 0o600)

    def test_the_shared_config_wins_over_a_stale_project_copy(self):
        os.makedirs(os.path.dirname(self.config))
        with open(self.config, "w") as fh:
            fh.write('TOKEN="shared"\n')
        with open(os.path.join(self.project, "config.env"), "w") as fh:
            fh.write('TOKEN="stale"\n')
        token = subprocess.run([os.path.join(self.project, "bin", "serverctl.sh"), "token"],
                               env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(token.stdout.strip(), "shared")


if __name__ == "__main__":
    unittest.main()
