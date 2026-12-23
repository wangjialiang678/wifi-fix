#!/bin/zsh
set -eu

ROOT="${0:A:h:h}"
CLI_SOURCE="${1:-$ROOT/build/cli/wifi-fix}"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/wifi-fix-cli-test.XXXXXX")"
ARCHIVE_ROOT="${TMPDIR:-/tmp}/wifi-fix-cli-test-archive"

archive_test_data() {
  mkdir -p "$ARCHIVE_ROOT"
  mv "$TMP_ROOT" "$ARCHIVE_ROOT/$(date '+%Y%m%d-%H%M%S')-$$" 2>/dev/null || true
}
trap archive_test_data EXIT

fail() {
  print -u2 -- "FAIL: $*"
  exit 1
}

CLI_ASSERTIONS=0
assert_equal() {
  local expected="$1" actual="$2" label="$3"
  [[ "$actual" == "$expected" ]] || fail "$label: expected '$expected', got '$actual'"
  CLI_ASSERTIONS=$((CLI_ASSERTIONS + 1))
}

assert_equal "yes" "$(if [[ -x "$CLI_SOURCE" ]]; then print yes; else print no; fi)" "CLI executable exists"

# Copy the one-file executable into a fresh path containing spaces. This also
# catches build scripts that accidentally leave a helper beside the output.
COPY_DIR="$TMP_ROOT/empty cli directory"
mkdir -p "$COPY_DIR"
assert_equal "" "$(find "$COPY_DIR" -mindepth 1 -maxdepth 1 -print -quit)" "copy target starts empty"
CLI_COPY="$COPY_DIR/wifi-fix"
cp "$CLI_SOURCE" "$CLI_COPY"
assert_equal "yes" "$(if [[ -x "$CLI_COPY" ]]; then print yes; else print no; fi)" "copied CLI is executable"
assert_equal "1" "$(find "$COPY_DIR" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')" "copy target contains one file"

SOURCE_HELP="$("$ROOT/bin/wifi-fix" --help)"
SOURCE_VERSION="$("$ROOT/bin/wifi-fix" --version)"
CLI_HELP="$("$CLI_COPY" --help)"
CLI_VERSION="$("$CLI_COPY" --version)"
assert_equal "$SOURCE_HELP" "$CLI_HELP" "help output matches the source script"
assert_equal "$SOURCE_VERSION" "$CLI_VERSION" "version output matches the source script"

# Both information commands should work from a clean install-like directory
# without creating logs, state, or relying on neighboring files.
for mode in help version; do
  INFO_LOG_ROOT="$TMP_ROOT/$mode logs"
  INFO_STATE_DIR="$TMP_ROOT/$mode state"
  if WIFI_FIX_LOG_ROOT="$INFO_LOG_ROOT" WIFI_FIX_STATE_DIR="$INFO_STATE_DIR" \
    "$CLI_COPY" "--$mode" >/dev/null; then
    INFO_STATUS=0
  else
    INFO_STATUS=$?
  fi
  assert_equal "0" "$INFO_STATUS" "--$mode succeeds from the copied binary"
  assert_equal "no" "$(if [[ -e "$INFO_LOG_ROOT" ]]; then print yes; else print no; fi)" "--$mode does not create logs"
  assert_equal "no" "$(if [[ -e "$INFO_STATE_DIR" ]]; then print yes; else print no; fi)" "--$mode does not create state"
done

# Exercise normal PATH lookup and symlink invocation from the same spacey
# directory. The command must still be the copied executable.
PATH="$COPY_DIR:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH
rehash
assert_equal "$CLI_COPY" "$(whence -p wifi-fix)" "CLI resolves through PATH"
assert_equal "$SOURCE_HELP" "$(wifi-fix --help)" "PATH help output"
assert_equal "$SOURCE_VERSION" "$(wifi-fix --version)" "PATH version output"
CLI_LINK="$COPY_DIR/wifi-fix-link"
ln -s "$CLI_COPY" "$CLI_LINK"
assert_equal "$SOURCE_HELP" "$("$CLI_LINK" --help)" "symlink help output"
assert_equal "$SOURCE_VERSION" "$("$CLI_LINK" --version)" "symlink version output"

