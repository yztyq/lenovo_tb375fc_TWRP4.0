#!/bin/bash
# 把「本次打包好的 recovery 段」写进 lenovocust 镜像的 /TWRP-1/tools/overlay_seg_229912.bin。
# 这个段是“安装 TWRP”写回 vendor_boot 用的，若不同步，点一次“安装 TWRP”就会把旧段
# （旧脚本 / 旧救援逻辑）写回 vendor_boot。
#
# 2026-12-25 起本脚本不再往 /cust/TWRP-1/extra/system/bin/nf 写 nf 脚本：
#   vendor_boot 的 recovery 段里那份（recovery/root/system/bin/nf/）是唯一来源，
#   /cust 里再放一份没有任何加载方（recovery 二进制里没有 /cust overlay 逻辑），
#   只会让人误以为改 cust 就能改设备。第 3 个参数保留但已不使用。
#
# 用法:
#   merge_lenovocust.sh <base.img> <seg.bin> [忽略] [out.img]
# 例:
#   merge_lenovocust.sh ~/lcust/lenovocust-20261201-1807.img ~/lcust/seg_175155.bin
set -e

BASE=$1
SEG=$2
OUT=${4:-$HOME/lcust/lenovocust-$(date +%Y%m%d-%H%M%S).img}
[ -f "$BASE" ] || { echo "base 不存在: $BASE"; exit 1; }
[ -f "$SEG" ]  || { echo "段不存在: $SEG"; exit 1; }

cp -f "$BASE" "$OUT"
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
CMD="$TMPD/dbg.cmd"
: > "$CMD"

echo "rm /TWRP-1/tools/overlay_seg_229912.bin" >> "$CMD"
echo "write $SEG /TWRP-1/tools/overlay_seg_229912.bin" >> "$CMD"
echo "sif /TWRP-1/tools/overlay_seg_229912.bin mode 0100644" >> "$CMD"
echo "sif /TWRP-1/tools/overlay_seg_229912.bin uid 0" >> "$CMD"
echo "sif /TWRP-1/tools/overlay_seg_229912.bin gid 0" >> "$CMD"

debugfs -w -f "$CMD" "$OUT" >/dev/null 2>&1 || true
e2fsck -fn "$OUT" >/dev/null 2>&1 || { echo "文件系统检查有报错，产物不要用"; e2fsck -fn "$OUT" | tail -5; exit 2; }

echo "输出 : $OUT"
echo "大小 : $(stat -c%s "$OUT") B"
echo "md5  : $(md5sum "$OUT" | cut -d' ' -f1)"
echo "段   : $(md5sum "$SEG" | cut -d' ' -f1)  ($(stat -c%s "$SEG") B)"
echo "nf   : 不写 cust（脚本只在 vendor_boot 的 recovery 段）"
