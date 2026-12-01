#!/bin/bash
# 把「本次打包好的 recovery 段」与「仓库里的 nf 脚本」写进 lenovocust 镜像。
# lenovocust 里的 /TWRP-1/tools/overlay_seg_229912.bin 是“安装 TWRP”写回 vendor_boot 用的段，
# 若不同步，点一次“安装 TWRP”就会把旧脚本（旧救援逻辑）写回 vendor_boot。
#
# 用法:
#   merge_lenovocust.sh <base.img> <seg.bin> [nf_dir] [out.img]
# 例:
#   merge_lenovocust.sh ~/lcust/lenovocust-20261201-1807.img ~/lcust/seg_175155.bin
set -e

BASE=$1
SEG=$2
NF=${3:-$HOME/twrp_repo/cust/TWRP-1/extra/system/bin/nf}
OUT=${4:-$HOME/lcust/lenovocust-$(date +%Y%m%d-%H%M%S).img}
[ -f "$BASE" ] || { echo "base 不存在: $BASE"; exit 1; }
[ -f "$SEG" ]  || { echo "段不存在: $SEG"; exit 1; }
[ -d "$NF" ]   || { echo "nf 目录不存在: $NF"; exit 1; }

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

for f in "$NF"/*.sh; do
    n=$(basename "$f")
    echo "rm /TWRP-1/extra/system/bin/nf/$n" >> "$CMD"
    echo "write $f /TWRP-1/extra/system/bin/nf/$n" >> "$CMD"
    echo "sif /TWRP-1/extra/system/bin/nf/$n mode 0100755" >> "$CMD"
    echo "sif /TWRP-1/extra/system/bin/nf/$n uid 0" >> "$CMD"
    echo "sif /TWRP-1/extra/system/bin/nf/$n gid 0" >> "$CMD"
done

debugfs -w -f "$CMD" "$OUT" >/dev/null 2>&1 || true
e2fsck -fn "$OUT" >/dev/null 2>&1 || { echo "文件系统检查有报错，产物不要用"; e2fsck -fn "$OUT" | tail -5; exit 2; }

echo "输出 : $OUT"
echo "大小 : $(stat -c%s "$OUT") B"
echo "md5  : $(md5sum "$OUT" | cut -d' ' -f1)"
echo "段   : $(md5sum "$SEG" | cut -d' ' -f1)  ($(stat -c%s "$SEG") B)"
echo "nf   : $(ls "$NF"/*.sh | wc -l) 个脚本"
