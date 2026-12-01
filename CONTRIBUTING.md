# Contributing

Thanks for taking the time. Bug reports, fixes and support for more setups are all welcome.

## Ground rules

- **No new runtime dependencies.** The dev-host side must keep working with bash and the
  Python 3.9+ standard library; the laptop side with a Chromium browser and the OS's own
  SSH client. Development tools (linters) are fine.
- **Hooks never fail a turn.** Anything in `bin/notify.sh` must exit 0 and return quickly,
  whatever state the server, the network or the laptop is in.
- **Keep `setup.ps1` pure ASCII.** Windows PowerShell 5.1 misreads UTF-8 without a BOM;
  a test enforces this.
- **Comments explain why.** The code already does this — a reader should learn why a line
  exists, not what it does.

## Running the checks

```bash
make test    # python3 -m unittest in tests/, no dependencies
make lint    # needs shellcheck, ruff, node (for npx eslint) and the claude CLI
```

CI runs the same on every push and pull request, plus PSScriptAnalyzer on `setup.ps1`.

Tests start real server processes on free ports and use a throwaway `HOME`, so they never
touch your own configuration or a running server.

## Testing by hand

1. `./install.sh` on a dev host (or `./setup.sh <host>` from a laptop).
2. Load `extension/` unpacked; after every change, press **Reload** on its card.
3. `selftest.sh` on the dev host sends one real notification.

The extension's options page and its service-worker console (`chrome://extensions` →
**service worker**) show what the extension is doing.

## Pull requests

- One topic per pull request, with a test when behaviour changes.
- Add a line under **Unreleased** in `CHANGELOG.md`.
- Versions are bumped at release time, in four places that a test keeps in sync:
  `server/notify-server.py`, `extension/manifest.json`, `.claude-plugin/plugin.json` and
  `CHANGELOG.md`.

## Releasing

1. Move the **Unreleased** notes under a new version heading and bump the four versions.
2. `git tag vX.Y.Z && git push --tags` — the release workflow builds the extension zip and
   publishes a GitHub release with the changelog section as its notes.
