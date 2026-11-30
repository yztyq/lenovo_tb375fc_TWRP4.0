#!/system/bin/sh
# nf_twrp.sh —— 把本 TWRP 装进 vendor_boot 槽（A / B / 两个槽）
#
# 核心做法（2026-11-30 定版，注入式重打包）：
#   基准 = **要安装的那个槽**的 vendor_boot：header（页大小/cmdline/AVB 尾）、
#          platform 片（该槽自己的内核模块）、dtb 片全部原样保留；
#   只把它的 recovery 段换成"当前正在跑的 TWRP ramdisk"（从当前槽 vendor_boot 的表项里取）。
#   重新算 vendor_ramdisk_size、重建 2×108 B 的 ramdisk 表、页对齐、补零到 64 MiB，
#   得到一份新的 vendor_boot-twrp，校验通过才写目标槽。
#
#   这样做的好处：
#     - 目标槽被官方包/OTA 覆盖过也没关系，platform/dtb 用那一槽的正确版本；
#     - ramdisk 永远是最新的本 TWRP（含 /system/bin/nf/ 全套脚本、自动挂 /cust、
#       东八区、品牌串、splash 冻结、补丁级），不会出现"拿 /cust 旧段降级"；
#     - 两槽本来就是同一份时，结果与"整份克隆"字节完全相同。
#
#   关于 /cust 的 overlay_seg_229912.bin：本模式完全不需要它。
#   若那份文件当时还在，安装成功后会被顺手同步成最新；**一旦删掉就不再重建**。
#
#   ramdisk 来源判定（2026-12-01 新增，注入之前先做）：
#     阈值 MIN_SEG = 2 MiB（2097152 B，可用环境变量 NF_MIN_SEG 覆盖）。
#       · 当前槽 recovery 段 >= 2 MiB → 就用当前槽
#       · 当前槽 <  2 MiB（说明它是官方 recovery）→ 改看另一槽：
#           - 另一槽 >= 2 MiB → 用另一槽的 ramdisk 继续
#           - 两槽都 <  2 MiB → 报错退出（两个槽都是官方 recovery，先刷一版 TWRP 再来装）
#
# 模式:
#   inject（默认）—— 见上，目标槽 base + 当前槽 ramdisk
#   clone  (--clone) —— 当前槽整份 64 MiB 直接抄到目标槽（两槽本已同版本时的快路径）
#   rebuild(--seg F)  —— 用指定段 + 当前槽 platform/dtb 重拼（线刷官方包后的救砖后门；
#                       不给 --seg 时默认找 /cust/TWRP-1/tools/overlay_seg_229912.bin，
#                       该文件已删除的话这条后门就用不了，需要显式指定段文件）
#
# 用法:
#   nf_twrp.sh --slot a|b|both          # 默认 both，演练（不写盘）
#   nf_twrp.sh --slot both --write      # 真写
#
# 退出码: 0 成功 / 1 参数或校验失败
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

SLOTS="both"; WRITE=0; SEG=${NF_SEG:-}; MODE=inject
while [ $# -gt 0 ]; do
    case "$1" in
        --slot) SLOTS="$2"; shift ;;
        --write) WRITE=1 ;;
        --seg) SEG="$2"; MODE=rebuild; shift ;;
        --clone) MODE=clone ;;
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
SEGSRC=$(nf_byname "vendor_boot$CUR")
OTHER=_a; [ "$CUR" = "_a" ] && OTHER=_b

# 兜底：早期镜像里的 nf_lib.sh（3.7 KiB 那版）没有 nf_u32，会把“读不懂 vendor_boot 头”
# 变成必然结果。这里自带一份同样的实现，老镜像上也能自洽运行。
type nf_u32 >/dev/null 2>&1 || nf_u32() {
    dd if="$1" bs=1 skip="$2" count=4 2>/dev/null | od -An -tu4 2>/dev/null | tr -d ' \n'
}
SRC_SLOT=$CUR                                     # 实际提供 ramdisk 的槽（可能被换成另一槽）
MIN_SEG=${NF_MIN_SEG:-2097152}                    # 2 MiB：小于它的 recovery 段按“官方 recovery”处理
OUT=/tmp/nf_twrp_out.$$.img
TBLF=/tmp/nf_twrp_tbl.$$.bin
MAXSZ=67108864

