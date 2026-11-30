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
# 2026-12-01 修订（依据 TB375FC 现场日志：官方 recovery 第一次 Factory reset 留下
# cp_ver 不一致的坏 metadata，fsck 报 "Fix the reported corruption"，要靠第二次
# Factory reset 才修回来）：
#   1) 新增 bootcheck 模式：init 的 oneshot 服务真正有对应分支（原来落到 usage 空转）
#   2) userdata/metadata 一律按 f2fs 格式化：不再做文件系统探测，避免坏盘探成 ext4
#   3) 格式化后 fsck.f2fs -a 复验，异常则重格式化（最多 2 次），仍不过就停手
#      并且 fsck 跑两遍：第一遍若做了修复，第二遍必须报干净——这才等于官方
#      “第二次 Factory reset 之后”的状态（不是停在一半修完的盘上）
#   4) 格式化后只读 mount 复验，挂不上同样重来
#   5) BCB 清零后复读确认为空，清不干净就报错（不重启）
#   6) 动作摘要 + 清前 BCB 写 /cust/twrp_logs/<时间>/，重启后仍可复盘
#   7) 尺寸 sanity 检查（曾出现 userdata 负值 -662732800 B）；并发锁防重复执行
#
# 用法:
#   nf_rescue.sh status              只看状态，不动任何数据
#   nf_rescue.sh bootcheck           init oneshot 用：只读 BCB + 留档，不动分区
#   nf_rescue.sh clearmeta           只清 metadata（userdata 分区保留，但其数据不可读）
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
LOGKEEP=/cust/twrp_logs
LOCK=/tmp/nf_rescue.lock

# 读 BCB 里的可见字符串（command / recovery 字段），用于 status / bootcheck / 应用前提示
bcb_show() {
    [ -b "$1" ] || return 0
    dd if="$1" bs=1 count=$BCB_SIZE 2>/dev/null | tr -d '\000' | tr -c '[:print:]\n' ' ' | sed 's/  */ /g' | head -3
}

# 留档：/cust 不参与 data 格式化，重启后日志还在
nf_keep_log() {
    [ -d /cust ] || nf_cust_mount >/dev/null 2>&1
    _d="$LOGKEEP/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$_d" 2>/dev/null || return 0
    cp -f "$NF_LOG" "$_d/nf_rescue.log" 2>/dev/null
    {
        echo "== 快照 $(date)"
        echo "slot=$(nf_slot)"
        for _n in userdata metadata misc; do
            _dev=$(nf_dev "$_n" 2>/dev/null)
            [ -n "$_dev" ] && [ -b "$_dev" ] && echo "$_n=$_dev size=$(nf_size "$_dev") fs=$(blkid -s TYPE -o value "$_dev" 2>/dev/null)"
        done
    } >"$_d/state.txt" 2>/dev/null
    nf_say "   快照已写入 $_d"
}

