#!/usr/bin/env bash
# pack_lenovocust.sh —— 把 /cust/TWRP-1 的整套资源打成可直接刷入的 lenovocust.img
#
# 为什么需要：TWRP 还要用、但 ramdisk 里没有的东西挂在 /cust/TWRP-1/tools（Magisk APK、
# patch_ota.sh 等）。换机、恢复出厂、刷官方包都会把这个分区清空，所以它必须和 vendor_boot
# 一起作为“第二部分产物”出包。
#
# 注意：nf 脚本与 vendor/（触控固件、TEE/keymint 库、thh TA）都不在这里。它们唯一的一份在
# vendor_boot 的 recovery 段（recovery/root/），cust 里再放一份是纯冗余（2026-12-25 已核对：
# ramdisk 的 vendor/ 39 个文件与 cust 副本逐字节一致，且 ramdisk 还多 5 个），已删除。
#
# 用法:
#   pack_lenovocust.sh <cust内容目录> <输出.img> [大小字节]
#
#   <cust内容目录> 下应该直接是 TWRP-1/（里面只有 tools），
#   或者干脆就是 tools 这一个目录 —— 两种都认。
#
# 环境要求: e2fsprogs（CI 的 ubuntu runner 自带），不需要 root、不需要 mount。
#
# 退出码: 0 成功，1 参数错，2 打包失败
set -e

SRC=${1:?用法: pack_lenovocust.sh <cust内容目录> <输出.img> [大小字节|auto]}
OUT=${2:?缺输出路径}
SIZE=${3:-auto}        # 默认 auto：按内容实际占用收紧，不写死 300 MiB

[ -d "$SRC" ] || { echo "[错误] 源目录不存在: $SRC"; exit 1; }
command -v mke2fs >/dev/null || { echo "[错误] 没有 mke2fs（装 e2fsprogs）"; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# 统一成 STAGE/TWRP-1 结构
if [ -d "$SRC/TWRP-1" ]; then
    cp -a "$SRC/TWRP-1" "$STAGE/TWRP-1"
else
    mkdir -p "$STAGE/TWRP-1"
    for d in tools; do
        [ -e "$SRC/$d" ] && cp -a "$SRC/$d" "$STAGE/TWRP-1/"
    done
fi

[ -d "$STAGE/TWRP-1" ] || { echo "[错误] 源目录里没有 TWRP-1 内容"; exit 2; }
USED=$(du -sb "$STAGE/TWRP-1" | cut -f1)
AUTO=0
if [ "$SIZE" = "auto" ]; then
    AUTO=1
    # 先给够（内容 ×1.25 + 16 MiB，按 4 MiB 取整），再把 ext4 收到最小后裁掉尾巴
    NEED=$(( USED * 5 / 4 + 16777216 ))
    SIZE=$(( (NEED + 4194303) / 4194304 * 4194304 ))
    echo "== 内容: $(du -sh "$STAGE/TWRP-1" | cut -f1)（$USED B），自动定容（先 $SIZE B，再收到实际最小）"
else
    echo "== 内容: $(du -sh "$STAGE/TWRP-1" | cut -f1)（$USED B），目标镜像 $SIZE B"
fi
if [ "$USED" -gt $(( SIZE * 9 / 10 )) ]; then
    echo "[错误] 内容太大，超出镜像容量（留 10% 余量）"; exit 2
fi

rm -f "$OUT"
mke2fs -q -t ext4 -b 4096 -L cust -d "$STAGE" -O ^metadata_csum,^64bit "$OUT" $(( SIZE / 4096 )) 2>&1 | tail -3
[ -f "$OUT" ] || { echo "[错误] 没有产出 $OUT"; exit 2; }

if [ "$AUTO" = "1" ]; then
    # 收到 ext4 能做到的最小尺寸，再把镜像文件截到同样大小，产物就是“实际大小”
    e2fsck -fy "$OUT" >/dev/null 2>&1 || true
    resize2fs -M "$OUT" >/tmp/resize_cust.log 2>&1 || { echo "[错误] resize2fs -M 失败："; cat /tmp/resize_cust.log; exit 2; }
    BLK=$(dumpe2fs -h "$OUT" 2>/dev/null | awk -F: '/^Block count:/{gsub(/ /,"",$2);print $2;exit}')
    [ -n "$BLK" ] || { echo "[错误] 读不到 Block count"; exit 2; }
    # 留一点余量（约 1% + 512 KiB），免得收到 0 空闲块、以后想写 /cust 一点空间都没有
    TGT=$(( BLK + BLK / 100 + 128 ))
    resize2fs "$OUT" "$TGT" >/dev/null 2>&1 || { echo "[错误] resize2fs 回扩失败"; exit 2; }
    BLK=$TGT
    truncate -s $(( BLK * 4096 )) "$OUT" || { echo "[错误] truncate 失败"; exit 2; }
    e2fsck -fn "$OUT" >/tmp/fsck_cust.log 2>&1 || { echo "[错误] 收紧后 fsck 不干净："; cat /tmp/fsck_cust.log; exit 2; }
    echo "== 收紧: $(( BLK * 4096 )) B（$BLK 块 × 4096）"
fi

ACT=$(stat -c %s "$OUT")
echo "== 输出: $OUT  $ACT B  md5 $(md5sum "$OUT" | cut -d' ' -f1)"
echo "== 内容目录顶层: $(ls "$STAGE/TWRP-1" | tr '\n' ' ')"
exit 0
