#!/system/bin/sh
# release_magisk.sh —— 把 Magisk APK 释放到“文件管理器根目录”，供用户自行安装
# 用法： sh /cust/TWRP-1/tools/release_magisk.sh [目标目录]
# 默认目标 /sdcard（文件管理器根目录）；TWRP 里 /sdcard 通常挂在 /data/media/0

SRC=/cust/TWRP-1/tools/Magisk-v31.1.apk
DST_DIR=${1:-/sdcard}

[ -f "$SRC" ] || { echo "[错误] 找不到 $SRC"; exit 1; }

# TWRP 里 /sdcard 可能还没挂载，退回到 /data/media/0
if [ ! -d "$DST_DIR" ] || [ ! -w "$DST_DIR" ]; then
  DST_DIR=/data/media/0
fi
[ -d "$DST_DIR" ] && [ -w "$DST_DIR" ] || { echo "[错误] 没有可写目录（$DST_DIR）"; exit 1; }

cp -f "$SRC" "$DST_DIR/Magisk-v31.1.apk" || { echo "[错误] 复制失败"; exit 1; }
sync
echo "已释放: $DST_DIR/Magisk-v31.1.apk  ($(stat -c %s "$DST_DIR/Magisk-v31.1.apk") B)"
echo "进系统后在文件管理器里点它安装，装完再打开一次 Magisk 完成配置。"
