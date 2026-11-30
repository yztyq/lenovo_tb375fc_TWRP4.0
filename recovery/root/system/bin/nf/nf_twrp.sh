#!/system/bin/sh
# nf_twrp.sh —— 把本 TWRP 写进 vendor_boot 槽（可选 A / B / 两个槽）
#
# 流程：
#   1. 用当前槽 vendor_boot 当 base（platform / dtb 本来就是官方的）
#   2. 调 nf_vb_patch.sh 拼一次镜像并自校验
#   3. 校验通过才写目标槽，写完回读 md5
#   4. 任意一步失败立刻停，绝不带着坏镜像写第二个槽
#
# 用法:
#   nf_twrp.sh --slot a|b|both      # 默认 both
#   nf_twrp.sh --slot a             # 只写 A 槽（演练时不加 --write）
#   nf_twrp.sh --slot both --write  # 真写两个槽
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

SLOTS="both"; WRITE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --slot) SLOTS="$2"; shift ;;
        --write) WRITE=1 ;;
        a|b|both) SLOTS="$1" ;;
        *) nf_die "不认识的参数 $1" ;;
    esac
    shift
done

case "$SLOTS" in
    a) TARGETS="a" ;;
    b) TARGETS="b" ;;
    both) TARGETS="a b" ;;
    *) nf_die "--slot 只能是 a / b / both" ;;
esac

CUR=$(nf_slot)
SEG=${NF_SEG:-/cust/TWRP-1/tools/overlay_seg_229912.bin}
IMG=/tmp/nf_twrp_pick.$$.img

# 一次只允许跑一个：连点两次会让两个进程写同一个临时镜像，自校验必然对不上
LOCK=/tmp/nf_twrp.lock
if ! mkdir "$LOCK" 2>/dev/null; then
    nf_die "上一次“安装 TWRP”还在跑（$LOCK 存在），等它结束再点；确实卡死就先 rmdir $LOCK"
fi
cleanup() { rm -f "$IMG" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; }
trap cleanup 0

nf_cust_mount || nf_die "读不到 /cust/TWRP-1（lenovocust 没挂上），先解决挂载再装"

nf_say "== 当前槽 $CUR，目标槽: $TARGETS"
nf_say "== 1/3 拼装（base = 当前槽 vendor_boot 的官方 platform/dtb）"
sh "$NF/nf_vb_patch.sh" --out "$IMG" --seg "$SEG" || nf_die "拼装/自校验失败，已中止（没写任何分区）"
[ -f "$IMG" ] || nf_die "没有产出 $IMG"
MD=$(nf_md5 "$IMG")
nf_say "   镜像 $(nf_human "$(stat -c %s "$IMG")")  md5 $MD"

for s in $TARGETS; do
    TGT=$(nf_byname "vendor_boot_$s")
    if [ ! -b "$TGT" ]; then
        if [ "$SLOTS" = "both" ]; then
            nf_say "[跳过] 没有分区 vendor_boot_$s"
            continue
        fi
        nf_die "没有分区 vendor_boot_$s"
    fi
    CAP=$(nf_size "$TGT")
    if ! nf_ge "$CAP" 67108864; then
        nf_die "vendor_boot_$s 只有 $CAP B，装不下 64 MiB 镜像"
    fi
    if [ "$WRITE" -eq 0 ]; then
        nf_say "[演练] 将写入 vendor_boot_$s（$CAP B）"
        continue
    fi
    nf_say "== 2/3 写入 vendor_boot_$s"
    # 被 OTA 写过的槽整体是只读的（ro=1），不清标志 dd 一定失败
    nf_setrw "$TGT" || nf_die "vendor_boot_$s 是只读的，清不掉只读标志"
    ERR=$(dd if="$IMG" of="$TGT" bs=4096 conv=fsync 2>&1 >/dev/null)
    if [ $? -ne 0 ]; then
        nf_say "   dd 报错：$ERR"
        nf_die "写 vendor_boot_$s 失败"
    fi
    sync
    RB=$(dd if="$TGT" bs=1M count=64 2>/dev/null | md5sum | cut -d' ' -f1)
    if [ "$RB" != "$MD" ]; then
        nf_die "vendor_boot_$s 回读不一致（$RB != $MD），立刻停手"
    fi
    nf_say "== 3/3 回读一致 $RB"
done

if [ "$WRITE" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] 目标 $TARGETS，镜像 md5 $MD。确认后点写盘模式才真写。"
else
    nf_say ""
    nf_say "完成：$TARGETS 槽已是本 TWRP（md5 $MD）"
fi
exit 0
