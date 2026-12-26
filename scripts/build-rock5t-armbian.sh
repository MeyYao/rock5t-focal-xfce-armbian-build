#!/usr/bin/env bash
set -euo pipefail

BOARD="${BOARD:-rock-5t}"
BRANCH="${BRANCH:-vendor}"
RELEASE="${RELEASE:-jammy}"
BUILD_DESKTOP="${BUILD_DESKTOP:-yes}"
DESKTOP_ENVIRONMENT="${DESKTOP_ENVIRONMENT:-xfce}"
DESKTOP_TIER="${DESKTOP_TIER:-minimal}"
DESKTOP_ENVIRONMENT_CONFIG_NAME="${DESKTOP_ENVIRONMENT_CONFIG_NAME:-config_base}"
KERNEL_CONFIGURE="${KERNEL_CONFIGURE:-no}"
BUILD_MINIMAL="${BUILD_MINIMAL:-no}"

if [[ "$BOARD" != "rock-5t" ]]; then
  echo "Refusing to build non-ROCK-5T board: $BOARD" >&2
  exit 2
fi

HOST_ARCH="$(uname -m)"
echo "== Host architecture: ${HOST_ARCH} =="
if [[ "$HOST_ARCH" != "aarch64" && "$HOST_ARCH" != "arm64" ]]; then
  echo "ERROR: This script expects a native arm64 host (ubuntu-24.04-arm). Got: ${HOST_ARCH}" >&2
  echo "Use a native arm64 runner instead of QEMU emulation." >&2
  exit 3
fi

if [[ ! -d armbian-build ]]; then
  git clone --depth 1 --branch v26.11.0-trunk.111 \
    https://github.com/armbian/build.git armbian-build
fi
cd armbian-build

echo "== ROCK 5T board config =="
sed -n '1,80p' config/boards/rock-5t.conf

echo "== RK3588 family kernel source config =="
sed -n '17,45p' config/sources/families/rockchip-rk3588.conf

echo "== Build parameters =="
printf 'BOARD=%s\nBRANCH=%s\nRELEASE=%s\nBUILD_DESKTOP=%s\nDESKTOP_ENVIRONMENT=%s\nDESKTOP_TIER=%s\nDESKTOP_ENVIRONMENT_CONFIG_NAME=%s\nBUILD_MINIMAL=%s\nKERNEL_CONFIGURE=%s\n' \
  "$BOARD" "$BRANCH" "$RELEASE" "$BUILD_DESKTOP" "$DESKTOP_ENVIRONMENT" "$DESKTOP_TIER" "$DESKTOP_ENVIRONMENT_CONFIG_NAME" "$BUILD_MINIMAL" "$KERNEL_CONFIGURE"

# -----------------------------------------------------------------
# 修复 1：在 armbian-configng 拉取后移除 jammy 中不存在的字体包
# compile.sh 会在 do_main_configuration 阶段拉取 armbian-configng，
# 随后在 do_extra_configuration 阶段 source userpatches/lib.config。
# 因此把删除逻辑放在 lib.config 中，时机正好在根文件系统安装之前。
# -----------------------------------------------------------------
mkdir -p userpatches
cat > userpatches/lib.config <<'CONFIGEOF'
if [[ -d "${SRC}/armbian-configng" ]]; then
  grep -rl "fonts-jetbrains-mono-nerd" "${SRC}/armbian-configng" 2>/dev/null | while read -r f; do
    echo "Removing fonts-jetbrains-mono-nerd from: $f"
    sed -i '/^[[:space:]]*-[[:space:]]*fonts-jetbrains-mono-nerd[[:space:]]*$/d; s/fonts-jetbrains-mono-nerd//g' "$f"
  done
fi
CONFIGEOF

# -----------------------------------------------------------------
# 修复 2：扩展钩子，在 rootfs 阶段手动安装 Nerd Font
# -----------------------------------------------------------------
mkdir -p userpatches/extensions
cat > userpatches/extensions/install-nerd-font.sh <<'EXTEOF'
#!/usr/bin/env bash
set -e

function post_family_tweaks__install_nerd_font() {
  display_alert "Installing JetBrains Mono Nerd Font manually" "jammy source lacks the package" "info"
  local font_dir="${SDCARD}/usr/share/fonts/truetype/jetbrains-mono-nerd"
  mkdir -p "${font_dir}"
  curl -fsSL https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/JetBrainsMono.tar.xz \
    | tar -xJ -C "${font_dir}"
  chroot "${SDCARD}" fc-cache -fv >/dev/null 2>&1 || true
}
EXTEOF
chmod +x userpatches/extensions/install-nerd-font.sh

# -----------------------------------------------------------------
# 修复 3：按实际路径删除冲突的内核补丁
# -----------------------------------------------------------------
echo "== Searching conflict kernel patches =="
for pattern in \
  "001-hid-sony.patch" \
  "bluetooth-hci-quirk-v6.1-v6.15.patch" \
  "rk3528-rock-2a-run-the-SD-card-at-50-MHz.patch" \
  "rk3528-rock-2f-run-the-SD-card-at-50-MHz.patch"; do
  find patch userpatches -type f -name "$pattern" 2>/dev/null | while read -r p; do
    echo "Removing conflict patch: $p"
    rm -f "$p"
  done
done

echo "== Disk usage before build =="
df -h

# -----------------------------------------------------------------
# 原生 arm64 构建
# -----------------------------------------------------------------
./compile.sh \
  BOARD="$BOARD" \
  BRANCH="$BRANCH" \
  RELEASE="$RELEASE" \
  BUILD_DESKTOP="$BUILD_DESKTOP" \
  DESKTOP_ENVIRONMENT="$DESKTOP_ENVIRONMENT" \
  DESKTOP_TIER="$DESKTOP_TIER" \
  DESKTOP_ENVIRONMENT_CONFIG_NAME="$DESKTOP_ENVIRONMENT_CONFIG_NAME" \
  BUILD_MINIMAL="$BUILD_MINIMAL" \
  KERNEL_CONFIGURE="$KERNEL_CONFIGURE" \
  COMPRESS_OUTPUTIMAGE=sha,gpg,img,xz

# -----------------------------------------------------------------
# 复制最终产物
# -----------------------------------------------------------------
mkdir -p ../artifacts
find output/images -maxdepth 1 -type f \
  \( -name '*.img' -o -name '*.img.xz' -o -name '*.sha' -o -name '*.sha256' -o -name '*.txt' \) \
  -print -exec cp -v {} ../artifacts/ \;

echo "== Artifacts =="
ls -lh ../artifacts/ 2>/dev/null || true
