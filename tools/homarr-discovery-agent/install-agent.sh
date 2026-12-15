#!/bin/sh
set -eu

fail() { echo "ERROR: $*" >&2; exit 1; }

fetch() {
  case "$1" in
    *://*) ;;
    *) cp "$1" "$2"; return $? ;;
  esac
  if command -v curl >/dev/null 2>&1; then
    curl --fail --silent --show-error --location "$1" --output "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1"
  else
    fail 'curl or wget is required to download the agent'
  fi
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1"
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1"
  elif command -v busybox >/dev/null 2>&1; then
    busybox sha256sum "$1"
  else
    fail 'sha256sum, shasum or busybox sha256sum is required'
  fi
}

# The caller owns a private temporary directory. Never install before this returns.
verify_binary() {
  if [ "${HOMARR_AGENT_SKIP_VERIFY:-0}" = 1 ] && [ "${HOMARR_AGENT_SHA256+x}" != x ]; then
    echo 'WARNING: HOMARR_AGENT_SKIP_VERIFY=1: installing an UNVERIFIED binary!' >&2
    return
  fi
  expected=${HOMARR_AGENT_SHA256:-}
  if [ "${HOMARR_AGENT_SHA256+x}" != x ]; then
    fetch "${2%/*}/SHA256SUMS" "$3/SHA256SUMS" || fail 'Cannot obtain SHA256SUMS'
    asset=${2##*/}
    expected=$(awk -v name="$asset" '($2 == name || $2 == "*" name) {print $1; count++} END {if (count != 1) exit 1}' "$3/SHA256SUMS") || fail 'Missing or ambiguous checksum entry'
  fi
  [ "${#expected}" -eq 64 ] || fail 'SHA256 must contain 64 hexadecimal characters'
  case "$expected" in *[!0-9a-fA-F]*) fail 'Invalid SHA256 digest' ;; esac
  expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
  actual=$(sha256 "$1") || fail 'Cannot calculate SHA256'
  actual=${actual%% *}
  [ "$actual" = "$expected" ] || fail 'SHA256 mismatch; binary was not installed'
}

stage_binary() {
  fetch "$1" "$2/agent" || fail 'Cannot obtain agent binary'
  verify_binary "$2/agent" "$1" "$2"
}

write_env() {
  key=$1 value=$2
  case "$value" in
    *'
'*|*"$(printf '\r')"*) fail "$key cannot contain newlines" ;;
  esac
  # Also escape shell expansion characters: OpenRC sources this same file.
  value=$(printf '%s' "$value" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\$/\\$/g; s/`/\\`/g')
  printf '%s="%s"\n' "$key" "$value"
}

prompt_value() {
  # Names are fixed by the caller; values never enter eval source text.
  eval 'value=${'"$1"':-}'
  [ -z "$value" ] || return 0
  if [ -t 0 ]; then
    printf '%s%s: ' "$2" "${3:+ [$3]}"
    read -r value
    value=${value:-${3:-}}
  else
    value=${3:-}
  fi
  [ -n "$value" ] || fail "$1 is required; set it in the environment"
  export "$1=$value"
}

# Type=exec makes namespace setup failures visible to the start command.
write_systemd_unit() {
  cat <<'UNIT'
[Unit]
Description=Homarr discovery agent
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=exec
EnvironmentFile=/etc/homarr-discovery-agent/agent.env
ExecStart=/usr/local/bin/homarr-discovery-agent
Restart=always
RestartSec=10
NoNewPrivileges=true
UNIT
  if [ "$1" = hardened ]; then
    printf '%s\n' 'ProtectSystem=strict' 'ProtectHome=true' 'PrivateTmp=true'
  fi
  printf '\n[Install]\nWantedBy=multi-user.target\n'
}

# Isolated tests may source functions only. No installation or privilege bypass.
if [ "${HOMARR_AGENT_FUNCTIONS_ONLY:-0}" = 1 ]; then
  return 0
fi

[ "$(id -u)" -eq 0 ] || fail 'Run this installer as root: sh install-agent.sh'
prompt_value HOMARR_URL 'Homarr URL'
prompt_value HOMARR_DISCOVERY_TOKEN 'Homarr discovery token'
prompt_value DISCOVERY_RESOURCE_ID 'Proxmox resource ID (for example qemu/101)'
prompt_value DISCOVERY_NAME 'Resource name'
prompt_value DISCOVERY_TYPE 'Resource type (qemu or lxc)' qemu
case "$DISCOVERY_TYPE" in qemu|lxc) ;; *) fail 'DISCOVERY_TYPE must be qemu or lxc' ;; esac
case "$HOMARR_URL" in
  [hH][tT][tT][pP]://*) echo 'WARNING: HTTP sends the token and reports unencrypted. A checksum from the same server protects only against corruption, not a malicious server. Use HOMARR_AGENT_SHA256 or a TLS (https://) URL.' >&2 ;;
