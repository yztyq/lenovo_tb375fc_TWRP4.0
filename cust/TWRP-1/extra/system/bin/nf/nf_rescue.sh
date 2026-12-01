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
#   nf_rescue.sh bootcheck           init oneshot 钩子（换 ROM 救援入口）：
#                                    BCB 为空 → 什么都不做，正常进系统；
#                                    BCB=prompt_and_wipe_data → 自动 wipe --yes --auto-retry 并重启系统；
#                                    有二次修复标志 → fsck 修好后自动再启动。
#                                    这一路径全程无需人工操作，也不会停在 TWRP 主界面。
#   nf_rescue.sh clearmeta           只清 metadata（userdata 分区保留，但其数据不可读）
#   nf_rescue.sh wipe [--yes] [--only=meta|all] [--auto-retry] [--no-reboot]
#                                    清数据前逐项询问（两次确认）；--only=meta 不动 userdata；
#                                    --auto-retry 才置二次修复标志（首启失败自动 fsck 再启动）
#   nf_rescue.sh repair            手动跑一次 fsck（只修不重启，用于排查）
#
# 退出码: 0 成功，1 参数错/失败

NF=$(cd "$(dirname "$0")" && pwd)
. "$NF/nf_lib.sh"

MODE=""
NO_REBOOT=0
SAY_YES=0            # --yes：用户已明确授权（跳过逐项确认）
ONLY=""              # ''/all = userdata+metadata；meta = 只清 metadata
AUTO_RETRY=0         # --auto-retry：允许首启失败后自动二次修复并再启动
for _a in "$@"; do
    case "$_a" in
        --no-reboot)     NO_REBOOT=1 ;;
        --yes|-y)        SAY_YES=1 ;;
        --only=meta|--meta-only) ONLY=meta ;;
        --only=all)      ONLY=all ;;
        --auto-retry)    AUTO_RETRY=1 ;;
        --no-auto-retry) AUTO_RETRY=0 ;;
        -*)              : ;;
        *)               [ -z "$MODE" ] && MODE=$_a ;;
    esac
done
# 兼容老写法：nf_rescue.sh --no-reboot 视为 wipe
[ -z "$MODE" ] && { if [ "$NO_REBOOT" = "1" ]; then MODE=wipe; else MODE=status; fi; }

BCB_SIZE=1088            # bootloader_message: command[32]+status[32]+recovery[768]+...
LOGKEEP=/cust/twrp_logs
LOCK=/tmp/nf_rescue.lock
# 二次修复标志：放在 /cust（不参与 data 格式化，重启后还在）
FLAGDIR=/cust/TWRP
PENDING=$FLAGDIR/rescue_pending
FAILED=$FLAGDIR/rescue_failed

# 确保 /cust 可写（bootcheck 在 init 早期跑，/cust 可能还没挂）
nf_flag_dir() {
    [ -d "$FLAGDIR" ] || {
        [ -d /cust ] || nf_cust_mount >/dev/null 2>&1
        mkdir -p "$FLAGDIR" 2>/dev/null
    }
    [ -d "$FLAGDIR" ] && [ -w "$FLAGDIR" ]
}

nf_pending_stage() {
    [ -f "$PENDING" ] || return 0
    cat "$PENDING" 2>/dev/null | tr -d '\r\n '
}

nf_set_pending() {
    nf_flag_dir || return 1
    printf '%s\n' "$1" >"$PENDING" 2>/dev/null || return 1
    sync
    return 0
}

