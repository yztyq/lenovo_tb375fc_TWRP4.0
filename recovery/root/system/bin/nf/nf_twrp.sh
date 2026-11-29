#!/system/bin/sh
# nf_twrp.sh —— 把本 TWRP 写进两个 vendor_boot 槽（重启切槽仍然有 TWRP）
#
# 流程：
#   1. 用当前槽 vendor_boot 当 base（platform / dtb 本来就是官方的）
#   2. 调 nf_vb_patch.sh 拼一次镜像并自校验
#   3. 校验通过才写 vendor_boot_a 和 vendor_boot_b，两槽都回读 md5
#   4. 任意一步失败立刻停，绝不带着坏镜像写第二个槽
#
# 用法:
#   nf_twrp.sh            # 演练：只拼装 + 校验，不写
#   nf_twrp.sh --write    # 真写两个槽
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

WRITE=0
[ "$1" = "--write" ] && WRITE=1

SEG=${NF_SEG:-/cust/TWRP-1/tools/overlay_seg_229912.bin}
IMG=/tmp/nf_twrp_both.img

nf_say "== 1/4 拼装（base = 当前槽 vendor_boot）"
sh "$NF/nf_vb_patch.sh" --out "$IMG" --seg "$SEG" || nf_die "拼装/自校验失败，已中止"
[ -f "$IMG" ] || nf_die "没有产出 $IMG"
MD=$(nf_md5 "$IMG")

for s in a b; do
    TGT=$(nf_byname "vendor_boot_$s")
    if [ ! -b "$TGT" ]; then
        nf_say "[跳过] 没有分区 vendor_boot_$s"
        continue
    fi
    CAP=$(nf_size "$TGT")
    if ! nf_ge "$CAP" 67108864; then
        nf_say "[跳过] vendor_boot_$s 只有 $CAP B，装不下"
        continue
    fi
    if [ "$WRITE" -eq 0 ]; then
        nf_say "[演练] 将写入 vendor_boot_$s（$CAP B）"
        continue
    fi
    nf_say "== 写入 vendor_boot_$s"
    dd if="$IMG" of="$TGT" bs=4096 conv=fsync 2>/dev/null || nf_die "写 vendor_boot_$s 失败"
    sync
    RB=$(dd if="$TGT" bs=1 count=67108864 2>/dev/null | md5sum | cut -d' ' -f1)
    if [ "$RB" != "$MD" ]; then
        nf_die "vendor_boot_$s 回读不一致（$RB != $MD），立刻停手，不要写另一槽"
    fi
    nf_say "   回读一致 $RB"
done

if [ "$WRITE" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] 镜像 md5 $MD；确认无误后点“安装 TWRP”的写盘模式"
else
    nf_say ""
    nf_say "完成：两个槽都是本 TWRP（md5 $MD）"
fi
exit 0
