# Homarr discovery agent

This small Linux agent reports a Linux host's IP addresses and listening TCP services to Homarr.
It selects a non-loopback, non-link-local IPv4 address when available, otherwise IPv6. Set `DISCOVERY_ADDRESS` to select one of the host's reported addresses when it has multiple LAN interfaces.

```bash
HOMARR_URL=https://homarr.example.com \
HOMARR_DISCOVERY_TOKEN=your-token \
DISCOVERY_RESOURCE_ID=qemu/100 \
DISCOVERY_NAME=media-server \
DISCOVERY_ADDRESS=192.168.1.20 \
go run .
```

The agent uses the Homarr tRPC endpoint and requires a token generated from **Manage → Discovery**. It reads IPv4/IPv6 addresses and reports known web listeners bound to a non-loopback address. It does not turn arbitrary TCP listeners, such as SSH or database ports, into web links. Use Proxmox API synchronization for VM/LXC inventory; install this agent when you also want application/container discovery inside a VM, LXC container, or other Linux host.

When Docker is installed, the agent reads running container metadata and all published TCP ports that match a known web service. Set `homarr.discovery.enable=true` to include another explicitly selected TCP service. Optional labels provide names, icons, groups, and protocols:

```yaml
labels:
  homarr.discovery.enable: "true"
  homarr.discovery.name: "Grafana"
  homarr.discovery.icon: "grafana"
  homarr.discovery.group: "Monitoring"
  homarr.discovery.protocol: "http"
```

The agent does not perform unrestricted network scanning. Proxmox remains the source of truth for VM/LXC inventory, and the agent reports only the machine on which it is installed.

## Native applications on custom ports

For a web app running directly on Linux on an unrecognized port, set `DISCOVERY_WEB_SERVICES` to a JSON array. The agent still detects the address automatically and reports the app only when it finds a non-loopback listener on that port:

```bash
DISCOVERY_WEB_SERVICES='[{"name":"My frontend","port":5173,"protocol":"http"},{"name":"Admin console","port":10443,"protocol":"https"}]'
```

Pass this variable to the installer or set it in the agent environment. Each entry needs a name and port from 1 to 65535; protocol defaults to `http`. Ports cannot be declared twice. Custom services start with Homarr's default icon, which you can replace through the dashboard icon picker.

## Automatic Linux installation

The Homarr Docker image includes the installer and Linux amd64/arm64 binaries at `/api/discovery-agent/`. Use **Show install command** on the Discovery page to get the command for each guest. For local Node development, run `prepare-homarr-assets.sh` first to build the downloads. No GitHub release is needed.

The installer prompts when run interactively. For piped or other non-interactive use, provide all configuration values in the environment:

```bash
curl -fsSL https://YOUR-HOMARR-HOST/api/discovery-agent/install-agent.sh -o /tmp/install-homarr-agent.sh
sudo HOMARR_URL=https://homarr.example.com HOMARR_DISCOVERY_TOKEN=your-token \
  DISCOVERY_RESOURCE_ID=qemu/100 DISCOVERY_NAME=media-server \
  sh /tmp/install-homarr-agent.sh
```

The POSIX shell installer supports systemd and Alpine Linux with OpenRC. It uses curl when available, otherwise wget (including BusyBox wget). It creates `/etc/homarr-discovery-agent/agent.env` with root-only permissions (0600), enables the service at boot, and configures automatic restarts. OpenRC uses `supervise-daemon`. If neither init system is available, it installs the binary and configuration and prints a manual start command.

On systemd, a sandbox setup failure (226/NAMESPACE), as can happen in unprivileged LXC, triggers one retry without `ProtectSystem`, `ProtectHome`, or `PrivateTmp`. The installer prints a notice and keeps `NoNewPrivileges` enabled. Other startup failures are reported without relaxing the sandbox.

For a local binary with a trusted SHA256 digest:

```bash
sudo HOMARR_AGENT_BINARY_URL=/path/to/homarr-discovery-agent \
  HOMARR_AGENT_SHA256=YOUR_TRUSTED_64_CHARACTER_HEX_DIGEST \
  sh install-agent.sh
```

When no binary URL or local binary is provided, the installer downloads the matching binary from the configured Homarr URL. `HOMARR_AGENT_RELEASE_URL` can override the download URL if you host a binary elsewhere.

A non-interactive install uses your Homarr URL, token and guest identity:

```bash
curl -fsSL https://homarr.example.com/api/discovery-agent/install-agent.sh -o /tmp/install-homarr-agent.sh
sudo HOMARR_URL=https://homarr.example.com HOMARR_DISCOVERY_TOKEN=your-token \
  DISCOVERY_RESOURCE_ID=qemu/100 DISCOVERY_NAME=media-server \
  sh /tmp/install-homarr-agent.sh
```

## Download verification

All binary sources, including local files and adjacent binaries, are staged in a private temporary directory and verified before installation. Builds are static (`CGO_ENABLED=0`) for glibc and musl/Alpine, and releases include `SHA256SUMS` next to the binaries.

- `HOMARR_AGENT_SHA256`: optional trusted 64-character hexadecimal SHA256 pin. It is authoritative, even when skip verification is requested. Obtain it through a trusted channel.
- Without a pin, the installer requires `SHA256SUMS` alongside the binary (in the same URL directory, or local directory) with a matching filename entry. Missing, ambiguous, or mismatched checksums fail installation.
- `HOMARR_AGENT_SKIP_VERIFY=1`: explicitly bypass verification only when no pin is set. This prints a loud warning and should be used only when you accept installing an unverified binary.

`HOMARR_AGENT_BINARY_URL` accepts a local path or direct download URL. `HOMARR_AGENT_RELEASE_URL` overrides the default binary download URL; its sibling `SHA256SUMS` is required unless a trusted pin is supplied or verification is explicitly skipped.

With an `http://` Homarr URL, tokens and reports travel unencrypted. Checksums fetched from the same server protect against corruption, not a malicious server. The installer warns but continues. Prefer a TLS (`https://`) URL and/or a trusted `HOMARR_AGENT_SHA256` pin. A binary pin does not authenticate the downloaded installer itself.

Run the isolated verification tests without root or networking:

```sh
bash test-install.sh
busybox sh test-install.sh # when BusyBox is available
sh -n install-agent.sh
```
