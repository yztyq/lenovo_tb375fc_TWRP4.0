#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
一键生成 TWRP vendor_boot（联想小新 Pad Pro 12.7 2025 / TB375FC / MT6897）

输入：任意固件的 vendor_boot.img（官方线刷包 image 目录，或任意已带补丁的产物）
输出：vendor_boot_TWRP-<时间戳>.img（默认与本脚本同目录）

做什么
------
官方 vendor_boot（header v4）结构：
    [header 4096] [platform 段] [recovery 段] [dtb] [ramdisk_table]
    1) platform / dtb   —— 原样照搬（逐字节不动）
    2) recovery 段      —— 优先用输入镜像自带的段（它可能已经带全部补丁）；
                           解不开（官方包）才退回 资料\\twrp_seg_latest.bin
    3) cmdline          —— 追加 androidboot.selinux=permissive
    4) 两行补丁级        —— 写死 2299-12-05（见下）
    5) 内置补丁（段里已有就跳过，全部幂等）
         · nf_splash_hold.sh  + init 服务：splash 画完冻结 recovery 主进程 10 s
         · nf_cust_mount.sh   + init 服务：开机自动挂 lenovocust -> /cust
         · nf_rescue.sh       + init 服务：开机看 BCB；换 ROM 后 wipe（data+metadata 一起清）
         · prop.default / init：默认时区 Asia/Shanghai
         · libgui2.so：主界面品牌串截短到机型名（避免溢出屏幕）
    6) 补齐到 64 MiB（vendor_boot_a 分区大小 = 67108864 B）

幂等性
------
四项补丁与两行补丁级都是“先查后改”；一项没改就原样沿用输入的段字节、不重压缩，
因此拿 CI 产物当底料跑一遍，输出与输入 md5 完全相同（可直接重复跑，不会越跑越乱）。

两个开机脚本与仓库 yztyq/lenovo_tb375fc_TWRP4.0 逐字节一致（1115 B / 2389 B），
所以“本地一键生成”与“仓库 CI 产物”注入的内容是同一份。

用法
----
    python make_twrp_vendor_boot.py --base "D:\\...\\image\\vendor_boot.img"
    python make_twrp_vendor_boot.py --base "..." --outdir "D:\\out"

补丁级（固定）
--------------
overlay 里的 prop.default 有“两行”补丁级，recovery 用它向 TEE 报当前补丁级：
    ro.build.version.security_patch   → Android os_patchlevel
    ro.vendor.build.security_patch    → vendor_patchlevel
两行都必须 >= 本机密钥 blob 里记的值，否则 TEE 报
    BeginOperation -> -62 KEY_REQUIRES_UPGRADE / UpgradeKey -> -38 INVALID_ARGUMENT
/data 就解不开（ColorOS 上 TWRP 弹密码就是这个原因：只改了第一行）。
实测这套 TEE 只做“>=”比较、无上界，UpgradeKey 不落盘改写，所以两行一律写死
2299-12-05，换固件、升级多少次都不用再填。
"""
import argparse
import hashlib
import os
import struct
import sys
from datetime import datetime

# ---- 输出模式：--brief 时先把明细缓存，最后只打摘要；失败再整段回放 ----
_BPRINT = print
_BRIEF = False
_BUF = []


def print(*args, sep=" ", end="\n", **kw):
    if _BRIEF:
        _BUF.append(sep.join(str(x) for x in args))
    else:
        _BPRINT(*args, sep=sep, end=end, **kw)


def _flush():
    for line in _BUF:
        _BPRINT(line)
    _BUF.clear()

PAGE = 4096
LIMIT = 64 * 1024 * 1024
SELINUX = b" androidboot.selinux=permissive"
TZ_LINE = b"persist.sys.timezone=Asia/Shanghai"
PROPS = (b"ro.build.version.security_patch=", b"ro.vendor.build.security_patch=")
DEFAULT_PL = "2299-12-05"

HERE = os.path.dirname(os.path.abspath(__file__))
SEG_FILE = os.path.join(HERE, "资源", "overlay_seg.bin")
SEG_NOTE = os.path.join(HERE, "资源", "overlay_seg.来源.txt")

SH_DIR = "system/bin/nf/"
CUST_SH_PATH = SH_DIR + "nf_cust_mount.sh"
SPLASH_SH_PATH = SH_DIR + "nf_splash_hold.sh"
RESCUE_SH_PATH = SH_DIR + "nf_rescue.sh"
RESCUE_FILE = os.path.join(HERE, "资源", "nf_rescue.sh")
RC_RESCUE_MARK = b"nf_rescue_check"
RC_PATH = "init.recovery.mt8792.rc"
PROP_PATH = "prop.default"
GUI_SO_PATH = "system/lib64/libgui2.so"
RC_MARK = b"nf_splash_hold"

# ---- TB373FU 触摸适配资产（TB373FU 原厂备份提取，随包放在 资料\TB373FU）----
# 两个型号同为 MT8792、同一份 TWRP 段，差别只在：TB373FU 的 recovery 内核不列
# nt36532.ko、且 4 份 Novatek 触摸固件与本机不同名不同内容，所以只能按 base 的
# platform 机型标记分别注入，不能一份镜像通刷。
TB373FU_ASSET_DIR = os.path.join(HERE, "资料", "TB373FU")
TB373FU_MODULE_FILE = os.path.join(TB373FU_ASSET_DIR, "nt36532.ko")
TB373FU_FIRMWARE_DIR = os.path.join(TB373FU_ASSET_DIR, "firmware")
TB373FU_MODULE_PATH = "lib/modules/nt36532.ko"
TB373FU_WAIT_PATH = "system/bin/tb373fu_wait_tee.sh"
TB373FU_LOAD_MARK = b"insmod /lib/modules/nt36532.ko"
TB373FU_DIAG_MARK = b"nt36532_mod="
TB373FU_MODULE_MD5 = "cfd8121e725f58009182c37677d4fe06"
TB373FU_FIRMWARE = {
    "novatek_ts_fw_boe.bin": "af6336b75896986f6166eaa3dae050c0",
    "novatek_ts_fw_tm.bin": "05a72229fd96d43c05fdb4071892ec70",
    "novatek_ts_mp_boe.bin": "7669dc821de9952d670748533660b691",
    "novatek_ts_mp_tm.bin": "6d6085a7bcf822ffda65b4c53fcc41b1",
}
TB373FU_LOAD_ANCHOR = b'log=/tmp/tb373fu_tee.log\n: > "$log"\n\nSETTLE_POLLS=8\n'
TB373FU_LOAD_INJECT = (
    b'log=/tmp/tb373fu_tee.log\n: > "$log"\n\n'
    b'# TB373FU stock vendor_boot does not list nt36532.ko in its recovery modules.\n'
    b'# Load the tablet\'s own original module from vendor_dlkm, then wait for touch.\n'
    b'if ! grep -q "^nt36532 " /proc/modules 2>/dev/null; then\n'
    b'    insmod /lib/modules/nt36532.ko\n'
    b'    echo "insmod nt36532 rc=$? module=$(md5sum /lib/modules/nt36532.ko 2>/dev/null | cut -d\' \' -f1)" >> "$log"\n'
    b'fi\n\n'
    b'SETTLE_POLLS=8\n'
)
TB373FU_DIAG_ANCHOR = b'echo "touch_dev=$(grep -c \'NVTCapacitiveTouchScreen\' /proc/bus/input/devices 2>/dev/null) kmver=$(getprop vendor.soter.teei.km.version) persist=$(getprop vendor.soter.teei.persist)" >> "$log"\n'
TB373FU_DIAG_APPEND = b'echo "nt36532_mod=$(grep -c \'^nt36532 \' /proc/modules 2>/dev/null) input=$(ls /dev/input/event* 2>/dev/null | tr \'\\n\' \',\')" >> "$log"\n'

# 机型标记：platform 解开后找 ro.product.system.device=（两个型号都在 platform 里写这一行）
MODEL_MARK = b"ro.product.system.device="

# ---- 内置开机脚本：与仓库 recovery/root/system/bin/nf/ 下的文件逐字节一致 ----
CUST_SH = r"""#!/system/bin/sh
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
""".encode("utf-8")

SPLASH_SH = r"""#!/system/bin/sh
# nf_splash_hold.sh -- 让启动 splash 多停留一会儿（默认 10 s）
#
# TWRP 的 splash 由 gui2 画。这里把 recovery 主进程 SIGSTOP 住，帧缓冲不再更新，
# 屏幕上就停在那一帧；HOLD 秒后 SIGCONT，主页面照常出来。期间 nf_cust_mount.sh
# 把 /cust 的 ext4 日志回放等重活做完，恢复后主页面出来就不那么卡。
#
# 时长：默认 10 s。可写 /cust/TWRP-1/tools/splash_hold_seconds，
#       或 /sdcard/TWRP/splash_hold_seconds（/cust 写满时用这个）；
#       写 0，或建 /sdcard/TWRP/nf_no_splash_hold 即关闭。
HOLD=10
for f in /cust/TWRP-1/tools/splash_hold_seconds /sdcard/TWRP/splash_hold_seconds; do
    [ -r "$f" ] && HOLD=$(cat "$f" 2>/dev/null)
