# YARP · TWRP 4.0 device tree — Lenovo 小新 Pad Pro 12.7 2025 (TB375FC)

**中文** | [English](README_EN.md)

> 主页品牌串：`YARP Based on TWRP-lenovo-TB375FC-倚窗听雨潜 构建`
> （YARP = Yet Another Recovery Project，基于 TWRP 4.0 / AOSP 16 恢复环境）

联想小新 Pad Pro 12.7 2025（`ro.boot.hardware=mt8792` / MT6897 天玑 8300）的自制 TWRP。
编译走 `TWRP-Test/platform_manifest_twrp_aosp@twrp-16.0` 的精简清单，GitHub Actions 出包。
**本树只在真机上验证过一套系统：官方：1.5.10.123、1.5.10.103、1.1.04.287，移植包Color 16。**

---

## 1. 现状（2026-11-30）

| 项目 | 状态 |
|---|---|
| 真机启动 | ✅ 已跑通，能进 TWRP、能挂载、能刷包 |
| 日常补丁级 | **2299-12（`229912`）**，TZ 只打印 `rot 202608 vs Android 229912`，不拒绝，blob md5 不变 |
| 产物 | **两部分**：① `vendor_boot`（官方 platform + dtb 原样 + 自家 TWRP 作 `type=2` 片）② `lenovocust_twrp.img`（`/cust/TWRP-1` 外挂资源） |
| 资源存放 | 全部挂 `/cust/TWRP-1`，不在 vendor_boot 里（64 MiB 装不下） |
| 进阶功能 | 二级菜单 8 项，见 §8 |
| 已知未验证 | 全量包走 `update_engine_sideload` 的路子，真机上还没跑过一次完整包 |

---

## 2. 设计思路：试过两条路，最后落在现在这个结构

### 2.1 失败的那条：从 lenovocust 切出 recovery_a / recovery_b（或新建 recovery 分区）

想法最省事：这块 300 MiB 的分区几乎没用，切出两个槽给 recovery，LK 就能按槽加载，
vendor_boot 换版本时 TWRP 完全不用重做。

卡死的地方：**LK 校验 recovery 分区的公钥**。分区表能改、镜像能写进去，但签名密钥在联想手里，
我们没有私钥，官方也不会给第三方镜像签发。通道一旦按 recovery 槽做校验就直接拒绝启动 ——
折腾半天停在这一步，别的都白做。

结论：这条现在做不成。但只要有人拿到该分区的公钥（或官方愿意签发），思路是成立的，
而且能省掉"每版一包"的重复劳动。

### 2.2 成功的那条：官方 platform + 官方 dtb + 不变的 TWRP overlay

回到 vendor_boot 本身。官方包的分片组成是：

```
官方 platform（每版都变） + 官方 dtb（每版都变） + 官方 recovery 片
```

既然 platform 和 dtb 必须跟着系统版本走，那唯一"不变"的就是 TWRP 自己的 ramdisk。
于是沿用"面具 root 补丁"的思路：只替换 ramdisk 那一段，其余保持官方原样，把它做成 `type=2`
的 recovery 片 —— 每版只换 platform + dtb，TWRP 段原样复用。

紧接着的问题：TWRP overlay 展开后很大，64 MiB 的 vendor_boot 里
（platform 25.9 MiB + TWRP 段）装不下整套。

取舍是**资源外挂**：把不必待在 ramdisk 里的东西（twres 字体主题、extra、vendor、overlay 段、
工具）挪出 vendor_boot，ramdisk 只留骨架。挂哪儿逐个分区筛过：

- `system` / `vendor` 在 `super` 里，OTA 会重写；
- `userdata` 会被用户清、会被恢复出厂格式化；
- `misc`、`nvdata`、`nvcfg` 之类太小，或会被系统写；
- **`lenovocust`（300 MiB，原始内容不到 1 MB，OTA 和常规流程都不动它）** —— 唯一稳定、余量又大的。

最终结构：

```
vendor_boot : 官方 platform + 官方 dtb + TWRP ramdisk 骨架（type=2）
lenovocust  : /cust/TWRP-1 —— 字体主题 / extra / vendor / overlay 段 / 工具（53 MB，占 300 MiB 的一小部分）
```

### 2.3 因此日常只有两个动作

1. **第一次（或整包线刷之后）**：用 SP Flash Tool V6 把 `lenovocust_twrp.img` 写进
   `lenovocust` 分区，vendor_boot 两个槽一起刷（步骤见 §7.2）。资源到位，TWRP 才算完整。
