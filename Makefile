VERSION := $(shell cat VERSION)
IDENTIFIER := com.kastruppro.brewau
BUILD := build
ROOT := $(BUILD)/root

# Override on the command line, e.g.
#   make release INSTALLER_IDENTITY="Developer ID Installer: Jane Doe (TEAMID)"
INSTALLER_IDENTITY ?= Developer ID Installer: Tobias Jul Kastrup (5W98EXLE44)
NOTARY_PROFILE ?= kastruppro-notary
# Shared script that submits, staples and assesses; it only takes a keychain profile.
NOTARIZE ?= $(HOME)/CODE/_scripts/notarize.sh
# Checkout of github.com/kastruppro/homebrew-tap, updated by `make tap`.
TAP_DIR ?= ../homebrew-tap
# Where releases are downloaded from, as in the cask's url; `make tap` checks the upload there.
RELEASE_URL ?= https://github.com/kastruppro/brewau/releases/download
APPLICATION_IDENTITY ?= Developer ID Application: Tobias Jul Kastrup (5W98EXLE44)
CODESIGN_IDENTITY ?= -
CODESIGN_TIMESTAMP ?= --timestamp=none

UNSIGNED_PKG := $(BUILD)/brewau-$(VERSION)-unsigned.pkg
SIGNED_PKG := $(BUILD)/brewau-$(VERSION).pkg

.PHONY: all stage pkg sign notarize release tap test lint install uninstall clean app agent app-check

all: pkg

app:
	mkdir -p "$(BUILD)/brewau.app/Contents/MacOS" "$(BUILD)/brewau.app/Contents/Resources"
	xcrun swiftc -O -parse-as-library -target arm64-apple-macos14.0 -module-cache-path "$(BUILD)/swift-module-cache" \
		app/Core.swift app/AppModel.swift app/Views.swift app/BrewauApp.swift -o "$(BUILD)/brewau.app/Contents/MacOS/brewau"
	sed "s/__VERSION__/$(VERSION)/g" app/Info.plist > "$(BUILD)/brewau.app/Contents/Info.plist"
	xcrun swift -module-cache-path "$(BUILD)/swift-module-cache" app/Icon.swift "$(BUILD)/AppIcon.iconset"
	iconutil -c icns "$(BUILD)/AppIcon.iconset" -o "$(BUILD)/brewau.app/Contents/Resources/AppIcon.icns"
	codesign --force --options runtime $(CODESIGN_TIMESTAMP) --sign "$(CODESIGN_IDENTITY)" "$(BUILD)/brewau.app"

agent:
	mkdir -p $(BUILD)
	xcrun swiftc -O -parse-as-library -target arm64-apple-macos14.0 -module-cache-path "$(BUILD)/swift-module-cache" \
		app/Core.swift app/Completions.swift app/Agent.swift -o "$(BUILD)/brewau-agent"
	codesign --force --options runtime $(CODESIGN_TIMESTAMP) --sign "$(CODESIGN_IDENTITY)" -i com.kastruppro.brewau.agent "$(BUILD)/brewau-agent"

app-check:
	mkdir -p $(BUILD)
	xcrun swiftc -parse-as-library -target arm64-apple-macos14.0 -module-cache-path "$(BUILD)/swift-module-cache" \
		app/Core.swift app/Completions.swift app/Tests.swift -o "$(BUILD)/app-tests"
	"$(BUILD)/app-tests"

