#!/system/bin/sh
# nf_stock.sh —— 用官方线刷包的 image 目录，把整机镜像写回当前槽
#
# 适配对象：TB375FC 的 “*_Tool/image” 目录（boot.img / init_boot.img /
# vendor_boot.img / dtbo.img / vbmeta*.img / super.img / lenvocust.img ...）
#
# 规则:
#   · 文件名去掉 .img 就是分区名；A/B 分区自动补当前槽（boot → boot_a）
#   · super.img 可能是 sparse（魔数 3aff26ed），用 sparse2raw 直接流式写分区，
#     不落地成 raw，省一大截空间
#   · 每个分区写前比大小、写后回读前 4 MiB 做 md5 比对
#   · userdata.img / preloader / misc 这类会清数据或锁机的镜像，一律跳过并打印原因
#
# 用法:
#   nf_stock.sh <image目录>              # 演练：只列计划
#   nf_stock.sh <image目录> --write      # 真写
#   nf_stock.sh <image目录> --write --with-twrp   # 写完后顺手把 TWRP 拼进两个槽
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

DIR=$1
WRITE=0; WITHTWRP=0
for a in "$@"; do
    case "$a" in
        --write) WRITE=1 ;;
        --with-twrp) WITHTWRP=1 ;;
    esac
done

[ -n "$DIR" ] || nf_die "没有指定 image 目录"
[ -d "$DIR" ] || nf_die "目录不存在: $DIR"

SPARSE=/system/bin/sparse2raw
SLOT=$(nf_slot)

# 允许刷的分区白名单（其余一律跳过，避免误刷清数据/锁机镜像）
ALLOW="boot init_boot vendor_boot dtbo vbmeta vbmeta_system vbmeta_vendor super lenvocust lenovocust lk tee md1img spmfw scp sspm mcupm gpuefuse connsys"
SKIP="userdata preloader misc nvdata nvcfg persist frp efuse boot_para"

nf_say "== 目录: $DIR"
nf_say "== 当前槽: $SLOT  模式: $([ "$WRITE" -eq 1 ] && echo 写入 || echo 演练)"

n=0; w=0
for f in "$DIR"/*.img; do
    [ -f "$f" ] || continue
    base=$(basename "$f" .img)

    # 明确要跳过的
    for s in $SKIP; do
        if [ "$base" = "$s" ]; then
            nf_say "[跳过] $base.img —— 会清数据或影响开机，不做"
            continue 2
        fi
    done

    # 白名单
    ok=0
    for a in $ALLOW; do [ "$base" = "$a" ] && ok=1; done
    if [ "$ok" -eq 0 ]; then
        nf_say "[忽略] $base.img（不在可刷清单里）"
        continue
    fi

    # lenvocust / lenovocust 两种拼写都映射到 lenovocust 分区
    part=$base
    [ "$base" = "lenvocust" ] && part=lenovocust
    part=$part$SLOT
    [ -e "$(nf_byname "$part")" ] || part=$base
    DEV=$(nf_dev "$part")
    if [ -z "$DEV" ]; then
        nf_say "[跳过] $base.img —— 找不到分区 $part"
        continue
    fi

    FSZ=$(stat -c %s "$f")
    CAP=$(nf_size "$DEV")
    SZ=$FSZ

    # sparse 判定
    MAGIC=$(od -An -tx1 -j 0 -N 4 "$f" 2>/dev/null | tr -d ' \n')
    ISSPARSE=0
    [ "$MAGIC" = "3aff26ed" ] && ISSPARSE=1
    if [ "$ISSPARSE" -eq 1 ]; then
        if [ ! -x "$SPARSE" ]; then
            nf_say "[跳过] $base.img 是 sparse，但镜像里没有 $SPARSE"
            nf_say "        这份请用 PC 线刷工具，或把 sparse2raw 一起编进去"
            continue
        fi
        SZ=$("$SPARSE" --size "$f" 2>/dev/null)
        [ -n "$SZ" ] || { nf_say "[跳过] $base.img sparse 头读不出来"; continue; }
    fi

    if ! nf_ge "$CAP" "$SZ"; then
        nf_say "[跳过] $base.img $(nf_human "$SZ") > 分区 $(nf_human "$CAP")"
        continue
    fi

    n=$((n+1))
    nf_say "[$n] $base.img  $(nf_human "$FSZ")$([ "$ISSPARSE" -eq 1 ] && echo " sparse→$(nf_human "$SZ")") → $(basename "$DEV")  ($(nf_human "$CAP"))"

    if [ "$WRITE" -eq 0 ]; then
        continue
    fi

    nf_say "    写入 ..."
    if [ "$ISSPARSE" -eq 1 ]; then
        "$SPARSE" -o "$DEV" "$f" 2>/dev/null || nf_die "sparse2raw 写 $base 失败"
    else
        dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 $base 失败"
    fi
    sync

    CHK=4194304
    if ! nf_ge "$FSZ" "$CHK"; then CHK=$FSZ; fi
    if [ "$ISSPARSE" -eq 0 ]; then
        A=$(dd if="$f"   bs=1 count=$CHK 2>/dev/null | md5sum | cut -d' ' -f1)
        B=$(dd if="$DEV" bs=1 count=$CHK 2>/dev/null | md5sum | cut -d' ' -f1)
        if [ "$A" != "$B" ]; then
            nf_die "$base 回读不一致（$A != $B），停止"
        fi
        nf_say "    回读一致 $(echo "$A" | cut -c1-12)…"
    else
        nf_say "    已写入（sparse，回读校验跳过）"
    fi
    w=$((w+1))
done

nf_say ""
if [ "$WRITE" -eq 0 ]; then
    nf_say "[演练结束] 共 $n 个镜像可写（$w 个已写）。确认后加 --write 真刷。"
else
    nf_say "完成：已写 $w 个分区。"
fi

if [ "$WITHTWRP" -eq 1 ]; then
    nf_say ""
    nf_say "== 顺带装回 TWRP"
    if [ "$WRITE" -eq 1 ]; then
        sh "$NF/nf_twrp.sh" --write
    else
        sh "$NF/nf_twrp.sh"
    fi
fi
exit 0