done
[ -f /sdcard/TWRP/nf_no_splash_hold ] && exit 0
case "$HOLD" in ''|*[!0-9]*) HOLD=10 ;; esac
[ "$HOLD" -le 0 ] && exit 0

nf_note() { echo "$*" >>/tmp/nf.log 2>/dev/null; }

# ---- 先取 recovery 主进程 pid（要在等 splash 之前做完，否则会错过时机）----
# 1) pidof 最快；2) 日志第 2 行的 "(pid N)"；3) 最后才扫 /proc（用 read 内建，不 fork）
pid=""
for p in $(pidof recovery 2>/dev/null); do
    case "$p" in ''|*[!0-9]*) continue ;; esac
    if [ -z "$pid" ] || [ "$p" -lt "$pid" ]; then pid=$p; fi
done
if [ -z "$pid" ]; then
    pid=$(sed -n '2p' /tmp/recovery.log 2>/dev/null | sed -n 's/.*(pid *\([0-9][0-9]*\)).*/\1/p')
fi
if [ -z "$pid" ]; then
    for d in /proc/[0-9]*; do
        read c < "$d/comm" 2>/dev/null || continue
        [ "$c" = "recovery" ] || continue
        p=${d#/proc/}
        if [ -z "$pid" ] || [ "$p" -lt "$pid" ]; then pid=$p; fi
    done
fi
[ -z "$pid" ] && exit 0

# ---- 等 splash 画出来（recovery.log 里 "^gui2:" 那一行）----
# 启动时这一行往往已经写了，那就说明我们已在 splash 期间，直接冻，不再多等。
already=0
grep -q "^gui2:" /tmp/recovery.log 2>/dev/null && already=1
i=0
while [ "$already" -eq 0 ] && [ "$i" -lt 200 ]; do
    grep -q "^gui2:" /tmp/recovery.log 2>/dev/null && break
    i=$((i + 1))
    sleep 0.05
done
[ "$already" -eq 0 ] && sleep 0.6

kill -0 "$pid" 2>/dev/null || exit 0
kill -STOP "$pid" 2>/dev/null || exit 0
nf_note "[splash] 冻结 recovery($pid) ${HOLD}s（gui2 已出现=$already）"
sleep "$HOLD"
kill -CONT "$pid" 2>/dev/null
nf_note "[splash] 已恢复 recovery($pid)"
exit 0
""".encode("utf-8")

# 与仓库文件字节数对表，防止有人手改时两边悄悄跑偏
EXPECT_SH_LEN = {CUST_SH_PATH: 1115, SPLASH_SH_PATH: 2389}
assert len(CUST_SH) == EXPECT_SH_LEN[CUST_SH_PATH], "内置 nf_cust_mount.sh 长度变了（应为 1115 B）"
assert len(SPLASH_SH) == EXPECT_SH_LEN[SPLASH_SH_PATH], "内置 nf_splash_hold.sh 长度变了（应为 2389 B）"

RC_APPEND = """
# ---- 一键生成注入：启动顺序优化 + 自动挂 /cust + 默认东八区 ----
service nf_splash_hold /system/bin/sh /system/bin/nf/nf_splash_hold.sh
    class core
    user root
    group root system
    seclabel u:r:recovery:s0
    oneshot
    disabled

service nf_cust_mount /system/bin/sh /system/bin/nf/nf_cust_mount.sh
    class core
    user root
    group root system
    seclabel u:r:recovery:s0
    oneshot
    disabled

on init
    export TZ Asia/Shanghai

on boot
    start nf_splash_hold
    start nf_cust_mount
    exec - root -- /system/bin/sh -c "sleep 3; /sbin/twrp set tw_time_zone CST-8; /sbin/twrp set tw_time_zone_guisel CST-8; /sbin/twrp set tw_time_zone_guioffset 0; /sbin/twrp set tw_time_zone_guidst 0"
"""

# 时区默认值：TWRP 自带默认会落到 TAIST-8（台北 +8），这里在开机后显式改成
# CST-8（中国标准时间 +8），配合 export TZ 与 prop.default 的 persist.sys.timezone
RC_APPEND_TZ = b"""
on boot
    exec - root -- /system/bin/sh -c "sleep 3; /sbin/twrp set tw_time_zone CST-8; /sbin/twrp set tw_time_zone_guisel CST-8; /sbin/twrp set tw_time_zone_guioffset 0; /sbin/twrp set tw_time_zone_guidst 0"
"""
RC_TZ_MARK = b"twrp set tw_time_zone CST-8"

RC_APPEND_RESCUE = """
# ---- 一键生成注入：换 ROM 后开不了机的救援（nf_rescue.sh）----
# 只做“开机看一眼 BCB”，不动任何分区；真清盘要人手动跑 nf_rescue.sh wipe
service nf_rescue_check /system/bin/sh /system/bin/nf/nf_rescue.sh bootcheck
    class core
    user root
    group root system
    seclabel u:r:recovery:s0
    oneshot
    disabled

on boot
    start nf_rescue_check
""".encode("utf-8")

BRAND_OLD = "YARP Based on TWRP-lenovo-TB375FC-倚窗听雨潜 构建"
BRAND_NEW = "YARP Based on TWRP-lenovo-TB375FC"


def die(msg):
    if _BRIEF:
        _flush()
    _BPRINT("\n[错误] " + msg)
    sys.exit(1)


def md5(b):
    return hashlib.md5(b).hexdigest()


def find_table(b):
    """定位 ramdisk_table，返回 (table_off, platform_size, recovery_size)"""
    for off in range(PAGE, len(b) - 216, 4):
        sz, _o, t = struct.unpack_from("<3I", b, off)
        if t != 1 or not (1_000_000 < sz < len(b)):
            continue
        e1_size, e1_offset, e1_type = struct.unpack_from("<3I", b, off + 108)
        if e1_type != 2:
            continue
        return off, sz, e1_size
    die("输入镜像里找不到合法 ramdisk_table（需 header v4、含 type=1 / type=2 两个 entry）")


def check_patchlevel(pl):
    """只查格式：YYYY-MM-DD"""
    import re
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", pl):
        die("补丁级必须是 YYYY-MM-DD（10 个字符），例如 %s" % DEFAULT_PL)


def check_seg_note(seg):
    """退回资料段时，用 来源.txt 记的 MD5 核对，防止悄悄用旧段"""
    if not os.path.isfile(SEG_NOTE):
        return
    import re
    try:
        txt = open(SEG_NOTE, encoding="utf-8", errors="ignore").read()
    except OSError:
        return
    # 优先取“recovery 段 MD5”，否则退回文件里第一个 MD5（旧记录只有镜像 MD5）
    m = re.search(r"recovery\s*段\s*MD5\s*[：:]\s*([0-9a-fA-F]{32})", txt) \
        or re.search(r"MD5\s*[：:]\s*([0-9a-fA-F]{32})", txt)
    if not m:
        return
    want = m.group(1).lower()
    if want != md5(seg):
        print("[提示] 资料\\twrp_seg_latest.bin 与 来源.txt 记的 MD5 不一致：记录 %s / 实际 %s\n"
              "       刚换过段就同步更新 来源.txt，否则产物可能不是最新那版。\n" % (want, md5(seg)))
    else:
        print("[段] 资料\\twrp_seg_latest.bin %d B md5 %s（与来源记录一致）\n" % (len(seg), md5(seg)))


# ---- cpio 读写（newc，保留原元数据）----------------------------------------
def cpio_parse(cpio):
    ents, p = [], 0
    while cpio[p:p + 6] in (b"070701", b"070702"):
        hdr = cpio[p:p + 110]
        f = [int(hdr[6 + i * 8:14 + i * 8], 16) for i in range(13)]
        name = cpio[p + 110:p + 110 + f[11] - 1].decode("utf-8", "replace")
        doff = p + 110 + f[11]
        doff += (-doff) % 4
        ents.append({"magic": cpio[p:p + 6], "fields": f, "name": name,
                     "data": cpio[doff:doff + f[6]]})
        p = doff + f[6]
        p += (-p) % 4
        if name == "TRAILER!!!":
            break
    return ents


def cpio_build(ents):
    out = bytearray()
    for e in ents:
        f = list(e["fields"])
        nm = e["name"].encode("utf-8") + b"\0"
        f[6], f[11] = len(e["data"]), len(nm)
        out += e["magic"] + b"".join(b"%08X" % x for x in f) + nm
        out += b"\0" * ((-len(out)) % 4) + e["data"]
        out += b"\0" * ((-len(out)) % 4)
    out += b"\0" * ((-len(out)) % 512)
    return bytes(out)


def cpio_find(ents, name):
    for e in ents:
        if e["name"] == name:
            return e
    return None


def nf_script_sizes(cpio):
    """列出段里已有的 system/bin/nf/nf_*.sh 及长度（只读，不注入任何东西）"""
    ents = cpio_parse(cpio) or []
    return dict((e["name"], len(e["data"])) for e in ents
                if e["name"].startswith(SH_DIR) and e["name"].endswith(".sh"))


def apply_builtin_patches(cpio):
    """四项内置补丁，幂等。返回 (新 cpio, 说明列表, 是否改动, 段内脚本长度对照)"""
    ents = cpio_parse(cpio)
    if not ents or ents[-1]["name"] != "TRAILER!!!":
        die("overlay cpio 解析失败（没读到 TRAILER!!!）")
    done, sh_sizes = [], {}
    changed = [False]

    def add_script(path, data):
        e = cpio_find(ents, path)
        if e is not None:
            sh_sizes[path] = len(e["data"])
            if e["data"] == data:
                done.append("%s 已在段里且与内置版本一致（%d B）" % (path, len(data)))
            else:
                done.append("%s 已在段里（%d B，与内置 %d B 不同，沿用段里的）"
                            % (path, len(e["data"]), len(data)))
            return
        tpl = cpio_find(ents, SH_DIR + "nf_stock.sh") or cpio_find(ents, SH_DIR + "nf_lib.sh")
        if tpl is None:
            die("overlay 的 %s 下没有脚本，无法推断新文件头" % SH_DIR)
        f = list(tpl["fields"])
        f[0] = max(x["fields"][0] for x in ents) + 1     # ino 唯一
        f[1] = 0o100755                                  # 普通文件 0755
        f[2] = f[3] = 0                                   # uid/gid root
        f[4] = 1                                          # nlink
        pos = max(i for i, x in enumerate(ents) if x["name"].startswith(SH_DIR))
        ents.insert(pos + 1, {"magic": b"070701", "fields": f, "name": path, "data": data})
        sh_sizes[path] = len(data)
        changed[0] = True
        done.append("新增 %s（%d B）" % (path, len(data)))

    add_script(CUST_SH_PATH, CUST_SH)
    add_script(SPLASH_SH_PATH, SPLASH_SH)
    if not os.path.isfile(RESCUE_FILE):
        die("缺少 %s（换 ROM 救援脚本），无法注入" % RESCUE_FILE)
    rescue = open(RESCUE_FILE, "rb").read()
    if not rescue.startswith(b"#!/system/bin/sh"):
        die("%s 头行必须是 #!/system/bin/sh" % RESCUE_FILE)
    add_script(RESCUE_SH_PATH, rescue)

    rc = cpio_find(ents, RC_PATH)
    if rc is None:
        die("overlay 里没有 %s" % RC_PATH)
    if RC_MARK in rc["data"]:
        done.append("%s 已有 nf_splash_hold / nf_cust_mount（不改）" % RC_PATH)
    else:
        rc["data"] = rc["data"].rstrip(b"\n") + b"\n" + RC_APPEND
        changed[0] = True
        done.append("%s 追加两个 oneshot 服务 + on boot 启动 + export TZ" % RC_PATH)

    if RC_RESCUE_MARK in rc["data"]:
        done.append("%s 已有 nf_rescue_check（不改）" % RC_PATH)
    else:
        rc["data"] = rc["data"].rstrip(b"\n") + b"\n" + RC_APPEND_RESCUE
        changed[0] = True
        done.append("%s 追加 nf_rescue_check（on boot 看一眼 BCB，不动分区）" % RC_PATH)

    if RC_TZ_MARK in rc["data"]:
        done.append("%s 已有 TWRP 时区设置（不改）" % RC_PATH)
    else:
        rc["data"] = rc["data"].rstrip(b"\n") + b"\n" + RC_APPEND_TZ
        changed[0] = True
        done.append("%s 追加 TWRP 时区 CST-8（on boot 显式设置）" % RC_PATH)

    pd = cpio_find(ents, PROP_PATH)
    if pd is None:
        die("overlay 里没有 %s" % PROP_PATH)
    if TZ_LINE in pd["data"]:
        done.append("%s 已有 %s（不改）" % (PROP_PATH, TZ_LINE.decode()))
    else:
        body = pd["data"] if pd["data"].endswith(b"\n") else pd["data"] + b"\n"
        pd["data"] = body + TZ_LINE + b"\n"
        changed[0] = True
        done.append("%s 追加 %s" % (PROP_PATH, TZ_LINE.decode()))

    so = cpio_find(ents, GUI_SO_PATH)
    old, new = BRAND_OLD.encode("utf-8"), BRAND_NEW.encode("utf-8")
    if so is None:
        done.append("[跳过] overlay 里没有 %s" % GUI_SO_PATH)
    elif old in so["data"]:
        if len(new) > len(old):
            die("新品牌串比原串长（%d > %d），无法就地替换" % (len(new), len(old)))
        so["data"] = so["data"].replace(old, new + b"\x00" * (len(old) - len(new)))
        changed[0] = True
        done.append("品牌串 %r -> %r（%d -> %d B）" % (BRAND_OLD, BRAND_NEW, len(old), len(new)))
    elif new in so["data"]:
        done.append("品牌串已是 %r（不改）" % BRAND_NEW)
    else:
        done.append("[警告] %s 里没找到品牌串，跳过" % GUI_SO_PATH)

    return cpio_build(ents), done, changed[0], sh_sizes


def ensure_rescue_hook(cpio):
    """校验段里有没有 nf_rescue_check 开机钩子、TWRP 时区默认值：缺了就补上（幂等）"""
    ents = cpio_parse(cpio)
    rc = cpio_find(ents, RC_PATH)
    if rc is None:
        return cpio, "[校验] 段里没有 %s，跳过（钩子无处可补）" % RC_PATH, False
    ch = False
    if RC_RESCUE_MARK in rc["data"]:
        note = "[校验] 段里已有 nf_rescue_check（不改）"
    else:
        rc["data"] = rc["data"].rstrip(b"\n") + b"\n" + RC_APPEND_RESCUE
        note = "[校验] 段里缺 nf_rescue_check，已补上（on boot 看一眼 BCB，不动分区）"
        ch = True
    if RC_TZ_MARK in rc["data"]:
        note += "；TWRP 时区已是 CST-8（不改）"
    else:
        rc["data"] = rc["data"].rstrip(b"\n") + b"\n" + RC_APPEND_TZ
        note += "；补上 TWRP 默认时区 CST-8（on boot 显式设置）"
        ch = True
    if not ch:
        return cpio, note, False
    return cpio_build(ents), note, True


def inject_shdir(cpio, shdir):
    """把 shdir 下的 nf_*.sh 覆盖进 ramdisk 的 system/bin/nf/（本地版本优先，不做幂等让位）"""
    ents = cpio_parse(cpio)
    if not ents or ents[-1]["name"] != "TRAILER!!!":
        die("cpio 解析失败（没读到 TRAILER!!!）")
    files = sorted(f for f in os.listdir(shdir)
                   if f.startswith("nf_") and f.endswith(".sh"))
    if not files:
        die("--shdir 里没有 nf_*.sh：%s" % shdir)
    rep, ch = [], False
    for fn in files:
        path = SH_DIR + fn
        data = open(os.path.join(shdir, fn), "rb").read()
        e = cpio_find(ents, path)
        if e is None:
            tpl = cpio_find(ents, SH_DIR + "nf_lib.sh") or cpio_find(ents, SH_DIR + "nf_stock.sh")
            if tpl is None:
                die("段里没有 %s 下任何脚本，无法推断新文件头" % SH_DIR)
            f = list(tpl["fields"])
            f[0] = max(x["fields"][0] for x in ents) + 1
            f[1] = 0o100755
            f[2] = f[3] = 0
            f[4] = 1
            pos = max(i for i, x in enumerate(ents) if x["name"].startswith(SH_DIR))
            ents.insert(pos + 1, {"magic": b"070701", "fields": f, "name": path, "data": data})
            ch = True
            rep.append("新增 %s（%d B）" % (path, len(data)))
        else:
            if e["data"] == data:
                rep.append("%s 一致（%d B，跳过）" % (path, len(data)))
                continue
            rep.append("覆盖 %s（%d B -> %d B，md5 %s）"
                       % (path, len(e["data"]), len(data), md5(data)))
            e["data"] = data
            f = list(e["fields"])
            f[1], f[2], f[3], f[4] = 0o100755, 0, 0, 1
            e["fields"] = f
            ch = True
    return cpio_build(ents), rep, ch


def _read_tb373fu_asset(path, expected_md5, label):
    if not os.path.isfile(path):
        die("缺少 TB373FU 适配文件：%s（资料\\TB373FU 不完整）" % path)
    data = open(path, "rb").read()
    got = md5(data)
    if expected_md5 and got != expected_md5:
        print("[提示] %s 的 md5 与随包原厂值不同（%s，将使用你提供的版本）" % (label, got))
    return data


def apply_tb373fu_patches(cpio):
    """给 TWRP recovery 段加入/替换 TB373FU 的触摸驱动、原厂固件和加载钩子。

    只使用随包的 `资料\\TB373FU` 文件。重复运行幂等：没有差异就返回原 cpio。
    """
    ents = cpio_parse(cpio)
    if not ents or ents[-1]["name"] != "TRAILER!!!":
        die("TB373FU 适配前 cpio 解析失败（没读到 TRAILER!!!）")
    report = []
    changed = False

    mod = _read_tb373fu_asset(TB373FU_MODULE_FILE, TB373FU_MODULE_MD5, "nt36532.ko")
    if not mod.startswith(b"\x7fELF") or b"name=nt36532" not in mod:
        die("资料\\TB373FU\\nt36532.ko 不像本机的 Novatek nt36532 驱动，已停止。")

    # 1) 原厂 4 份触摸固件（同名替换；ramdisk 里原本的 TB375FC 固件不能用）。
    for name, expected in TB373FU_FIRMWARE.items():
        data = _read_tb373fu_asset(os.path.join(TB373FU_FIRMWARE_DIR, name), expected, name)
        if len(data) != 245760:
            die("TB373FU 固件 %s 大小异常（%d B，应为 245760 B）" % (name, len(data)))
        e = cpio_find(ents, "vendor/firmware/" + name)
        if e is None:
            die("当前 TWRP recovery 段里没有 vendor/firmware/%s，不能适配 TB373FU。" % name)
        if e["data"] != data:
            report.append("替换原厂固件 vendor/firmware/%s（md5 %s）" % (name, md5(data)))
            e["data"] = data
            changed = True
        else:
            report.append("固件已是 TB373FU 原厂版本：%s" % name)

    # 2) 把本机的 nt36532.ko 放进 recovery ramdisk；父目录按原 cpio 目录项模板创建。
    dirs = [
        ("lib", 0o040755),
        ("lib/modules", 0o040755),
    ]
    dirmodel = cpio_find(ents, "vendor/firmware")
    filemodel = cpio_find(ents, "vendor/firmware/novatek_ts_fw_boe.bin")
    if dirmodel is None or filemodel is None:
        die("当前 TWRP recovery 段缺少 vendor/firmware 模板目录，无法安全加入驱动。")
    trailer_pos = next(i for i, e in enumerate(ents) if e["name"] == "TRAILER!!!")
    next_ino = max(e["fields"][0] for e in ents) + 1
    for path, mode in dirs:
        if cpio_find(ents, path) is None:
            f = list(dirmodel["fields"])
            f[0] = next_ino
            f[1] = mode
            f[2] = f[3] = 0
            f[4] = 2
            f[7] = f[8] = f[9] = f[10] = f[11] = 0
            ents.insert(trailer_pos, {"magic": b"070701", "fields": f, "name": path, "data": b""})
            trailer_pos += 1
            next_ino += 1
            changed = True
            report.append("新建目录 %s" % path)
    e = cpio_find(ents, TB373FU_MODULE_PATH)
    if e is None:
        f = list(filemodel["fields"])
        f[0] = next_ino
        f[1] = 0o100644
        f[2] = f[3] = 0
        f[4] = 1
        ents.insert(trailer_pos, {"magic": b"070701", "fields": f, "name": TB373FU_MODULE_PATH, "data": mod})
        changed = True
        report.append("加入原厂触摸驱动 %s（%d B，md5 %s）" % (TB373FU_MODULE_PATH, len(mod), md5(mod)))
    elif e["data"] != mod:
        e["data"] = mod
        e["fields"][1] = 0o100644
        changed = True
        report.append("替换触摸驱动 %s（%d B，md5 %s）" % (TB373FU_MODULE_PATH, len(mod), md5(mod)))
    else:
        report.append("触摸驱动已是原厂 nt36532.ko")

    # 3) 在等待触摸设备前 insmod；否则 TB373FU 的 recovery 模块清单里没有它。
    wait = cpio_find(ents, TB373FU_WAIT_PATH)
    if wait is None:
        die("当前 TWRP recovery 段里没有 %s，不是本适配所支持的段。" % TB373FU_WAIT_PATH)
    sc = wait["data"]
    if TB373FU_LOAD_MARK not in sc:
        if TB373FU_LOAD_ANCHOR not in sc:
            die("%s 的内容与适配版不同，找不到插入 insmod 的位置，已停止。" % TB373FU_WAIT_PATH)
        sc = sc.replace(TB373FU_LOAD_ANCHOR, TB373FU_LOAD_INJECT, 1)
        changed = True
        report.append("修改 %s：启动 TWRP 前 insmod nt36532.ko" % TB373FU_WAIT_PATH)
    else:
        report.append("驱动加载钩子已在段里")
    if TB373FU_DIAG_MARK not in sc and TB373FU_DIAG_ANCHOR in sc:
        sc = sc.replace(TB373FU_DIAG_ANCHOR, TB373FU_DIAG_ANCHOR + TB373FU_DIAG_APPEND, 1)
        changed = True
        report.append("补充触摸驱动加载日志（/tmp/tb373fu_tee.log）")
    if sc != wait["data"]:
        wait["data"] = sc
        wait["fields"][1] = 0o100755

    return (cpio_build(ents) if changed else cpio), report, changed


def tb373fu_selfcheck(cpio):
    """验证最终 cpio 里确实包含 TB373FU 所需的驱动、固件和加载逻辑。"""
    try:
        es = {e["name"]: e["data"] for e in cpio_parse(cpio)}
        mod = open(TB373FU_MODULE_FILE, "rb").read()
        sc = es.get(TB373FU_WAIT_PATH, b"")
        return [
            ("TB373FU 原厂 nt36532.ko 已加入", es.get(TB373FU_MODULE_PATH) == mod),
            ("TB373FU TWRP 启动前加载 nt36532", TB373FU_LOAD_MARK in sc),
            ("TB373FU 触摸驱动加载日志", TB373FU_DIAG_MARK in sc),
            ("TB373FU 四份原厂触摸固件",
             all(es.get("vendor/firmware/" + n) == open(os.path.join(TB373FU_FIRMWARE_DIR, n), "rb").read()
                 for n in TB373FU_FIRMWARE)),
        ]
    except Exception as e:
        print("[警告] TB373FU 自校验异常：%s" % e)
        return [("TB373FU 触摸适配自校验", False)]


def _lz4_legacy_decompress(blob):
    """解开 Android vendor_boot platform 的传统 LZ4 块格式，用于只读机型检查。"""
    try:
        import lz4.block
    except ImportError:
        die("需要 lz4 模块：使用包内的 工具\\python\\python.exe。")
    out = bytearray()
    pos = 4
    while pos + 4 <= len(blob):
        n = struct.unpack_from("<I", blob, pos)[0]
        pos += 4
        if n == 0:
            break
        out += lz4.block.decompress(blob[pos:pos + n], uncompressed_size=8 * 1024 * 1024)
        pos += n
    if pos != len(blob):
        raise ValueError("LZ4 块长度与输入不符")
    return bytes(out)


def detect_model(plat, force=None):
    """决定本次按哪个型号生成：'TB373FU'（注入触摸驱动/固件）或 'TB375FC'（不注入）。

    ！实测结论：TB375FC 与 TB373FU 的 vendor_boot platform 是同一份，机型行全是
    ro.product.system.device=TB373FU（TB373FU_ROW_OPEN / ZUI 17.5.1），dtb 里也没有
    型号字符串 —— 所以「靠 base 自动认机型」在原理上不成立。auto 一律按 TB375FC
    （= 历史行为，绝不注入），要 TB373FU 版必须显式 --model TB373FU。
    """
    if force in ("TB373FU", "TB375FC"):
        print("[机型]   命令行指定：%s" % force)
        if force == "TB373FU":
            print("         将注入 TB373FU 的 nt36532.ko + 4 份原厂触摸固件（仅供 TB373FU 机器刷）")
        return force
    if not plat:
        print("[机型]   没有 platform，按 TB375FC 生成")
        return "TB375FC"
    if plat[:4] != b"\x02\x21\x4c\x18":
        print("[机型]   platform 头 %s 不是传统 LZ4，按 TB375FC 生成" % plat[:4].hex())
        return "TB375FC"
    try:
        raw = _lz4_legacy_decompress(plat)
    except Exception as e:
        print("[机型]   platform 解压失败（%s），按 TB375FC 生成" % e)
        return "TB375FC"
    p = raw.find(MODEL_MARK)
    if p < 0:
        print("[机型]   platform 里没有 %s，按 TB375FC 生成" % MODEL_MARK.decode())
        return "TB375FC"
    val = raw[p + len(MODEL_MARK):p + len(MODEL_MARK) + 24].split(b"\x00")[0].decode("utf-8", "replace")
    val = val.split("=")[0].strip().split("\n")[0].strip()
    if b"ro.product.system.device=tb375fc" in raw.lower() or val.upper().startswith("TB375FC"):
        print("[机型]   %s=%s -> 按 TB375FC 生成" % (MODEL_MARK.decode(), val))
        return "TB375FC"
    print("[机型]   %s=%s（TB373FU/TB375FC 共用同一 platform，无法区分）" % (MODEL_MARK.decode(), val))
    print("         按 TB375FC 生成（不注入触摸补丁）；要 TB373FU 版请加 --model TB373FU")
    return "TB375FC"


def load_overlay(patchlevel, base_seg, shdir=None, seg_path=None, force_seg=False, model=None):
    """返回 (recovery 段字节, 说明, 解出来的 cpio, 段内 nf_*.sh 长度表)。

    seg_path 给定时：force_seg=True 或 base 段解不开，就用这个段（"最新编译 TWRP 段"），
    不再优先用 base 自带的 recovery 段。
    本地只做一件事：把两行 patchlevel 写成 --patchlevel（两行都写）。
    nf 脚本 / init 服务 / 时区 / 品牌串一律以编译版段为准，本地一点不动。
    一处都没改就原样沿用来源段，不重压缩。
    """
    src, cpio = "base 自带段", None
    forced = None
    if seg_path:
        if not os.path.isfile(seg_path):
            die("找不到指定的 TWRP 段：%s" % seg_path)
        forced = open(seg_path, "rb").read()
        if decomp(forced, quiet=True) is None:
            die("%s 不是“4 字节零 + zstd”段（应为随包预置的 资料\\twrp_seg_latest.bin）" % seg_path)
        print("[段] %s  %d B  md5 %s" % (os.path.basename(seg_path), len(forced), md5(forced)))
    if not force_seg and base_seg:
        cpio = decomp(base_seg, quiet=True)
    if cpio is None and forced is not None:
        src = "最新编译 TWRP 段（%s）" % os.path.basename(seg_path)
        base_seg = forced
        cpio = decomp(base_seg, quiet=True)
    if cpio is None:
        src = "资料\\twrp_seg_latest.bin"
        if not os.path.isfile(SEG_FILE):
            die("base 的 recovery 段解不开，且缺少 资料\\twrp_seg_latest.bin")
        base_seg = open(SEG_FILE, "rb").read()
        check_seg_note(base_seg)
        cpio = decomp(base_seg, quiet=True)
        if cpio is None:
            die("资料\\twrp_seg_latest.bin 也解不开（不是“4 字节零 + zstd 帧”）")
    raw_len, pl_changed = len(cpio), False

    # 1) 两行补丁级：等长替换，长度不变
    for key in PROPS:
        new = key + patchlevel.encode()
        old_val, cnt, p = b"", 0, cpio.find(key)
        while p >= 0:
            if cnt == 0:
                old_val = cpio[p + len(key):p + len(key) + 10]
            cpio = cpio[:p] + new + cpio[p + len(new):]
            cnt += 1
            p = cpio.find(key, p + len(new))
        if cnt == 0:
            print("[警告] overlay 里没有 %s 这一行（跳过）" % key.decode())
        elif old_val == patchlevel.encode():
            print("[补丁级] %s%s（已是，保持一致）" % (key.decode(), patchlevel))
        else:
            print("[补丁级] %s%s -> %s" % (key.decode(), old_val.decode(), patchlevel))
            pl_changed = True
    if len(cpio) != raw_len:
        die("等长替换后 cpio 长度异常（%d -> %d）" % (raw_len, len(cpio)))

    # 2) 校验 rescue 钩子：段里没有 nf_rescue_check 就补上（幂等）
    cpio, rc_note, rc_changed = ensure_rescue_hook(cpio)
    print(rc_note)

    # 3) 其余本地补丁一律不做（nf 脚本 / init 服务 / 时区 / 品牌串都以编译版段为准）
    sh_sizes = nf_script_sizes(cpio)
    changed = rc_changed

    if shdir:
        cpio, rep, ch2 = inject_shdir(cpio, shdir)
        for r in rep:
            print("[脚本] " + r)
        changed = changed or ch2
        sh_sizes = nf_script_sizes(cpio)

    # 2.5) 只有 TB373FU 的 base 才注入它的触摸驱动与四份原厂固件（幂等）
    if model == "TB373FU":
        cpio, tb_rep, tb_changed = apply_tb373fu_patches(cpio)
        for r in tb_rep:
            print("[TB373FU] " + r)
        changed = changed or tb_changed
        sh_sizes = nf_script_sizes(cpio)

    # 3) 一处都没改：原样沿用，不重压缩
    if not pl_changed and not changed:
        return base_seg, "%s（无改动，原样沿用，不重压缩）" % src, cpio, sh_sizes

    import zstandard as zstd
    tw = b"\x00\x00\x00\x00" + zstd.ZstdCompressor(
        level=19, write_checksum=False, write_content_size=True).compress(cpio)
    return tw, "%s + 补丁级 %s（cpio %d -> %d B，重压缩）" % (
        src, patchlevel, raw_len, len(cpio)), cpio, sh_sizes


def decomp(seg, quiet=False):
    """段 = 4 字节零 + zstd 帧；解不开返回 None"""
    try:
        import zstandard as zstd
    except ImportError:
        if not quiet:
            die("需要 zstandard 模块：pip install zstandard")
        return None
    if len(seg) < 8 or seg[:4] != b"\x00\x00\x00\x00":
        return None
    try:
        return zstd.ZstdDecompressor().decompress(seg[4:])
    except Exception:
        return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True, help="输入 vendor_boot.img（官方包，或任意已带补丁的产物）")
    ap.add_argument("--patchlevel", default=DEFAULT_PL,
                    help="补丁级，默认固定 %s；一般不用传（两行一起改）" % DEFAULT_PL)
    ap.add_argument("--outdir", default=HERE, help="输出目录（默认本文件夹）")
    ap.add_argument("--shdir", default=None,
                    help="用这个目录下的 nf_*.sh 覆盖 ramdisk 里的 /system/bin/nf/（本地为准，默认不用）")
    ap.add_argument("--builtin", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--seg", default=None,
                    help="指定 TWRP recovery 段（资料\\twrp_seg_latest.bin，随包预置，无需再解包）")
    ap.add_argument("--force-seg", action="store_true",
                    help="无视 base 自带的 recovery 段，强制用 --seg 指定的最新编译段")
    ap.add_argument("--brief", action="store_true", help="只输出摘要（入口 bat 用）")
    ap.add_argument("--model", choices=["auto", "TB373FU", "TB375FC"], default="auto",
                    help="生成哪个型号：auto=按 TB375FC（不注入触摸补丁，与历史行为一致）；"
                         "TB373FU=注入 TB373FU 的 nt36532.ko + 4 份原厂触摸固件（只能给 TB373FU 刷）")
    a = ap.parse_args()
    global _BRIEF
    _BRIEF = bool(a.brief)
    a.patchlevel = a.patchlevel.strip()
    check_patchlevel(a.patchlevel)

    if not os.path.isfile(a.base):
        die("找不到输入镜像：%s" % a.base)
    base = open(a.base, "rb").read()
    hdr_ver, page = struct.unpack_from("<2I", base, 0x08)
    if hdr_ver != 4 or page != PAGE:
        die("只支持 vendor_boot header v4 / page 4096（这份是 v%d / %d）" % (hdr_ver, page))

    T, P, S = find_table(base)
    dtbsz = struct.unpack_from("<I", base, 0x834)[0]
    plat = base[PAGE:PAGE + P]
    dtb_off = PAGE + P + S
    dtb_off += (-dtb_off) % PAGE
    dtb = base[dtb_off:dtb_off + dtbsz]
    cmd0 = base[0x1C:0x1C + 2048].split(b"\x00")[0]

    print("输入 base : %s" % a.base)
    print("            %d B  md5 %s" % (len(base), md5(base)))
    print("            header v%d  page %d  platform %d B (md5 %s)  dtb %d B (md5 %s)"
          % (hdr_ver, page, P, md5(plat), dtbsz, md5(dtb)))
    print("            cmdline: %r" % cmd0)

    # 认机型：默认 TB375FC（不注入）；只有显式 --model TB373FU 才注入它的触摸资产
    model = detect_model(plat, None if a.model == "auto" else a.model)

    seg, note, cpio, sh_sizes = load_overlay(a.patchlevel, base[PAGE + P:PAGE + P + S], a.shdir,
                                             a.seg, a.force_seg, model)
    print("overlay   : %d B  md5 %s  (%s)" % (len(seg), md5(seg), note))
    if "无改动" in note:
        print("            段直接沿用最新编译段，本地没有改动任何内容")

    # 换 ROM 救援相关：段里有没有 fsck.f2fs、救援脚本是不是本地这版
    has_fsck = b"system/bin/fsck.f2fs" in cpio
    has_twopass = "第 1 遍 fsck 修复了问题".encode("utf-8") in cpio
    has_bootcheck = b"nf_rescue.sh bootcheck" in cpio
    has_stock_new = b"stock_skip_lk" in cpio
    has_twrp_new = (b"pick_ramdisk" in cpio) and (b"NF_MIN_SEG" in cpio)
    has_u32 = b"nf_u32()" in cpio
    print("[救援] fsck.f2fs 在段里        : %s" % has_fsck)
    print("[救援] nf_rescue.sh 两遍 fsck  : %s" % has_twopass)
    print("[救援] rc 里 bootcheck 钩子    : %s" % has_bootcheck)
    print("[线刷] nf_stock.sh 默认写 lk   : %s" % has_stock_new)
    print("[装TWRP] nf_twrp 2 MiB 判源   : %s" % has_twrp_new)
    print("[公共] nf_lib 定义 nf_u32()   : %s" % has_u32)

    newcmd = cmd0 if SELINUX in cmd0 else cmd0 + SELINUX
    if len(newcmd) > 2048:
        die("cmdline 超过 2048 B")

    hdr = bytearray(base[:PAGE])
    struct.pack_into("<I", hdr, 0x18, P + len(seg))
    hdr[0x1C:0x1C + 2048] = newcmd + b"\0" * (2048 - len(newcmd))
    body = bytearray(hdr) + plat + seg
    body += b"\0" * ((-len(body)) % PAGE)
    ndtb = len(body)
    body += dtb
    body += b"\0" * ((-len(body)) % PAGE)
    ntbl = len(body)
    e0 = bytearray(base[T:T + 108])
    struct.pack_into("<I", e0, 0, P)                    # entry0 offset = 0
    struct.pack_into("<I", e0, 4, 0)                    # entry0 ramdisk_size = 0
    e1 = bytearray(base[T + 108:T + 216])
    struct.pack_into("<2I", e1, 0, len(seg), P)         # entry1 size / offset
    body += bytes(e0) + bytes(e1)
    if len(body) > LIMIT:
        die("组装后 %d B 超过 64 MiB 分区上限，overlay 太大" % len(body))
    body += b"\0" * (LIMIT - len(body))
    assert len(body) == LIMIT

    ts = datetime.now().strftime("%Y%m%d-%H%M%S")
    os.makedirs(a.outdir, exist_ok=True)
    # TB373FU 产物带机型后缀，避免和 TB375FC 的刷错槽
    name_model = "-TB373FU" if model == "TB373FU" else ""
    out = os.path.join(a.outdir, "vendor_boot_TWRP%s-%s.img" % (name_model, ts))
    k = 2
    while os.path.exists(out):
        out = os.path.join(a.outdir, "vendor_boot_TWRP%s-%s_%d.img" % (name_model, ts, k))
        k += 1
    open(out, "wb").write(body)
    outmd5 = md5(body)

    # ---- 自校验（直接查内存里的成品，不回读文件）----
    ok = [
        ("platform 与官方相同", body[PAGE:PAGE + P] == plat),
        ("dtb 与官方相同", body[ndtb:ndtb + dtbsz] == dtb),
        ("cmdline 含 permissive", SELINUX in body[0x1C:0x1C + 2048]),
        ("vendor_ramdisk_size 正确", struct.unpack_from("<I", body, 0x18)[0] == P + len(seg)),
        ("entry0 = platform type1", struct.unpack_from("<3I", body, ntbl)[2] == 1),
        ("entry1 = recovery type2", struct.unpack_from("<3I", body, ntbl + 108)[2] == 2),
        ("文件大小 64 MiB", len(body) == LIMIT),
    ]
    for key in PROPS:
        ok.append((key.decode().rstrip("=") + "=" + a.patchlevel,
                   key + a.patchlevel.encode() in cpio))
    ok.append(("recovery 段可解析（cpio %d B）" % len(cpio), len(cpio) > 0))
    ok.append(("救援脚本=本地两遍 fsck 版", has_twopass))
    ok.append(("救援 rc 钩子 bootcheck", has_bootcheck))
    ok.append(("段内有 fsck.f2fs（复验依赖）", has_fsck))
    ok.append(("nf_stock.sh=默认写 lk 版", has_stock_new))
    ok.append(("nf_twrp.sh=2 MiB 判源版", has_twrp_new))
    ok.append(("nf_lib 定义 nf_u32()（装TWRP 依赖）", has_u32))
    # —— 编译后本地追加的补丁，必须逐项确认真的在段里，缺一项就不许出包 ——
    ok.append(("rc 启动 nf_cust_mount（挂 lenovocust）", b"start nf_cust_mount" in cpio))
    ok.append(("rc 启动 nf_splash_hold（冻结 splash）", b"start nf_splash_hold" in cpio))
    ok.append(("rc 导出 TZ", b"export TZ" in cpio or b"\nexport TZ" in cpio))
    ok.append(("rc 设置 TWRP 时区 CST-8", b"twrp set tw_time_zone CST-8" in cpio))
    ok.append(("prop 默认时区 Asia/Shanghai",
               b"persist.sys.timezone=Asia/Shanghai" in cpio))
    ok.append(("品牌串已换新（无 倚窗听雨潜）",
               BRAND_NEW.encode("utf-8") in cpio and BRAND_OLD.encode("utf-8") not in cpio))
    if model == "TB373FU":
        ok.extend(tb373fu_selfcheck(cpio))

    print("\n机型      : %s%s" % (model, "" if model != "TB373FU" else "（已注入 nt36532.ko + 4 份原厂触摸固件）"))
    print("输出      : %s" % out)
    print("            %d B  md5 %s" % (len(body), outmd5))
    print("\n[自校验]")
    for k, v in ok:
        print("  %-26s %s" % (k, v))
    print("\n[本地改动] 两行补丁级 + 本地救援脚本覆盖（其余仍用编译版段）")
    print("  换 ROM 救援         %s" % ("资料\\nf_rescue.sh（本地两遍 fsck 版）" if has_twopass
                                          else "[警告] 段里还是旧版救援脚本"))
    print("  nf 脚本            %d 个 / %d B" % (len(sh_sizes), sum(sh_sizes.values())))
    print("  init 启动 cust     %s" % (b"start nf_cust_mount" in cpio))
    print("  init 启动 splash   %s" % (b"start nf_splash_hold" in cpio))
    print("  TWRP 时区 CST-8    %s" % (b"twrp set tw_time_zone CST-8" in cpio))
    print("  时区 Asia/Shanghai %s" % (b"persist.sys.timezone=Asia/Shanghai" in cpio))
    print("  品牌串已缩短       %s" % (BRAND_NEW.encode("utf-8") in cpio
                                      and BRAND_OLD.encode("utf-8") not in cpio))
    if not all(v for _, v in ok):
        print("\n[警告] 有校验项失败，不要拿去刷机！")
        if _BRIEF:
            _flush()
        sys.exit(2)

    log = os.path.join(a.outdir, "生成记录-%s.txt" % ts)
    with open(log, "w", encoding="utf-8") as f:
        f.write("生成时间 %s\n" % datetime.now().strftime("%Y-%m-%d %H:%M:%S"))
        f.write("机型 %s（--model %s）\n" % (model, a.model))
        f.write("输入 base %s\n  大小 %d B md5 %s\n" % (a.base, len(base), md5(base)))
        f.write("  header v%d page %d platform %d B md5 %s dtb %d B md5 %s\n"
                % (hdr_ver, page, P, md5(plat), dtbsz, md5(dtb)))
        f.write("  cmdline %r\n" % cmd0)
        f.write("overlay %d B md5 %s  (%s)\n" % (len(seg), md5(seg), note))
        f.write("  段内脚本 %s\n" % ", ".join("%s=%d B" % (n, s) for n, s in sorted(sh_sizes.items())))
        f.write("输出 %s\n  大小 %d B md5 %s\n" % (os.path.basename(out), len(body), outmd5))
        f.write("校验 " + ", ".join("%s=%s" % (k, v) for k, v in ok) + "\n")
        f.write("\n刷写： fastboot flash vendor_boot_a \"%s\"\n" % os.path.basename(out))
        f.write("回退： 刷回输入的那份 base（本脚本不改动它）\n")
    print("生成记录  : %s" % log)

    # 把本次“打完本地补丁的 recovery 段”单独落到 资料\twrp_seg_<时间>.bin：
    # lenovocust 里的 /TWRP-1/tools/overlay_seg_229912.bin 就该用这一份（旧段会让
    # “安装 TWRP”把旧脚本写回 vendor_boot）。
    # 注意不要覆盖 资料\twrp_seg_latest.bin：那是随包预置的“CI 编译段”，来源.txt 有 MD5 记录。
    # 段若与 资料\twrp_seg_latest.bin 完全一致（本地没打任何补丁），就不再复制一份副本：
    # lenovocust 直接用 twrp_seg_latest.bin，省掉每次 30 MB 的重复落盘。
    latest = os.path.join(a.outdir, "资料", "twrp_seg_latest.bin")
    same = False
    try:
        if os.path.exists(latest) and os.path.getsize(latest) == len(seg):
            with open(latest, "rb") as f:
                same = hashlib.md5(f.read()).hexdigest() == md5(seg)
    except Exception:
        same = False
    if same:
        print("补丁段    : 与 资料\\twrp_seg_latest.bin 完全一致，不另存副本")
        print("           （lenovocust 的 overlay 直接取 资料\\twrp_seg_latest.bin）")
    else:
        segout = os.path.join(a.outdir, "资料", "twrp_seg_%s.bin" % ts)
        try:
            os.makedirs(os.path.dirname(segout), exist_ok=True)
            with open(segout, "wb") as f:
                f.write(seg)
            print("补丁段    : %s  %d B  md5 %s" % (segout, len(seg), md5(seg)))
            print("           （这一份就是 lenovocust 该用的 overlay；资料\\twrp_seg_latest.bin 未动）")
        except Exception as e:
            print("[警告] 段文件写出失败：%s" % e)

    print("\n完成。刷写： fastboot flash vendor_boot_a \"%s\"" % os.path.basename(out))

    if _BRIEF:
        nloc = 0
        if a.shdir and os.path.isdir(a.shdir):
            nloc = len([f for f in os.listdir(a.shdir)
                        if f.startswith("nf_") and f.endswith(".sh")])
        okn = sum(1 for _, v in ok if v)
        _BPRINT("[机型]      %s" % model)
        _BPRINT("[段]        %d B  md5 %s  （资料\\twrp_seg_latest.bin）" % (len(seg), md5(seg)))
        _BPRINT("[脚本]      本地 %d 个 nf_*.sh 已覆盖进段内" % nloc)
        _BPRINT("[自校验]    %d/%d 项通过" % (okn, len(ok)))
        _BPRINT("[输出]      %s  %d B  md5 %s" % (os.path.basename(out), len(body), outmd5))
        _BPRINT("[记录]      生成记录-%s.txt" % ts)


if __name__ == "__main__":
    main()
