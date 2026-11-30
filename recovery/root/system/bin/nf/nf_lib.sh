#!/system/bin/sh
# nf_lib.sh —— 自定义功能公共函数（红魔 11 Pro+ / sm88XX / TWRP 4.0）
#
# 2026-11-19 修复：本机所有分区都是 A/B 命名（boot_a / init_boot_a …），
# 之前脚本直接找 /dev/block/by-name/boot 这类裸名，一定找不到，
# 导致备份/还原/全量包全部失败。现在统一走 nf_dev() 解析：
#   裸名 boot -> 当前槽 boot_a
#   已带槽位 boot_a -> 原样返回
# 找不到则返回 1，由调用方决定跳过还是报错。

NF_LOG=${NF_LOG:-/tmp/nf.log}

nf_say() { echo "$*"; echo "$*" >>"$NF_LOG" 2>/dev/null; }
nf_die() { nf_say "[错误] $*"; exit 1; }

nf_byname() { echo "/dev/block/by-name/$1"; }

nf_slot() {
    s=$(getprop ro.boot.slot_suffix)
    [ -n "$s" ] || s=_a
    echo "$s"
}

# 解析分区设备节点（自动补当前槽后缀，也支持裸名/函数外的 _a _b）
nf_dev() {
    name=$1
    if [ -e "/dev/block/by-name/$name" ]; then
        echo "/dev/block/by-name/$name"
        return 0
    fi
    slot=$(nf_slot)
    if [ -e "/dev/block/by-name/$name$slot" ]; then
        echo "/dev/block/by-name/$name$slot"
        return 0
    fi
    other=_a
    [ "$slot" = "_a" ] && other=_b
    if [ -e "/dev/block/by-name/$name$other" ]; then
        echo "/dev/block/by-name/$name$other"
        return 0
    fi
    return 1
}

# 逻辑分区（super 里）判断：by-name 没有节点但 mapper 有
nf_is_logical() { [ -e "/dev/block/mapper/$1" ]; }

# 分区/文件字节数：普通文件 → blockdev → sysfs → /proc/partitions 依次兜底
# 注意：临时镜像（/tmp/xxx.img）是普通文件，blockdev/sysfs/partitions 全都取不到，
# 必须先用 stat 兜住，否则调用方拿到空值，$(( MAXSZ - )) 会直接语法错、脚本被杀。
nf_size() {
    if [ -f "$1" ]; then
        fsz=$(stat -c %s "$1" 2>/dev/null)
        [ -n "$fsz" ] && { echo "$fsz"; return; }
        fsz=$(wc -c < "$1" 2>/dev/null | tr -d ' ')
        [ -n "$fsz" ] && { echo "$fsz"; return; }
    fi
    # 注意：TWRP 的 mksh 是 32 位整数，$((sec * 512)) 在 >4 GiB 的分区上会溢出成负数
    # （userdata 244 GB 曾算出 -662732800，导致救援脚本误判“尺寸异常”拒绝格式化）。
    # 所以这里一律走 awk（双精度）做乘法，并且不做数值比较、只做数字合法性检查。
    sz=$(blockdev --getsize64 "$1" 2>/dev/null)
    case "$sz" in
        ''|*[!0-9]*|0) ;;
        *) echo "$sz"; return ;;
    esac
    real=$(readlink -f "$1" 2>/dev/null)
    nb=$(basename "$real")
    sec=$(cat "/sys/class/block/$nb/size" 2>/dev/null)
    case "$sec" in
        ''|*[!0-9]*) ;;
        *) awk -v s="$sec" 'BEGIN{printf "%.0f\n", s*512}'; return ;;
    esac
    awk -v n="$nb" '$4==n {print $3*1024; exit}' /proc/partitions 2>/dev/null
}

nf_human() {
    awk -v b="$1" 'BEGIN{split("B KB MB GB TB",u," ");i=1;while(b>=1024&&i<5){b/=1024;i++}printf "%.1f%s",b,u[i]}'
}

nf_free() {
    df -k "$1" 2>/dev/null | tail -1 | awk '{print $4*1024}'
}

nf_md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
# 读文件/设备的 32 位小端整数（读 vendor_boot 头部字段用）
nf_u32() { dd if="$1" bs=1 skip="$2" count=4 2>/dev/null | od -An -tu4 2>/dev/null | tr -d ' \n'; }

# ---- 外挂资源：lenovocust -> /cust ------------------------------------------
# TWRP 本身不会自动挂 lenovocust，任何脚本要读 /cust/TWRP-1 之前都先调这个。
# 已经挂着直接返回；没挂就自己挂（先 rw，失败退 ro）。
nf_cust_mount() {
    [ -d /cust/TWRP-1 ] && return 0
    dev=$(nf_dev lenovocust 2>/dev/null)
    if [ -z "$dev" ] || [ ! -b "$dev" ]; then
        nf_say "[警告] 没有 lenovocust 分区，/cust/TWRP-1 不可用"
        return 1
    fi
    mkdir -p /cust 2>/dev/null
    if mount -t ext4 "$dev" /cust 2>/dev/null || mount -t ext4 -o ro "$dev" /cust 2>/dev/null; then
        nf_say "== 已挂载 lenovocust -> /cust（$dev）"
    fi
    [ -d /cust/TWRP-1 ] && return 0
    nf_say "[错误] lenovocust 挂载失败（$dev），/cust/TWRP-1 不可用"
    return 1
}

# 大数比较（sh 的 [ ] 是 32 位，几 GB 会溢出，统一交给 awk）
nf_ge() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a >= b)}'; }
nf_add() { awk -v s="$1" -v n="$2" 'BEGIN{printf "%.0f", s + n}'; }

# /data 是否已解密可用
nf_data_ready() {
    [ -d /data/media/0 ] && [ -d /data/adb ] && return 0
    [ -d /data/adb ] && return 0
    mount | grep -q " /data " && return 0
    return 1
}

# ---- 块设备只读标志 ---------------------------------------------------------
# update_engine 写完目标槽后会把该槽的块设备全部设成只读（/sys/class/block/<x>/ro = 1），
# 于是 TWRP 里再往这些分区 dd 就是 EROFS。典型现象：装完一次全量包之后，
# “安装 TWRP”写 vendor_boot_a 成功、写 vendor_boot_b 失败（A 槽 ro=0，B 槽 ro=1）。
# kernel 的 ro 标志不落盘，重启即恢复，所以写之前清一下就行。
nf_setrw() {
    [ -n "$1" ] || return 1
    real=$(readlink -f "$1" 2>/dev/null)
    [ -n "$real" ] || return 1
    nb=$(basename "$real")
    [ "$(cat "/sys/class/block/$nb/ro" 2>/dev/null)" = "1" ] || return 0
    blockdev --setrw "$real" 2>/dev/null || blockdev --setrw "$1" 2>/dev/null
    if [ "$(cat "/sys/class/block/$nb/ro" 2>/dev/null)" = "1" ]; then
        nf_say "[警告] $1（$nb）只读标志清不掉，写入会失败"
        return 1
    fi
    nf_say "   $nb 原来是只读（被全量包写过），已改回可写"
    return 0
}

# 列出可备份的物理分区（含槽位，排除杂项）
nf_list_parts() {
    for d in /dev/block/by-name/*; do
        n=$(basename "$d")
        case "$n" in
            ALIGN_TO_128K_*|cdt|ddr|devinfo|dpm|efisp|fsg|fsc|fs_bkup|apdp|apdpb|connsec|frp|misc|persist*|rawdump|secdata|xbl*) continue ;;
        esac
        [ -e "$d" ] && echo "$n"
    done
}
