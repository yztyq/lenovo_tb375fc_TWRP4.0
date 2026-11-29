# YARP · TWRP 4.0 device tree — Lenovo 小新 Pad Pro 12.7 2025 (TB375FC)

> 主页品牌串：`YARP Based on TWRP-lenovo-TB375FC-依窗听雨潜构建`
> （YARP = Yet Another Recovery Project，基于 TWRP 4.0 / AOSP 16 恢复环境）

联想小新 Pad Pro 12.7 2025（`ro.boot.hardware=mt8792` / MT6897 天玑 8300）的自制 TWRP。
编译走 `TWRP-Test/platform_manifest_twrp_aosp@twrp-16.0` 的精简清单，GitHub Actions 出包。
**本树只在真机上验证过一套系统：A16 `TB375FC_CN_OPEN_USER_M21.814_A16_ZUXOS_1.5.10.123_ST_260906`。**
A15 的 1.1.04.287 只做过 platform 片尺寸比对，没有整机验证。

---

## 1. 现状（2026-11-30）

| 项目 | 状态 |
|---|---|
| 真机启动 | ✅ 已跑通，能进 TWRP、能挂载、能刷包 |
| 日常补丁级 | **2299-12（`229912`）**，TZ 只打印 `rot 202608 vs Android 229912`，不拒绝，blob md5 不变 |
| 产物 | **两部分**：① `vendor_boot`（官方 platform + dtb 原样 + 自家 TWRP 作 `type=2` 片）② `lenovocust_twrp.img`（`/cust/TWRP-1` 外挂资源） |
| 资源存放 | 全部挂 `/cust/TWRP-1`，不在 vendor_boot 里（64 MiB 装不下） |
| 进阶功能 | 二级菜单 8 项，见 §7 |
| 已知未验证 | OTA 走 `update_engine_sideload` 的路子，真机上还没跑过一次完整包 |

---

## 2. 设备事实（adb / 镜像实测，别猜）

| 项目 | 值 |
|---|---|
| `ro.boot.hardware` | **mt8792** → rc 必须叫 `init.recovery.mt8792.rc` |
| `ro.board.platform` | mt6897（Dimensity 8300） |
| 加密 | `ro.crypto.state=encrypted`、`ro.crypto.type=file` → **只有 FBE，没有 FDE** |
| vendor_boot 分区 | 64 MiB（67,108,864 B），header v4，page 4096 |
| recovery 分区 | **没有** —— recovery 只能活在 vendor_boot 的分片里 |
| vendor_boot 分片 | `type=1` platform 25,914,289 B（官方 260906，222 个 6.1.138 `.ko`）+ `type=2` recovery（TWRP 根，约 30 MB） |
| 分区名（A16） | `vendor_boot_a`=`sdc37`、`vendor_boot_b`=`sdc67`、`boot_a`=`sdc36`、`super`=`sdc79`、`userdata`=`sdc80`、`misc`=`sdc1`、`lenovocust`=`sdc69` |
| `lenovocust` 尺寸 | 314,572,800 B（ext4，挂 `/cust`，rw） |
| 当前系统 | A16 ZUXOS 1.5.10.123_260906，`ro.build.version.security_patch=2026-08-05` |
| `system` / `vendor` | 在 `super` 里（逻辑分区），**不要按名字挂** |

---

## 3. 两部分产物（这是本树最核心的约定）

```
① vendor_boot_tb375fc_<UTC>_<sha7>.img        67,108,864 B
   ├─ type=1 platform : 官方 260906 原片，逐字节不动（first_stage_ramdisk + 222 个 .ko）
   ├─ dtb              : 官方原 dtb，逐字节不动
   └─ type=2 recovery  : 本树 recovery/root 编出来的 TWRP 根文件系统

② lenovocust_twrp.img                          314,572,800 B
   └─ /TWRP-1/{res,extra,vendor,tools}         ← 仓库 cust/TWRP-1/（53.03 MB，65 个文件）
```

- **platform 片和 dtb 永不自造**：官方包里取出来，`scripts/splice_platform.py` 只负责把自家
  recovery 片追加成 `type=2`。bootloader 只按分片表里的 `type` 选片，type 写错等于没做 recovery。
- **TWRP 资源不能进 vendor_boot**：`twres` + `sbin` + `system/bin` 会把 recovery 片从 ~30 MB
  撑到 ~45 MB，加上 platform 就超 64 MiB。所以资源外挂 `/cust/TWRP-1`，
  `recovery/root/lib/modules` 是空的（模块由 platform 片提供）。
- **`/cust/TWRP-1` 不是可选装饰**：vendor_boot 里只有 ramdisk 骨架，字体、主题、overlay 段、
  工具都在这个分区。分区被清 → 进 recovery 是黑屏/默认观感。

