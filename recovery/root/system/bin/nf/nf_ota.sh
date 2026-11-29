#!/system/bin/sh
# nf_ota.sh —— 在 TWRP 里应用 OTA 包（全量 / 增量都走系统自带的 update_engine）
#
# 为什么这样：镜像里带的是 AOSP 的 update_engine_sideload，它自己读 payload 的
# manifest、自己挑“非当前槽”、自己处理 super 里的逻辑分区、自己按 manifest 的顺序
# 和依赖写分区（顺序不用我们操心）。任何“用 dd 硬写”的做法都做不到这些。
#
# 这里只做四件事：
#   1. 校验是 OTA zip、里面有 payload.bin
#   2. 检查 /sdcard 空间够不够放 payload.bin
#   3. 扫 manifest：包里有 lenovocust / lenvocust 就先备份 /cust/TWRP-1，刷完再解回去
#   4. 交给 update_engine，打印它的日志
#
# 用法:
#   nf_ota.sh <ota.zip>        # 演练：只取 payload + 打印计划，不动分区
#   nf_ota.sh <ota.zip> --go   # 真刷（写非当前槽）
#
# 退出码: 0 成功 / 1 参数或环境错 / 2 包里有会删资源的分区 / 3 update_engine 失败
NF=$(cd "$(dirname "$0")" && pwd); . "$NF/nf_lib.sh"

SRC=$1
GO=0
[ "$2" = "--go" ] && GO=1

[ -n "$SRC" ] || nf_die "没有指定 OTA 包"
[ -f "$SRC" ] || nf_die "找不到文件: $SRC"

case "$SRC" in
  *.zip) ;;
  *) nf_die "只接受 OTA 的 zip 包（裸 payload.bin 缺 payload_properties，不可靠）" ;;
esac

UNZIP=$(command -v unzip || echo /system/bin/unzip)
[ -x "$UNZIP" ] || nf_die "镜像里没有 unzip，无法从 zip 取 payload.bin"

nf_say "== 1/5 检查包内容"
LIST=$("$UNZIP" -l "$SRC" 2>/dev/null)
echo "$LIST" | grep -q 'payload.bin' || nf_die "包里没有 payload.bin，不是 A/B OTA 包"
PLSZ=$(echo "$LIST" | awk '/payload.bin/ {print $1; exit}')
nf_say "   payload.bin: $(nf_human "$PLSZ")"

UE=/system/bin/update_engine_sideload
[ -x "$UE" ] || nf_die "镜像里没有 $UE，这条功能要带 update_engine 重新编译"

SLOT=$(nf_slot)
OTHER=_a; [ "$SLOT" = "_a" ] && OTHER=_b
nf_say "== 2/5 目标：当前槽 $SLOT，实际写入 $OTHER（update_engine 自己决定）"

W=${NF_OTA_W:-/sdcard/nf_ota}
FREE=$(nf_free /sdcard 2>/dev/null)
nf_say "== 3/5 取 payload 到 $W（要 $(nf_human "$PLSZ")，/sdcard 剩 $(nf_human "$FREE")）"
if ! nf_ge "$FREE" "$PLSZ"; then
    nf_die "/sdcard 空间不够；可把 OTA 放 U 盘/SD 卡，用 NF_OTA_W 指定工作目录"
fi
mkdir -p "$W" || nf_die "无法创建 $W"
rm -f "$W/payload.bin"
"$UNZIP" -o -q "$SRC" payload.bin -d "$W" || nf_die "解包 payload.bin 失败"
[ -f "$W/payload.bin" ] || nf_die "解包后没有 payload.bin"

nf_say "== 4/5 扫 manifest，看会不会动 lenovocust"
# manifest 是明文 protobuf，分区名以 ASCII 出现；转十六进制再匹配，避开 grep 文本模式
HEX=$(head -c 2097152 "$W/payload.bin" 2>/dev/null | od -An -v -tx1 | tr -d ' \n')
FOUND=""
case "$HEX" in
    *6c656e6f766f63757374*) FOUND="lenovocust" ;;
    *6c656e766f63757374*)   FOUND="lenvocust" ;;
