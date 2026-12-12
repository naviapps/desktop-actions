DOTNET_TEST_FLAGS ?=
SDK_TOOLING ?= mise run sdk-tooling --
SWIFT_STRICT_FLAGS := -Xswiftc -warnings-as-errors

.DEFAULT_GOAL := check

.PHONY: check check-source check-distribution build build-release clean format lint test test-consumer native prepare-native prepare-window-management native-verify check-header test-rust test-c test-installed-c test-dotnet test-distribution-tools

check: check-source test test-consumer

check-source: lint check-header test-rust

check-distribution: build-release test-distribution-tools

build build-release test test-consumer: prepare-native

build:
	swift build $(SWIFT_STRICT_FLAGS)

build-release:
	swift build -c release $(SWIFT_STRICT_FLAGS)

clean:
	$(SDK_TOOLING) clean .build target .native-build .deps Artifacts fixtures/consumers/swift/.build \
	  fixtures/acceptance/windows/target-app/target \
	  fixtures/acceptance/windows/host/bin fixtures/acceptance/windows/host/obj \
	  bindings/dotnet/src/NaviApps.DesktopActions/bin bindings/dotnet/src/NaviApps.DesktopActions/obj \
	  bindings/dotnet/tests/DesktopActions.Tests/bin bindings/dotnet/tests/DesktopActions.Tests/obj

format:
	$(SDK_TOOLING) quality format --dotnet

lint:
	$(SDK_TOOLING) quality check --dotnet

test:
	swift test $(SWIFT_STRICT_FLAGS)

test-consumer:
	$(SDK_TOOLING) swift-consumer

prepare-native: native prepare-window-management

native:
	$(SDK_TOOLING) xcframework --ensure

prepare-window-management:
	$(SDK_TOOLING) python -m distribution.prepare_window_management

native-verify:
	$(SDK_TOOLING) xcframework --verify

check-header: native
	$(SDK_TOOLING) c-headers check

test-rust:
	cargo clippy --workspace --all-targets --locked --offline -- -D warnings
	cargo test --workspace --locked --offline

test-dotnet: $(if $(filter Darwin,$(shell uname -s)),native)
	$(SDK_TOOLING) check-binding dotnet $(DOTNET_TEST_FLAGS)

test-c: native
	$(SDK_TOOLING) check-binding c

test-installed-c: native
	$(SDK_TOOLING) rust-c-consumers --language c

test-distribution-tools:
	$(SDK_TOOLING) python -m unittest discover -s distribution/tests -v