2. **以后每次系统更新**：拿该版本的官方 `vendor_boot`，跑一键补丁脚本（PC 侧
   `patch_ota_vendor_boot.sh`，机内 `nf_vb_patch.sh`），把 TWRP 段拼进新包、刷两个槽即可。

一句话：**每版只重做 vendor_boot，`/cust/TWRP-1` 一次写好后长期复用。**

---

## 3. 设备事实（adb / 镜像实测，别猜）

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

## 4. 两部分产物（这是本树最核心的约定）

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

## 5. 补丁级为什么是 229912

`PLATFORM_SECURITY_PATCH` 直接进 AVB / KeyMint 的校验链：键料绑定 ROM 声明的补丁级与
vbmeta 摘要。把补丁级改成 2099-12-31 这种「未来值」时，TZ 侧会对比
「rot 校验值 vs Android 声明值」，超限就拒绝派生密钥，FBE 解不开、系统起不来。

实测结论（A16 260906）：

- `2299-12`（`229912`）**被接受**：TZ 日志 `rot 202608 vs Android 229912`，只打印不拒绝；
- 覆盖段原来固定用 `tools/overlay_seg_229912.bin`（29,313,405 B）；
  新流程已改成直接复制当前 `vendor_boot` 的 recovery 段，仓库里已移除该文件；
- 生成的 `vendor_boot` 在真机上每天用，没有出现解不开 / 反复重启。

> 早期 README 写的「绝不做假补丁级、用 ROM 真实值 2025-09-05」是 A15 时代的结论，
> 已不适用于 A16 260906。现在的口径是：**补丁级取 2299-12，platform 与 dtb 逐字节取自官方**。

---

## 6. 用官方包拼一个 vendor_boot（本地）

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

## 7. 刷入（只有两条路：SP Flash Tool V6 / adb + root）

先说结论：**本机没有可用的 fastboot 流程**（bootloader 不接受常规 fastboot 写分区），
所以别再照着 fastboot 命令折腾。往下只有 A、B 两条路，任选其一即可。

### 7.1 准备两个镜像

| 文件 | 写到哪里 |
|---|---|
| `vendor_boot_tb375fc_<UTC>_<sha7>.img`（67,108,864 B） | `vendor_boot_a` **和** `vendor_boot_b`（两个槽都要） |
| `lenovocust_twrp.img`（314,572,800 B） | `lenovocust`（里面就是 `/cust/TWRP-1`） |

> 两个槽都写是必须的：系统 OTA / 切槽后默认槽会变，只写一个槽等于下次进恢复就黑屏。

**先备份再动手（推荐，两条路都用）**：刷之前把现在能进恢复的那三个分区留一份。

```sh
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_a of=/sdcard/vb_a_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_b of=/sdcard/vb_b_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/lenovocust  of=/sdcard/cust_orig.img bs=1M'
```

### 7.2 方式 A：SP Flash Tool V6（Windows，官方工具包）

**前置**

1. 解压官方工具包 `TB375FC_ZUX_1.5.10.123_260906_Tool`，里面有 `SPFlashToolV6`、
   `image\` 和 `image\download_agent\{DA_BR.bin, flash.xml, flash.xsd}`。
2. 装 MTK USB VCOM 驱动（包里的 Driver 目录）。装好后设备管理器里应出现
   `MediaTek USB Port (COMx)`，没有这个驱动后面一定连不上。
3. 平板电量 ≥ 50%。

**步骤**

1. **替换镜像**：把官方 `image\` 里的 `vendor_boot` 镜像换成我们 CI 的
   `vendor_boot_tb375fc_<...>.img`，`lenovocust` 镜像换成 `lenovocust_twrp.img`
   （改名成工具包里的原名，原始文件先另存一份）。
2. 运行 `SPFlashToolV6.exe` → 选择 **Download XML** 模式 → 指向
   `image\download_agent\flash.xml`（不要选 scatter 旧模式）。
3. 在分区列表里只勾 **`vendor_boot`（含 A/B 两条记录）** 和 **`lenovocust`**，
   其余全部取消；下载模式选 **Download Only**
   —— 千万别用 `Firmware Upgrade`，它会重写 GPT、清掉 `/cust`。
4. 平板**关机**，不要插线；点 **Download**，然后按住**音量键**再插 USB。
   出现红色进度条即开始写入，等它走到 100% 并提示完成。
5. 拔线，长按电源 10 秒开机；想直接进恢复就开机时按音量键，或进系统后用
   `adb reboot recovery`。

**注意**

- 只勾这两个分区时 `userdata` 不会被碰，系统数据保留。
- 只刷 `vendor_boot` 而不刷 `lenovocust` 的话，`/cust/TWRP-1` 里如果没有资源，
  进恢复会是黑屏/默认配色 —— 两者要成对刷。
- `vbmeta` 不要动：只改 vendor_boot 时 bootloader 仍能过校验
  （`verifiedbootstate=orange` 是解锁态的正常表现）。

### 7.3 方式 B：adb（需要 root）

**前置**：系统已 root，且 `adb shell su -c id` 返回 `uid=0(root)`。

```sh
# 0) 确认分区节点名字（写错分区等于毁数据，先看一眼）
adb shell su -c 'ls -l /dev/block/by-name | grep -E "vendor_boot|lenovocust"'

