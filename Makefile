# Build, test and style gates. CI runs the same targets, so a local `make pre-commit`
# is the gate it will apply. See CONTRIBUTING.md.

SWIFT               ?= swift
BUILD_CONFIGURATION ?= debug
WARNINGS_AS_ERRORS  ?= true
SWIFT_SRC            = Sources Tests Benchmarks/Benchmarks Compatibility/Tests

ifeq ($(WARNINGS_AS_ERRORS),true)
SWIFT_FLAGS += -Xswiftc -warnings-as-errors
# Swift 6.2 wants `unsafe` on `withUnsafePointer` calls that 6.3 calls unnecessary, and
# 6.2 doesn't know the warning group, so the flag goes only to 6.3 and later.
ifeq ($(shell $(SWIFT) --version 2>&1 | grep -Eq 'Swift version (6\.([3-9]|[1-9][0-9])|[7-9])' && echo y),y)
SWIFT_FLAGS += -Xswiftc -Wwarning -Xswiftc UnnecessaryUnsafe
endif
endif

.DEFAULT_GOAL := build
.PHONY: build release test fmt check swift-fmt swift-fmt-check \
        update-licenses check-licenses lint-docs docs pre-commit clean bench compatibility

build:
	$(SWIFT) build -c $(BUILD_CONFIGURATION) $(SWIFT_FLAGS)

release:
	$(MAKE) build BUILD_CONFIGURATION=release

test:
	$(SWIFT) test

## Rewrite sources in place, then apply any missing license headers.
fmt: swift-fmt update-licenses

## Verify formatting, headers and prose. Changes nothing; this is the CI gate.
check: swift-fmt-check check-licenses lint-docs

swift-fmt:
	$(SWIFT) format --recursive --configuration .swift-format -i $(SWIFT_SRC)

swift-fmt-check:
	$(SWIFT) format lint --recursive --strict --configuration .swift-format-nolint $(SWIFT_SRC)

update-licenses:
	python3 scripts/license-headers.py

check-licenses:
	python3 scripts/license-headers.py --check

## Build the DocC wiki and API reference into .build/docs. A broken link fails the build.
docs:
	rm -rf .build/docs .build/*/symbolgraph && mkdir -p .build/docs/symbols
# Swift 6.2 exits with an error for the C module CI2PDCShims after it writes the graph used here.
# Without that graph, the last command fails.
	-$(SWIFT) package dump-symbol-graph --minimum-access-level public --skip-synthesized-members
	find .build -path '*symbolgraph/ReticulumSwift*.symbols.json' -exec cp {} .build/docs/symbols \;
	xcrun docc convert Sources/ReticulumSwift/ReticulumSwift.docc --additional-symbol-graph-dir .build/docs/symbols \
		--output-path .build/docs/ReticulumSwift.doccarchive --warnings-as-errors

## Google developer documentation style, over comments and Markdown.
lint-docs:
	vale $(SWIFT_SRC) docs *.md Compatibility/README.md

pre-commit: check build test

## Hot-path benchmarks (package-benchmark). Malloc counts need jemalloc: set BENCHMARK_DISABLE_JEMALLOC=false.
BENCHMARK_DISABLE_JEMALLOC ?= true
bench:
	cd Benchmarks && BENCHMARK_DISABLE_JEMALLOC=$(BENCHMARK_DISABLE_JEMALLOC) $(SWIFT) package --disable-sandbox benchmark $(BENCH_ARGS)

## The reference implementation's examples, run unmodified against ReticulumSwift.
RNS_VERSION    = $(shell sed -n 's/.*rnsProtocolVersion = "\(.*\)"/\1/p' Sources/ReticulumSwift/Reticulum.swift)
RNS_REFERENCE ?= $(CURDIR)/Compatibility/.build/Reticulum-$(RNS_VERSION)
RNS_PYTHON    ?= $(CURDIR)/Compatibility/.build/python-$(RNS_VERSION)/bin/python
compatibility: $(RNS_REFERENCE) $(RNS_PYTHON)
	cd Compatibility && RNS_REFERENCE="$(RNS_REFERENCE)" RNS_PYTHON="$(RNS_PYTHON)" $(SWIFT) test

$(RNS_REFERENCE):
	git clone --depth 1 --branch $(RNS_VERSION) https://github.com/markqvist/Reticulum $@

$(RNS_PYTHON):
	python3 -m venv $(@D)/..
	$(@D)/pip install rns==$(RNS_VERSION) || { rm -f $@; exit 1; }

clean:
	$(SWIFT) package clean
	rm -rf .build
