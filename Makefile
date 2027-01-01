.PHONY: check-app-notices build release release-universal safari-appex debug-universal release-universal-adhoc release-browser-preview run clean test ax-contract snapshot pseudo-locale integration-native install setup reset reset-full icons check-icons-deps check-brand-assets-fresh check-dev-deps ci \
        signing-check notary-restore unlock-signing bundle-dist bundle-dist-debug bundle-adhoc bundle-adhoc-debug dmg dmg-both notarize notarize-both staple staple-both verify-notarization verify-notarization-both release-dmg seal-both \
        supply-chain-check audit release-dmg-smoke both-resolve both-compose both-verify both-publish brand-sync \
        release-preflight bump-release publish-preflight publish-appcast publish-appcast-staging github-release

# The Journal app's source, build, signing and publication live in
# solstone-journal (platforms/macos), which consumes this repository's shared
# libraries and release helpers at an exact commit. This Makefile builds and
# ships the capture app (solstone.app) and composes the combined image.

# Default goal when running bare `make` — build the project. brand-sync is
# opt-in (run it manually when the brand spec updates).
.DEFAULT_GOAL := build

# Brand asset source — REQUIRED by `make brand-sync` (no default). Point it at
# your solstone brand asset directory: BRAND_DIR=/path/to/brand make brand-sync
BRAND_DIR ?=

# ---------------------------------------------------------------------------
# Distribution signing (Apple Developer ID + notarization)
#
# Activated 2026-04-20 when the sol pbc Apple Developer Program went live
# (team 7QCG8V4M6H). Certs live in a dedicated sol-signing keychain on the
# release host, isolated from the login keychain. Notarytool uses an ASC
# API key (no app-specific password).
# ---------------------------------------------------------------------------
DEVELOPER_ID_APP       ?= Developer ID Application: sol pbc (7QCG8V4M6H)
DEVELOPER_ID_INSTALLER ?= Developer ID Installer: sol pbc (7QCG8V4M6H)
NOTARY_PROFILE         ?= sol-pbc-notary
SIGNING_KEYCHAIN       ?= $(HOME)/Library/Keychains/sol-signing.keychain-db
SIGNING_KC_PASS_FILE   ?= $(HOME)/.config/sol-pbc/signing/keychain-password
# ASC API key + identifiers used by `make notary-restore` to rebuild the
# notarytool keychain profile when it evicts (the profile lives inside
# sol-signing.keychain-db and is reconstructable from these three inputs).
# Mirrors the operator-held App Store Connect API key.
ASC_API_KEY_FILE       ?= $(HOME)/.config/sol-pbc/signing/apple-asc-api-key.p8
ASC_API_KEY_ID         ?= SNP7CMKMZ5
ASC_API_ISSUER         ?= 0fe42f6d-2c46-4f09-a9c2-152b20b3ea19
RELEASE_IDENTITY       := python3 scripts/release_identity.py
KEYCHAIN_SEARCH_LIST   := python3 scripts/keychain_search_list.py
DIST_VERSION           := $(shell $(RELEASE_IDENTITY) identity --app sol --plist Sources/solstone/Info.plist --field short_version 2>/dev/null || echo 0.0.0)
DIST_BUILD             := $(shell $(RELEASE_IDENTITY) identity --app sol --plist Sources/solstone/Info.plist --field bundle_version 2>/dev/null || echo 0)
DMG_NAME               ?= $(shell $(RELEASE_IDENTITY) identity --app sol --version '$(DIST_VERSION)' --field dmg_name)
# The combined image is composed from each app's published DMG, so its name
# comes from the resolved inputs (scripts/both_dmg.py), never from this tree.
BOTH_DIR               ?= .both
BOTH_DMG_NAME          ?= $(shell python3 scripts/both_dmg.py name --inputs $(BOTH_DIR)/inputs.json 2>/dev/null)
DMG_VOLNAME            ?= solstone
DMG_APP                ?= solstone.app
DMG_ICON               ?= solstone.app
SPARKLE_ARTIFACT_DIR   ?= vendor/sparkle
SPARKLE_FRAMEWORK      ?= $(SPARKLE_ARTIFACT_DIR)/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
ENTITLEMENTS_PLIST     := Sources/solstone/entitlements.plist
# App-only entitlements (adds the DP-keychain keychain-access-groups). Profile-less
# bundled helpers keep the base ENTITLEMENTS_PLIST — a helper signed with the restricted
# keychain entitlements is SIGKILLed by amfi (exit 137).
APP_ENTITLEMENTS_PLIST := Sources/solstone/entitlements-app.plist
# Local ad-hoc test builds only; never shipped; never referenced by any production
# or CI target. ADHOC_SIGN_ID resolves to the optional stable dev-cert CN when present,
# else "-" (pure ad-hoc). Expanded lazily — only the bundle-adhoc recipe references it.
ADHOC_SIGN_ID      ?= $(shell scripts/adhoc-dev-cert.sh identity 2>/dev/null || echo -)
ADHOC_ENTITLEMENTS ?= $(ENTITLEMENTS_PLIST)
BUNDLE_BUILD_TARGET ?= release-universal
BUNDLE_CONFIGURATION ?= Release
BUNDLE_SWIFT_CONFIGURATION = $(if $(filter Debug,$(BUNDLE_CONFIGURATION)),debug,release)
# Re-vendor brand SVGs from the canonical source. `make ci` gates on the
# committed *generated* output staying current with these SVGs (via
# check-brand-assets-fresh below) — it does not run brand-sync itself, since
# brand-sync pulls from an external, non-repo brand source. Run brand-sync
# locally when the brand spec updates, then `make icons` and commit the diff.
# G2 retired the wordmark and icon-tier aliases;
# vendor the one current mark under its current name. Menubar template SVGs
# (sol-ring-mb-*) are a separate template family, already on the ruled
# construction, and are not overwritten here.
brand-sync:
	@test -n "$(BRAND_DIR)" || { echo "brand: BRAND_DIR is required — point it at your solstone brand asset directory (BRAND_DIR=/path/to/brand make brand-sync)"; exit 1; }
	@test -d "$(BRAND_DIR)" || { echo "brand: BRAND_DIR=$(BRAND_DIR) not found"; exit 1; }
	cp "$(BRAND_DIR)/mark.svg" assets/mark.svg
	cp "$(BRAND_DIR)/lockup-solstone-horizontal.svg" assets/lockup-solstone-horizontal.svg
	# macOS app icon uses the macOS-convention squircle source (inset rounded-rect
	# plate on a transparent canvas — macOS does NOT auto-mask icons). Do NOT
	# point this at a full-bleed master: that ships the lone non-native square in
	# the Dock. The unified wordmark direction (locked 2026-06-25) is ONE mark at all
	# sizes — no per-size hand-tuned 16/32 variants; `make icons` renders icon-app.svg
	# at every iconset size.
	cp "$(BRAND_DIR)/app-icon/app-icon-macos.svg" assets/icon-app.svg
	# The layered icon macOS 26 and later draws: two flat vector layers over a light and a
	# dark ground set in icon.json. solstone-swift carries the same file in Sources/.
	cp "$(BRAND_DIR)/app-icon/icon-composer/beams.svg" "$(BRAND_DIR)/app-icon/icon-composer/ring.svg" assets/AppIcon.icon/Assets/
	@echo "brand: synced from $(BRAND_DIR)"

# Build debug version
build:
	./scripts/with-import-reader build

# Build release version
release:
	./scripts/with-import-reader build -c release

SWIFT_BUILD_FLAGS ?=
# Owner releases include browser intake with production host IDs only.
BROWSER_PREVIEW ?= 1
BROWSER_DEVELOPMENT_HOST ?= 0
ifeq ($(BROWSER_DEVELOPMENT_HOST),1)
ifneq ($(BROWSER_PREVIEW),1)
$(error BROWSER_DEVELOPMENT_HOST=1 requires BROWSER_PREVIEW=1)
endif
SWIFT_BUILD_FLAGS += -Xswiftc -DSOLSTONE_BROWSER_DEVELOPMENT_HOST
endif
ifeq ($(BROWSER_PREVIEW),1)
SWIFT_BUILD_FLAGS += -Xswiftc -DSOLSTONE_BROWSER_INTAKE_PREVIEW
endif

# The Safari extension's handler is an app extension, so it is built here
# rather than as a package product: it needs the extension entry point.
SAFARI_APPEX_SOURCE := Sources/solstone-safari-extension
SAFARI_APPEX_BUILD := .build/safari-appex
SAFARI_APPEX_BUNDLE := solstone.app/Contents/PlugIns/solstone-safari-extension.appex
SAFARI_EXTENSION_FILES := vendor/safari-extension

safari-appex:
	@mkdir -p $(SAFARI_APPEX_BUILD)
	@for arch in arm64 x86_64; do \
		xcrun swiftc -O -target $$arch-apple-macos15.0 -application-extension -parse-as-library \
			-module-name SolstoneSafariExtension -framework SafariServices \
			-Xlinker -e -Xlinker _NSExtensionMain \
			$(SAFARI_APPEX_SOURCE)/SafariWebExtensionHandler.swift \
			-o $(SAFARI_APPEX_BUILD)/solstone-safari-extension-$$arch || exit 1; \
	done
	@lipo -create -output $(SAFARI_APPEX_BUILD)/solstone-safari-extension \
		$(SAFARI_APPEX_BUILD)/solstone-safari-extension-arm64 $(SAFARI_APPEX_BUILD)/solstone-safari-extension-x86_64

# Build universal binary (arm64 + x86_64)
release-universal:
	./scripts/with-import-reader build -c release --arch arm64 --arch x86_64 --product solstone $(SWIFT_BUILD_FLAGS)
	swift build -c release --arch arm64 --arch x86_64 --product solstone-watchdog $(SWIFT_BUILD_FLAGS)
ifeq ($(BROWSER_PREVIEW),1)
	swift build -c release --arch arm64 --arch x86_64 --product solstone-browser-host $(SWIFT_BUILD_FLAGS)
	@$(MAKE) safari-appex
endif

# Debug executable with the production Developer ID signing and keychain plane.
# This is used only by the explicit v3 live-probe bundle target below.
debug-universal:
	./scripts/with-import-reader build -c debug --arch arm64 --arch x86_64 --product solstone $(SWIFT_BUILD_FLAGS)
	swift build -c debug --arch arm64 --arch x86_64 --product solstone-watchdog $(SWIFT_BUILD_FLAGS)