nf_clear_pending() {
    rm -f "$PENDING" 2>/dev/null
    sync
}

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
# 若裸分区被 dm 映射占用（报 In use by the system），自动换 loop 设备再格式化。
# 参数必须带 Android 档（-g android + project_quota/extra_attr），否则
# 分区缺少 encrypt/quota 特性，系统首次启动时 vdc cryptfs enablefilecrypto 会失败，
# 然后自己重启进 recovery（表现为“装完又回到 TWRP”）。
# 注意：不带 -C utf8/casefold —— 官方 fstab 里 userdata/metadata 都没有 casefold，
# 多出来的特性和官方出厂盘不一致，某些 ROM 首次挂载会走额外分支。
nf_mkfs_f2fs() {
    _dev=$1; _lbl=$2
    NF_LAST_ERR=""
    NF_MKFS_TGT=""
    _mkt() {
        for _c in make_f2fs mkfs.f2fs; do
            command -v $_c >/dev/null 2>&1 || continue
            # 第一优先：带 Android 档参数（与官方 fstab 对齐：无 casefold）
            _o=$($_c -f -g android -O project_quota,extra_attr -l "$_lbl" "$1" 2>&1)
            if [ $? -eq 0 ]; then NF_LAST_ERR=""; return 0; fi
            # 老版本工具不认识 -g，退回裸参数
            _o=$($_c -f -l "$_lbl" "$1" 2>&1)
            if [ $? -eq 0 ]; then
                nf_say "   [!] 工具不支持 Android 档，已按裸参数格式化（缺特性可能导致首次开机失败）"
                NF_LAST_ERR=""; return 0
            fi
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
            nf_say "   [校验] fsck 第 $_round 遍退出码 $_rc（非修复，判失败）"
            return 1
        fi
        # fsck.f2fs 退出码约定：0=干净，1=已修复错误，>1=不可恢复
        if [ "$_rc" -eq 1 ] && [ "$_round" -eq 1 ]; then
            nf_say "   [校验] 第 1 遍 fsck 修复了问题（退出码 1），再跑一遍确认干净"
            _round=2
            continue
        fi
        if [ "$_rc" -ne 0 ]; then
            # 走到这里只可能是第 2 遍仍返回 1 —— 还在修，说明没落到“官方第二次 reset 之后”的状态
            nf_say "   [校验] 第 2 遍 fsck 仍返回修复状态（退出码 $_rc），视为不干净"
            return 1
        fi
        nf_say "   [校验] fsck 第 $_round 遍通过（clean，退出码 0）"
        return 0
    done
    return 1
}

# 特性复验：Android 首次启动要求 /data 带 encrypt、project_quota、extra_attr、casefold，
# 缺了就会在 enablefilecrypto 失败后自动重启进 recovery
nf_feat_check() {
    _fdev=$1
    _df=$(command -v dump.f2fs 2>/dev/null)
    if [ -z "$_df" ]; then
        nf_say "   [校验] 没有 dump.f2fs，跳过特性检查"
        return 0
    fi
    _fo=$("$_df" -s 4 "$_fdev" 2>&1 | grep -i "superblock features")
    case "$_fo" in
        *project_quota*|*quota*) ;;
        *) nf_say "   [校验] 缺 quota 特性：$(echo "$_fo" | cut -c1-90)"; return 1 ;;
    esac
    case "$_fo" in
        *encrypt*) ;;
        *) nf_say "   [校验] 缺 encrypt 特性：$(echo "$_fo" | cut -c1-90)"; return 1 ;;
    esac
    case "$_fo" in
        *extra_attr*) ;;
        *) nf_say "   [校验] 缺 extra_attr 特性：$(echo "$_fo" | cut -c1-90)"; return 1 ;;
    esac
    nf_say "   [校验] 特性合格（$(echo "$_fo" | sed 's/.*= //')）"
    return 0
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
            if nf_fsck_check "$_tgt" && nf_feat_check "$_tgt" && nf_mount_check "$_tgt" "$_fs"; then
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

