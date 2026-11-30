#!/system/bin/sh
# nf_vb_patch.sh —— 把自家 overlay 段拼进 vendor_boot（platform / dtb 逐字节不动）
#
# 这是 TWRP 侧唯一的“造镜像”引擎，nf_twrp.sh 调用它写两个槽。
# 逻辑与 PC 上验证过的 patch_ota_vendor_boot.sh 完全一致：
#   1. platform 段、dtb 段逐字节照搬 base
#   2. type=2 recovery 段换成 /cust 里的 overlay 段
#   3. 头里只改 vendor_ramdisk_size，cmdline 补 androidboot.selinux=permissive
#   4. 出文件后自校验（大小 / platform / dtb / 表项 / 段 md5），不过就不写分区
#
# 用法:
#   nf_vb_patch.sh                       # 演练：用当前槽当 base，出 /tmp 文件
#   nf_vb_patch.sh --write               # 写入“另一个”槽
#   nf_vb_patch.sh --slot a|b            # 指定目标槽
#   nf_vb_patch.sh --base FILE --out FILE --seg FILE   # 离线/测试
#
# 退出码: 0 成功，1 输入错，2 自校验失败（绝对不要刷）

PAGE=4096
LIMIT=67108864
MAGIC=VNDRBOOT
SEG_DEF=/cust/TWRP-1/tools/overlay_seg_229912.bin
BYNAME=/dev/block/by-name

say() { echo "$*"; echo "$*" >>"${NF_LOG:-/tmp/nf.log}" 2>/dev/null; }
die() { say "[错误] $*"; exit 1; }
# 只读块设备清标志：OTA 写过的槽整体 ro=1，dd 进去就是 EROFS（本脚本不 source nf_lib，自带一份）
nf_setrw() {
  r=$(readlink -f "$1" 2>/dev/null); [ -n "$r" ] || return 1
  b=$(basename "$r")
  [ "$(cat "/sys/class/block/$b/ro" 2>/dev/null)" = "1" ] || return 0
  blockdev --setrw "$r" 2>/dev/null || blockdev --setrw "$1" 2>/dev/null
  [ "$(cat "/sys/class/block/$b/ro" 2>/dev/null)" = "1" ] && { say "[警告] $1（$b）只读标志清不掉，写入会失败"; return 1; }
  say "   $b 原来是只读（被 OTA 写过），已改回可写"
  return 0
}

u32() { od -An -tu4 -j "$2" -N4 "$1" 2>/dev/null | tr -d ' \n'; }

put_u32() { # 文件 偏移 值
  _f=$1; _o=$2; _v=$3
  _b0=$((_v & 255)); _b1=$(((_v >> 8) & 255)); _b2=$(((_v >> 16) & 255)); _b3=$(((_v >> 24) & 255))
  _o0=$(printf '%03o' "$_b0"); _o1=$(printf '%03o' "$_b1"); _o2=$(printf '%03o' "$_b2"); _o3=$(printf '%03o' "$_b3")
  printf "\\$_o0\\$_o1\\$_o2\\$_o3" | dd of="$_f" bs=1 seek="$_o" conv=notrunc 2>/dev/null
}

fsize() { stat -c %s "$1" 2>/dev/null || echo 0; }
fmd5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }

pad_to_page() {
  _s=$(fsize "$1"); _r=$(( _s % PAGE )); [ "$_r" -eq 0 ] && return 0
  dd if=/dev/zero bs=1 count=$(( PAGE - _r )) 2>/dev/null >> "$1"
}

# 字节级截取校验：大段一定走 bs=4096，只把头/尾不足一页的部分用 bs=1，
# 否则 25 MB 的 platform 用 bs=1 逐字节读在手机上要一两分钟，看着像卡死。
slice_md5() { # 文件 偏移 长度
  _f=$1; _o=$2; _l=$3
  _r=$(( (PAGE - _o % PAGE) % PAGE )); [ "$_r" -gt "$_l" ] && _r=$_l
  _pg=$(( (_l - _r) / PAGE )); _rm=$(( (_l - _r) % PAGE ))
  {
    [ "$_r" -gt 0 ]  && dd if="$_f" bs=1 skip="$_o" count="$_r" 2>/dev/null
    [ "$_pg" -gt 0 ] && dd if="$_f" bs=$PAGE skip=$(( (_o + _r) / PAGE )) count="$_pg" 2>/dev/null
    [ "$_rm" -gt 0 ] && dd if="$_f" bs=1 skip=$(( _o + _r + _pg * PAGE )) count="$_rm" 2>/dev/null
  } | md5sum | cut -d' ' -f1
}