ifeq ($(BROWSER_PREVIEW),1)
	swift build -c debug --arch arm64 --arch x86_64 --product solstone-browser-host $(SWIFT_BUILD_FLAGS)
	@$(MAKE) safari-appex
endif

# Local ad-hoc test builds only; never shipped; never set by any production target.
# The bundle uses the same pinned credential backend as production; no Info.plist plane override.
release-universal-adhoc:
	./scripts/with-import-reader build -c release --arch arm64 --arch x86_64 --product solstone $(SWIFT_BUILD_FLAGS)
	swift build -c release --arch arm64 --arch x86_64 --product solstone-watchdog $(SWIFT_BUILD_FLAGS)
ifeq ($(BROWSER_PREVIEW),1)
	swift build -c release --arch arm64 --arch x86_64 --product solstone-browser-host $(SWIFT_BUILD_FLAGS)
endif

BROWSER_PREVIEW_APP := .build/browser-preview/Solstone.app
BROWSER_HOST_CODESIGN_IDENTIFIER := app.solstone.observer.browser-host
BROWSER_HOST_ENTITLEMENTS := Sources/solstone-browser-host/entitlements.plist
BROWSER_HOST_CODESIGN_OPTIONS := --options runtime

# The caller signs the nested helper with the identifier, entitlements, and
# hardened-runtime options above before signing the outer preview app.
release-browser-preview:
	@$(MAKE) bundle-dist BROWSER_PREVIEW=1

# Run the built app from the source tree and stream all logs to a timestamped
# file in scratch/. Run `make bundle-dist` first to produce solstone.app.
# Keeps capturing across app restarts. Ctrl+C to stop.
run:
	@test -d solstone.app || { echo "error: solstone.app not found — run 'make bundle-dist' (or 'make bundle-adhoc') first"; exit 1; }
	@mkdir -p scratch; \
	LOG=scratch/$$(date +%Y%m%d_%H%M%S).log; \
	echo "Streaming logs → $$LOG  (Ctrl+C to stop)"; \
	/usr/bin/log stream --predicate 'subsystem BEGINSWITH "app.solstone.observer"' --level debug > "$$LOG" 2>&1 & \
	STREAM_PID=$$!; \
	open --env SOLSTONE_DEV_LAUNCH=1 solstone.app; \
	trap "kill $$STREAM_PID 2>/dev/null; echo; echo 'Log saved: $$LOG'" INT TERM; \
	wait $$STREAM_PID

# Clean all build artifacts
clean:
	swift package clean
	rm -rf .build
	rm -rf solstone.app

# Run tests
test:
	./scripts/with-import-reader test

ax-contract:
	AX_CONTRACT_REGEN=1 ./scripts/run-ci.sh -c release -Xswiftc -DSOLSTONE_TEST_SUPPORT --filter AXContractTests.contractMatchesCommittedFileOrRegenerates
	AX_CONTRACT_REGEN=1 ./scripts/run-ci.sh --filter AXContractTests.contractMatchesCommittedFileOrRegenerates

.PHONY: check-rust-notices
check-rust-notices:
	RUSTUP_TOOLCHAIN=$(TERMINAL_RUST_TOOLCHAIN) python3 scripts/check_rust_notices.py

ci: check-sparkle check-catalog check-rust-notices
	shasum -a 256 -c vendor/solstone-folder-eligibility.sha256
	shasum -a 256 -c vendor/solstone-core-structured-exports.sha256
	shasum -a 256 -c vendor/solstone-import-transfer.sha256
	shasum -a 256 -c vendor/solstone-agent-sessions.sha256
	shasum -a 256 -c vendor/solstone-notice-presentation.sha256
	@./scripts/run-ci.sh

ci-release: check-sparkle check-catalog check-rust-notices
	@./scripts/run-ci.sh -c release -Xswiftc -DSOLSTONE_TEST_SUPPORT -Xswiftc -DSOLSTONE_BROWSER_INTAKE_PREVIEW

.PHONY: ci-release

# On-demand integration tier: the capture app's real door, proxy and SPL
# transport against a native journal runtime, inside an isolated home. Opt-in
# only; `make ci` compiles these suites and lists them as skipped. The journal is
# started by the Journal package's test-only `journal-integration-fixture`
# (solstone-journal, platforms/macos: `make integration-fixture`), so this
# package never imports the Journal app's runtime code. Both inputs are explicit:
#   SOLSTONE_NATIVE_RUNTIME_DIR           an accepted native runtime tree
#   SOLSTONE_JOURNAL_INTEGRATION_FIXTURE  the built fixture executable
# The first output line names the runtime version and a digest over its tree.
# Not a release gate: signed-artifact, Sparkle and relay acceptance stay on the
# release rig.
integration-native:
	@RUNTIME="$${SOLSTONE_NATIVE_RUNTIME_DIR:-}"; \
		test -n "$$RUNTIME" || { echo "error: SOLSTONE_NATIVE_RUNTIME_DIR=<accepted native runtime tree> required"; exit 1; }; \
		test -x "$$RUNTIME/bin/solstone" || { echo "error: no solstone binary at $$RUNTIME/bin/solstone"; exit 1; }; \
		test -x "$${SOLSTONE_JOURNAL_INTEGRATION_FIXTURE:-}" || { echo "error: SOLSTONE_JOURNAL_INTEGRATION_FIXTURE=<built journal-integration-fixture> required"; exit 1; }; \
		echo "integration-native: runtime $$("$$RUNTIME/bin/solstone" --version) tree-sha256=$$(cd "$$RUNTIME" && find bin lib share -type f | sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1) at $$RUNTIME"; \
		echo "integration-native: fixture $$(shasum -a 256 "$$SOLSTONE_JOURNAL_INTEGRATION_FIXTURE" | cut -d' ' -f1) at $$SOLSTONE_JOURNAL_INTEGRATION_FIXTURE"; \
		SOLSTONE_NATIVE_INTEGRATION=1 SOLSTONE_NATIVE_RUNTIME_DIR="$$RUNTIME" ./scripts/with-import-reader test --no-parallel --filter NativeIntegration

# Render view snapshots
snapshot:
	./scripts/with-import-reader test --filter Snapshot

# Run the dev/test-only en-XA pseudo-locale sweep against a staged clone of the test bundle.
pseudo-locale:
	python3 scripts/pseudo_locale.py --self-test
	python3 scripts/pseudo_locale.py --strict

check-dev-deps:
	@xcodebuild -version > /dev/null 2>&1 || \
		{ echo "error: Xcode is required for local builds"; \
		  echo "       install the full Xcode app from the Mac App Store, then run it once"; \
		  exit 1; }

# =======================================================================
# Distribution pipeline: Developer ID signed + notarized DMG
#
# Use `make release-dmg` to produce a signed, notarized, stapled DMG ready to
# hand out for ad-hoc install. `make bundle-dist` signs solstone.app without the
# journal runtime plane.
# All signing runs headless over SSH using the sol-signing keychain (see
# header).
# =======================================================================

# Read-only check that Developer ID certs + notary profile are ready.
# If the notary profile has evicted (recurring failure mode), auto-heal
# from the local ASC API key. Cert checks remain hard-fail because cert
# loss is a different class of problem and warrants operator attention.
signing-check:
	@security find-identity -v -p codesigning | grep -q '"$(DEVELOPER_ID_APP)"' || \
		{ echo "error: '$(DEVELOPER_ID_APP)' not found in any keychain on the search list"; \
		  echo "       ensure $(SIGNING_KEYCHAIN) is in 'security list-keychains -d user'"; \
		  exit 1; }
	@security find-identity -v | grep -q '"$(DEVELOPER_ID_INSTALLER)"' || \
		{ echo "error: '$(DEVELOPER_ID_INSTALLER)' not found"; exit 1; }
	@xcrun notarytool history --keychain-profile "$(NOTARY_PROFILE)" --keychain "$(SIGNING_KEYCHAIN)" > /dev/null 2>&1 || \
		{ echo "notarytool profile '$(NOTARY_PROFILE)' missing — auto-restoring from $(ASC_API_KEY_FILE)…"; \
		  $(MAKE) -s notary-restore; }
	@echo "✓ Developer ID certs + notary profile ready"

# Rebuild the notarytool keychain profile from the local ASC API key.
# Idempotent — safe to re-run. Use when `signing-check` fails on the
# notary profile (most common failure mode: profile evicts after OS
# updates, keychain rotation, or other tool churn). The .p8 + key-id +
# issuer-id are the source of truth; the profile is reconstructable
# from them.
notary-restore: unlock-signing
	@test -f "$(ASC_API_KEY_FILE)" || \
		{ echo "error: ASC API key missing at $(ASC_API_KEY_FILE)"; \
		  echo "       copy the operator-held key to $(ASC_API_KEY_FILE) on this host, then chmod 600 it"; \
		  exit 1; }
	@xcrun notarytool store-credentials "$(NOTARY_PROFILE)" \
		--key "$(ASC_API_KEY_FILE)" \
		--key-id "$(ASC_API_KEY_ID)" \
		--issuer "$(ASC_API_ISSUER)" \
		--keychain "$(SIGNING_KEYCHAIN)" >/dev/null
	@echo "✓ notarytool profile '$(NOTARY_PROFILE)' restored in $(SIGNING_KEYCHAIN)"

# Pre-flight gate before kicking off `make release-dmg`. Catches the
# 2026-05-12 ghost-fix scenario where in-session swift edits were live on
# disk during the cold smoke but never committed — a rebuild would have
# shipped without them. Verifies: working tree clean, on a branch tracking
# origin, no stale signing/build processes that might hold a keychain
# prompt open, signing-check (which auto-heals notary profile).
release-preflight: signing-check
	@if ! git diff --quiet || ! git diff --cached --quiet; then \
		echo "error: working tree has uncommitted changes — commit or stash before release"; \
		git status --short; \
		exit 1; \
	fi
	@# Inspect the program and script argument, not command names mentioned in unrelated arguments.
	@STALE="$$(ps -Ao pid=,args= | awk '{a=$$2; b=$$3; sub(/.*\//,"",a); sub(/.*\//,"",b); if (a ~ /^(tmux-run|notarytool|codesign|wheel-macos)$$/ || a ~ /sign-and/ || b ~ /^(tmux-run|notarytool|codesign|wheel-macos)$$/ || b ~ /sign-and/) print}' || true)"; \
		[ -z "$$STALE" ] || { \
			echo "error: stale signing/build processes — one may be holding a keychain prompt:"; \
			echo "$$STALE"; \
			echo "       investigate with tmux capture-pane, then 'pkill -9 -f <pattern>'"; \
			exit 1; \
		}
	@BRANCH="$$(git rev-parse --abbrev-ref HEAD)"; \
		[ "$$BRANCH" = "main" ] || { echo "warn: releasing from non-main branch '$$BRANCH'"; }
	@AHEAD="$$(git rev-list --count @{u}..HEAD 2>/dev/null || echo 0)"; \
		[ "$$AHEAD" = "0" ] || { echo "warn: $$AHEAD local commit(s) ahead of upstream — push before release"; }
	@echo "✓ release pre-flight clean: tree clean, no stale processes, signing ready"

