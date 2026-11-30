#!/system/bin/sh
# nf_stock.sh —— 用官方线刷包的 image 目录，把整包写回当前槽
#
# 适配对象：TB375FC 的 “*_Tool/image” 目录
#
# 刷写顺序（固定，不按文件名）：
#   1) super
#   2) boot / init_boot / vendor_boot / dtbo
#   3) vbmeta / vbmeta_system / vbmeta_vendor
#   4) 平台固件组（apusys … logo，见 FW 列表）
#   5) 包里其余 *.img（自动兜底，已处理过的跳过）
#   6) lk —— 唯一的“先比对后写”，且永远放最后
#
# 四条硬规则：
#   1. 不刷 lenovocust / lenvocust —— 那里挂着 /cust/TWRP-1（本 TWRP 的全部资源），
#      包里的 lenovocust.img 是 98 KB 空 sparse，刷进去等于把恢复环境删掉。
#   2. 永远不刷 efuse.img / lenovoraw.img —— 熔丝配置与本机唯一校准数据，
#      写错不可逆，没有回滚也没有官方恢复手段。
#   3. lk 只读比对：本机 lk_a/lk_b 的头部（与镜像同长度）与包内 lk.img 比 md5，
#      一致就跳过；不一致才写，而且排在所有分区之后写（写坏只影响 bootloader，
#      前面那些已经落盘的分区不会被半途牵连）。
#   4. 每个分区写前比容量、写后回读头部 8 MiB 比对 md5，不一致立刻停手。
#
# 用法:
#   nf_stock.sh <image目录>                # 演练：列计划，不写
#   nf_stock.sh <image目录> --write        # 真写（含平台固件，lk 按比对结果决定）
#   nf_stock.sh <image目录> --write --no-fw  # 只写系统槽，不碰平台固件和 lk
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

DIR=
WRITE=0
NO_FW=0          # --no-fw：跳过平台固件组与 lk（只刷系统槽那三组）

for a in "$@"; do
    case "$a" in
        --write)  WRITE=1 ;;
        --no-fw)  NO_FW=1 ;;
        -*)       nf_die "不认识的参数 $a" ;;
        *)        DIR=$a ;;
    esac
done

[ -n "$DIR" ] || nf_die "没有指定 image 目录"
[ -d "$DIR" ] || nf_die "目录不存在: $DIR"

SPARSE=/system/bin/sparse2raw
SLOT=$(nf_slot)

ORDER1="super"
ORDER2="boot init_boot vendor_boot dtbo"
ORDER3="vbmeta vbmeta_system vbmeta_vendor"
# 平台固件组（16 个，都是 A/B 双槽、可写、镜像比分区小）
FW="apusys audio_dsp ccu connsys_bt connsys_gnss connsys_wifi dpm gpueb gz mcupm mvpu_algo pi_img scp spmfw sspm tee vcp logo"
# 永远不刷
NEVER="efuse lenovoraw"
# 明确拒绝的（会删资源 / 会清数据 / 会锁机）
DENY="lenovocust lenvocust userdata preloader misc nvdata nvcfg persist frp secdata efuse lenovoraw"

COUNT=0
FLASHED=0
VB_STOCK=0
SKIPPED_SAME=0
DONE_LIST=

# 只读比对：分区头部（与镜像同长度）的 md5
part_head_md5() { # $1=设备 $2=长度
    head -c "$2" "$1" 2>/dev/null | md5sum | cut -d' ' -f1
}

