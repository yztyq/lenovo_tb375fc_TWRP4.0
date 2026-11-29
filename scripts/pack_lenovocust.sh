#!/usr/bin/env bash
# pack_lenovocust.sh —— 把 /cust/TWRP-1 的整套资源打成可直接刷入的 lenovocust.img
#
# 为什么需要：本 TWRP 的资源（res/extra/vendor/tools）不在 vendor_boot 里，
# 全部挂在 /cust/TWRP-1。换机、恢复出厂、刷官方包都会把这个分区清空，
# 所以它必须和 vendor_boot 一起作为“第二部分产物”出包。
#
# 用法:
#   pack_lenovocust.sh <cust内容目录> <输出.img> [大小字节]
#
#   <cust内容目录> 下应该直接是 TWRP-1/（里面 res extra vendor tools），
#   或者干脆就是 res extra vendor tools 这几目录 —— 两种都认。
#
# 环境要求: e2fsprogs（CI 的 ubuntu runner 自带），不需要 root、不需要 mount。
#
# 退出码: 0 成功，1 参数错，2 打包失败
set -e

SRC=${1:?用法: pack_lenovocust.sh <cust内容目录> <输出.img> [大小字节]}
OUT=${2:?缺输出路径}
SIZE=${3:-314572800}   # lenovocust 分区实测 314,572,800 B

[ -d "$SRC" ] || { echo "[错误] 源目录不存在: $SRC"; exit 1; }
command -v mke2fs >/dev/null || { echo "[错误] 没有 mke2fs（装 e2fsprogs）"; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# 统一成 STAGE/TWRP-1 结构
if [ -d "$SRC/TWRP-1" ]; then
    cp -a "$SRC/TWRP-1" "$STAGE/TWRP-1"
else
    mkdir -p "$STAGE/TWRP-1"
    for d in res extra vendor tools; do
        [ -e "$SRC/$d" ] && cp -a "$SRC/$d" "$STAGE/TWRP-1/"
    done
fi

[ -d "$STAGE/TWRP-1" ] || { echo "[错误] 源目录里没有 TWRP-1 内容"; exit 2; }
USED=$(du -sb "$STAGE/TWRP-1" | cut -f1)
echo "== 内容: $(du -sh "$STAGE/TWRP-1" | cut -f1)（$USED B），目标镜像 $SIZE B"
if [ "$USED" -gt $(( SIZE * 9 / 10 )) ]; then
    echo "[错误] 内容太大，超出镜像容量（留 10% 余量）"; exit 2
fi

rm -f "$OUT"
mke2fs -q -t ext4 -b 4096 -L cust -d "$STAGE" -O ^metadata_csum,^64bit "$OUT" $(( SIZE / 4096 )) 2>&1 | tail -3
[ -f "$OUT" ] || { echo "[错误] 没有产出 $OUT"; exit 2; }

ACT=$(stat -c %s "$OUT")
echo "== 输出: $OUT  $ACT B  md5 $(md5sum "$OUT" | cut -d' ' -f1)"
echo "== 内容目录顶层: $(ls "$STAGE/TWRP-1" | tr '\n' ' ')"
exit 0