# Bump the solstone app's user-visible version and root changelog.
#
# Usage: make bump-release VERSION=1.1.4 BUILD=6
#   VERSION  required, semver — sets CFBundleShortVersionString
#   BUILD    required, integer — sets CFBundleVersion (must be newer than
#            Info.plist and every build on the production and staging feeds)
#
# Side effects: solstone Info.plist version strings updated; the staged CHANGELOG.md
# Unreleased notes become the new dated version and one empty Unreleased
# section remains above them. Does NOT commit.
bump-release:
	@test -n "$(VERSION)" || { echo "error: VERSION=... required (e.g. VERSION=1.1.4)"; exit 1; }
	@test -n "$(BUILD)"   || { echo "error: BUILD=... required (e.g. BUILD=6)"; exit 1; }
	@test -z "$(SOLSTONE)" || { echo "error: SOLSTONE= is retired; the journal app carries a native runtime"; exit 1; }
	@CURRENT_BUILD="$(DIST_BUILD)"; \
		python3 -c "import sys; sys.exit(0 if int('$(BUILD)') > int('$$CURRENT_BUILD') else 1)" || \
		{ echo "error: BUILD=$(BUILD) must be strictly greater than current $$CURRENT_BUILD (Sparkle uses CFBundleVersion for 'is newer?')"; exit 1; }
	@python3 scripts/release_identity.py check-build --app sol --build "$(BUILD)"
	@python3 scripts/cut_changelog.py CHANGELOG.md "$(VERSION)" --check-only
	@$(RELEASE_IDENTITY) set-plist-version --app sol --version "$(VERSION)" --build "$(BUILD)"
	@echo "✓ Info.plist: CFBundleShortVersionString=$(VERSION), CFBundleVersion=$(BUILD)"
	@python3 scripts/cut_changelog.py CHANGELOG.md "$(VERSION)"
	@echo "✓ CHANGELOG.md: cut staged [Unreleased] notes into [$(VERSION)]"
	@echo ""
	@echo "next steps:"
	@echo "  1. review CHANGELOG.md — confirm the staged release notes and contributor credits"
	@echo "  2. git diff to review"
	@echo "  3. git add Sources/solstone/Info.plist CHANGELOG.md"
	@echo "  4. git commit -m 'release: bump to $(VERSION) (build $(BUILD))'"
	@echo "  5. git push origin main"
	@echo "  6. make release-preflight && make release-dmg"

# Unlock the sol-signing keychain and add it to the session search list.
# Fresh SSH sessions don't always inherit the user-domain search list, so
# setting it here makes `make signing-check` work from any session (not just
# a long-lived build tmux window).
unlock-signing:
	@$(KEYCHAIN_SEARCH_LIST) prepend "$(SIGNING_KEYCHAIN)" >/dev/null
	@if [ -f "$(SIGNING_KC_PASS_FILE)" ]; then \
		security unlock-keychain -p "$$(cat $(SIGNING_KC_PASS_FILE))" "$(SIGNING_KEYCHAIN)"; \
	else \
		echo "warn: $(SIGNING_KC_PASS_FILE) missing — signing keychain may be locked"; \
	fi

# Build a universal .app bundle signed with Developer ID Application + hardened runtime.
# Separate from `bundle-adhoc`, which is the local-only unsigned/dev-cert path.
bundle-dist: unlock-signing signing-check $(BUNDLE_BUILD_TARGET)
	@products=$$(swift build -c $(BUNDLE_SWIFT_CONFIGURATION) --arch arm64 --arch x86_64 $(SWIFT_BUILD_FLAGS) --show-bin-path) && \
		$(MAKE) --no-print-directory assemble-dist-bundle SWIFT_PRODUCTS_DIR="$$products"

# The terminal helper is built from a pinned revision of the shared engine, with that
# revision's own lockfile.
TERMINAL_CRATE_REV := c8496e21957745c9d0058cc7b9d4e547b3df495c
TERMINAL_RUST_TOOLCHAIN := 1.97.1
TERMINAL_HELPER_DIR := .build/terminal-helper

.PHONY: terminal-helper verify-terminal-dsym
terminal-helper:
	@rustup target add --toolchain $(TERMINAL_RUST_TOOLCHAIN) aarch64-apple-darwin x86_64-apple-darwin
	@for target in aarch64-apple-darwin x86_64-apple-darwin; do \
		RUSTUP_TOOLCHAIN=$(TERMINAL_RUST_TOOLCHAIN) \
		SOLSTONE_TERMINAL_SOURCE_COMMIT=$(TERMINAL_CRATE_REV) \
		CARGO_PROFILE_RELEASE_DEBUG=2 \
		CARGO_PROFILE_RELEASE_STRIP=none \
		CARGO_PROFILE_RELEASE_SPLIT_DEBUGINFO=unpacked \
		CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_DEBUG=0 \
		CARGO_PROFILE_RELEASE_BUILD_OVERRIDE_STRIP=false \
			cargo install --locked --force --git https://github.com/solpbc/solstone-linux --rev $(TERMINAL_CRATE_REV) \
			--bin solstone-terminal --target $$target \
			--target-dir "$(CURDIR)/$(TERMINAL_HELPER_DIR)/target" \
			--root "$(CURDIR)/$(TERMINAL_HELPER_DIR)/$$target" solstone-terminal || exit 1; \
	done
	@lipo -create -output "$(TERMINAL_HELPER_DIR)/solstone-terminal" \
		"$(TERMINAL_HELPER_DIR)/aarch64-apple-darwin/bin/solstone-terminal" \
		"$(TERMINAL_HELPER_DIR)/x86_64-apple-darwin/bin/solstone-terminal"
	@rm -rf "$(TERMINAL_HELPER_DIR)/solstone-terminal.dSYM"
	@dsymutil "$(TERMINAL_HELPER_DIR)/solstone-terminal" -o "$(TERMINAL_HELPER_DIR)/solstone-terminal.dSYM"
	@strip "$(TERMINAL_HELPER_DIR)/solstone-terminal"
	@python3 scripts/verify_dsym.py --require-arch arm64 --require-arch x86_64 \
		"$(TERMINAL_HELPER_DIR)/solstone-terminal" "$(TERMINAL_HELPER_DIR)/solstone-terminal.dSYM"

verify-terminal-dsym:
	@products="$(SWIFT_PRODUCTS_DIR)"; \
		if [ -z "$$products" ]; then \
			products=$$(swift build -c $(BUNDLE_SWIFT_CONFIGURATION) --arch arm64 --arch x86_64 $(SWIFT_BUILD_FLAGS) --show-bin-path) || exit 1; \
		fi; \
		test -n "$$products" && test -d "$$products" || { echo "error: Swift build products directory is missing" >&2; exit 1; }; \
		python3 scripts/verify_dsym.py --require-arch arm64 --require-arch x86_64 \
			solstone.app/Contents/MacOS/solstone-terminal "$$products/solstone-terminal.dSYM"

# Compile the layered app icon. The result is built, not committed: actool's output is not
# byte-stable. AppIcon.icns stays the fallback and the About window's artwork.
APP_ICON_BUILD := .build/app-icon

.PHONY: app-icon
# Full paths: actool's helper process can outlive a build and run in another one's directory.
app-icon:
	@rm -rf "$(APP_ICON_BUILD)" && mkdir -p "$(APP_ICON_BUILD)"
	@xcrun actool "$(CURDIR)/assets/AppIcon.icon" --compile "$(CURDIR)/$(APP_ICON_BUILD)" --app-icon AppIcon \
		--platform macosx --minimum-deployment-target 15.0 --errors --warnings \
		--output-format human-readable-text --output-partial-info-plist "$(CURDIR)/$(APP_ICON_BUILD)/partial.plist"
	@xcrun assetutil --info "$(APP_ICON_BUILD)/Assets.car" > "$(APP_ICON_BUILD)/assets.json"
	@grep -q IconImageStack "$(APP_ICON_BUILD)/assets.json" || { echo "error: actool did not produce a layered AppIcon" >&2; exit 1; }

.PHONY: assemble-dist-bundle
assemble-dist-bundle: terminal-helper app-icon
	@test -n "$(SWIFT_PRODUCTS_DIR)" && test -d "$(SWIFT_PRODUCTS_DIR)" || { echo "error: Swift build products directory is missing" >&2; exit 1; }
	@echo "Creating distribution app bundle..."
	@rm -rf solstone.app
	@mkdir -p solstone.app/Contents/MacOS solstone.app/Contents/Resources solstone.app/Contents/Frameworks
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone" solstone.app/Contents/MacOS/
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone-watchdog" solstone.app/Contents/MacOS/
	@cp "$(TERMINAL_HELPER_DIR)/solstone-terminal" solstone.app/Contents/MacOS/
	@rm -rf "$(SWIFT_PRODUCTS_DIR)/solstone-terminal.dSYM" && \
		cp -R "$(TERMINAL_HELPER_DIR)/solstone-terminal.dSYM" "$(SWIFT_PRODUCTS_DIR)/solstone-terminal.dSYM"
	@cp Sources/solstone/Info.plist solstone.app/Contents/
	@# Embedded Developer ID provisioning profile authorizes the keychain-access-groups
	@# entitlement (Data Protection keychain for the SPL pairing bundle). Must be in place
	@# before the app is signed so it is sealed into the signature.
	@cp Sources/solstone/embedded.provisionprofile solstone.app/Contents/embedded.provisionprofile
	@cp Sources/solstone/Resources/AppIcon.icns solstone.app/Contents/Resources/
	@cp "$(APP_ICON_BUILD)/Assets.car" solstone.app/Contents/Resources/
	@cp $(APP_NOTICE_FILES) solstone.app/Contents/Resources/
	@mkdir -p solstone.app/Contents/Library/LaunchAgents
	@cp Sources/solstone/app.solstone.observer.watchdog.plist solstone.app/Contents/Library/LaunchAgents/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_solstone.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_JournalMarkKit.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_SetupChrome.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_SolstoneCore.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_JournalLocalAccess.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_UpdateKit.bundle" solstone.app/Contents/Resources/
	@cp -R i18n/generated/AppResources/ solstone.app/Contents/Resources/
	@cp -R "$(SPARKLE_FRAMEWORK)" solstone.app/Contents/Frameworks/
	@install_name_tool -add_rpath "@executable_path/../Frameworks" solstone.app/Contents/MacOS/solstone
	@scripts/strip-build-rpaths.sh strip solstone.app/Contents/MacOS/solstone solstone.app/Contents/MacOS/solstone-watchdog solstone.app/Contents/MacOS/solstone-terminal
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Frameworks/Sparkle.framework
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Resources/solstone_solstone.bundle
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Resources/solstone_JournalMarkKit.bundle
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/Resources/solstone_SetupChrome.bundle
	@codesign --force --options runtime --timestamp \
		--identifier app.solstone.observer.watchdog \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/MacOS/solstone-watchdog
	@codesign --force --options runtime --timestamp \
		--identifier app.solstone.observer.terminal \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/MacOS/solstone-terminal
