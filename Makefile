# Developer shortcuts. Nothing here is needed to use claude-notify.
.PHONY: test lint package images

VERSION := $(shell python3 -c "import json; print(json.load(open('extension/manifest.json'))['version'])")

test:
	cd tests && python3 -m unittest -v
	node --test tests/js/*.test.mjs

lint:
	shellcheck -x -S warning *.sh bin/*.sh tunnel/*.sh docs/assets/src/*.sh
	ruff check .
	npx --yes eslint@9 extension
	claude plugin validate .

# The browser extension as a zip, for a GitHub release or the Chrome Web Store.
package:
	mkdir -p dist
	cd extension && zip -qr ../dist/claude-notify-extension-$(VERSION).zip . -x config.local.json
	@echo dist/claude-notify-extension-$(VERSION).zip

images:
	docs/assets/src/render.sh
