#!/bin/sh
# No privilege checks or system writes: exercise the same staging functions used by installation.
set -eu
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
HOMARR_AGENT_FUNCTIONS_ONLY=1
export HOMARR_AGENT_FUNCTIONS_ONLY
. "$script_dir/install-agent.sh"
unset HOMARR_AGENT_SHA256 HOMARR_AGENT_SKIP_VERIFY
# Keep every test artifact inside the checkout, including on constrained sandboxes.
test_dir=$(mktemp -d "$script_dir/.test-install.XXXXXX")
trap 'rm -rf "$test_dir"' 0
trap 'exit 1' HUP INT TERM
mkdir "$test_dir/assets" "$test_dir/stage"
printf 'original binary\n' > "$test_dir/assets/agent"
digest=$(sha256 "$test_dir/assets/agent")
digest=${digest%% *}
printf '%s  agent\n' "$digest" > "$test_dir/assets/SHA256SUMS"

pass() { printf 'PASS: %s\n' "$1"; }
reject() {
  rm -f "$test_dir/stage/agent"
  if (stage_binary "$test_dir/assets/agent" "$test_dir/stage" && cp "$test_dir/stage/agent" "$test_dir/installed") > "$test_dir/output" 2>&1; then
    echo "FAIL: $1 was accepted" >&2
    exit 1
  fi
  [ ! -e "$test_dir/installed" ] || fail "$1 placed a binary"
  pass "$1 (no binary placed)"
}

stage_binary "$test_dir/assets/agent" "$test_dir/stage"
cmp "$test_dir/assets/agent" "$test_dir/stage/agent"
pass 'good checksum'
printf '%064d  agent\n' 0 > "$test_dir/assets/SHA256SUMS"
reject 'wrong checksum'
rm "$test_dir/assets/SHA256SUMS"
reject 'missing SHA256SUMS'
HOMARR_AGENT_SHA256=$digest
stage_binary "$test_dir/assets/agent" "$test_dir/stage"
pass 'authoritative pin without manifest'
HOMARR_AGENT_SHA256=$(printf '%s' "$digest" | tr 'a-f' 'A-F')
stage_binary "$test_dir/assets/agent" "$test_dir/stage"
pass 'uppercase pin'
HOMARR_AGENT_SHA256=$(printf '%064d' 0)
reject 'pin mismatch'
HOMARR_AGENT_SKIP_VERIFY=1
reject 'pin remains authoritative with SKIP_VERIFY'
HOMARR_AGENT_SHA256=
reject 'empty pin'
HOMARR_AGENT_SHA256=invalid
reject 'malformed pin'
unset HOMARR_AGENT_SHA256
stage_binary "$test_dir/assets/agent" "$test_dir/stage" 2> "$test_dir/warning"
rg_warning=$(cat "$test_dir/warning")
case "$rg_warning" in *WARNING*UNVERIFIED*) ;; *) fail 'skip did not warn' ;; esac
pass 'SKIP_VERIFY warns'
unset HOMARR_AGENT_SKIP_VERIFY
printf '%s  agent\n' "$digest" > "$test_dir/assets/SHA256SUMS"
printf 'tampered binary\n' > "$test_dir/assets/agent"
reject 'negative control: tampered binary'
printf 'original binary\n' > "$test_dir/assets/agent"
printf '%s  other-agent\n' "$digest" > "$test_dir/assets/SHA256SUMS"
reject 'manifest lacks matching filename'
printf '%s  agent\n%s  agent\n' "$digest" "$digest" > "$test_dir/assets/SHA256SUMS"
reject 'ambiguous manifest'
# Simulate a remote URL without networking; use the same checksum base selection.
(
  fetch() {
    case "$1" in
      https://example.invalid/releases/agent) cp "$test_dir/assets/agent" "$2" ;;
      https://example.invalid/releases/SHA256SUMS) printf '%s  agent\n' "$digest" > "$2" ;;
      *) fail "Unexpected URL $1" ;;
    esac
  }
  stage_binary https://example.invalid/releases/agent "$test_dir/stage"
)
pass 'URL checksum uses binary base URL'
# OpenRC sources the env file: expansion characters must remain literal.
original='quotes" slash\ dollar$(false) `false`'
write_env ENV_TEST "$original" > "$test_dir/env"
. "$test_dir/env"
[ "$ENV_TEST" = "$original" ] || fail 'env escaping did not round trip'
if (write_env ENV_TEST "line
break") > "$test_dir/output" 2>&1; then fail 'newline accepted'; fi
if (write_env ENV_TEST "$(printf 'line\rbreak')") > "$test_dir/output" 2>&1; then fail 'carriage return accepted'; fi
pass 'env escaping and newline rejection'
write_systemd_unit hardened > "$test_dir/hardened"
write_systemd_unit compatible > "$test_dir/compatible"
grep -q '^NoNewPrivileges=true$' "$test_dir/compatible"
if grep -Eq '^(ProtectSystem|ProtectHome|PrivateTmp)=' "$test_dir/compatible"; then fail 'fallback retains sandbox flags'; fi
pass 'systemd fallback retains NoNewPrivileges and removes sandbox flags'
