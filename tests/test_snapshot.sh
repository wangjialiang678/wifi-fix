#!/bin/zsh
set -eu

ROOT="${0:A:h:h}"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/wifi-fix-snapshot-test.XXXXXX")"
ARCHIVE_ROOT="${TMPDIR:-/tmp}/wifi-fix-snapshot-test-archive"

archive_test_data() {
  mkdir -p "$ARCHIVE_ROOT"
  mv "$TMP_ROOT" "$ARCHIVE_ROOT/$(date '+%Y%m%d-%H%M%S')-$$" 2>/dev/null || true
}
trap archive_test_data EXIT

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

assert_load_ok() {
  local path="$1" label="$2"
  load_wifi_snapshot "$path" || fail "$label should load"
  TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
}

assert_load_rejected() {
  local path="$1" label="$2"
  WIFI_SERVICE='sentinel-service'
  snapshot_device='sentinel-device'
  snapshot_preserves_proxy=1
  if load_wifi_snapshot "$path"; then
    fail "$label should be rejected"
  fi
  assert_equal 'sentinel-service' "$WIFI_SERVICE" "$label preserves service on failure"
  assert_equal 'sentinel-device' "$snapshot_device" "$label preserves device on failure"
  assert_equal '1' "$snapshot_preserves_proxy" "$label preserves flags on failure"
}

assert_dynamic_scope_load() {
  local path="$1"
  local WIFI_SERVICE snapshot_device snapshot_preserves_proxy dns_auto
  local web_enabled web_server web_port secure_enabled secure_server secure_port
  local socks_enabled socks_server socks_port pac_enabled pac_url discovery_enabled
  local -a dns_servers
  load_wifi_snapshot "$path" || fail 'snapshot should load into caller scope'
  assert_equal 'Wi-Fi' "$WIFI_SERVICE" 'caller-scope service'
  assert_equal 'en0' "$snapshot_device" 'caller-scope device'
  assert_equal '2001:4860:4860::8888' "$dns_servers[2]" 'caller-scope DNS array'
  assert_equal 'proxy.example' "$web_server" 'caller-scope proxy host'
}

clear_snapshot_vars() {
  unset WIFI_SERVICE snapshot_device snapshot_preserves_proxy dns_auto dns_servers \
    web_enabled web_server web_port secure_enabled secure_server secure_port \
    socks_enabled socks_server socks_port pac_enabled pac_url discovery_enabled 2>/dev/null || true
}

seed_new_snapshot_vars() {
  WIFI_SERVICE='Wi-Fi'
  snapshot_device='en0'
  snapshot_preserves_proxy=1
  dns_auto=0
  dns_servers=('1.1.1.1' '2001:4860:4860::8888')
  web_enabled=Yes
  web_server='proxy.example'
  web_port=8080
  secure_enabled=No
  secure_server=''
  secure_port=''
  socks_enabled=No
  socks_server=''
  socks_port=''
  pac_enabled=No
  pac_url=''
  discovery_enabled=Off
}

seed_old_snapshot_vars() {
  WIFI_SERVICE='Guest Wi-Fi'
  dns_auto=1
  dns_servers=()
  web_enabled=No
  web_server=''
  web_port=''
  secure_enabled=No
  secure_server=''
  secure_port=''
  socks_enabled=No
  socks_server=''
  socks_port=''
  pac_enabled=No
  pac_url=''
  discovery_enabled=Off
}

source "$ROOT/bin/wifi_snapshot.zsh"

# Generate genuine zsh `typeset -p` output for both supported schema versions.
new_native="$TMP_ROOT/new-native.zsh"
seed_new_snapshot_vars
typeset -p WIFI_SERVICE snapshot_device snapshot_preserves_proxy dns_auto dns_servers \
  web_enabled web_server web_port secure_enabled secure_server secure_port \
  socks_enabled socks_server socks_port pac_enabled pac_url discovery_enabled >"$new_native"