LOCK=/tmp/nf_twrp.lock
if ! mkdir "$LOCK" 2>/dev/null; then
    # 只有真有 nf_twrp.sh 进程在跑才拦；否则判定为上次异常退出留下的空锁，自动清掉
    if command -v pgrep >/dev/null 2>&1 && pgrep -f nf_twrp.sh >/dev/null 2>&1; then
        nf_die "上一次“安装 TWRP”还在跑（$LOCK 存在），等它结束再点"
    fi
    nf_say "[警告] $LOCK 是上次异常退出留下的，自动清理后继续"
    rmdir "$LOCK" 2>/dev/null
    mkdir "$LOCK" 2>/dev/null || nf_die "清不掉 $LOCK，请手动 rmdir $LOCK 后重试"
fi
cleanup() { rm -f "$OUT" "$TBLF" /tmp/nf_twrp_seg.$$.bin 2>/dev/null; rmdir "$LOCK" 2>/dev/null; }
trap cleanup 0

# ---------- 小工具 ----------
align() { echo $(( ($1 + $2 - 1) / $2 * $2 )); }

# 往文件里写一个 u32（小端）
put_u32() {
    _f=$1; _o=$2; _v=$3
    _b0=$(( _v & 255 )); _b1=$(( (_v >> 8) & 255 ))
    _b2=$(( (_v >> 16) & 255 )); _b3=$(( (_v >> 24) & 255 ))
    printf "\\$(printf '%03o' $_b0)\\$(printf '%03o' $_b1)\\$(printf '%03o' $_b2)\\$(printf '%03o' $_b3)" \
        | dd of="$_f" bs=1 seek="$_o" conv=notrunc 2>/dev/null
}

# 解析 vendor_boot 头 → "page vrs dtbsz num esz tbl dtboff p0"；坏文件返回 1
vb_info() {
    [ -b "$1" ] || [ -f "$1" ] || return 1
    [ "$(dd if="$1" bs=1 count=8 2>/dev/null | tr -d '\000')" = "VNDRBOOT" ] || return 1
    _pg=$(nf_u32 "$1" 12); _vr=$(nf_u32 "$1" 24); _db=$(nf_u32 "$1" 2100)
    _n=$(nf_u32 "$1" 2116); _es=$(nf_u32 "$1" 2120)
    case "$_pg$_vr$_db$_n$_es" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_pg" -ge 2048 ] && [ "$_vr" -gt 0 ] && [ "$_n" -ge 1 ] && [ "$_es" -ge 44 ] || return 1
    _do=$(align $(( _pg + _vr )) "$_pg")
    _tb=$(align $(( _do + _db )) "$_pg")
    _p0=$(nf_u32 "$1" "$_tb")
    case "$_p0" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_p0" -gt 0 ] || return 1
    echo "$_pg $_vr $_db $_n $_es $_tb $_do $_p0"
}

# 取第 i 个表项的 size/offset/type/name："size offset type name"
vb_entry() {
    _tb=$2; _es=$3; _i=$4; _o=$(( _tb + _i * _es ))
    _sz=$(nf_u32 "$1" "$_o"); _off=$(nf_u32 "$1" $(( _o + 4 ))); _t=$(nf_u32 "$1" $(( _o + 8 )))
    _nm=$(dd if="$1" bs=1 skip=$(( _o + 12 )) count=32 2>/dev/null | tr -d '\000')
    echo "$_sz $_off $_t $_nm"
}

# 选源 ramdisk：先当前槽，段长 < MIN_SEG 再看另一槽
# 回显 "槽 设备 段长 段偏移 页大小"，两个槽都不合格返回 1
pick_ramdisk() {
    for _cand in "$CUR" "$OTHER"; do
        _dev=$(nf_byname "vendor_boot$_cand")
        [ -b "$_dev" ] || continue
        _i=$(vb_info "$_dev") || continue
        set -- $_i
        _pg=$1; _tb=$6; _es=$5
        _i=$(vb_entry "$_dev" "$_tb" "$_es" 1) || continue
        set -- $_i
        _len=$1; _off=$2; _ty=$3; _nm=$4
        [ "$_ty" = "2" ] || continue
        [ "$_nm" = "recovery" ] || continue
        if [ "$_len" -ge "$MIN_SEG" ]; then
            echo "$_cand $_dev $_len $_off $_pg"
            return 0
        fi
        nf_say "[ramdisk] $_cand 槽 recovery 段 $_len B（< $(nf_human "$MIN_SEG")，判为官方 recovery）" >&2
    done
    return 1
}

