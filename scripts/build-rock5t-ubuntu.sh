#!/usr/bin/env bash
set -euo pipefail

STAGE=""
SUITE="jammy"
FLAVOR="desktop"
UPSTREAM_DIR=""

usage() {
  cat <<'EOF'
Usage: scripts/build-rock5t-ubuntu.sh --stage <rootfs|kernel|image> [options]

Options:
  --stage STAGE          Build stage: rootfs, kernel, or image
  --suite SUITE          Ubuntu suite: jammy (22.04) or noble (24.04)
  --flavor FLAVOR        Image flavor: server or desktop
  --upstream-dir DIR     Path to Lemon1151/ubuntu-rockchip checkout
  -h, --help             Show this help
EOF
}

log() {
  printf '\n==> %s\n' "$*"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stage)
      STAGE="${2:-}"
      shift 2
      ;;
    --suite)
      SUITE="${2:-}"
      shift 2
      ;;
    --flavor)
      FLAVOR="${2:-}"
      shift 2
      ;;
    --upstream-dir)
      UPSTREAM_DIR="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$STAGE" in
  rootfs|kernel|image) ;;
  *)
    echo "Invalid or missing --stage: $STAGE" >&2
    usage >&2
    exit 2
    ;;
esac

case "$SUITE" in
  jammy|noble) ;;
  *)
    echo "Unsupported --suite: $SUITE (expected jammy or noble)" >&2
    exit 2
    ;;
esac

case "$FLAVOR" in
  server|desktop) ;;
  *)
    echo "Unsupported --flavor: $FLAVOR (expected server or desktop)" >&2
    exit 2
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "$UPSTREAM_DIR" ]]; then
  UPSTREAM_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/upstream"
fi

if [[ ! -f "$UPSTREAM_DIR/build.sh" ]]; then
  echo "Upstream build.sh not found at: $UPSTREAM_DIR/build.sh" >&2
  echo "Clone Lemon1151/ubuntu-rockchip there, or pass --upstream-dir." >&2
  exit 1
fi

UPSTREAM_DIR="$(cd "$UPSTREAM_DIR" && pwd)"

install_dependencies() {
  log "Installing build dependencies"
  export DEBIAN_FRONTEND=noninteractive
  sudo apt-get update
  sudo apt-get purge -y needrestart >/dev/null 2>&1 || true
  sudo apt-get install -y --no-install-recommends \
    build-essential gcc-aarch64-linux-gnu bison \
    qemu-user-static qemu-system-arm qemu-efi u-boot-tools binfmt-support \
    debootstrap flex libssl-dev bc rsync kmod cpio xz-utils fakeroot parted \
    udev dosfstools uuid-runtime git-lfs device-tree-compiler \
    python2 python3 python-is-python3 fdisk debhelper \
    python3-pyelftools python3-setuptools python3-distutils \
    python3-pkg-resources swig libfdt-dev libpython3-dev \
    libelf-dev dwarves dctrl-tools
}

install_dependencies

cd "$UPSTREAM_DIR"
case "$STAGE" in
  rootfs)
    log "Building Ubuntu $SUITE $FLAVOR rootfs from $UPSTREAM_DIR"
    BUILD_ARGS=(--suite="$SUITE" --flavor="$FLAVOR" --rootfs-only)
    ;;
  kernel)
    log "Building Ubuntu $SUITE Rockchip kernel from $UPSTREAM_DIR"
    BUILD_ARGS=(--suite="$SUITE" --kernel-only)
    ;;
  image)
    log "Building ROCK 5T Ubuntu $SUITE $FLAVOR image from $UPSTREAM_DIR"
    BUILD_ARGS=(--board=rock-5t --suite="$SUITE" --flavor="$FLAVOR")
    ;;
esac

if [[ "$(id -u)" -eq 0 ]]; then
  ./build.sh "${BUILD_ARGS[@]}"
else
  sudo ./build.sh "${BUILD_ARGS[@]}"
fi

case "$STAGE" in
  rootfs)
    log "Rootfs output"
    ls -lh build/ubuntu-*-"$FLAVOR"-arm64.rootfs.tar.xz
    ;;
  kernel)
    log "Kernel packages"
    ls -lh build/linux-*.deb
    ;;
  image)
    log "Final image"
    ls -lh images/ubuntu-*-"$FLAVOR"-arm64-rock-5t.img.xz*
    ;;
esac