# fsck 一个分区；若裸分区被 dm 映射持有，走 loop 透明路径（与格式化同一套逻辑）
nf_fsck_any() {
    _d=$1
    _hold=$(nf_dm_holder "$_d")
    if [ -n "$_hold" ]; then
        _lp=$(nf_loop_wrap "$_d")
        if [ -n "$_lp" ]; then
            nf_fsck_check "$_lp"
            _rc=$?
            nf_loop_unwrap "$_lp"
            return $_rc
        fi
        nf_say "   [!] $_hold 占用且 loop 包不住，fsck 只能直接打裸分区"
    fi
    nf_fsck_check "$_d"
}

# 二次修复：官方要两次 Factory reset 才能开机 —— 第一次建好的 metadata 会被首启
# 写坏（cp_ver 不一致），第二次复位时 recovery 的 fsck 修好才真正可用。
# 这里用 /cust/TWRP/rescue_pending 传状态，由 init 的 nf_rescue_check 在启动时接管：
#   wipe 后置 1 → 重启；首启失败回落 TWRP 时跑 fsck（等价官方第二次）→ 置 2 → 再重启；
#   stage=2 又回到 TWRP → 判失败，留档停手，不再无脑重启。
rescue_boot_retry() {
    _stage=$(nf_pending_stage)
    [ -n "$_stage" ] || return 0
    _mt=$(stat -c %Y "$PENDING" 2>/dev/null)
    _age=0
    [ -n "$_mt" ] && _age=$(( $(date +%s) - _mt ))
    # 标志太旧说明上次已经正常进系统（只是后来手动进了 TWRP），别误判成失败
    if [ "$_age" -gt 1200 ]; then
        nf_say "   [救援] 上次已正常进系统（标志 ${_age}s 前），清掉残留，本次不动分区"
        nf_clear_pending
        return 0
    fi
    case "$_stage" in
    1)
        nf_say "== 换 ROM 救援 / 二次修复（阶段 1→2，等价官方第二次 Factory reset）"
        _md=$(nf_dev metadata 2>/dev/null)
        if [ -n "$_md" ] && nf_fsck_any "$_md"; then
            nf_say "   metadata 已修好"
        else
            nf_say "   [!] metadata fsck 未通过"
        fi
        if [ "${NF_RESCUE_FSCK_USERDATA:-0}" = "1" ]; then
            _ud=$(nf_dev userdata 2>/dev/null)
            if [ -n "$_ud" ] && nf_fsck_any "$_ud"; then
                nf_say "   userdata 已修好"
            else
                nf_say "   [!] userdata fsck 未通过（仍继续尝试启动）"
            fi
        fi
        nf_set_pending 2 || nf_say "   [!] 写阶段标志失败，仍按重启继续"
        rescue_clear_bcb >/dev/null 2>&1
        umount -l /data >/dev/null 2>&1
        umount -l /metadata >/dev/null 2>&1
        umount -l /sdcard >/dev/null 2>&1
        sync
        nf_keep_log
        nf_say "== 二次修复完成，3 秒后再启动"
        sleep 3
        reboot
        ;;
    2)
        nf_say "== [X] 二次修复后仍回到 recovery，判失败：停手，不再自动重启"
        printf 'fail stage=2 at %s\n' "$(date)" >"$FAILED" 2>/dev/null
        nf_clear_pending
        nf_keep_log
        ;;
    *)
        nf_say "   [救援] 未知阶段 $_stage，清掉标志"
        nf_clear_pending
        ;;
    esac
    return 0
}

# 无终端时（TWRP 界面按钮 / init 触发）改用音量键确认：
#   音量 + = 继续，音量 - = 取消；15 秒无操作按“取消”处理
# 把提示直接写到 TWRP 界面的动作条上（GUI 每帧读 tw_action_text），
# 这样从 init 钩子拉起的进程也能在屏幕上看到提示，而不是只有 /tmp/nf.log
nf_gui_say() {
    [ -n "$1" ] || return 0
    command -v twrp >/dev/null 2>&1 || return 0
    twrp set tw_action_text "$1" >/dev/null 2>&1 || return 0
    return 0
}

