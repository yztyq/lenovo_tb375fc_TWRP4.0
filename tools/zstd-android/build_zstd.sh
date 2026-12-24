#!/usr/bin/env bash
# 交叉编译静态 aarch64 的 zstd CLI。
#
# 为什么要这个二进制：
#   TB375FC 的 vendor_boot(recovery 分片) 是 4 字节 0x00 + zstd 帧压的 cpio，
#   而树里带的两个 magiskboot（cust/TWRP-1/extra/system/bin/magiskboot 与
#   recovery/root/system/bin/nf/magisk/magiskboot）都只认 gz/lzma/xz/bz2/lz4/lzo，
#   不带 zstd。TWRP 里要「改补丁级 → 重打 vendor_boot」，就必须有一个能解/压
#   zstd 的工具，所以在 CI 现场编一个静态 aarch64 zstd 塞进 ramdisk。
#
# 用法：
#   bash build_zstd.sh <输出目录>
# 环境变量：
#   ZSTD_VERSION  默认 1.5.6
#   CROSS_CC      默认 aarch64-linux-gnu-gcc
#   WORK_DIR      默认 /tmp/zstd-build（CI 里可复用缓存）
set -euo pipefail

VERSION="${ZSTD_VERSION:-1.5.6}"
# 默认走交叉编译；在 aarch64 的 runner 上（ubuntu-24.04-arm）直接本机编译更省事
if [ -z "${CROSS_CC:-}" ] && [ "$(uname -m)" = "aarch64" ]; then
  CC="${CC_OVERRIDE:-cc}"
  AR="${AR_OVERRIDE:-ar}"
else
  CC="${CROSS_CC:-aarch64-linux-gnu-gcc}"
  AR="${CROSS_AR:-aarch64-linux-gnu-ar}"
fi
WORK="${WORK_DIR:-/tmp/zstd-build}"
OUT_DIR="${1:-$PWD}"

SRC_TGZ="$WORK/zstd-$VERSION.tar.gz"
SRC="$WORK/zstd-$VERSION"

mkdir -p "$WORK" "$OUT_DIR"
# 后面会 cd 到源码目录，输出目录必须先转成绝对路径（否则 cp 到 out/zstd 会找不到）
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

command -v "$CC" >/dev/null 2>&1 || { echo "找不到交叉编译器 $CC"; exit 2; }

if [ ! -d "$SRC" ]; then
  if [ ! -s "$SRC_TGZ" ]; then
    echo "== 下载 zstd $VERSION =="
    curl -sSL --retry 3 --connect-timeout 20 -o "$SRC_TGZ" \
      "https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v$VERSION"
  fi
  echo "== 解包 =="
  rm -rf "$SRC"; mkdir -p "$SRC"
  tar xf "$SRC_TGZ" -C "$SRC" --strip-components=1
fi

cd "$SRC"
NPROC="$(nproc 2>/dev/null || echo 4)"
MORE="-DZSTD_LEGACY_SUPPORT=0"

echo "== 编译 libzstd.a =="
make -C lib -j"$NPROC" libzstd.a CC="$CC" AR="$AR" MOREFLAGS="$MORE"

echo "== 编译 zstd CLI（静态）=="
make -C programs -j"$NPROC" zstd CC="$CC" AR="$AR" MOREFLAGS="$MORE" LDFLAGS="-static"

BIN="programs/zstd"
[ -f "$BIN" ] || { echo "编译产物不存在：$BIN"; exit 3; }

cp "$BIN" "$OUT_DIR/zstd"
chmod 0755 "$OUT_DIR/zstd"

echo "== 校验 =="
file "$OUT_DIR/zstd"
if file "$OUT_DIR/zstd" | grep -qi 'dynamically linked'; then
  echo "产物是动态链接，Android 上跑不起来"; exit 4
fi
LIST="$(readelf -d "$OUT_DIR/zstd" 2>/dev/null | grep -c NEEDED || true)"
echo "NEEDED 条数: ${LIST:-0}"
echo "大小: $(stat -c%s "$OUT_DIR/zstd") B  md5: $(md5sum "$OUT_DIR/zstd" | cut -d' ' -f1)"
echo "输出: $OUT_DIR/zstd"