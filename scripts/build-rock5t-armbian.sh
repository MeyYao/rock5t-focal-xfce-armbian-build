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
  echo "ERROR: This script expects a native arm64 host. Got: ${HOST_ARCH}" >&2
  exit 3
fi

if [[ ! -d armbian-build ]]; then
  git clone --depth 1 --branch v26.11.0-trunk.111 \
    https://github.com/armbian/build.git armbian-build
fi
cd armbian-build

echo "== Build parameters =="
printf 'BOARD=%s BRANCH=%s RELEASE=%s DESKTOP_ENVIRONMENT=%s DESKTOP_TIER=%s\n' \
  "$BOARD" "$BRANCH" "$RELEASE" "$DESKTOP_ENVIRONMENT" "$DESKTOP_TIER"

# -----------------------------------------------------------------
# 关键修复：确保 lib.config 不存在（否则 Armbian 会直接报错退出）
# -----------------------------------------------------------------
rm -f userpatches/lib.config

# -----------------------------------------------------------------
# 通过扩展在 post_aggregate_packages 阶段移除缺失的字体包引用
# 该钩子在软件包列表聚合后、实际安装前执行，是修改列表的最后时机
# -----------------------------------------------------------------
mkdir -p userpatches/extensions
cat > userpatches/extensions/remove-missing-font.sh <<'EXTEOF'
#!/usr/bin/env bash
set -e

function post_aggregate_packages__remove_nerd_font() {
  display_alert "Removing fonts-jetbrains-mono-nerd from configng" "not available in jammy" "info"
  if [[ -d "${SRC}/armbian-configng" ]]; then
    grep -rl "fonts-jetbrains-mono-nerd" "${SRC}/armbian-configng" 2>/dev/null | while read -r f; do
      echo "Patching: $f"
      sed -i '/fonts-jetbrains-mono-nerd/d' "$f"
    done
  fi
}
EXTEOF
chmod +x userpatches/extensions/remove-missing-font.sh

# -----------------------------------------------------------------
# 保留原有的 Nerd Font 手动安装钩子（在 rootfs 阶段兜底安装字体文件）
# -----------------------------------------------------------------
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
# 删除冲突的内核补丁（按实际路径查找，不硬编码目录）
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
# 原生 arm64 构建，通过 ENABLE_EXTENSIONS 启用两个扩展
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
  COMPRESS_OUTPUTIMAGE=sha,gpg,img,xz \
  ENABLE_EXTENSIONS="remove-missing-font install-nerd-font"

# -----------------------------------------------------------------
# 复制最终产物
# -----------------------------------------------------------------
mkdir -p ../artifacts
find output/images -maxdepth 1 -type f \
  \( -name '*.img' -o -name '*.img.xz' -o -name '*.sha' -o -name '*.sha256' -o -name '*.txt' \) \
  -print -exec cp -v {} ../artifacts/ \;

echo "== Artifacts =="
ls -lh ../artifacts/ 2>/dev/null || true
