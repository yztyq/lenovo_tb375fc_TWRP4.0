#!/system/bin/sh
# nf_ota.sh —— 在 TWRP 里应用 A/B OTA 包（全量 / 增量都交给 update_engine）
#
# 调用方式必须和 AOSP recovery 一致（bootable/recovery/install/install.cpp
# SetUpAbUpdateCommands）：
#   update_engine_sideload \
#     --payload=file://<zip 本身>          # 不要先解包
#     --offset=<payload.bin 在 zip 里的数据偏移>
#     --headers=<payload_properties.txt 的内容>
#
# 少 --headers：它拿空 hash（E3B0C442…）去校验，第一块就判 mismatch，退出码 10。
# 少 / 错 --offset：从 zip 头开始读，一样立刻失败。
# 解包出 payload.bin 再跑只能靠 --headers 救，但要白占 7 GB 空间和一遍拷贝，这里不用。
#
# 用法:
#   nf_ota.sh <ota.zip>        # 演练：查包、算 offset、打印计划，不动分区
#   nf_ota.sh <ota.zip> --go   # 真刷（写非当前槽）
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
  *) nf_die "只接受 OTA 的 zip 包（裸 payload.bin 没有 payload_properties，hash 校验过不去）" ;;
esac
UNZIP=$(command -v unzip || echo /system/bin/unzip)
[ -x "$UNZIP" ] || nf_die "镜像里没有 unzip，无法读 zip"
UE=/system/bin/update_engine_sideload
[ -x "$UE" ] || nf_die "镜像里没有 $UE"
# 本机是 launch 版虚拟 A/B：这行属性缺失时 update_engine 会把目标槽卡在 super 的一半，
# 全量包必然 kInstallDeviceOpenError(7)。镜像里已写进 prop.default，这里再加一道保险。
[ -n "$(getprop ro.virtual_ab.enabled 2>/dev/null)" ] || setprop ro.virtual_ab.enabled true 2>/dev/null
nf_say "== 1/5 检查包内容"
LIST=$("$UNZIP" -l "$SRC" 2>/dev/null)
echo "$LIST" | grep -q 'payload\.bin' || nf_die "包里没有 payload.bin，不是 A/B OTA 包"
echo "$LIST" | grep -q 'payload_properties\.txt' || nf_die "包里没有 payload_properties.txt，不能校验"
PLSZ=$(echo "$LIST" | awk '/payload\.bin/ {print $1; exit}')
PROPS=$("$UNZIP" -p "$SRC" payload_properties.txt 2>/dev/null)
[ -n "$PROPS" ] || nf_die "读不出 payload_properties.txt"
nf_say "   payload.bin: $(nf_human "$PLSZ")"
nf_say "   $(echo "$PROPS" | tr '\n' ' ')"
# 在 zip 前 64 KiB 里找 payload 的 CrAU 头：43 72 41 55 + 8 字节 version（前 7 字节 00）
nf_zip_payload_offset() {
    dd if="$1" bs=1 count=65536 2>/dev/null | od -An -v -tx1 -w16 | \
    awk '
      { for (i = 1; i <= NF; i++) a[n++] = $i }
      END {
        for (i = 0; i + 12 < n; i++) {
          if (a[i] == "43" && a[i+1] == "72" && a[i+2] == "41" && a[i+3] == "55") {
            ok = 1
            for (k = 4; k <= 10; k++) if (a[i+k] != "00") ok = 0
            v = a[i+11]
            if (ok && (v == "01" || v == "02" || v == "03" || v == "04" || v == "05")) { print i; exit }
          }
        }
        print -1
      }'
}
nf_say "== 2/5 找 payload.bin 在 zip 里的偏移"
OFF=$(nf_zip_payload_offset "$SRC")
[ -n "$OFF" ] && [ "$OFF" -ge 0 ] 2>/dev/null || nf_die "前 64 KiB 里没找到 payload 的 CrAU 头"
# 复核：按这个偏移再读 4 字节，确认仍是 CrAU
CHK=$(dd if="$SRC" bs=1 skip="$OFF" count=4 2>/dev/null | od -An -v -c | tr -d ' \n')
[ "$CHK" = "CrAU" ] || nf_die "偏移 $OFF 处复核不是 CrAU（$CHK），不敢继续"
nf_say "   payload.bin 数据偏移 = $OFF"
SLOT=$(nf_slot)
OTHER=_a; [ "$SLOT" = "_a" ] && OTHER=_b
nf_say "== 3/5 当前槽 $SLOT，目标槽 $OTHER（最终由 update_engine 决定）"
nf_say "== 4/5 扫 manifest，看会不会动 lenovocust"
# manifest 在 payload 头 24 字节之后；明文 protobuf，分区名以 ASCII 出现，转十六进制匹配
HEX=$(dd if="$SRC" bs=1 skip=$((OFF + 24)) count=262144 2>/dev/null | od -An -v -tx1 | tr -d ' \n')
FOUND=""
case "$HEX" in
    *6c656e6f766f63757374*) FOUND="lenovocust" ;;
    *6c656e766f63757374*)   FOUND="lenvocust" ;;
