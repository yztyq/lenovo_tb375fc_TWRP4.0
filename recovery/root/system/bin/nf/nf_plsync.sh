#!/system/bin/sh
# nf_plsync.sh —— 补丁级同步（TWRP 的 security_patch 改成跟系统一致，再换掉当前槽的 TWRP）
#
# 背景：TWRP 的 vendor_boot 里 recovery 段是「4 字节 0x00 + zstd 帧」的 cpio，
# 补丁级写在 cpio 根目录的 prop.default 里：
#     ro.build.version.security_patch=2299-12-05
#     ro.vendor.build.security_patch=2299-12-05
# （2299-12 是刻意的假值：只为了让 TZ/KeyMint 的 ">=" 比较过关）
# 这个脚本把这两行改成系统当前的真实值，重压回 zstd、重新拼 vendor_boot、
# 自校验通过后写回「当前槽」，然后重启。
#
# 依赖：/system/bin/nf/zstd（CI 编的静态 aarch64 zstd，随 ramdisk 一起进来）
#       /system/bin/nf/magisk/magiskboot（拆/装 cpio）
#       /system/bin/nf/nf_vb_patch.sh（组装 + 写分区 + 自校验）
#
# 用法：
#   nf_plsync.sh              # 同步并重启
#   nf_plsync.sh --dry        # 只算不写（出文件、打印结论，不写分区不重启）
#   nf_plsync.sh --no-reboot  # 写分区但不重启
#
# 退出码：0 成功；1 环境/输入问题；2 自校验或写入失败

. /system/bin/nf/nf_lib.sh 2>/dev/null

PAGE=4096
LIMIT=67108864
BYNAME=/dev/block/by-name
ZSTD=/system/bin/nf/zstd
MAGISKBOOT=/system/bin/nf/magisk/magiskboot
VB_PATCH=/system/bin/nf/nf_vb_patch.sh
WORK=/tmp/nf_plsync
DRY=0
REBOOT=1

while [ $# -gt 0 ]; do
  case "$1" in
    --dry) DRY=1; REBOOT=0 ;;
    --no-reboot) REBOOT=0 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) nf_die "不认识的参数 $1" ;;
  esac
  shift
done

u32() { od -An -tu4 -j "$2" -N4 "$1" 2>/dev/null | tr -d ' \n'; }
fsz() { stat -c %s "$1" 2>/dev/null || echo 0; }

# 从 build.prop 里取某个键的值（toybox 里没有 awk，只用 grep + cut）
prop_of() { # 文件 键
  [ -f "$1" ] || return 1
  grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2-
}

# 找一个能读到的系统 build.prop（TWRP 里 /system 不一定会被挂上）
find_sys_prop() {
  for f in /system_root/system/build.prop /system/build.prop /system_root/build.prop; do
    if [ -f "$f" ] && prop_of "$f" ro.build.version.security_patch >/dev/null; then
      echo "$f"; return 0
    fi
  done
  return 1
}
find_vendor_prop() {
  for f in /system_root/vendor/build.prop /vendor/build.prop /vendor/etc/build.prop; do
    if [ -f "$f" ] && prop_of "$f" ro.vendor.build.security_patch >/dev/null; then
      echo "$f"; return 0
    fi
  done
  return 1
}

# 没挂上就自己挂一次（super 里的逻辑分区优先走 /dev/block/mapper）
try_mount() { # 说明 挂载点 候选设备...
  desc=$1; mnt=$2; shift 2
  mkdir -p "$mnt" 2>/dev/null
  for dev in "$@"; do
    [ -e "$dev" ] || continue
    for t in erofs ext4 f2fs; do
      if mount -t "$t" -o ro "$dev" "$mnt" 2>/dev/null; then
        nf_say "== 已挂载 $desc（$dev, $t）"
        return 0
      fi
    done
  done
  return 1
}

nf_say "========== 补丁级同步 =========="