clear_snapshot_vars
assert_load_ok "$new_native" 'native current snapshot'
assert_equal 'Wi-Fi' "$WIFI_SERVICE" 'native current service'
assert_equal 'en0' "$snapshot_device" 'native current device'
assert_equal '1' "$snapshot_preserves_proxy" 'native current proxy preservation flag'
assert_equal '0' "$dns_auto" 'native current DNS mode'
assert_equal '1.1.1.1' "$dns_servers[1]" 'native current first DNS server'
assert_equal '2001:4860:4860::8888' "$dns_servers[2]" 'native current second DNS server'
assert_equal 'Yes' "$web_enabled" 'native current HTTP proxy enum'
assert_equal 'proxy.example' "$web_server" 'native current HTTP proxy host'
assert_equal '8080' "$web_port" 'native current HTTP proxy port'
assert_equal 'No' "$secure_enabled" 'native current HTTPS proxy enum'
assert_equal 'Off' "$discovery_enabled" 'native current discovery enum'
assert_dynamic_scope_load "$new_native"

old_native="$TMP_ROOT/old-native.zsh"
seed_old_snapshot_vars
typeset -p WIFI_SERVICE dns_auto dns_servers web_enabled web_server web_port \
  secure_enabled secure_server secure_port socks_enabled socks_server socks_port \
  pac_enabled pac_url discovery_enabled >"$old_native"
clear_snapshot_vars
assert_load_ok "$old_native" 'native legacy snapshot'
assert_equal 'Guest Wi-Fi' "$WIFI_SERVICE" 'native legacy service'
assert_equal '1' "$dns_auto" 'native legacy automatic DNS mode'
assert_equal '0' "${#dns_servers[@]}" 'native legacy empty DNS list'
assert_equal '' "$snapshot_device" 'native legacy default device'
assert_equal '0' "$snapshot_preserves_proxy" 'native legacy default proxy preservation flag'

# Existing snapshots also use plain assignments, so exercise that syntax with
# arrays, quoted spaces, empty fields, and quoted IPv6 literals.
legacy_bare="$TMP_ROOT/legacy-bare.zsh"
cat >"$legacy_bare" <<'EOF'
WIFI_SERVICE='Guest Wi-Fi'
dns_auto=0
dns_servers=('9.9.9.9' '2001:4860:4860::8844')
web_enabled=No
web_server=''
web_port=''
secure_enabled=No
secure_server=''
secure_port=''
socks_enabled=No
socks_server=''
socks_port=''
pac_enabled=No
pac_url=''
discovery_enabled=Off
EOF
clear_snapshot_vars
assert_load_ok "$legacy_bare" 'legacy plain-assignment snapshot'
assert_equal 'Guest Wi-Fi' "$WIFI_SERVICE" 'legacy plain-assignment service'
assert_equal '9.9.9.9' "$dns_servers[1]" 'legacy plain-assignment first DNS server'
assert_equal '2001:4860:4860::8844' "$dns_servers[2]" 'legacy plain-assignment second DNS server'
assert_equal '' "$snapshot_device" 'plain-assignment legacy default device'
assert_equal '0' "$snapshot_preserves_proxy" 'plain-assignment legacy default flag'

valid_current="$TMP_ROOT/current-bare.zsh"
cat >"$valid_current" <<'EOF'
WIFI_SERVICE='Wi-Fi'
snapshot_device='en0'
snapshot_preserves_proxy=1
dns_auto=0
dns_servers=('1.1.1.1' '2001:4860:4860::8888')
web_enabled=Yes
web_server='proxy.example'
web_port=8080
secure_enabled=No
secure_server=''
secure_port=''
socks_enabled=No
socks_server=''
socks_port=''
pac_enabled=No
pac_url=''
discovery_enabled=Off
EOF

unknown_key="$TMP_ROOT/unknown-key.zsh"
cp "$valid_current" "$unknown_key"
print -r -- 'future_setting=1' >>"$unknown_key"
assert_load_rejected "$unknown_key" 'unknown key'