---

## 4. 补丁级为什么是 229912

`PLATFORM_SECURITY_PATCH` 直接进 AVB / KeyMint 的校验链：键料绑定 ROM 声明的补丁级与
vbmeta 摘要。把补丁级改成 2099-12-31 这种「未来值」时，TZ 侧会对比
「rot 校验值 vs Android 声明值」，超限就拒绝派生密钥，FBE 解不开、系统起不来。

实测结论（A16 260906）：

- `2299-12`（`229912`）**被接受**：TZ 日志 `rot 202608 vs Android 229912`，只打印不拒绝；
- 团队内部统一把它当**日常主力值**，覆盖段固定用 `tools/overlay_seg_229912.bin`
  （29,313,405 B，`d600504aa430e92271c9ef9a9a2966c4`）；
- 生成的 `vendor_boot` 在真机上每天用，没有出现解不开 / 反复重启。

> 早期 README 写的「绝不做假补丁级、用 ROM 真实值 2025-09-05」是 A15 时代的结论，
> 已不适用于 A16 260906。现在的口径是：**补丁级取 2299-12，platform 与 dtb 逐字节取自官方**。

---

## 5. 用官方包拼一个 vendor_boot（本地）

```sh
# 1) 正常编出 recovery 片（产物不能直接刷）
lunch twrp_tb375fc-aosp_current-eng
mka vendorbootimage          # out/target/product/tb375fc/vendor_boot.img

# 2) 拼回官方 platform 片（type=1 platform / type=2 recovery，按官方分片表重排）
python3 device/lenovo/tb375fc/scripts/splice_platform.py \
  --input    out/target/product/tb375fc/vendor_boot.img \
  --platform device/lenovo/tb375fc/prebuilt/platform_ramdisk.lz4 \
  --output   out/target/product/tb375fc/vendor_boot_TWRP_64MB.img
```

CI 里对应 `Splice official platform ramdisk` 一步，artifact 直接是拼好的整包。

---

## 6. 刷入

**vendor_boot 两个槽都要写**（不然切槽后进不了 recovery；系统升级后默认槽会变）：

```sh
fastboot flash vendor_boot_a vendor_boot_tb375fc_<...>.img
fastboot flash vendor_boot_b vendor_boot_tb375fc_<...>.img
fastboot reboot recovery
```

**`lenovocust` 不能用 fastboot 刷**（实测必败：`Bogus chunk size` / `No such file or directory`）。
正确姿势二选一：

- 进 TWRP → 进阶功能 →「安装 TWRP」（内部会把 `overlay_seg_*.bin` 拼进 vendor_boot 两个槽）；
- 进 TWRP 后
  `dd if=/sdcard/lenovocust_twrp.img of=/dev/block/by-name/lenovocust bs=1M`，
  再 `mount -t ext4 /dev/block/by-name/lenovocust /cust` 确认 `/cust/TWRP-1` 在。

`vbmeta` 不动：只改 vendor_boot 时 bootloader 仍能过校验（`verifiedbootstate=orange` 是解锁态正常表现）。

---

## 7. 进阶功能（二级菜单，8 项）

菜单由 `scripts/nf_gui2_patch.py` 在 CI 里注入 `bootable/recovery/gui2`，运行时脚本在
`recovery/root/system/bin/nf/`。所有流程都走同一个实时滚动日志页（和一键 root 同观感）。

| # | 菜单项 | 行为 |
|---|---|---|
| 1 | **安装 OTA 包** | 选 zip → 校验 `payload.bin` → 扫 manifest 看是否含 `lenovocust/lenvocust`：**含就先 `tar` 备份 `/cust/TWRP-1` 到 `/sdcard`，刷完自动解回**（update_engine 没有跳过分区的开关）→ `update_engine_sideload` 写另一槽，全程实时日志 |
| 2 | **安装线刷系统包** | 选官方 `image/` 目录，**只刷白名单** `super/boot/init_boot/vendor_boot/dtbo/vbmeta*`；`lenovocust` 直接跳过（会清 `/cust`）；顺序固定 `super` → 引导相关 → `vbmeta*`（最大先刷、校验最后）；sparse 镜像由自带 `sparse2raw` 展开 |
| 3 | **安装 TWRP** | 选 A 槽 / B 槽 / 两个槽，条目上标「（当前槽）」；机内拼 `type=2` 片写回，写完回读比对 md5 |
| 4 | **备份分区** | 选 平板内存 / SD 卡 / U 盘，存到 `TWRP/BF<日期时间>/` |
| 5 | **还原分区** | 浏览上述目录，勾选镜像写回 |
| 6 | **关闭所有 Magisk 模组** | 给每个启用中的模组放 `disable` 标记 |
| 7 | **一键 root** | Magisk v31.1 补丁 `init_boot` 并写回；完成后把 `Magisk-v31.1.apk` 释放到 `/sdcard` 让用户自己装（APK **不进仓库**，CI 构建时从官方 Release 现拉） |
| 8 | **导出恢复日志** | 把 `recovery.log` 复制到 `/sdcard` |

