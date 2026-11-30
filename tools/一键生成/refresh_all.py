#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
refresh_all.py —— C1 产物下来后的“换血”入口（一键生成专用）

为什么要有它
------------
以前踩过的坑：下载了新编译产物，但目录里还躺着上一版的 zip / 解压目录 /
抽出来的段 / 旧 vendor_boot*.img，打包时一不小心就用到了旧的，
表现就是“平板刷完界面还是上一代”“安装 TWRP 报读不懂 header”。
本脚本把“换材料”做成一个原子动作：

    1. 找到最新的 vendor_boot_tb375fc_<时间>-<sha>.zip（或 --zip 指定）
    2. 删掉上一轮的解压目录（_ci* / _newci*）和根目录里散落的
       vendor_boot_tb375fc_*.img、旧 zip
    3. 只从这个最新 zip 里解出 vendor_boot*.img + build_info
    4. 用 refresh_twrp_seg.parse() 抽 recovery 段 → 资源\\twrp_seg_latest.bin
    5. 段体检：>= 2 MiB、4 字节零 + zstd 能解、cpio 里有 nf_lib.sh 且定义了 nf_u32()
    6. 把 _src\\nf_lib.sh 同步到 资源\\nf_lib.sh（永远用本地最新公共库）
    7. 只保留最近 N 个 vendor_boot_TWRP-*.img（默认 5），更早的连带生成记录删掉

跑完之后再执行 一键生成TWRP.bat，材料一定是这一版，不会再串味。

用法
----
    python refresh_all.py                 # 自动找最新 zip，清旧材料，抽段
    python refresh_all.py --zip X.zip      # 指定 zip
    python refresh_all.py --keep 3         # 只留最近 3 个已生成镜像
    python refresh_all.py --no-clean       # 只抽段，不删任何旧东西（保守模式）