# 文件系统探测（只用于显示；格式化一律 f2fs）
fs_of() {
    _dev=$1
    if command -v blkid >/dev/null 2>&1; then
        _t=$(blkid -s TYPE -o value "$_dev" 2>/dev/null)
        [ -n "$_t" ] && { echo "$_t"; return; }
    fi
    _b=$(dd if="$_dev" bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$_b" = "53ef" ] && { echo ext4; return; }
    _b=$(dd if="$_dev" bs=1 skip=1024 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$_b" = "1020f5f2" ] && { echo f2fs; return; }
    echo ""
}

# 本机 userdata / metadata 固定 f2fs；不再让坏盘把格式化成 ext4
NF_FIXED_FS=f2fs

nf_find_fsck() {
    for _p in /system/bin/fsck.f2fs /sbin/fsck.f2fs /system/xbin/fsck.f2fs; do
        [ -x "$_p" ] && { echo "$_p"; return 0; }
    done
    if command -v fsck.f2fs >/dev/null 2>&1; then
        echo fsck.f2fs; return 0
    fi
    return 1
}

# 找出占用某分区的 dm 映射名（TWRP 解密 /data 后留下的 dm-crypt 会一直持有裸分区）
nf_dm_holder() {
    _d=$(readlink -f "$1" 2>/dev/null)
    [ -n "$_d" ] || _d=$1
    _sys=/sys/class/block/$(basename "$_d")/holders
    [ -d "$_sys" ] || return 0
    for _h in "$_sys"/*; do
        case "$(basename "$_h")" in
            '*'|'') continue ;;
            *) basename "$_h" ;;
        esac
    done
}

# 用 loop 设备透明包一层裸分区：dm 占用导致 make_f2fs 的 O_EXCL 打不开裸设备时可用，
# 写入直接落到原分区（loop 只做地址转发，不改内容）；已绑到同一分区的 loop 直接复用
nf_loop_wrap() {
    _ldev=$1
    _real=$(readlink -f "$_ldev" 2>/dev/null)
    [ -n "$_real" ] || _real=$_ldev
    _base=$(basename "$_real")
    _i=0
    while [ "$_i" -lt 4 ]; do
        _node=/dev/loop$_i
        [ -e "$_node" ] || mknod "$_node" b 7 "$_i" 2>/dev/null
        _cur=$(losetup "$_node" 2>/dev/null)
        case "$_cur" in
            *"($_real)"*|*"($_ldev)"*|*"($_base)"*)
                echo "$_node"; return 0 ;;
            *"]:"*)
                _i=$((_i + 1)); continue ;;
        esac
        losetup "$_node" "$_ldev" >/dev/null 2>&1
        _cur=$(losetup "$_node" 2>/dev/null)
        case "$_cur" in
            *"($_real)"*|*"($_ldev)"*|*"($_base)"*)
                echo "$_node"; return 0 ;;
        esac
        [ -n "$_cur" ] || rm -f "$_node" 2>/dev/null
        _i=$((_i + 1))
    done
    return 1
}

nf_loop_unwrap() {
    [ -n "$1" ] || return 0
    losetup -d "$1" >/dev/null 2>&1
    rm -f "$1" 2>/dev/null
    return 0
}

# 格式化：make_f2fs/mkfs.f2fs，先 -f 强制覆盖，失败再退回交互式；
# 若裸分区被 dm 映射占用（报 In use by the system），自动换 loop 设备再格式化
nf_mkfs_f2fs() {
    _dev=$1; _lbl=$2
    NF_LAST_ERR=""
    NF_MKFS_TGT=""
    _mkt() {
        for _c in make_f2fs mkfs.f2fs; do
            command -v $_c >/dev/null 2>&1 || continue
            _o=$($_c -f -l "$_lbl" "$1" 2>&1)
            if [ $? -eq 0 ]; then NF_LAST_ERR=""; return 0; fi
            printf 'y\n' | $_c -l "$_lbl" "$1" >/dev/null 2>&1 && { NF_LAST_ERR=""; return 0; }
            NF_LAST_ERR=$(printf '%s\n' "$_o" | grep -i "Error" | tail -1 | sed 's/^[ \t]*//')
        done
        return 1
    }
    _mkt "$_dev" && return 0
    case "$_dev$NF_LAST_ERR" in
        /dev/loop*) : ;;   # 已经在 loop 上，不再套娃
        *"In use by the system"*|*"busy"*|*"Busy"*)
            nf_say "   [占用] 裸分区被 dm 映射持有（$(nf_dm_holder "$_dev")），改用 loop 透明格式化"
            _lp=$(nf_loop_wrap "$_dev")
            if [ -z "$_lp" ]; then
                nf_say "   [占用] loop 也包不住，放弃"
                return 1
            fi
            nf_say "   [占用] 已包到 $_lp"
            if _mkt "$_lp"; then
                NF_MKFS_TGT=$_lp
                return 0
            fi
            nf_loop_unwrap "$_lp"
            return 1 ;;
    esac
    return 1
}

# fsck 复验：现场证明“格式化返回 0 也可能是坏的”，必须查
nf_fsck_check() {
    _dev=$1
    _fsck=$(nf_find_fsck) || { nf_say "   [校验] 没有 fsck.f2fs，跳过 fsck（靠 mount 复验兜底）"; return 0; }
    # 两遍 fsck：官方 recovery 的“第二次 Factory reset”本质就是 fsck 修完这一下。
    # 第一遍若做了修复，必须再跑一遍、第二遍报干净才算落到“第二次 reset 之后”的状态。
    _round=1
    while [ "$_round" -le 2 ]; do
        _out=$("$_fsck" -a "$_dev" 2>&1)
        _rc=$?
        case "$_out" in
            *"Fix the reported corruption"*|*"corrupted"*|*"incorrect cp_ver"*|*"Cannot"*|*"failed"*)
                if [ "$_round" -eq 1 ]; then
                    nf_say "   [校验] 第 1 遍 fsck 做了修复（$(echo "$_out" | tr '\n' ' ' | cut -c1-120)），再跑一遍确认"
                    _round=2
                    continue
                fi
                nf_say "   [校验] 第 2 遍 fsck 仍报异常：$(echo "$_out" | tr '\n' ' ' | cut -c1-160)"
                return 1 ;;
        esac
        if [ "$_rc" -gt 1 ]; then
            nf_say "   [校验] fsck 第 $_round 遍退出码 $_rc"
            return 1
        fi
        nf_say "   [校验] fsck 第 $_round 遍通过（退出码 $_rc）"
        return 0
    done
    return 1
}