菜单可覆盖：`/sdcard/TWRP/nf_menu.conf`，一行一项，格式 `标题|副标题|命令`；
命令写 `@ota/@backup/@restore/@twrp/@stock` 走内置流程，其他字符串当 shell 命令直接跑。

---

## 8. 仓库结构

```
BoardConfig.mk / device.mk / twrp_tb375fc.mk   设备配置（两片结构：MOVE + INCLUDE 必须同时 true）
recovery/root/                                  TWRP ramdisk 源（含 system/bin/nf/*.sh 进阶功能脚本）
cust/TWRP-1/                                    /cust 外挂资源（res / extra / vendor / tools，53 MB）
prebuilt/platform_ramdisk.lz4                   官方 platform 片
prebuilt/dtb                                    官方 dtb
patches/0001-gui2-brand-title.patch             主页品牌串 + 长标题字号回退
scripts/splice_platform.py                      拼 type=2 片
scripts/nf_gui2_patch.py                        注入进阶功能页（8 项菜单）
scripts/pack_lenovocust.sh                      打 lenovocust_twrp.img（mke2fs -d，免挂载）
scripts/patch_drm_legacy.py / patch_touch_rotation.py   MTK DRM / 竖屏触摸
scripts/validate.sh                             静态检查
tools/sparse2raw/sparse2raw.c                   sparse → raw（ramdisk 里没有 simg2img）
.github/workflows/build.yml                     整包构建 + 两个产物 + Release
.github/workflows/libgui2.yml                   只编 libgui2（换库不重编整包）
.github/workflows/validate.yml                  push 时跑静态检查
```

---

## 9. CI

`Build TWRP TB375FC` 手动触发（`workflow_dispatch`），默认参数：

| input | default |
|---|---|
| `manifest_url` | `https://github.com/TWRP-Test/platform_manifest_twrp_aosp` |
| `manifest_branch` | `twrp-16.0` |
| `device_path` | `lenovo/tb375fc` |
| `lunch_target` | `twrp_tb375fc-aosp_current-eng` |
| `build_partition` | `vendor_boot` |

关键步骤顺序（顺序错了会互相打架，尤其两个补丁）：

```
Compute build metadata → Free disk space → Set up swap → Install dependencies
→ Setup ccache → Init repo → Repo sync → Drop .repo → Place device tree
→ Patch DRM → Patch touch rotation
→ Patch gui2 with the NF advanced tools page      (nf_gui2_patch.py)
→ Build sparse2raw (arm64)                        (aarch64-linux-gnu-gcc -O2 -static)
→ Apply GUI2 patches                              (patches/*.patch，品牌串)
→ Build → Splice official platform ramdisk → Collect artifact
→ Fetch Magisk APK → Pack lenovocust image → Upload artifact
→ Release notes → Publish release
```

产物：`vendor_boot_tb375fc_<UTC>_<sha7>.img` + `lenovocust_twrp.img`（+ 尺寸/md5/sha256 的
`*.build_info.txt`），同一份还会发到 Releases（tag `twrp-tb375fc-<UTC>`，pre-release）。

---

## 10. 静态检查

`bash scripts/validate.sh` —— platform 名、内核代次、加密标志、补丁级、fstab 隐患
（`by-name/system`、`by-name/vendor`、被搅坏的 `avb_keys`）、产物命名等 50 条断言，
push 时自动跑。

---

## 11. 走过的死路（别再试）

| 尝试 | 结果 |
|---|---|
| 单 lz4 流（`MOVE=true` + `TARGET_NO_RECOVERY=true`） | platform 片被挤成 4 B，recovery 片退化成 AOSP recovery，进不去 |
| lz4 legacy 当 `type=2` 片 | 无限重启 |
| 软链替目录 + `mount` 挂资源 | 无限重启 |
| `fastboot flash lenovocust` | `Bogus chunk size` / `No such file or directory`，必败 |
| 官方包里的 `lenovocust.img` | 只有 98 KB 的空 sparse，整包线刷会把 `/cust/TWRP-1` 清空 |
| `fastboot -c firmware-upgrade` | 会重写 GPT，别用 |
| 用 2099-12-31 当补丁级 | TZ 拒绝派生密钥，FBE 解不开；`2299-12` 才是可用上限 |

> 另：平板上除 `/cust/TWRP-1` 外的内容属于个人数据，抓取资源时只 pull 这一个目录。
