#!/usr/bin/env bash
set -euo pipefail

REMOTE_HOST="${1:?Usage: $0 <user@remote-host>}"
REMOTE_DIR="/tmp/pxe-recovery"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
SSH_OPTS="-o BatchMode=yes -o StrictHostKeyChecking=accept-new"

echo "==> Checking SSH connectivity to ${REMOTE_HOST}..."
if ! ssh ${SSH_OPTS} "${REMOTE_HOST}" true 2>/dev/null; then
  echo "ERROR: SSH to ${REMOTE_HOST} failed. Check your key agent and SSH config." >&2
  exit 1
fi

echo "==> Syncing flake to ${REMOTE_HOST}:${REMOTE_DIR}/"
ssh ${SSH_OPTS} "${REMOTE_HOST}" "rm -rf ${REMOTE_DIR} && mkdir -p ${REMOTE_DIR}"
tar -C "${PROJECT_DIR}" --exclude='.jj' --exclude='.claude' --exclude='result' --no-xattrs -cf - . \
  | ssh ${SSH_OPTS} "${REMOTE_HOST}" "tar -C ${REMOTE_DIR} -xf -"

echo "==> Building netboot artifacts inside Docker on ${REMOTE_HOST}..."
ssh ${SSH_OPTS} "${REMOTE_HOST}" bash --login -s <<'BUILD_EOF'
set -euo pipefail
cd /tmp/pxe-recovery

docker run --rm \
  -v nix-store:/nix \
  -v "$(pwd)":/work \
  nixos/nix \
  sh -c '
    cd /work
    nix --extra-experimental-features "nix-command flakes" \
      build .#netboot -o /tmp/result --no-link
    RESULT=$(nix --extra-experimental-features "nix-command flakes" \
      path-info .#netboot)
    mkdir -p output
    cp -L "$RESULT/bzImage" output/bzImage
    cp -L "$RESULT/initrd" output/initrd
    cp "$RESULT/cmdline" output/cmdline
  '

echo "==> Build complete. Artifacts:"
ls -lh output/
echo "Kernel cmdline: $(cat output/cmdline)"
BUILD_EOF

echo "==> Starting Pixiecore on ${REMOTE_HOST}..."
echo "    Press Ctrl+C to stop."
ssh -t ${SSH_OPTS} "${REMOTE_HOST}" bash --login -s <<'SERVE_EOF'
set -euo pipefail
cd /tmp/pxe-recovery

CMDLINE="$(cat output/cmdline)"

exec docker run --rm --net=host \
  -v "$(pwd)/output":/image:ro \
  pixiecore/pixiecore \
  boot /image/bzImage /image/initrd \
  --cmdline "$CMDLINE" \
  --dhcp-no-bind \
  --debug \
  --status-port 64172
SERVE_EOF
