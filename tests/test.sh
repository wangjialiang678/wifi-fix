#!/bin/zsh
set -eu

ROOT="${0:A:h:h}"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/wifi-fix-test.XXXXXX")"
ARCHIVE_ROOT="${TMPDIR:-/tmp}/wifi-fix-test-archive"

archive_test_data() {
  mkdir -p "$ARCHIVE_ROOT"
  mv "$TMP_ROOT" "$ARCHIVE_ROOT/$(date '+%Y%m%d-%H%M%S')-$$" 2>/dev/null || true
}

TEST_CHILD_PIDS=()
cleanup_test_children() {
  local pid
  for pid in "${TEST_CHILD_PIDS[@]}"; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  TEST_CHILD_PIDS=()
}
trap 'cleanup_test_children; archive_test_data' EXIT

fail() {
  print -u2 -- "FAIL: $*"
  exit 1
}

TEST_ASSERTIONS=0

assert_equal() {
  local expected="$1" actual="$2" label="$3"
  [[ "$actual" == "$expected" ]] || fail "$label: expected '$expected', got '$actual'"
  TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
}

zsh -n "$ROOT/bin/wifi-fix"
zsh -n "$ROOT/install.sh"

export WIFI_FIX_NO_MAIN=1
export WIFI_FIX_LOG_ROOT="$TMP_ROOT/logs"
export WIFI_FIX_STATE_DIR="$TMP_ROOT/state"
source "$ROOT/bin/wifi-fix"
functions -c wait_for_network wait_for_network_for_event_tests
functions -c quick_detect quick_detect_for_event_tests
functions -c sudo_run sudo_run_for_failure_tests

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
assert_equal "http://portal.example/<redacted>?<redacted>" "$(redact_url 'http://portal.example/login?token=abc&step=1')" "URL path and query redaction"
assert_equal "https://portal.test/<redacted>?<redacted>" "$(redact_url 'https://portal.test/login?ticket=abc&=sensitive')" "empty-name query and path redaction"
assert_equal "https://portal.test/<redacted>#<redacted>" "$(redact_url 'https://portal.test/login#secret-fragment')" "fragment and path redaction"
assert_equal "https://portal.test/<redacted>?<redacted>#<redacted>" "$(redact_url 'https://portal.test/session-abc123?ticket=private#state-xyz')" "dynamic path, query, and fragment redaction"
assert_equal "https://portal.test/?<redacted>#<redacted>" "$(redact_url 'https://portal.test/?ticket=private#state-xyz')" "root path preservation"

is_usable_portal_url "http://portal.example/login" || fail "portal URL should be accepted"
if is_usable_portal_url "http://captive.apple.com/hotspot-detect.html"; then
  fail "known connectivity URL should be rejected as a portal"
fi
for connectivity_url in "https://1.1.1.1/" "https://1.0.0.1/" "https://8.8.8.8/" "https://8.8.4.4/" "http://198.18.2.76/"; do
  if is_usable_portal_url "$connectivity_url"; then
    fail "public connectivity IP or Fake-IP should be rejected as a portal: $connectivity_url"
  fi
done

proxy_conflict_log='Parameters using custom proxy configuration; required interface: en0; interface: lo0; proxy error'
captive_agent_log_has_proxy_conflict "$proxy_conflict_log" || fail "captive-agent proxy conflict should be detected"
if captive_agent_log_has_proxy_conflict 'direct request timed out'; then
  fail "ordinary timeout should not be classified as a captive-agent proxy conflict"
fi

# Exercise proxy read-back using fixtures only. sudo, the command runner, and
# the primary interface lookup are stubbed so these cases never touch network
# settings or query the real Mac's network state.
mkdir -p "$TMP_ROOT/logs/runs" "$TMP_ROOT/state"
: >"$RUN_LOG"
WIFI_DEVICE="en0"
primary_network_interface() { print -- "en0"; }
scutil() {
  if [[ "${1:-}" == "--proxy" ]]; then
    cat "$SCUTIL_PROXY_FIXTURE"
  else
    return 1
  fi
}
sudo() { return 0; }
sudo_run() { return 0; }

cat >"$TMP_ROOT/proxy-enabled.zsh" <<'EOF'
WIFI_SERVICE='Wi-Fi'
dns_auto=1
dns_servers=()
web_enabled=Yes
web_server=proxy.example
web_port=8080
secure_enabled=Yes
secure_server=proxy.example
secure_port=8080
socks_enabled=No
socks_server=
socks_port=
pac_enabled=No
pac_url=
discovery_enabled=Off
EOF
cat >"$TMP_ROOT/proxy-disabled.zsh" <<'EOF'
WIFI_SERVICE='Wi-Fi'
dns_auto=1
dns_servers=()
web_enabled=No
web_server=
web_port=
secure_enabled=No
secure_server=
secure_port=
socks_enabled=No
socks_server=
socks_port=
pac_enabled=No
pac_url=
discovery_enabled=Off
EOF

cat >"$TMP_ROOT/scutil-proxy-enabled.txt" <<'EOF'
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 8080
  HTTPProxy : proxy.example
  HTTPSEnable : 1
  HTTPSPort : 8080
  HTTPSProxy : proxy.example
  SOCKSEnable : 0
  SOCKSPort : 0
  SOCKSProxy :
  ProxyAutoConfigEnable : 0
  ProxyAutoDiscoveryEnable : 0
}
EOF
cat >"$TMP_ROOT/scutil-proxy-disabled.txt" <<'EOF'
<dictionary> {
  HTTPEnable : 0
  HTTPPort : 0
  HTTPProxy :
  HTTPSEnable : 0
  HTTPSPort : 0
  HTTPSProxy :
  SOCKSEnable : 0
  SOCKSPort : 0
  SOCKSProxy :
  ProxyAutoConfigEnable : 0
  ProxyAutoDiscoveryEnable : 0
}
EOF
cat >"$TMP_ROOT/scutil-proxy-scoped.txt" <<'EOF'
<dictionary> {
  HTTPEnable : 0
  HTTPPort : 0
  HTTPProxy :
  HTTPSEnable : 0
  HTTPSPort : 0
  HTTPSProxy :
  SOCKSEnable : 0
  SOCKSPort : 0
  SOCKSProxy :
  ProxyAutoConfigEnable : 0
  ProxyAutoDiscoveryEnable : 0
  __SCOPED__ : <dictionary> {
    en0 : <dictionary> {
      HTTPEnable : 1
      HTTPPort : 9999
      HTTPProxy : scoped-proxy.example
    }
  }
}
EOF

SCUTIL_PROXY_FIXTURE="$TMP_ROOT/scutil-proxy-enabled.txt"
LAST_STATE_FILE="$TMP_ROOT/proxy-enabled.zsh"
normal_restore_output="$(restore_network automatic)"
assert_equal "matched" "$(sed -n 's/.*PROXY_VERIFY status=\([a-z-]*\).*/\1/p' "$RUN_LOG" | tail -1)" "effective proxy read-back"

: >"$RUN_LOG"
SCUTIL_PROXY_FIXTURE="$TMP_ROOT/scutil-proxy-disabled.txt"
LAST_STATE_FILE="$TMP_ROOT/proxy-enabled.zsh"
mismatch_restore_output="$(restore_network automatic)"
[[ "$mismatch_restore_output" == *"原系统代理尚未生效。"* ]] || fail "unapplied proxy settings should produce a terminal warning"
grep -F "PROXY_VERIFY status=mismatch" "$RUN_LOG" >/dev/null || fail "unapplied proxy settings should be logged as a mismatch"
grep -F "USER_STATUS code=proxy-mismatch" "$RUN_LOG" >/dev/null || fail "unapplied proxy settings should expose a user status"

: >"$RUN_LOG"
SCUTIL_PROXY_FIXTURE="$TMP_ROOT/scutil-proxy-scoped.txt"
LAST_STATE_FILE="$TMP_ROOT/proxy-disabled.zsh"
scoped_restore_output="$(restore_network automatic)"
grep -F "PROXY_VERIFY status=matched" "$RUN_LOG" >/dev/null || fail "nested scoped proxy settings must not be mistaken for a global proxy mismatch"

# Proxy and DNS diagnoses are based on synthetic evidence only. In particular,
# an interface existing is not evidence that traffic uses it; the route probes
# below model a host with utun5 present while the sampled traffic stays on en0.
assert_equal "off" "$(proxy_mode_from_fields "")" "no effective system proxy"
assert_equal "off" "$(proxy_mode_from_fields $'HTTPEnable\t0\nHTTPSEnable\t0\nSOCKSEnable\t0\nProxyAutoConfigEnable\t0\nProxyAutoDiscoveryEnable\t0')" "all system proxy modes disabled"
assert_equal "manual" "$(proxy_mode_from_fields $'HTTPEnable\t1\nHTTPProxy\tproxy-secret.example\nHTTPPort\t8080\nHTTPSEnable\t0\nSOCKSEnable\t0')" "manual system proxy enabled"
assert_equal "auto" "$(proxy_mode_from_fields $'ProxyAutoConfigEnable\t1\nProxyAutoConfigURLString\thttp://secret.example/proxy.pac?token=private\nProxyAutoDiscoveryEnable\t0')" "automatic system proxy enabled"
assert_equal "manual+auto" "$(proxy_mode_from_fields $'HTTPEnable\t1\nProxyAutoConfigEnable\t1')" "manual and automatic system proxies enabled"
assert_equal "unknown" "$(proxy_mode_from_fields $'HTTPEnable\tYes')" "invalid system proxy enable value"