duplicate_key="$TMP_ROOT/duplicate-key.zsh"
cp "$valid_current" "$duplicate_key"
print -r -- 'dns_auto=0' >>"$duplicate_key"
assert_load_rejected "$duplicate_key" 'duplicate key'

missing_key="$TMP_ROOT/missing-key.zsh"
grep -v '^pac_url=' "$valid_current" >"$missing_key"
assert_load_rejected "$missing_key" 'missing required key'

bad_enum="$TMP_ROOT/bad-enum.zsh"
sed 's/^web_enabled=Yes$/web_enabled=Maybe/' "$valid_current" >"$bad_enum"
assert_load_rejected "$bad_enum" 'invalid proxy enum'

bad_flag="$TMP_ROOT/bad-flag.zsh"
sed 's/^snapshot_preserves_proxy=1$/snapshot_preserves_proxy=2/' "$valid_current" >"$bad_flag"
assert_load_rejected "$bad_flag" 'invalid boolean flag'

bad_port="$TMP_ROOT/bad-port.zsh"
sed 's/^web_port=8080$/web_port=70000/' "$valid_current" >"$bad_port"
assert_load_rejected "$bad_port" 'invalid port'

bad_dns="$TMP_ROOT/bad-dns.zsh"
sed "s|^dns_servers=.*$|dns_servers=('1.1.1.1' 'not-an-ip')|" "$valid_current" >"$bad_dns"
assert_load_rejected "$bad_dns" 'non-IP DNS server'

bad_dns_mode="$TMP_ROOT/bad-dns-mode.zsh"
sed 's/^dns_auto=0$/dns_auto=1/' "$valid_current" >"$bad_dns_mode"
assert_load_rejected "$bad_dns_mode" 'manual DNS list with automatic mode'

bad_device="$TMP_ROOT/bad-device.zsh"
sed 's/^snapshot_device=.en0.$/snapshot_device=..\/en0/' "$valid_current" >"$bad_device"
assert_load_rejected "$bad_device" 'invalid device name'

bad_url="$TMP_ROOT/bad-url.zsh"
sed "s|^pac_url=''$|pac_url='javascript:alert(1)'|" "$valid_current" >"$bad_url"
assert_load_rejected "$bad_url" 'invalid PAC URL scheme'

# A command substitution and a standalone command must be rejected as data;
# neither may execute while the snapshot is being parsed.
export WIFI_FIX_TEST_MARKER="$TMP_ROOT/command-was-executed"
command_substitution="$TMP_ROOT/command-substitution.zsh"
while IFS= read -r line; do
  if [[ "$line" == "WIFI_SERVICE='Wi-Fi'" ]]; then
    print -r -- "WIFI_SERVICE='\$(touch \"\$WIFI_FIX_TEST_MARKER\")'"
  else
    print -r -- "$line"
  fi
done <"$valid_current" >"$command_substitution"
assert_load_rejected "$command_substitution" 'command substitution'
[[ ! -e "$WIFI_FIX_TEST_MARKER" ]] || fail 'command substitution executed during snapshot load'

standalone_command="$TMP_ROOT/standalone-command.zsh"
cp "$valid_current" "$standalone_command"
print -r -- 'touch "$WIFI_FIX_TEST_MARKER"' >>"$standalone_command"
assert_load_rejected "$standalone_command" 'standalone shell command'
[[ ! -e "$WIFI_FIX_TEST_MARKER" ]] || fail 'standalone command executed during snapshot load'

writable_snapshot="$TMP_ROOT/group-writable.zsh"
cp "$valid_current" "$writable_snapshot"
chmod 666 "$writable_snapshot"
assert_load_rejected "$writable_snapshot" 'group/other-writable snapshot'

snapshot_link="$TMP_ROOT/symlink.zsh"
ln -s "$valid_current" "$snapshot_link"
assert_load_rejected "$snapshot_link" 'symlink snapshot'

snapshot_directory="$TMP_ROOT/directory"
mkdir "$snapshot_directory"
assert_load_rejected "$snapshot_directory" 'directory snapshot'

print -- "PASS: $TEST_ASSERTIONS snapshot assertions"