# mount 复验：只读挂一次再卸，确认系统侧真能挂上
nf_mount_check() {
    _dev=$1; _fs=$2
    _mnt=/mnt/nf_verify
    mkdir -p "$_mnt" 2>/dev/null
    mount -t "$_fs" -o ro "$_dev" "$_mnt" 2>/dev/null || return 1
    umount "$_mnt" 2>/dev/null
    return 0
}

# 清一个分区：解挂 → 容量 sanity → make_f2fs → fsck 复验 → mount 复验，
#           任一环节不过就重来，两次仍不过直接停手（不清 BCB、不重启）
rescue_wipe_part() {
    _name=$1; _title=$2
    _fs=$NF_FIXED_FS
    _dev=$(nf_dev "$_name" 2>/dev/null)
    if [ -z "$_dev" ] || [ ! -b "$_dev" ]; then
        nf_die "没有 $_name 分区（不能半清后重启）"
    fi
    _sz=$(nf_size "$_dev")
    nf_say "== $_title：$_dev  $(nf_human "$_sz")"
    if [ -z "$_sz" ] || ! nf_ge "$_sz" 1048576 2>/dev/null; then
        nf_die "$_name 尺寸异常（${_sz:-空} 字节），拒绝格式化"
    fi
    nf_say "   原文件系统：$(fs_of "$_dev")  → 一律按 ${_fs} 重建"
    nf_setrw "$_dev" >/dev/null 2>&1
    umount -l "/$_name" >/dev/null 2>&1
    case "$_name" in
        userdata) umount -l /data >/dev/null 2>&1; umount -l /sdcard >/dev/null 2>&1 ;;
    esac
    sync

    # 裸分区被 dm 映射持有（TWRP 解密 /data 留下的 dm-crypt）时，make_f2fs/fsck/mount
    # 都可能撞上独占被拒。这里统一改走 loop 透明路径，写完再解绑。
    _tgt="$_dev"; _lp=""
    _hold=$(nf_dm_holder "$_dev")
    if [ -n "$_hold" ]; then
        nf_say "   裸分区被 dm 映射持有（$_hold，解密残留），改走 loop 透明路径"
        _lp=$(nf_loop_wrap "$_dev")
        if [ -z "$_lp" ]; then
            nf_die "$_name 被 $_hold 占用且 loop 包不住，请重启 recovery 后再试（未做任何写入）"
        fi
        _tgt=$_lp
        nf_say "   已包到 $_lp"
    fi

    _try=1
    while [ "$_try" -le 2 ]; do
        nf_say "   第 $_try 次 make_f2fs（label=$_name）…"
        if nf_mkfs_f2fs "$_tgt" "$_name"; then
            # 格式化若被 dm 占用逼到 loop 上，后续 fsck/mount 也必须走同一节点
            if [ -n "$NF_MKFS_TGT" ] && [ "$NF_MKFS_TGT" != "$_tgt" ]; then
                _tgt=$NF_MKFS_TGT; _lp=$NF_MKFS_TGT
                nf_say "   校验改走 $_tgt"
            fi
            sync
            if nf_fsck_check "$_tgt" && nf_mount_check "$_tgt" "$_fs"; then
                nf_loop_unwrap "$_lp"
                nf_say "   [OK] 已重建为 ${_fs}，fsck 与 mount 均通过，容量 $(nf_human "$_sz")"
                return 0
            fi
            nf_say "   [!] 第 $_try 次格式化后校验不通过"
        else
            nf_say "   [!] 第 $_try 次 make_f2fs 失败${NF_LAST_ERR:+（$NF_LAST_ERR）}"
        fi
        _try=$((_try + 1))
    done
    nf_loop_unwrap "$_lp"
    nf_die "$_name 格式化两次仍不通过，已停手（BCB 未清、不重启），请人工检查分区"
}

