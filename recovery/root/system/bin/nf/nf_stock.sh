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

DIR=
WRITE=0
WITH_FW=0        # 连联发科平台固件一起刷（--with-fw）
ALLOW_BL=0       # 允许写 lk/bootloader（--allow-bootloader）

for a in "$@"; do
    case "$a" in
        --write)          WRITE=1 ;;
        --with-fw)        WITH_FW=1 ;;
        --allow-bootloader) ALLOW_BL=1 ;;
        -*)               nf_die "不认识的参数 $a" ;;
        *)                DIR=$a ;;
    esac
done

[ -n "$DIR" ] || nf_die "没有指定 image 目录"
[ -d "$DIR" ] || nf_die "目录不存在: $DIR"

SPARSE=/system/bin/sparse2raw
SLOT=$(nf_slot)

# 刷写顺序（只这三组，别的镜像一概不碰）
ORDER1="super"
ORDER2="boot init_boot vendor_boot dtbo"
ORDER3="vbmeta vbmeta_system vbmeta_vendor"
# 平台固件组：--with-fw 才刷。这 16 个都是 A/B 双槽、可写、镜像比分区小
FW_SAFE="apusys audio_dsp ccu connsys_bt connsys_gnss connsys_wifi dpm gpueb gz mcupm mvpu_algo pi_img scp spmfw sspm tee vcp logo"
# bootloader 本体，单独开关：写坏 = 开不了机，只能 SP Flash Tool 下载模式救
FW_BOOT="lk"
# 永远不刷：efuse 是熔丝/安全配置，lenovoraw 里是本机唯一的校准与序列号数据
FW_NEVER="efuse lenovoraw"
# 明确拒绝的（会删资源 / 会清数据 / 会锁机）
DENY="lenovocust lenvocust userdata preloader misc nvdata nvcfg persist frp secdata efuse lenovoraw"

COUNT=0
FLASHED=0
VB_STOCK=0

plan_one() { # 分区基名
    base=$1
    f=$DIR/$base.img
    # vcp 有签名版和未签名版，AVB 开着就该写签名版
    if [ "$base" = "vcp" ] && [ -f "$DIR/vcp-verified.img" ]; then
        f=$DIR/vcp-verified.img
    fi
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

    if [ "$base" = "super" ]; then
        # super 里面就是 /system /vendor /product… 这些正在挂着的分区，
        # 边跑 TWRP 边写 super 等于写自己脚下的地板：全部改只读，防 dirty page 回写污染。
        for m in /system /vendor /product /system_ext /odm /vendor_dlkm /system_dlkm /odm_dlkm /my_product; do
            mount -o remount,ro "$m" >/dev/null 2>&1
        done
        nf_say "   （super 写入前已把 /system /vendor 等动态分区改为只读挂载）"
    fi

    if [ "$ISSPARSE" -eq 1 ]; then
        "$SPARSE" -o "$DEV" "$f" 2>/dev/null || nf_die "sparse2raw 写 $base 失败"
    else
        dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 $base 失败"
    fi
    sync

    if [ "$ISSPARSE" -eq 0 ]; then
        # 只校验头部 8 MiB（9 GB 的 super 全量读一遍太慢），但必须按 1 MiB 整块读：
        # 老版这里是 bs=1，4 MiB 要 Read 400 万次，看着像卡死（dtbo 那步就卡了十几秒）。
        CHK=8388608
        nf_ge "$FSZ" "$CHK" || CHK=$FSZ
        nf_ge "$CAP" "$CHK" || CHK=$CAP
        if nf_ge "$CHK" 1048576; then
            BLK=$((CHK / 1048576)); BS=1M
        else
            BLK=$((CHK / 4096)); [ "$BLK" -lt 1 ] && BLK=1; BS=4096
        fi
        A=$(dd if="$f"   bs=$BS count=$BLK 2>/dev/null | md5sum | cut -d' ' -f1)
        B=$(dd if="$DEV" bs=$BS count=$BLK 2>/dev/null | md5sum | cut -d' ' -f1)
        [ "$A" = "$B" ] || nf_die "$base 回读不一致，停止"
        nf_say "   回读一致 $(echo "$A" | cut -c1-12)…"
    else
        nf_say "   已写入（sparse，回读校验跳过）"
    fi
    FLASHED=$((FLASHED + 1))
    [ "$base" = "vendor_boot" ] && VB_STOCK=1
}

nf_say "== 目录 : $DIR"
nf_say "== 当前槽: $SLOT   模式: $([ "$WRITE" -eq 1 ] && echo 写入 || echo 演练)"
nf_say "== 顺序 : super → boot/init_boot/vendor_boot/dtbo → vbmeta*"
nf_say ""

for p in $ORDER1 $ORDER2 $ORDER3; do plan_one "$p"; done

if [ "$WITH_FW" -eq 1 ]; then
    nf_say ""
    nf_say "== 平台固件组（--with-fw，写当前槽 $SLOT）"
    for p in $FW_SAFE; do plan_one "$p"; done
    for p in $FW_NEVER; do
        nf_say "[禁止] $p.img —— 写错不可逆，脚本永远不写这一个"
    done
    if [ "$ALLOW_BL" -eq 1 ]; then
        for p in $FW_BOOT; do plan_one "$p"; done
    else
        nf_say "[保护] lk.img —— bootloader 本体，确需重写请加 --allow-bootloader"
    fi
fi

nf_say ""
if [ "$WITH_FW" -eq 1 ]; then
    nf_say "已排除: lenovocust（保护 /cust/TWRP-1）、efuse/lenovoraw（不可逆）、userdata 等"
    nf_say "提示: 固件分区写完后要重启才生效，且没有回滚，断电会停留在旧/半新状态"
else
    nf_say "已排除: lenovocust（保护 /cust/TWRP-1）、userdata/preloader/misc 等"
    nf_say "提示: 要连平台固件一起刷，加 --with-fw（默认不刷）"
fi
if [ "$WRITE" -eq 0 ]; then
    nf_say "[演练结束] 可写 $COUNT 个分区，没有写任何东西。确认后加 --write。"
else
    nf_say "完成：已写 $FLASHED 个分区。"
    if [ "$VB_STOCK" -eq 1 ]; then
        nf_say ""
        nf_say "[!] 刚才写进去的是官方 vendor_boot.img，TWRP 的 ramdisk 就在这个分区里，"
        nf_say "    也就是当前槽的 TWRP 已经被官方 recovery 覆盖了。现在还能进 TWRP 是因为"
        nf_say "    它跑在内存里；一旦重启，recovery 就是官方的。"
        nf_say "    重启前务必点「安装 TWRP」，把 vendor_boot 写回本 TWRP。"
    fi
fi
exit 0