esac
BK=/sdcard/nf_cust_backup.tar
CUST_RISK=""
if [ -n "$FOUND" ]; then
    CUST_RISK=1
    if [ -d /cust/TWRP-1 ]; then
        NEED=$(du -sk /cust/TWRP-1 2>/dev/null | awk '{print $1 * 1024}')
        [ -n "$NEED" ] || NEED=70000000
        if nf_ge "$(nf_free /sdcard)" "$NEED"; then
            rm -f "$BK"
            tar -C /cust -cf "$BK" TWRP-1 || nf_die "备份 /cust/TWRP-1 失败，不敢继续"
            nf_say "   包会写 $FOUND，已先备份 /cust/TWRP-1：$(nf_human "$(stat -c %s "$BK")") → $BK"
        else
            nf_die "/sdcard 不够备份 /cust（要 $(nf_human "$NEED")）"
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
        nf_setrw "$DEV"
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
# ---- 4.5/5 给"机器上根本没有该分区"的条目造假设备 -------------------------
# 全量包的 manifest 里有几个物理分区在 by-name 下没有节点，典型是 MTK 的
# preloader_raw：它在 flash 偏移 0 的裸区，不在 GPT 里，也不带槽位后缀。
# update_engine 申请设备时按 target_slot 拼出 preloader_raw_b，路径不存在就
#   device.has_value() failed → Unable to determine all the partition devices
#   → Failed to parse manifest → kInstallDeviceOpenError(7)（进度还卡在 0.00）
# 修法：用一个 loop 假设备顶替这个目标槽节点。包里的字节写进一次性文件，
# 真实 preloader 一个字节都不动（也没有必要动：换槽不换 preloader）。
SINK_MB=16
SINK_LIST=""
nf_sink_paths() {
    printf 'preloader_raw'
}
sink_make() {
    name=$1
    B=/dev/block/by-name
    [ -e "$B/${name}${OTHER}" ] && return 0
    [ -e "$B/$name" ] && return 0
    # 包里没有这个分区就不用造（避免无意义占内存）
    NHEX=$(printf '%s' "$name" | od -An -v -tx1 | tr -d ' \n')
    case "$HEX" in *"$NHEX"*) ;; *) return 0 ;; esac
    IMG=/tmp/nf_sink_$name.img
    rm -f "$IMG"
    truncate -s $((SINK_MB * 1048576)) "$IMG" 2>/dev/null || \
        dd if=/dev/zero of="$IMG" bs=1048576 count=$SINK_MB 2>/dev/null
    LOOP=$(losetup -f 2>/dev/null)
    [ -n "$LOOP" ] || { nf_say "   [!] 没有空闲 loop，$name 接管不了"; return 1; }
    losetup "$LOOP" "$IMG" || { nf_say "   [!] $name 挂 loop 失败"; return 1; }
    ln -sf "$LOOP" "$B/${name}${OTHER}" || return 1
    # install_plan 阶段还会按 **源槽** 再拼一次路径（GetPartitionDevice(name, source_slot)）。
    # 当前在 _b 写 _a 时，它照样要 /dev/block/by-name/preloader_raw_b，缺这个就
    #   Device file ... does not exist → Unable to determine all the partition devices
    #   → kInstallDeviceOpenError(7)，进度卡在 0.00。
    ln -sf "$LOOP" "$B/${name}${SLOT}" 2>/dev/null
    ln -sf "$LOOP" "$B/$name" 2>/dev/null
    SINK_LIST="$SINK_LIST $name:$LOOP"
    nf_say "   $name：机器上没有这个分区（裸区/非 GPT），用 $LOOP 假设备接管 $(nf_human $((SINK_MB * 1048576)))，真实数据不动"
}
sink_cleanup() {
    [ -n "$SINK_LIST" ] || return 0
    for it in $SINK_LIST; do
        name=${it%%:*}; LOOP=${it##*:}
        rm -f "/dev/block/by-name/${name}${OTHER}" "/dev/block/by-name/${name}${SLOT}" "/dev/block/by-name/$name"
        losetup -d "$LOOP" 2>/dev/null
    done
    SINK_LIST=""
}
if [ "$GO" -eq 0 ]; then
    nf_say ""
    nf_say "[演练结束] 参数已就绪，没有写任何分区。"
    nf_say "真刷会写 $OTHER 槽，预计 10~25 分钟，期间不要断电。"
    exit 0
fi
nf_say "== 4.5/5 给缺失的目标槽分区造假设备"
for n in $(nf_sink_paths); do sink_make "$n" || nf_die "接管 $n 失败"; done
[ -n "$SINK_LIST" ] || nf_say "   目标槽分区节点齐全，不用接管"
nf_say "== 5/5 update_engine 开始应用（分区顺序由 manifest 决定，不要断电）"
rm -f /tmp/nf_ue.rc
( "$UE" --payload=file://"$SRC" --offset="$OFF" --headers="$PROPS" --status_fd=1 2>&1; echo $? >/tmp/nf_ue.rc ) | tee /tmp/nf_ue.log
RC=$(cat /tmp/nf_ue.rc 2>/dev/null)
[ -n "$RC" ] || RC=1
if [ "$RC" -ne 0 ]; then
    nf_say ""
    nf_say "[失败] update_engine 退出码 $RC"
    nf_say "排查顺序："
    nf_say "  · /tmp/nf_ue.log 里第一条 ERROR 行的 Code（kPayloadHashMismatchError = 包不完整/读错偏移）"
    nf_say "  · 增量包要求源槽与包声明一致，改过 root/分区就只能上全量包"
    nf_say "  · super 剩余空间不够或目标槽被写坏"
    nf_say "分区不会被写坏，可直接重试全量包，或用“安装线刷系统包”恢复。"
    restore_cust
    sink_cleanup
    exit 3
fi
restore_cust
sink_cleanup
nf_say ""
nf_say "完成：OTA 已写入 $OTHER 槽。"
nf_say "下一步：用“安装TWRP”把本 TWRP 拼进 $OTHER 槽的 vendor_boot，否则切过去没有恢复。"
exit 0
