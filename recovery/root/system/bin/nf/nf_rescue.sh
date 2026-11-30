#!/system/bin/sh
# nf_rescue.sh —— 换 ROM 救援（ROM-switch rescue / boot-failure rescue）
#
# 病因：换 ROM 后 FBE 的 DE/CE 密钥（存在 /data/misc/vold，外层由 metadata 分区的
#       keymaster_key_blob 包着）跟当前 ROM 的 KeyMint/Keymaster HAL + TEE 对不上，
#       unwrap 失败 → INVALID_KEY_BLOB(-33) / KEY_REQUIRES_UPGRADE(-62) → data 解不开。
# 表现：连续启动失败，init 往 misc 的 BCB 写 "boot-recovery --prompt_and_wipe_data"，
#       重启后停在 AOSP recovery 的 prompt_and_wipe_data（“Factory data reset”）页。
#
# 本脚本做的事，比 TWRP 的 Format Data 更彻底：
#   一次清 userdata + metadata + BCB，然后立刻重启 —— 等于把“按两次 Factory data reset”
#   变成一键，且顺手把那条 BCB 指令抹掉，避免重启后又弹回清数据页。
#
# 用法:
#   nf_rescue.sh status              只看状态，不动任何数据
#   nf_rescue.sh clearmeta           只清 metadata（userdata 不动；metadata 坏了时用）
#   nf_rescue.sh wipe [--no-reboot]  清 userdata + metadata + BCB，然后重启系统
#
# 退出码: 0 成功，1 参数错/失败

NF=$(cd "$(dirname "$0")" && pwd)
. "$NF/nf_lib.sh"

MODE=${1:-status}
NO_REBOOT=0
case "$2" in --no-reboot) NO_REBOOT=1 ;; esac
case "$1" in --no-reboot) MODE=wipe; NO_REBOOT=1 ;; esac

BCB_SIZE=1088            # bootloader_message: command[32]+status[32]+recovery[768]+...
ZERO_MB=64               # mkfs 不可用时，至少清掉头部 + 密钥区

# 读 BCB 里的可见字符串（command / recovery 字段），用于 status 与应用前提示
bcb_show() {
    [ -b "$1" ] || return 0
    dd if="$1" bs=1 count=$BCB_SIZE 2>/dev/null | tr -d '\000' | tr -c '[:print:]\n' ' ' | sed 's/  */ /g' | head -3
}

# 文件系统探测：blkid → 当前挂载 → magic（ext4 0xEF53 @1080 / f2fs 0xF2F52010 @1024）
fs_of() {
    _dev=$1
    if command -v blkid >/dev/null 2>&1; then
        _t=$(blkid -s TYPE -o value "$_dev" 2>/dev/null)
        [ -n "$_t" ] && { echo "$_t"; return; }
    fi
    _real=$(readlink -f "$_dev" 2>/dev/null)
    _t=$(mount 2>/dev/null | awk -v d="$_dev" -v r="$_real" '($1==d||$1==r){print $5; exit}')
    [ -n "$_t" ] && { echo "$_t"; return; }
    _b=$(dd if="$_dev" bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$_b" = "53ef" ] && { echo ext4; return; }
    _b=$(dd if="$_dev" bs=1 skip=1024 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$_b" = "1020f5f2" ] && { echo f2fs; return; }
    echo ""
}

# 按原文件系统格式化；都不行返回 1，由调用方走清零兜底
nf_mkfs() {
    _dev=$1; _fs=$2; _lbl=$3
    case "$_fs" in
        f2fs)
            if command -v make_f2fs >/dev/null 2>&1; then make_f2fs -l "$_lbl" "$_dev" && return 0; fi
            if command -v mkfs.f2fs >/dev/null 2>&1; then mkfs.f2fs -l "$_lbl" "$_dev" && return 0; fi
            ;;
        ext4|"")
            if command -v mke2fs >/dev/null 2>&1; then mke2fs -t ext4 -L "$_lbl" -m 0 "$_dev" && return 0; fi
            if command -v mkfs.ext4 >/dev/null 2>&1; then mkfs.ext4 -L "$_lbl" -m 0 "$_dev" && return 0; fi
            ;;
    esac
    return 1
}

