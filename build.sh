#!/bin/bash
set -e

ARCH=arm64
LLVM=1
JOBS=${JOBS:-$(nproc)}
OUT=out
CLANG_DIR=${CLANG_DIR:-${CLANG_BIN}}
MODULES_OUT=modules_out

[ -n "$CLANG_DIR" ] || { echo "[ERROR] CLANG_DIR not set"; exit 1; }
export PATH=${CLANG_DIR}:${PATH}
export CCACHE_DIR="$HOME/.ccache" CCACHE_COMPILERCHECK=content

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
log() { echo -e "${GREEN}[BUILD]${NC} $1"; }
err() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# ---- Version ----
if [ -z "$VERSION" ]; then
    DATE=$(date +%y%m%d)
    TYPE=${BUILD_TYPE:-Test}
    case "$TYPE" in Release|Test|Dev) ;; *) TYPE=Test ;; esac
    VERSION="KylinKernel-${DATE}-${TYPE}"
fi
# 防止 sed 注入
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || err "Invalid VERSION: $VERSION"

sed -i "s/^EXTRAVERSION.*/EXTRAVERSION = -${VERSION}/" Makefile
log "Version: ${VERSION}"

# ---- Config ----
log "Config..."
make O=$OUT ARCH=$ARCH LLVM=1 gki_defconfig

# kconfig_override fragment（可选，放仓库根目录）
if [ -f kconfig_override ]; then
    log "Merging kconfig_override:"
    sed 's/^/    /' kconfig_override
    scripts/kconfig/merge_config.sh -m -O $OUT \
        arch/arm64/configs/gki_defconfig kconfig_override >/dev/null
    make O=$OUT ARCH=$ARCH LLVM=1 olddefconfig
fi

# ---- LTO ----
LTO_MODE=${LTO_MODE:-thin}
case "$LTO_MODE" in
    thin) log "LTO: ThinLTO (default)" ;;
    full)
        log "LTO: FULL (CONFIG_LTO_CLANG_FULL=y) - link peak RAM 20-30GB+"
        scripts/config --file $OUT/.config -d LTO_CLANG_THIN -e LTO_CLANG_FULL
        make O=$OUT ARCH=$ARCH LLVM=1 olddefconfig
        grep -q '^CONFIG_LTO_CLANG_FULL=y' $OUT/.config \
            || err "Failed to enable CONFIG_LTO_CLANG_FULL"
        ;;
    *) err "Invalid LTO mode '$LTO_MODE'" ;;
esac

# ---- O3 ----
CFLAGS_EXTRA=
if [ "$ENABLE_O3" = "1" ]; then
    log "Optimization: -O3 enabled (via KCFLAGS)"
    CFLAGS_EXTRA="KCFLAGS=-O3"
fi

# ---- Build ----
log "Building kernel -j${JOBS}..."
make O=$OUT ARCH=$ARCH LLVM=1 $CFLAGS_EXTRA -j"${JOBS}" Image modules \
    CC="ccache clang"

# ---- Collect modules (去重防覆盖) ----
log "Collecting modules..."
rm -rf ${MODULES_OUT}; mkdir -p ${MODULES_OUT}
find ${OUT} -name "*.ko" | sort -u | while read -r ko; do
    rel="${ko#"${OUT}"/}"; rel="${rel//\//_}"
    cp "$ko" "${MODULES_OUT}/${rel}"
done
# out-of-tree moon 模块（若在 out/ 下则 find 已覆盖）
if ls ${OUT}/drivers/moon/*.ko >/dev/null 2>&1; then
    cp ${OUT}/drivers/moon/*.ko ${MODULES_OUT}/
fi

log "Done!"
log "  Image:   ${OUT}/arch/arm64/boot/Image"
ls -lh ${MODULES_OUT}/

# 导出给 workflow 上传命名用
{
    echo "BUILD_DATE=$(date +%y%m%d)"
    echo "BUILD_TYPE=${TYPE:-Custom}"
} >> "$GITHUB_ENV"
