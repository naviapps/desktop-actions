SDK_TOOLING ?= mise run sdk-tooling --
SWIFT_STRICT_FLAGS := -Xswiftc -warnings-as-errors

.DEFAULT_GOAL := check

.PHONY: check check-source check-bindings check-distribution build build-release clean format lint test test-consumer native prepare-native prepare-dependencies native-verify check-header test-rust test-c test-installed-c test-distribution-tools

check: check-source check-bindings test test-consumer

check-source: test-rust

check-bindings: lint check-header

check-distribution: build-release test-distribution-tools

build build-release test: export SDK_TOOLING_LOCAL_FRAMEWORKS := 1
build build-release test test-consumer: prepare-native

build:
	swift build $(SWIFT_STRICT_FLAGS)

build-release:
	swift build -c release $(SWIFT_STRICT_FLAGS)

clean:
	$(SDK_TOOLING) clean .build target .native-build .deps Artifacts fixtures/consumers/swift/.build \
	  fixtures/acceptance/windows/target-app/target fixtures/acceptance/windows/host/target

format:
	$(SDK_TOOLING) quality format

lint:
	$(SDK_TOOLING) quality check

test:
	swift test $(SWIFT_STRICT_FLAGS)

test-consumer:
	$(SDK_TOOLING) swift-consumer

prepare-native: native prepare-dependencies

native:
	$(SDK_TOOLING) xcframework --ensure

prepare-dependencies:
	$(SDK_TOOLING) python -m distribution.prepare_dependencies

native-verify:
	$(SDK_TOOLING) xcframework --verify

check-header: native
	$(SDK_TOOLING) c-headers check

test-rust:
	cargo fmt --all -- --check
	cargo clippy --workspace --all-targets --locked --offline -- -D warnings
	cargo test --workspace --locked --offline

test-c: native
	$(SDK_TOOLING) check-binding c

test-installed-c: native
	$(SDK_TOOLING) rust-c-consumers --language c

test-distribution-tools:
	$(SDK_TOOLING) python -m unittest discover -s distribution/tests -v