CUR=$(nf_slot)
TGT=${CUR#_}
[ -n "$TGT" ] || TGT=a
BASE=$(nf_dev vendor_boot) || nf_die "找不到 vendor_boot 分区"
[ -b "$BASE" ] || nf_die "$BASE 不是块设备"
nf_say "当前槽 : $CUR     vendor_boot: $BASE"

[ -x "$ZSTD" ] || nf_die "缺少 $ZSTD（这版 TWRP 没带静态 zstd，先刷带它的镜像）"
[ -x "$MAGISKBOOT" ] || nf_die "缺少 $MAGISKBOOT"
[ -f "$VB_PATCH" ] || nf_die "缺少 $VB_PATCH"

# ---------- 1. 系统侧的目标补丁级 ----------
SP_SYS=$(find_sys_prop) || {
  try_mount system /system_root "/dev/block/mapper/system$CUR" "/dev/block/mapper/system" \
    "$BYNAME/system$CUR" "$BYNAME/system"
  SP_SYS=$(find_sys_prop) || SP_SYS=""
}
SP_VEN=$(find_vendor_prop) || {
  try_mount vendor /mnt/vendor "/dev/block/mapper/vendor$CUR" "/dev/block/mapper/vendor" \
    "$BYNAME/vendor$CUR" "$BYNAME/vendor"
  SP_VEN=$(find_vendor_prop) || SP_VEN=""
}

NEW_BUILD=""
NEW_VENDOR=""
[ -n "$SP_SYS" ] && NEW_BUILD=$(prop_of "$SP_SYS" ro.build.version.security_patch)
[ -n "$SP_VEN" ] && NEW_VENDOR=$(prop_of "$SP_VEN" ro.vendor.build.security_patch)
[ -n "$NEW_BUILD" ] || NEW_BUILD="$NEW_VENDOR"
[ -n "$NEW_VENDOR" ] || NEW_VENDOR="$NEW_BUILD"
[ -n "$NEW_BUILD" ] || nf_die "读不到系统补丁级（/system 和 /vendor 都没挂上）。请先在“挂载”页勾上 System / Vendor 再点一次。"
nf_say "系统补丁级：ro.build.version.security_patch=$NEW_BUILD  ro.vendor.build.security_patch=$NEW_VENDOR"
[ -n "$SP_SYS" ] && nf_say "  来源：$SP_SYS"
[ -n "$SP_VEN" ] && nf_say "  来源：$SP_VEN"

# ---------- 2. 定位 recovery 段 ----------
M=$(dd if="$BASE" bs=1 count=8 2>/dev/null | tr -d '\000')
[ "$M" = "VNDRBOOT" ] || nf_die "输入不是 vendor_boot（magic=$M）"
[ "$(u32 "$BASE" 8)" = "4" ] || nf_die "只支持 header v4"
VRS=$(u32 "$BASE" 24)
DTBSZ=$(u32 "$BASE" 2100)
DTB_OFF=$(( PAGE + VRS )); DTB_OFF=$(( DTB_OFF + ((PAGE - DTB_OFF % PAGE) % PAGE) ))
TBL=$(( DTB_OFF + DTBSZ )); TBL=$(( TBL + ((PAGE - TBL % PAGE) % PAGE) ))
P=$(u32 "$BASE" "$TBL")
REC_SZ=$(u32 "$BASE" $(( TBL + 108 )))
REC_OFF=$(u32 "$BASE" $(( TBL + 112 )))
nf_say "platform: $P B   recovery 段: $REC_OFF + $REC_SZ B"
[ "$REC_SZ" -gt 1048576 ] || nf_die "recovery 段大小异常（$REC_SZ）"

rm -rf "$WORK"; mkdir -p "$WORK" || nf_die "建不了 $WORK"
AVAIL=$(nf_free /tmp)
nf_say "临时空间: /tmp 剩 $(nf_human "${AVAIL:-0}")"
# cpio(103 MB) + zstd(31 MB) + 成品(64 MB) ≈ 200 MB，太挤就先说清楚
if [ -n "$AVAIL" ] && ! nf_ge "$AVAIL" 314572800; then
  nf_say "[警告] /tmp 可用空间不足 300 MB，可能中途写不下"
fi

# 取出这一段。注意：段起点 ABS 不一定落在一页边界上——platform 段大小是按字节算的，
# 不保证是 4 KiB 的整数倍（本机 platform=26496720，ABS=26500816，ABS%4096=3792）。
# 所以不能直接 dd bs=4096 skip=$((ABS/PAGE))：那样会整体前移 3792 字节，段头读成
# 603d4f6d，zstd 必然解压失败。正确做法是从 ABS 所在页边界整页读够，再按字节切。
ABS=$(( PAGE + REC_OFF ))
OIP=$(( ABS % PAGE ))
PAGES=$(( (OIP + REC_SZ + PAGE - 1) / PAGE ))
dd if="$BASE" bs=$PAGE skip=$(( ABS / PAGE )) count=$PAGES 2>/dev/null > "$WORK/seg.raw"
tail -c +$(( OIP + 1 )) "$WORK/seg.raw" | head -c "$REC_SZ" > "$WORK/seg.old"
rm -f "$WORK/seg.raw"
[ "$(fsz "$WORK/seg.old")" = "$REC_SZ" ] || nf_die "取段大小不符"

# 段 = 4 字节 0x00 + zstd 帧
dd if="$WORK/seg.old" bs=1 skip=4 of="$WORK/rec.zst" 2>/dev/null
head4=$(od -An -tx1 -N4 "$WORK/seg.old" | tr -d ' \n')
[ "$head4" = "00000000" ] || nf_say "[警告] 段头不是 00000000（是 $head4），仍按 4 字节前缀处理"

nf_say "== 解压 recovery 段（zstd）"
"$ZSTD" -d -q -f "$WORK/rec.zst" -o "$WORK/rec.cpio" || nf_die "zstd 解压失败"
nf_say "   cpio: $(fsz "$WORK/rec.cpio") B"

# ---------- 3. 改 prop.default ----------
nf_say "== 取 prop.default"
"$MAGISKBOOT" cpio "$WORK/rec.cpio" "extract prop.default $WORK/prop.default" >/dev/null 2>&1 \
  || nf_die "magiskboot 取 prop.default 失败"
[ -s "$WORK/prop.default" ] || nf_die "prop.default 是空的"

OLD_BUILD=$(prop_of "$WORK/prop.default" ro.build.version.security_patch)
OLD_VENDOR=$(prop_of "$WORK/prop.default" ro.vendor.build.security_patch)
nf_say "TWRP 现在的补丁级：$( [ -n "$OLD_BUILD" ] && echo "$OLD_BUILD" || echo '<无>') / $( [ -n "$OLD_VENDOR" ] && echo "$OLD_VENDOR" || echo '<无>')"

if [ "$OLD_BUILD" = "$NEW_BUILD" ] && [ "$OLD_VENDOR" = "$NEW_VENDOR" ]; then
  nf_say "两边已经一致，不需要重打。"
  [ "$DRY" -eq 0 ] && { nf_say "（没有写分区，也不会重启）"; }
  exit 0
fi

sed -e "s|^ro.build.version.security_patch=.*|ro.build.version.security_patch=$NEW_BUILD|" \
    -e "s|^ro.vendor.build.security_patch=.*|ro.vendor.build.security_patch=$NEW_VENDOR|" \
    "$WORK/prop.default" > "$WORK/prop.new" || nf_die "改 prop.default 失败"
diff "$WORK/prop.default" "$WORK/prop.new" | while read -r l; do nf_say "  $l"; done
grep -n 'security_patch' "$WORK/prop.new" | while read -r l; do nf_say "  新值 $l"; done

"$MAGISKBOOT" cpio "$WORK/rec.cpio" "add 0644 prop.default $WORK/prop.new" >/dev/null 2>&1 \
  || nf_die "magiskboot 写回 prop.default 失败"

# ---------- 4. 重压回 zstd ----------
nf_say "== 重新压 zstd（19 级，不带校验和，与官方成包一致）"
"$ZSTD" -19 -q -f --no-check "$WORK/rec.cpio" -o "$WORK/rec_new.zst" || nf_die "zstd 压缩失败"
{ printf '\000\000\000\000'; cat "$WORK/rec_new.zst"; } > "$WORK/seg.new"
SEGNEW=$(fsz "$WORK/seg.new")
nf_say "   新段: $SEGNEW B（旧 $REC_SZ B，差 $(( SEGNEW - REC_SZ ))）"

# ---------- 5. 重拼 vendor_boot ----------
nf_say "== 组装 vendor_boot（platform / dtb 照搬，只换 recovery 段）"
if [ "$DRY" -eq 1 ]; then
  sh "$VB_PATCH" --base "$BASE" --seg "$WORK/seg.new" --out "$WORK/vendor_boot.new" --slot "$TGT" \
    || nf_die "nf_vb_patch.sh 组装/校验失败，没有写分区"
  nf_say "[演练] 只出文件，不写分区：$WORK/vendor_boot.new  md5 $(nf_md5 "$WORK/vendor_boot.new")"
  exit 0
fi

# ---------- 6. 写当前槽 ----------
# --write 里先做完整自校验（大小 / platform / dtb / 段 / 表项），过了才 dd，
# 写完还会回读 md5 比对，所以不用先演练一遍（那要多花一分钟读 64 MB）。
nf_say "== 组装并写入 $BYNAME/vendor_boot$CUR"
sh "$VB_PATCH" --base "$BASE" --seg "$WORK/seg.new" --out "$WORK/vendor_boot.new" --slot "$TGT" --write \
  || nf_die "组装或写入失败，vendor_boot 未改动"

nf_say "完成：vendor_boot$CUR 的补丁级已经是 $NEW_BUILD"

if [ "$REBOOT" -eq 1 ]; then
  nf_say "== 重启进 TWRP（重启后“关于”里的补丁级应与系统一致）"
  sync
  reboot recovery
fi
exit 0