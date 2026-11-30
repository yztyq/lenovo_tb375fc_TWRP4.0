#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 overlay 段里的两行补丁级统一写成同一个值（默认 2299-12-05）。

为什么要有这个脚本
------------------
/cust/TWRP-1/tools/overlay_seg_*.bin 是 recovery 用的 overlay ramdisk（cpio，外面套一层
zstd）。里面 prop.default 有两行补丁级：

    ro.build.version.security_patch   -> KeyMint 的 os_patchlevel
    ro.vendor.build.security_patch    -> KeyMint 的 vendor_patchlevel

TEE 对这两项分别做 ">= 比较"，任一项低于 /data 里 blob 记的值就会
BeginOperation -> -62 KEY_REQUIRES_UPGRADE / UpgradeKey -> -38 INVALID_ARGUMENT，
表现就是 TWRP 里 /data 要密码。所以两行必须是同一个足够大的值。

本脚本只做等长字符串替换（不改 cpio 结构、不改文件大小），再用 zstd 重压缩。
段文件原始格式：4 个 0 字节 + 单个 zstd 帧。重压缩后仍是同一布局。

用法
----
    python3 scripts/normalize_overlay_pl.py --bin cust/TWRP-1/tools/overlay_seg_229912.bin
    python3 scripts/normalize_overlay_pl.py --bin ... --pl 2299-12-05 --check
"""
import argparse
import re
import sys

KEYS = (b"ro.build.version.security_patch=", b"ro.vendor.build.security_patch=")


def load(path):
    import zstandard as zstd  # 延迟导入，--check 之外也能给出友好报错

    raw = open(path, "rb").read()
    prefix = raw[:4]
    if prefix != b"\x00" * 4:
        sys.exit("[!] 段文件不是 '4 字节 0 + zstd 帧' 的布局：%r" % prefix)
    body = zstd.ZstdDecompressor().decompressobj().decompress(raw[4:])
    return prefix, body


def scan(body):
    out = {}
    for k in KEYS:
        m = re.search(re.escape(k) + rb"([0-9A-Za-z\-]+)", body)
        out[k.decode()] = m.group(1).decode() if m else None
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", required=True)
    ap.add_argument("--pl", default="2299-12-05", help="目标补丁级，默认 2299-12-05")
    ap.add_argument("--check", action="store_true", help="只检查，不写回")
    a = ap.parse_args()

    prefix, body = load(a.bin)
    before = scan(body)
    print("当前：" + ", ".join("%s=%s" % (k.split('.')[2], v) for k, v in before.items()))
    if any(v is None for v in before.values()):
        sys.exit("[!] overlay 里缺补丁级行，先确认段文件是不是对的")

    if a.check:
        bad = [k for k, v in before.items() if v != a.pl]
        print("符合统一口径 %s" % a.pl if not bad else "[!] 不一致：%s" % ", ".join(bad))
        return 0 if not bad else 2

    changed = 0
    for k, old in before.items():
        if old == a.pl:
            continue
        if len(old) != len(a.pl):
            sys.exit("[!] 长度不同（%d -> %d），等长替换做不到，需要重建 cpio"
                     % (len(old), len(a.pl)))
        body = body.replace(k.encode() + old.encode(), k.encode() + a.pl.encode())
        changed += 1
    if not changed:
        print("已经是 %s，不需要改" % a.pl)
        return 0

    import zstandard as zstd
    frame = zstd.ZstdCompressor(level=19).compress(body)
    open(a.bin, "wb").write(prefix + frame)
    after = scan(body)
    print("改后：" + ", ".join("%s=%s" % (k.split('.')[2], v) for k, v in after.items()))
    print("已写回 %s（cpio 长度不变，仅重压缩）" % a.bin)
    return 0


if __name__ == "__main__":
    sys.exit(main())
