#!/system/bin/sh
# nf_ota.sh —— 在 TWRP 里应用 OTA 包（全量 / 增量都走系统自带的 update_engine）
#
# 为什么要这样：本机的 TWRP 镜像里带的是 AOSP 的 update_engine_sideload，
# 它自己会读 payload 的 manifest、自己挑“非当前槽”、自己处理 super 里的逻辑分区、
# 自己校验目标分区哈希。任何“用 dd 硬写”的做法都做不到这四件事，
# 所以这里只做两件事：把 payload.bin 取出来，然后把它交给 update_engine。
#
# 用法:
#   nf_ota.sh <ota.zip>        # 默认演练：只取 payload + 打印计划，不动分区
#   nf_ota.sh <ota.zip> --go   # 真刷（写入非当前槽）
#
# 退出码: 0 成功 / 1 参数或环境错 / 3 update_engine 失败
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

nf_say "== 1/4 检查包内容"
LIST=$("$UNZIP" -l "$SRC" 2>/dev/null)
echo "$LIST" | grep -q 'payload.bin' || nf_die "包里没有 payload.bin，不是 A/B OTA 包"
PLSZ=$(echo "$LIST" | awk '/payload.bin/ {print $1; exit}')
nf_say "   payload.bin: $(nf_human "$PLSZ")"

UE=/system/bin/update_engine_sideload
[ -x "$UE" ] || nf_die "镜像里没有 $UE，这条功能要重新编译带 update_engine 的版本"

SLOT=$(nf_slot)
OTHER=_a; [ "$SLOT" = "_a" ] && OTHER=_b
nf_say "== 2/4 目标"
nf_say "   当前槽: $SLOT   会被写入: $OTHER（update_engine 自己决定，不会动当前槽）"

W=${NF_OTA_W:-/sdcard/nf_ota}
FREE=$(nf_free /sdcard 2>/dev/null)
nf_say "== 3/4 取 payload 到 $W（需要 $(nf_human "$PLSZ")，/sdcard 剩 $(nf_human "$FREE")）"
if ! nf_ge "$FREE" "$PLSZ"; then
    nf_die "/sdcard 空间不够放 payload.bin；换 NF_OTA_W 到一个空间大的位置"
fi
mkdir -p "$W" || nf_die "无法创建 $W"
rm -f "$W/payload.bin"
"$UNZIP" -o -q "$SRC" payload.bin -d "$W" || nf_die "解包 payload.bin 失败"
[ -f "$W/payload.bin" ] || nf_die "解包后没有 payload.bin"
nf_say "   payload: $W/payload.bin  $(nf_human "$(stat -c %s "$W/payload.bin")")"

if [ "$GO" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] payload 已就绪，没有写任何分区。"
    nf_say "确认后加 --go 才真正跑 update_engine（预计 10~25 分钟，期间不要断电）"
    exit 0
fi

nf_say "== 4/4 update_engine 开始应用（不要断电，不要按返回）"
nf_say "   进度写 /tmp/nf_ue.log，失败时这里会打印尾部"
"$UE" --payload=file://"$W/payload.bin" >/tmp/nf_ue.log 2>&1
RC=$?
tail -n 25 /tmp/nf_ue.log 2>/dev/null

if [ "$RC" -ne 0 ]; then
    nf_say ""
    nf_say "[失败] update_engine 退出码 $RC"
    nf_say "常见原因："
    nf_say "  · 增量包要求“源槽内容与包声明一致”，当前槽被改过（root/改分区/换过 vendor_boot）就会失败 → 改用全量包"
    nf_say "  · 包与当前系统版本不匹配（指纹/补丁级对不上）"
    nf_say "  · 非当前槽空间不足（super 剩余空间不够）"
    nf_say "分区没有被写坏，可以直接重试用全量包，或用“安装线刷系统包”恢复。"
    exit 3
fi

nf_say ""
nf_say "完成：OTA 已写入 $OTHER 槽。"
nf_say "下一步建议：立刻用“安装 TWRP”把本 TWRP 拼进新槽的 vendor_boot，"
nf_say "否则切到 $OTHER 槽后没有 recovery。"
exit 0