assert_equal "wifi" "$(proxy_route_mode en0 en0 en0 en0)" "routes remain on Wi-Fi while utun5 is present"
assert_equal "tunnel" "$(proxy_route_mode en0 en0 utun5 en0)" "sampled route uses utun tunnel"
assert_equal "other" "$(proxy_route_mode en0 en0 en1 en0)" "sampled route uses another interface"
assert_equal "unknown" "$(proxy_route_mode en0 "" "" "")" "missing route evidence"
assert_equal "unknown" "$(proxy_route_mode "" "" "" "")" "missing Wi-Fi device and route evidence"
utun_inventory_log="$TMP_ROOT/utun-inventory.log"
utun_inventory_route="$(
  WIFI_DEVICE=en0
  WIFI_SERVICE='Wi-Fi'
  RUN_LOG="$utun_inventory_log"
  VERBOSE=0
  : >"$RUN_LOG"
  command_output() {
    if [[ "${1:-}" == ifconfig ]]; then
      print -- 'utun5: flags=8051<UP,RUNNING>'
    fi
  }
  configured_dns() { print -- "There aren't any DNS Servers set"; }
  dhcp_option() { print -- 192.0.2.53; }
  effective_dns() { print -- 192.0.2.53; }
  proxy_summary() { print -- "$1=No:-:-"; }
  effective_proxy_fields() { print -r -- $'HTTPEnable\t0'; }
  current_ssid() { print -- '<redacted>'; }
  current_ipv4() { print -- 192.0.2.10; }
  current_router() { print -- 192.0.2.1; }
  route_interface() { print -- en0; }
  log_snapshot
  print -- "$DIAG_ROUTE"
)"
assert_equal "wifi" "$utun_inventory_route" "utun interface inventory does not override sampled Wi-Fi routes"
assert_equal "1" "$(grep -Fc 'TUN interfaces=utun5' "$utun_inventory_log" || true)" "diagnostic snapshot records utun inventory separately"

assert_equal "fake-ip" "$(bound_dns_evidence 'DNS host=portal.test server=192.0.2.53 answers=198.18.0.1 usable=none errors=none fake=198.18.0.1')" "bound DNS Fake-IP evidence"
assert_equal "unusable" "$(bound_dns_evidence 'DNS host=portal.test server=192.0.2.53 answers=0 usable=none errors=timeout')" "bound DNS without a usable answer"
assert_equal "usable" "$(bound_dns_evidence 'DNS host=portal.test server=192.0.2.53 answers=1 usable=203.0.113.8 errors=0')" "bound DNS usable answer"
assert_equal "unknown" "$(bound_dns_evidence 'DNS host=198.18.0.1 server=literal answers=1 usable=198.18.0.1 errors=0 fake=198.18.0.1')" "literal address probes are excluded from bound DNS evidence"
assert_equal "fake-ip" "$(bound_dns_evidence $'DNS host=private-host?token=dns-secret server=192.0.2.53 answers=0 usable=none errors=timeout\nDNS host=portal.test server=192.0.2.54 answers=1 usable=198.19.255.254 errors=0 fake=198.19.255.254')" "bound Fake-IP takes precedence over earlier DNS failure"
assert_equal "fake-ip" "$(bound_dns_evidence 'DNS host=portal.test server=192.0.2.53 answers=203.0.113.8 usable=203.0.113.8 errors=none fake=198.18.0.1')" "filtered Fake-IP remains visible alongside a usable fallback"
assert_equal "unknown" "$(bound_dns_evidence "")" "missing bound DNS evidence"

assert_equal "fake-ip" "$(unbound_dns_evidence $'198.18.0.1\n198.19.255.254')" "unbound DNS Fake-IP response"
assert_equal "response" "$(unbound_dns_evidence $'captive.apple.com.\n203.0.113.8')" "unbound DNS normal address response"
assert_equal "failed" "$(unbound_dns_evidence $'\n;; connection timed out; no servers could be reached')" "unbound DNS failure"

# Feed raw source fields containing synthetic secrets through the classifiers,
# then verify the concise terminal hint and shareable log only expose enums.
proxy_diag_log="$TMP_ROOT/proxy-diagnosis.log"
proxy_diag_terminal="$(
  RUN_LOG="$proxy_diag_log"
  DIAGNOSE_ONLY=1
  VERBOSE=0
  ACCESS_STATE=unconfirmed
  CAPTIVE_PROXY_CONFLICT=0
  DIAG_SYSTEM_PROXY="$(proxy_mode_from_fields $'HTTPEnable\t1\nHTTPProxy\tproxy-secret.example\nHTTPPort\t8080\nProxyAutoConfigURLString\thttp://pac.example/proxy.pac?token=pac-secret')"
  DIAG_ROUTE="$(proxy_route_mode en0 en0 utun5 en0)"
  DIAG_DNS_UNBOUND="$(unbound_dns_evidence '198.18.0.1')"
  DIAG_DNS_BOUND="$(bound_dns_evidence 'DNS host=private-host?token=dns-secret server=192.0.2.53 answers=198.18.0.1 usable=none errors=none fake=198.18.0.1')"
  : >"$RUN_LOG"
  log_proxy_diagnosis
)"
proxy_diag_contents="$(cat "$proxy_diag_log")"
assert_equal "1" "$([[ "$proxy_diag_terminal" == "代理环境｜"* ]] && print 1 || print 0)" "diagnosis terminal output is a concise Chinese hint"
assert_equal "0" "$(grep -Fc "PROXY_DIAG" <<<"$proxy_diag_terminal" || true)" "diagnosis details stay in the log"
assert_equal "1" "$(grep -Fc 'PROXY_DIAG system=manual route=tunnel dns_unbound=fake-ip dns_bound=fake-ip' "$proxy_diag_log" || true)" "diagnosis log records enum-only evidence"
assert_equal "1" "$([[ "$proxy_diag_terminal" == *"疑似 Fake-IP"* && "$proxy_diag_terminal" == *"Wi-Fi 通道"* ]] && print 1 || print 0)" "Fake-IP and Wi-Fi DNS are reported as evidence"
assert_equal "0" "$([[ "$proxy_diag_terminal" == *"认证失败"* ]] && print 1 || print 0)" "DNS evidence does not claim authentication failed"
proxy_diag_all="$proxy_diag_terminal $proxy_diag_contents"
assert_equal "0" "$([[ "$proxy_diag_all" == *"proxy-secret.example"* ]] && print 1 || print 0)" "proxy host is omitted from diagnosis output and log"
assert_equal "0" "$([[ "$proxy_diag_all" == *"pac-secret"* ]] && print 1 || print 0)" "PAC URL query is omitted from diagnosis output and log"
assert_equal "0" "$([[ "$proxy_diag_all" == *"dns-secret"* ]] && print 1 || print 0)" "DNS host query is omitted from diagnosis output and log"

current_router() { print -- "192.0.2.1"; }
CUSTOM_URLS=("http://custom.example/check" "http://198.51.100.1/")
urls="$(probe_urls)"
[[ "$urls" == *"http://custom.example/check"* ]] || fail "first custom URL missing"
[[ "$urls" == *"http://198.51.100.1/"* ]] || fail "second custom URL missing"

command_output() {
  if [[ "${1:-}" == ipconfig && "${2:-}" == getpacket ]]; then
    "$@" 2>/dev/null || true
  else
    print -- '  SSID : <redacted>'
  fi
}
assert_equal "unavailable" "$(current_ssid)" "redacted SSID handling"
status_message "test-status" "页面加载出错"
grep -F "USER_STATUS code=test-status message=页面加载出错" "$RUN_LOG" >/dev/null || fail "terminal message should be preserved in the log"

DO_OPEN=0
ensure_paths
launch_captive_assistant >/dev/null || fail "no-open captive assistant path should not fail"
assert_equal "0" "$CAPTIVE_ASSISTANT_LAUNCHED" "no-open captive assistant state"

AUTH_WAIT_SECONDS=0
REPAIR_PERFORMED=1
RESTORE_COMPLETED=0
INTERNET_ALREADY_OPEN=1
AUTO_RESTORE_ALLOWED=1
functions -c restore_network restore_network_for_proxy_restore_tests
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
cmp "$ROOT/bin/wifi_transport.py" "$TMP_ROOT/install/bin/wifi_transport.py" || fail "installed transport differs from source"

