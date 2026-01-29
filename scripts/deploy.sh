#!/usr/bin/env bash
set -euo pipefail

REMOTE_HOST="${1:?Usage: $0 <user@remote-host>}"
REMOTE_DIR="/tmp/pxe-recovery"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BOLD='\033[1m'
GREEN='\033[1;32m'
CYAN='\033[1;36m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
RESET='\033[0m'

msg()  { echo -e "${GREEN}==>${RESET}${BOLD} $1${RESET}"; }
info() { echo -e "${CYAN}   $1${RESET}"; }
warn() { echo -e "${YELLOW}   $1${RESET}"; }
err()  { echo -e "${RED}ERROR:${RESET}${BOLD} $1${RESET}" >&2; }

SSH_CONTROL="/tmp/ssh-deploy-$$"
SSH_OPTS="-o StrictHostKeyChecking=accept-new -o ControlPath=${SSH_CONTROL} -o ControlMaster=auto -o ControlPersist=yes"

cleanup() {
  ssh -o ControlPath="${SSH_CONTROL}" -O exit "${REMOTE_HOST}" 2>/dev/null || true
}
trap cleanup EXIT

msg "Authenticating to ${REMOTE_HOST}..."
ssh -t ${SSH_OPTS} "${REMOTE_HOST}" true

msg "Syncing flake to ${REMOTE_HOST}:${REMOTE_DIR}/"
ssh ${SSH_OPTS} "${REMOTE_HOST}" "rm -rf ${REMOTE_DIR} && mkdir -p ${REMOTE_DIR}"
tar -C "${PROJECT_DIR}" --exclude='.jj' --exclude='.claude' --exclude='result' --no-xattrs -cf - . \
  | ssh ${SSH_OPTS} "${REMOTE_HOST}" "tar -C ${REMOTE_DIR} -xf -"

msg "Uploading remote scripts..."
ssh ${SSH_OPTS} "${REMOTE_HOST}" "cat > ${REMOTE_DIR}/build.sh" <<'BUILD_EOF'
set -euo pipefail
cd /tmp/pxe-recovery

sudo docker run --rm \
  -v nix-store:/nix \
  -v "$(pwd)":/work \
  nixos/nix \
  sh -c '
    git config --global --add safe.directory /work
    cd /work
    nix --extra-experimental-features "nix-command flakes" \
      build .#packages.x86_64-linux.netboot -o /tmp/result --no-link
    RESULT=$(nix --extra-experimental-features "nix-command flakes" \
      path-info .#packages.x86_64-linux.netboot)
    mkdir -p output
    cp -L "$RESULT/bzImage" output/bzImage
    cp -L "$RESULT/initrd" output/initrd
    cp "$RESULT/cmdline" output/cmdline
  '

echo -e '\033[1;32m==>\033[0m\033[1m Build complete. Artifacts:\033[0m'
ls -lh output/
echo -e "\033[1;36m   Kernel cmdline: $(cat output/cmdline)\033[0m"
BUILD_EOF

ssh ${SSH_OPTS} "${REMOTE_HOST}" "cat > ${REMOTE_DIR}/serve.sh" <<'SERVE_EOF'
set -euo pipefail
cd /tmp/pxe-recovery

CMDLINE="$(cat output/cmdline)"

exec sudo docker run --rm --net=host \
  -v "$(pwd)/output":/image:ro \
  pixiecore/pixiecore \
  boot /image/bzImage /image/initrd \
  --cmdline "$CMDLINE" \
  --dhcp-no-bind \
  --debug \
  --status-port 64172
SERVE_EOF

msg "Building netboot artifacts inside Docker on ${REMOTE_HOST}..."
ssh -t ${SSH_OPTS} "${REMOTE_HOST}" "bash --login ${REMOTE_DIR}/build.sh"

msg "Starting Pixiecore on ${REMOTE_HOST}..."
info "Press Ctrl+C to stop."
ssh -t ${SSH_OPTS} "${REMOTE_HOST}" "bash --login ${REMOTE_DIR}/serve.sh"
