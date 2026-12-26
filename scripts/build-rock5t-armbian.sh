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
# 修复 1：移除 jammy 源中不存在的 fonts-jetbrains-mono-nerd
# 在整个构建树中搜索，避免因目录结构变化而漏掉
# ---------------------------------------------------------------
echo "== Searching fonts-jetbrains-mono-nerd across build tree =="
FONT_REFS="$(grep -rl "fonts-jetbrains-mono-nerd" . \
  --include='*.yaml' --include='*.yml' --include='*.conf' --include='*.sh' \
  2>/dev/null || true)"

if [[ -n "$FONT_REFS" ]]; then
  echo "$FONT_REFS" | while read -r file; do
    echo "Removing missing package from: $file"
    sed -i '/fonts-jetbrains-mono-nerd/d' "$file"
  done
else
  echo "Warning: fonts-jetbrains-mono-nerd not referenced in any config file"
fi

# 兜底：若构建树中没有任何引用但仍报错，说明来自 armbian/external 仓库，
# 在构建后通过 userpatches 钩子安装 Nerd Font（见下方 hook）
mkdir -p userpatches/hooks
cat > userpatches/hooks/install-nerd-font.sh <<'EOF'
#!/usr/bin/env bash
set -e
if ! dpkg -s fonts-jetbrains-mono-nerd >/dev/null 2>&1; then
  echo "[hook] Installing JetBrains Mono Nerd Font manually..."
  mkdir -p /usr/share/fonts/truetype/jetbrains-mono-nerd
  curl -fsSL https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/JetBrainsMono.tar.xz \
    | tar -xJ -C /usr/share/fonts/truetype/jetbrains-mono-nerd
  fc-cache -fv >/dev/null 2>&1 || true
fi
EOF
chmod +x userpatches/hooks/install-nerd-font.sh

# ---------------------------------------------------------------
# 修复 2：删除冲突的内核补丁（按实际路径查找，不硬编码目录）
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
# 执行构建
# ---------------------------------------------------------------
PREFER_DOCKER=no ./compile.sh \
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
