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

# ---------------------------------------------------------------
# 修复 1：通过扩展钩子手动安装 Nerd Font（jammy 源中不存在该包）
# 钩子在 rootfs 软件包安装完成后、服务启用前运行，
# 可直接操作 ${SDCARD}，无需依赖 apt
# ---------------------------------------------------------------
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

# 兜底：若配置文件中仍残留字体包引用，一并移除
FONT_REFS="$(grep -rl "fonts-jetbrains-mono-nerd" . \
  --include='*.yaml' --include='*.yml' --include='*.conf' --include='*.sh' \
  2>/dev/null || true)"
if [[ -n "$FONT_REFS" ]]; then
  echo "$FONT_REFS" | while read -r file; do
    echo "Removing missing package reference from: $file"
    sed -i '/fonts-jetbrains-mono-nerd/d' "$file"
  done
fi

# ---------------------------------------------------------------
# 修复 2：按实际路径删除冲突的内核补丁（不硬编码目录）
# ---------------------------------------------------------------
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

# ---------------------------------------------------------------
# 执行构建：不再设置 PREFER_DOCKER=no，让 Armbian 使用 Docker
# SET_OWNER_TO_UID 确保容器内生成的文件归属 runner 用户
# ---------------------------------------------------------------
SET_OWNER_TO_UID="$(id -u)" ./compile.sh \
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

mkdir -p ../artifacts
find output/images -maxdepth 1 -type f \
  \( -name '*.img' -o -name '*.img.xz' -o -name '*.sha' -o -name '*.sha256' -o -name '*.txt' \) \
  -print -exec cp -v {} ../artifacts/ \;