# A sidecar script that would leave a marker if loaded must have no effect on
# the native executable. The invalid argument path is intentionally stopped
# before any platform/network probing or system repair can start.
SIDECAR_MARKER="$TMP_ROOT/sidecar-was-loaded"
cat >"$COPY_DIR/wifi_snapshot.zsh" <<'EOF'
: >"$WIFI_FIX_TEST_SIDECAR_MARKER"
EOF
ERROR_LOG_ROOT="$TMP_ROOT/error logs"
ERROR_STATE_DIR="$TMP_ROOT/error state"
ERROR_RUN_ID="cli-error-test"
ERROR_EVENTS="$TMP_ROOT/error events.ndjson"
ERROR_STDERR="$TMP_ROOT/error stderr.txt"
if WIFI_FIX_LOG_ROOT="$ERROR_LOG_ROOT" WIFI_FIX_STATE_DIR="$ERROR_STATE_DIR" \
  WIFI_FIX_RUN_ID="$ERROR_RUN_ID" WIFI_FIX_TEST_SIDECAR_MARKER="$SIDECAR_MARKER" \
  "$CLI_COPY" --events-json --not-a-wifi-fix-option >"$ERROR_EVENTS" 2>"$ERROR_STDERR"; then
  ERROR_STATUS=0
else
  ERROR_STATUS=$?
fi
assert_equal "1" "$ERROR_STATUS" "invalid event-mode argument raw exit code"
assert_equal "no" "$(if [[ -e "$SIDECAR_MARKER" ]]; then print yes; else print no; fi)" "neighboring snapshot is ignored"

EVENT_VALIDATION="$(awk -v run_id="$ERROR_RUN_ID" '
  BEGIN { ok=1 }
  {
    if ($0 !~ /^\{"version":1,"run_id":"[A-Za-z0-9_-]+","code":"[a-z-]+","elapsed":[0-9]+(,.*)?\}$/) ok=0
    if (index($0, "\"run_id\":\"" run_id "\"") == 0) ok=0
    if ($0 ~ /"code":"error"/) {
      errors++
      if ($0 !~ /"elapsed":[0-9]+\}$/) ok=0
    }
    if ($0 ~ /"code":"finished"/) {
      finished++
      if ($0 !~ /"exit_code":1,"page":"none","access":"unconfirmed","restore":"none","proxy_verify":"none","result":"error"\}$/) ok=0
    }
  }
  END { if (ok && NR == 2 && errors == 1 && finished == 1) print "valid"; else print "invalid" }
' "$ERROR_EVENTS")"
assert_equal "valid" "$EVENT_VALIDATION" "event output has valid error and finished NDJSON records"
ERROR_RUN_LOG="$ERROR_LOG_ROOT/runs/$ERROR_RUN_ID.log"
assert_equal "yes" "$(if [[ -f "$ERROR_RUN_LOG" ]]; then print yes; else print no; fi)" "invalid argument creates a private log"
assert_equal "yes" "$(if grep -F "END run=$ERROR_RUN_ID exit_code=1 result=error" "$ERROR_RUN_LOG" >/dev/null; then print yes; else print no; fi)" "log records terminal error"
assert_equal "no" "$(if grep -E '(^| )((PROBE|OPEN|REPAIR|NETWORK|LOGIN)([ =]|$))' "$ERROR_RUN_LOG" >/dev/null; then print yes; else print no; fi)" "invalid argument does not reach network/login/repair"
assert_equal "" "$(find "$ERROR_STATE_DIR" -type f -print -quit)" "invalid argument writes no network state"

# The opt-in script dump must include the embedded snapshot reader and runtime
# entry point, proving these components travel with the single executable.
SCRIPT_DUMP="$TMP_ROOT/embedded-script.zsh"
"$CLI_COPY" --print-script >"$SCRIPT_DUMP"
assert_equal "yes" "$(if grep -F 'load_wifi_snapshot' "$SCRIPT_DUMP" >/dev/null; then print yes; else print no; fi)" "embedded script includes snapshot reader"
assert_equal "yes" "$(if grep -F 'main()' "$SCRIPT_DUMP" >/dev/null; then print yes; else print no; fi)" "embedded script includes CLI entry point"

print -- "PASS: wifi-fix CLI assertions=$CLI_ASSERTIONS"