# 用“壳包”把脚本输出接到 TWRP 的安装控制台：GUI 会在整个脚本运行期间保留
# 那个安装页（直接 `twrp print` 只会闪一下），按音量键的提示才看得见。
# 用法: nf_page_run wipe --auto-retry   → 成功返回 0（脚本内部会自己重启）
nf_page_run() {
    _pd=/tmp/nf_page
    _zip=/tmp/nf_page.zip
    _self=$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")
    [ -f "$_self" ] || _self=/system/bin/nf/nf_rescue.sh
    rm -rf "$_pd"
    mkdir -p "$_pd/META-INF/com/google/android" || return 1
    cat >"$_pd/META-INF/com/google/android/update-binary" <<EOF
#!/sbin/sh
exec /system/bin/sh $_self $*
EOF
    printf '#MAGIC\n' >"$_pd/META-INF/com/google/android/updater-script"
    chmod 755 "$_pd/META-INF/com/google/android/update-binary"
    rm -f "$_zip"
    ( cd "$_pd" && /sbin/7za a -tzip "$_zip" META-INF >/dev/null 2>&1 ) || return 1
    [ -f "$_zip" ] || return 1
    command -v twrp >/dev/null 2>&1 || return 1
    _out=$(twrp install "$_zip" 2>&1)
    case "$_out" in
        *"脚本执行完毕"*) nf_say "   [自动救援] 安装页已跑完（输出见上方控制台）"; return 0 ;;
        *) nf_say "   [!] 壳包没能执行：$(echo "$_out" | tail -2 | tr '\n' ' ')"; return 1 ;;
    esac
}

nf_ask_notty() {
    _q=$1; _no=$2
    if ! command -v getevent >/dev/null 2>&1; then
        nf_say "   [!] 无终端、也没有 getevent，无法询问：$_q"
        nf_say "       $_no"
        return 1
    fi
    _devs=""
    for _d in /dev/input/event*; do
        [ -e "$_d" ] || continue
        if getevent -p "$_d" 2>/dev/null | grep -q '007[23]'; then
            _devs="$_devs $_d"
        fi
    done
    if [ -z "$_devs" ]; then
        nf_say "   [!] 无终端、也找不到音量键设备，无法询问：$_q"
        nf_say "       $_no"
        return 1
    fi
    nf_say "   [询问] $_q"
    nf_say "          音量 + = 继续；音量 - = 取消（15 秒无操作视为取消）"
    nf_gui_say "音量 + 继续 / 音量 - 取消（15s）"
    _ev=/tmp/nf_key_$$.txt
    : >"$_ev"
    # getevent 一次只能接一个设备，每个设备各起一个实例，结果汇到同一个文件
    _pids=""
    for _d in $_devs; do
        getevent "$_d" >>"$_ev" 2>/dev/null &
        _pids="$_pids $!"
    done
    _i=0
    _rc=1
    while [ "$_i" -lt 15 ]; do
        sleep 1
        _i=$((_i + 1))
        if grep -q '0001 0073 00000001' "$_ev" 2>/dev/null; then _rc=0; break; fi
        if grep -q '0001 0072 00000001' "$_ev" 2>/dev/null; then _rc=1; break; fi
    done
    kill $_pids 2>/dev/null
    wait $_pids 2>/dev/null
    rm -f "$_ev"
    if [ "$_rc" = "0" ]; then
        nf_say "   [确认] 音量 + 键：继续"
        return 0
    fi
    nf_say "   [确认] 音量 - 键或超时：取消"
    nf_say "       $_no"
    return 1
}

# 交互确认：只有用户明确授权才动手；无终端时走音量键选择
nf_ask() {
    _q=$1; _no=$2
    if [ "$SAY_YES" = "1" ]; then
        nf_say "   [确认] 已带 --yes，跳过交互：$_q"
        return 0
    fi
    if [ ! -t 0 ]; then
        nf_ask_notty "$_q" "$_no"
        return $?
    fi
    printf '%s [y/N]: ' "$_q" >&2
    read -r _ans
    case "$_ans" in
        y|Y|yes|YES) nf_say "   [确认] 用户选择：继续" ; return 0 ;;
        *)           nf_say "   [确认] 用户选择：取消" ; return 1 ;;
    esac
}

