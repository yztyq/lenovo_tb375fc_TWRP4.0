#!/system/bin/sh
# nf_stock.sh —— 用官方线刷包的 image 目录，把系统镜像写回当前槽
#
# 适配对象：TB375FC 的 “*_Tool/image” 目录
#   （boot.img / init_boot.img / vendor_boot.img / dtbo.img / vbmeta*.img / super.img）
#
# 三条硬规则：
#   1. 不刷 lenovocust / lenvocust —— 那里挂着 /cust/TWRP-1（本 TWRP 的全部资源），
#      官方包里的 lenovocust.img 只有 98 KB 空 sparse，刷进去等于把恢复环境删掉。
#   2. 按固定顺序刷，不按文件名顺序：
#        super → boot / init_boot / vendor_boot / dtbo → vbmeta*（最后）
#      super 放最前是因为它最大、最容易中途出问题；vbmeta 放最后是因为它决定校验，
#      必须等 boot 链都落盘了再动。
#   3. 每个分区写前比容量、写后回读前 4 MiB 比对 md5。
#
# 用法:
#   nf_stock.sh <image目录>            # 演练：按真实顺序列计划
#   nf_stock.sh <image目录> --write    # 真写
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

DIR=$1
WRITE=0
[ "$2" = "--write" ] && WRITE=1

[ -n "$DIR" ] || nf_die "没有指定 image 目录"
[ -d "$DIR" ] || nf_die "目录不存在: $DIR"

SPARSE=/system/bin/sparse2raw
SLOT=$(nf_slot)

# 刷写顺序（只这三组，别的镜像一概不碰）
ORDER1="super"
ORDER2="boot init_boot vendor_boot dtbo"
ORDER3="vbmeta vbmeta_system vbmeta_vendor"
# 明确拒绝的（会删资源 / 会清数据 / 会锁机）
DENY="lenovocust lenvocust userdata preloader misc nvdata nvcfg persist frp secdata"

COUNT=0
FLASHED=0

plan_one() { # 分区基名
    base=$1
    f=$DIR/$base.img
    [ -f "$f" ] || return 0

    for d in $DENY; do
        if [ "$base" = "$d" ]; then
            nf_say "[拒绝] $base.img —— 会清掉 /cust/TWRP-1 或清数据，保持现状"
            return 0
        fi
    done

    part=$base
    [ -e "$(nf_byname "$base$SLOT")" ] && part="$base$SLOT"
    DEV=$(nf_dev "$part")
    if [ -z "$DEV" ]; then
        nf_say "[跳过] $base.img —— 找不到分区 $part"
        return 0
    fi

    FSZ=$(stat -c %s "$f")
    CAP=$(nf_size "$DEV")
    MAGIC=$(od -An -tx1 -j 0 -N 4 "$f" 2>/dev/null | tr -d ' \n')
    ISSPARSE=0; [ "$MAGIC" = "3aff26ed" ] && ISSPARSE=1
    SZ=$FSZ
    if [ "$ISSPARSE" -eq 1 ]; then
        [ -x "$SPARSE" ] || { nf_say "[跳过] $base.img 是 sparse，但没有 $SPARSE"; return 0; }
        SZ=$("$SPARSE" --size "$f" 2>/dev/null)
        [ -n "$SZ" ] || { nf_say "[跳过] $base.img sparse 头读不出来"; return 0; }
    fi
    if ! nf_ge "$CAP" "$SZ"; then
        nf_say "[跳过] $base.img $(nf_human "$SZ") > 分区 $(nf_human "$CAP")"
        return 0
    fi

    COUNT=$((COUNT + 1))
    nf_say "$COUNT) $base.img  $(nf_human "$FSZ")$([ "$ISSPARSE" -eq 1 ] && echo " sparse→$(nf_human "$SZ")") → $(basename "$DEV")"

    [ "$WRITE" -eq 1 ] || return 0

    if [ "$ISSPARSE" -eq 1 ]; then
        "$SPARSE" -o "$DEV" "$f" 2>/dev/null || nf_die "sparse2raw 写 $base 失败"
    else
        dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 $base 失败"
    fi
    sync

    if [ "$ISSPARSE" -eq 0 ]; then
        CHK=4194304
        if ! nf_ge "$FSZ" "$CHK"; then CHK=$FSZ; fi
        A=$(dd if="$f"   bs=1 count=$CHK 2>/dev/null | md5sum | cut -d' ' -f1)
        B=$(dd if="$DEV" bs=1 count=$CHK 2>/dev/null | md5sum | cut -d' ' -f1)
        [ "$A" = "$B" ] || nf_die "$base 回读不一致，停止"
        nf_say "   回读一致 $(echo "$A" | cut -c1-12)…"
    else
        nf_say "   已写入（sparse，回读校验跳过）"
    fi
    FLASHED=$((FLASHED + 1))
}

nf_say "== 目录 : $DIR"
nf_say "== 当前槽: $SLOT   模式: $([ "$WRITE" -eq 1 ] && echo 写入 || echo 演练)"
nf_say "== 顺序 : super → boot/init_boot/vendor_boot/dtbo → vbmeta*"
nf_say ""

for p in $ORDER1 $ORDER2 $ORDER3; do plan_one "$p"; done

nf_say ""
nf_say "已排除: lenovocust（保护 /cust/TWRP-1）、userdata/preloader/misc 等"
if [ "$WRITE" -eq 0 ]; then
    nf_say "[演练结束] 可写 $COUNT 个分区，没有写任何东西。确认后加 --write。"
else
    nf_say "完成：已写 $FLASHED 个分区。"
fi
exit 0