# 补零到指定大小（也走整页，最后不足一页才用 bs=1）
pad_zero() { # 文件 目标大小
  _f=$1; _t=$2; _s=$(fsize "$_f"); _n=$(( _t - _s ))
  [ "$_n" -le 0 ] && return 0
  _pg=$(( _n / PAGE ))
  [ "$_pg" -gt 0 ] && dd if=/dev/zero bs=$PAGE count="$_pg" 2>/dev/null >> "$_f"
  _rm=$(( _n - _pg * PAGE ))
  [ "$_rm" -gt 0 ] && dd if=/dev/zero bs=1 count="$_rm" 2>/dev/null >> "$_f"
}

append_block() { # src soff len dst
  _src=$1; _soff=$2; _len=$3; _dst=$4
  _pages=$(( _len / PAGE )); _rem=$(( _len % PAGE ))
  if [ "$_pages" -gt 0 ]; then
    dd if="$_src" bs=$PAGE skip=$(( _soff / PAGE )) count=$_pages 2>/dev/null >> "$_dst"
  fi
  if [ "$_rem" -gt 0 ]; then
    dd if="$_src" bs=1 skip=$(( _soff + _pages * PAGE )) count=$_rem 2>/dev/null >> "$_dst"
  fi
}

# ---------- 参数 ----------
BASE=""; OUT=""; SEG="$SEG_DEF"; SLOT=""; WRITE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --write) WRITE=1 ;;
    --slot)  SLOT="$2"; shift ;;
    --base)  BASE="$2"; shift ;;
    --out)   OUT="$2"; shift ;;
    --seg)   SEG="$2"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "不认识的参数 $1" ;;
  esac
  shift
done

CUR=$(getprop ro.boot.slot_suffix 2>/dev/null)
[ -z "$CUR" ] && CUR=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null | grep -m1 'androidboot.slot_suffix=' | cut -d= -f2)
if [ -z "$SLOT" ]; then
  case "$CUR" in
    _a) SLOT=b ;; _b) SLOT=a ;; *) SLOT=b ;;
  esac
fi

# base 默认用当前槽真分区：它的 platform / dtb 本来就是官方的
if [ -z "$BASE" ]; then
  BASE=$BYNAME/vendor_boot${CUR:-_a}
  [ -e "$BASE" ] || BASE=$BYNAME/vendor_boot_$SLOT
fi
[ -e "$BASE" ] || die "找不到输入 $BASE"
# 默认段在 /cust 里，TWRP 不会自动挂 lenovocust，没挂就先挂上
if [ ! -f "$SEG" ]; then
  mkdir -p /cust 2>/dev/null
  mount -t ext4 /dev/block/by-name/lenovocust /cust 2>/dev/null || mount -t ext4 -o ro /dev/block/by-name/lenovocust /cust 2>/dev/null
  [ -f "$SEG" ] && say "== 已挂载 lenovocust -> /cust"
fi
[ -f "$SEG" ] || die "找不到 overlay 段 $SEG（应先放进 /cust/TWRP-1/tools/）"

say "当前槽 : ${CUR:-未知}"
say "目标槽 : $SLOT   （写入 $BYNAME/vendor_boot_$SLOT）"
say "base   : $BASE"
say "overlay: $SEG  $(fsize "$SEG") B  md5 $(fmd5 "$SEG")"

M=$(dd if="$BASE" bs=1 count=8 2>/dev/null | tr -d '\000')
[ "$M" = "$MAGIC" ] || die "输入不是 vendor_boot（magic=$M）"
HDRV=$(u32 "$BASE" 8); PGSZ=$(u32 "$BASE" 12)
[ "$HDRV" = "4" ] || die "只支持 header v4（这份是 v$HDRV）"
[ "$PGSZ" = "4096" ] || die "只支持 page 4096（这份是 $PGSZ）"

VRS=$(u32 "$BASE" 24)
DTBSZ=$(u32 "$BASE" 2100)
DTB_OFF=$(( PAGE + VRS )); DTB_OFF=$(( DTB_OFF + ((PAGE - DTB_OFF % PAGE) % PAGE) ))
TBL=$(( DTB_OFF + DTBSZ )); TBL=$(( TBL + ((PAGE - TBL % PAGE) % PAGE) ))
P=$(u32 "$BASE" "$TBL")
[ "$P" -gt 0 ] || die "读不到 platform 大小（表位置 $TBL）"

SEGLEN=$(fsize "$SEG")
[ "$SEGLEN" -gt 0 ] || die "overlay 段为空"

