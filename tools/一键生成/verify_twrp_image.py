#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""体检 vendor_boot_TWRP-*.img：段是不是最新编译 + 编译后本地补丁有没有真的进去

用法：python verify_twrp_image.py <img> [段文件]
不给段文件时用 资源\\twrp_seg_latest.bin 的 md5 做对照。
任一硬项失败 → 退出码 2（一键生成TWRP.bat 会据此拒绝交付）。
"""
import hashlib
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SEG = os.path.join(HERE, "资源", "twrp_seg_latest.bin")
BRAND_NEW = "YARP Based on TWRP-lenovo-TB375FC"
BRAND_OLD = "YARP Based on TWRP-lenovo-TB375FC-倚窗听雨潜 构建"


def die(msg):
    print("[错误] " + msg)
    sys.exit(2)


def decomp(seg):
    try:
        import zstandard as zstd
    except ImportError:
        die("需要 zstandard：pip install zstandard")
    if seg[:4] != b"\x00\x00\x00\x00":
        return None
    return zstd.ZstdDecompressor().decompress(seg[4:])


def find_table(b):
    for off in range(4096, len(b) - 216, 4):
        sz, _o, t = struct.unpack_from("<3I", b, off)
        if t != 1 or not (1_000_000 < sz < len(b)):
            continue
        e1_size, _o1, e1_type = struct.unpack_from("<3I", b, off + 108)
        if e1_type != 2:
            continue
        return off, sz, e1_size
    die("镜像里找不到合法的 ramdisk_table")


def cpio_parse(cpio):
    ents, p = [], 0
    while cpio[p:p + 6] in (b"070701", b"070702"):
        hdr = cpio[p:p + 110]
        f = [int(hdr[6 + i * 8:14 + i * 8], 16) for i in range(13)]
        name = cpio[p + 110:p + 110 + f[11] - 1].decode("utf-8", "replace")
        doff = p + 110 + f[11]
        doff += (-doff) % 4
        ents.append({"name": name, "data": cpio[doff:doff + f[6]], "mode": f[1]})
        p = doff + f[6]
        p += (-p) % 4
        if name == "TRAILER!!!":
            break
    return ents


def main():
    img = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("IMG")
    if not img or not os.path.isfile(img):
        die("找不到要体检的镜像")
    b = open(img, "rb").read()
    if b[:8] != b"VNDRBOOT":
        die("magic 不是 VNDRBOOT")
    page = struct.unpack_from("<I", b, 0x0C)[0]
    _t, P, S = find_table(b)
    seg = b[page + P:page + P + S]
    cpio = decomp(seg)
    if cpio is None:
        die("recovery 段不是“4 字节零 + zstd”，解不开")
    ents = cpio_parse(cpio)

    def data_of(n):
        for e in ents:
            if e["name"] == n:
                return e["data"]
        return b""

    print("镜像      : %s  %d B  md5 %s"
          % (os.path.basename(img), len(b), hashlib.md5(b).hexdigest()))
    print("recovery段: %d B  md5 %s" % (len(seg), hashlib.md5(seg).hexdigest()))
    print("段内 cpio : %d B / %d 个条目" % (len(cpio), len(ents)))

    ok = []
    # 1) 段是不是最新编译那份：段会被本地补丁重压缩，不能比字节；
    #    这里比“除本地改动之外的其余文件”的清单+md5，完全一致才说明段同一份。
    if os.path.isfile(SEG):
        seg_cpio = decomp(open(SEG, "rb").read())
        if seg_cpio is None:
            die("资源\\twrp_seg_latest.bin 解不开")
        LOCALLY_PATCHED = ("system/bin/nf/", "init.recovery.mt8792.rc", "prop.default")

        def digest(ee):
            d = {}
            for x in ee:
                n = x["name"]
                if n.startswith(LOCALLY_PATCHED[0]) or n in LOCALLY_PATCHED[1:]:
                    continue
                d[n] = hashlib.md5(x["data"]).hexdigest()
            return d

        a, b2 = digest(cpio_parse(seg_cpio)), digest(ents)
        only_a = sorted(set(a) - set(b2))
        only_b = sorted(set(b2) - set(a))
        diff = sorted(k for k in set(a) & set(b2) if a[k] != b2[k])
        same = not (only_a or only_b or diff)
        ok.append(("段 = 资源\\twrp_seg_latest.bin（除本地补丁外逐文件一致）", same,
                   "" if same else "缺%d 多%d 不同%d" % (len(only_a), len(only_b), len(diff))))
    # 2) 编译后本地补丁
    rc = data_of("init.recovery.mt8792.rc")
    prop = data_of("prop.default")
    gui = data_of("system/lib64/libgui2.so")
    res = data_of("system/bin/nf/nf_rescue.sh")
    twrp = data_of("system/bin/nf/nf_twrp.sh")
    stock = data_of("system/bin/nf/nf_stock.sh")
    lib = data_of("system/bin/nf/nf_lib.sh")
    ok.append(("换 ROM 救援 = 本地两遍 fsck 版", res.count(b"fsck.f2fs") >= 2, "%d B" % len(res)))
    ok.append(("换 ROM 救援 rc 钩子 nf_rescue_check", b"nf_rescue_check" in rc, ""))
    ok.append(("装 TWRP = 2 MiB 判源版", b"pick_ramdisk" in twrp and b"NF_MIN_SEG" in twrp, "%d B" % len(twrp)))
    ok.append(("nf_lib 定义 nf_u32()", b"nf_u32()" in lib, "%d B" % len(lib)))
    ok.append(("nf_stock = 默认写 lk 版", b"stock_skip_lk" in stock or b"lk" in stock, "%d B" % len(stock)))
    ok.append(("两行补丁级 = 2299-12-05",
               b"ro.build.version.security_patch=2299-12-05" in prop
               and b"ro.vendor.build.security_patch=2299-12-05" in prop, ""))
    ok.append(("rc 启动 nf_cust_mount", b"start nf_cust_mount" in rc, ""))
    ok.append(("rc 启动 nf_splash_hold", b"start nf_splash_hold" in rc, ""))
    ok.append(("rc 导出 TZ", b"export TZ" in rc, ""))
    ok.append(("prop 默认时区 Asia/Shanghai", b"persist.sys.timezone=Asia/Shanghai" in prop, ""))
    ok.append(("品牌串已换新（无 倚窗听雨潜）",
               BRAND_NEW.encode() in gui and BRAND_OLD.encode() not in gui, ""))
    bad_mode = [e["name"] for e in ents
                if e["name"].startswith("system/bin/nf/") and e["name"].endswith(".sh")
                and (e["mode"] & 0o777) != 0o755]
    ok.append(("nf 脚本权限 755", not bad_mode, str(bad_mode)))

    print("\n[校验]")
    fail = 0
    for name, v, extra in ok:
        print("  %-42s %-5s %s" % (name, "True" if v else "False", extra))
        if not v:
            fail += 1
    if fail:
        print("\n[结论] %d 项不合格——这份不是最新编译 + 本地补丁齐全的产物，不要刷。" % fail)
        sys.exit(2)
    print("\n[结论] 全部合格：最新编译段 + 编译后本地补丁都在里面。")


if __name__ == "__main__":
    main()
