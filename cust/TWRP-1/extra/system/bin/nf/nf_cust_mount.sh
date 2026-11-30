#!/system/bin/sh
# nf_cust_mount.sh -- 开机自动把 lenovocust 挂到 /cust
#
# TWRP 官方 ramdisk 自己不挂 lenovocust，任何脚本要读 /cust/TWRP-1（Magisk、
# 整包线刷、安装 TWRP、进阶功能页面…）都得先挂上，否则全失败。
#
# 启动顺序：如果同批的 nf_splash_hold.sh 已经把 recovery 主进程 STOP 住，这里
# 先 sleep 2 秒再动手，让 ext4 日志回放跟 gui 的启动 IO 不抢同一块 eMMC。
NF=$(cd "$(dirname "$0")" && pwd)
. "$NF/nf_lib.sh"

sleep 2

i=0
while [ "$i" -lt 20 ]; do
    if [ -d /cust/TWRP-1 ]; then
        exit 0
    fi
    dev=$(nf_dev lenovocust 2>/dev/null)
    if [ -n "$dev" ] && [ -b "$dev" ]; then
        mkdir -p /cust 2>/dev/null
        mount -t ext4 "$dev" /cust 2>/dev/null || \
        mount -t ext4 -o ro "$dev" /cust 2>/dev/null
    fi
    if [ -d /cust/TWRP-1 ]; then
        nf_say "== 开机自动挂载 lenovocust -> /cust 成功（$dev）"
        exit 0
    fi
    i=$((i + 1))
    sleep 0.5
done

nf_say "[警告] 开机自动挂 /cust 失败（lenovocust 试了 20 次，脚本里还会再试）"
exit 1