assert_equal "wifi-fix $VERSION" "$(WIFI_FIX_NO_MAIN=0 "$ROOT/bin/wifi-fix" --version)" "version output"
version_log_root="$TMP_ROOT/version-only-logs"
WIFI_FIX_NO_MAIN=0 WIFI_FIX_LOG_ROOT="$version_log_root" "$ROOT/bin/wifi-fix" --version >/dev/null
[[ ! -e "$version_log_root" ]] || fail "version output should not create a run log"
reset_main_state() {
  DO_OPEN=1 DO_REPAIR=0 DO_RESTORE=0 FORCE_DEEP=0 DRY_RUN=0 DIAGNOSE_ONLY=0
  ACCESS_STATE=unconfirmed
  AUTO_RESTORE_ALLOWED=1 AUTH_WAIT_SECONDS=0 VERBOSE=0
  PORTAL_URL="" PORTAL_SOURCE="" PORTAL_METHOD="" INTERNET_ALREADY_OPEN=0 FALLBACK_URL=""
  PROBE_COUNT=0 PROBE_RESPONSES=0 PROBE_DNS_FAILURES=0 PROBE_CONNECT_FAILURES=0 PROBE_TIMEOUTS=0
  CAPTIVE_PROXY_CONFLICT=0 CAPTIVE_ASSISTANT_LAUNCHED=0 OPEN_TARGET_LAUNCHED=0
  REPAIR_PERFORMED=0 REPAIR_PENDING=0 REPAIR_PRESERVE_PROXY=0 RESTORE_COMPLETED=0 AUTH_WAIT_INTERRUPTED=0
  ACTION_FAILURES=0 BROWSER_STATE=unconfirmed BROWSER_DETAIL="" DIAG_COLLECTED=0 TRANSPORT_PORT="" TRANSPORT_PID=""
  CUSTOM_URLS=()
}

functions -c restore_network_for_proxy_restore_tests restore_network

# 1.2.2: with a local proxy enabled, the default path must leave system
# networking untouched and open the portal through the isolated browser.
# These command/function stubs keep both the default and explicit-repair paths
# offline and prevent any real system setting from being changed.
TEST_PORTAL_URL="http://portal.example/login"
TEST_SYSTEM_OPEN_URLS=()
TEST_SUDO_RUN_ACTIONS=()
TEST_NETWORKSETUP_CALLS=()
TEST_IPCONFIG_CALLS=()
TEST_SCUTIL_CALLS=()
TEST_SUDO_CALLS=()
TEST_ISOLATION_BROWSER_AVAILABLE=1