# 保证 header 的 cmdline 里有 selinux=permissive（官方 base 往往没有）
fix_cmdline() {
    _f=$1
    _cur=$(dd if="$_f" bs=1 skip=28 count=2048 2>/dev/null | tr -d '\000')
    case "$_cur" in
        *permissive*) return 0 ;;
    esac
    if [ -z "$_cur" ]; then
        _new="androidboot.selinux=permissive"
    else
        _new="$_cur androidboot.selinux=permissive"
    fi
    _n=${#_new}
    [ "$_n" -gt 2048 ] && return 0
    { printf '%s' "$_new"; dd if=/dev/zero bs=1 count=$(( 2048 - _n )) 2>/dev/null; } \
        | dd of="$_f" bs=1 seek=28 conv=notrunc 2>/dev/null
}

# 把镜像里的 recovery 段同步回 /cust（仅当那份文件本来就在；删掉后不会重建）
sync_cust() {
    _img=$1
    _cd=${NF_CUSTDIR:-/cust}
    _cseg=$_cd/TWRP-1/tools/overlay_seg_229912.bin
    [ -d "$_cd/TWRP-1/tools" ] || return 0
    [ -f "$_cseg" ] || return 0
    _i=$(vb_info "$_img") || return 0
    set -- $_i
    _pg=$1; _tb=$6; _es=$5
    _i=$(vb_entry "$_img" "$_tb" "$_es" 1) || return 0
    set -- $_i
    _len=$1; _off=$2; _ty=$3
    [ "$_ty" = "2" ] || return 0
    _tmp=/tmp/nf_twrp_seg.$$.bin
    dd if="$_img" bs=1 skip=$(( _pg + _off )) count="$_len" of="$_tmp" 2>/dev/null
    [ -s "$_tmp" ] || return 0
    _m=$(nf_md5 "$_tmp")
    if [ "$_m" = "$(nf_md5 "$_cseg" 2>/dev/null)" ]; then
        nf_say "   /cust 段已是同一份（$_m）"
        return 0
    fi
    [ -f "$_cseg" ] && cp -f "$_cseg" "$_cseg.bak" 2>/dev/null
    if cp -f "$_tmp" "$_cseg" 2>/dev/null; then
        nf_say "   已同步 /cust 段（$(nf_human "$_len") md5 $_m）"
    else
        nf_say "   [!] 同步 /cust 段失败（不影响安装）"
    fi
}