# 清 BCB：misc 前 1088 B 写零，抹掉 boot-recovery --prompt_and_wipe_data；写完复读
rescue_clear_bcb() {
    _dev=$(nf_dev misc 2>/dev/null)
    if [ -z "$_dev" ] || [ ! -b "$_dev" ]; then
        nf_die "没有 misc 分区，BCB 清不掉（重启后还会弹清数据页）"
    fi
    nf_setrw "$_dev" >/dev/null 2>&1
    nf_say "== BCB：$_dev"
    nf_say "   清空前内容：$(bcb_show "$_dev" | tr '\n' ' ')"
    dd if=/dev/zero of="$_dev" bs=$BCB_SIZE count=1 conv=fsync 2>/dev/null || nf_die "清 BCB 失败"
    sync
    _after=$(bcb_show "$_dev")
    if [ -n "$_after" ]; then
        nf_die "BCB 清零后仍读到内容：$_after（不重启，避免又弹清数据页）"
    fi
    nf_say "   [OK] 前 $BCB_SIZE 字节已清零，复读为空"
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
            nf_say "   $_n：$_d  $(nf_human "$(nf_size "$_d")")  文件系统 $(fs_of "$_d")"
        else
            nf_say "   $_n：没有这个分区"
        fi
    done
    if nf_data_ready; then
        nf_say "   /data：已解密可用"
    else
        nf_say "   /data：未挂载或未解密（换 ROM 后解不开就是这种情况）"
    fi
    nf_say "   说明：wipe 清 userdata + metadata + BCB 后重启；clearmeta 只清 metadata"
}

# bootcheck：init oneshot 用，只读 BCB，快速返回，不动任何分区
do_bootcheck() {
    nf_say "== 换 ROM 救援 / bootcheck（只读，不动分区）"
    nf_say "   当前槽：$(nf_slot)"
    _misc=$(nf_dev misc 2>/dev/null)
    if [ -z "$_misc" ] || [ ! -b "$_misc" ]; then
        nf_say "   BCB：没有 misc 分区"
        return 0
    fi
    _c=$(bcb_show "$_misc")
    case "$_c" in
        "")                      nf_say "   BCB 为空（正常，会直接进系统/当前槽）" ;;
        *prompt_and_wipe_data*)  nf_say "   [!] BCB=prompt_and_wipe_data：上次启动判 data 不可用，重启会停在清数据页" ;;
        *boot-recovery*)         nf_say "   [!] BCB 里有 boot-recovery 指令（下次进 recovery）" ;;
        *)                       nf_say "   BCB：$_c" ;;
    esac
    nf_keep_log
    return 0
}

case "$MODE" in
status)
    show_status
    ;;
bootcheck)
    do_bootcheck
    ;;
clearmeta)
    if [ -e "$LOCK" ]; then nf_die "已有另一个 nf_rescue 在执行（$LOCK）"; fi
    echo $$ >"$LOCK"; trap 'rm -f "$LOCK"' EXIT
    nf_say "== 换 ROM 救援 / 只清 metadata（userdata 分区保留，但其数据不可读）"
    rescue_wipe_part metadata "metadata"
    rescue_clear_bcb
    sync
    nf_keep_log
    nf_say "== 完成。userdata 分区没动，但它的 DE key 已随 metadata 一起作废，数据不可读；重启后若仍解不开 data，改用 wipe"
    ;;
wipe)
    if [ -e "$LOCK" ]; then nf_die "已有另一个 nf_rescue 在执行（$LOCK）"; fi
    echo $$ >"$LOCK"; trap 'rm -f "$LOCK"' EXIT
    nf_say "== 换 ROM 救援 / 清 userdata + metadata + BCB"
    _c=$(bcb_show "$(nf_dev misc 2>/dev/null)" 2>/dev/null)
    nf_say "   应用前 BCB：${_c:-空}"
    rescue_wipe_part userdata "userdata"
    rescue_wipe_part metadata "metadata"
    rescue_clear_bcb
    umount -l /data >/dev/null 2>&1
    umount -l /metadata >/dev/null 2>&1
    umount -l /sdcard >/dev/null 2>&1
    sync
    nf_say "== 清完了。userdata/metadata 已重建为 f2fs 并通过校验，BCB 已抹掉"
    nf_keep_log
    if [ "$NO_REBOOT" = "1" ]; then
        nf_say "== 按 --no-reboot 不重启；手动重启后就是全新 data"
    else
        nf_say "== 3 秒后重启系统…"
        sleep 3
        sync
        reboot system 2>/dev/null || reboot
    fi
    ;;
*)
    nf_say "用法: nf_rescue.sh status | bootcheck | clearmeta | wipe [--no-reboot]"
    exit 1
    ;;
esac
exit 0