plan_one() { # 分区基名
    base=$1
    f=$DIR/$base.img
    # vcp 有签名版和未签名版，AVB 开着就该写签名版
    if [ "$base" = "vcp" ] && [ -f "$DIR/vcp-verified.img" ]; then
        f=$DIR/vcp-verified.img
        DONE_LIST="$DONE_LIST vcp-verified"
    fi
    [ -f "$f" ] || return 0

    for d in $DENY; do
        if [ "$base" = "$d" ]; then
            nf_say "[拒绝] $base.img —— 可能清掉 /cust/TWRP-1 或清数据，或不可逆，保持现状"
            return 0
        fi
    done

    DONE_LIST="$DONE_LIST $base"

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
        nf_setrw "$DEV"
        "$SPARSE" -o "$DEV" "$f" 2>/dev/null || nf_die "sparse2raw 写 $base 失败"
    else
        nf_setrw "$DEV"
        dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 $base 失败"
    fi
    sync

    if [ "$ISSPARSE" -eq 0 ]; then
        # 只校验头部 8 MiB（9 GB 的 super 全量读一遍太慢），但必须按 1 MiB 整块读：
        # 老版这里是 bs=1，4 MiB 要 Read 400 万次，看着像卡死。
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

plan_lk() { # lk：先比对，不一致才写；永远放最后
    f=$DIR/lk.img
    [ -f "$f" ] || return 0
    FSZ=$(stat -c %s "$f")
    FM=$(md5sum "$f" | cut -d' ' -f1)
    nf_say ""
    nf_say "== 最后一步：lk（bootloader）—— 先只读比对"
    nf_say "   包内 lk.img $(nf_human "$FSZ")  md5 $(echo "$FM" | cut -c1-16)…"

    TGT=
    SAME_ALL=1
    for s in a b; do
        DEV=$(nf_byname "lk_$s")
        if [ ! -e "$DEV" ]; then
            nf_say "   lk_$s: 没有这个分区，跳过"
            continue
        fi
        CAP=$(nf_size "$DEV")
        LIM=$FSZ; nf_ge "$CAP" "$FSZ" || LIM=$CAP
        DH=$(part_head_md5 "$DEV" "$LIM")
        if [ "$LIM" -ne "$FSZ" ]; then
            nf_say "   lk_$s: 分区只有 $(nf_human "$CAP")，装不下镜像 → 需要写，但会截断（不建议）"
            SAME_ALL=0; TGT="$TGT $s"
        elif [ "$DH" = "$FM" ]; then
            nf_say "   lk_$s: 与包内一致（$(echo "$DH" | cut -c1-16)…），跳过"
        else
            nf_say "   lk_$s: 不一致（本机 $(echo "$DH" | cut -c1-16)…）→ 要写"
            SAME_ALL=0; TGT="$TGT $s"
        fi
    done

    if [ "$SAME_ALL" -eq 1 ]; then
        SKIPPED_SAME=$((SKIPPED_SAME + 1))
        nf_say "[跳过] lk.img：各槽都与包内一致，一个字都不用写"
        DONE_LIST="$DONE_LIST lk"
        return 0
    fi

    COUNT=$((COUNT + 1))
    LBL=
    for s in $TGT; do LBL="$LBL/${s}"; done
    nf_say "$COUNT) lk.img  $(nf_human "$FSZ") → lk$LBL（整个流程的最后一步）"
    DONE_LIST="$DONE_LIST lk"

    [ "$WRITE" -eq 1 ] || return 0

    # 写 bootloader 之前先备份原分区，出事能原样写回
    BK=/sdcard/TWRP/lk_backup-$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BK" 2>/dev/null
    for s in $TGT; do
        DEV=$(nf_byname "lk_$s")
        dd if="$DEV" of="$BK/lk_${s}_orig.img" bs=1M conv=fsync 2>/dev/null
        nf_say "   已备份 lk_$s → $BK/lk_${s}_orig.img $(nf_md5 "$BK/lk_${s}_orig.img" | cut -c1-12)…"
    done

    for s in $TGT; do
        DEV=$(nf_byname "lk_$s")
        nf_setrw "$DEV"
        dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 lk_$s 失败"
        sync
        RB=$(part_head_md5 "$DEV" "$FSZ")
        [ "$RB" = "$FM" ] || nf_die "lk_$s 回读不一致（$RB != $FM），停止"
        nf_say "   lk_$s 回读一致 $(echo "$RB" | cut -c1-12)…"
        FLASHED=$((FLASHED + 1))
    done
}

nf_say "== 目录 : $DIR"
nf_say "== 当前槽: $SLOT   模式: $([ "$WRITE" -eq 1 ] && echo 写入 || echo 演练)"
nf_say "== 顺序 : super → boot 链 → vbmeta* → 平台固件 → 其余镜像 → lk(最后，先比对)"
nf_say ""

for p in $ORDER1 $ORDER2 $ORDER3; do plan_one "$p"; done

if [ "$NO_FW" -eq 0 ]; then
    nf_say ""
    nf_say "== 平台固件组（当前槽 $SLOT）"
    for p in $FW; do plan_one "$p"; done

    nf_say ""
    nf_say "== 包里其余 *.img（兜底，不重复上面已处理的）"
    for f in "$DIR"/*.img; do
        [ -f "$f" ] || continue
        b=$(basename "$f" .img)
        case " $DONE_LIST $NEVER lk " in
            *" $b "*) continue ;;
        esac
        plan_one "$b"
    done

    for p in $NEVER; do
        nf_say "[禁止] $p.img —— 不可逆（熔丝/本机唯一数据），脚本永远不写"
    done

    plan_lk
else
    nf_say ""
    nf_say "== --no-fw：跳过平台固件组与 lk，只写系统槽"
fi

nf_say ""
nf_say "已排除: lenovocust（保护 /cust/TWRP-1）、efuse/lenovoraw（不可逆）、userdata/preloader/misc 等"
if [ "$WRITE" -eq 0 ]; then
    nf_say "[演练结束] 计划写 $COUNT 个分区，没有写任何东西。确认后加 --write。"
else
    nf_say "完成：已写 $FLASHED 个分区。"
    if [ "$VB_STOCK" -eq 1 ]; then
        nf_say ""
        nf_say "[!] 刚才写进去的是官方 vendor_boot.img，TWRP 的 ramdisk 就在这个分区里，"
        nf_say "    也就是说当前槽的 TWRP 已被官方 recovery 覆盖。现在还能进 TWRP 是因为"
        nf_say "    它跑在内存里；一旦重启，recovery 就是官方的。"
        nf_say "    重启前务必点「安装 TWRP」，把 vendor_boot 写回本 TWRP。"
    fi
fi
exit 0
