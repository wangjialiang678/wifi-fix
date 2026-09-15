#!/bin/zsh
set -eu

ROOT="${0:A:h:h}"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/wifi-fix-test.XXXXXX")"
ARCHIVE_ROOT="${TMPDIR:-/tmp}/wifi-fix-test-archive"

archive_test_data() {
  mkdir -p "$ARCHIVE_ROOT"
  mv "$TMP_ROOT" "$ARCHIVE_ROOT/$(date '+%Y%m%d-%H%M%S')-$$" 2>/dev/null || true
}
trap archive_test_data EXIT

fail() {
  print -u2 -- "FAIL: $*"
  exit 1
}

assert_equal() {
  local expected="$1" actual="$2" label="$3"
  [[ "$actual" == "$expected" ]] || fail "$label: expected '$expected', got '$actual'"
}

zsh -n "$ROOT/bin/wifi-fix"
zsh -n "$ROOT/install.sh"

export WIFI_FIX_NO_MAIN=1
export WIFI_FIX_LOG_ROOT="$TMP_ROOT/logs"
export WIFI_FIX_STATE_DIR="$TMP_ROOT/state"
source "$ROOT/bin/wifi-fix"

cat >"$TMP_ROOT/javascript.html" <<'EOF'
<script>self.location.href='http://portal.example/entrance?token=abc&room=42'</script>
EOF
cat >"$TMP_ROOT/javascript-concat.html" <<'EOF'
<script>location.replace("https://portal.example/jump.php?lang=" + currentLang + "&r=token123");</script>
EOF
cat >"$TMP_ROOT/wisp.xml" <<'EOF'
<WISPAccessGatewayParam><Redirect><NextURL>http://portal.example/login?token=abc&amp;step=1</NextURL></Redirect></WISPAccessGatewayParam>
EOF
cat >"$TMP_ROOT/meta.html" <<'EOF'
<meta http-equiv="refresh" content="0; url=http://portal.example/start?token=abc">
EOF
cat >"$TMP_ROOT/headers.txt" <<'EOF'
HTTP/1.1 200 OK
Refresh: 0; url="http://portal.example/header?token=abc"
EOF

assert_equal "javascript|http://portal.example/entrance?token=abc&room=42" "$(extract_body_portal "$TMP_ROOT/javascript.html")" "JavaScript redirect"
assert_equal "javascript-concat|https://portal.example/jump.php?lang=en-US&r=token123" "$(extract_body_portal "$TMP_ROOT/javascript-concat.html")" "concatenated JavaScript redirect"
assert_equal "wisp-nexturl|http://portal.example/login?token=abc&step=1" "$(extract_body_portal "$TMP_ROOT/wisp.xml")" "WISP NextURL"
assert_equal "meta-refresh|http://portal.example/start?token=abc" "$(extract_body_portal "$TMP_ROOT/meta.html")" "Meta refresh"
assert_equal "http-refresh|http://portal.example/header?token=abc" "$(extract_header_portal "$TMP_ROOT/headers.txt")" "HTTP Refresh"
assert_equal "http://portal.example/login?token=<redacted>&step=<redacted>" "$(redact_url 'http://portal.example/login?token=abc&step=1')" "URL redaction"

is_usable_portal_url "http://portal.example/login" || fail "portal URL should be accepted"
if is_usable_portal_url "http://captive.apple.com/hotspot-detect.html"; then
  fail "known connectivity URL should be rejected as a portal"
fi

proxy_conflict_log='Parameters using custom proxy configuration; required interface: en0; interface: lo0; proxy error'
captive_agent_log_has_proxy_conflict "$proxy_conflict_log" || fail "captive-agent proxy conflict should be detected"
if captive_agent_log_has_proxy_conflict 'direct request timed out'; then
  fail "ordinary timeout should not be classified as a captive-agent proxy conflict"
fi

AUTO_REPAIR_ALLOWED=1
DO_REPAIR=0
DO_OPEN=1
INTERNET_ALREADY_OPEN=0
PORTAL_URL=""
assert_equal "read-only-path-unresolved" "$(auto_repair_reason)" "unresolved default path should auto-repair"

PORTAL_URL="https://portal.example/login"
system_proxy_enabled() { return 0; }
custom_dns_configured() { return 1; }
assert_equal "portal-found-system-proxy-enabled" "$(auto_repair_reason)" "system proxy should auto-repair before opening portal"

system_proxy_enabled() { return 1; }
custom_dns_configured() { return 0; }
assert_equal "portal-found-custom-dns" "$(auto_repair_reason)" "custom DNS should auto-repair before opening portal"

custom_dns_configured() { return 1; }
if auto_repair_reason >/dev/null; then
  fail "clean portal path should not auto-repair"
fi

PORTAL_URL=""
AUTO_REPAIR_ALLOWED=0
if auto_repair_reason >/dev/null; then
  fail "--no-auto-repair state should prevent automatic repair"
fi
AUTO_REPAIR_ALLOWED=1

current_router() { print -- "192.0.2.1"; }
CUSTOM_URLS=("http://custom.example/check" "http://198.51.100.1/")
urls="$(probe_urls)"
[[ "$urls" == *"http://custom.example/check"* ]] || fail "first custom URL missing"
[[ "$urls" == *"http://198.51.100.1/"* ]] || fail "second custom URL missing"

command_output() { print -- '  SSID : <redacted>'; }
assert_equal "unavailable" "$(current_ssid)" "redacted SSID handling"

DO_OPEN=0
ensure_paths
launch_captive_assistant >/dev/null || fail "no-open captive assistant path should not fail"
assert_equal "0" "$CAPTIVE_ASSISTANT_LAUNCHED" "no-open captive assistant state"

AUTH_WAIT_SECONDS=0
REPAIR_PERFORMED=1
RESTORE_COMPLETED=0
INTERNET_ALREADY_OPEN=1
AUTO_RESTORE_ALLOWED=1
restore_network() { RESTORE_COMPLETED=1; }
wait_for_login_and_restore
assert_equal "1" "$RESTORE_COMPLETED" "successful repaired session should auto-restore"

RESTORE_COMPLETED=0
INTERNET_ALREADY_OPEN=0
OPEN_TARGET_LAUNCHED=1
CAPTIVE_ASSISTANT_LAUNCHED=0
AUTH_WAIT_SECONDS=0
direct_internet_open() { return 1; }
wait_for_login_and_restore
assert_equal "1" "$RESTORE_COMPLETED" "timed-out repaired session should auto-restore"

WIFI_FIX_INSTALL_DIR="$TMP_ROOT/install/bin" \
WIFI_FIX_DATA_DIR="$TMP_ROOT/install/data" \
  "$ROOT/install.sh" >/dev/null
cmp "$ROOT/bin/wifi-fix" "$TMP_ROOT/install/bin/wifi-fix" >/dev/null || fail "installed command differs from source"
[[ -x "$TMP_ROOT/install/bin/wifi-fix" ]] || fail "installed command is not executable"

assert_equal "wifi-fix $VERSION" "$(WIFI_FIX_NO_MAIN=0 "$ROOT/bin/wifi-fix" --version)" "version output"
version_log_root="$TMP_ROOT/version-only-logs"
WIFI_FIX_NO_MAIN=0 WIFI_FIX_LOG_ROOT="$version_log_root" "$ROOT/bin/wifi-fix" --version >/dev/null
[[ ! -e "$version_log_root" ]] || fail "version output should not create a run log"
print -- "PASS: wifi-fix tests"
