#!/system/bin/sh
# nf_stock.sh —— 用官方线刷包的 image 目录，把整包写进「另一个槽」，并把 active 切到那一槽
#
# 适配对象：TB375FC 的 “*_Tool/image” 目录
#
# 2026-12-01 改版（第二条）：
#   1) **lk 改为默认写入**（写目标槽 lk$TSLOT，先只读比对、写前备份、写完回读），
#      要跳过就加 --no-lk 或建 /sdcard/TWRP/stock_skip_lk
#   2) 本流程**不清理 metadata / BCB**：两侧都是官方系统时不需要清，
#      换 ROM 后要清数据请单独跑「换 ROM 救援」的 nf_rescue.sh wipe
#   3) 收尾动作就是切 active 槽（bootctl set-active-boot-slot），不重启
#
# 2026-11-30 改版：原来是覆盖「当前槽」（边跑 TWRP 边写自己脚下），现在改为：
#   1) 所有分区都写 目标槽 = 当前槽的另一个（当前 _a → 写 _b，当前 _b → 写 _a）
#   2) 写完用 bootctl set-active-boot-slot 把下次启动指向目标槽
#   3) 不重启：留在当前 TWRP，等你把 TWRP 装进目标槽 vendor_boot 后自己重启
#   4) super 默认整写：它是 A/B 共用的单分区，系统只有这一套，跳过它就没系统
#      （只想搬 boot 链时：--no-super，或建 /sdcard/TWRP/stock_skip_super）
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
#   nf_stock.sh <image目录>                  # 演练：列计划（写哪个槽、切不切槽），不写
#   nf_stock.sh <image目录> --write          # 真写目标槽（含平台固件与 lk），最后切 active，不重启
#   nf_stock.sh <image目录> --write --no-fw   # 只写 super/boot 链/vbmeta*，不碰平台固件
#   nf_stock.sh <image目录> --write --no-lk   # 不写 lk（默认是写的）
#
# 注意：本脚本只负责“写包 + 切槽”，不清 metadata / BCB（两侧都是官方系统时不需要）；
#       换 ROM 后若 data 解不开，另跑 nf_rescue.sh wipe。
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

DIR=
WRITE=0
NO_FW=0          # --no-fw：跳过平台固件组（只写 super / boot 链 / vbmeta*）
NO_SWITCH=0      # --no-switch：只写目标槽，不切 active
WITH_LK=1        # lk（bootloader）默认一起写目标槽；--no-lk 或 stock_skip_lk 跳过
NO_SUPER=0       # --no-super：跳过 super（只搬 boot 链与固件；默认是要刷的）

for a in "$@"; do
    case "$a" in
        --write)     WRITE=1 ;;
        --no-fw)     NO_FW=1 ;;
        --no-switch) NO_SWITCH=1 ;;
        --with-lk)   WITH_LK=1 ;;
        --no-lk)     WITH_LK=0 ;;
        --no-super)  NO_SUPER=1 ;;
        -*)          nf_die "不认识的参数 $a" ;;
        *)           DIR=$a ;;
    esac
done

# GUI 只能调固定命令，传不了参数：用空文件当开关，放/删文件即切模式（不用重新编译）
SUPER_FLAG=${NF_SUPER_FLAG:-/sdcard/TWRP/stock_skip_super}
LK_FLAG=${NF_LK_FLAG:-/sdcard/TWRP/stock_skip_lk}
[ -f "$SUPER_FLAG" ] && NO_SUPER=1
[ -f "$LK_FLAG" ] && WITH_LK=0

[ -n "$DIR" ] || nf_die "没有指定 image 目录"
[ -d "$DIR" ] || nf_die "目录不存在: $DIR"
# 包目录校验：完整线刷包必须带 super.img（两槽共用的系统镜像）。
# 没有 super.img 就只搬 boot 链，容易让人以为“刷完了”，所以默认直接拒跑；
# 确实只想搬 boot 链时用 --no-super 或建 $SUPER_FLAG。
if [ "$NO_SUPER" -eq 0 ] && [ ! -f "$DIR/super.img" ]; then
    nf_die "包目录里没有 super.img，不像完整线刷包（只想搬 boot 链请加 --no-super，或建 $SUPER_FLAG）"
fi