check_platform() { :; }
detect_wifi() { WIFI_SERVICE="Wi-Fi"; WIFI_DEVICE="en0"; }
wait_for_network() { return 0; }
network_fingerprint() { print -- "test-network-fingerprint"; }
log_snapshot() {
  log "INFO" "TEST network-snapshot=mocked scenario=${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}"
  networksetup -getwebproxy "$WIFI_SERVICE" >/dev/null
  networksetup -getsecurewebproxy "$WIFI_SERVICE" >/dev/null
  networksetup -getsocksfirewallproxy "$WIFI_SERVICE" >/dev/null
  networksetup -getautoproxyurl "$WIFI_SERVICE" >/dev/null
  networksetup -getproxyautodiscovery "$WIFI_SERVICE" >/dev/null
  ifconfig >/dev/null
  if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == tun-fake-ip ]]; then
    [[ "$(dhcp_option domain_name_server)" == "198.18.0.1" ]] || fail "TUN fixture must expose a Fake-IP DNS resolver"
    [[ "$(ifconfig)" == *"utun4:"* ]] || fail "TUN fixture must expose an utun interface"
  elif [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == pac ]]; then
    [[ "$(networksetup -getautoproxyurl "$WIFI_SERVICE")" == *"Enabled: Yes"* ]] || fail "PAC fixture must expose an enabled system PAC"
  fi
}
find_isolation_browser() {
  [[ "$TEST_ISOLATION_BROWSER_AVAILABLE" -eq 1 ]] || return 1
  print -- "$TMP_ROOT/mock-chromium"
}
open() { TEST_SYSTEM_OPEN_URLS+=("$*"); return 0; }
sudo() {
  TEST_SUDO_CALLS+=("$*")
  if [[ "${TEST_FAIL_RESTORE_WRITES:-0}" == 1 && "${1:-}" == networksetup && "${2:-}" == -set* ]]; then
    return 1
  fi
  return 0
}
sudo_run() {
  if [[ "${TEST_USE_PRODUCTION_SUDO_RUN:-0}" == 1 ]]; then
    sudo_run_for_failure_tests "$@"
    return $?
  fi
  local description="$1"
  shift
  TEST_SUDO_RUN_ACTIONS+=("$description|$*")
  return 0
}
networksetup() {
  case "${1:-}" in
    -getwebproxy)
      if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == system-proxy-non-tun ]]; then
        print -- "Enabled: Yes"
      else
        print -- "Enabled: No"
      fi
      ;;
    -getsecurewebproxy)
      if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == system-proxy-non-tun ]]; then
        print -- "Enabled: Yes"
      else
        print -- "Enabled: No"
      fi
      ;;
    -getsocksfirewallproxy)
      if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == system-proxy-non-tun ]]; then
        print -- "Enabled: Yes"
      else
        print -- "Enabled: No"
      fi
      ;;
    -getautoproxyurl)
      if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == pac ]]; then
        print -- "Enabled: Yes\nURL: http://pac.fixture.example/proxy.pac"
      else
        print -- "Enabled: No\nURL: (null)"
      fi
      ;;
    -getproxyautodiscovery) print -- "Auto Proxy Discovery: Off" ;;
    -getdnsservers)
      if [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == tun-fake-ip ]]; then
        print -- "198.18.0.1"
      else
        print -- "192.0.2.53"
      fi
      ;;
    -set*) TEST_NETWORKSETUP_CALLS+=("$*") ;;
    *) TEST_NETWORKSETUP_CALLS+=("$*") ;;
  esac
  return 0
}
ipconfig() {
  TEST_IPCONFIG_CALLS+=("$*")
  if [[ "${1:-}" == getpacket && "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == tun-fake-ip ]]; then
    print -- "domain_name_server (ip_mult): {198.18.0.1}"
  fi
  return 0
}
ifconfig() {
  print -- "en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST>"
  [[ "${TEST_DEFAULT_SCENARIO:-system-proxy-non-tun}" == tun-fake-ip ]] && print -- "utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST>"
}
scutil() { TEST_SCUTIL_CALLS+=("${1:-}"); return 1; }

# Run the production transport lifecycle against a local mock child only.
cat >"$TMP_ROOT/mock-wifi-transport.py" <<'EOF'
import os
import sys

with open(os.environ["WIFI_TEST_TRANSPORT_PID_FILE"], "w", encoding="ascii") as handle:
    handle.write(str(os.getpid()))
if os.environ.get("WIFI_TEST_TRANSPORT_MODE") == "ready":
    print("READY 32145", flush=True)
for command in sys.stdin:
    if command.strip() == "STOP":
        break
EOF
(
  WIFI_TRANSPORT="$TMP_ROOT/mock-wifi-transport.py"
  WIFI_DEVICE="en0"
  export WIFI_TEST_TRANSPORT_MODE="ready"
  export WIFI_TEST_TRANSPORT_PID_FILE="$TMP_ROOT/transport-ready.pid"
  current_ipv4() { print -- "192.0.2.10"; }
  dhcp_option() { print -- "192.0.2.53"; }
  current_router() { print -- "192.0.2.1"; }
  start_transport || exit 1
  [[ "$TRANSPORT_PORT" == "32145" ]] || { stop_transport; exit 1; }
  test_transport_pid="$TRANSPORT_PID"
  stop_transport || exit 1
  if kill -0 "$test_transport_pid" 2>/dev/null; then exit 1; fi
  exit 0
) || fail "successful transport child should stop without a leftover process"

(
  WIFI_TRANSPORT="$TMP_ROOT/mock-wifi-transport.py"
  WIFI_DEVICE="en0"
  export WIFI_TEST_TRANSPORT_MODE="no-ready"
  export WIFI_TEST_TRANSPORT_PID_FILE="$TMP_ROOT/transport-timeout.pid"
  current_ipv4() { print -- "192.0.2.10"; }
  dhcp_option() { print -- "192.0.2.53"; }
  current_router() { print -- "192.0.2.1"; }
  transport_ready() {
    local attempt
    for attempt in {1..100}; do
      [[ -s "$WIFI_TEST_TRANSPORT_PID_FILE" ]] && return 1
      sleep 0.02
    done
    return 1
  }
  start_transport && exit 1
  [[ -s "$WIFI_TEST_TRANSPORT_PID_FILE" ]] || exit 1
  test_transport_pid="$(cat "$WIFI_TEST_TRANSPORT_PID_FILE")"
  if kill -0 "$test_transport_pid" 2>/dev/null; then exit 1; fi
  exit 0
) || fail "transport startup failure should clean up its child"

# A valid browser state without trailing details is still a successful command.
cat >"$TMP_ROOT/mock-navigation.py" <<'EOF'
import os
import sys
for command in sys.stdin:
    if command.strip() == "OPEN":
        next(sys.stdin)
        next(sys.stdin)
        print("started", flush=True)
        print(os.environ.get("MOCK_NAVIGATION_RESULT", "loaded"), flush=True)
        break
EOF
(
  TRANSPORT_PORT="32145"
  OPEN_TARGET_LAUNCHED=0
  BROWSER_STATE=none
  BROWSER_DETAIL=""
  coproc python3 -IBu "$TMP_ROOT/mock-navigation.py"
  navigation_pid=$!
  transport_command "/tmp/mock-browser" "http://portal.example/login" || exit 1
  [[ "$BROWSER_STATE" == loaded && -z "$BROWSER_DETAIL" ]] || exit 1
  wait "$navigation_pid" || exit 1
  exit 0
) || fail "browser state without details must return success"

(
  TRANSPORT_PORT="32145"
  OPEN_TARGET_LAUNCHED=0
  BROWSER_STATE=none
  BROWSER_DETAIL=""
  export MOCK_NAVIGATION_RESULT="failed reason=ERR_EMPTY_RESPONSE host=portal.test http=200"
  coproc python3 -IBu "$TMP_ROOT/mock-navigation.py"
  navigation_pid=$!
  transport_command "/tmp/mock-browser" "http://portal.example/login" || exit 1
  [[ "$BROWSER_STATE" == failed ]] || exit 1
  [[ "$BROWSER_DETAIL" == "reason=ERR_EMPTY_RESPONSE host=portal.test http=200" ]] || exit 1
  wait "$navigation_pid" || exit 1
  exit 0
) || fail "browser failure details must survive the zsh protocol"

cat >"$TMP_ROOT/mock-diag.py" <<'EOF'
import os
import sys
command = sys.stdin.readline().strip()
with open(os.environ["MOCK_DIAG_COMMAND"], "w", encoding="utf-8") as handle:
    handle.write(command)
print("DIRECT_FAIL host=actual.portal.test port=443 reason=connect-reset count=2", flush=True)
print("DNS host=actual.portal.test server=192.0.2.1 answers=198.18.1.1 usable=none errors=none fake=198.18.1.1", flush=True)
print("END", flush=True)
EOF
(
  TRANSPORT_PID="mock-diag"
  PORTAL_URL="http://portal.example/login"
  BROWSER_DETAIL="reason=ERR_EMPTY_RESPONSE host=actual.portal.test http=200"
  export MOCK_DIAG_COMMAND="$TMP_ROOT/diag-command.txt"
  : >"$RUN_LOG"
  coproc python3 -IBu "$TMP_ROOT/mock-diag.py"
  diag_pid=$!
  transport_diagnostics || exit 1
  wait "$diag_pid" || exit 1
  [[ "$(<"$MOCK_DIAG_COMMAND")" == "DIAG actual.portal.test" ]] || exit 1
  [[ "$(grep -c '^.*DIRECT_FAIL ' "$RUN_LOG")" -eq 1 ]] || exit 1
  grep -F "DNS host=actual.portal.test" "$RUN_LOG" >/dev/null || exit 1
  exit 0
) || fail "DIAG should use the actual document host and finish at END"

TEST_TRANSPORT_START_MODE="ready"
TEST_TRANSPORT_START_CALLS=0
TEST_TRANSPORT_STOP_CALLS=0
TEST_TRANSPORT_COMMANDS=()
TEST_WAIT_FOR_ACCESS_CALLS=0
TEST_BROWSER_STATE="loaded"
TEST_QUICK_DETECT_MODE="portal"

start_transport() {
  TEST_TRANSPORT_START_CALLS=$((TEST_TRANSPORT_START_CALLS + 1))
  case "$TEST_TRANSPORT_START_MODE" in
    ready)
      TRANSPORT_PORT="32145"
      TRANSPORT_PID="mock-transport"
      return 0
      ;;
    timeout|unsafe)
      TRANSPORT_PORT=""
      TRANSPORT_PID=""
      stop_transport
      return 1
      ;;
    *) return 1 ;;
  esac
}
stop_transport() {
  TEST_TRANSPORT_STOP_CALLS=$((TEST_TRANSPORT_STOP_CALLS + 1))
  TRANSPORT_PORT=""
  TRANSPORT_PID=""
  return 0
}
transport_command() {
  local browser="$1" url="$2"
  [[ "$browser" == /* ]] || return 2
  [[ "$TRANSPORT_PORT" == <-> ]] || return 2
  (( TRANSPORT_PORT >= 1024 && TRANSPORT_PORT <= 65535 )) || return 2
  TEST_TRANSPORT_COMMANDS+=("$browser|$url")
  OPEN_TARGET_LAUNCHED=1
  BROWSER_STATE="$TEST_BROWSER_STATE"
  status_message "window-started" "fixture window status"
  return 0
}
wait_for_access() {
  TEST_WAIT_FOR_ACCESS_CALLS=$((TEST_WAIT_FOR_ACCESS_CALLS + 1))
  ACCESS_STATE="$TEST_ACCESS_STATE"
  return 0
}
deep_diagnostics() {
  TEST_DEEP_DIAGNOSTIC_CALLS=$((TEST_DEEP_DIAGNOSTIC_CALLS + 1))
  return 0
}
TEST_DEEP_DIAGNOSTIC_CALLS=0

# The production detector retries only the bounded core set after an empty round.
(
  functions -c quick_detect quick_detect_retry_test
  TEST_PROBE_CALLS=0
  PORTAL_URL=""
  INTERNET_ALREADY_OPEN=0
  probe_urls() { probe_retry_urls; }
  probe_retry_urls() {
    print -- "http://8.8.8.8/"
    print -- "http://1.1.1.1/"
    print -- "http://captive.apple.com/hotspot-detect.html"
    print -- "http://neverssl.com/"
  }
  probe_one() {
    TEST_PROBE_CALLS=$((TEST_PROBE_CALLS + 1))
    if [[ "$TEST_PROBE_CALLS" -eq 6 ]]; then
      PORTAL_URL="http://portal.example/retry-success"
      return 0
    fi
    return 1
  }
  sleep() { :; }
  quick_detect_retry_test
  [[ "$TEST_PROBE_CALLS" -eq 6 && "$PORTAL_URL" == "http://portal.example/retry-success" ]] || exit 1
  grep -F "PHASE retry-detection attempt=2" "$RUN_LOG" >/dev/null || exit 1
  exit 0
) || fail "second-round probe should stop at the first recovered portal"

quick_detect() {
  if [[ "$TEST_QUICK_DETECT_MODE" == "unavailable" ]]; then
    PORTAL_URL=""
    PORTAL_SOURCE=""
    PORTAL_METHOD=""
    INTERNET_ALREADY_OPEN=0
    FALLBACK_URL=""
    probe_one "http://198.51.100.25/check?token=must-not-leak" || true
    return 0
  fi
  PORTAL_URL="$TEST_PORTAL_URL"
  PORTAL_SOURCE="http://captive.apple.com/hotspot-detect.html"
  PORTAL_METHOD="fixture-portal"
  INTERNET_ALREADY_OPEN=0
  FALLBACK_URL=""
  PROBE_COUNT=1
}

# curl is a fixture writer. It records argv and never contacts a network.
TEST_CURL_ARGS_FILE="$TMP_ROOT/curl-args.txt"
TEST_CURL_MODE="domain-302"
curl() {
  local body_file="" headers_file="" target arg
  local -a args
  args=("$@")
  target="${args[-1]}"
  print -- "__CALL__" >>"$TEST_CURL_ARGS_FILE"
  print -rl -- "$@" >>"$TEST_CURL_ARGS_FILE"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -o) body_file="$2"; shift 2 ;;
      -D) headers_file="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  if [[ "$TEST_CURL_MODE" == "connect-fail" ]]; then
    print -r -- "curl: (7) Failed to connect" >&2
    return 7
  fi
  if [[ "$TEST_CURL_MODE" == "domain-302" ]]; then
    print -r -- "<html>redirect response</html>" >"$body_file"
    print -r -- "HTTP/1.1 302 Found
Location: http://portal.example/from-302?ticket=secret-302
" >"$headers_file"
    print -- "302|0.001|0.002|0.003|29|http://portal.example/from-302?ticket=secret-302"
    return 0
  fi
  if [[ "$TEST_CURL_MODE" == "pipe-302" ]]; then
    print -r -- "<html>redirect response</html>" >"$body_file"
    print -r -- "HTTP/1.1 302 Found" >"$headers_file"
    print -- "302|0.001|0.002|0.003|29|http://portal.example/from-302?ticket=a|b|c|123456"
    return 0
  fi
  if [[ "$TEST_CURL_MODE" == "public-ip-301" ]]; then
    print -r -- "HTTP/1.1 301 Moved Permanently" >"$headers_file"
    print -r -- "<html>https upgrade</html>" >"$body_file"
    print -- "301|0.001|0.002|0.003|24|https://1.1.1.1/"
    return 0
  fi
  if [[ "$TEST_CURL_MODE" == "ip-meta" ]]; then
    print -r -- '<meta http-equiv="refresh" content="0; url=http://portal.example/from-ip?ticket=secret-ip">' >"$body_file"
    print -r -- "HTTP/1.1 200 OK" >"$headers_file"
    print -- "200|0.001|0.002|0.003|93|"
    return 0
  fi
  print -r -- "unexpected curl fixture target: $target" >&2
  return 99
}

# A hostname 302 and an IP response both use the local SOCKS transport.
EVIDENCE_DIR="$TMP_ROOT/probe-evidence"
mkdir -m 700 -p "$EVIDENCE_DIR"
WIFI_DEVICE="en0"
TRANSPORT_PORT="32145"
: >"$RUN_LOG"
: >"$TEST_CURL_ARGS_FILE"
PROBE_COUNT=0
PROBE_RESPONSES=0
PROBE_DNS_FAILURES=0
PROBE_CONNECT_FAILURES=0
PROBE_TIMEOUTS=0
PORTAL_URL=""
INTERNET_ALREADY_OPEN=0
if ! probe_one "http://captive-probe.example/check?ticket=raw-domain"; then
  fail "domain 302 probe should succeed through transport fixture"
fi
assert_equal "http://portal.example/from-302?ticket=secret-302" "$PORTAL_URL" "domain 302 detection"
expected_proxy="socks5h://127.0.0.1:$TRANSPORT_PORT"
awk -v expected="$expected_proxy" '
  $0 == "-q" { quiet=NR }
  $0 == "--proxy" && getline && $0 == expected { proxy=NR }
  $0 == "--noproxy" && getline && $0 == "" { no_proxy=NR }
  END { exit !(quiet && proxy > quiet && no_proxy > proxy) }
' "$TEST_CURL_ARGS_FILE" || fail "probe curl must use -q, the loopback SOCKS proxy, and empty --noproxy"
grep -Fxq -- "$expected_proxy" "$TEST_CURL_ARGS_FILE" || fail "probe curl should use the socks5h transport proxy"
if grep -F "raw-domain" "$RUN_LOG" >/dev/null || grep -F "secret-302" "$RUN_LOG" >/dev/null; then
  fail "query values must not enter the shareable log"
fi

# Redirect URLs may contain '|'; fixed fields must not shift or leak query data.
: >"$TEST_CURL_ARGS_FILE"
TEST_CURL_MODE="pipe-302"
PORTAL_URL=""
probe_one "http://captive-probe.example/pipe" || true
assert_equal "http://portal.example/from-302?ticket=a|b|c|123456" "$PORTAL_URL" "pipe-containing redirect URL"
if grep -F "123456" "$RUN_LOG" >/dev/null; then
  fail "pipe-containing query must not enter the shareable log"
fi

: >"$TEST_CURL_ARGS_FILE"
TEST_CURL_MODE="ip-meta"
PORTAL_URL=""
if ! probe_one "http://198.51.100.9/check?ticket=raw-ip"; then
  fail "IP body redirect probe should succeed through transport fixture"
fi
assert_equal "http://portal.example/from-ip?ticket=secret-ip" "$PORTAL_URL" "IP body redirect detection"
if grep -F "raw-ip" "$RUN_LOG" >/dev/null || grep -F "secret-ip" "$RUN_LOG" >/dev/null; then
  fail "IP response query values must not enter the shareable log"
fi

# An ordinary public-IP HTTPS upgrade is not a captive portal redirect.
: >"$TEST_CURL_ARGS_FILE"
TEST_CURL_MODE="public-ip-301"
PORTAL_URL=""
probe_one "http://1.1.1.1/" || true
assert_equal "" "$PORTAL_URL" "public IP HTTPS upgrade must not become a portal"

: >"$TEST_CURL_ARGS_FILE"
TEST_CURL_MODE="connect-fail"
PORTAL_URL=""
INTERNET_ALREADY_OPEN=0
if probe_one "http://captive-probe.example/fail?ticket=raw-failure"; then
  fail "connection failure must not count as a successful probe"
fi
assert_equal "" "$PORTAL_URL" "failed connection should not set a portal"
assert_equal "0" "$INTERNET_ALREADY_OPEN" "failed connection should not report internet access"

# Curl must ignore all caller-provided proxy environment variables. Keep the
# values deliberately sensitive so the fixture also checks that they never
# enter the shareable log.
export HTTP_PROXY="http://proxy-user:proxy-pass@198.51.100.21:8080"
export HTTPS_PROXY="https://proxy-user:proxy-pass@198.51.100.22:8443"
export ALL_PROXY="socks5://proxy-user:proxy-pass@198.51.100.23:1080"
export SOCKS_PROXY="socks5://proxy-user:proxy-pass@198.51.100.24:1080"
export http_proxy="http://lower-user:lower-pass@198.51.100.25:8080"
export https_proxy="https://lower-user:lower-pass@198.51.100.26:8443"
export all_proxy="socks5://lower-user:lower-pass@198.51.100.27:1080"
export socks_proxy="socks5://lower-user:lower-pass@198.51.100.28:1080"
: >"$TEST_CURL_ARGS_FILE"
TEST_CURL_MODE="domain-302"
PORTAL_URL=""
if ! probe_one "http://captive-probe.example/environment"; then
  fail "proxy environment variables must not block the fixture probe"
fi
awk -v expected="$expected_proxy" '
  $0 == "--proxy" && getline && $0 == expected { proxy=1 }
  $0 == "--noproxy" && getline && $0 == "" { no_proxy=1 }
  END { exit !(proxy && no_proxy) }
' "$TEST_CURL_ARGS_FILE" || fail "environment proxies must be bypassed in favor of the per-run Wi-Fi transport"
for proxy_secret in "proxy-user" "proxy-pass" "lower-user" "lower-pass" "198.51.100.21" "198.51.100.28"; do
  if grep -F "$proxy_secret" "$RUN_LOG" >/dev/null; then
    fail "proxy environment values must not enter the shareable log"
  fi
done
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY SOCKS_PROXY http_proxy https_proxy all_proxy socks_proxy

# A missing/unsafe transport disables probing instead of falling back to curl.
: >"$TEST_CURL_ARGS_FILE"
TRANSPORT_PORT=""
if probe_one "http://198.51.100.10/check?ticket=raw-disabled"; then
  fail "probe should reject an unavailable transport"
fi
assert_equal "0" "$(awk '/^__CALL__$/ {n++} END {print n+0}' "$TEST_CURL_ARGS_FILE")" "disabled transport must not issue bare curl"

cat >"$TMP_ROOT/preserve-proxy-snapshot.zsh" <<'EOF'
WIFI_SERVICE='Wi-Fi'
snapshot_device='en0'
snapshot_preserves_proxy=1
dns_auto=1
dns_servers=()
web_enabled=Yes
web_server=proxy.example
web_port=8080
secure_enabled=Yes
secure_server=proxy.example
secure_port=8080
socks_enabled=No
socks_server=
socks_port=
pac_enabled=No
pac_url=
discovery_enabled=Off
EOF

assert_proxy_restore_skipped() {
  local action description
  for action in "${TEST_SUDO_RUN_ACTIONS[@]}"; do
    description="${action%%|*}"
    case "$description" in
      restore-web-*|restore-secure-*|restore-socks-*|restore-pac-*)
        fail "proxy-preserving snapshot should skip proxy restoration: $action"
        ;;
    esac
  done
}

# Both automatic and CLI manual restore must honor the new proxy-preserving
# snapshot marker, while a legacy snapshot without the marker still restores
# its saved proxy values.
WIFI_SERVICE="Wi-Fi"
WIFI_DEVICE="en0"
DRY_RUN=1
LAST_STATE_FILE="$TMP_ROOT/preserve-proxy-snapshot.zsh"
TEST_SUDO_RUN_ACTIONS=()
restore_network automatic
assert_proxy_restore_skipped
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"restore-dns-automatic|"* ]] || fail "proxy-preserving automatic restore should still restore DNS"

STATE_DIR="$TMP_ROOT/state/manual-preserved"
mkdir -p "$STATE_DIR"
cp "$TMP_ROOT/preserve-proxy-snapshot.zsh" "$STATE_DIR/preserved.zsh"
TEST_SUDO_RUN_ACTIONS=()
reset_main_state
main --restore --dry-run >/dev/null
assert_proxy_restore_skipped
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"restore-dns-automatic|"* ]] || fail "proxy-preserving manual restore should still restore DNS"

STATE_DIR="$TMP_ROOT/state/manual-legacy"
mkdir -p "$STATE_DIR"
cp "$TMP_ROOT/proxy-enabled.zsh" "$STATE_DIR/legacy.zsh"
TEST_SUDO_RUN_ACTIONS=()
reset_main_state
main --restore --dry-run >/dev/null
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"restore-web-state|networksetup -setwebproxystate Wi-Fi on"* ]] || fail "legacy snapshot should continue restoring its proxy state"

# Explicit repair with an isolated browser must preserve system proxy toggles
# while retaining the DNS and DHCP repair actions.
TEST_SUDO_RUN_ACTIONS=()
TEST_ISOLATION_BROWSER_AVAILABLE=1
REPAIR_PRESERVE_PROXY=0
DRY_RUN=0
DO_OPEN=1
DO_REPAIR=0
DO_RESTORE=0
FORCE_DEEP=0
REPAIR_PERFORMED=0
AUTO_RESTORE_ALLOWED=1
reset_main_state
main --repair --dry-run --no-auto-restore >/dev/null
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"reset-dns-automatic|networksetup -setdnsservers Wi-Fi Empty"* ]] || fail "explicit repair should still include DNS repair"
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"renew-dhcp|scutil --renew en0"* ]] || fail "explicit repair should still renew the Wi-Fi service"
for action in "${TEST_SUDO_RUN_ACTIONS[@]}"; do
  description="${action%%|*}"
  case "$description" in
    disable-http-proxy|disable-https-proxy|disable-socks-proxy|disable-pac|disable-proxy-autodiscovery)
      fail "repair with an isolated browser must preserve system proxy settings: $action"
      ;;
  esac
done
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" != *"restart-captive-agent|"* ]] || fail "repair with an isolated browser must not restart captive-agent"

# Explicit repair remains available when no isolated browser is installed.
TEST_SUDO_RUN_ACTIONS=()
TEST_ISOLATION_BROWSER_AVAILABLE=0
REPAIR_PRESERVE_PROXY=0
DO_OPEN=1
REPAIR_PERFORMED=0
reset_main_state
main --repair --dry-run --no-auto-restore --no-open >/dev/null
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"disable-http-proxy|networksetup -setwebproxystate Wi-Fi off"* ]] || fail "repair without an isolated browser should retain the proxy fallback"
[[ "${TEST_SUDO_RUN_ACTIONS[*]}" == *"restart-captive-agent|launchctl kickstart -k system/com.apple.captiveagent"* ]] || fail "repair without an isolated browser should retain captive-agent restart"

# A fresh default run must use one isolated transport command without
# changing system networking settings.
assert_equal "Enabled: Yes" "$(networksetup -getwebproxy Wi-Fi)" "mocked starting proxy state"
assert_equal "192.0.2.53" "$(networksetup -getdnsservers Wi-Fi)" "mocked starting DNS state"
TEST_SYSTEM_OPEN_URLS=()
TEST_SUDO_RUN_ACTIONS=()
TEST_NETWORKSETUP_CALLS=()
TEST_IPCONFIG_CALLS=()
TEST_SCUTIL_CALLS=()
TEST_SUDO_CALLS=()
TEST_TRANSPORT_COMMANDS=()
TEST_TRANSPORT_START_CALLS=0
TEST_TRANSPORT_STOP_CALLS=0
TEST_WAIT_FOR_ACCESS_CALLS=0
TEST_REPAIR_CALLS=0
TEST_ISOLATION_BROWSER_AVAILABLE=1
TEST_TRANSPORT_START_MODE="ready"
TEST_BROWSER_STATE="loaded"
TEST_ACCESS_STATE="verified"
TEST_QUICK_DETECT_MODE="portal"
repair_network() { TEST_REPAIR_CALLS=$((TEST_REPAIR_CALLS + 1)); }
reset_main_state
if main >"$TMP_ROOT/main-loaded.stdout"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "0" "$MAIN_STATUS" "verified access exit status"
assert_equal "0" "$TEST_REPAIR_CALLS" "default auth must not invoke repair"
assert_equal "0" "${#TEST_SUDO_RUN_ACTIONS[@]}" "default auth must not issue privileged network writes"
assert_equal "1" "$OPEN_TARGET_LAUNCHED" "default auth should launch the isolated portal"
assert_equal "loaded" "$BROWSER_STATE" "loaded browser state"
assert_equal "1" "${#TEST_TRANSPORT_COMMANDS[@]}" "one isolated browser command per run"
assert_equal "$TMP_ROOT/mock-chromium|$TEST_PORTAL_URL" "${TEST_TRANSPORT_COMMANDS[1]}" "browser command arguments"
assert_equal "1" "$TEST_WAIT_FOR_ACCESS_CALLS" "access wait after browser command"
assert_equal "0" "${#TEST_SYSTEM_OPEN_URLS[@]}" "portal should not open in the system browser"
assert_equal "1" "$TEST_TRANSPORT_STOP_CALLS" "owner must close its transport exactly once"
for command_call in "${TEST_NETWORKSETUP_CALLS[@]}"; do
  [[ "$command_call" != *"-set"* ]] || fail "default auth must not change networksetup state: $command_call"
done
for command_call in "${TEST_IPCONFIG_CALLS[@]}"; do
  [[ "$command_call" != set\ * && "$command_call" != removeServiceWithId\ * ]] || fail "default auth must not change DHCP state: $command_call"
done
for command_call in "${TEST_SCUTIL_CALLS[@]}"; do
  [[ "$command_call" != --renew* ]] || fail "default auth must not renew DHCP state: $command_call"
done
assert_equal "0" "${#TEST_SUDO_CALLS[@]}" "default auth must not request administrator access"

# System proxies on a physical interface, TUN Fake-IP DNS, and PAC settings
# must all remain read-only in the default flow. Each case uses only network
# command fixtures; the production repair function is a spy here.
for TEST_DEFAULT_SCENARIO in system-proxy-non-tun tun-fake-ip pac; do
  TEST_TRANSPORT_COMMANDS=()
  TEST_TRANSPORT_START_CALLS=0
  TEST_TRANSPORT_STOP_CALLS=0
  TEST_WAIT_FOR_ACCESS_CALLS=0
  TEST_REPAIR_CALLS=0
  TEST_SUDO_RUN_ACTIONS=()
  TEST_NETWORKSETUP_CALLS=()
  TEST_IPCONFIG_CALLS=()
  TEST_SCUTIL_CALLS=()
  TEST_SUDO_CALLS=()
  TEST_SYSTEM_OPEN_URLS=()
  TEST_TRANSPORT_START_MODE="ready"
  TEST_BROWSER_STATE="loaded"
  TEST_ACCESS_STATE="verified"
  TEST_QUICK_DETECT_MODE="portal"
  reset_main_state
  if main >"$TMP_ROOT/main-default-$TEST_DEFAULT_SCENARIO.stdout"; then
    MAIN_STATUS=0
  else
    MAIN_STATUS=$?
  fi
  assert_equal "0" "$MAIN_STATUS" "default $TEST_DEFAULT_SCENARIO exit status"
  assert_equal "0" "$TEST_REPAIR_CALLS" "default $TEST_DEFAULT_SCENARIO must not repair"
  assert_equal "0" "${#TEST_SUDO_RUN_ACTIONS[@]}" "default $TEST_DEFAULT_SCENARIO must not issue privileged writes"
  assert_equal "1" "${#TEST_TRANSPORT_COMMANDS[@]}" "default $TEST_DEFAULT_SCENARIO keeps one isolated page"
  assert_equal "0" "${#TEST_SYSTEM_OPEN_URLS[@]}" "default $TEST_DEFAULT_SCENARIO does not use system browser"
  for command_call in "${TEST_NETWORKSETUP_CALLS[@]}"; do
    [[ "$command_call" != -set* ]] || fail "default $TEST_DEFAULT_SCENARIO changed networksetup: $command_call"
  done
  for command_call in "${TEST_IPCONFIG_CALLS[@]}"; do
    [[ "$command_call" != set\ * && "$command_call" != removeServiceWithId\ * ]] || fail "default $TEST_DEFAULT_SCENARIO changed DHCP: $command_call"
  done
  for command_call in "${TEST_SCUTIL_CALLS[@]}"; do
    [[ "$command_call" != --renew* ]] || fail "default $TEST_DEFAULT_SCENARIO renewed DHCP: $command_call"
  done
done

# When a portal candidate is returned but the same Wi-Fi can reach the
# direct-internet probes, do not open the candidate. Exercise both ordinary
# and diagnose runs with this success stub in a child shell; the global
# direct_internet_open failure stub above remains unchanged for other tests.
for DIRECT_CHECK_MODE in normal diagnose; do
  DIRECT_CHECK_RESULT_FILE="$TMP_ROOT/direct-check-$DIRECT_CHECK_MODE.result"
  (
    TEST_DIRECT_INTERNET_CALLS=0
    direct_internet_open() {
      TEST_DIRECT_INTERNET_CALLS=$((TEST_DIRECT_INTERNET_CALLS + 1))
      return 0
    }
    quick_detect() {
      PORTAL_URL="$TEST_PORTAL_URL"
      PORTAL_SOURCE="http://captive-probe.example/check"
      PORTAL_METHOD="fixture-302"
      FALLBACK_URL=""
      INTERNET_ALREADY_OPEN=0
    }
    TEST_ISOLATION_BROWSER_AVAILABLE=1
    TEST_TRANSPORT_START_MODE="ready"
    TEST_TRANSPORT_COMMANDS=()
    TEST_SYSTEM_OPEN_URLS=()
    TEST_TRANSPORT_STOP_CALLS=0
    reset_main_state
    if [[ "$DIRECT_CHECK_MODE" == diagnose ]]; then
      if main --diagnose >"$TMP_ROOT/direct-check-$DIRECT_CHECK_MODE.stdout"; then
        DIRECT_MAIN_STATUS=0
      else
        DIRECT_MAIN_STATUS=$?
      fi
    else
      if main >"$TMP_ROOT/direct-check-$DIRECT_CHECK_MODE.stdout"; then
        DIRECT_MAIN_STATUS=0
      else
        DIRECT_MAIN_STATUS=$?
      fi
    fi
    DIRECT_PORTAL_STATE=cleared
    [[ -z "$PORTAL_URL" && -z "$FALLBACK_URL" ]] || DIRECT_PORTAL_STATE=present
    print -r -- "$DIRECT_MAIN_STATUS|$TEST_DIRECT_INTERNET_CALLS|${#TEST_TRANSPORT_COMMANDS[@]}|${#TEST_SYSTEM_OPEN_URLS[@]}|$INTERNET_ALREADY_OPEN|$ACCESS_STATE|$DIRECT_PORTAL_STATE" >"$DIRECT_CHECK_RESULT_FILE"
  ) || fail "$DIRECT_CHECK_MODE direct-internet confirmation mock failed"
  DIRECT_CHECK_RESULT="$(<"$DIRECT_CHECK_RESULT_FILE")"
  DIRECT_CHECK_FIELDS=("${(@s:|:)DIRECT_CHECK_RESULT}")
  assert_equal "0" "${DIRECT_CHECK_FIELDS[1]}" "$DIRECT_CHECK_MODE verified direct internet exit status"
  assert_equal "1" "${DIRECT_CHECK_FIELDS[2]}" "$DIRECT_CHECK_MODE direct internet probe count"
  assert_equal "0" "${DIRECT_CHECK_FIELDS[3]}" "$DIRECT_CHECK_MODE must not open a portal page"
  assert_equal "0" "${DIRECT_CHECK_FIELDS[4]}" "$DIRECT_CHECK_MODE must not open a system browser"
  assert_equal "1" "${DIRECT_CHECK_FIELDS[5]}" "$DIRECT_CHECK_MODE direct internet state"
  assert_equal "verified" "${DIRECT_CHECK_FIELDS[6]}" "$DIRECT_CHECK_MODE access state"
  assert_equal "cleared" "${DIRECT_CHECK_FIELDS[7]}" "$DIRECT_CHECK_MODE portal candidate state"
done

# Diagnose must not open a browser or change system networking.
TEST_TRANSPORT_COMMANDS=()
TEST_TRANSPORT_START_CALLS=0
TEST_TRANSPORT_STOP_CALLS=0
TEST_WAIT_FOR_ACCESS_CALLS=0
TEST_SUDO_RUN_ACTIONS=()
TEST_NETWORKSETUP_CALLS=()
TEST_IPCONFIG_CALLS=()
TEST_SCUTIL_CALLS=()
TEST_SUDO_CALLS=()
TEST_BROWSER_STATE="loaded"
reset_main_state
if main --diagnose >"$TMP_ROOT/main-diagnose.stdout"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "0" "$MAIN_STATUS" "diagnose exit status"
assert_equal "0" "$OPEN_TARGET_LAUNCHED" "diagnose must not launch a browser"
assert_equal "0" "${#TEST_TRANSPORT_COMMANDS[@]}" "diagnose must not run transport command"
assert_equal "0" "${#TEST_SUDO_RUN_ACTIONS[@]}" "diagnose must not issue privileged writes"
assert_equal "0" "${#TEST_SUDO_CALLS[@]}" "diagnose must not request administrator access"
for command_call in "${TEST_NETWORKSETUP_CALLS[@]}"; do
  [[ "$command_call" != *"-set"* ]] || fail "diagnose must not change networksetup state: $command_call"
done
for command_call in "${TEST_IPCONFIG_CALLS[@]}"; do
  [[ "$command_call" != set\ * && "$command_call" != removeServiceWithId\ * ]] || fail "diagnose must not change DHCP state: $command_call"
done
for command_call in "${TEST_SCUTIL_CALLS[@]}"; do
  [[ "$command_call" != --renew* ]] || fail "diagnose must not renew DHCP state: $command_call"
done

# Startup timeout and unsafe-port states must leave probes disabled, with no
# fallback to a direct curl call.
for failed_start_mode in timeout unsafe; do
  TEST_TRANSPORT_START_MODE="$failed_start_mode"
  TEST_TRANSPORT_START_CALLS=0
  TEST_TRANSPORT_STOP_CALLS=0
  TEST_TRANSPORT_COMMANDS=()
  TEST_CURL_MODE="domain-302"
  : >"$TEST_CURL_ARGS_FILE"
  TEST_QUICK_DETECT_MODE="unavailable"
  reset_main_state
  main >"$TMP_ROOT/main-$failed_start_mode.stdout" || true
  assert_equal "0" "$(awk '/^__CALL__$/ {n++} END {print n+0}' "$TEST_CURL_ARGS_FILE")" "$failed_start_mode transport must not fall back to bare curl"
  (( TEST_TRANSPORT_START_CALLS >= 1 )) || fail "$failed_start_mode transport start mock was not called"
  (( TEST_TRANSPORT_STOP_CALLS >= 1 )) || fail "$failed_start_mode transport should be cleaned up"
  assert_equal "0" "${#TEST_TRANSPORT_COMMANDS[@]}" "$failed_start_mode transport must not launch a browser"
done

# A launched browser without a confirmed page load is an error, not success.
TEST_TRANSPORT_START_MODE="ready"
TEST_BROWSER_STATE="unconfirmed"
TEST_ACCESS_STATE="timeout"
TEST_QUICK_DETECT_MODE="portal"
TEST_TRANSPORT_COMMANDS=()
TEST_TRANSPORT_START_CALLS=0
TEST_TRANSPORT_STOP_CALLS=0
TEST_WAIT_FOR_ACCESS_CALLS=0
reset_main_state
if main >"$TMP_ROOT/main-unconfirmed.stdout"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "2" "$MAIN_STATUS" "unconfirmed browser state exit status"
assert_equal "unconfirmed" "$BROWSER_STATE" "unconfirmed browser state"
assert_equal "1" "$OPEN_TARGET_LAUNCHED" "unconfirmed session did start a browser process"
if grep -Ei 'portal-opened|status=success|认证页面已打开' "$RUN_LOG" "$TMP_ROOT/main-unconfirmed.stdout" >/dev/null; then
  fail "unconfirmed browser state must not report portal-opened or success"
fi

# A missing current-session snapshot must fail closed even when an older
# backup remains in the state directory. Record all attempted writes in a
# temporary file so this check cannot alter system networking.
AUTO_MISSING_STATE_DIR="$TMP_ROOT/state/automatic-missing-current"
mkdir -p "$AUTO_MISSING_STATE_DIR"
cp "$TMP_ROOT/proxy-enabled.zsh" "$AUTO_MISSING_STATE_DIR/older-valid.zsh"
AUTO_MISSING_WRITE_LOG="$TMP_ROOT/automatic-missing-writes.txt"
if (
  STATE_DIR="$AUTO_MISSING_STATE_DIR"
  LAST_STATE_FILE="$AUTO_MISSING_STATE_DIR/missing-current.zsh"
  DRY_RUN=0
  sudo_run() { print -r -- "$*" >>"$AUTO_MISSING_WRITE_LOG"; return 0; }
  restore_network automatic
); then
  fail "automatic restore must reject a missing current-session snapshot"
fi
[[ ! -s "$AUTO_MISSING_WRITE_LOG" ]] || fail "automatic restore must not write values from an older snapshot"

# Manual restoration must return nonzero if any saved setting failed to write.
STATE_DIR="$TMP_ROOT/state/manual-write-failure"
mkdir -p "$STATE_DIR"
cp "$TMP_ROOT/proxy-enabled.zsh" "$STATE_DIR/failed-restore.zsh"
TEST_SUDO_CALLS=()
TEST_FAIL_RESTORE_WRITES=1
TEST_USE_PRODUCTION_SUDO_RUN=1
reset_main_state
if main --restore >"$TMP_ROOT/manual-restore-failure.stdout"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
TEST_FAIL_RESTORE_WRITES=0
TEST_USE_PRODUCTION_SUDO_RUN=0
assert_equal "1" "$MAIN_STATUS" "manual restore write failure exit status"
[[ "${TEST_SUDO_CALLS[*]}" == *"networksetup -setdnsservers Wi-Fi Empty"* ]] || fail "manual restore failure must exercise the stubbed privileged write"
grep -F "END run=$RUN_ID exit_code=1 result=restore-failed" "$RUN_LOG" >/dev/null || fail "manual restore failure must be recorded in the run result"

# Drive the real event lifecycle through fixture functions only. The DHCP
# helper below is the production implementation; its first lookup is empty,
# so waiting-dhcp is exercised without a real network or a delay.
RUN_ID="event-normal"
RUN_LOG="$LOG_ROOT/runs/$RUN_ID.log"
LATEST_LOG="$LOG_ROOT/latest.log"
EVIDENCE_DIR="$LOG_ROOT/runs/$RUN_ID.evidence"
EVENT_DHCP_LOOKUP_FILE="$TMP_ROOT/event-dhcp-lookups.txt"
: >"$EVENT_DHCP_LOOKUP_FILE"
current_ipv4() {
  local lookup_count
  lookup_count="$(<"$EVENT_DHCP_LOOKUP_FILE")"
  lookup_count=$(( ${lookup_count:-0} + 1 ))
  print -r -- "$lookup_count" >"$EVENT_DHCP_LOOKUP_FILE"
  (( lookup_count >= 2 )) && print -- "192.0.2.10"
}
current_router() { print -- "192.0.2.1"; }
wait_for_network() { wait_for_network_for_event_tests; }
sleep() { :; }
TEST_EVENT_PROBE_CALLS=0
probe_urls() { print -- "http://probe.example/first"; }
probe_retry_urls() { print -- "http://probe.example/retry"; }
probe_one() {
  TEST_EVENT_PROBE_CALLS=$((TEST_EVENT_PROBE_CALLS + 1))
  if [[ "$TEST_EVENT_PROBE_CALLS" -eq 2 ]]; then
    PORTAL_URL="http://portal.example/session-secret?ticket=event-secret"
    PORTAL_METHOD="http-302"
    return 0
  fi
  return 1
}
TEST_TRANSPORT_START_MODE="ready"
TEST_BROWSER_STATE="loaded"
TEST_ACCESS_STATE="verified"
TEST_QUICK_DETECT_MODE="portal"
quick_detect() { quick_detect_for_event_tests; }
TEST_TRANSPORT_COMMANDS=()
TEST_TRANSPORT_START_CALLS=0
TEST_TRANSPORT_STOP_CALLS=0
TEST_WAIT_FOR_ACCESS_CALLS=0
reset_main_state
export WIFI_FIX_PROBE_ROUNDS=2
wait_for_access() {
  TEST_WAIT_FOR_ACCESS_CALLS=$((TEST_WAIT_FOR_ACCESS_CALLS + 1))
  ACCESS_STATE="$TEST_ACCESS_STATE"
  status_message "access-verified" "event fixture response must stay off stdout"
}
if main --events-json >"$TMP_ROOT/events-normal.stdout"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "0" "$MAIN_STATUS" "event run exit status"
assert_equal "1" "$OPEN_TARGET_LAUNCHED" "event run opens one mocked portal window"
assert_equal "1" "$TEST_WAIT_FOR_ACCESS_CALLS" "event run waits for mocked access"

# Verify the real lock boundary with one background process that holds only a
# temporary state-file lock. The holder is released and reaped before moving on.
BUSY_STATE_DIR="$TMP_ROOT/state/busy-events"
BUSY_LOCK_FILE="$BUSY_STATE_DIR/session.lock"
BUSY_READY_FILE="$TMP_ROOT/busy-lock.ready"
BUSY_RELEASE_FILE="$TMP_ROOT/busy-lock.release"
mkdir -p "$BUSY_STATE_DIR"
(
  zmodload zsh/system || exit 1
  exec {TEST_HELD_LOCK_FD}>"$BUSY_LOCK_FILE" || exit 1
  zsystem flock -t 0 -f TEST_HELD_LOCK_FD "$BUSY_LOCK_FILE" || exit 1
  : >"$BUSY_READY_FILE"
  while [[ ! -e "$BUSY_RELEASE_FILE" ]]; do command sleep 0.02; done
) &
BUSY_HOLDER_PID=$!
TEST_CHILD_PIDS+=("$BUSY_HOLDER_PID")
for attempt in {1..100}; do
  [[ -e "$BUSY_READY_FILE" ]] && break
  command sleep 0.01
done
[[ -e "$BUSY_READY_FILE" ]] || fail "temporary lock holder did not acquire the fixture lock"
RUN_ID="event-busy"
RUN_LOG="$LOG_ROOT/runs/$RUN_ID.log"
EVIDENCE_DIR="$LOG_ROOT/runs/$RUN_ID.evidence"
STATE_DIR="$BUSY_STATE_DIR"
reset_main_state
if main --events-json --restore >"$TMP_ROOT/events-busy.stdout" 2>"$TMP_ROOT/events-busy.stderr"; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "1" "$MAIN_STATUS" "busy lock exit status"
: >"$BUSY_RELEASE_FILE"
wait "$BUSY_HOLDER_PID" 2>/dev/null || true
TEST_CHILD_PIDS=()

# Invalid CLI input should emit an error event followed by a finished event,
# and version/help paths must keep their existing no-log behavior.
ERROR_LOG_ROOT="$TMP_ROOT/logs/event-error"
if WIFI_FIX_NO_MAIN=0 WIFI_FIX_LOG_ROOT="$ERROR_LOG_ROOT" \
   WIFI_FIX_STATE_DIR="$TMP_ROOT/state/event-error" WIFI_FIX_RUN_ID="event-error" \
   "$ROOT/bin/wifi-fix" --events-json --not-a-real-option >"$TMP_ROOT/events-error.stdout" 2>/dev/null; then
  MAIN_STATUS=0
else
  MAIN_STATUS=$?
fi
assert_equal "1" "$MAIN_STATUS" "invalid argument event exit status"
[[ -f "$ERROR_LOG_ROOT/runs/event-error.log" ]] || fail "invalid argument should create a private run log"

# A signal delivered to a fixture-only child while it waits must close the
# run, write the latest log, and describe interruption in both channels.
cat >"$TMP_ROOT/interrupt-child.zsh" <<'EOF'
#!/bin/zsh
set -u
export WIFI_FIX_NO_MAIN=1
source "$1"
check_platform() { :; }
detect_wifi() { WIFI_SERVICE="Wi-Fi"; WIFI_DEVICE="en0"; }
wait_for_network() {
  : >"$WIFI_TEST_INTERRUPT_READY"
  while true; do :; done
}
network_fingerprint() { print -- "fixture-network"; }
log_snapshot() { :; }
main --events-json
EOF
INTERRUPT_LOG_ROOT="$TMP_ROOT/logs/event-interrupt"
INTERRUPT_READY_FILE="$TMP_ROOT/event-interrupt.ready"
INTERRUPT_EVENTS_FILE="$TMP_ROOT/events-interrupted.stdout"
WIFI_FIX_LOG_ROOT="$INTERRUPT_LOG_ROOT" WIFI_FIX_STATE_DIR="$TMP_ROOT/state/event-interrupt" \
WIFI_FIX_RUN_ID="event-interrupted" WIFI_TEST_INTERRUPT_READY="$INTERRUPT_READY_FILE" \
  zsh -f "$TMP_ROOT/interrupt-child.zsh" "$ROOT/bin/wifi-fix" >"$INTERRUPT_EVENTS_FILE" 2>/dev/null &
INTERRUPT_PID=$!
TEST_CHILD_PIDS+=("$INTERRUPT_PID")
for attempt in {1..100}; do
  [[ -e "$INTERRUPT_READY_FILE" ]] && break
  command sleep 0.01
done
[[ -e "$INTERRUPT_READY_FILE" ]] || fail "interrupt fixture did not reach its wait point"
kill -TERM "$INTERRUPT_PID"
if wait "$INTERRUPT_PID"; then
  INTERRUPT_STATUS=0
else
  INTERRUPT_STATUS=$?
fi
TEST_CHILD_PIDS=()
assert_equal "143" "$INTERRUPT_STATUS" "SIGTERM exit status"
grep -F "END run=event-interrupted exit_code=143 result=interrupted" "$INTERRUPT_LOG_ROOT/runs/event-interrupted.log" >/dev/null || fail "interrupted run log must end with the interrupted result"
cmp "$INTERRUPT_LOG_ROOT/runs/event-interrupted.log" "$INTERRUPT_LOG_ROOT/latest.log" >/dev/null || fail "interrupted run should refresh latest.log"

cat >"$TMP_ROOT/check-events.py" <<'PY'
import json
import math
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
mode = sys.argv[2]
raw = path.read_text(encoding="utf-8")
lines = raw.splitlines()
assert lines, f"{mode}: no events were written"
events = [json.loads(line) for line in lines]
for event in events:
    assert isinstance(event, dict), f"{mode}: event is not an object"
    assert event.get("version") == 1, f"{mode}: missing protocol version"
    assert isinstance(event.get("run_id"), str) and event["run_id"], f"{mode}: missing run_id"
    assert isinstance(event.get("code"), str), f"{mode}: missing code"
    elapsed = event.get("elapsed")
    assert isinstance(elapsed, (int, float)) and not isinstance(elapsed, bool) and math.isfinite(elapsed) and elapsed >= 0, f"{mode}: invalid elapsed seconds"
finished = [event for event in events if event["code"] == "finished"]
assert len(finished) == 1 and events[-1] is finished[0], f"{mode}: expected one final finished event"
final = finished[0]
for key in ("exit_code", "page", "access", "restore", "proxy_verify", "result"):
    assert key in final, f"{mode}: finished event lacks {key}"
assert isinstance(final["exit_code"], int) and not isinstance(final["exit_code"], bool), f"{mode}: invalid exit_code"
assert final["page"] in {"none", "loaded", "failed", "closed", "unconfirmed"}, f"{mode}: invalid page state"
assert final["access"] in {"unconfirmed", "verified", "timeout", "closed", "network-changed", "no-window"}, f"{mode}: invalid access state"
assert final["restore"] in {"none", "pending", "completed", "failed", "disabled", "dry-run"}, f"{mode}: invalid restore state"
assert final["proxy_verify"] in {"none", "matched", "mismatch", "not-wifi-primary", "unknown"}, f"{mode}: invalid proxy verification state"
codes = {event["code"] for event in events}
if mode == "normal":
    assert {"checking", "waiting-dhcp", "probing", "retrying", "portal-found", "window-started", "page-loaded", "access-verified"} <= codes, f"normal: missing lifecycle or status_message code: {codes}"
    assert final["exit_code"] == 0 and final["result"] == "internet-verified", f"normal: wrong final outcome"
    assert final["page"] == "loaded" and final["access"] == "verified", f"normal: wrong final page/access state"
    assert "event-secret" not in raw and "portal.example" not in raw, "event payload leaked a URL value"
elif mode == "busy":
    assert "busy" in codes, "busy: missing busy event"
    assert final["exit_code"] == 1 and final["result"] == "busy", "busy: wrong finished outcome"
elif mode == "error":
    assert "error" in codes, "error: missing error event"
    assert final["exit_code"] == 1 and final["result"] == "error", "error: wrong finished outcome"
elif mode == "interrupted":
    assert "interrupted" in codes, "interrupted: missing interruption event"
    assert final["exit_code"] == 143 and final["result"] == "interrupted", "interrupted: wrong finished outcome"
PY
python3 -IB "$TMP_ROOT/check-events.py" "$TMP_ROOT/events-normal.stdout" normal
python3 -IB "$TMP_ROOT/check-events.py" "$TMP_ROOT/events-busy.stdout" busy
python3 -IB "$TMP_ROOT/check-events.py" "$TMP_ROOT/events-error.stdout" error
python3 -IB "$TMP_ROOT/check-events.py" "$INTERRUPT_EVENTS_FILE" interrupted

python3 -IB "$ROOT/tests/test_transport.py" -v
print -- "PASS: wifi-fix shell assertions=$TEST_ASSERTIONS"
