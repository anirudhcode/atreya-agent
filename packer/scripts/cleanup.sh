#!/bin/bash
# Packer post-provision cleanup for the hermes-baked AMI.
#
# Runs as root after templates/user_data_body.sh has been executed in bake mode
# (HERMES_BAKE=1). It (1) proves the image contains the software stack and NO
# secret or instance-specific state, then (2) strips per-instance identity so
# the first boot from the AMI behaves exactly like a fresh Canonical boot.
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

fail() { echo "BAKE ABORT: $*" >&2; exit 1; }

# Packer's shell provisioner runs as the SSH user (ubuntu) by default, which
# would fail confusingly later on the apt locks. Fail fast and say why.
if [ "$(id -u)" -ne 0 ]; then
  fail "cleanup.sh must run as root — Packer: upload it, then 'sudo bash <path>'"
fi

# ---------------------------------------------------------------------------
# 1. The software stack must be present
# ---------------------------------------------------------------------------
for f in \
  /usr/local/bin/aws \
  /usr/local/bin/hermes \
  /usr/local/bin/node \
  /usr/local/bin/npm \
  /usr/local/bin/hermes-spot-handler \
  /usr/local/bin/hermes-postman-mcp \
  /usr/local/bin/hermes-plane-mcp \
  /usr/local/bin/session-manager-plugin \
  /usr/bin/tailscale \
  /home/ubuntu/.hermes/hermes-agent \
  /home/ubuntu/.hermes/hermes-agent/hermes_cli/web_dist/index.html; do
  if [ ! -e "$f" ]; then fail "expected $f in the image but it is missing"; fi
done

# The checkout must actually run — the installer is allowed to warn, not to
# leave a half-built tree behind.
timeout 180 sudo -iu ubuntu /home/ubuntu/.local/bin/hermes --version \
  || fail "hermes --version failed in the baked image"

# ---------------------------------------------------------------------------
# 2. No secret and no instance-specific state may be baked in
# ---------------------------------------------------------------------------
# The install root ships a *template* .env (every credential commented out) and
# the example config.yaml. A live value here means a secret got into the image.
if grep -nE '^[[:space:]]*[A-Za-z0-9_]*(API_KEY|TOKEN|PASSWORD|SECRET|PRIVATE_KEY)[A-Za-z0-9_]*[[:space:]]*=[[:space:]]*[^[:space:]]' \
     /home/ubuntu/.hermes/.env 2>/dev/null; then
  fail "credential-looking value in /home/ubuntu/.hermes/.env"
fi
if grep -nE '^[[:space:]]*api_key:[[:space:]]*[^[:space:]]' \
     /home/ubuntu/.hermes/config.yaml 2>/dev/null; then
  fail "api_key value in /home/ubuntu/.hermes/config.yaml"
fi

# Nothing from the boot path (Phase 1-4 config) may be present: its presence
# would mean bake mode fell through into the instance-configuration code.
for f in \
  /etc/wireguard/wg0.conf \
  /etc/aws/config \
  /usr/local/bin/atreya-dev-creds \
  /usr/local/bin/hermes-wireguard-restore \
  /usr/local/bin/hermes-shutdown \
  /etc/systemd/system/hermes-wireguard-restore.service \
  /etc/systemd/system/hermes-spot-handler.service \
  /etc/systemd/system/hermes-dashboard.service \
  /etc/systemd/system/hermes-gateway.service \
  /data/hermes/hermes-home; do
  if [ -e "$f" ]; then fail "$f is baked into the image (bake mode ran the boot path)"; fi
done

# ---------------------------------------------------------------------------
# 3. Strip per-instance identity and transient state
# ---------------------------------------------------------------------------
apt-get clean
rm -rf /var/lib/apt/lists/*

# Build-time leftovers from the Hermes installer.
rm -f /home/ubuntu/.hermes/.hermes-update-in-progress.lock
rm -rf /home/ubuntu/.hermes/logs/* /home/ubuntu/.hermes/sessions/* \
       /home/ubuntu/.hermes/memories/* /home/ubuntu/.hermes/cache/*

find /var/log -type f -exec truncate -s 0 {} + 2>/dev/null || true
rm -f /home/ubuntu/.bash_history /root/.bash_history
# This script lives outside /tmp precisely so the wipe below cannot unlink it
# mid-run; remove it explicitly instead.
rm -rf /tmp/* /var/tmp/*
rm -f /home/ubuntu/hermes_cleanup.sh

# cloud-init: make the first boot from the AMI a clean, full first boot.
cloud-init clean --logs --seed --machine-id

# SSH host keys and the builder's temporary key must not survive into the AMI;
# cloud-init regenerates host keys (ssh_deletekeys defaults to true) on boot.
rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
rm -f /home/ubuntu/.ssh/authorized_keys /root/.ssh/authorized_keys

sync

echo "hermes AMI cleanup complete"