# 用目标槽 base + 当前槽 ramdisk 重打包 → $OUT
build_inject() {
    TGT=$1
    _i=$(vb_info "$TGT") || nf_die "读不懂 $TGT 的 vendor_boot 头，没法当 base"
    set -- $_i
    PGT=$1; VRST=$2; DBSZ=$3; NT=$4; EST=$5; TBLT=$6; DBOFF=$7; PT=$8
    ESZ=108
    [ "$EST" -ge 44 ] && ESZ=$EST
    _i=$(pick_ramdisk) || nf_die "两个槽的 recovery 段都小于 $(nf_human "$MIN_SEG")：两个槽都是官方 recovery，先从 fastboot 刷一版 TWRP vendor_boot 再来装"
    set -- $_i
    SRC_SLOT=$1; SEGSRC=$2; SEGLEN=$3; SEGOFF=$4; PGSEG=$5
    [ "$SEGLEN" -ge "$MIN_SEG" ] || nf_die "选中的 ramdisk 只有 $SEGLEN B（< $(nf_human "$MIN_SEG")），停止"
    [ "$SRC_SLOT" = "$CUR" ] || nf_say "[ramdisk] 当前槽 $CUR 是官方 recovery，改用 $SRC_SLOT 槽的 TWRP ramdisk"
    [ "$PGSEG" = "$PGT" ] || nf_die "源槽与目标槽页大小不一致（$PGSEG vs $PGT），不敢拼"

    nf_say "   base=$TGT  platform=$(nf_human $PT)  dtb=$(nf_human $DBSZ)"
    nf_say "   ramdisk=$SRC_SLOT 槽 $SEGSRC 的 recovery 段 $(nf_human $SEGLEN)"
    NEWVRS=$(( PT + SEGLEN ))
    case "$(nf_size "$TGT")" in
        ''|*[!0-9]*) nf_die "读不到 $TGT 容量" ;;
    esac

    rm -f "$OUT"
    dd if="$TGT" bs=4096 count=$(( PGT / 4096 )) of="$OUT" 2>/dev/null || nf_die "拷 header 失败"
    [ -s "$OUT" ] || nf_die "临时镜像建不出来（/tmp 写不进？）"
    put_u32 "$OUT" 24 "$NEWVRS"
    put_u32 "$OUT" 2116 2
    put_u32 "$OUT" 2120 "$ESZ"
    # platform：整页直拷，剩下不足一页的用 bs=1 补
    _pq=$(( PT / PGT )); _pr=$(( PT % PGT ))
    dd if="$TGT" bs=4096 skip=$(( PGT / 4096 )) count="$_pq" 2>/dev/null >> "$OUT" || nf_die "拷 platform 失败"
    if [ "$_pr" -gt 0 ]; then
        dd if="$TGT" bs=1 skip=$(( PGT + _pq * PGT )) count="$_pr" 2>/dev/null >> "$OUT" || nf_die "拷 platform 尾段失败"
    fi
    # ramdisk 段：源偏移不一定页对齐，先啃非对齐头、再整页拷、最后补尾
    _so=$(( PGSEG + SEGOFF )); _sr=$(( _so % 4096 )); _len=$SEGLEN
    if [ "$_sr" -gt 0 ]; then
        _h=$(( 4096 - _sr )); [ "$_h" -gt "$_len" ] && _h=$_len
        dd if="$SEGSRC" bs=1 skip="$_so" count="$_h" 2>/dev/null >> "$OUT" || nf_die "拷 ramdisk 段失败"
        _so=$(( _so + _h )); _len=$(( _len - _h ))
    fi
    _bq=$(( _len / 4096 ))
    if [ "$_bq" -gt 0 ]; then
        dd if="$SEGSRC" bs=4096 skip=$(( _so / 4096 )) count="$_bq" 2>/dev/null >> "$OUT" || nf_die "拷 ramdisk 段失败"
        _so=$(( _so + _bq * 4096 )); _len=$(( _len - _bq * 4096 ))
    fi
    if [ "$_len" -gt 0 ]; then
        dd if="$SEGSRC" bs=1 skip="$_so" count="$_len" 2>/dev/null >> "$OUT" || nf_die "拷 ramdisk 段失败"
    fi
    # 后面全部按算出来的长度走，不再依赖 nf_size（它对 /tmp 普通文件以前返回空）
    _sz=$(( PGT + PT + SEGLEN ))
    _pad=$(( (PGT - _sz % PGT) % PGT ))
    [ "$_pad" -gt 0 ] && dd if=/dev/zero bs=1 count="$_pad" 2>/dev/null >> "$OUT"
    _sz=$(( _sz + _pad ))
    dd if="$TGT" bs=1 skip="$DBOFF" count="$DBSZ" 2>/dev/null >> "$OUT" || nf_die "拷 dtb 失败"
    _sz=$(( _sz + DBSZ ))
    # 页对齐 → 表
    _pad=$(( (PGT - _sz % PGT) % PGT ))
    [ "$_pad" -gt 0 ] && dd if=/dev/zero bs=1 count="$_pad" 2>/dev/null >> "$OUT"
    _sz=$(( _sz + _pad ))

    dd if=/dev/zero bs=1 count=$(( ESZ * 2 )) of="$TBLF" 2>/dev/null
    put_u32 "$TBLF" 0 "$PT"
    put_u32 "$TBLF" 4 0
    put_u32 "$TBLF" 8 1
    put_u32 "$TBLF" "$ESZ" "$SEGLEN"
    put_u32 "$TBLF" $(( ESZ + 4 )) "$PT"
    put_u32 "$TBLF" $(( ESZ + 8 )) 2
    printf 'recovery' | dd of="$TBLF" bs=1 seek=$(( ESZ + 12 )) conv=notrunc 2>/dev/null
    dd if="$TBLF" bs=1 count=$(( ESZ * 2 )) 2>/dev/null >> "$OUT"
    _sz=$(( _sz + ESZ * 2 ))
    _pad=$(( (ESZ - _sz % ESZ) % ESZ ))
    [ "$_pad" -gt 0 ] && dd if=/dev/zero bs=1 count="$_pad" 2>/dev/null >> "$OUT"
    _sz=$(( _sz + _pad ))

    # 补零到 64 MiB：先按页对齐，再整块 4096 追加，尾巴用 bs=1（不再调 nf_size）
    [ "$_sz" -le "$MAXSZ" ] || nf_die "重打包后 $(nf_human $_sz)，超过 64 MiB，装不下"
    _hd=$(( (PGT - _sz % PGT) % PGT ))
    if [ "$_hd" -gt 0 ]; then
        dd if=/dev/zero bs=1 count="$_hd" 2>/dev/null >> "$OUT"
        _sz=$(( _sz + _hd ))
    fi
    _rest=$(( MAXSZ - _sz ))
    if [ "$_rest" -gt 0 ]; then
        dd if=/dev/zero bs=4096 count=$(( _rest / 4096 )) 2>/dev/null >> "$OUT"
        _r=$(( _rest % 4096 ))
        [ "$_r" -gt 0 ] && dd if=/dev/zero bs=1 count="$_r" 2>/dev/null >> "$OUT"
        _sz=$(( _sz + _rest ))
    fi
    fix_cmdline "$OUT"

    # 自校验：解析自己的产出
    _i=$(vb_info "$OUT") || nf_die "产出的镜像头坏了"
    set -- $_i
    [ "$1" = "$PGT" ] || nf_die "page 不对"
    [ "$2" = "$NEWVRS" ] || nf_die "vendor_ramdisk_size 不对（$2 != $NEWVRS）"
    [ "$4" = "2" ] || nf_die "表项数不是 2"
    [ "$8" = "$PT" ] || nf_die "platform 大小对不上"
    _i=$(vb_entry "$OUT" "$6" "$5" 1)
    set -- $_i
    [ "$1" = "$SEGLEN" ] && [ "$2" = "$PT" ] && [ "$3" = "2" ] && [ "$4" = "recovery" ] \
        || nf_die "第二个表项不对（$1/$2/$3/$4）"
    [ "$(nf_size "$OUT")" = "$MAXSZ" ] || nf_die "产出大小不是 64 MiB"
    [ "$SEGLEN" -ge "$MIN_SEG" ] || nf_die "自校验：ramdisk 段只有 $SEGLEN B，小于 $(nf_human "$MIN_SEG")"
    RES_MD=$(nf_md5 "$OUT"); RES_VRS=$NEWVRS; RES_SEGLEN=$SEGLEN
}

