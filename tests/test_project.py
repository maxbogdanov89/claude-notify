"""Repository-level invariants: versions agree, manifests are sound, scripts are runnable."""

import importlib.util
import json
import os
import re
import unittest

from helpers import ROOT, load_server_module


def read(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as fh:
        return fh.read()


def load(*parts):
    return json.loads(read(*parts))


class Versions(unittest.TestCase):
    def test_every_version_string_agrees(self):
        server = load_server_module().__version__
        changelog = re.search(r"^## \[(\d+\.\d+\.\d+)\]", read("CHANGELOG.md"), re.M).group(1)
        self.assertEqual(load("extension", "manifest.json")["version"], server)
        self.assertEqual(load(".claude-plugin", "plugin.json")["version"], server)
        self.assertEqual(changelog, server, "the newest CHANGELOG entry must be the version")


class Plugin(unittest.TestCase):
    def test_marketplace_lists_the_plugin_by_its_manifest_name(self):
        plugin = load(".claude-plugin", "plugin.json")
        entries = load(".claude-plugin", "marketplace.json")["plugins"]
        self.assertEqual([e["name"] for e in entries], [plugin["name"]])
        self.assertEqual(entries[0]["source"], "./")

    def test_plugin_name_avoids_the_reserved_prefixes(self):
        name = load(".claude-plugin", "plugin.json")["name"]
        self.assertFalse(name.startswith(("claude-", "anthropic-", "cc-plugin-")), name)

    def test_hook_commands_point_at_executable_scripts(self):
        hooks = load("hooks", "hooks.json")["hooks"]
        self.assertEqual(set(hooks),
                         {"SessionStart", "UserPromptSubmit", "Stop", "Notification"})
        for entries in hooks.values():
            for hook in (h for e in entries for h in e["hooks"]):
                match = re.match(r'^"\$\{CLAUDE_PLUGIN_ROOT\}"/(\S+)', hook["command"])
                self.assertIsNotNone(match, hook["command"])
                path = os.path.join(ROOT, match.group(1))
                self.assertTrue(os.access(path, os.X_OK), path)


class Extension(unittest.TestCase):
    def test_manifest_references_files_that_exist(self):
        manifest = load("extension", "manifest.json")
        files = [manifest["background"]["service_worker"], manifest["options_page"],
                 *manifest["icons"].values(), "settings.js", "options.js"]
        for name in files:
            self.assertTrue(os.path.isfile(os.path.join(ROOT, "extension", name)), name)

    def test_asks_for_no_host_permissions(self):
        manifest = load("extension", "manifest.json")
        self.assertNotIn("host_permissions", manifest)
        self.assertEqual(sorted(manifest["permissions"]), ["alarms", "notifications", "storage"])


class Scripts(unittest.TestCase):
    SHELL = ["install.sh", "uninstall.sh", "selftest.sh", "setup.sh",
             "bin/notify.sh", "bin/serverctl.sh", "tunnel/install-macos.sh",
             "tunnel/uninstall-macos.sh", "tunnel/install-linux.sh",
             "tunnel/uninstall-linux.sh", "docs/assets/src/render.sh"]

    def test_shell_scripts_are_executable_bash(self):
        for name in self.SHELL:
            path = os.path.join(ROOT, name)
            self.assertTrue(os.access(path, os.X_OK), name)
            self.assertTrue(read(name).startswith("#!/usr/bin/env bash\n"), name)

    def test_powershell_script_is_pure_ascii(self):
        # Windows PowerShell 5.1 reads BOM-less files in the ANSI code page; a UTF-8 dash
        # there decodes to a curly quote, which PowerShell treats as a string delimiter.
        data = open(os.path.join(ROOT, "setup.ps1"), "rb").read()
        offenders = sorted({chr(b) for b in data if b > 127})
        self.assertEqual(offenders, [], "non-ASCII bytes in setup.ps1")

    def test_server_needs_nothing_outside_the_standard_library(self):
        imports = re.findall(r"^(?:import|from) (\w+)", read("server", "notify-server.py"), re.M)
        allowed = {"argparse", "base64", "collections", "hashlib", "hmac", "json", "os",
                   "signal", "socket", "struct", "sys", "threading", "time", "urllib"}
        self.assertLessEqual(set(imports), allowed)


class Icons(unittest.TestCase):
    def test_the_extension_icon_is_drawn_to_the_bottom(self):
        # 1.0–1.2.0 shipped an icon whose lower half was blank: a headless screenshot of a
        # window too small for Chrome. The bottom edge of the rounded square must be opaque.
        spec = importlib.util.spec_from_file_location(
            "png_shrink", os.path.join(ROOT, "docs", "assets", "src", "png-shrink.py"))
        png = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(png)
        width, height, rows = png.read_rgba(os.path.join(ROOT, "extension", "icon128.png"))
        self.assertEqual((width, height), (128, 128))
        alpha = [rows[y][(width // 2) * 4 + 3] for y in (4, height // 2, height - 5)]
        self.assertEqual(alpha, [255, 255, 255])


if __name__ == "__main__":
    unittest.main()
