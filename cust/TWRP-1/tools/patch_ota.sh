#!/system/bin/sh
# patch_ota_vendor_boot.sh —— 在 TWRP 里把自家 overlay 段拼进“另一槽”的官方 vendor_boot
#
# 用途：OTA 把官方 vendor_boot 写进非当前槽后，直接在 TWRP 里修补该槽，
#       这样重启切槽后仍然能进本 TWRP。
#
# 只做两件事：
#   1. 目标槽 vendor_boot 的 platform 段 / dtb 逐字节保留
#   2. 把 type=2 recovery 段换成 /cust 里的 overlay 段（2299-12-05 版）
#
# 用法：
#   patch_ota_vendor_boot.sh                  # 只生成到 /tmp 并打印校验，不写分区
#   patch_ota_vendor_boot.sh --write          # 生成后真正写入另一槽
#   patch_ota_vendor_boot.sh --slot a|b       # 指定目标槽（默认：不是当前槽的那个）
#   patch_ota_vendor_boot.sh --base FILE --out FILE   # 用文件代替分区（离线测试）
#   patch_ota_vendor_boot.sh --seg FILE       # 指定 overlay 段文件
#
# 退出码：0 成功，1 参数/输入错，2 自校验失败（不要刷）

PAGE=4096
LIMIT=67108864
MAGIC=VNDRBOOT
SEG_DEF=/cust/TWRP-1/tools/overlay_seg_229912.bin
BYNAME=/dev/block/by-name

say() { echo "$*"; }
die() { echo "[错误] $*"; exit 1; }

u32() { od -An -tu4 -j "$2" -N4 "$1" 2>/dev/null | tr -d ' \n'; }

put_u32() { # file offset value
  _f=$1; _o=$2; _v=$3
  _b0=$((_v & 255)); _b1=$(((_v >> 8) & 255)); _b2=$(((_v >> 16) & 255)); _b3=$(((_v >> 24) & 255))
  _o0=$(printf '%03o' "$_b0"); _o1=$(printf '%03o' "$_b1"); _o2=$(printf '%03o' "$_b2"); _o3=$(printf '%03o' "$_b3")
  printf "\\$_o0\\$_o1\\$_o2\\$_o3" | dd of="$_f" bs=1 seek="$_o" conv=notrunc 2>/dev/null
}

fsize() { stat -c %s "$1" 2>/dev/null || echo 0; }
fmd5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
pad_to_page() { # 已写文件路径
  _s=$(fsize "$1"); _r=$(( (_s % PAGE) )); [ "$_r" -eq 0 ] && return 0
  dd if=/dev/zero bs=1 count=$(( PAGE - _r )) 2>/dev/null >> "$1"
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
    --slot) SLOT="$2"; shift ;;
    --base) BASE="$2"; shift ;;
    --out)  OUT="$2"; shift ;;
    --seg)  SEG="$2"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) die "不认识的参数 $1" ;;
  esac
  shift
done

# ---------- 目标槽 ----------
CUR=$(getprop ro.boot.slot_suffix 2>/dev/null)
[ -z "$CUR" ] && CUR=$(cat /proc/cmdline 2>/dev/null | tr ' ' '\n' | grep -m1 'androidboot.slot_suffix=' | cut -d= -f2)
if [ -z "$SLOT" ]; then
  case "$CUR" in
    _a) SLOT=b ;; _b) SLOT=a ;;
    *) SLOT=b ;;
  esac
fi

if [ -z "$BASE" ]; then
  BASE=$BYNAME/vendor_boot_$SLOT
  [ -e "$BASE" ] || die "找不到分区 $BASE（TWRP 里应有 $BYNAME/vendor_boot_$SLOT）"
fi
[ -e "$BASE" ] || die "找不到输入 $BASE"
[ -f "$SEG" ] || die "找不到 overlay 段 $SEG（应先放进 /cust/TWRP-1/tools/）"

say "当前槽 : ${CUR:-未知}"
say "目标槽 : $SLOT   （$BASE）"
say "overlay: $SEG  $(fsize "$SEG") B  md5 $(fmd5 "$SEG")"

# ---------- 读 base 头 ----------
M=$(dd if="$BASE" bs=1 count=8 2>/dev/null | tr -d '\000')
[ "$M" = "$MAGIC" ] && [ -n "$M" ] || die "输入不是 vendor_boot（magic=$M）；该槽可能还没被 OTA 写入"
HDRV=$(u32 "$BASE" 8)
PGSZ=$(u32 "$BASE" 12)
[ "$HDRV" = "4" ] || die "只支持 header v4（这份是 v$HDRV）"
[ "$PGSZ" = "4096" ] || die "只支持 page 4096（这份是 $PGSZ）"