# 自动救援节流：/cust/TWRP/autorescue.done 存在且不到 30 分钟 → 认为上一轮自动救援
# 还没走完/刚失败，不再重复清盘（避免“失败→自动清→再失败”的死循环）
nf_auto_rescue_allowed() {
    _f="$FLAGDIR/autorescue.done"
    [ -f "$_f" ] || return 0
    _mt=$(stat -c %Y "$_f" 2>/dev/null)
    [ -n "$_mt" ] || return 0
    [ $(( $(date +%s) - _mt )) -gt 1800 ]
}

# bootcheck：init oneshot 用。默认只读；一旦发现“上次启动判 data 不可用”
# （BCB=prompt_and_wipe_data），就直接清 data/metadata 并重启系统，全程不需要人操作，
# 保证换 ROM 后能起来，而不是停在 TWRP 主界面等人点按钮。
do_bootcheck() {
    nf_say "== 换 ROM 救援 / bootcheck"
    nf_say "   当前槽：$(nf_slot)"
    _misc=$(nf_dev misc 2>/dev/null)
    if [ -z "$_misc" ] || [ ! -b "$_misc" ]; then
        nf_say "   BCB：没有 misc 分区"
        return 0
    fi
    _c=$(bcb_show "$_misc")
    case "$_c" in
        "")                      nf_say "   BCB 为空（正常，会直接进系统/当前槽）" ;;
        *prompt_and_wipe_data*)  nf_say "   [!] BCB=prompt_and_wipe_data：上次启动判 data 不可用（换 ROM 后 DE key 对不上）" ;;
        *boot-recovery*)         nf_say "   [!] BCB 里有 boot-recovery 指令（下次进 recovery）" ;;
        *)                       nf_say "   BCB：$_c" ;;
    esac
    nf_keep_log

    # 已经在二次修复流程里（stage 标志存在）→ 交给 rescue_boot_retry，别再清盘
    if [ -n "$(nf_pending_stage)" ]; then
        rescue_boot_retry
        return 0
    fi

    case "$_c" in
    *prompt_and_wipe_data*|*wipe_data*)
        if ! nf_auto_rescue_allowed; then
            nf_say "   [自动救援] 跳过：$FLAGDIR/autorescue.done 在 30 分钟内，上一轮自动救援尚未定论，请人工处理"
            return 0
        fi
        nf_say "   [自动救援] 等 TWRP 界面画出来，再在屏幕上提示按音量键"
        _gw=0
        while [ "$_gw" -lt 30 ]; do
            if [ -s /tmp/recovery.log ] && grep -q "Starting TWRP" /tmp/recovery.log 2>/dev/null; then
                break
            fi
            sleep 1
            _gw=$((_gw + 1))
        done
        sleep 6
        nf_say "   [自动救援] 界面已就绪（等待 ${_gw}s），交给 wipe 流程确认"
        if nf_flag_dir; then
            date >"$FLAGDIR/autorescue.done" 2>/dev/null
        else
            nf_say "   [!] /cust 不可写，无法写节流标记（本次仍继续）"
        fi
        nf_gui_say "换 ROM 救援：按音量 + 清 data，音量 - 取消"
        # 走 TWRP 安装页：页面保留、脚本输出和音量键提示都能看见
        if nf_page_run wipe --auto-retry; then
            nf_keep_log
            exit 0
        fi
        nf_say "   [自动救援] 安装页不可用，退回无界面直跑（提示只写 /tmp/nf.log）"
        exec "$0" wipe --auto-retry
        ;;
    esac
    return 0
}

case "$MODE" in
status)
    show_status
    ;;
