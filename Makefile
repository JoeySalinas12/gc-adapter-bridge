# One-word commands for humans and Claude Code. See PLAN.md.
SWIFT_FORMAT ?= swift format
SOURCES      := Package.swift Sources Tests

.PHONY: build test coverage lint format hw-test check ci

build:
	swift build -Xswiftc -warnings-as-errors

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

check:
	@mkdir -p results
	swift run gcab check --port 1 --json results/check-p1.json

ci: lint build test