SPARSE=/system/bin/sparse2raw
SLOT=$(nf_slot)                 # 当前运行槽（TWRP 正在用的那个）
if [ "$SLOT" = "_a" ]; then TSLOT=_b; else TSLOT=_a; fi
if [ "$TSLOT" = "_b" ]; then TSN=1; else TSN=0; fi

ORDER1="super"
ORDER2="boot init_boot vendor_boot dtbo"
ORDER3="vbmeta vbmeta_system vbmeta_vendor"
# 平台固件组（18 个，都是 A/B 双槽、可写、镜像比分区小）
FW="apusys audio_dsp ccu connsys_bt connsys_gnss connsys_wifi dpm gpueb gz mcupm mvpu_algo pi_img scp spmfw sspm tee vcp logo"
# 永远不刷
NEVER="efuse lenovoraw"
# 明确拒绝的（会删资源 / 会清数据 / 会锁机）
DENY="lenovocust lenvocust userdata preloader misc nvdata nvcfg persist frp secdata efuse lenovoraw"

COUNT=0
FLASHED=0
VB_STOCK=0
SUP_DONE=0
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

    if [ "$base" = "super" ] && [ "$NO_SUPER" -eq 1 ]; then
        nf_say "[跳过] super.img —— 按 stock_skip_super / --no-super 跳过：不刷系统，只搬 boot 链与固件"
        return 0
    fi

    DONE_LIST="$DONE_LIST $base"
    # 只要这包里带了 vendor_boot，目标槽刷完就一定是官方 recovery，收尾要提醒补 TWRP
    [ "$base" = "vendor_boot" ] && VB_STOCK=1

    # 只认目标槽：绝不回落到当前槽，否则等于又把系统写回自己脚下
    part=$base
    if [ -e "$(nf_byname "$base$TSLOT")" ]; then
        part="$base$TSLOT"
        DEV=$(nf_byname "$part")
    elif [ -e "$(nf_byname "$base")" ]; then
        part="$base"
        DEV=$(nf_byname "$part")
    else
        nf_say "[跳过] $base.img —— 没有 $base$TSLOT，也没有裸名 $base"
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
        # super 是 A/B 共用的单个分区，写它就是写自己脚下，必须先让 /system 等只读
        for m in /system /vendor /product /system_ext /odm /vendor_dlkm /system_dlkm /odm_dlkm /my_product; do
            mount -o remount,ro "$m" >/dev/null 2>&1
        done
        nf_say "   （super 是两槽共用分区，写入前已把 /system /vendor 等改只读挂载）"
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
    [ "$base" = "super" ] && SUP_DONE=1
}

plan_lk() { # lk：默认写；--no-lk 跳过；只比对目标槽，且永远放最后
    f=$DIR/lk.img
    [ -f "$f" ] || return 0
    if [ "$WITH_LK" -eq 0 ]; then
        nf_say ""
        nf_say "== lk（bootloader）已按 --no-lk / stock_skip_lk 跳过，不写"
        nf_say "   要写就在 /sdcard/TWRP 下删掉空文件 stock_skip_lk，或去掉 --no-lk"
        return 0
    fi

    FSZ=$(stat -c %s "$f")
    FM=$(md5sum "$f" | cut -d' ' -f1)
    nf_say ""
    nf_say "== 最后一步：lk（bootloader，目标槽 lk$TSLOT）—— 先只读比对"
    nf_say "   包内 lk.img $(nf_human "$FSZ")  md5 $(echo "$FM" | cut -c1-16)…"

    DEV=$(nf_byname "lk$TSLOT")
    if [ ! -e "$DEV" ]; then
        nf_say "   lk$TSLOT: 没有这个分区，跳过"
        return 0
    fi
    CAP=$(nf_size "$DEV")
    LIM=$FSZ; nf_ge "$CAP" "$FSZ" || LIM=$CAP
    DH=$(part_head_md5 "$DEV" "$LIM")
    if [ "$LIM" -ne "$FSZ" ]; then
        nf_say "   lk$TSLOT: 分区只有 $(nf_human "$CAP")，装不下镜像，跳过（不截断）"
        return 0
    elif [ "$DH" = "$FM" ]; then
        SKIPPED_SAME=$((SKIPPED_SAME + 1))
        nf_say "[跳过] lk$TSLOT 与包内一致（$(echo "$DH" | cut -c1-16)…），一个字都不用写"
        DONE_LIST="$DONE_LIST lk"
        return 0
    fi

    COUNT=$((COUNT + 1))
    nf_say "$COUNT) lk.img  $(nf_human "$FSZ") → lk$TSLOT（整个流程的最后一步）"
    DONE_LIST="$DONE_LIST lk"
    [ "$WRITE" -eq 1 ] || return 0

    # 写 bootloader 之前先备份原分区，出事能原样写回
    BK=/sdcard/TWRP/lk_backup-$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BK" 2>/dev/null
    dd if="$DEV" of="$BK/lk${TSLOT}_orig.img" bs=1M conv=fsync 2>/dev/null
    nf_say "   已备份 lk$TSLOT → $BK/lk${TSLOT}_orig.img $(nf_md5 "$BK/lk${TSLOT}_orig.img" | cut -c1-12)…"

    nf_setrw "$DEV"
    dd if="$f" of="$DEV" bs=1M conv=fsync 2>/dev/null || nf_die "dd 写 lk$TSLOT 失败"
    sync
    RB=$(part_head_md5 "$DEV" "$FSZ")
    [ "$RB" = "$FM" ] || nf_die "lk$TSLOT 回读不一致（$RB != $FM），停止"
    nf_say "   lk$TSLOT 回读一致 $(echo "$RB" | cut -c1-12)…"
    FLASHED=$((FLASHED + 1))
}