if [ -z "$OUT" ]; then
  OUT=/tmp/vendor_boot_patched_$SLOT.$$.img
  if [ -b "$BASE" ]; then
    DEVN=$(basename "$(readlink -f "$BASE")")
    SEC=$(cat "/sys/class/block/$DEVN/size" 2>/dev/null)
    if [ -n "$SEC" ]; then
      CAP=$(( SEC * 512 ))
      say "分区容量: $CAP B"
      [ "$CAP" -ge "$LIMIT" ] || die "分区只有 $CAP B，装不下 $LIMIT B 的镜像"
    fi
  fi
fi

say "platform: $P B   dtb: $DTBSZ B"

# ---------- 组装 ----------
: > "$OUT" || die "无法写入 $OUT"
dd if="$BASE" bs=$PAGE count=1 2>/dev/null >> "$OUT"
append_block "$BASE" "$PAGE" "$P" "$OUT"
cat "$SEG" >> "$OUT"
pad_to_page "$OUT"
NDTB=$(fsize "$OUT")
append_block "$BASE" "$DTB_OFF" "$DTBSZ" "$OUT"
pad_to_page "$OUT"
NTBL=$(fsize "$OUT")
dd if="$BASE" bs=1 skip="$TBL" count=216 2>/dev/null >> "$OUT"
SZ=$(fsize "$OUT")
[ "$SZ" -le "$LIMIT" ] || die "组装后 $SZ B 超过 64 MiB"
pad_zero "$OUT" "$LIMIT"

put_u32 "$OUT" 24 $(( P + SEGLEN ))
CMD=$(dd if="$BASE" bs=1 skip=28 count=2048 2>/dev/null | tr -d '\000')
case "$CMD" in
  *androidboot.selinux=permissive*) : ;;
  *) printf '%s' " androidboot.selinux=permissive" | dd of="$OUT" bs=1 seek=$(( 28 + ${#CMD} )) conv=notrunc 2>/dev/null ;;
esac
put_u32 "$OUT" "$NTBL" "$P"
put_u32 "$OUT" $(( NTBL + 4 )) 0
put_u32 "$OUT" $(( NTBL + 108 )) "$SEGLEN"
put_u32 "$OUT" $(( NTBL + 112 )) "$P"

# ---------- 自校验 ----------
RC=0
OUTSZ=$(fsize "$OUT")
[ "$OUTSZ" = "$LIMIT" ] || { say "[x] 大小 $OUTSZ != $LIMIT"; RC=2; }
[ "$(u32 "$OUT" 24)" = "$(( P + SEGLEN ))" ] || { say "[x] vendor_ramdisk_size 不对"; RC=2; }
PL1=$(slice_md5 "$BASE" "$PAGE" "$P")
PL2=$(slice_md5 "$OUT"  "$PAGE" "$P")
[ "$PL1" = "$PL2" ] || { say "[x] platform 与 base 不一致（$PL1 != $PL2）"; RC=2; }
DT1=$(slice_md5 "$BASE" "$DTB_OFF" "$DTBSZ")
DT2=$(slice_md5 "$OUT"  "$NDTB"    "$DTBSZ")
[ "$DT1" = "$DT2" ] || { say "[x] dtb 与 base 不一致"; RC=2; }
[ "$(u32 "$OUT" $(( NTBL + 8 )))" = "1" ] || { say "[x] entry0 type != 1"; RC=2; }
[ "$(u32 "$OUT" $(( NTBL + 108 + 8 )))" = "2" ] || { say "[x] entry1 type != 2"; RC=2; }
[ "$(slice_md5 "$OUT" $(( PAGE + P )) "$SEGLEN")" = "$(fmd5 "$SEG")" ] || { say "[x] recovery 段内容不符"; RC=2; }

OUTMD5=$(fmd5 "$OUT")
say "输出   : $OUT  $OUTSZ B  md5 $OUTMD5"
say "自校验 : $([ "$RC" -eq 0 ] && echo 通过 || echo 失败)"

if [ "$RC" -ne 0 ]; then
  say "[停止] 校验没过，不写分区。"
  exit 2
fi

if [ "$WRITE" -eq 0 ]; then
  say "[演练] 只生成文件，没有写分区。"
  exit 0
fi

TGT=$BYNAME/vendor_boot_$SLOT
[ -b "$TGT" ] || die "目标分区 $TGT 不存在"
say "写入   : $TGT"
nf_setrw "$TGT"
dd if="$OUT" of="$TGT" bs=$PAGE conv=fsync 2>&1 | tail -1
sync
RB=$(slice_md5 "$TGT" 0 "$LIMIT")
say "回读   : $RB  (应等于 $OUTMD5)"
[ "$RB" = "$OUTMD5" ] || { say "[x] 回读不一致，写入失败"; exit 2; }
say "完成：vendor_boot_$SLOT 已是本 TWRP"
exit 0