esac

umask 077
stage=$(mktemp -d)
trap 'rm -rf "$stage"' 0
trap 'exit 1' HUP INT TERM
if [ -n "${HOMARR_AGENT_BINARY_URL:-}" ]; then
  source_url=$HOMARR_AGENT_BINARY_URL
elif [ -x "$(dirname "$0")/homarr-discovery-agent" ]; then
  source_url=$(dirname "$0")/homarr-discovery-agent
else
  case "$(uname -m)" in
    x86_64) asset=homarr-discovery-agent-linux-amd64 ;;
    aarch64|arm64) asset=homarr-discovery-agent-linux-arm64 ;;
    *) fail "Unsupported Linux architecture: $(uname -m)" ;;
  esac
  source_url=${HOMARR_AGENT_RELEASE_URL:-${HOMARR_URL%/}/api/discovery-agent/$asset}
fi
# Make bare local filenames have a parent directory for checksum lookup.
case "$source_url" in */*) ;; *) source_url=./$source_url ;; esac
stage_binary "$source_url" "$stage"
{
  write_env HOMARR_URL "$HOMARR_URL"
  write_env HOMARR_DISCOVERY_TOKEN "$HOMARR_DISCOVERY_TOKEN"
  write_env DISCOVERY_RESOURCE_ID "$DISCOVERY_RESOURCE_ID"
  write_env DISCOVERY_NAME "$DISCOVERY_NAME"
  write_env DISCOVERY_TYPE "$DISCOVERY_TYPE"
  write_env DISCOVERY_INTERVAL "${DISCOVERY_INTERVAL:-60s}"
  write_env DISCOVERY_ADDRESS "${DISCOVERY_ADDRESS:-}"
  write_env DISCOVERY_WEB_SERVICES "${DISCOVERY_WEB_SERVICES:-}"
} > "$stage/agent.env"
install -d -m 0755 /usr/local/bin
install -d -m 0700 /etc/homarr-discovery-agent
chmod 0755 "$stage/agent"
mv -f "$stage/agent" /usr/local/bin/homarr-discovery-agent
install -m 0600 "$stage/agent.env" /etc/homarr-discovery-agent/agent.env

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  write_systemd_unit hardened > /etc/systemd/system/homarr-discovery-agent.service
  systemctl daemon-reload
  if ! systemctl enable --now homarr-discovery-agent.service; then
    # systemd reports namespace/sandbox setup failures as status 226/NAMESPACE.
    status=$(systemctl show -p ExecMainStatus --value homarr-discovery-agent.service)
    [ "$status" = 226 ] || fail 'Service failed to start; inspect systemctl status'
    echo 'NOTICE: Sandbox setup failed (226/NAMESPACE); retrying once without ProtectSystem, ProtectHome and PrivateTmp. NoNewPrivileges remains enabled.' >&2
    write_systemd_unit compatible > /etc/systemd/system/homarr-discovery-agent.service
    systemctl daemon-reload
    systemctl reset-failed homarr-discovery-agent.service
    systemctl restart homarr-discovery-agent.service
  fi
  systemctl --no-pager --full status homarr-discovery-agent.service
elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
  cat > /etc/init.d/homarr-discovery-agent <<'OPENRC'
#!/sbin/openrc-run
description="Homarr discovery agent"
command="/usr/local/bin/homarr-discovery-agent"
supervisor="supervise-daemon"
respawn_delay=10
respawn_max=0
start_pre() {
  set -a
  . /etc/homarr-discovery-agent/agent.env
  set +a
}
depend() {
  need net
  after docker
}
OPENRC
  chmod 0755 /etc/init.d/homarr-discovery-agent
  rc-update add homarr-discovery-agent default
  rc-service homarr-discovery-agent start
else
  echo 'No supported init system found. Start manually as root:'
  echo 'set -a; . /etc/homarr-discovery-agent/agent.env; set +a; /usr/local/bin/homarr-discovery-agent'
fi
echo 'Homarr discovery agent installed. Configuration: /etc/homarr-discovery-agent/agent.env'