nf_say "== 当前槽 $CUR，目标槽: $TARGETS，模式: $MODE"
# 安装模式下，若两个槽都没有 TWRP ramdisk（都 < 2 MiB，即都是官方 recovery），
# 不再直接报错退出：自动降级成救砖模式，用 /cust 里的段重拼。
# 代价：段旧则界面/功能可能降级，但装得上；要最新界面请用 fastboot 刷最新 vendor_boot。
if [ "$MODE" = inject ]; then
    if ! _i=$(pick_ramdisk); then
        nf_say "[ramdisk] 两个槽的 recovery 段都小于 $(nf_human "$MIN_SEG")（两槽都是官方 recovery）"
        nf_say "           自动改用救砖模式：用 /cust/TWRP-1/tools/overlay_seg_229912.bin 重拼"
        MODE=rebuild
        [ -n "$SEG" ] || SEG=/cust/TWRP-1/tools/overlay_seg_229912.bin
    fi
fi

# clone / rebuild 需要先备好镜像
if [ "$MODE" = clone ]; then
    _i=$(pick_ramdisk) || nf_die "两个槽的 recovery 段都小于 $(nf_human "$MIN_SEG")：没有可克隆的 TWRP 镜像"
    set -- $_i
    SRC_SLOT=$1; SEGSRC=$2; SEGLEN=$3
    [ "$SRC_SLOT" = "$CUR" ] || nf_say "[ramdisk] 当前槽 $CUR 是官方 recovery，改为克隆 $SRC_SLOT 槽的整份镜像"
    MD=$(dd if="$SEGSRC" bs=1M count=64 2>/dev/null | md5sum | cut -d' ' -f1)
    nf_say "== 克隆模式：源 $SEGSRC md5 $MD"
