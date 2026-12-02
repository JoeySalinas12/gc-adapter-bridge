# One-word commands for humans and Claude Code. See PLAN.md.
SWIFT_FORMAT ?= swift format
SOURCES      := Package.swift Sources Tests

.PHONY: build build-entitled test coverage lint format hw-test check bench ci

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