ifeq ($(BROWSER_PREVIEW),1)
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone-browser-host" solstone.app/Contents/MacOS/
	@scripts/strip-build-rpaths.sh strip solstone.app/Contents/MacOS/solstone-browser-host
	@mkdir -p solstone.app/Contents/Resources/vendor/contracts/native-browser/registration solstone.app/Contents/Resources/vendor/crates/native-browser-frame/src
	@cp vendor/contracts/native-browser/authority.json vendor/contracts/native-browser/envelope.schema.json vendor/contracts/native-browser/browser.schema.json vendor/contracts/native-browser/manifest.json solstone.app/Contents/Resources/vendor/contracts/native-browser/
	@cp vendor/crates/native-browser-frame/src/constants.rs solstone.app/Contents/Resources/vendor/crates/native-browser-frame/src/
	@cp -R vendor/contracts/native-browser/registration/production solstone.app/Contents/Resources/vendor/contracts/native-browser/registration/
ifeq ($(BROWSER_DEVELOPMENT_HOST),1)
	@cp -R vendor/contracts/native-browser/registration/dev solstone.app/Contents/Resources/vendor/contracts/native-browser/registration/
endif
	@codesign --force --options runtime --timestamp \
		--identifier app.solstone.observer.browser-host \
		--entitlements Sources/solstone-browser-host/entitlements.plist \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		solstone.app/Contents/MacOS/solstone-browser-host
	@test -f $(SAFARI_EXTENSION_FILES)/manifest.json || { echo "error: $(SAFARI_EXTENSION_FILES) is missing; run scripts/vendor_safari_extension.sh"; exit 1; }
	@mkdir -p $(SAFARI_APPEX_BUNDLE)/Contents/MacOS $(SAFARI_APPEX_BUNDLE)/Contents/Resources
	@cp $(SAFARI_APPEX_BUILD)/solstone-safari-extension $(SAFARI_APPEX_BUNDLE)/Contents/MacOS/
	@sed -e 's/__SHORT_VERSION__/$(DIST_VERSION)/' -e 's/__BUNDLE_VERSION__/$(DIST_BUILD)/' \
		$(SAFARI_APPEX_SOURCE)/Info.plist > $(SAFARI_APPEX_BUNDLE)/Contents/Info.plist
	@cp -R $(SAFARI_EXTENSION_FILES)/. $(SAFARI_APPEX_BUNDLE)/Contents/Resources/
	@cp -R i18n/generated/ExtensionResources/ $(SAFARI_APPEX_BUNDLE)/Contents/Resources/
	@codesign --force --options runtime --timestamp \
		--entitlements $(SAFARI_APPEX_SOURCE)/entitlements.plist \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		$(SAFARI_APPEX_BUNDLE)
endif
	@codesign --force --options runtime --timestamp \
		--sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" \
		--entitlements "$(APP_ENTITLEMENTS_PLIST)" \
		solstone.app
	@codesign --verify --strict --deep --verbose=2 solstone.app
	@test -f solstone.app/Contents/embedded.provisionprofile || { echo "error: embedded.provisionprofile missing from bundle"; exit 1; }
	@codesign -d --entitlements - --xml solstone.app 2>/dev/null | plutil -p - 2>/dev/null | grep -q '7QCG8V4M6H.app.solstone.observer.spl' || { echo "error: keychain-access-group entitlement missing from signed app (DP keychain would -34018)"; exit 1; }
	@codesign -d --entitlements - --xml solstone.app 2>/dev/null | plutil -p - 2>/dev/null | grep -q 'applinks:go.solstone.app' || { echo "error: associated-domains entitlement missing from signed app"; exit 1; }
	@BAD="$$(find solstone.app -path '*uv*' -o -path '*/python' -o -path '*python3.13*' -o -path '*wheelhouse*' 2>/dev/null | head -1)"; \
		[ -z "$$BAD" ] || { echo "error: solstone.app must not ship the journal runtime plane (found: $$BAD)"; exit 1; }
	@$(MAKE) --no-print-directory check-app-notices
	@scripts/strip-build-rpaths.sh check solstone.app
	@$(MAKE) --no-print-directory verify-terminal-dsym SWIFT_PRODUCTS_DIR="$(SWIFT_PRODUCTS_DIR)"
	@echo "✓ Signed: solstone.app (keychain-access-group + embedded profile verified)"

# Debug-only app bundle for the live v3 fixture probe. It intentionally keeps
# the production Developer ID signature, provisioning profile, and Data
# Protection keychain entitlement so it can read the normal paired identity.
bundle-dist-debug:
	@$(MAKE) bundle-dist BUNDLE_BUILD_TARGET=debug-universal BUNDLE_CONFIGURATION=Debug

# What every solstone.app carries, because an owner can open both in Finder. They're copied before
# the app is signed, so they're sealed into its signature.
APP_NOTICE_FILES := THIRD_PARTY_NOTICES.md RUST_DEPENDENCY_NOTICES.txt LICENSE
NOTICES_APP ?= solstone.app

check-app-notices:
	@for file in $(APP_NOTICE_FILES); do \
		cmp -s "$$file" "$(NOTICES_APP)/Contents/Resources/$$file" || { echo "error: $(NOTICES_APP)/Contents/Resources/$$file is missing or differs from $$file"; exit 1; }; \
	done

# Local ad-hoc test bundle only; never shipped, never update-served, never production.
# Keep in lockstep with bundle-dist; only signing, provisioning, and entitlements differ.
bundle-adhoc: release-universal-adhoc
	@products=$$(swift build -c release --arch arm64 --arch x86_64 $(SWIFT_BUILD_FLAGS) --show-bin-path) && \
		$(MAKE) --no-print-directory assemble-adhoc-bundle SWIFT_PRODUCTS_DIR="$$products"

.PHONY: assemble-adhoc-bundle
assemble-adhoc-bundle: terminal-helper app-icon
	@test -n "$(SWIFT_PRODUCTS_DIR)" && test -d "$(SWIFT_PRODUCTS_DIR)" || { echo "error: Swift build products directory is missing" >&2; exit 1; }
	@echo "Creating local ad-hoc app bundle..."
	@rm -rf solstone.app
	@mkdir -p solstone.app/Contents/MacOS solstone.app/Contents/Resources solstone.app/Contents/Frameworks
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone" solstone.app/Contents/MacOS/
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone-watchdog" solstone.app/Contents/MacOS/
	@cp "$(TERMINAL_HELPER_DIR)/solstone-terminal" solstone.app/Contents/MacOS/
	@rm -rf "$(SWIFT_PRODUCTS_DIR)/solstone-terminal.dSYM" && \
		cp -R "$(TERMINAL_HELPER_DIR)/solstone-terminal.dSYM" "$(SWIFT_PRODUCTS_DIR)/solstone-terminal.dSYM"
	@cp Sources/solstone/Info.plist solstone.app/Contents/
	@cp Sources/solstone/Resources/AppIcon.icns solstone.app/Contents/Resources/
	@cp "$(APP_ICON_BUILD)/Assets.car" solstone.app/Contents/Resources/
	@cp $(APP_NOTICE_FILES) solstone.app/Contents/Resources/
	@mkdir -p solstone.app/Contents/Library/LaunchAgents
	@cp Sources/solstone/app.solstone.observer.watchdog.plist solstone.app/Contents/Library/LaunchAgents/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_solstone.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_JournalMarkKit.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_SetupChrome.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_SolstoneCore.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_JournalLocalAccess.bundle" solstone.app/Contents/Resources/
	@cp -r "$(SWIFT_PRODUCTS_DIR)/solstone_UpdateKit.bundle" solstone.app/Contents/Resources/
	@cp -R i18n/generated/AppResources/ solstone.app/Contents/Resources/
	@cp -R "$(SPARKLE_FRAMEWORK)" solstone.app/Contents/Frameworks/
	@install_name_tool -add_rpath "@executable_path/../Frameworks" solstone.app/Contents/MacOS/solstone
	@scripts/strip-build-rpaths.sh strip solstone.app/Contents/MacOS/solstone solstone.app/Contents/MacOS/solstone-watchdog solstone.app/Contents/MacOS/solstone-terminal
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Frameworks/Sparkle.framework
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Resources/solstone_solstone.bundle
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Resources/solstone_JournalMarkKit.bundle
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/Resources/solstone_SetupChrome.bundle
	@codesign --force --options runtime --timestamp=none \
		--identifier app.solstone.observer.watchdog \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/MacOS/solstone-watchdog
	@codesign --force --options runtime --timestamp=none \
		--identifier app.solstone.observer.terminal \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/MacOS/solstone-terminal