"""
import argparse
import glob
import os
import re
import shutil
import struct
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SEG = os.path.join(HERE, "资源", "twrp_seg_latest.bin")
OVERLAY = os.path.join(HERE, "资源", "overlay_seg.bin")
NOTE = os.path.join(HERE, "资源", "twrp_seg_latest.来源.txt")
LIB_SRC = os.path.join(HERE, "_src", "nf_lib.sh")
LIB_DST = os.path.join(HERE, "资源", "nf_lib.sh")
CI_DIR = os.path.join(HERE, "_ci_current")
ZIP_RE = re.compile(r"vendor_boot_tb375fc_\d{8}-\d{6}_[0-9a-fA-F]{7}\.zip$")
IMG_RE = re.compile(r"vendor_boot_tb375fc_\d{8}-\d{6}_[0-9a-fA-F]{7}\.img$")
GEN_RE = re.compile(r"vendor_boot_TWRP-\d{8}-\d{6}(_\d+)?\.img$")
MIN_SEG = 2 * 1024 * 1024


def say(msg=""):
    print(msg)


def die(msg):
    print("[错误] " + msg)
    sys.exit(1)


def human(n):
    for u in ("B", "KB", "MB", "GB"):
        if n < 1024 or u == "GB":
            return "%.1f%s" % (n, u)
        n /= 1024.0


def newest_zip(explicit=None):
    if explicit:
        if not os.path.isfile(explicit):
            die("指定的 zip 不存在：%s" % explicit)
        return os.path.abspath(explicit)
    cands = [os.path.abspath(p) for p in glob.glob(os.path.join(HERE, "*.zip"))
             if ZIP_RE.search(os.path.basename(p))]
    if not cands:
        die("本目录没有 vendor_boot_tb375fc_<时间>-<sha>.zip，先下载 C1 产物")
    return max(cands, key=os.path.getmtime)


def wipe_old(zip_path):
    """删掉上一轮的解压目录、散落的 CI 镜像、以及不是本次要用的 zip"""
    gone = []

    def rm(p):
        try:
            if os.path.isdir(p):
                shutil.rmtree(p, ignore_errors=True)
            else:
                os.remove(p)
            gone.append(os.path.relpath(p, HERE))
        except Exception as e:
            say("  [跳过] %s（%s）" % (os.path.relpath(p, HERE), e))

    for d in glob.glob(os.path.join(HERE, "_ci*")) + glob.glob(os.path.join(HERE, "_newci*")):
        if os.path.abspath(d) != CI_DIR:
            rm(d)
    for f in glob.glob(os.path.join(HERE, "vendor_boot_tb375fc_*.img")):
        if not IMG_RE.search(os.path.basename(f)):
            continue
        rm(f)
    for f in glob.glob(os.path.join(HERE, "*.zip")):
        if ZIP_RE.search(os.path.basename(f)) and os.path.abspath(f) != zip_path:
            rm(f)
    if gone:
        say("清理旧材料 %d 项：" % len(gone))
        for g in gone:
            say("   - " + g)
    else:
        say("清理旧材料：没有可清理的（目录本来就干净）")


def extract(zip_path):
    import zipfile
    if os.path.isdir(CI_DIR):
        shutil.rmtree(CI_DIR, ignore_errors=True)
    os.makedirs(CI_DIR)
    img = None
    with zipfile.ZipFile(zip_path) as z:
        keep = []
        for n in z.namelist():
            bn = os.path.basename(n)
            if IMG_RE.search(bn) or bn.endswith(".build_info.txt"):
                keep.append(n)
        if not keep:
            die("zip 里没有 vendor_boot_tb375fc_*.img")
        for n in keep:
            z.extract(n, CI_DIR)
            if IMG_RE.search(os.path.basename(n)):
                img = os.path.join(CI_DIR, n)
    say("解压：" + os.path.basename(zip_path))
    for f in sorted(os.listdir(CI_DIR)):
        say("   + %s  %s" % (f, human(os.path.getsize(os.path.join(CI_DIR, f)))))
    return img


def pull_segment(img):
    sys.path.insert(0, HERE)
    import refresh_twrp_seg as R
    try:
        r = R.parse(img)
    except Exception as e:
        die("抽段失败（%s）" % e)
    seg = r["seg"]
    os.makedirs(os.path.dirname(SEG), exist_ok=True)
    old = None
    if os.path.isfile(SEG):
        import hashlib
        old = hashlib.md5(open(SEG, "rb").read()).hexdigest()
    open(SEG, "wb").write(seg)
    # 同步一份镜像给 资源\overlay_seg.bin：老流程在 base 段解不开时会退回它，
    # 如果它还是上代段，就会打出“界面是上代、没换 ROM 救援”的镜像。
    open(OVERLAY, "wb").write(seg)
    say("同步 overlay：资源\\overlay_seg.bin = 最新段（%s）" % human(len(seg)))
    st = time.localtime(os.path.getmtime(img))
    open(NOTE, "w", encoding="utf-8").write(
        "来源镜像：%s\n镜像时间：%s\n镜像大小：%d B\n镜像 MD5：%s\n"
        "recovery 段：%d B\nrecovery 段 MD5：%s\n抽出时间：%s\n\n"
        "说明：本文件由 refresh_all.py 自动生成。每次下载新的 C1 产物都跑一次它，\n"
        "      旧 zip / 旧解压目录 / 旧段会被先删掉再重做，避免打包用上代材料。\n"
        % (os.path.abspath(img), time.strftime("%Y-%m-%d %H:%M:%S", st), r["size"], r["md5"],
           r["seg_size"], r["seg_md5"], time.strftime("%Y-%m-%d %H:%M:%S")))
    say("抽段：%s B  md5 %s" % (r["seg_size"], r["seg_md5"]))
    if old and old != r["seg_md5"]:
        say("      （与上一版段不同：%s → %s，说明这次确实换了新编译）" % (old, r["seg_md5"]))
    elif old:
        say("      （与上一版段相同：这次 C1 产物只是重编，ramdisk 没变）")
    return r


def check_segment(r):
    seg = r["seg"]
    errs = []
    if len(seg) < MIN_SEG:
        errs.append("段只有 %s，小于 2 MiB——不是 TWRP ramdisk" % human(len(seg)))
    if seg[:4] != b"\x00\x00\x00\x00":
        errs.append("段开头不是 4 字节零（不是 zstd 格式）")
    cpio = None
    try:
        import zstandard as zstd
        cpio = zstd.ZstdDecompressor().decompress(seg[4:])
        say("段体检：cpio %s（解压正常）" % human(len(cpio)))
    except ImportError:
        say("段体检：没装 zstandard，跳过解压校验")
    except Exception as e:
        errs.append("段解不开：%s" % e)

    if cpio is not None:
        # newc cpio 里找 nf_lib.sh，确认定义了 nf_u32
        pos, n, lib = 0, len(cpio), None
        while pos + 110 <= n:
            hdr = cpio[pos:pos + 110]
            if hdr[:6] not in (b"070701", b"070702"):
                break
            ns = int(hdr[94:102], 16)
            fs = int(hdr[54:62], 16)
            name = cpio[pos + 110:pos + 110 + ns - 1].decode("utf-8", "replace")
            off = pos + 110 + ns
            off += (-off) % 4
            if name.endswith("system/bin/nf/nf_lib.sh"):
                lib = cpio[off:off + fs]
            pos = off + fs
            pos += (-pos) % 4
            if name == "TRAILER!!!":
                break
        if lib is None:
            errs.append("段里没有 system/bin/nf/nf_lib.sh")
        elif b"nf_u32()" not in lib:
            errs.append("段里的 nf_lib.sh 没有 nf_u32()（会影响“安装 TWRP”）")
        else:
            say("段体检：nf_lib.sh %d B，定义了 nf_u32() ✓" % len(lib))
    if errs:
        for e in errs:
            say("  [警告] " + e)
        say("结论：材料有问题，先别打包（本地 资源\\nf_lib.sh 会覆盖旧库，但段本身要查清）")
        return False
    return True


def sync_lib():
    if not os.path.isfile(LIB_SRC):
        say("同步 nf_lib：_src\\nf_lib.sh 不存在，跳过")
        return
    data = open(LIB_SRC, "rb").read()
    if b"nf_u32()" not in data:
        say("同步 nf_lib：[警告] _src\\nf_lib.sh 本身没有 nf_u32()，请先修它")
        return
    os.makedirs(os.path.dirname(LIB_DST), exist_ok=True)
    open(LIB_DST, "wb").write(data)
    say("同步 nf_lib：_src → 资源（%d B，含 nf_u32）" % len(data))


def prune_generated(keep):
    gens = [os.path.abspath(p) for p in glob.glob(os.path.join(HERE, "vendor_boot_TWRP-*.img"))
            if GEN_RE.search(os.path.basename(p))]
    if len(gens) <= keep:
        say("生成镜像：%d 个，未超过保留上限 %d，不删" % (len(gens), keep))
        return
    gens.sort(key=os.path.getmtime, reverse=True)
    for f in gens[keep:]:
        ts = re.search(r"vendor_boot_TWRP-(\d{8}-\d{6})", os.path.basename(f))
        try:
            os.remove(f)
            say("删旧镜像：" + os.path.basename(f))
        except Exception as e:
            say("删旧镜像失败 %s（%s）" % (os.path.basename(f), e))
        if ts:
            log = os.path.join(HERE, "生成记录-%s.txt" % ts.group(1))
            if os.path.isfile(log):
                os.remove(log)
    say("生成镜像：保留最近 %d 个" % keep)


def check_mode():
    """--check：只判断“材料是不是最新”，不动任何文件
    exit 0 = 可以打包
    exit 2 = 有新 C1 产物还没刷新（必须先跑 刷新一键生成.bat）
    exit 1 = 没有任何材料（既没 zip 也没段）
    """
    seg_m = os.path.getmtime(SEG) if os.path.isfile(SEG) else 0
    zips = [os.path.abspath(p) for p in glob.glob(os.path.join(HERE, "*.zip"))
            if ZIP_RE.search(os.path.basename(p))]
    if not zips:
        if seg_m:
            say("[材料检查] 没有待刷新的 zip，段已存在（%s）"
                % time.strftime("%Y-%m-%d %H:%M", time.localtime(seg_m)))
            return 0
        say("[材料检查] 既没有 zip 也没有 资源\\twrp_seg_latest.bin")
        return 1
    newest = max(zips, key=os.path.getmtime)
    if not seg_m:
        say("[材料检查] 有 C1 产物但还没抽过段：%s" % os.path.basename(newest))
        return 2
    if os.path.getmtime(newest) > seg_m + 60:
        zt = time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(newest)))
        st = time.strftime("%Y-%m-%d %H:%M", time.localtime(seg_m))
        say("[材料检查] 发现更新的 C1 产物，段还是旧的")
        say("          zip : %s（%s）" % (os.path.basename(newest), zt))
        say("          段  : %s" % st)
        say("          先跑 刷新一键生成.bat 再打包")
        return 2
    say("[材料检查] 段是最新的（%s），可以打包" % time.strftime("%Y-%m-%d %H:%M", time.localtime(seg_m)))
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zip")
    ap.add_argument("--keep", type=int, default=5)
    ap.add_argument("--no-clean", action="store_true")
    ap.add_argument("--check", action="store_true", help="只检查材料新旧，不动文件")
    a = ap.parse_args()

    if a.check:
        return check_mode()

    say("=== 刷新一键生成材料 ===")
    say("目录：" + HERE)
    zp = newest_zip(a.zip)
    say("选用 C1 产物：%s（%s，%s）"
        % (os.path.basename(zp), time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(zp))),
           human(os.path.getsize(zp))))
    if a.no_clean:
        say("保守模式：不删任何旧材料")
    else:
        wipe_old(zp)
    img = extract(zp)
    r = pull_segment(img)
    ok = check_segment(r)
    sync_lib()
    if not a.no_clean:
        prune_generated(a.keep)
    say("")
    say("材料已就绪，下一步：一键生成TWRP.bat <官方 vendor_boot 所在目录>")
    say("  段来自：%s" % os.path.basename(img))
    say("  段大小：%s   段 md5：%s" % (human(r["seg_size"]), r["seg_md5"]))
    return 0 if ok else 3


if __name__ == "__main__":
    sys.exit(main())