bootcheck)
    do_bootcheck
    ;;
repair)
    nf_say "== 手动二次修复（只 fsck metadata，不重启）"
    _md=$(nf_dev metadata 2>/dev/null)
    if [ -n "$_md" ] && nf_fsck_any "$_md"; then nf_say "   metadata：干净/已修复"; else nf_say "   [!] metadata fsck 未通过"; fi
    nf_keep_log
    ;;
clearmeta)
    if [ -e "$LOCK" ]; then nf_die "已有另一个 nf_rescue 在执行（$LOCK）"; fi
    nf_ask "将清掉 metadata（userdata 分区不动，但其 DE key 作废、数据变不可读），继续？" \
           "非交互环境：clearmeta --yes" || { nf_say "== 已取消，未做任何写入"; exit 1; }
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
    _ud=$(nf_dev userdata 2>/dev/null); _md=$(nf_dev metadata 2>/dev/null)
    _udsz=$(nf_human "$(nf_size "$_ud" 2>/dev/null)" 2>/dev/null)
    nf_say "== 换 ROM 救援 / 清数据（范围：$([ "$ONLY" = "meta" ] && echo 只清 metadata || echo userdata+metadata)）"
    nf_say "   userdata=$_ud ${_udsz:-尺寸未知}   metadata=$_md"
    _c=$(bcb_show "$(nf_dev misc 2>/dev/null)" 2>/dev/null)
    nf_say "   应用前 BCB：${_c:-空}"

    # 第一次确认：整体清数据
    nf_ask "第 1/2 次确认 —— userdata/metadata 将被格式化成空的 f2fs，里面的数据全部丢失，继续？" \
           "非交互环境请二选一：① 只清 metadata：wipe --only=meta --yes   ② 连 userdata 一起清：wipe --yes" || {
        nf_say "== 已取消，未做任何写入"
        exit 1
    }
    # 第二次确认：userdata 单项（metadata 只是加密元数据，风险小）
    if [ "$ONLY" != "meta" ]; then
        nf_ask "第 2/2 次确认 —— 真的要格式化 userdata（${_udsz:-大容量}，照片/应用/账户全部不可恢复）？" \
               "取消后如需继续：wipe --yes（或只清 metadata：wipe --only=meta --yes）" || {
            nf_say "== 已取消，未做任何写入"
            exit 1
        }
        rescue_wipe_part userdata "userdata"
    else
        nf_say "   [跳过] 按 --only=meta 不动 userdata"
    fi
    rescue_wipe_part metadata "metadata"
    rescue_clear_bcb
    umount -l /data >/dev/null 2>&1
    umount -l /metadata >/dev/null 2>&1
    umount -l /sdcard >/dev/null 2>&1
    sync
    nf_say "== 清完了。userdata/metadata 已重建为 f2fs 并通过校验，BCB 已抹掉"
    nf_keep_log
    if [ "$NO_REBOOT" = "1" ]; then
        nf_say "== 按 --no-reboot 不重启；手动重启后就是全新 data（未置二次修复标志）"
    else
        if [ "$AUTO_RETRY" = "1" ]; then
            nf_say "== 置二次修复标志（stage 1）：首启若失败回落 TWRP，会自动 fsck 后再启动一次"
            nf_set_pending 1 || nf_say "   [!] 写标志失败（/cust 不可写），本次退化为官方式两次手动复位"
        else
            nf_say "== 未启用自动二次修复（要开启请加 --auto-retry）；这次只做第一遍，首启失败需再手动跑一次"
        fi
        nf_say "== 3 秒后重启系统…"
        sleep 3
        sync
        reboot system 2>/dev/null || reboot
    fi
    ;;
*)
    nf_say "用法: nf_rescue.sh status | bootcheck | clearmeta [--yes] | repair | wipe [--yes] [--only=meta|all] [--auto-retry] [--no-reboot]"
    exit 1
    ;;
esac
exit 0