# 1) 推镜像
adb push vendor_boot_tb375fc_<UTC>_<sha7>.img /data/local/tmp/vb.img
adb push lenovocust_twrp.img                   /data/local/tmp/cust.img

# 2) vendor_boot：两个槽都写（当前槽在运行时只用 boot.img，写 vendor_boot 不影响正在跑的系统）
adb shell su -c 'dd if=/data/local/tmp/vb.img of=/dev/block/by-name/vendor_boot_a bs=1M conv=fsync'
adb shell su -c 'dd if=/data/local/tmp/vb.img of=/dev/block/by-name/vendor_boot_b bs=1M conv=fsync'

# 3) lenovocust：先卸载 /cust 再整分区写（314,572,800 B = 300 MiB）
adb shell su -c 'umount /cust; dd if=/data/local/tmp/cust.img of=/dev/block/by-name/lenovocust bs=1M conv=fsync'

# 4) 回读校验（必须和源文件 md5 一致，否则别重启）
adb shell su -c 'md5sum /data/local/tmp/vb.img /data/local/tmp/cust.img'
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_a bs=1M count=64 | md5sum'
adb shell su -c 'dd if=/dev/block/by-name/lenovocust     bs=1M count=300 | md5sum'

# 5) 进恢复
adb reboot recovery
```

**注意**

- `dd` 是裸写块设备，分区名写错没有后悔药；第 0 步的 `ls` 必须看。
- 写 `lenovocust` 前一定要 `umount /cust`，挂着写会得到半坏的 ext4。
- 这套只适用于已经解锁 + 已 root 的机器；没 root 就先在恢复里用「一键 root」把
  `init_boot` 打上，再回到系统做 adb 写入。

### 7.4 刷完自检

1. 主页标题应为 `YARP Based on TWRP-lenovo-TB375FC-倚窗听雨潜 构建`；
2. 进阶功能 →「安装 TWRP」里能看到「（当前槽）」标注；
3. `adb shell ls /cust/TWRP-1` 应列出 `res extra vendor tools`；
4. 若进了恢复但界面是默认配色/黑屏 → 说明 `/cust/TWRP-1` 没刷上，补刷
   `lenovocust_twrp.img`；
5. 若开机直接回系统（不进恢复）→ vendor_boot 没写对（槽写错 / 分片表坏），
   用 7.5 的方式回退后重刷。

### 7.5 回退

- **推荐**：用 7.1 备份出来的 `vb_a_orig.img` / `vb_b_orig.img` / `cust_orig.img`
  按 7.3 的方式 dd 回去。
- **兜底**：官方整包走一次 SP Flash Tool（`Firmware Upgrade` 模式可完全还原，
  但会重写 GPT 并清空 `/cust`，之后要重新刷 `lenovocust_twrp.img`）。

## 8. 进阶功能（二级菜单，8 项）

菜单由 `scripts/nf_gui2_patch.py` 在 CI 里注入 `bootable/recovery/gui2`，运行时脚本在
`recovery/root/system/bin/nf/`。所有流程都走同一个实时滚动日志页（和一键 root 同观感）。

| # | 菜单项 | 行为 |
|---|---|---|
| 1 | **安装全量包** | 选 zip → 校验 `payload.bin` → 扫 manifest 看是否含 `lenovocust/lenvocust`：**含就先 `tar` 备份 `/cust/TWRP-1` 到 `/sdcard`，刷完自动解回**（update_engine 没有跳过分区的开关）→ `update_engine_sideload` 写另一槽，全程实时日志 |
| 2 | **安装线刷系统包** | 选官方 `image/` 目录，**写到另一个槽**（`_a`↔`_b`，不写当前槽）：`super` 整写共用分区，其余分区带目标槽后缀写入；写完把 active 切到那个槽但**不重启**，重启前先用“安装 TWRP”把 TWRP 装到该槽；`lenovocust/userdata/efuse/lenovoraw` 拒绝写入；sparse 镜像由自带 `sparse2raw` 展开 |
| 3 | **安装 TWRP** | 选 A 槽 / B 槽 / 两个槽，**注入式重打包**：以目标槽的 `vendor_boot` 为底（header / platform / dtb 原样保留），只把 recovery 段换成当前正在跑的 TWRP ramdisk，重算 `vendor_ramdisk_size`、重建 ramdisk 表、页对齐并补到 64 MiB，校验通过才写；不再用 overlay 段打补丁；写完回读比对 md5 |
| 4 | **换 ROM 救援** | 换 ROM 后 data 解不开、卡在 `prompt_and_wipe_data`（Factory data reset）页时用：页面里可选 **status 只看状态 / 只清 metadata / 清 userdata + metadata + BCB 后重启**；清的是实体分区，**不可恢复**，比 TWRP 的 Format Data 更彻底 |
| 5 | **备份分区** | 选 平板内存 / SD 卡 / U 盘，存到 `TWRP/BF<日期时间>/` |
| 6 | **还原分区** | 浏览上述目录，勾选镜像写回 |
| 7 | **关闭所有 Magisk 模组** | 给每个启用中的模组放 `disable` 标记 |
| 8 | **一键 root** | Magisk v31.1 补丁 `init_boot` 并写回；完成后把 `Magisk-v31.1.apk` 释放到 `/sdcard` 让用户自己装（APK **不进仓库**，CI 构建时从官方 Release 现拉） |
| 9 | **导出恢复日志** | 把 `recovery.log` 复制到 `/sdcard` |

### 换 ROM 救援（nf_rescue.sh）

换 ROM 后卡在 AOSP recovery 的 `prompt_and_wipe_data`（Factory data reset）页，根因是 FBE 的
DE/CE 密钥对不上当前 ROM 的 KeyMint/TEE（`INVALID_KEY_BLOB` -33 / `KEY_REQUIRES_UPGRADE` -62），
metadata 里的 `keymaster_key_blob` unwrap 失败；连续启动失败后 init 往 misc 的 BCB 写
`boot-recovery --prompt_and_wipe_data`，于是每次重启都被踢回清数据页。

子命令：`nf_rescue.sh status`（只读：打印 BCB 内容、userdata/metadata 分区与文件系统、/data 是否可解）、
`clearmeta`（只清 metadata，userdata 保留）、`wipe [--no-reboot]`（清 userdata + metadata + BCB 后重启）。
逻辑：先 `nf_setrw` 清只读标志、解挂，按原文件系统 `make_f2fs`/`mke2fs` 重新格式化，
mkfs 不可用时退回清零头部 64 MiB；最后把 misc 前 1088 B 写零抹掉 BCB 指令。


菜单可覆盖：`/sdcard/TWRP/nf_menu.conf`，一行一项，格式 `标题|副标题|命令`；
命令写 `@ota/@backup/@restore/@twrp/@stock` 走内置流程，其他字符串当 shell 命令直接跑。

---

## 9. 仓库结构

```
BoardConfig.mk / device.mk / twrp_tb375fc.mk   设备配置（两片结构：MOVE + INCLUDE 必须同时 true）
recovery/root/                                  TWRP ramdisk 源（含 system/bin/nf/*.sh 进阶功能脚本）
cust/TWRP-1/                                    /cust 外挂资源（res / extra / vendor / tools，53 MB）
prebuilt/platform_ramdisk.lz4                   官方 platform 片
prebuilt/dtb                                    官方 dtb
scripts/nf_gui2_patch.py（品牌串）             主页标题 YARP Based on TWRP-lenovo-TB375FC-倚窗听雨潜 构建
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

## 10. CI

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

## 11. 静态检查

`bash scripts/validate.sh` —— platform 名、内核代次、加密标志、补丁级、fstab 隐患
（`by-name/system`、`by-name/vendor`、被搅坏的 `avb_keys`）、产物命名等 50 条断言，
push 时自动跑。

---

## 12. 走过的死路（别再试）

| 尝试 | 结果 |
|---|---|
| 从 `lenovocust` 切 `recovery_a`/`recovery_b`（或新建 recovery 分区） | LK 校验 recovery 公钥，我们无私钥、官方不签发 → 拒绝启动（详见 §2.1） |
| 单 lz4 流（`MOVE=true` + `TARGET_NO_RECOVERY=true`） | platform 片被挤成 4 B，recovery 片退化成 AOSP recovery，进不去 |
| lz4 legacy 当 `type=2` 片 | 无限重启 |
| 软链替目录 + `mount` 挂资源 | 无限重启 |
| `fastboot flash lenovocust` | `Bogus chunk size` / `No such file or directory`，必败 |
| 官方包里的 `lenovocust.img` | 只有 98 KB 的空 sparse，整包线刷会把 `/cust/TWRP-1` 清空 |
| `fastboot -c firmware-upgrade` / SPFT 的 `Firmware Upgrade` 模式 | 都会重写 GPT 并清 `/cust`，日常刷别用 |
| 用 2099-12-31 当补丁级 | TZ 拒绝派生密钥，FBE 解不开；`2299-12` 才是可用上限 |

> 另：平板上除 `/cust/TWRP-1` 外的内容属于个人数据，抓取资源时只 pull 这一个目录。

## 13. 系统更新后 TWRP 会丢（固定重刷流程）

**结论：不会自动保留，默认必丢。** 这不是镜像本身有问题，是机制决定的：

- 每次系统更新都会写入**新的** `vendor_boot`（platform / dtb / recovery 三片全部换代），A/B 设备还会先写到**非活动槽**，重启切槽后那边就是原厂 vendor_boot
- 差分（增量）OTA 会校验分区是否为原厂字节，改过 `vendor_boot` 的机器通常直接更新失败
- `vendor_boot` 本身受 AVB 保护；改了它就是破坏验证链，只是 MTK 新世代 LK 在解锁（`verifiedbootstate=orange`）时容忍 verification error，才表现为"还能开机"

所以更新完必须**用新包的 vendor_boot 重新拼一份、再刷一次**。流程固定四步：

1. 从新固件包取 `image\vendor_boot.img`（必须是**同一版本**的包，别拿旧包凑）
2. 用本树的脚本（或本地 `一键生成TWRP.bat`）把官方 platform + dtb + TWRP overlay 拼成新的 `vendor_boot_TWRP-<时间戳>.img`
3. 两个槽都写（`vendor_boot_a` / `vendor_boot_b`）：`fastboot flash vendor_boot_a …`、`fastboot flash vendor_boot_b …`
4. `fastboot reboot recovery`，进 TWRP 后自检：
   - `getprop ro.build.version.security_patch` / `ro.vendor.build.security_patch` → 都是 `2299-12-05`
   - `mount | grep ' /data '` → 能挂上（不弹密码）

要点：

- **不要拿旧产物当底料跨版本用**。platform/dtb 换代后底座不匹配（实测：1.5.10.123 的 platform 套 ColorOS 16 的镜像起不来）
- 拼包是幂等的：拿已经拼好的产物当底料重跑，产物 md5 不变
- 只想保住 TWRP、暂时不想更新 → 别点系统更新，顺手关掉自动更新

社区上另外两种"更新后保留"的思路，供参考（都不如手动重拼稳）：

| 方案 | 做法 | 风险 |
|---|---|---|
| TWRP A/B Retention Script / `twrp-keep` | OTA 下载安装完**先别重启**，用脚本给非活动槽新写入的镜像重打一遍 TWRP，再切槽 | 脚本要支持 vendor_boot 场景；打歪直接 bootloop |
| 双槽都写 + 关自动更新 | 保持两槽都是 TWRP | 一旦真收到 OTA，仍会被覆盖 |

参考：

- TWRP 官方 FAQ（官方 OTA 会用原厂 recovery 覆盖自定义 recovery）：<https://twrp.me/faq/officialota.html>
- `twrp-keep`（osm0sis 的 A/B Retention 脚本封装）：<https://magisk.yssn.tech/modules/twrp-keep/>
- AOSP《供应商启动分区》（recovery 片 / `BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT`、AVB 保护）：<https://source.android.com/docs/core/architecture/partitions/vendor-boot-partitions>
