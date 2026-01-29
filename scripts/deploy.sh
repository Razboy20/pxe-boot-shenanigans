#!/usr/bin/env bash
set -euo pipefail

REMOTE_HOST="${1:?Usage: $0 <user@remote-host>}"
REMOTE_DIR="/volume1/homes/razboy20/pxe-recovery"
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

format_bytes() {
  local bytes=$1
  if [ "$bytes" -ge 1073741824 ]; then
    printf '%.1fG' "$(echo "$bytes / 1073741824" | bc -l)"
  elif [ "$bytes" -ge 1048576 ]; then
    printf '%.1fM' "$(echo "$bytes / 1048576" | bc -l)"
  elif [ "$bytes" -ge 1024 ]; then
    printf '%.1fK' "$(echo "$bytes / 1024" | bc -l)"
  else
    printf '%dB' "$bytes"
  fi
}

SSH_CONTROL="/tmp/ssh-deploy-$$"
SSH_OPTS="-o StrictHostKeyChecking=accept-new -o ControlPath=${SSH_CONTROL} -o ControlMaster=auto -o ControlPersist=yes"
CACHE_DIR="${HOME}/.cache/pxe-deploy"
mkdir -p "$CACHE_DIR"

cleanup() {
  ssh -o ControlPath="${SSH_CONTROL}" -O exit "${REMOTE_HOST}" 2>/dev/null || true
}
trap cleanup EXIT

msg "Authenticating to ${REMOTE_HOST}..."
ssh ${SSH_OPTS} "${REMOTE_HOST}" true

# Hash project source to detect changes
SOURCE_HASH=$(tar -C "${PROJECT_DIR}" --exclude='.jj' --exclude='.claude' --exclude='result' --exclude='scripts' --no-xattrs -cf - . 2>/dev/null | shasum -a 256 | cut -d' ' -f1)
CACHED_TAR="${CACHE_DIR}/${SOURCE_HASH}.tar"

if [ -f "$CACHED_TAR" ]; then
  info "Source unchanged, using cached build (${SOURCE_HASH:0:8})"
else
  msg "Building netboot artifacts locally (Rosetta x86_64)..."
  ARTIFACTS_TAR=$(mktemp)
  docker run --rm --platform linux/amd64 \
    --security-opt seccomp=unconfined \
    -v nix-store-amd64:/nix \
    -v "${PROJECT_DIR}":/work:ro \
    -e NIX_CONFIG=$'sandbox = false\nfilter-syscalls = false\nextra-experimental-features = nix-command flakes' \
    nixos/nix \
    sh -c '
      git config --global --add safe.directory /work
      cd /work
      nix build .#packages.x86_64-linux.netboot -o /tmp/result
      RESULT=$(readlink -f /tmp/result)
      mkdir -p /tmp/output
      cp -L "$RESULT/bzImage" /tmp/output/bzImage
      cp -L "$RESULT/initrd" /tmp/output/initrd
      cp "$RESULT/cmdline" /tmp/output/cmdline
      chmod 644 /tmp/output/*
      echo "Build complete. Artifacts:" >&2
      ls -lh /tmp/output/ >&2
      echo "Kernel cmdline: $(cat /tmp/output/cmdline)" >&2
      tar -cf - -C /tmp/output .
    ' > "$ARTIFACTS_TAR"

  # Evict old cached builds and store new one
  rm -f "$CACHE_DIR"/*.tar
  mv "$ARTIFACTS_TAR" "$CACHED_TAR"
fi

# Check if remote already has these artifacts
LOCAL_HASH=$(shasum -a 256 < "$CACHED_TAR" | cut -d' ' -f1)
REMOTE_HASH=$(ssh ${SSH_OPTS} "${REMOTE_HOST}" "cat ${REMOTE_DIR}/.artifact-hash 2>/dev/null" || true)

if [ "$LOCAL_HASH" = "$REMOTE_HASH" ]; then
  info "Artifacts already up to date on remote (${LOCAL_HASH:0:8})"
else
  TOTAL_BYTES=$(wc -c < "$CACHED_TAR" | tr -d ' ')
  msg "Uploading artifacts to ${REMOTE_HOST}... ($(format_bytes "$TOTAL_BYTES"))"
  perl -e '
    my $total = $ARGV[0];
    my ($sent, $w) = (0, 40);
    my ($green, $reset) = ("\033[1;32m", "\033[0m");
    binmode(STDERR, ":utf8");
    $| = 1;
    while (my $n = sysread(STDIN, my $buf, 131072)) {
      syswrite(STDOUT, $buf);
      $sent += $n;
      my $pct = int($sent * 100 / $total);
      my $filled = int($pct * $w / 100);
      my $bar = "\x{2588}" x $filled . "\x{2591}" x ($w - $filled);
      my $human = $sent >= 1048576 ? sprintf("%.1fM", $sent/1048576)
                : $sent >= 1024    ? sprintf("%.1fK", $sent/1024)
                : "${sent}B";
      printf STDERR "\r   ${green}%s${reset} %3d%% %s", $bar, $pct, $human;
    }
    my $h = $total >= 1048576 ? sprintf("%.1fM", $total/1048576) : sprintf("%.1fK", $total/1024);
    printf STDERR "\r   ${green}%s${reset} 100%% %s\n", "\x{2588}" x $w, $h;
  ' "$TOTAL_BYTES" < "$CACHED_TAR" \
    | ssh ${SSH_OPTS} "${REMOTE_HOST}" "rm -rf ${REMOTE_DIR}/output && mkdir -p ${REMOTE_DIR}/output && tar -C ${REMOTE_DIR}/output -xf -"
  ssh ${SSH_OPTS} "${REMOTE_HOST}" "echo '${LOCAL_HASH}' > ${REMOTE_DIR}/.artifact-hash"
fi

msg "Uploading serve script..."
ssh ${SSH_OPTS} "${REMOTE_HOST}" "cat > ${REMOTE_DIR}/serve.sh" <<SERVE_EOF
set -euo pipefail
cd ${REMOTE_DIR}

CMDLINE="\$(cat output/cmdline)"

exec sudo docker run --rm --net=host --platform linux/arm64 \
  -v "\$(pwd)/output":/image:ro \
  pixiecore/pixiecore:master \
  boot /image/bzImage /image/initrd \
  --cmdline "\$CMDLINE" \
  --port 8888 \
  --dhcp-no-bind \
  --debug \
  --status-port 64172
SERVE_EOF

msg "Starting Pixiecore on ${REMOTE_HOST}..."
info "Press Ctrl+C to stop."
ssh -t ${SSH_OPTS} "${REMOTE_HOST}" "bash --login ${REMOTE_DIR}/serve.sh"