ifeq ($(BROWSER_PREVIEW),1)
	@cp "$(SWIFT_PRODUCTS_DIR)/solstone-browser-host" solstone.app/Contents/MacOS/
	@scripts/strip-build-rpaths.sh strip solstone.app/Contents/MacOS/solstone-browser-host
	@mkdir -p solstone.app/Contents/Resources/vendor/contracts/native-browser/registration solstone.app/Contents/Resources/vendor/crates/native-browser-frame/src
	@cp vendor/contracts/native-browser/authority.json vendor/contracts/native-browser/envelope.schema.json vendor/contracts/native-browser/browser.schema.json vendor/contracts/native-browser/manifest.json solstone.app/Contents/Resources/vendor/contracts/native-browser/
	@cp vendor/crates/native-browser-frame/src/constants.rs solstone.app/Contents/Resources/vendor/crates/native-browser-frame/src/
	@cp -R vendor/contracts/native-browser/registration/production solstone.app/Contents/Resources/vendor/contracts/native-browser/registration/
ifeq ($(BROWSER_DEVELOPMENT_HOST),1)
	@cp -R vendor/contracts/native-browser/registration/dev solstone.app/Contents/Resources/vendor/contracts/native-browser/registration/
endif
	@codesign --force --options runtime --timestamp=none \
		--identifier app.solstone.observer.browser-host \
		--entitlements Sources/solstone-browser-host/entitlements.plist \
		--sign "$(ADHOC_SIGN_ID)" \
		solstone.app/Contents/MacOS/solstone-browser-host
endif
	@codesign --force --options runtime --timestamp=none \
		--sign "$(ADHOC_SIGN_ID)" \
		--entitlements "$(ADHOC_ENTITLEMENTS)" \
		solstone.app
	@codesign --verify --strict --deep --verbose=2 solstone.app
	@$(MAKE) --no-print-directory check-app-notices
	@scripts/strip-build-rpaths.sh check solstone.app
	@$(MAKE) --no-print-directory verify-terminal-dsym SWIFT_PRODUCTS_DIR="$(SWIFT_PRODUCTS_DIR)"
	@echo "✓ Signed: solstone.app (local ad-hoc signing)"

# Local ad-hoc debug bundle only; never shipped, never update-served, never production.
# Same recipe as bundle-adhoc with get-task-allow entitlements for debugger attach.
bundle-adhoc-debug:
	@$(MAKE) bundle-adhoc ADHOC_ENTITLEMENTS=Sources/solstone/entitlements-adhoc-debug.plist

# Create and sign DMGs using create-dmg. Worker targets are standalone: build
# bundles first, then run dmg/notarize/staple/verify explicitly. Recursive
# orchestrators intentionally build each app bundle once; `make -n release-dmg*`
# does not fully expand sub-makes, so dry-run each segment when auditing.
#
# create-dmg builds an unsigned DMG; we codesign with --timestamp after
# (notarization needs the secure timestamp, and create-dmg doesn't pass
# extra codesign flags through).
#
# Requires: brew install create-dmg
dmg:
	@test -d "$(DMG_APP)" || { echo "error: $(DMG_APP) not found — run make bundle-dist* first"; exit 1; }
	@$(MAKE) --no-print-directory check-app-notices NOTICES_APP="$(DMG_APP)"
	@rm -f $(DMG_NAME)
	@create-dmg \
	  --volname "$(DMG_VOLNAME)" \
	  --background assets/dmg-background@2x.png \
	  --window-pos 200 200 \
	  --window-size 640 400 \
	  --icon-size 128 \
	  --icon "$(DMG_ICON)" 180 200 \
	  --app-drop-link 460 200 \
	  --hide-extension "$(DMG_ICON)" \
	  --no-internet-enable \
	  $(DMG_NAME) $(DMG_APP)
	@codesign --force --timestamp --sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" $(DMG_NAME)
	@echo "✓ Built: $(DMG_NAME)"

# The combined image's window: both apps in one tray, an arrow to Applications.
# The background is 1640x840 at 144 dpi, so it fills the 820x420 window at 2x.
# The icon coordinates are icon centers, and they match the tray and the
# labels drawn under each icon. Move one only together with the art.
#
# The image carries each app's published, gate-passed bundle and never a build
# from this tree: `scripts/both_dmg.py compose` copies both bundles out of the
# DMGs the production appcasts serve into BOTH_STAGING, then calls this target.
# It is unsigned here; `make seal-both` signs it on the signing host.
dmg-both:
	@test -n "$(BOTH_STAGING)" || { echo "error: BOTH_STAGING unset — run make both-compose, not dmg-both"; exit 1; }
	@test -n "$(BOTH_DMG_NAME)" || { echo "error: BOTH_DMG_NAME unset — run make both-resolve first"; exit 1; }
	@test -d "$(BOTH_STAGING)/solstone.app" || { echo "error: $(BOTH_STAGING)/solstone.app missing"; exit 1; }
	@test -d "$(BOTH_STAGING)/journal.app" || { echo "error: $(BOTH_STAGING)/journal.app missing"; exit 1; }
	@rm -f "$(BOTH_DMG_NAME)"
	create-dmg \
	  --volname "install solstone" \
	  --background assets/dmg-both-background@2x.png \
	  --window-pos 200 200 \
	  --window-size 820 420 \
	  --icon-size 112 \
	  --text-size 12 \
	  --icon "solstone.app" 150 180 \
	  --icon "journal.app" 385 180 \
	  --app-drop-link 712 180 \
	  --hide-extension "solstone.app" \
	  --hide-extension "journal.app" \
	  --no-internet-enable \
	  "$(BOTH_DMG_NAME)" "$(BOTH_STAGING)"
	@echo "✓ Composed (unsigned): $(BOTH_DMG_NAME)"

# Submit for notarization and block until Apple responds.
notarize:
	@test -f "$(DMG_NAME)" || { echo "error: $(DMG_NAME) not found — run make dmg* first"; exit 1; }
	@echo "Submitting $(DMG_NAME) for notarization (typically 1-5 min)…"
	@xcrun notarytool submit $(DMG_NAME) \
		--keychain-profile "$(NOTARY_PROFILE)" --keychain "$(SIGNING_KEYCHAIN)" \
		--wait

notarize-both:
	@$(MAKE) notarize DMG_NAME=$(BOTH_DMG_NAME)

# Attach the notarization ticket to the DMG so Gatekeeper works offline.
staple:
	@test -f "$(DMG_NAME)" || { echo "error: $(DMG_NAME) not found — run make notarize* first"; exit 1; }
	@xcrun stapler staple $(DMG_NAME)

staple-both:
	@$(MAKE) staple DMG_NAME=$(BOTH_DMG_NAME)