esac
BK=/sdcard/nf_cust_backup.tar
CUST_RISK=""
if [ -n "$FOUND" ]; then
    # update_engine 没有“跳过分区”的开关（payload 是整段流、manifest 里哈希绑定），
    # 所以这里的做法是：先备份 /cust/TWRP-1，照常刷完再原样解回去 —— 效果等于跳过。
    CUST_RISK=1
    if [ -d /cust/TWRP-1 ]; then
        NEED=$(du -sk /cust/TWRP-1 2>/dev/null | awk '{print $1 * 1024}')
        [ -n "$NEED" ] || NEED=70000000
        if nf_ge "$(nf_free /sdcard)" "$NEED"; then
            rm -f "$BK"
            tar -C /cust -cf "$BK" TWRP-1 || nf_die "备份 /cust/TWRP-1 失败，不敢继续"
            nf_say "   包会写 $FOUND，已先备份 /cust/TWRP-1：$(nf_human "$(stat -c %s "$BK")") → $BK"
            nf_say "   刷完会自动解回去，等于“跳过这个分区”"
        else
            nf_die "/sdcard 不够备份 /cust（要 $(nf_human "$NEED")），先腾空间再刷"
        fi
    else
        nf_say "   包会写 $FOUND，但当前没有 /cust/TWRP-1 可备份，直接继续"
    fi
else
    nf_say "   包里没有 lenovocust / lenvocust，/cust 不受影响"
fi

restore_cust() {
    [ -n "$CUST_RISK" ] || return 0
    [ -f "$BK" ] || { nf_say "== 没有备份，跳过 /cust 还原"; return 0; }
    nf_say "== 还原 /cust/TWRP-1"
    DEV=$(nf_dev lenovocust)
    mount | grep -q ' /cust ' || {
        mkdir -p /cust 2>/dev/null
        [ -n "$DEV" ] && mount -t ext4 "$DEV" /cust 2>/dev/null
    }
    if mount | grep -q ' /cust '; then
        mount -o remount,rw /cust 2>/dev/null
        rm -rf /cust/TWRP-1
        if tar -C /cust -xf "$BK" 2>/dev/null; then
            nf_say "   已还原：$(find /cust/TWRP-1 -type f 2>/dev/null | wc -l | tr -d ' ') 个文件"
            return 0
        fi
        nf_say "   [x] 解包失败"
    else
        nf_say "   [x] lenovocust 分区挂不上（可能被重建成别的格式）"
    fi
    IMG=/sdcard/lenovocust_twrp.img
    if [ -f "$IMG" ] && [ -n "$DEV" ]; then
        nf_say "   用 $IMG 整分区写回（$(nf_human "$(stat -c %s "$IMG")")）"
        umount /cust 2>/dev/null
        dd if="$IMG" of="$DEV" bs=1M conv=fsync 2>/dev/null && sync
        if mount -t ext4 "$DEV" /cust 2>/dev/null; then
            nf_say "   写回并挂载成功：$(find /cust/TWRP-1 -type f 2>/dev/null | wc -l | tr -d ' ') 个文件"
        else
            nf_say "   [x] 写回后还是挂不上"
        fi
    else
        nf_say "   → 需要 lenovocust_twrp.img（CI 产物）放到 /sdcard，再重跑本项或手动刷"
    fi
}

if [ "$GO" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] payload 已就绪，没有写任何分区。"
    nf_say "真刷会写 $OTHER 槽，预计 10~25 分钟，期间不要断电。"
    exit 0
fi

nf_say "== 5/5 update_engine 开始应用（分区顺序由 manifest 决定，不要断电）"
# 实时显示：一边往屏幕上吐，一边留一份 /tmp/nf_ue.log；退出码用子 shell 单独接
rm -f /tmp/nf_ue.rc
( "$UE" --payload=file://"$W/payload.bin" 2>&1; echo $? >/tmp/nf_ue.rc ) | tee /tmp/nf_ue.log
RC=$(cat /tmp/nf_ue.rc 2>/dev/null)
[ -n "$RC" ] || RC=1

if [ "$RC" -ne 0 ]; then
    nf_say ""
    nf_say "[失败] update_engine 退出码 $RC"
    nf_say "常见原因："
    nf_say "  · 增量包要求源槽内容与包声明一致，当前槽 root/改过分区就会失败 → 用全量包"
    nf_say "  · 包与当前系统版本不匹配（指纹/补丁级对不上）"
    nf_say "  · super 剩余空间不够"
    nf_say "分区不会被写坏，可直接重试全量包，或用“安装线刷系统包”恢复。"
    restore_cust
    exit 3
fi

restore_cust

nf_say ""
nf_say "完成：OTA 已写入 $OTHER 槽。"
nf_say "下一步：用“安装TWRP”把本 TWRP 拼进 $OTHER 槽的 vendor_boot，否则切过去没有恢复。"
exit 0