# 清一个分区：先解挂、清只读标志、按原 FS 重格式化，失败则清零头部兜底
rescue_wipe_part() {
    _name=$1; _title=$2
    _dev=$(nf_dev "$_name" 2>/dev/null)
    if [ -z "$_dev" ] || [ ! -b "$_dev" ]; then
        nf_say "[跳过] 没有 $_name 分区"
        return 0
    fi
    _sz=$(nf_size "$_dev")
    nf_say "== $_title：$_dev  $(nf_human $_sz)"
    nf_setrw "$_dev" >/dev/null 2>&1
    umount -l "/$_name" >/dev/null 2>&1
    case "$_name" in userdata) umount -l /data >/dev/null 2>&1 ;; esac
    _fs=$(fs_of "$_dev")
    nf_say "   原文件系统：${_fs:-未知}"
    if nf_mkfs "$_dev" "$_fs" "$_name"; then
        nf_say "   [OK] 已重新格式化（${_fs:-ext4}），容量 $(nf_human $(nf_size "$_dev"))"
    else
        nf_say "   [!] 没有可用的 mkfs，退回清零头部 ${ZERO_MB} MiB（旧数据不可达，但不算完整格式化）"
        dd if=/dev/zero of="$_dev" bs=1M count=$ZERO_MB conv=fsync 2>/dev/null || nf_die "清零 $_name 失败"
        nf_say "   [OK] 头部已清零"
    fi
}

# 清 BCB：misc 前 1088 B 写零，抹掉 boot-recovery --prompt_and_wipe_data
rescue_clear_bcb() {
    _dev=$(nf_dev misc 2>/dev/null)
    if [ -z "$_dev" ] || [ ! -b "$_dev" ]; then
        nf_say "[跳过] 没有 misc 分区，BCB 清不掉（重启后可能还会弹清数据页）"
        return 0
    fi
    nf_setrw "$_dev" >/dev/null 2>&1
    nf_say "== BCB：$_dev"
    nf_say "   清空前内容：$(bcb_show "$_dev" | tr '\n' ' ')"
    dd if=/dev/zero of="$_dev" bs=$BCB_SIZE count=1 conv=fsync 2>/dev/null || nf_die "清 BCB 失败"
    nf_say "   [OK] 前 $BCB_SIZE 字节已清零"
}

show_status() {
    nf_say "== 换 ROM 救援 / 状态"
    nf_say "   当前槽：$(nf_slot)"
    _misc=$(nf_dev misc 2>/dev/null)
    if [ -n "$_misc" ] && [ -b "$_misc" ]; then
        _c=$(bcb_show "$_misc")
        nf_say "   BCB（$_misc）：${_c:-空}"
        case "$_c" in
            *prompt_and_wipe_data*) nf_say "   [!] BCB 里还有 --prompt_and_wipe_data：下次重启会进“Factory data reset”页" ;;
            *boot-recovery*)        nf_say "   [!] BCB 里有 boot-recovery 指令" ;;
        esac
    else
        nf_say "   BCB：没有 misc 分区"
    fi
    for _n in userdata metadata; do
        _d=$(nf_dev "$_n" 2>/dev/null)
        if [ -n "$_d" ] && [ -b "$_d" ]; then
            nf_say "   $_n：$_d  $(nf_human $(nf_size "$_d"))  文件系统 $(fs_of "$_d")"
        else
            nf_say "   $_n：没有这个分区"
        fi
    done
    if nf_data_ready; then
        nf_say "   /data：已解密可用（data 现在解不开的问题不存在）"
    else
        nf_say "   /data：未挂载/未解密（换 ROM 后解不开就是这种情况）"
    fi
    nf_say "   说明：wipe 会清 userdata + metadata + BCB 后重启；clearmeta 只清 metadata"
}

case "$MODE" in
status)
    show_status
    ;;
clearmeta)
    nf_say "== 换 ROM 救援 / 只清 metadata（userdata 保留）"
    rescue_wipe_part metadata "metadata"
    rescue_clear_bcb
    sync
    nf_say "== 完成。userdata 没动；重启后若仍解不开 data，改用 wipe"
    ;;
wipe)
    nf_say "== 换 ROM 救援 / 清 userdata + metadata + BCB"
    _c=$(bcb_show "$(nf_dev misc 2>/dev/null)" 2>/dev/null)
    nf_say "   应用前 BCB：${_c:-空}"
    rescue_wipe_part userdata "userdata"
    rescue_wipe_part metadata "metadata"
    rescue_clear_bcb
    umount -l /data >/dev/null 2>&1
    umount -l /metadata >/dev/null 2>&1
    sync
    nf_say "== 清完了。userdata/metadata 已格式化，BCB 已抹掉"
    if [ "$NO_REBOOT" = "1" ]; then
        nf_say "== 按 --no-reboot 不重启；手动重启后就是全新 data"
    else
        nf_say "== 3 秒后重启系统…"
        sleep 3
        sync
        reboot
    fi
    ;;
*)
    nf_say "用法: nf_rescue.sh status | clearmeta | wipe [--no-reboot]"
    exit 1
    ;;
esac
exit 0