stage: app agent
	rm -rf $(ROOT)
	mkdir -p $(ROOT)
	ditto payload $(ROOT)
	ditto "$(BUILD)/brewau.app" "$(ROOT)/Applications/brewau.app"
	cp "$(BUILD)/brewau-agent" "$(ROOT)/opt/brewau/libexec/brewau-agent"
	echo "$(VERSION)" > $(ROOT)/opt/brewau/share/VERSION
	find $(ROOT) -type d -exec chmod 0755 {} +
	find $(ROOT) -type f -exec chmod 0644 {} +
	chmod 0755 $(ROOT)/opt/brewau/bin/* $(ROOT)/opt/brewau/libexec/brew-policy \
		$(ROOT)/opt/brewau/libexec/brewau-upgrade $(ROOT)/opt/brewau/libexec/brewau-setup \
		$(ROOT)/opt/brewau/libexec/brewau-services $(ROOT)/opt/brewau/libexec/brewau-agent \
		"$(ROOT)/Applications/brewau.app/Contents/MacOS/brewau"
	chmod 0755 scripts/preinstall scripts/postinstall

pkg: stage
	pkgbuild --root $(ROOT) --scripts scripts --identifier $(IDENTIFIER) \
		--component-plist app/components.plist \
		--version $(VERSION) --install-location / --ownership recommended \
		$(BUILD)/brewau-component.pkg
	sed "s/__VERSION__/$(VERSION)/" distribution.xml > $(BUILD)/distribution.xml
	productbuild --distribution $(BUILD)/distribution.xml --package-path $(BUILD) \
		--version $(VERSION) $(UNSIGNED_PKG)
	@echo "Built $(UNSIGNED_PKG)"

sign: CODESIGN_IDENTITY = $(APPLICATION_IDENTITY)
sign: CODESIGN_TIMESTAMP = --timestamp
sign: pkg
	productsign --sign "$(INSTALLER_IDENTITY)" --timestamp $(UNSIGNED_PKG) $(SIGNED_PKG)
	pkgutil --check-signature $(SIGNED_PKG)

notarize: sign
	"$(NOTARIZE)" --profile "$(NOTARY_PROFILE)" "$(SIGNED_PKG)"

# install.sh downloads releases/latest/download/brewau.pkg, so upload that name.
release: notarize
	cp $(SIGNED_PKG) $(BUILD)/brewau.pkg
	@echo "Release ready: upload $(SIGNED_PKG) and $(BUILD)/brewau.pkg to GitHub release v$(VERSION)"

# Points the tap's brewau cask at the uploaded release; push the tap after this.
# No prerequisites: rebuilding would give the cask the checksum of a package nobody uploaded.
tap:
	@test -f "$(SIGNED_PKG)" || { echo "tap: $(SIGNED_PKG) is missing; run 'make release' and upload it first" >&2; exit 1; }
	@signature="$$(pkgutil --check-signature "$(SIGNED_PKG)")" && \
		case "$$signature" in *"Developer ID Installer: "*) ;; *) false ;; esac || \
		{ echo "tap: $(SIGNED_PKG) is not signed with a Developer ID Installer certificate" >&2; exit 1; }
	@xcrun stapler validate "$(SIGNED_PKG)" || { echo "tap: $(SIGNED_PKG) is not stapled" >&2; exit 1; }
	@# A later `make release` also gives a signed, stapled package, so compare with the upload.
	@asset="$$(mktemp "$(BUILD)/release-asset.XXXXXX")" || exit 1; trap 'rm -f "$$asset"' EXIT; \
		url="$(RELEASE_URL)/v$(VERSION)/brewau-$(VERSION).pkg"; \
		curl -fsSL -o "$$asset" "$$url" || { echo "tap: could not download $$url; upload it first" >&2; exit 1; }; \
		cmp -s "$(SIGNED_PKG)" "$$asset" || { echo "tap: $(SIGNED_PKG) is not the uploaded package at $$url" >&2; exit 1; }
	scripts/update-tap $(SIGNED_PKG) $(VERSION) $(TAP_DIR)

test:
	@set -e; for t in tests/*_test.sh; do echo "$$t"; /bin/bash "$$t"; done

lint:
	@command -v shellcheck >/dev/null || { echo "shellcheck not found; install it with: brew install shellcheck" >&2; exit 1; }
	shellcheck -x -S warning payload/opt/brewau/bin/* payload/opt/brewau/libexec/* scripts/* install.sh tests/*.sh

# Install from this checkout without building a package.
install: stage
	sudo ./install.sh --from $(ROOT)

uninstall:
	sudo /opt/brewau/libexec/brewau-setup uninstall

clean:
	rm -rf $(BUILD)
