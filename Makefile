.PHONY: all check test test-transport check-darwin
all: check test

check:
	zsh -n bin/wifi-fix
	zsh -n install.sh
	zsh -n tests/test.sh
	python3 -IB -c 'from pathlib import Path; files = list(Path("bin").glob("*.py")) + list(Path("tests").glob("*.py")); [compile(p.read_bytes(), str(p), "exec") for p in files]; print("Syntax OK", len(files), "Python files")'

test:
	zsh tests/test.sh

test-transport:
	python3 -IB tests/test_transport.py -v

check-darwin:
	python3 -IB tests/check_darwin.py