elif [ "$MODE" = rebuild ]; then
    [ -n "$SEG" ] || SEG=/cust/TWRP-1/tools/overlay_seg_229912.bin
    nf_cust_mount || nf_die "读不到 /cust/TWRP-1（lenovocust 没挂上），先解决挂载再装"
    [ -f "$SEG" ] || nf_die "指定的段文件不存在：$SEG"
    _ssz=$(nf_size "$SEG")
    nf_ge "$_ssz" "$MIN_SEG" || nf_die "指定的段只有 $(nf_human "$_ssz")（< $(nf_human "$MIN_SEG")），不像 TWRP ramdisk，拒绝使用"
    nf_say "   [!] 救砖模式：用 $SEG（$(nf_human "$_ssz")）重拼，段旧就会降级"
    sh "$NF/nf_vb_patch.sh" --out "$OUT" --seg "$SEG" || nf_die "拼装/自校验失败，已中止（没写任何分区）"
    MD=$(nf_md5 "$OUT")
    nf_say "== 救砖模式：镜像 md5 $MD"
fi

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
    if ! nf_ge "$CAP" "$MAXSZ"; then
        nf_die "vendor_boot_$s 只有 $CAP B，装不下 64 MiB 镜像"
    fi
    if [ "$MODE" = clone ] && [ "$s" = "${SRC_SLOT#_}" ]; then
        nf_say "[跳过] vendor_boot_$s 就是克隆源，本来同一份（md5 $MD）"
        continue
    fi
    if [ "$MODE" = inject ]; then
        nf_say "== 重打包 vendor_boot_$s（base=该槽，ramdisk=当前槽 TWRP）"
        build_inject "$TGT" || nf_die "重打包/自校验失败，没写任何分区"
        MD=$RES_MD; NEWVRS=$RES_VRS; SEGLEN=$RES_SEGLEN
        nf_say "   产出 $(nf_human $MAXSZ)  md5 $MD  ramdisk $NEWVRS"
    fi
    if [ "$WRITE" -eq 0 ]; then
        nf_say "[演练] 将把镜像写入 vendor_boot_$s（$CAP B）"
        continue
    fi
    nf_say "== 写 vendor_boot_$s"
    nf_setrw "$TGT" || nf_die "vendor_boot_$s 是只读的，清不掉只读标志"
    if [ "$MODE" = clone ]; then
        ERR=$(dd if="$SEGSRC" of="$TGT" bs=4096 conv=fsync 2>&1 >/dev/null)
    else
        ERR=$(dd if="$OUT" of="$TGT" bs=4096 conv=fsync 2>&1 >/dev/null)
    fi
    if [ $? -ne 0 ]; then
        nf_say "   dd 报错：$ERR"
        nf_die "写 vendor_boot_$s 失败"
    fi
    sync
    RB=$(dd if="$TGT" bs=1M count=64 2>/dev/null | md5sum | cut -d' ' -f1)
    if [ "$RB" != "$MD" ]; then
        nf_die "vendor_boot_$s 回读不一致（$RB != $MD），立刻停手"
    fi
    nf_say "   回读一致 $RB"
done

if [ "$WRITE" -eq 1 ] && [ "$MODE" != rebuild ]; then
    nf_say "== 同步 /cust 段"
    if [ "$MODE" = inject ]; then
        sync_cust "$OUT"
    else
        sync_cust "$SEGSRC"
    fi
fi

if [ "$WRITE" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] 目标 $TARGETS。确认后点写盘模式才真写。"
else
    nf_say ""
    nf_say "完成：$TARGETS 槽已是本 TWRP（ramdisk 来自当前槽，platform/dtb 用各槽自己的）"
fi
exit 0
