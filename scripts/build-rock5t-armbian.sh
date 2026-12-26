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

KERNEL_BARE_TREE="cache/git-bare/shallow-kernel-6.1"
KERNEL_SHALLOW_BRANCH="rk-6.1-rkr7.2"

if [[ "$BOARD" != "rock-5t" ]]; then
  echo "Refusing to build non-ROCK-5T board: $BOARD" >&2
  exit 2
fi

HOST_ARCH="$(uname -m)"
echo "== Host architecture: ${HOST_ARCH} =="
if [[ "$HOST_ARCH" != "aarch64" && "$HOST_ARCH" != "arm64" ]]; then
  echo "ERROR: This script expects a native arm64 host (use ubuntu-24.04-arm runner). Got: ${HOST_ARCH}" >&2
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
# 清理废弃配置/旧扩展
# -----------------------------------------------------------------
rm -f userpatches/lib.config
rm -f userpatches/extensions/remove-missing-font.sh \
      userpatches/extensions/install-nerd-font.sh

# -----------------------------------------------------------------
# 关键修复：jammy 源里没有 fonts-jetbrains-mono-nerd，但 armbian-config
# 自带的桌面 YAML 里列了它，`armbian-config --api module_desktops` 会报
# "Unable to locate package"。
# 注意：arman-configng 的本地 clone 只是给框架算缓存哈希用的，真正被
# 安装时读取的是 chroot 内 armbian-config 包中的 YAML。也没有现成钩子
# 夹在 apt install armbian-config 和 armbian-config 运行之间，所以这里
# 重定义 chroot_sdcard，在真正调用 armbian-config 装桌面前，把 chroot
# 内已安装 YAML 里的那一行删掉。
# 只新增/覆盖函数，不改动参与内核/U-Boot 哈希的钩子与框架文件。
# -----------------------------------------------------------------
mkdir -p userpatches/extensions
cat > userpatches/extensions/fix-jammy-nerd-font.sh <<'EXTEOF'
#!/usr/bin/env bash
# Workaround for missing fonts-jetbrains-mono-nerd on jammy.
if declare -F chroot_sdcard >/dev/null && ! declare -F armbian_orig_chroot_sdcard >/dev/null; then
	eval "$(declare -f chroot_sdcard | sed '1s/^chroot_sdcard/armbian_orig_chroot_sdcard/')"
fi

function chroot_sdcard() {
	if [[ "$*" == *"armbian-config --api module_desktops"* && -n "${SDCARD:-}" ]]; then
		display_alert "Patching desktop YAML for jammy" "removing fonts-jetbrains-mono-nerd" "info"
		local d f
		for d in "${SDCARD}/usr/share/armbian-config" "${SDCARD}/usr/lib/armbian-config"; do
			[[ -d "$d" ]] || continue
			while IFS= read -r f; do
				[[ -n "$f" ]] || continue
				if sed -i '/fonts-jetbrains-mono-nerd/d' "$f"; then
					display_alert "Patched package list" "$f" "info"
				fi
			done < <(grep -rl --binary-files=without-match "fonts-jetbrains-mono-nerd" "$d" 2>/dev/null || true)
		done
	fi
	armbian_orig_chroot_sdcard "$@"
}
EXTEOF
chmod +x userpatches/extensions/fix-jammy-nerd-font.sh

# -----------------------------------------------------------------
# 删除冲突的内核补丁（按文件名查找，避免硬编码目录）
# -----------------------------------------------------------------
echo "== Removing conflicting kernel patches =="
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

# -----------------------------------------------------------------
# 预先创建当前上游 tip 的浅层内核裸仓库，避免 Armbian 去 ghcr 拉旧的
# shallow tarball；旧浅仓库边界提交较老，后续 fetch 会补齐全部历史
# （900 万对象，非常慢）。这里 tip 与上游一致，后续 fetch 直接 up-to-date。
# -----------------------------------------------------------------
echo "== Preparing shallow kernel bare tree (branch: ${KERNEL_SHALLOW_BRANCH}) =="
if [[ ! -f "${KERNEL_BARE_TREE}/.git/armbian-bare-tree-done" ]]; then
  rm -rf "${KERNEL_BARE_TREE}" cache/git-bundles/kernel
  mkdir -p "$(dirname "${KERNEL_BARE_TREE}")"
  git clone --no-checkout --depth 1 --branch "${KERNEL_SHALLOW_BRANCH}" \
    https://github.com/armbian/linux-rockchip.git "${KERNEL_BARE_TREE}"
  git -C "${KERNEL_BARE_TREE}" branch master "${KERNEL_SHALLOW_BRANCH}"
  touch "${KERNEL_BARE_TREE}/.git/armbian-bare-tree-done"
fi
git -C "${KERNEL_BARE_TREE}" rev-parse --is-shallow-repository
git -C "${KERNEL_BARE_TREE}" rev-parse "${KERNEL_SHALLOW_BRANCH}"

echo "== Disk usage before build =="
df -h

# -----------------------------------------------------------------
# 原生 arm64 构建：以 root 跑并加 PREFER_DOCKER=no，避免 Actions 上再拉
# armbian docker 镜像；CI 非交互环境下 root 不会卡倒计时。
# -----------------------------------------------------------------
echo "== Starting Armbian build =="
sudo -E ./compile.sh \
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
  ENABLE_EXTENSIONS="fix-jammy-nerd-font" \
  KERNEL_GIT=shallow \
  PREFER_DOCKER=no

# -----------------------------------------------------------------
# 复制最终产物
# -----------------------------------------------------------------
mkdir -p ../artifacts
find output/images -maxdepth 1 -type f \
  $ -name '*.img' -o -name '*.img.xz' -o -name '*.img.gz' -o -name '*.sha' \
     -o -name '*.sha256' -o -name '*.gpg' -o -name '*.asc' -o -name '*.txt' $ \
  -print -exec cp -v {} ../artifacts/ \;

echo "== Artifacts =="
ls -lh ../artifacts/ 2>/dev/null || true