VRS=$(u32 "$BASE" 24)         # 0x18 vendor_ramdisk_size
DTBSZ=$(u32 "$BASE" 2100)     # 0x834 dtb_size
DTB_OFF=$(( PAGE + VRS )); DTB_OFF=$(( DTB_OFF + ((PAGE - DTB_OFF % PAGE) % PAGE) ))
TBL=$(( DTB_OFF + DTBSZ )); TBL=$(( TBL + ((PAGE - TBL % PAGE) % PAGE) ))
P=$(u32 "$BASE" "$TBL")       # entry0.size = platform 大小
[ "$P" -gt 0 ] || die "读不到 platform 大小（表位置 $TBL）"

SEGLEN=$(fsize "$SEG")
[ "$SEGLEN" -gt 0 ] || die "overlay 段为空"

# ---------- 目标分区容量检查 ----------
if [ -z "$OUT" ]; then
  OUT=/tmp/vendor_boot_patched_$SLOT.img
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

say "base    : $P  B platform  $DTBSZ B dtb  cmdline $(dd if="$BASE" bs=1 skip=28 count=2048 2>/dev/null | tr -d '\000')"

# ---------- 组装 ----------
: > "$OUT" || die "无法写入 $OUT"
dd if="$BASE" bs=$PAGE count=1 2>/dev/null >> "$OUT"          # 1. 头
append_block "$BASE" "$PAGE" "$P" "$OUT"                       # 2. platform
cat "$SEG" >> "$OUT"                                           # 3. overlay 段
pad_to_page "$OUT"
NDTB=$(fsize "$OUT")
append_block "$BASE" "$DTB_OFF" "$DTBSZ" "$OUT"                # 4. dtb
pad_to_page "$OUT"
NTBL=$(fsize "$OUT")
dd if="$BASE" bs=1 skip="$TBL" count=216 2>/dev/null >> "$OUT" # 5. 表（原样拷两条目）
SZ=$(fsize "$OUT")
[ "$SZ" -le "$LIMIT" ] || die "组装后 $SZ B 超过 64 MiB"
dd if=/dev/zero bs=1 count=$(( LIMIT - SZ )) 2>/dev/null >> "$OUT"

put_u32 "$OUT" 24 $(( P + SEGLEN ))                            # 6. 补头字段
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
PL1=$(dd if="$BASE" bs=1 skip=$PAGE count=$P 2>/dev/null | md5sum | cut -d' ' -f1)
PL2=$(dd if="$OUT" bs=1 skip=$PAGE count=$P 2>/dev/null | md5sum | cut -d' ' -f1)
[ "$PL1" = "$PL2" ] || { say "[x] platform 与 base 不一致"; RC=2; }
DT1=$(dd if="$BASE" bs=1 skip=$DTB_OFF count=$DTBSZ 2>/dev/null | md5sum | cut -d' ' -f1)
DT2=$(dd if="$OUT" bs=1 skip=$NDTB count=$DTBSZ 2>/dev/null | md5sum | cut -d' ' -f1)
[ "$DT1" = "$DT2" ] || { say "[x] dtb 与 base 不一致"; RC=2; }
[ "$(u32 "$OUT" $(( NTBL + 8 )))" = "1" ] || { say "[x] entry0 type != 1"; RC=2; }
[ "$(u32 "$OUT" "$(( NTBL + 108 + 8 ))")" = "2" ] || { say "[x] entry1 type != 2"; RC=2; }
[ "$(dd if="$OUT" bs=1 skip=$(( PAGE + P )) count=$SEGLEN 2>/dev/null | md5sum | cut -d' ' -f1)" = "$(fmd5 "$SEG")" ] || { say "[x] recovery 段内容不符"; RC=2; }

OUTMD5=$(fmd5 "$OUT")
say ""
say "输出    : $OUT"
say "          $OUTSZ B  md5 $OUTMD5"
say "自校验  : platform 一致 / dtb 一致 / 表项正确 / 段内容一致 → $([ $RC -eq 0 ] && echo 通过 || echo 失败)"

if [ "$RC" -ne 0 ]; then
  say "[停止] 校验没过，不要写入分区。"
  exit 2
fi

# ---------- 写入 ----------
if [ "$WRITE" -eq 0 ]; then
  say ""
  say "[演练模式] 只生成文件，没有写分区。"
  say "确认无误后加 --write 才会写 $BASE。"
  exit 0
fi

TGT=$BYNAME/vendor_boot_$SLOT
[ -b "$TGT" ] || die "目标分区 $TGT 不存在"
say ""
say "写入    : $TGT ..."
dd if="$OUT" of="$TGT" bs=$PAGE conv=fsync 2>&1 | tail -1
sync
say "回读校验: $(dd if="$TGT" bs=1 count=$LIMIT 2>/dev/null | md5sum | cut -d' ' -f1)  (应等于 $OUTMD5)"
say ""
say "完成。重启后 bootloader 切到 $SLOT 槽即可继续使用 TWRP。"
say "回退：把该槽刷回官方 vendor_boot，或 fastboot --set-active=${CUR#_}"
exit 0
