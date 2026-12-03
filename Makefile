# One-word commands for humans and Claude Code. See PLAN.md.
SWIFT_FORMAT ?= swift format
SOURCES      := Package.swift Sources Tests App/Sources

.PHONY: build build-entitled test coverage lint format hw-test check bench ci app app-smoke app-run release release-dry-run

build:
	swift build -Xswiftc -warnings-as-errors

# Compiles the CoreHID virtual gamepad code (needs Apple's HID Virtual Device entitlement
# to actually run; see PLAN.md Phase 8). Separate build dir so it doesn't thrash the cache.
build-entitled:
	swift build --scratch-path .build/entitled -Xswiftc -DVIRTUAL_HID_ENTITLED -Xswiftc -warnings-as-errors

test:
	swift test --parallel

coverage:
	swift test --enable-code-coverage
	scripts/coverage.sh

lint:
	$(SWIFT_FORMAT) lint --strict --recursive $(SOURCES)

format:
	$(SWIFT_FORMAT) format --in-place --recursive $(SOURCES)

hw-test:
	GCAB_HARDWARE=1 swift test --filter HardwareTests

# Add CHECK_FLAGS=--skip-rumble when the gray power plug is not connected.
check:
	@mkdir -p results
	swift run gcab check --port 1 --json results/check-p1.json $(CHECK_FLAGS)

bench:
	@mkdir -p results
	swift run gcab bench --seconds 10 --json results/bench.json

ci: lint build build-entitled test

# Menu-bar app (Phase 6). The project is generated from project.yml and not checked in.
APP_DERIVED := .build/xcode
APP         := $(APP_DERIVED)/Build/Products/Debug/GCAdapterBridge.app

app:
	xcodegen generate --quiet
	xcodebuild -project GCAdapterBridge.xcodeproj -scheme GCAdapterBridge -configuration Debug \
		-derivedDataPath $(APP_DERIVED) -quiet build

# Builds the app, runs it with --smoke-test (fake transport, ~3 s; the app writes the JSON
# fresh each run and exits non-zero if it cannot) and checks the result, the
# menu-bar-only flag and the hardened runtime.
app-smoke: app
	@mkdir -p results
	$(APP)/Contents/MacOS/GCAdapterBridge --smoke-test --smoke-output results/smoke.json
	@test "$$(plutil -extract ok raw results/smoke.json)" = true
	@test "$$(plutil -extract LSUIElement raw $(APP)/Contents/Info.plist)" = true
	@codesign -dv $(APP) 2>&1 | grep -q 'flags=.*runtime'
	@echo "app-smoke: OK (smoke checks, LSUIElement, hardened runtime)"

# Launches the built app normally (menu bar only, no Dock icon).
app-run: app
	open $(APP)

# Signed, notarized app and DMG (needs the Developer ID certificate and the "gcab-notary"
# keychain profile; see PLAN.md Phase 7). Run it from Terminal.app so macOS can ask before
# codesign uses the key. Checks land in results/release-checks.txt.
release:
	scripts/release.sh

# Same pipeline, ad hoc signed and not notarized: no credentials needed. Its own folders
# (.build/release-dry-run, results/release-dry-run-checks.txt), safe beside a real release.
release-dry-run:
	scripts/release.sh --dry-run