nf_say "== 目录 : $DIR"
nf_say "== 当前槽: $SLOT → 目标槽: $TSLOT   模式: $([ "$WRITE" -eq 1 ] && echo 写入 || echo 演练)"
nf_say "== 顺序 : super → boot 链 → vbmeta* → 平台固件 → 其余镜像 → lk(默认写，最后)"
nf_say ""

for p in $ORDER1 $ORDER2 $ORDER3; do plan_one "$p"; done

if [ "$NO_FW" -eq 0 ]; then
    nf_say ""
    nf_say "== 平台固件组（目标槽 $TSLOT）"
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
    nf_say "== --no-fw：跳过平台固件组与 lk，只写 super / boot 链 / vbmeta*"
fi

nf_say ""
nf_say "已排除: lenovocust（保护 /cust/TWRP-1）、efuse/lenovoraw（不可逆）、userdata/preloader/misc 等"
if [ "$WRITE" -eq 0 ]; then
    nf_say "[演练结束] 计划写 $COUNT 个分区到 $TSLOT 槽，没有写任何东西。确认后加 --write。"
    exit 0
fi

nf_say "完成：已写 $FLASHED 个分区（super 整写 + 目标槽 $TSLOT 的 boot 链/固件/lk）"
if [ "$SUP_DONE" -eq 1 ]; then
    nf_say ""
    nf_say "[!] super 已整写：整套系统已换成包内版本，两槽共用这一套。"
    nf_say "    包内 super 带 7 个 cow 快照分区，首次开机会先做一次快照合并，"
    nf_say "    开机 logo 停留比平时久属正常；要回退只能重刷旧线刷包。"
fi
if [ "$VB_STOCK" -eq 1 ]; then
    nf_say ""
    nf_say "[提示] 目标槽 $TSLOT 的 vendor_boot 现在是官方 recovery（TWRP 不在里面）。"
    nf_say "       装完直接进官方系统：可忽略，下面切槽后重启即可。"
    nf_say "       想保留 TWRP：先「安装 TWRP」→ 选「$TSLOT 槽」，再重启。"
fi

if [ "$NO_SWITCH" -eq 1 ]; then
    nf_say ""
    nf_say "（--no-switch）没有切换 active，下次启动仍停在当前槽 $SLOT。"
    exit 0
fi

nf_say ""
if bootctl set-active-boot-slot "$TSN" >/dev/null 2>&1; then
    ACT=$(bootctl get-active-boot-slot 2>/dev/null)
    SUF=$(bootctl get-suffix "$ACT" 2>/dev/null)
    nf_say "已切换 active：下次启动进入 ${SUF:-$TSLOT} 槽（bootctl slot=$ACT）—— 本流程到此结束"
    nf_say "没有清理 metadata / BCB（两侧都是官方系统时不需要）；换 ROM 后 data 解不开再跑 nf_rescue.sh wipe"
else
    nf_say "[警告] bootctl 切换失败，仍停在当前槽 $SLOT；系统已写进 $TSLOT，可手动切槽后再用。"
fi

exit 0
