# YARP · TWRP 4.0 device tree — Lenovo Xiaoxin Pad Pro 12.7 2025 (TB375FC)

**English** | [中文](README.md)

> Home-page brand string: `YARP Based on TWRP-lenovo-TB375FC`
> (the old trailing `-倚窗听雨潜 构建` was removed: it overflowed the right edge of the home page)
> (YARP = Yet Another Recovery Project, built on a TWRP 4.0 / AOSP 16 recovery)
>
> Release (2026-12-02): [tag `twrp-tb375fc-c1-20261202-0114`](https://github.com/yztyq/lenovo_tb375fc_TWRP4.0/releases/tag/twrp-tb375fc-c1-20261202-0114) — installer / builder / three prebuilt images, see §1.1

A self-built TWRP for the Lenovo Xiaoxin Pad Pro 12.7 2025 (`ro.boot.hardware=mt8792` /
MediaTek MT6897 "Dimensity 8300"). It builds against the **minimal** manifest
`TWRP-Test/platform_manifest_twrp_aosp@twrp-16.0` and ships images through GitHub Actions.
**Systems actually validated on a real device: official 1.5.10.123 / 1.5.10.103 / 1.1.04.287,
plus the ported "Color 16" ROM.** A15 1.1.04.287 has only been compared on the platform
fragment size, not booted end-to-end as a standalone target.

---

## 1. Status (2026-12-02)

| Item | State |
|---|---|
| Booting on device | ✅ working — TWRP starts, mounts partitions, flashes packages |
| Daily patch level | **2299-12 (`229912`)**; the TZ only prints `rot 202608 vs Android 229912` and does not reject; blob md5 unchanged |
| Deliverables | **two parts**: ① `vendor_boot` (stock platform + untouched dtb + our TWRP as the `type=2` fragment) ② `lenovocust_twrp.img` (the `/cust/TWRP-1` resources) |
| Resource location | everything lives on `/cust/TWRP-1`, not inside vendor_boot (64 MiB cannot hold it) |
| Advanced tools | **10 items** in the second-level menu (two columns on wide screens), see §8 |
| ROM-switch rescue | **manual since 2026-12-01**: the init hook (`bootcheck`) only reports, it no longer reads the BCB, never formats anything and never reboots (why: §8.1, §12) |
| GUI flicker | ✅ fixed: `nf_splash_hold.sh` no longer freezes recovery for a hard 10 s; it unfreezes as soon as a GUI job starts (measured 0.9 s) |
| Validated scenario | ROM switch → data cannot be decrypted (`凭证不正确` / wrong credentials) → manual *Advanced tools → ROM-switch rescue* → auto reboot → system boots normally (2026-12-01, on device) |
| Not yet verified | the full-package path via `update_engine_sideload` has never completed a full package on device |
| Release bundle | ✅ since 2026-12-02 the Release ships three artifacts: root-free installer / builder (Version A) / three ZUX prebuilt images, see §1.1 |
| Installer | root-free and fully automatic: system → fastbootd → flash vendor_boot → back to system then `adb reboot recovery` → wipe and incrementally install `/TWRP-1` → reboot; 2–3 minutes end to end |

### 1.1 Release bundle: three files and the prebuilt images

Download: <https://github.com/yztyq/lenovo_tb375fc_TWRP4.0/releases/tag/twrp-tb375fc-c1-20261202-0114>
(tag `twrp-tb375fc-c1-20261202-0114`, 5 assets)

| Asset | Purpose |
|---|---|
| `TB375FC.TWRP.Installer.ADB.rar` (5,498,422 B) | Root-free fully automatic installer. One double-click runs "flash vendor_boot → enter TWRP → wipe and incrementally install /TWRP-1 → back to system". The archive carries no large images |
| `One-Click.TWRP.Builder.Version.A.rar` (40,908,969 B) | Builder: the CI recovery segment + the shell of a stock `vendor_boot.img` (platform + dtb) → a 64 MiB, directly flashable image. Ships its own Python 3.13 + lz4/zstandard, unzip and run |
| `vendor_boot_TWRP-TB375FC_ZUX_<system version>.img` | Prebuilt result, flash the one matching the tablet's current system version |

The three prebuilts — all 67,108,864 B, all carrying the same recovery segment
(31,356,462 B, md5 `b5550c207c983beb1d3b424afe01176b`, C1 `1f51985`, cmdline with `androidboot.selinux=permissive`):

| File | Shell source | MD5 |
|---|---|---|
| `vendor_boot_TWRP-TB375FC_ZUX_1.1.04.287.img` | 1.1.04.287 (older platform, dtb `c04d9853…`) | `94F4B043DBCCE35557A99F05692FDA75` |
| `vendor_boot_TWRP-TB375FC_ZUX_1.5.10.103.img` | 1.5.10.103 (dtb `20a49288…`) | `D883A508A2FA42298F5868587C7F35AE` |
| `vendor_boot_TWRP-TB375FC_ZUX_1.5.10.123.img` | 1.5.10.123 (dtb `20a49288…`) | `E43E6CF955CE2D3DEBB879582EAD1492` |

Order of use:

1. Pick the ZUX image matching the tablet's system version; if there is none, build one with
   Version A from the stock `vendor_boot.img` of that version;
2. Unzip the installer archive and put both images into its `镜像\`;
3. Double-click `无root安装.bat`, wait 2–3 minutes, and follow the prompt about entering TWRP.

> The ZUX version in the file name = which stock package the shell was taken from; mixing versions
> prevents boot (§13). The installer archive does not contain the 300 MiB `lenovocust_twrp.img`;
> supply it separately (any file matching `lenovocust*.img` is found automatically).

---

## 2. How we got here: two attempts, and why the current layout won

### 2.1 The failed attempt: carve `recovery_a` / `recovery_b` out of `lenovocust` (or add a new recovery partition)

The easy idea: this 300 MiB partition is almost unused, so carve out two slots for recovery and let
LK load them per slot — then a new vendor_boot would never require rebuilding TWRP.

Where it dies: **LK verifies the public key of the recovery partition.** The partition table can be
edited and an image can be written, but the signing key belongs to Lenovo; we have no private key
and the vendor will not sign third-party images. Once the channel verifies the recovery slot, it
simply refuses to boot — hours of work stop at that one signature check.

Conclusion: not doable today. But the idea itself is sound: whoever obtains the partition's public
key (or gets Lenovo to sign), this would remove the "one image per ROM" chore entirely. (This
direction came out of a discussion credited to t 耐克嘴.)

### 2.2 The working attempt: stock platform + stock dtb + an unchanged TWRP overlay

Back to vendor_boot itself. The stock package is built from:

```
stock platform (changes every release) + stock dtb (changes every release) + stock recovery fragment
```

Since platform and dtb must follow the ROM version, the only part that never changes is TWRP's own
ramdisk. So we reused the Magisk "root patch" idea: replace only the ramdisk segment, leave
everything else stock, and emit it as a `type=2` recovery fragment — each release only swaps
platform + dtb, the TWRP segment is reused as-is.

The next problem: the TWRP overlay is large; inside 64 MiB of vendor_boot
(platform 25.9 MiB + TWRP segment) the whole thing does not fit.

The trade-off is **external resources**: originally everything that did not need to live in the
ramdisk was moved out of vendor_boot, leaving only a skeleton inside. Where to put them? Every
partition was checked:

- `system` / `vendor` live in `super`, rewritten by OTAs;
- `userdata` gets wiped by the user and by factory reset;
- `misc`, `nvdata`, `nvcfg` and friends are too small or get written by the system;
- **`lenovocust` (300 MiB, under 1 MB used originally, untouched by OTAs and normal flows)** — the
  only one both stable and roomy.

The resulting layout:

```
vendor_boot : stock platform + stock dtb + TWRP ramdisk skeleton (type=2)
lenovocust  : /cust/TWRP-1/tools — overlay segment + Magisk APK + patch_ota.sh
              (~41 MB, a small slice of the 300 MiB partition)
```

> Narrowed again on 2026-12-25: fonts, `vendor/` (touch firmware / TEE-keymint libs / thh TAs) and
> the nf scripts are **not** in cust — their single copy lives in the vendor_boot recovery segment
> (`recovery/root/`). The cust copies were byte-identical to the ramdisk ones and nothing loaded
> them, so they were removed. See §2.4.

### 2.3 So day-to-day there are only two actions

1. **First time (or after a full stock flash)**: write `lenovocust-<timestamp>.img` into the
   `lenovocust` partition and flash both vendor_boot slots (see §7). With the resources in place,
   TWRP is complete.
2. **Every later system update**: take that release's stock `vendor_boot`, run the one-click
   builder (release build `One-Click.TWRP.Builder.Version.A.bat` or the repo's
   `tools/一键生成/一键生成TWRP.bat`, on-device `nf_vb_patch.sh`), splice the TWRP
   segment into the new image and flash both slots.

In one line: **rebuild only vendor_boot per release; `/cust/TWRP-1` is written once and reused.**

### 2.4 After editing any nf script, sync two places

```
1) the single source: recovery/root/system/bin/nf/*.sh (compiled into the vendor_boot recovery segment)
2) local one-click builder: _src\nf_*.sh → 一键生成TWRP.bat → vendor_boot_TWRP-<ts>.img + 资源\twrp_seg_<ts>.bin
3) lenovocust (overlay segment only): tools/merge_lenovocust.sh <old cust.img> <new seg.bin> <ignored> <out cust.img>
   (writes /TWRP-1/tools/overlay_seg_<size>.bin, then e2fsck -fn)
```

**cust no longer keeps a copy of the nf scripts** (since 2026-12-25): the `recovery` binary has no
`/cust` overlay logic at all, so `/cust/TWRP-1/extra/system/bin/nf` was never loaded and editing it
never changed the device. Edit only `recovery/root/system/bin/nf/` and flash the vendor_boot that CI
builds.

---

## 3. Device facts (measured over adb / from the images — do not guess)

| Item | Value |
|---|---|
| `ro.boot.hardware` | **mt8792** → the rc must be `init.recovery.mt8792.rc` |
| `ro.board.platform` | mt6897 (Dimensity 8300) |
| Encryption | `ro.crypto.state=encrypted`, `ro.crypto.type=file` → **FBE only, no FDE** |
| vendor_boot partition | 64 MiB (67,108,864 B), header v4, page 4096 |
| recovery partition | **none** — recovery can only live inside a vendor_boot fragment |
| vendor_boot fragments | `type=1` platform 25,914,289 B (stock 260906, 222 × 6.1.138 `.ko`) + `type=2` recovery (TWRP root, ~30 MB) |
| Partition names (A16) | `vendor_boot_a`=`sdc37`, `vendor_boot_b`=`sdc67`, `boot_a`=`sdc36`, `super`=`sdc79`, `userdata`=`sdc80`, `misc`=`sdc1`, `lenovocust`=`sdc69` |
| `lenovocust` size | 314,572,800 B (ext4, mounted at `/cust`, rw) |
| Current system | A16 ZUXOS 1.5.10.123_260906, `ro.build.version.security_patch=2026-08-05` |
| `system` / `vendor` | logical partitions inside `super` — **never mount them by name** |

---

## 4. Two deliverables (the core contract of this tree)

```
① vendor_boot_TWRP-<YYYYMMDD-HHMMSS>.img       67,108,864 B   (CI names it vendor_boot_tb375fc_<UTC>_<sha7>.img)
   ├─ type=1 platform : stock 260906 fragment, byte-identical (first_stage_ramdisk + 222 .ko)
   ├─ dtb             : stock dtb, byte-identical
   └─ type=2 recovery : TWRP root built by this tree (recovery/root)

② lenovocust-<YYYYMMDD-HHMM>.img               314,572,800 B   (CI names it lenovocust_twrp.img)
   └─ /TWRP-1/tools                             ← repo cust/TWRP-1/tools/ (overlay segment + Magisk APK + patch_ota.sh)
```

- **Platform fragment and dtb are never self-made**: both come out of the official package;
  `scripts/splice_platform.py` only appends our recovery fragment as `type=2`. The bootloader
  picks a fragment purely by its `type`, so a wrong type means "no recovery at all".
- **TWRP resources cannot go into vendor_boot**: `twres` + `sbin` + `system/bin` pushes the
  recovery fragment from ~30 MB to ~45 MB, which no longer fits next to the platform fragment
  in 64 MiB. Hence the resources live on `/cust/TWRP-1`, and `recovery/root/lib/modules` is
  empty (the modules come from the platform fragment).
- **`/cust/TWRP-1` is not decoration**: vendor_boot only carries the ramdisk skeleton; fonts,
  theme, overlay segment and tools all live on that partition. Wipe it and recovery boots to a
  black screen / default look.
- **Release file name**: `vendor_boot_TWRP-TB375FC_ZUX_<system version>.img`, where the version
  states which stock package the shell came from (e.g. `1.5.10.123`). Internally it is still the
  three-fragment structure of ① above — only renamed for readability.

---

## 5. Why the patch level is 229912

`PLATFORM_SECURITY_PATCH` feeds straight into the AVB / KeyMint chain: key material is bound to
the patch level the ROM declares and to the vbmeta digest. Setting it to a "future" value such
as 2099-12-31 makes the TZ compare "rot check value vs Android declared value"; beyond the
limit it refuses to derive keys, FBE cannot be unlocked and the system will not boot.

Measured on A16 260906:

- `2299-12` (`229912`) **is accepted**: the TZ log shows `rot 202608 vs Android 229912` and only
  prints it, without rejecting;
- it is the team's **daily default value**; the old fixed `tools/overlay_seg_229912.bin` is gone
  from the repo — the current flow copies the recovery fragment straight out of the live
  `vendor_boot` and then injects the local `nf_*.sh` scripts;
- the local `资源\overlay_seg.bin` is only a fallback for "the base fragment cannot be parsed"
  (its `overlay_seg.来源.txt` records the md5 and origin). It is refreshed when new CI artifacts
  arrive, **but the spliced, patched segment is no longer written back onto it** — it is stored
  separately as `资源\twrp_seg_<timestamp>.bin`, so a fallback can never silently contain a
  patched segment;
- the images built with it run on device every day without unlock failures or boot loops.

> The earlier README claim "never fake a patch level, use the ROM's real 2025-09-05" was an A15
> conclusion and no longer applies to A16 260906. The current rule is: **patch level 2299-12,
> platform fragment and dtb taken byte-for-byte from the stock package**.

---

## 6. Building a vendor_boot locally from the stock package

```sh
# 1) build the recovery fragment normally (the raw output must not be flashed as-is)
lunch twrp_tb375fc-aosp_current-eng
mka vendorbootimage          # out/target/product/tb375fc/vendor_boot.img

# 2) splice the stock platform fragment back in
#    (type=1 platform / type=2 recovery, laid out according to the stock fragment table)
python3 device/lenovo/tb375fc/scripts/splice_platform.py \
  --input    out/target/product/tb375fc/vendor_boot.img \
  --platform device/lenovo/tb375fc/prebuilt/platform_ramdisk.lz4 \
  --output   out/target/product/tb375fc/vendor_boot_TWRP_64MB.img
```

In CI this is the `Splice official platform ramdisk` step; the artifact is already the spliced
full image.

---

## 7. Flashing (three paths, pick by situation)

Correction to an older statement in this README: **`fastboot` *can* write `vendor_boot`**
(`fastboot flash vendor_boot_a …` is our daily path). What cannot work is
`fastboot flash lenovocust` (`Bogus chunk size`, see §12). So:

| Partition | How to flash |
|---|---|
| `vendor_boot_a` / `vendor_boot_b` | fastboot / fastbootd (both slots); or SPFT; or *Install TWRP* from inside TWRP |
| `lenovocust` | incremental `/TWRP-1` install from TWRP (default in the release package, touches only that subdir); or full-partition `dd`; or SPFT |

> Fully automatic: `无root安装.bat` inside `TB375FC.TWRP.Installer.ADB.rar` runs
> "system -> fastbootd -> flash vendor_boot -> back to system, then into TWRP -> clear and
> incrementally install /TWRP-1 -> reboot to system -> ask whether to enter TWRP", no root required,
> with a dry-run check (`-DryRun`), logs and automatic retries. Manual flashing continues below.

### 7.1 Prepare the two images

| File | Goes to |
|---|---|
| `vendor_boot_TWRP-TB375FC_ZUX_<system version>.img` (67,108,864 B) | `vendor_boot_a` **and** `vendor_boot_b` (both slots) |
| `lenovocust-<timestamp>.img` (314,572,800 B) | `lenovocust` (contains `/cust/TWRP-1`) |

> The version must match: the shell comes from a specific stock package and pairs only with that
> system version (cross-version splicing prevents boot). Three ready-made images are listed in §1.1;
> for a new version, rebuild with `One-Click.TWRP.Builder.Version.A` from that version's stock
> `vendor_boot.img`.

> Writing both slots is mandatory: after an OTA or a slot switch the default slot changes, and a
> single-slot write means the next recovery boot is a black screen.

**Back up first (recommended for both paths)**: save the three partitions that currently work.

```sh
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_a of=/sdcard/vb_a_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_b of=/sdcard/vb_b_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/lenovocust  of=/sdcard/cust_orig.img bs=1M'
```

### 7.2 Path A: fastboot for vendor_boot (fastest)

```sh
adb reboot fastboot          # into fastbootd (is-userspace: yes); the most reliable place to flash vendor_boot
fastboot devices             # must list the device, otherwise install the MTK/Google USB driver
fastboot flash vendor_boot_a vendor_boot_TWRP-TB375FC_ZUX_<system version>.img
fastboot flash vendor_boot_b vendor_boot_TWRP-TB375FC_ZUX_<system version>.img
fastboot reboot              # back to the system, wait for boot to complete
adb reboot recovery          # then enter recovery from the system — this is our TWRP
```

> **Do not treat `fastboot reboot recovery` as "enter TWRP"**: measured, it usually lands in the
> **stock recovery** (empty `ro.twrp.version`, `id -u` not 0, nothing can be installed). The correct
> sequence is `fastboot reboot`, wait for `sys.boot_completed=1`, then `adb reboot recovery`. The
> installer automates exactly this with up to 3 retries. Inside fastbootd it occasionally bounces
> back to fastbootd — poll `fastboot devices` before continuing.

### 7.3 Path B: write `lenovocust` (incremental or full `dd`)

Once in TWRP (`adb devices` should show `<device serial>  recovery`), pick one of the two.

**B1 incremental `/TWRP-1` install (release-package default, recommended)** — only the subdir is
rewritten, so `lost+found`, `twrp_logs` and anything else on the partition survive:

```sh
adb push lenovocust-<timestamp>.img /tmp/cust.img
adb shell 'losetup -r -f --show /tmp/cust.img'        # read-only loop, partition untouched
adb shell 'mkdir -p /tmp/nf_src && mount -t ext4 -o ro /dev/block/loop0 /tmp/nf_src'
adb shell 'mkdir -p /sdcard/TWRP/backup-$(date +%Y%m%d-%H%M%S) && tar -C /cust -cf /sdcard/TWRP/backup-$(date +%Y%m%d-%H%M%S)/TWRP-1.tar TWRP-1'
adb shell 'rm -rf /cust/TWRP-1 && cp -a /tmp/nf_src/TWRP-1 /cust/'
adb shell 'find /cust/TWRP-1 -type f | wc -l; du -sb /cust/TWRP-1'
adb shell 'md5sum /cust/TWRP-1/tools/overlay_seg_229912.bin'
adb shell 'umount /tmp/nf_src; losetup -d /dev/block/loop0'
```

Measured baseline: 73 files, `68,479,473` B, `nf_rescue.sh` = `70f11c71af5fb8b5f60093695911bd2f`,
clear + copy-back 0.2 s. `/cust` stays mounted the whole time, so no `umount` and no "remount
afterwards" step is needed.

**B2 full-partition `dd` (pure image path)** — also overwrites everything else under `/cust`:

```sh
adb push lenovocust-<timestamp>.img /tmp/cust.img
adb shell 'umount /cust 2>/dev/null; dd if=/tmp/cust.img of=/dev/block/by-name/lenovocust bs=1M conv=fsync'
# read back — md5 must match the source, otherwise do not reboot
adb shell 'md5sum /tmp/cust.img'
adb shell 'dd if=/dev/block/by-name/lenovocust bs=1M count=300 | md5sum'
```

Always `umount /cust` before `dd`: writing while mounted yields a half-broken ext4. After the
write TWRP only mounts `/cust` at boot, so the current session needs
`mount -t ext4 /dev/block/by-name/lenovocust /cust` to see `/TWRP-1` again.

### 7.4 Path C: SP Flash Tool V6 (full package / brick rescue)

**Prerequisites**

1. Unpack the official tool package `TB375FC_ZUX_1.5.10.123_260906_Tool`; it contains
   `SPFlashToolV6`, `image\` and `image\download_agent\{DA_BR.bin, flash.xml, flash.xsd}`.
2. Install the MTK USB VCOM driver (in the package's Driver folder). Device Manager must then
   show `MediaTek USB Port (COMx)`; without it the tool will never connect.
3. Tablet battery ≥ 50%.

**Steps**

1. **Swap the images**: replace the stock `vendor_boot` image under `image\` with our
   `vendor_boot_TWRP-<timestamp>.img`, and the `lenovocust` image with `lenovocust-<timestamp>.img`
   (rename them to the names the package expects, after saving the originals elsewhere).
2. Run `SPFlashToolV6.exe` → choose the **Download XML** mode → point it at
   `image\download_agent\flash.xml` (do not use the legacy scatter mode).
3. In the partition list tick **only `vendor_boot` (both A/B rows)** and **`lenovocust`**, untick
   everything else; select **Download Only** as the mode
   — never `Firmware Upgrade`, it rewrites the GPT and wipes `/cust`.
4. Power the tablet **off** and do not plug it in; click **Download**, then hold a **volume key**
   while plugging in USB. A red progress bar means writing has started; wait for 100%.
5. Unplug, hold power for 10 s to boot; to go straight to recovery hold a volume key at boot, or
   run `adb reboot recovery` once booted.

**Notes**

- With only these two partitions ticked, `userdata` is untouched — your data survives.
- Flashing `vendor_boot` without `lenovocust` leaves `/cust/TWRP-1` empty, which boots to a black
  screen / default colours — always flash the pair together.
- Do not touch `vbmeta`: with only vendor_boot changed the bootloader still verifies fine
  (`verifiedbootstate=orange` is normal on an unlocked device).

### 7.5 Post-flash checks

1. The home title must read `YARP Based on TWRP-lenovo-TB375FC`;
2. Advanced tools → "安装 TWRP" must show a "（当前槽）" (current slot) marker;
3. `adb shell ls /cust/TWRP-1` must list only `tools` (4 files, about 41 MB);
4. Recovery boots but looks default / black → `/cust/TWRP-1` is missing; re-flash
   `lenovocust-<timestamp>.img`;
5. Booting straight back to the system instead of recovery → vendor_boot was written wrong
   (wrong slot or broken fragment table); roll back per 7.6 and flash again.

### 7.6 Rollback

- **Preferred**: dd the backups from 7.1 (`vb_a_orig.img` / `vb_b_orig.img` / `cust_orig.img`)
  back the same way as 7.2 / 7.3.
- **Fallback**: run the complete stock package through SP Flash Tool (`Firmware Upgrade` fully
  restores, but rewrites the GPT and wipes `/cust`, so `lenovocust-<timestamp>.img` must be re-flashed).

## 8. Advanced tools (second-level menu, 10 items, two columns on wide screens)

The menu is injected into `bootable/recovery/gui2` by `scripts/nf_gui2_patch.py` during CI; the
runtime scripts live in `recovery/root/system/bin/nf/` (single source — no copy in `/cust`). Every
flow uses the same live-scrolling log page (same feel as one-tap root).

| # | Menu item | Behaviour |
|---|---|---|
| 1 | **Install full package** | pick a zip → verify `payload.bin` → scan the manifest for `lenovocust/lenvocust`: **if present, `tar`-back up `/cust/TWRP-1` to `/sdcard` first and restore it automatically after the flash** (update_engine has no per-partition skip) → `update_engine_sideload` writes the other slot, live log throughout |
| 2 | **Install fastboot-style system package** | pick the official `image/` directory and write it to the **other slot** (`_a`↔`_b`, never the current one): `super` is written whole to the shared partition, every other partition gets the target-slot suffix; afterwards the active slot is switched to that slot **without rebooting** — install TWRP into that slot first, then reboot; `lenovocust/userdata/efuse/lenovoraw` are refused; sparse images are expanded by the bundled `sparse2raw` |
| 3 | **Install TWRP** | choose slot A / slot B / both; **inject-and-repack**: take the target slot's `vendor_boot` as the base (header / platform / dtb untouched) and swap only its recovery fragment for the TWRP ramdisk that is running right now, recompute `vendor_ramdisk_size`, rebuild the ramdisk table, page-align and pad to 64 MiB, write only after self-check; no overlay-segment patching any more; read back and compare md5 |
| 4 | **Fix wrong password / credentials** (was "patch-level sync") | **use it when `/data` will not decrypt and the Decrypt page says `凭证不正确`**: the patch level TWRP declares no longer matches the rot level the TZ recorded → KeyMint refuses to derive the FBE key → `/data` will not mount. It rewrites the two `security_patch` lines in the TWRP fragment's `prop.default` (shipped as the fake `2299-12-05`) to the system's real values: read both values from the system `build.prop` → unpack the current slot's `vendor_boot` recovery fragment (4-byte 0x00 + zstd frame) → patch those two lines → re-compress at level 19 → let `nf_vb_patch.sh` repack and self-check → write the current slot → reboot. Exits without touching any partition when both values already match. A ROM switch that lost the keyblob is *not* this case — use item 5 |
| 5 | **ROM-switch rescue** | for the "data cannot be decrypted after a ROM switch, stuck on `prompt_and_wipe_data`" case: **status (read-only) / clear metadata only / wipe userdata + metadata + BCB and reboot**; it erases real partitions and is **not recoverable** — more thorough than TWRP Format Data |
| 6 | **Backup partitions** | choose internal storage / SD card / USB drive, saved under `TWRP/BF<date-time>/` |
| 7 | **Restore partitions** | browse those directories, tick images to write back |
| 8 | **Disable all Magisk modules** | drops a `disable` marker into every enabled module |
| 9 | **One-tap root** | patches `init_boot` with Magisk v31.1 and writes it back; afterwards drops `Magisk-v31.1.apk` into `/sdcard` for the user to install themselves (the APK is **not** committed; CI downloads it from the official Release) |
| 10 | **Export recovery log** | copies `recovery.log` to `/sdcard` |

### 8.1 ROM-switch rescue (nf_rescue.sh)

**Symptom**: after a ROM switch TWRP's Decrypt page says `凭证不正确` (wrong credentials) even
though no password was ever set, or the system simply never boots.
**Root cause**: the FBE DE/CE keys (in `/data/misc/vold`, wrapped by `keymaster_key_blob` in
`metadata`) no longer match the running ROM's KeyMint/TEE → `INVALID_KEY_BLOB(-33)` /
`KEY_REQUIRES_UPGRADE(-62)` → `Unable to decrypt metadata encryption`, `Can't probe device
/dev/block/sdc80`, `no keystore database`. With no usable credential **every** password is
"wrong"; userdata + metadata must be rebuilt.

**Why the stock flow needs two Factory resets**: the first reset builds an empty f2fs `metadata`,
but the first boot writes a `cp_ver` that corrupts it again (fsck reports *Fix the reported
corruption*) and the system still fails; the second reset lets recovery's fsck repair it, and only
then does the device boot. This script does it in one go by formatting + running fsck **twice** +
feature check + read-only mount check, reaching the "after the second reset" state directly.

| Command | Effect |
|---|---|
| `nf_rescue.sh status` | read-only: BCB strings, partition sizes/filesystems, whether `/data` decrypts |
| `nf_rescue.sh bootcheck` | the init oneshot hook: **read-only**, prints the current slot plus one line "new ROM installed, format it via Advanced tools → ROM-switch rescue"; writes a snapshot to `/cust/twrp_logs/<time>/`; never reads the BCB, never touches a partition, never reboots |
| `nf_rescue.sh wipe [--yes] [--only=meta] [--auto-retry] [--no-reboot]` | the main flow |
| `nf_rescue.sh clearmeta` | metadata only (userdata partition kept, but its DE key is invalidated) |
| `nf_rescue.sh repair` | metadata fsck only, no reboot (diagnostics) |

**`wipe` in execution order**

```
concurrency lock (/tmp/nf_rescue.lock)
→ print scope: userdata=<dev> <size>  metadata=<dev>
→ 1st confirmation (volume + continue / volume − cancel, 15 s timeout = cancel)
→ 2nd confirmation (only when userdata is included)
→ userdata: unmount (loop-device transparent path when dm-crypt still holds the raw partition)
            → size sanity → make_f2fs (-g android: encrypt/project_quota/extra_attr)
            → fsck.f2fs twice (if pass 1 repaired something, pass 2 must come back clean)
            → feature check (encrypt/quota/extra_attr/verity) → read-only mount check
→ metadata: same sequence
→ BCB: zero the first 1088 B of misc → sync → read back and require empty (abort without reboot otherwise)
→ sync + action summary and pre-wipe BCB snapshot into /cust/twrp_logs/<time>/
→ reboot system after 3 s
```

A failing stage is retried once; two failures → **stop** (no BCB clear, no reboot), with logs left
in `/cust/twrp_logs/` for review.

**Second-pass flag (only CLI `--auto-retry` sets it)**

```
wipe --auto-retry → /cust/TWRP/rescue_pending = 1 → reboot
first boot falls back to TWRP → bootcheck sees stage=1: fsck metadata (userdata optional) → set 2 → reboot
stage=2 falls back again → judged failed: write a fail marker, clear the flag, stop rebooting
flag older than 20 min → assume the device did boot, clear it and touch nothing
```

The GUI button ("wipe userdata + metadata and reboot") deliberately **does not** pass
`--auto-retry`; if the first boot still fails, come back and run the rescue once more (equivalent
to the stock second Factory reset).

**Why automatic rescue was removed**: TWRP's `recovery` binary runs `clear_bootloader_message`
before our `on boot` oneshot gets to read the BCB (only a fragment `t r r` was left in practice),
and with FBE (`ro.crypto.type=file`) init never writes `prompt_and_wipe_data` when it cannot
decrypt data — both criteria are dead. Two on-device attempts (08:01:59, 08:08:42) triggered
nothing, so only the one-line notice remains and wiping is left to the user's menu click.

**GUI flicker (fixed)**: `nf_splash_hold.sh` used to `kill -STOP` the recovery process and
`sleep 10`; a menu click inside that window ran the job but the drawing process was frozen, so
the page transition (a PUSH) was queued and executed all at once on `SIGCONT` — that was the
"flash to another page and back" flicker. It now polls every 0.1 s and unfreezes as soon as
`/tmp/nf_run.log` is newer than the freeze mark (`/tmp/.nfsplash_mark` via `find -newer`, so even
an empty log counts): measured 0.9 s. `/sdcard/TWRP/nf_no_splash_hold` disables it entirely.


The menu can be overridden with `/sdcard/TWRP/nf_menu.conf`, one item per line, format
`title|subtitle|command`; commands `@ota/@stock/@twrp/@rescue/@backup/@restore` run the built-in
flows, anything else is executed as a shell command. A ready-made template lives at
`scripts/nf_menu.conf` (10 items, same order as the table above) —
`adb push scripts/nf_menu.conf /sdcard/TWRP/` replaces the built-in menu wholesale; **delete that
file to fall back to the built-in items**. It only works while `/sdcard` is readable (if data was not
decrypted, `/sdcard` does not exist and the built-in items are used).

---

## 9. Repository layout

```
BoardConfig.mk / device.mk / twrp_tb375fc.mk   device config (two-fragment layout: MOVE + INCLUDE must both be true)
recovery/root/                                 TWRP ramdisk source (incl. system/bin/nf/*.sh advanced tools)
cust/TWRP-1/tools/                             /cust resources (tools only, about 41 MB; everything else lives in the recovery segment)
prebuilt/platform_ramdisk.lz4                  stock platform fragment
prebuilt/dtb                                   stock dtb
scripts/nf_gui2_patch.py                       injects the advanced-tools page + home title YARP Based on TWRP-lenovo-TB375FC
scripts/splice_platform.py                     builds the type=2 fragment
scripts/nf_menu.conf                           menu template (push to /sdcard/TWRP/nf_menu.conf to override the built-in items)
tools/merge_lenovocust.sh                      repack cust (new overlay segment only, e2fsck guard)
tools/一键生成/                                 Windows one-click builder (bat + make/refresh/verify py)
scripts/pack_lenovocust.sh                     packs lenovocust_twrp.img (mke2fs -d, no mount needed)
scripts/patch_drm_legacy.py / patch_touch_rotation.py   MTK DRM / portrait touch
scripts/validate.sh                            static checks
tools/sparse2raw/sparse2raw.c                  sparse → raw (the ramdisk has no simg2img)
.github/workflows/build.yml                    full build + both deliverables + Release
.github/workflows/libgui2.yml                  libgui2 only (swap the library without a full rebuild)
.github/workflows/validate.yml                 static checks on every push
```

---

## 10. CI

`Build TWRP TB375FC` is triggered manually (`workflow_dispatch`). Defaults:

| input | default |
|---|---|
| `manifest_url` | `https://github.com/TWRP-Test/platform_manifest_twrp_aosp` |
| `manifest_branch` | `twrp-16.0` |
| `device_path` | `lenovo/tb375fc` |
| `lunch_target` | `twrp_tb375fc-aosp_current-eng` |
| `build_partition` | `vendor_boot` |

Critical step order (getting it wrong makes the two patches fight):

```
Compute build metadata → Free disk space → Set up swap → Install dependencies
→ Setup ccache → Init repo → Repo sync → Drop .repo → Place device tree
→ Patch DRM → Patch touch rotation
→ Patch gui2 with the NF advanced tools page      (nf_gui2_patch.py)
→ Build sparse2raw (arm64)                        (aarch64-linux-gnu-gcc -O2 -static)
→ Apply GUI2 patches                              (patches/*.patch, brand string)
→ Build → Splice official platform ramdisk → Collect artifact
→ Fetch Magisk APK → Pack lenovocust image → Upload artifact
→ Release notes → Publish release
```

Artifacts: `vendor_boot_tb375fc_<UTC>_<sha7>.img` + `lenovocust_twrp.img` (+ a
`*.build_info.txt` with size/md5/sha256). The same files are published to Releases
(tag `twrp-tb375fc-<UTC>`, pre-release).

---

## 11. Static checks

`bash scripts/validate.sh` — 50 assertions covering platform names, kernel generation, crypto
flags, the patch level, fstab hazards (`by-name/system`, `by-name/vendor`, mangled `avb_keys`
tokens) and artifact naming. Runs automatically on every push.

---

## 12. Dead ends (do not retry)

| Attempt | Result |
|---|---|
| Carving `recovery_a`/`recovery_b` out of `lenovocust` (or adding a recovery partition) | LK verifies the recovery public key; we have no private key and Lenovo will not sign → boot refused (see §2.1) |
| Single lz4 stream (`MOVE=true` + `TARGET_NO_RECOVERY=true`) | platform fragment squeezed to 4 B, recovery fragment degraded to AOSP recovery, no boot |
| lz4 legacy as the `type=2` fragment | infinite reboot loop |
| symlink-as-directory + `mount` for resources | infinite reboot loop |
| `fastboot flash lenovocust` | `Bogus chunk size` / `No such file or directory` — always fails |
| the stock package's `lenovocust.img` | only a 98 KB empty sparse; a full flash wipes `/cust/TWRP-1` |
| `fastboot -c firmware-upgrade` / SPFT `Firmware Upgrade` mode | both rewrite the GPT and wipe `/cust`; never use for routine flashing |
| 2099-12-31 as the patch level | the TZ refuses to derive keys, FBE cannot be unlocked; `2299-12` is the usable ceiling |
| **automatic rescue from the init hook (BCB based)** | TWRP clears the BCB first (`clear_bootloader_message`), and FBE init never writes `prompt_and_wipe_data` → both criteria dead, two on-device attempts triggered nothing |
| auto rescue through a `twrp install` shell package page | it only flashes for a moment, cannot stay on screen, and fights gui2 for drawing |
| expecting `twrp print` / `tw_action_text` to paint the screen | `twrp print` flashes once; `tw_action_text` only changes the action bar |
| passing several device arguments to `getevent` | it prints usage and exits — one device per instance |
| freezing recovery with a hard `sleep 10` | the click lands while drawing is paused and the queued page transitions cause the flicker |

> Also: everything on the tablet outside `/cust/TWRP-1` is personal data — when pulling
> resources, only that one directory was copied.

---

## 13. A ROM switch / system update always loses TWRP (fixed procedure)

**Short answer: nothing is preserved by itself — TWRP is lost by design.** Not an image problem:

- every system update writes a **new** `vendor_boot` (platform / dtb / recovery all replaced); on
  A/B devices it is first written to the **inactive** slot, and after the slot switch that slot
  holds the stock vendor_boot;
- differential (incremental) OTAs verify that partitions are stock bytes, so a modified
  `vendor_boot` usually makes the update fail outright;
- `vendor_boot` itself is covered by AVB. Modifying it breaks the verification chain; it only still
  boots because MTK's newer LK tolerates a verification error on an unlocked device
  (`verifiedbootstate=orange`).

**Full ROM-switch procedure on the device (recorded 2026-12-01)**

```
1) Advanced tools → "Install fastboot-style system package": pick the stock image/ directory,
   write it to the OTHER slot (do not reboot)
2) Advanced tools → "Install TWRP": inject TWRP into that slot's vendor_boot (single slot or both)
3) Reboot → TWRP starts (automatically or via a volume key); the Decrypt page will very likely
   report 凭证不正确 (wrong credentials) even without a password
4) Advanced tools → "ROM-switch rescue" → "wipe userdata + metadata and reboot"
   two volume-+ confirmations → format + fsck×2 + feature check + BCB clear → automatic reboot
5) The system boots normally; if the first boot falls back into TWRP (rare), run the rescue /
   repair once more manually
```

**Updating the system version from a PC** (same slots, only platform/dtb change):

1. take `image\vendor_boot.img` from the new firmware package (must be the **same version**
   package, never an older one);
2. splice the image, any of three routes:
   - release build `One-Click.TWRP.Builder.Version.A.bat` (drop `vendor_boot.img` on it, ships its own
     Python, three steps)
   - the repo's `tools/一键生成/一键生成TWRP.bat`
   - `scripts/splice_platform.py`
   The output is `vendor_boot_TWRP-<timestamp>.img`; for a release, rename it
   `vendor_boot_TWRP-TB375FC_ZUX_<system version>.img`;
3. write both slots: `fastboot flash vendor_boot_a …`, `fastboot flash vendor_boot_b …`;
4. `fastboot reboot` back to the system → `adb reboot recovery` (**not** `fastboot reboot recovery`,
   which lands in the stock recovery), then check in TWRP:
   - `getprop ro.build.version.security_patch` / `ro.vendor.build.security_patch` → `2299-12-05`
   - `mount | grep ' /data '` → mounts without a password prompt; if it asks, go to §8.1

Key points:

- **Never reuse an old artifact as the base across versions.** After a platform/dtb generation
  change the base no longer matches (measured: the 1.5.10.123 platform with a ColorOS 16 image
  does not boot).
- Splicing is idempotent: re-running on an already spliced artifact yields the same md5.
- If you only want to keep TWRP and skip the update, do not tap the update — disable auto-update.

Two community approaches for "keep TWRP across updates" (neither is as reliable as re-splicing):

| Approach | How | Risk |
|---|---|---|
| TWRP A/B Retention Script / `twrp-keep` | after the OTA is installed but **before rebooting**, re-patch the image written to the inactive slot, then switch slots | the script must support vendor_boot; a bad patch means a bootloop |
| Write both slots + disable auto-update | keep TWRP in both slots | once a real OTA arrives it is overwritten anyway |

References:

- TWRP FAQ (official OTAs overwrite a custom recovery): <https://twrp.me/faq/officialota.html>
- `twrp-keep` (osm0sis' A/B retention wrapper): <https://magisk.yssn.tech/modules/twrp-keep/>
- AOSP "Vendor boot partitions" (`BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT`, AVB): <https://source.android.com/docs/core/architecture/partitions/vendor-boot-partitions>
