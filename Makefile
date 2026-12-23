.PHONY: all check test test-transport check-darwin
all: check test test-progress test-native

check:
	zsh -n bin/wifi-fix
	zsh -n install.sh
	zsh -n bin/wifi_snapshot.zsh
	zsh -n apps/macos/build.sh
	zsh -n cli/build.sh
	zsh -n tests/test.sh
	zsh -n tests/test_cli.sh
	python3 -IB -c 'from pathlib import Path; files = list(Path("bin").glob("*.py")) + list(Path("tests").glob("*.py")); [compile(p.read_bytes(), str(p), "exec") for p in files]; print("Syntax OK", len(files), "Python files")'

test:
	zsh tests/test.sh
	zsh tests/test_snapshot.sh

test-transport:
	python3 -IB tests/test_transport.py -v

check-darwin:
	python3 -IB tests/check_darwin.py

.PHONY: app test-progress
app:
	zsh apps/macos/build.sh

test-progress:
	@mkdir -p build
	swiftc -swift-version 5 -module-cache-path build/modules apps/macos/Progress.swift tests/test_progress.swift -o build/test-progress
	./build/test-progress

.PHONY: test-native test-portal
test-native:
	@mkdir -p build
	swiftc -swift-version 5 -module-cache-path build/modules native/Dialer.swift native/Relay.swift tests/test_native.swift -o build/test-native
	./build/test-native

# Requires an active macOS GUI session. Uses only an injected local HTTP fixture.
test-portal:
	@mkdir -p build
	swiftc -swift-version 5 -target $$(uname -m)-apple-macosx14.0 -module-cache-path build/modules native/Portal.swift native/Relay.swift tests/test_portal.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker native/Info.plist -o build/test-portal
	./build/test-portal
	WIFI_FIX_TEST_DOMAIN=1 ./build/test-portal

.PHONY: cli test-cli
cli:
	zsh cli/build.sh

test-cli: cli
	zsh tests/test_cli.sh