# Confirm the DMG will pass Gatekeeper on a fresh Mac.
verify-notarization:
	@test -f "$(DMG_NAME)" || { echo "error: $(DMG_NAME) not found — run make staple first"; exit 1; }
	@test -d solstone.app || { echo "error: solstone.app not found — run make bundle-dist first"; exit 1; }
	@spctl --assess --type open --context context:primary-signature -v $(DMG_NAME) || \
		{ echo "spctl verification failed"; exit 1; }
	@xcrun stapler validate $(DMG_NAME)
	@codesign --verify --strict --verbose=2 solstone.app/Contents/MacOS/solstone-watchdog || \
		{ echo "watchdog signature invalid"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-watchdog 2>&1 | grep -q 'TeamIdentifier=7QCG8V4M6H' || \
		{ echo "watchdog missing Team ID 7QCG8V4M6H"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-watchdog 2>&1 | grep -q 'flags=0x10000(runtime)' || \
		{ echo "watchdog missing hardened runtime flag"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-watchdog 2>&1 | grep -q 'Identifier=app.solstone.observer.watchdog' || \
		{ echo "watchdog identifier mismatch (expected app.solstone.observer.watchdog)"; exit 1; }
	@lipo -archs solstone.app/Contents/MacOS/solstone-watchdog | grep -q 'arm64' || \
		{ echo "watchdog missing arm64 slice"; exit 1; }
	@lipo -archs solstone.app/Contents/MacOS/solstone-watchdog | grep -q 'x86_64' || \
		{ echo "watchdog missing x86_64 slice"; exit 1; }
	@codesign --verify --strict --verbose=2 solstone.app/Contents/MacOS/solstone-terminal || \
		{ echo "terminal helper signature invalid"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-terminal 2>&1 | grep -q 'TeamIdentifier=7QCG8V4M6H' || \
		{ echo "terminal helper missing Team ID 7QCG8V4M6H"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-terminal 2>&1 | grep -q 'flags=0x10000(runtime)' || \
		{ echo "terminal helper missing hardened runtime flag"; exit 1; }
	@codesign -dvvv solstone.app/Contents/MacOS/solstone-terminal 2>&1 | grep -q 'Identifier=app.solstone.observer.terminal' || \
		{ echo "terminal helper identifier mismatch"; exit 1; }
	@lipo -archs solstone.app/Contents/MacOS/solstone-terminal | grep -q 'arm64' || \
		{ echo "terminal helper missing arm64 slice"; exit 1; }
	@lipo -archs solstone.app/Contents/MacOS/solstone-terminal | grep -q 'x86_64' || \
		{ echo "terminal helper missing x86_64 slice"; exit 1; }
	@$(MAKE) --no-print-directory verify-terminal-dsym
	@BAD="$$(find solstone.app -path '*uv*' -o -path '*/python' -o -path '*python3.13*' -o -path '*wheelhouse*' 2>/dev/null | head -1)"; \
		[ -z "$$BAD" ] || { echo "error: solstone.app must not ship the journal runtime plane (found: $$BAD)"; exit 1; }
	@echo "✓ $(DMG_NAME) notarized + stapled"

# The combined image's bundles are checked against the published ones by
# `make both-verify`; this checks only the image's own signature and ticket, so
# it needs no disk-image attach on the signing host.
verify-notarization-both:
	@test -f "$(BOTH_DMG_NAME)" || { echo "error: $(BOTH_DMG_NAME) not found — run make staple-both first"; exit 1; }
	@spctl --assess --type open --context context:primary-signature -v "$(BOTH_DMG_NAME)" || \
		{ echo "both-DMG spctl verification failed"; exit 1; }
	@xcrun stapler validate "$(BOTH_DMG_NAME)"
	@echo "✓ $(BOTH_DMG_NAME) notarized + stapled"

# One-shot orchestrators. They intentionally call standalone worker targets in
# sequence so bundling/signing happens once before DMG notarization.
release-dmg:
	@$(MAKE) bundle-dist
	@$(MAKE) dmg
	@$(MAKE) notarize
	@$(MAKE) staple
	@$(MAKE) verify-notarization
	@echo ""
	@echo "✅ Distribution DMG ready: $(DMG_NAME)"
	@echo "   Signed:  $(DEVELOPER_ID_APP)"
	@echo "   Notary:  $(NOTARY_PROFILE)"
	@echo "   Size:    $$(du -h $(DMG_NAME) | cut -f1)"

# Sign, notarize and staple a composed combined image. Signing host only.
seal-both:
	@test -n "$(BOTH_DMG_NAME)" && test -f "$(BOTH_DMG_NAME)" || { echo "error: composed $(BOTH_DMG_NAME) not found"; exit 1; }
	@codesign --force --timestamp --sign "$(DEVELOPER_ID_APP)" --keychain "$(SIGNING_KEYCHAIN)" "$(BOTH_DMG_NAME)"
	@$(MAKE) notarize-both
	@$(MAKE) staple-both
	@$(MAKE) verify-notarization-both
	@echo ""
	@echo "✅ Combined image sealed: $(BOTH_DMG_NAME)"
	@echo "   Size:    $$(du -h "$(BOTH_DMG_NAME)" | cut -f1)"

# The combined image, start to finish:
#   both-resolve (publish host) → both-compose (any Mac) → seal-both (signing host)
#   → both-verify (any Mac) → both-publish (publish host)
both-resolve:
	$(PUBLISH_PY) scripts/both_dmg.py resolve --dir $(BOTH_DIR) --out $(BOTH_DIR)/inputs.json

both-compose:
	python3 scripts/both_dmg.py compose --inputs $(BOTH_DIR)/inputs.json --dir $(BOTH_DIR) --receipt $(BOTH_DIR)/compose.json

both-verify:
	python3 scripts/both_dmg.py verify --receipt $(BOTH_DIR)/compose.json --dmg "$(BOTH_DMG_NAME)" --out $(BOTH_DIR)/verify.json

both-publish:
	$(PUBLISH_PY) scripts/both_dmg.py publish --inputs $(BOTH_DIR)/inputs.json --receipt $(BOTH_DIR)/compose.json --verify $(BOTH_DIR)/verify.json --dmg "$(BOTH_DMG_NAME)"

supply-chain-check: check-sparkle
	@echo "── supply chain checklist ──"
	@test -f THIRD_PARTY_NOTICES.md || { echo "error: THIRD_PARTY_NOTICES.md missing"; exit 1; }
	@grep -qiE '^##[[:space:]]+Sparkle' THIRD_PARTY_NOTICES.md || { echo "error: THIRD_PARTY_NOTICES.md missing Sparkle entry"; exit 1; }
	@grep -qiE '^##[[:space:]]+aws-lc' THIRD_PARTY_NOTICES.md || { echo "error: THIRD_PARTY_NOTICES.md missing aws-lc entry"; exit 1; }
	@grep -q 'aws-lc-rs' RUST_DEPENDENCY_NOTICES.txt || { echo "error: RUST_DEPENDENCY_NOTICES.txt missing aws-lc-rs entry"; exit 1; }
	@grep -q 'aws-lc-sys' RUST_DEPENDENCY_NOTICES.txt || { echo "error: RUST_DEPENDENCY_NOTICES.txt missing aws-lc-sys entry"; exit 1; }
	@grep -qiE '^##[[:space:]]+swift-crypto' THIRD_PARTY_NOTICES.md || { echo "error: THIRD_PARTY_NOTICES.md missing swift-crypto entry"; exit 1; }
	@grep -qiE '^##[[:space:]]+Inter' THIRD_PARTY_NOTICES.md || { echo "error: THIRD_PARTY_NOTICES.md missing Inter entry"; exit 1; }
	@if grep -qiE '^##[[:space:]]+(uv|python-build-standalone)$$' THIRD_PARTY_NOTICES.md; then \
	    echo "error: THIRD_PARTY_NOTICES.md still lists the retired python-era runtime"; exit 1; \
	fi
	@echo "supply-chain checklist: ok"

audit:
	@set -eu; \
	[ -n "$${AUDIT_ADVISORY_BUNDLE:-}" ] || { echo "audit: AUDIT_ADVISORY_BUNDLE is required" >&2; exit 2; }; \
	[ -n "$${AUDIT_ADVISORY_RECEIPT:-}" ] || { echo "audit: AUDIT_ADVISORY_RECEIPT is required" >&2; exit 2; }; \
	[ -n "$${AUDIT_ADVISORY_PUBKEY:-}" ] || { echo "audit: AUDIT_ADVISORY_PUBKEY is required" >&2; exit 2; }; \
	[ -n "$${AUDIT_ADVISORY_LOCATOR:-}" ] || { echo "audit: AUDIT_ADVISORY_LOCATOR is required" >&2; exit 2; }; \
	[ -n "$${SOLSTONE_LINUX_REPO:-}" ] || { echo "audit: SOLSTONE_LINUX_REPO is required" >&2; exit 2; }; \
	python3 scripts/advisory_audit.py \
		--bundle "$${AUDIT_ADVISORY_BUNDLE}" \
		--receipt "$${AUDIT_ADVISORY_RECEIPT}" \
		--pubkey "$${AUDIT_ADVISORY_PUBKEY}" \
		--locator "$${AUDIT_ADVISORY_LOCATOR}" \
		--linux-repo "$${SOLSTONE_LINUX_REPO}"

release-dmg-smoke:
	@test -f "$(DMG_NAME)" || { echo "error: $(DMG_NAME) not found — run make release-dmg first"; exit 1; }
	@MOUNT="$$(mktemp -d -t solstone-smoke)"; \
	    trap "hdiutil detach \"$$MOUNT\" -quiet -force >/dev/null 2>&1 || true; rm -rf \"$$MOUNT\"" EXIT; \
	    hdiutil attach "$(DMG_NAME)" -mountpoint "$$MOUNT" -nobrowse -quiet || { echo "error: hdiutil attach failed"; exit 1; }; \
	    codesign --verify --strict --deep --verbose=2 "$$MOUNT/solstone.app" || { echo "error: dmg .app codesign verify failed"; exit 1; }; \
	    BAD="$$(find "$$MOUNT/solstone.app" -path '*uv*' -o -path '*/python' -o -path '*python3.13*' -o -path '*wheelhouse*' 2>/dev/null | head -1)"; \
	    [ -z "$$BAD" ] || { echo "error: mounted solstone.app must not ship the journal runtime plane (found: $$BAD)"; exit 1; }; \
	    echo "release-dmg-smoke: ok"

# Install development dependencies needed for local build workflows
install: check-dev-deps
	@if command -v brew > /dev/null 2>&1; then \
		if command -v rsvg-convert > /dev/null 2>&1; then \
			echo "librsvg already installed"; \
		else \
			echo "Installing librsvg via Homebrew..."; \
			brew install librsvg; \
		fi; \
	else \
		echo "Homebrew not found; skipping optional icon dependency (librsvg)"; \
		echo "Install Homebrew and run 'brew install librsvg' if you need 'make icons'"; \
	fi
	@echo "Development dependencies are ready."
	@echo "Use 'make build' for a debug build or 'make bundle-dist' to produce the signed .app."

# Alias for install
setup: install

# Reset TCC permissions and app defaults for testing.
# NOTE: ScreenCapture is intentionally omitted — on macOS 26, tccutil reset ScreenCapture
# without sudo writes a DENIED entry to system TCC.db (it can't clear it without privileges),
# which silently blocks the permission dialog. Use: sudo tccutil reset All app.solstone.observer
reset:
	-tccutil reset Microphone app.solstone.observer
	-defaults delete app.solstone.observer 2>/dev/null
	-rm -f ~/Library/Preferences/app.solstone.observer.plist
	@echo "Microphone TCC and defaults reset."
	@echo "To fully reset screen recording: sudo tccutil reset All app.solstone.observer"

# Full "as-if-new-machine" wipe for reproducing first-run flows.
# Preserves captures/, parakeet/, journal/ — sync state is just a UserDefaults cache,
# segments are the source of truth and will be picked up by the next install.
# Steps requiring sudo or GUI interaction are echoed at the end, not executed
# (tccutil ScreenCapture without sudo writes a DENIED row on macOS 26 — worse than skipping).
reset-full:
	@echo "==> quitting solstone..."
	-@osascript -e 'tell application "solstone" to quit' 2>/dev/null
	-@killall -9 solstone 2>/dev/null
	@echo "==> removing installed app..."
	-@rm -rf /Applications/solstone.app
	@echo "==> wiping app state (keeping captures/, parakeet/, journal/)..."
	-@rm -f  "$(HOME)/Library/Application Support/Solstone/config.json.migrated"
	-@rm -rf "$(HOME)/Library/Application Support/Solstone/logs"
	-@rm -f  $(HOME)/Library/Preferences/app.solstone.capture.plist
	-@rm -f  $(HOME)/Library/Preferences/app.solstone.observer.plist
	-@rm -f  $(HOME)/Library/Preferences/app.solstone.observer.tests.*.plist
	-@killall cfprefsd 2>/dev/null
	@echo "==> clearing caches + LaunchServices registration..."
	-@rm -rf $(HOME)/Library/Caches/app.solstone.* $(HOME)/Library/Caches/com.solstone.*
	-@rm -rf "$(HOME)/Library/Saved Application State/app.solstone."* "$(HOME)/Library/Saved Application State/com.solstone."*
	-@/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -kill -r -domain local -domain system -domain user >/dev/null 2>&1 || true
	@echo ""
	@echo "Local state wiped. Captures preserved at:"
	@echo "  $(HOME)/Library/Application Support/Solstone/captures/"
	@echo ""
	@echo "MANUAL STEPS REMAINING (need sudo / GUI interaction):"
	@echo ""
	@echo "  1. reset TCC entries (requires sudo — unsudoed tccutil writes a DENIED"
	@echo "     row on Tahoe and silently blocks the dialog):"
	@echo "       sudo tccutil reset All app.solstone.observer"
	@echo "       sudo tccutil reset All app.solstone.capture"
	@echo ""
	@echo "  2. open System Settings and remove any stale 'solstone' rows the GUI"
	@echo "     still shows (CDHash-tied entries that tccutil can leave behind):"
	@echo "       open 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'"
	@echo "     check both Screen & System Audio Recording and Microphone."
	@echo ""
	@echo "  3. reboot to flush cfprefsd, tccd, and IconServices:"
	@echo "       sudo shutdown -r now"
	@echo ""
	@echo "Then: make bundle-dist && make run"

# Generate icon assets from SVG sources in assets/
# Requires: rsvg-convert (brew install librsvg), iconutil (built-in macOS)
# Run when SVGs change. Output files are committed so fresh checkouts build cleanly.
# SOURCE_DATE_EPOCH pins Cairo's PDF /CreationDate + /ID so `rsvg-convert -f pdf`
# is byte-deterministic. Without it, every run rewrites ALL template PDFs (Cairo
# embeds a live timestamp + a date-derived /ID), so a one-icon SVG change shows
# all six PDFs as modified. Value is arbitrary but MUST stay constant forever.
icons: export SOURCE_DATE_EPOCH := 1700000000
icons: check-icons-deps
	@echo "Generating icons from SVG sources..."
	@mkdir -p Sources/solstone/Resources
	@TMPDIR=$$(mktemp -d) && \
	ICONSET=$$TMPDIR/AppIcon.iconset && \
	mkdir -p $$ICONSET && \
	\
	echo "  Rendering app icon sizes (per-size SVG selection — never downsample)..." && \
	for size in 16 32 64 128 256 512 1024; do \
		svg=assets/icon-app.svg; \
		if [ -f assets/icon-app-$${size}.svg ]; then \
			svg=assets/icon-app-$${size}.svg; \
		fi; \
		rsvg-convert -w $$size -h $$size $$svg \
			-o $$TMPDIR/icon_$${size}.png; \
		echo "    $${size}x$${size}  ($$svg)"; \
	done && \
	\
	cp $$TMPDIR/icon_16.png    $$ICONSET/icon_16x16.png && \
	cp $$TMPDIR/icon_32.png    $$ICONSET/icon_16x16@2x.png && \
	cp $$TMPDIR/icon_32.png    $$ICONSET/icon_32x32.png && \
	cp $$TMPDIR/icon_64.png    $$ICONSET/icon_32x32@2x.png && \
	cp $$TMPDIR/icon_128.png   $$ICONSET/icon_128x128.png && \
	cp $$TMPDIR/icon_256.png   $$ICONSET/icon_128x128@2x.png && \
	cp $$TMPDIR/icon_256.png   $$ICONSET/icon_256x256.png && \
	cp $$TMPDIR/icon_512.png   $$ICONSET/icon_256x256@2x.png && \
	cp $$TMPDIR/icon_512.png   $$ICONSET/icon_512x512.png && \
	cp $$TMPDIR/icon_1024.png  $$ICONSET/icon_512x512@2x.png && \
	\
	iconutil -c icns $$ICONSET -o Sources/solstone/Resources/AppIcon.icns && \
	echo "  ✓ AppIcon.icns" && \
	\
	echo "  Rendering status bar template icons (vector PDF — renders crisp at any density)..." && \
		rsvg-convert -f pdf assets/sol-ring-mb.svg \
			-o Sources/solstone/Resources/sol-ring-template.pdf && \
		echo "  ✓ sol-ring-template.pdf" && \
		echo "  Rendering status bar variant icons..." && \
		rsvg-convert -f pdf assets/sol-ring-mb-connecting.svg \
			-o Sources/solstone/Resources/sol-ring-icon-connecting-template.pdf && \
		echo "  ✓ sol-ring-icon-connecting-template.pdf" && \
		rsvg-convert -f pdf assets/sol-ring-mb-paused.svg \
			-o Sources/solstone/Resources/sol-ring-icon-paused-template.pdf && \
		echo "  ✓ sol-ring-icon-paused-template.pdf" && \
		rsvg-convert -f pdf assets/sol-ring-mb-attention.svg \
			-o Sources/solstone/Resources/sol-ring-icon-attention-template.pdf && \
		echo "  ✓ sol-ring-icon-attention-template.pdf" && \
		rsvg-convert -f pdf assets/sol-ring-mb-offline.svg \
			-o Sources/solstone/Resources/sol-ring-icon-offline-template.pdf && \
		echo "  ✓ sol-ring-icon-offline-template.pdf" && \
		rsvg-convert -f pdf assets/sol-ring-mb-error.svg \
			-o Sources/solstone/Resources/sol-ring-icon-error-template.pdf && \
		echo "  ✓ sol-ring-icon-error-template.pdf" && \
		mkdir -p Sources/SetupChrome/Resources && \
		rsvg-convert -f pdf assets/lockup-solstone-horizontal.svg \
			-o Sources/SetupChrome/Resources/lockup-solstone-horizontal.pdf && \
		echo "  ✓ lockup-solstone-horizontal.pdf" && \
	\
	rm -rf $$TMPDIR && \
	echo "Icons generated in Sources/solstone/Resources/ and Sources/SetupChrome/Resources/"

check-icons-deps:
	@which rsvg-convert > /dev/null 2>&1 || \
		(echo "error: rsvg-convert not found — run: brew install librsvg"; exit 1)
	@which iconutil > /dev/null 2>&1 || \
		(echo "error: iconutil not found (requires macOS)"; exit 1)

# Fails when a committed generated brand asset (AppIcon.icns or the menubar
# template PDFs) no longer matches what `make icons` produces from its current
# source. Wired into `make ci` via scripts/run-ci.sh so staleness fails the
# routine gate instead of waiting for someone to notice. It also compiles the layered icon.
check-brand-assets-fresh: check-icons-deps app-icon
	@./scripts/check-brand-assets-fresh.sh Sources/solstone/Resources Sources/SetupChrome/Resources

# ────────────────────────────────────────────────────────────────
# Publish targets — RELEASE HOST ONLY
# Do not run from a developer workstation. These are invoked from the
# release host during the release playbook. They require wrangler and the
# local vault private key.
# ────────────────────────────────────────────────────────────────

# Cloudflare account id (account "jer") — wrangler whoami must list this.
CF_ACCOUNT_ID          ?= 3f2c1528c7d4d9685819ea9e9e307c92

# Wrangler/CF-auth preflight. Run on the RELEASE HOST *before* dispatching the
# signing-host DMG build — wrangler's session OAuth degrades silently on a ~24h cadence,
# and the R2 publish is the final step, so a stale token otherwise wastes the
# full ~6min build + notarize before failing. `wrangler whoami` exercises the
# same account-lookup path that breaks on degrade; we assert exit 0 AND that the
# account id is listed (a set CLOUDFLARE_API_TOKEN shadowing the OAuth session
# surfaces here too). NOT `/user/tokens/verify` — it reports "Invalid API Token"
# for OAuth tokens even when healthy.
publish-preflight:
	@echo "preflight: checking wrangler Cloudflare auth on the release host…"
	@out="$$(wrangler whoami 2>&1)"; rc=$$?; \
	if [ $$rc -ne 0 ] || ! printf '%s' "$$out" | grep -q '$(CF_ACCOUNT_ID)'; then \
		echo "error: wrangler Cloudflare auth is degraded — run 'wrangler login' (browser OAuth refresh), then retry." >&2; \
		echo "       expected account id $(CF_ACCOUNT_ID) in 'wrangler whoami' output." >&2; \
		exit 1; \
	fi; \
	echo "preflight: wrangler OK (account $(CF_ACCOUNT_ID))"

# publish-appcast.py needs PyNaCl (Sparkle EdDSA enclosure signing) and boto3
# (R2 multipart upload for >300 MiB DMGs). Run it under an ephemeral uv env so
# the publish never depends on the release host's python site-packages — host
# env drift broke the 1.0.3 publish (host lost nacl/boto3 between trains).
PUBLISH_PY := uv run --no-project --with 'pynacl>=1.6,<2' --with boto3 python3

# ────────────────────────────────────────────────────────────────
# ja1r linkage gate — production publishes are fail-closed on it.
#
# The linkage gate, rig sync and offline verifier are pinned to one revision.
# The gate's revision file is the only source of that pin;
# the sync never follows the harness repository's main branch.
# The Journal app package (solstone-journal, platforms/macos) carries its
# own pin and calls the same harness for the journal profile.
#
# Every lane reads both apps' AX contracts: ax-contract.json from this checkout
# and journal-ax-contract.json from a Journal app checkout, named here as
# JOURNAL_APP_CHECKOUT (the package root inside a solstone-journal clone). Each
# report and the sync receipt bind both commits.
#
# Workflow — one command runs all three steps:
#   python3 <gate-dir>/release_gate.py --profile {sol|paired} …
#   It syncs the harness and both checkouts to the rig, runs every lane on the
#   rig and the spl-link coordinator locally, collects the reports, calls
#   verify-ja1r-gate-<profile> here, and retains every raw artifact before
#   teardown. Harness README § "One command per profile" is the flag reference.
#
# The three steps it composes, for a retry or a one-off:
#   1. make ja1r-gate-sync     — push the pinned harness + this exact HEAD + the
#                                Journal app checkout's HEAD to the rig, read the
#                                revision marker back off it, and write
#                                .ja1r-gate/sync-receipt.json.
#   2. run the lanes on ja1r   — redirect each lane's stdout into a report file
#                                (the direct harness lanes write no files
#                                themselves). See the README for fresh-use,
#                                v2-upgrade-{sol,journal} and spl-link coordination.
#   3. make verify-ja1r-gate-* — offline check of the evidence set; this is what
#                                publish-appcast depends on.
#
# Three workflows: fresh use, V2 upgrade, remote delivery. Report counts are
# fail-closed: sol=3, paired=4 (one upgrade execution per changed app).
# Every profile includes spl-link.json and hashes the exact selected sol DMG.
# This binds observed artifact identity/hash; it does not prove build provenance.
# App version/build cycles are independent, including when both apps ship together.
#
# The verifier never infers an expected identity from the evidence it is
# checking: every version/build/baseline below is passed in explicitly. Only the
# artifact actually being published may come from its Info.plist, which is why
# the Journal identity is always typed in here.
# ────────────────────────────────────────────────────────────────
EXTRO_TOOLS_DIR         ?= $(abspath ..)/extro-tools
GATE_TOOLS              := $(EXTRO_TOOLS_DIR)/tools/solstone-macos-gate
JOURNAL_APP_CHECKOUT    ?= $(abspath ..)/solstone-journal/platforms/macos
JA1R_HOST               ?= ja1r.local
JA1R_HARNESS_DIR        ?= $$HOME/extro-tools/tools/solstone-macos-gate
JA1R_SOL_DIR            ?= $$HOME/projects/solstone-macos
JA1R_JOURNAL_DIR        ?= $$HOME/projects/solstone-journal/platforms/macos
JA1R_GATE_SYNC_RECEIPT  ?= .ja1r-gate/sync-receipt.json

# Default report directories are scoped by profile and app identity, not attempt.
# Use a fresh JA1R_GATE_REPORTS_ROOT or explicit JA1R_GATE_REPORT_DIR for retries.
# fresh-use and spl-link share filenames across profiles but can bind different
# companions: independent cuts hold the other app at its RELEASED identity.
# Preserve previous evidence; paired subsets are only publication adapters after
# full paired verification, not qualification of independent cuts.
JA1R_GATE_REPORTS_ROOT  ?= .ja1r-gate/reports
JA1R_GATE_REPORT_DIR    ?=
JA1R_GATE_REPORT_DIR_SOL     = $(JA1R_GATE_REPORTS_ROOT)/sol-$(DIST_VERSION)-$(DIST_BUILD)
JA1R_GATE_REPORT_DIR_PAIRED  = $(JA1R_GATE_REPORTS_ROOT)/paired-sol-$(DIST_VERSION)-$(DIST_BUILD)-journal-$(JA1R_GATE_JOURNAL_VERSION)-$(JA1R_GATE_JOURNAL_BUILD)

PRODUCT_HEAD := $(shell git rev-parse HEAD 2>/dev/null)
JOURNAL_APP_HEAD = $(shell git -C '$(JOURNAL_APP_CHECKOUT)' rev-parse HEAD 2>/dev/null)

VERIFY_JA1R = python3 '$(GATE_TOOLS)/verify-ja1r-linkage-gate.py' \
	--pin-file scripts/ja1r-gate/extro-tools.rev \
	--sol-commit '$(PRODUCT_HEAD)' --journal-commit '$(JOURNAL_APP_HEAD)'

ja1r-gate-sync:
	@EXTRO_TOOLS_DIR='$(EXTRO_TOOLS_DIR)' JA1R_HOST='$(JA1R_HOST)' \
	 JA1R_HARNESS_DIR='$(JA1R_HARNESS_DIR)' JA1R_SOL_DIR='$(JA1R_SOL_DIR)' \
	 JA1R_JOURNAL_DIR='$(JA1R_JOURNAL_DIR)' JA1R_GATE_SYNC_RECEIPT='$(JA1R_GATE_SYNC_RECEIPT)' \
	 SOL_CHECKOUT='$(CURDIR)' JOURNAL_CHECKOUT='$(JOURNAL_APP_CHECKOUT)' \
	 PIN_FILE='$(CURDIR)/scripts/ja1r-gate/extro-tools.rev' \
	 bash '$(GATE_TOOLS)/sync.sh'

# Refuse a dirty tree: PRODUCT_HEAD would misrepresent what is being published.
ja1r-gate-clean-tree:
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "error: working tree is dirty — the ja1r evidence is bound to a commit," >&2; \
		echo "       so publishing from a dirty tree would misrepresent what shipped." >&2; \
		exit 1; \
	fi

# $(1) profile, $(2) newline-free list of required var names, $(3) extra flags
define require_gate_vars
	@missing=""; \
	for v in $(2); do \
		eval "val=\$$$$v"; \
		[ -n "$$val" ] || missing="$$missing $$v"; \
	done; \
	if [ -n "$$missing" ]; then \
		echo "error: verify-ja1r-gate-$(1) needs these variables, which are unset:" >&2; \
		for v in $$missing; do echo "         $$v=…" >&2; done; \
		echo "" >&2; \
		echo "       e.g. make verify-ja1r-gate-$(1)$$(for v in $$missing; do printf ' %s=…' "$$v"; done)" >&2; \
		echo "       (the gate never guesses an identity from the reports it is checking)" >&2; \
		exit 1; \
	fi
endef

# Remote delivery (spl-link) is one of the three required workflows for every
# profile; both targets pass --sol-dmg. The Journal riding along in a sol-only
# cut is the RELEASED one, so its identity and DMG name are always supplied.
verify-ja1r-gate-sol: ja1r-gate-clean-tree
	$(call require_gate_vars,sol,JA1R_GATE_JOURNAL_VERSION JA1R_GATE_JOURNAL_BUILD JA1R_GATE_SOL_BASELINE_VERSION JA1R_GATE_SOL_BASELINE_BUILD JA1R_GATE_JOURNAL_RUNTIME_PIN JOURNAL_DMG_NAME)
	@test -n '$(JOURNAL_APP_HEAD)' || { echo "error: JOURNAL_APP_CHECKOUT=$(JOURNAL_APP_CHECKOUT) is not a Journal app checkout in a git clone" >&2; exit 1; }
	$(VERIFY_JA1R) --profile sol \
		--report-dir '$(or $(JA1R_GATE_REPORT_DIR),$(JA1R_GATE_REPORT_DIR_SOL))' \
		--fresh-use-journal-handoff '$(or $(JA1R_GATE_FRESH_USE_JOURNAL_HANDOFF),staging)' \
		--sync-receipt '$(JA1R_GATE_SYNC_RECEIPT)' \
		--expected-journal-runtime '$(JA1R_GATE_JOURNAL_RUNTIME_PIN)' \
		--sol-dmg '$(DMG_NAME)' \
		--journal-dmg '$(JOURNAL_DMG_NAME)' \
		--sol-target-version '$(DIST_VERSION)' --sol-target-build '$(DIST_BUILD)' \
		--journal-target-version '$(JA1R_GATE_JOURNAL_VERSION)' \
		--journal-target-build '$(JA1R_GATE_JOURNAL_BUILD)' \
		--sol-baseline-version '$(JA1R_GATE_SOL_BASELINE_VERSION)' \
		--sol-baseline-build '$(JA1R_GATE_SOL_BASELINE_BUILD)'

# Both candidates in one evidence set; the Journal candidate's identity and DMG
# come from its own package and are typed in here.
verify-ja1r-gate-paired: ja1r-gate-clean-tree
	$(call require_gate_vars,paired,JA1R_GATE_JOURNAL_VERSION JA1R_GATE_JOURNAL_BUILD JA1R_GATE_SOL_BASELINE_VERSION JA1R_GATE_SOL_BASELINE_BUILD JA1R_GATE_JOURNAL_BASELINE_VERSION JA1R_GATE_JOURNAL_BASELINE_BUILD JA1R_GATE_JOURNAL_RUNTIME_PIN JA1R_GATE_JOURNAL_BASELINE_RUNTIME_PIN JOURNAL_DMG_NAME)
	@test -n '$(JOURNAL_APP_HEAD)' || { echo "error: JOURNAL_APP_CHECKOUT=$(JOURNAL_APP_CHECKOUT) is not a Journal app checkout in a git clone" >&2; exit 1; }
	$(VERIFY_JA1R) --profile paired \
		--report-dir '$(or $(JA1R_GATE_REPORT_DIR),$(JA1R_GATE_REPORT_DIR_PAIRED))' \
		--fresh-use-journal-handoff '$(or $(JA1R_GATE_FRESH_USE_JOURNAL_HANDOFF),staging)' \
		--sync-receipt '$(JA1R_GATE_SYNC_RECEIPT)' \
		--expected-journal-runtime '$(JA1R_GATE_JOURNAL_RUNTIME_PIN)' \
		--expected-journal-baseline-runtime '$(JA1R_GATE_JOURNAL_BASELINE_RUNTIME_PIN)' \
		--sol-dmg '$(DMG_NAME)' \
		--journal-dmg '$(JOURNAL_DMG_NAME)' \
		--sol-target-version '$(DIST_VERSION)' --sol-target-build '$(DIST_BUILD)' \
		--companion-sol-version '$(DIST_VERSION)' --companion-sol-build '$(DIST_BUILD)' \
		--journal-target-version '$(JA1R_GATE_JOURNAL_VERSION)' \
		--journal-target-build '$(JA1R_GATE_JOURNAL_BUILD)' \
		--sol-baseline-version '$(JA1R_GATE_SOL_BASELINE_VERSION)' \
		--sol-baseline-build '$(JA1R_GATE_SOL_BASELINE_BUILD)' \
		--journal-baseline-version '$(JA1R_GATE_JOURNAL_BASELINE_VERSION)' \
		--journal-baseline-build '$(JA1R_GATE_JOURNAL_BASELINE_BUILD)'

# Production publishes are gated. Staging is NOT — it must stay runnable before
# the rig has produced any evidence at all.
PQ_PUBLISH_ARGS ?=

publish-appcast: publish-preflight verify-ja1r-gate-sol
	$(PUBLISH_PY) scripts/publish-appcast.py $(DIST_VERSION) --app sol --source-checkout . $(PQ_PUBLISH_ARGS)

# Staging publishes the candidate with its own offer and trust bundle to the
# staging site over S3 (no wrangler), so pass
# PQ_STAGING_ARGS="--pq-offer <offer.cose> --pq-trust-bundle <trust.cbor>".
PQ_STAGING_ARGS ?=

publish-appcast-staging:
	$(PUBLISH_PY) scripts/publish-appcast.py $(DIST_VERSION) --app sol --staging $(PQ_STAGING_ARGS)

# Cut a GitHub Release: annotated tag + `gh release create` with the DMG
# attached and CHANGELOG notes. Run AFTER `make publish-appcast` and operator
# approval — the DMG must still be in CWD (publish-appcast.py's flow scp's it
# in). Sparkle is the primary update channel; this is source-release hygiene
# and the GitHub front door. Mirrors solstone / solstone-linux release.sh.
github-release:
	@bash scripts/github-release.sh --app sol $(DIST_VERSION)

.PHONY: publish-preflight publish-appcast publish-appcast-staging github-release \
        ja1r-gate-sync ja1r-gate-clean-tree verify-ja1r-gate-sol verify-ja1r-gate-paired

.PHONY: check-sparkle
check-sparkle:
	python3 scripts/sparkle_dependency.py verify

I18N_CHANNEL ?= production
.PHONY: check-catalog catalog catalog-dev
check-catalog:
	python3 scripts/i18n.py --check

catalog:
	@test -n "$(I18N_COMPILER)" || { echo "set I18N_COMPILER to the pinned i18n-catalog executable" >&2; exit 1; }
	python3 scripts/i18n.py --compiler "$(I18N_COMPILER)" --channel "$(I18N_CHANNEL)"

catalog-dev:
	@$(MAKE) catalog I18N_CHANNEL=development
