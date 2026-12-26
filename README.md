# YARP · TWRP 4.0 device tree — Lenovo 小新 Pad Pro 12.7 2025 (TB375FC)

**中文** | [English](README_EN.md)

> 主页品牌串：`YARP Based on TWRP-lenovo-TB375FC`
> （YARP = Yet Another Recovery Project，基于 TWRP 4.0 / AOSP 16 恢复环境）
>
> 发布包（2026-12-25，第三版）：[Release `twrp-tb375fc-v4.0-20261225`](https://github.com/yztyq/lenovo_tb375fc_TWRP4.0/releases/tag/twrp-tb375fc-v4.0-20261225) —— 生成器 C1 + 免 root 安装器；上一版的三份成品镜像仍在 `twrp-tb375fc-c1-20261202-0114`，见 §1.1

联想小新 Pad Pro 12.7 2025（`ro.boot.hardware=mt8792` / MT6897 天玑 8300）的自制 TWRP。
编译走 `TWRP-Test/platform_manifest_twrp_aosp@twrp-16.0` 的精简清单，GitHub Actions 出包。
**本树只在真机上验证过一套系统：官方 1.5.10.123、1.5.10.103、1.1.04.287，移植包 Color 16。**

---

## 1. 现状（2026-12-25）

| 项目 | 状态 |
|---|---|
| 真机启动 | ✅ 已跑通，能进 TWRP、能挂载、能刷包 |
| 日常补丁级 | 生成器产出的段内固定为假值 **`2299-12-05`**；进 TWRP 点「进阶功能 → 修复密码凭证不正确」按系统真实值改写（本机实测落到 `2026-11-01`，见 §8.2）。TZ 侧对 `229912` 只打印 `rot 202608 vs Android 229912`，不拒绝 |
| 产物 | **两部分**：① `vendor_boot`（官方 platform + dtb 原样 + 自家 TWRP 作 `type=2` 片）② `lenovocust_twrp.img`（`/cust/TWRP-1` 外挂资源） |
| 资源存放 | 全部挂 `/cust/TWRP-1`，不在 vendor_boot 里（64 MiB 装不下） |
| 进阶功能 | 二级菜单 **10 项、宽屏两栏**（第三版把原来的一栏改两栏，一屏看完不用滑），见 §8 |
| 支持型号 | TB375FC（小新 Pad Pro 12.7 2025）与 **TB373FU（联想昭阳 K12）**，生成器里手选，见 §1.2 |
| 换 ROM 救援 | **2026-12-01 起改为"手动触发"**：init 钩子（`bootcheck`）只检查、只打印一句提示，**不再自动清盘、也不再判 BCB**（原因见 §8.1 与 §12） |
| GUI 闪屏 | ✅ 已修：`nf_splash_hold.sh` 不再硬冻 10 秒，检测到界面作业启动即解冻（实测 0.9 s） |
| 已验证场景 | ① 换 ROM → data 解不开（`凭证不正确`）→「换 ROM 救援」→ 自动重启 → 正常进系统（2026-12-01）；② 第三方 ROM 下点「修复密码凭证不正确」，段内补丁级改成系统真实值、`/data` 与 `/sdcard` 正常挂载（2026-12-25 实录） |
| 已知未验证 | 全量包走 `update_engine_sideload` 的完整流程，真机上还没跑过一次完整包 |
| 发布包 | ✅ 第三版（2026-12-25）：生成器 `One-Click.TWRP.Builder.Version.C1` + 安装器 `TB375FC.TWRP.Installer.ADB`，见 §1.1 |
| 安装工具 | 免 root 全自动：系统 → fastbootd → 刷 vendor_boot → 回系统再 `adb reboot recovery` → 增量更新 `/TWRP-1` → 重启；全程 2～3 分钟 |

### 1.1 发布包：两个附件（第三版不再放成品镜像）

下载：<https://github.com/yztyq/lenovo_tb375fc_TWRP4.0/releases/tag/twrp-tb375fc-v4.0-20261225>
（tag `twrp-tb375fc-v4.0-20261225`，附件 2 个）

| 附件 | 大小 / MD5 | 作用 |
|---|---|---|
| `One-Click.TWRP.Builder.Version.C1_20261225.zip` | 43,280,863 B / `D862662477DA02768048D3FAA04FFA2B` | 生成器。官方 `vendor_boot.img` → 64 MiB 可刷镜像；自带 Python 3.13 + lz4/zstandard，解压即用；选 1 出 TB375FC，选 2 出 TB373FU |
| `TB375FC.TWRP.Installer.ADB.rar` | 68,321,797 B / `3288084E286F8A3A67512F9B430A85A9` | 免 root 全自动安装器。`无root安装.bat` 跑完「刷 vendor_boot → 进 TWRP → 增量更新 /TWRP-1 → 回系统」；包内带 `lenovocust_twrp.img`（314,572,800 B，进 `镜像\` 与 SP Flash 都用它）和 `导出vendor_boot.bat` |

内置的 TWRP 段（C1 生成器里那一份，也是安装器资源目录的来源）：31,951,403 B，md5
`5ada842342919cea3679a73ca98f79c0`，CI `cf0b22f`（2026-12-25 编译），段内含全部 14 个 nf 脚本。

**第三版不再提供拼好的成品镜像。** 上一版的三份 ZUX 成品仍在第二版 Release
（`twrp-tb375fc-c1-20261202-0114`）可下，但外壳对应的是旧系统版本；建议直接用生成器拿本机官方
`vendor_boot.img` 现拼一份，跟当前系统完全一致。

用法顺序：

1. 解压生成器 zip，把本机固件里的 `image\vendor_boot.img` 放进 `vendor_boot\`（或直接拖到 bat 上）；
2. 双击 `一键生成TWRP.bat`，按提示选型号：TB375FC 选 1，TB373FU 选 2；
3. 产物 `vendor_boot_TWRP-<时间戳>.img`，22 项自校验 + 拆包复验全过才落盘；
4. 解开安装器 rar，把上一步的镜像放进 `镜像\`（`lenovocust_twrp.img` 包内已带，不用另外找）；
5. 双击 `无root安装.bat`，2～3 分钟走完，最后问要不要进 TWRP。

> 生成器产出的 md5 取决于 base：拿设备提取的 `vendor_boot.img`（platform 26,496,720 B）拼出
> `1587b95b1799f08146be8e24a01a37f9`，拿 CI 原图（platform 25,863,198 B）拼出
> `43987831082215a156b331565de095af`。两者段与 dtb 一致，都能正常启动，不必在意 md5 不同。

### 1.2 两个型号：TB375FC 与 TB373FU

同一颗芯片（mt8792 / MT6897），差别只在屏幕触摸 IC：TB373FU 用 Novatek。platform 与 dtb 通用，
触摸固件不能通用。生成器里手选，**程序不会自动识别**：

| 选型 | 型号 | 生成时注入 |
|---|---|---|
| 1（默认） | TB375FC 小新 Pad Pro 12.7 2025 | 不注入任何触摸补丁 |
| 2 | TB373FU 联想昭阳 K12 | 替换 4 份原厂 Novatek 触摸固件，加 `lib/modules/nt36532.ko`，启动前 `insmod` |

选错的表现是能进 TWRP、但触摸完全没反应（选 1 出的包刷到 K12 上就是这个结果）。
没有 TB373FU 的原厂 `vendor_boot.img`，所以该型号仍用同版本 TB375FC 官方包的 platform/dtb，
只在段内补齐触摸固件与模块；两种型号不共存于同一镜像。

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
（platform 25.9 MiB + TWRP 段 ~31 MiB）装不下整套。

取舍一开始是**资源外挂**：把不必待在 ramdisk 里的东西挪出
vendor_boot，ramdisk 只留骨架。挂哪儿逐个分区筛过：

- `system` / `vendor` 在 `super` 里，OTA 会重写；
- `userdata` 会被用户清、会被恢复出厂格式化；
- `misc`、`nvdata`、`nvcfg` 之类太小，或会被系统写；
- **`lenovocust`（300 MiB，原始内容不到 1 MB，OTA 和常规流程都不动它）** —— 唯一稳定、余量又大的。

最终结构：

```
vendor_boot : 官方 platform + 官方 dtb + TWRP ramdisk 骨架（type=2）
lenovocust  : /cust/TWRP-1/tools —— Magisk APK、patch_ota.sh、overlay 段（~32 MB，占 300 MiB 的一小部分）
```

> 2026-12-25 复核后收窄：字体、`vendor/`（触控固件 / TEE-keymint 库 / thh TA）、nf 脚本**不在** cust，
> 它们唯一的一份在 vendor_boot 的 recovery 段里（`recovery/root/`）；cust 里原先那份副本
> 逐字节与 ramdisk 相同、且没有任何加载方，已删除。详见 §2.4。

### 2.3 因此日常只有两个动作

1. **第一次（或整包线刷之后）**：把 `lenovocust_twrp.img` 写进 `lenovocust` 分区，
   `vendor_boot` 两个槽一起刷（步骤见 §7）。资源到位，TWRP 才算完整。
2. **以后每次系统更新**：拿该版本的官方 `vendor_boot`，跑一键生成（PC 侧发布版
   发布包里的 `一键生成TWRP.bat`（C1，按型号选 1 / 2）或仓库 `tools/一键生成/一键生成TWRP.bat`，机内 `nf_vb_patch.sh`），
   把 TWRP 段拼进新包、刷两个槽即可。

一句话：**每版只重做 vendor_boot，`/cust/TWRP-1` 一次写好后长期复用。**

### 2.4 改了 nf 脚本之后，要同步两处

```
① 唯一来源：recovery/root/system/bin/nf/*.sh（打进 vendor_boot 的 recovery 段）
② 本地一键生成：_src\nf_*.sh  →  跑 一键生成TWRP.bat  →  出 vendor_boot_TWRP-<时间戳>.img + 资源\twrp_seg_<时间戳>.bin
③ lenovocust（可更换 overlay 段）：tools/merge_lenovocust.sh <旧cust.img> <新段.bin> <忽略> <输出cust.img>
   （把新段写成 /TWRP-1/tools/overlay_seg_<尺寸>.bin，再 e2fsck -fn 过一遍）
```

**cust 里不再有 nf 脚本副本**（2026-12-25 起）：`recovery` 二进制里没有任何 `/cust` overlay 逻辑，
`/cust/TWRP-1/extra/system/bin/nf` 那份从来没被加载过，改它不会影响设备。想改脚本只改
`recovery/root/system/bin/nf/`，等 CI 出包后刷 vendor_boot 即可。

---

## 3. 设备事实（adb / 镜像实测，别猜）

| 项目 | 值 |
|---|---|
| `ro.boot.hardware` | **mt8792** → rc 必须叫 `init.recovery.mt8792.rc` |
| `ro.board.platform` | mt6897（Dimensity 8300） |
| 加密 | `ro.crypto.state=encrypted`、`ro.crypto.type=file` → **只有 FBE，没有 FDE** |
| vendor_boot 分区 | 64 MiB（67,108,864 B），header v4，page 4096 |
| recovery 分区 | **没有** —— recovery 只能活在 vendor_boot 的分片里 |
| vendor_boot 分片 | `type=1` platform 25,914,289 B（官方 260906，222 个 6.1.138 `.ko`）+ `type=2` recovery（TWRP 根，约 31 MB） |
| 分区名（A16） | `vendor_boot_a`=`sdc37`、`vendor_boot_b`=`sdc67`、`boot_a`=`sdc36`、`super`=`sdc79`、`userdata`=`sdc80`、`metadata`=`sdc16`、`misc`=`sdc1`、`lenovocust`=`sdc69` |
| `lenovocust` 尺寸 | 314,572,800 B（ext4，挂 `/cust`，rw） |
| `metadata` 尺寸 | 77,561,856 B（f2fs，挂 `/metadata`，存 `keymaster_key_blob`） |
| `misc` / BCB | 524,288 B，BCB 取前 1088 B（`boot-recovery --prompt_and_wipe_data` 写在这里） |
| 当前系统 | A16 ZUXOS 1.5.10.123_260906，`ro.build.version.security_patch=2026-08-05` |
| `system` / `vendor` | 在 `super` 里（逻辑分区），**不要按名字挂** |
| 没有 `cache` 分区 | 别照着老教程 `--wipe cache` |

---

## 4. 两部分产物（这是本树最核心的约定）

```
① vendor_boot_TWRP-<YYYYMMDD-HHMMSS>.img       67,108,864 B   （CI 产物叫 vendor_boot_tb375fc_<UTC>_<sha7>.img）
   ├─ type=1 platform : 官方原片，逐字节不动（first_stage_ramdisk + 222 个 .ko）
   ├─ dtb              : 官方原 dtb，逐字节不动
   └─ type=2 recovery  : 本树 recovery/root 编出来的 TWRP 根文件系统（强制用最新编译段 + 注入本地 nf 脚本）

② lenovocust-<YYYYMMDD-HHMM>.img               314,572,800 B   （CI 产物叫 lenovocust_twrp.img）
   └─ /TWRP-1/tools                             ← 仓库 cust/TWRP-1/tools/（overlay 段 + Magisk APK + patch_ota.sh）
```

- **platform 片和 dtb 永不自造**：官方包里取出来，`scripts/splice_platform.py` 只负责把自家
  recovery 片追加成 `type=2`。bootloader 只按分片表里的 `type` 选片，type 写错等于没做 recovery。
- **TWRP 资源不能进 vendor_boot**：`twres` + `sbin` + `system/bin` 会把 recovery 片从 ~31 MB
  撑到 ~45 MB，加上 platform 就超 64 MiB。所以资源外挂 `/cust/TWRP-1`，
  `recovery/root/lib/modules` 是空的（模块由 platform 片提供）。
- **`/cust/TWRP-1` 不是可选装饰**：vendor_boot 里只有 ramdisk 骨架，字体、主题、overlay 段、
  工具都在这个分区。分区被清 → 进 recovery 是黑屏/默认观感。
- **发布时的文件名**：`vendor_boot_TWRP-TB375FC_ZUX_<系统版本>.img`，版本号写外壳取自哪版官方包
  （如 `1.5.10.123`），一眼看出配哪版系统；内部仍是上面 ① 的三片结构，只是改了个可读名字。

---

## 5. 补丁级：段内固定 `2299-12-05`，运行期同步成系统真实值

`PLATFORM_SECURITY_PATCH` 直接进 AVB / KeyMint 的校验链：键料绑定 ROM 声明的补丁级与
vbmeta 摘要。把补丁级改成 2099-12-31 这种「未来值」时，TZ 侧会对比
「rot 校验值 vs Android 声明值」，超限就拒绝派生密钥，FBE 解不开、系统起不来。

生成器打出来的段里，这两行是**刻意写死的假值 `2299-12-05`**：

- TZ 侧对 `2299-12`（`229912`）是接受的：日志 `rot 202608 vs Android 229912`，只打印不拒绝，
  blob md5 也不变，所以官方系统下这份段能起、能解 data；
- 但 `2299-12-05` 毕竟高于多数 ROM 的真实补丁级，KeyMint 把它当**回滚保护**的输入：设备记录的
  补丁级比它低时密钥派生不出来 —— 表现就是进 TWRP 后 Decrypt 页「凭据不正确，请重试」，
  `/data` 挂不上。第三方 ROM（国际版、各种移植包）基本都会撞上，官方系统多数不撞。

所以补丁级不是一个固定值，而是**运行期对齐**：进 TWRP → 进阶功能 →「修复密码凭证不正确」
（§8.2，`nf_plsync.sh`），脚本读系统 `build.prop` / `vendor/build.prop` 的真实值，改掉段内
`prop.default` 那两行、zstd 重压、重拼 vendor_boot、回读 md5 后自动重启。本机实测（2026-12-25）：
改完 `ro.build.version.security_patch` 与 `ro.vendor.build.security_patch` 都是 `2026-11-01`，
`/data` 挂在 `dm-13`（f2fs rw），`/sdcard` 可读。

其他几条口径：

- 段不再靠固定的 `tools/overlay_seg_229912.bin`（该文件已从仓库移除）：新流程直接复制
  当前 `vendor_boot` 的 recovery 段，再注入本地 `nf_*.sh`。仓库 `cust/TWRP-1/tools/` 里那份
  `overlay_seg_229912.bin`（31,951,403 B，md5 `5ada842342919cea3679a73ca98f79c0`）是外挂资源段，
  与生成器内置的那一份一致；
- 本地 `资源\overlay_seg.bin` 只当"base 段解不开"的兜底（旁边 `overlay_seg.来源.txt` 记着 md5
  与来源）：刷新材料时它会跟着新的 CI 产物更新，**但打包出来的带补丁段不再写回它**，
  而是单独落盘成 `资源\twrp_seg_<时间戳>.bin` —— 免得回落位混进本地补丁，产出的包看不出是上代段；
- 每次重刷生成器出的镜像，补丁级都会回到 `2299-12-05`，进 TWRP 再点一次就行；两个槽各算各的，
  切到另一个槽启动要在那个槽再做一次；
- 生成的 `vendor_boot` 在真机上每天用，没有出现解不开 / 反复重启。

> 早期 README 写的「绝不做假补丁级、用 ROM 真实值 2025-09-05」是 A15 时代的结论，
> 已不适用于 A16 260906。现在的口径是：**段内取假值 2299-12-05，运行期按系统真实值同步；
> platform 与 dtb 逐字节取自官方**。

---

## 6. 拼包（两条路：CI 出包 / 本地一键生成）

### 6.1 CI（推荐给"只换系统版本"）

CI 里 `Splice official platform ramdisk` 一步就是 `scripts/splice_platform.py`，
artifact 直接是拼好的整包（§10）。

### 6.2 本地（改了脚本、只想重出包时用）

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

Windows 侧等价工具是 `tools/一键生成/`：

| 文件 | 作用 |
|---|---|
| `一键生成TWRP.bat <官方 vendor_boot.img 或 image 目录>` | 打包入口：材料检查 → 抽最新段 → 生成 → 复验 |
| `refresh_all.py` | 刷新材料（清旧 → 解压最新 CI zip → 抽段 → 体检 → 同步 `nf_lib`），`--check` 只查不动 |
| `make_twrp_vendor_boot.py` | 组装 vendor_boot（platform/dtb 逐字节照搬，段强制最新，注入本地 nf 脚本） |
| `verify_twrp_image.py` | 成品复验闸门（22 项，缺一项直接判失败） |

### 6.3 重打 lenovocust（段或脚本变了才需要）

```sh
bash tools/merge_lenovocust.sh <旧 lenovocust.img> <新 twrp_seg.bin> <nf 脚本目录> <输出 lenovocust.img>
# 内部：debugfs 替换 /TWRP-1/tools/overlay_seg_<尺寸>.bin + 13 个脚本（755/0/0），最后 e2fsck -fn 守卫
```

Windows 机器上没有 `debugfs`/`e2fsck`，这一步要在 WSL/云主机/任意 Linux 上跑。

---

## 7. 刷入（三条路，按场景选）

先纠正一句老话：**fastboot 刷 `vendor_boot` 是能用的**（本机日常就是
`fastboot flash vendor_boot_a …`）；不能用的只有 `fastboot flash lenovocust`（报
`Bogus chunk size`，见 §12）。所以：

| 分区 | 用什么刷 |
|---|---|
| `vendor_boot_a` / `vendor_boot_b` | fastboot / fastbootd（两个槽都写）；或 SPFT；或 TWRP 内「安装 TWRP」 |
| `lenovocust` | TWRP 内增量装 `/TWRP-1`（发布包默认，只动子目录）；或整盘 `dd`；或 SPFT |

> 全自动路线：发布包 `TB375FC.TWRP.Installer.ADB.rar` 里的 `无root安装.bat` 一条命令跑完
> 「系统 → fastbootd → 刷 vendor_boot → 回系统再进 TWRP → 增量更新 /TWRP-1 → 重启系统 → 问是否进 TWRP」，
> 不需要 root，带体检（`-DryRun`）、日志与自动重试。只手动刷镜像的继续看 7.2 / 7.3。

### 7.1 准备两个镜像

| 文件 | 写到哪里 |
|---|---|
| `vendor_boot_TWRP-TB375FC_ZUX_<系统版本>.img`（67,108,864 B） | `vendor_boot_a` **和** `vendor_boot_b`（两个槽都要） |
| `lenovocust-<时间戳>.img`（314,572,800 B） | `lenovocust`（里面就是 `/cust/TWRP-1`） |

> 版本必须对：外壳取自哪版官方包，就只能配那版系统（跨版本拼包会开不了机）。
> 第三版不出成品镜像；用 `One-Click.TWRP.Builder.Version.C1` 拿该版官方 `vendor_boot.img` 现拼一份（型号按机子选 1 / 2）。

> 两个槽都写是必须的：系统 OTA / 切槽后默认槽会变，只写一个槽等于下次进恢复就黑屏。

**先备份再动手（推荐）**：刷之前把现在能进恢复的那三个分区留一份（需要 root）。

```sh
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_a of=/sdcard/vb_a_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/vendor_boot_b of=/sdcard/vb_b_orig.img bs=1M'
adb shell su -c 'dd if=/dev/block/by-name/lenovocust  of=/sdcard/cust_orig.img bs=1M'
```

### 7.2 方式 A：fastboot 刷 vendor_boot（最快）

```sh
adb reboot fastboot          # 进 fastbootd（is-userspace: yes），vendor_boot 在这里刷最稳
fastboot devices             # 必须看到设备，否则先装 MTK/Google USB 驱动
fastboot flash vendor_boot_a vendor_boot_TWRP-TB375FC_ZUX_<系统版本>.img
fastboot flash vendor_boot_b vendor_boot_TWRP-TB375FC_ZUX_<系统版本>.img
fastboot reboot              # 先回系统，等开机完成
adb reboot recovery          # 再从系统进 recovery —— 这才是我们的 TWRP
```

> **别用 `fastboot reboot recovery` 当"进 TWRP"**：实测它多半落到**官方 recovery**
> （`ro.twrp.version` 为空、`id -u` 不是 0，装不了东西）。正确姿势是先 `fastboot reboot`
> 回系统、等 `sys.boot_completed=1`，再 `adb reboot recovery`。安装器已把这条做成自动重试（≤3 次）。
> fastbootd 里偶发落回 fastbootd，`fastboot devices` 轮询确认后再继续。

### 7.3 方式 B：写 lenovocust（增量 或 整盘 dd）

进到 TWRP 后（`adb devices` 应显示 `<设备序列号>  recovery`），两种写法按需要选。

**B1 增量装 `/TWRP-1`（发布包默认，推荐）** —— 只更新子目录，`lost+found`、`twrp_logs` 等其它内容保留：

```sh
adb push lenovocust-<时间戳>.img /tmp/cust.img
adb shell 'losetup -r -f --show /tmp/cust.img'        # 只读 loop，不动分区
adb shell 'mkdir -p /tmp/nf_src && mount -t ext4 -o ro /dev/block/loop0 /tmp/nf_src'
adb shell 'mkdir -p /sdcard/TWRP/backup-$(date +%Y%m%d-%H%M%S) && tar -C /cust -cf /sdcard/TWRP/backup-$(date +%Y%m%d-%H%M%S)/TWRP-1.tar TWRP-1'
adb shell 'rm -rf /cust/TWRP-1 && cp -a /tmp/nf_src/TWRP-1 /cust/'
adb shell 'find /cust/TWRP-1 -type f | wc -l; du -sb /cust/TWRP-1'
adb shell 'md5sum /cust/TWRP-1/tools/overlay_seg_229912.bin'
adb shell 'umount /tmp/nf_src; losetup -d /dev/block/loop0'
```

实测基线：4 个文件、`31,961,656` B，`overlay_seg_229912.bin` = `5ada842342919cea3679a73ca98f79c0`（CI cf0b22f 段，2026-12-25），
清空 + 回填 0.2 s。`/cust` 全程保持挂载，不需要先 umount，也不存在「写完要重新挂回去」。

**B2 整盘 dd（纯镜像路线）** —— 会连带覆盖 `/cust` 里的其它目录：

```sh
adb push lenovocust-<时间戳>.img /tmp/cust.img
adb shell 'umount /cust 2>/dev/null; dd if=/tmp/cust.img of=/dev/block/by-name/lenovocust bs=1M conv=fsync'
# 回读 md5，必须与源文件一致，否则别重启
adb shell 'md5sum /tmp/cust.img'
adb shell 'dd if=/dev/block/by-name/lenovocust bs=1M count=300 | md5sum'
```

**注意**

- dd 之前一定 `umount /cust`，挂着写会得到半坏的 ext4；写完 TWRP 只在启动时挂载，
  当前会话要手动 `mount -t ext4 /dev/block/by-name/lenovocust /cust` 才看得到 `/TWRP-1`。
- `614,400` 个 512 B 扇区以外的尾巴不用管，镜像本身就是整分区大小。
- 刷完在 TWRP 里点「重启系统」，或 `adb reboot`。

### 7.4 方式 C：SP Flash Tool V6（整包 / 救砖）

**前置**

1. 解压官方工具包 `TB375FC_ZUX_1.5.10.123_260906_Tool`，里面有 `SPFlashToolV6`、
   `image\` 和 `image\download_agent\{DA_BR.bin, flash.xml, flash.xsd}`。
2. 装 MTK USB VCOM 驱动（包里的 Driver 目录）。装好后设备管理器里应出现
   `MediaTek USB Port (COMx)`，没有这个驱动后面一定连不上。
3. 平板电量 ≥ 50%。

**步骤**

1. **替换镜像**：把官方 `image\` 里的 `vendor_boot` 镜像换成我们的
   `vendor_boot_TWRP-<时间戳>.img`，`lenovocust` 换成安装器包里的 `lenovocust_twrp.img`
   （314,572,800 B；改名成工具包里的原名，原始文件先另存一份）。
2. 运行 `SPFlashToolV6.exe` → 选择 **Download XML** 模式 → 指向
   `image\download_agent\flash.xml`（不要选 scatter 旧模式）。
3. 分区列表里**必须同时勾上 `vendor_boot`（含 A/B 两条记录）和 `lenovocust`**，其余全部取消；
   下载模式选 **Download Only** —— 千万别用 `Firmware Upgrade`，它会重写 GPT、清掉 `/cust`。
   `vendor_boot` 决定能不能进 TWRP，`lenovocust` 决定 TWRP 里有没有界面资源和进阶功能：
   主题、overlay 段、nf 脚本全在 `/cust/TWRP-1` 里，**只刷 `vendor_boot` 会黑屏或没有菜单**。
4. 平板**关机**，不要插线；点 **Download**，然后按住**音量键**再插 USB。
   出现红色进度条即开始写入，等它走到 100% 并提示完成。
5. 拔线，长按电源 10 秒开机。

> 整盘写 `lenovocust` 会覆盖该分区原有内容（含 `twrp_logs` 与 `/cust/TWRP-1` 下的旧备份），
> 需要留的先 `adb pull` 出来。整包线刷之后也一定要重新写一次 `lenovocust`。

### 7.5 刷完自检

1. 主页标题应为 `YARP Based on TWRP-lenovo-TB375FC`（"倚窗听雨潜 构建"已去掉，原串会溢出屏幕右边）；
2. 进阶功能 →「安装 TWRP」里能看到「（当前槽）」标注；
3. `adb shell ls /cust/TWRP-1` 应只列出 `tools`（4 个文件，约 32 MB）；
4. 若进了恢复但界面是默认配色/黑屏 → 说明 `/cust/TWRP-1` 没刷上，补刷 `lenovocust-*.img`（§7.3）；
5. 若开机直接回系统（不进恢复）→ vendor_boot 没写对（槽写错 / 分片表坏），
   按 7.6 回退后重刷。

### 7.6 回退

- **推荐**：用 7.1 备份出来的 `vb_a_orig.img` / `vb_b_orig.img` / `cust_orig.img`
  按 7.2 / 7.3 的方式写回去。
- **兜底**：官方整包走一次 SP Flash Tool（`Firmware Upgrade` 模式可完全还原，
  但会重写 GPT 并清空 `/cust`，之后要重新刷 `lenovocust-*.img`）。

---

## 8. 进阶功能（二级菜单，10 项，宽屏两栏）

菜单由 `scripts/nf_gui2_patch.py` 在 CI 里注入 `bootable/recovery/gui2`，运行时脚本唯一来源是
`recovery/root/system/bin/nf/`（vendor_boot 的 recovery 段，`/cust` 里没有副本）。所有流程都走
同一个实时滚动日志页（和一键 root 同观感），作业输出重定向到 `/tmp/nf_run.log`。

本机是 2944×1840 的宽屏，所以二级菜单用 gui2 自带的 `set_card_grid()` 铺成**两栏**（同一行两张卡
由 `equalize_card_grids()` 拉等高）；选择器/文件列表仍是一栏——路径长，半宽会被截断。

| # | 菜单项 | 行为 |
|---|---|---|
| 1 | **安装全量包** | 选 zip → 校验 `payload.bin` → 扫 manifest 看是否含 `lenovocust/lenvocust`：**含就先 `tar` 备份 `/cust/TWRP-1` 到 `/sdcard`，刷完自动解回**（update_engine 没有跳过分区的开关）→ `update_engine_sideload` 写另一槽，全程实时日志 |
| 2 | **安装线刷系统包** | 选官方 `image/` 目录，**写到另一个槽**（`_a`↔`_b`，不写当前槽）：`super` 整写共用分区，其余分区带目标槽后缀写入；写完把 active 切到那个槽但**不重启**，重启前先用「安装 TWRP」把 TWRP 装到该槽；`lenovocust/userdata/efuse/lenovoraw` 拒绝写入；sparse 镜像由自带 `sparse2raw` 展开 |
| 3 | **安装 TWRP** | 选 A 槽 / B 槽 / 两个槽，**注入式重打包**：以目标槽的 `vendor_boot` 为底（header / platform / dtb 原样保留），只把 recovery 段换成当前正在跑的 TWRP ramdisk，重算 `vendor_ramdisk_size`、重建 ramdisk 表、页对齐并补到 64 MiB，校验通过才写；写完回读比对 md5 |
| 4 | **修复密码凭证不正确**（原名「补丁级同步」） | **用在 data 解不开、Decrypt 页报「凭证不正确」的时候**：TWRP 声明的补丁级跟 TZ 里 rot 记录对不上 → KeyMint 拒绝派生出 FBE key → `/data` 挂不上。动作是把 TWRP 声明的补丁级（`ro.build.version.security_patch` / `ro.vendor.build.security_patch`，出厂是假值 `2299-12-05`）改成**系统当前的真实值**：读出系统 `build.prop` 的两个值 → 解开当前槽 `vendor_boot` 的 recovery 分片（4 字节 0x00 + zstd 帧）→ 改 `prop.default` 里那两行 → 19 级重压 → 交 `nf_vb_patch.sh` 重拼+自校验 → 写回当前槽 → 重启。两种值已经一致时直接退出，不动分区。注意：换 ROM 导致 keyblob 丢失的那种「凭证不正确」不是它管，走第 5 项。详见 §8.2 |
| 5 | **换 ROM 救援** | 换 ROM 后 data 解不开、卡在 Decrypt 页（`凭证不正确`）或 `prompt_and_wipe_data` 页时用：可选 **status 只看状态 / 只清 metadata / 清 userdata + metadata + BCB 后重启**；清的是实体分区，**不可恢复**，比 TWRP 的 Format Data 更彻底。详见 §8.1 |
| 6 | **备份分区** | 选 平板内存 / SD 卡 / U 盘，存到 `TWRP/BF<日期时间>/` |
| 7 | **还原分区** | 浏览上述目录，勾选镜像写回 |
| 8 | **关闭所有 Magisk 模组** | 给每个启用中的模组放 `disable` 标记 |
| 9 | **一键 root** | Magisk v31.1 补丁 `init_boot` 并写回；完成后把 `Magisk-v31.1.apk` 释放到 `/sdcard` 让用户自己装（APK **不进仓库**，CI 构建时从官方 Release 现拉） |
| 10 | **导出恢复日志** | 把 `recovery.log` 复制到 `/sdcard` |

菜单可覆盖：`/sdcard/TWRP/nf_menu.conf`，一行一项，格式 `标题|副标题|命令`；
命令写 `@ota/@stock/@twrp/@rescue/@backup/@restore` 走内置流程，其他字符串当 shell 命令直接跑。
仓库里有现成模板 `scripts/nf_menu.conf`（10 项，与上表同序），`adb push scripts/nf_menu.conf /sdcard/TWRP/`
即可整份顶替内置菜单；**删掉该文件就回到 so 里的内置项**。注意这条 conf 只能在 `/sdcard` 读得到时生效
（data 没解出来就进 TWRP 时 `/sdcard` 不存在，菜单会退回内置项）。

### 8.1 换 ROM 救援（nf_rescue.sh）

**症状**：换 ROM 后进 TWRP，Decrypt 页报「凭证不正确」（实际没设过密码），或系统反复起不来。
**根因**：FBE 的 DE/CE 密钥（在 `/data/misc/vold`，外层被 `metadata` 的 `keymaster_key_blob` 包着）
跟当前 ROM 的 KeyMint/TEE 对不上 → `INVALID_KEY_BLOB(-33)` / `KEY_REQUIRES_UPGRADE(-62)` →
`Unable to decrypt metadata encryption`、`Can't probe device /dev/block/sdc80`、`no keystore database`
→ 没有可用的凭证，任何密码都是「凭证不正确」。与密码无关，**必须重建 userdata + metadata**。

**为什么对标官方要"两次 Factory reset"**：官方第一次复位把 metadata 建成空的 f2fs，但系统首启
写 `cp_ver` 时会把它写坏（fsck 报 `Fix the reported corruption`），系统仍起不来；第二次复位时
recovery 的 fsck 把 metadata 修好，才真正能进系统。本脚本用「格式化 + **两遍** fsck + 特性复验 +
只读挂载复验」一次走到"第二次之后"的状态，不再需要手动点两遍。

**子命令**

| 命令 | 作用 |
|---|---|
| `nf_rescue.sh status` | 只读：打印 BCB 可见字符串、userdata/metadata 尺寸与文件系统、`/data` 是否可解 |
| `nf_rescue.sh bootcheck` | init oneshot 钩子（开机时跑）：**纯只读**，打印当前槽 + 一句「已经更新新 ROM，需要在 TWRP 的 进阶功能 → 换 ROM 救援 里格式化，之后即可正常启动」，写快照到 `/cust/twrp_logs/<时间>/`；**不读 BCB、不动任何分区、不重启** |
| `nf_rescue.sh wipe [--yes] [--only=meta] [--auto-retry] [--no-reboot]` | 主流程（见下） |
| `nf_rescue.sh clearmeta` | 只清 metadata（userdata 分区保留，但其 DE key 作废、数据不可读） |
| `nf_rescue.sh repair` | 只跑一次 metadata fsck（只修不重启，排查用） |

**wipe 的完整执行顺序**

```
并发锁（/tmp/nf_rescue.lock，防两个实例同时动分区）
→ 打印范围：userdata=<设备> <尺寸>   metadata=<设备>
→ 第一次确认（音量 + 继续 / 音量 − 取消，15 s 无操作=取消）
→ 第二次确认（只清 userdata 时才有）
→ userdata：解挂（含 dm-crypt 占用时用 loop 透明包一层）→ 尺寸 sanity →
            make_f2fs（-g android，带 encrypt/project_quota/extra_attr）→
            fsck.f2fs 两遍（第一遍若修复过，第二遍必须报干净）→
            特性复验（encrypt/quota/extra_attr/verity）→ 只读挂载复验
→ metadata：同一套（不含特性复验里 userdata 专属项）
→ BCB：misc 前 1088 B 写零 → sync → 复读确认为空（非空则报错、不重启）
→ sync + 动作摘要与清前 BCB 快照写 /cust/twrp_logs/<时间>/
→ 3 秒后 reboot system
```

任一环节不过就重来一次，两次仍不过 → **停手**（不清 BCB、不重启），日志留在
`/cust/twrp_logs/` 里可复盘。

**二次修复标志（只有 CLI 的 `--auto-retry` 会置）**

```
--auto-retry + wipe  → /cust/TWRP/rescue_pending = 1 → 重启
首启失败回落 TWRP → bootcheck 见 stage=1：fsck metadata（可选 userdata）→ 置 2 → 再重启
stage=2 又回落 → 判失败：写 fail 标记、清标志、不再重启
标志超过 20 分钟 → 认为上次已正常进系统，清掉残留、不动分区
```

GUI 的「清 userdata + metadata 并重启」**不带** `--auto-retry`（用户要求别自动重试），
所以首启万一失败，回来再手动跑一次即可（等价官方第二次 Factory reset）。

**为什么取消"init 里自动救援"**

- TWRP 起机时 `recovery` 二进制先执行 `clear_bootloader_message`，`on boot` 里我们的 oneshot
  读 BCB 时已被清空（实测只剩碎片 `t r r`），判据永远不命中；
- 本机是 FBE（`ro.crypto.type=file`），init 起不来时**根本不会**写 `prompt_and_wipe_data`，
  第二个判据也不成立；
- 现场两次实测（8:01:59、8:08:42）自动救援一次都没触发。

所以现在只保留"开机提示一句"，实际清盘交给用户点菜单（见 §12 同名条目）。

**GUI 闪屏（已修）**

`nf_splash_hold.sh` 原本对 recovery 主进程 `kill -STOP` 后硬 `sleep 10`；用户在这 10 秒里点
菜单按钮，作业照跑，但绘制界面的进程被暂停，页面切换（PUSH）排队到 `SIGCONT` 之后一次性执行
—— 表现为"闪一下别的界面又回来"，进度追上时再闪一次。
现在改成 0.1 s 轮询：只要 `/tmp/nf_run.log` 的 mtime 晚于冻屏起点（`/tmp/.nfsplash_mark`，
用 `find -newer` 判断，空日志也算），立刻 `kill -CONT`，实测 0.9 s 解冻；
`/sdcard/TWRP/nf_no_splash_hold` 可整体关闭，`splash_hold_seconds` 可改秒数。

### 8.2 修复密码凭证不正确 / 补丁级同步（nf_plsync.sh）

**主要用在 data 解不开的时候**：进 TWRP 后 Decrypt 页报「凭证不正确」（其实没设过密码）、`/data`
挂不上，根因是 TWRP 段里声明的补丁级跟 TZ 记录的 rot 补丁级对不上 → KeyMint 拒绝派生 FBE key。
这个功能就是把 TWRP 声明的两行补丁级改成跟系统一致，让密钥派生能过。

**次要用途**：TWRP 的补丁级是刻意写高的假值 `2299-12-05`（§5）。当系统真的升到比它新的
补丁级时，也得把这两行改成系统的真实值。

**卡点：ramdisk 是 zstd 压的**。recovery 分片 = `4 字节 0x00` + zstd 帧，cpio 解开有 103 MB。
树里的 `magiskboot`（`/system/bin/nf/magiskboot`，就是 ramdisk 里那一份）
只支持 gz/lzma/xz/bz2/lz4/lzo，**不支持 zstd**；平台段是 lz4（`prebuilt/platform_ramdisk.lz4`）
能改，但 recovery 段用 lz4 重压会到 50 MB 以上，塞不进 64 MiB 的 `vendor_boot`。
所以 CI 现编一个**静态 aarch64 zstd**，落在 `/system/bin/nf/zstd`：

- 脚本：`tools/zstd-android/build_zstd.sh`（Linux 上 `make -C lib/programs`，静态链接，zstd 1.5.6）
- 单独工作流：`.github/workflows/zstd.yml`，跑在 `ubuntu-24.04-arm` 上**本机编译**（不用 apt 装交叉
  编译器，几十秒出包，产物是 artifact `zstd-aarch64-static`）
- `build.yml` 里也有一步，把它编进 ramdisk（x86 runner 走 `aarch64-linux-gnu-gcc` 交叉编译）
- 体积：静态 1.7 MB（ramdisk 里 zstd 压完约 0.7 MB），64 MiB 里还有约 9 MB 余量

**流程**（`nf_plsync.sh`，参数 `--dry` 只出文件不写、`--no-reboot` 写但不重启）：

1. 取系统真实值：`/system_root/system/build.prop`、`/system/build.prop` 的
   `ro.build.version.security_patch`，`vendor/build.prop` 的 `ro.vendor.build.security_patch`；
   没挂上就自己按 `erofs/ext4/f2fs` 试挂 `/dev/block/mapper/system*`、`vendor*`（读不到就明确报错，
   提示先去「挂载」页勾 System / Vendor）
2. 从当前槽 `vendor_boot` 按 ramdisk 表算出 recovery 段的 offset/size，取出后去掉 4 字节前缀
3. `zstd -d` 解成 cpio → `magiskboot cpio ... extract prop.default` → 改两行 → `add 0644` 放回
4. `zstd -19 --no-check` 重压（跟官方成包参数一致；同一份 cpio 重压出来的大小和原段只差 4 字节），
   前面补回 4 字节 0x00
5. `nf_vb_patch.sh --base 当前槽 --seg 新段 --slot <当前槽> --write`：platform / dtb 照搬，重算大小与
   表项，页对齐补到 64 MiB，自校验通过才 dd，写完回读 md5
6. `reboot recovery`

两边值已经一样时直接退出（不写分区、不重启）。日志写 `/tmp/nf_run.log`，同其它菜单项一样实时滚动。

---

## 9. 仓库结构

```
BoardConfig.mk / device.mk / twrp_tb375fc.mk   设备配置（两片结构：MOVE + INCLUDE 必须同时 true）
recovery/root/                                  TWRP ramdisk 源（含 system/bin/nf/*.sh，脚本唯一来源）
cust/TWRP-1/tools/                              /cust 外挂资源（只有 tools，约 32 MB；其余全在 recovery 段）
prebuilt/platform_ramdisk.lz4                   官方 platform 片
prebuilt/dtb                                    官方 dtb
scripts/nf_gui2_patch.py                        注入进阶功能页（10 项菜单、宽屏两栏）+ 主页品牌串 YARP Based on TWRP-lenovo-TB375FC
scripts/nf_menu.conf                            菜单模板（推 /sdcard/TWRP/nf_menu.conf 可整份顶替内置项）
scripts/splice_platform.py                      拼 type=2 片
scripts/pack_lenovocust.sh                      打 lenovocust_twrp.img（mke2fs -d，免挂载）
scripts/patch_drm_legacy.py / patch_touch_rotation.py   MTK DRM / 竖屏触摸
scripts/validate.sh                             静态检查
tools/merge_lenovocust.sh                       重打 cust（换 overlay 段，e2fsck 守卫）
tools/一键生成/                                  Windows 侧一键生成（bat + make/refresh/verify 三个 py）
tools/sparse2raw/sparse2raw.c                   sparse → raw（ramdisk 里没有 simg2img）
tools/zstd-android/build_zstd.sh                静态 aarch64 zstd（补丁级同步要用它解/压 recovery 段）
.github/workflows/build.yml                     整包构建 + 两个产物 + Release
.github/workflows/zstd.yml                      只编静态 zstd（ubuntu-24.04-arm 本机编译）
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

本地成品的闸门是 `tools/一键生成/verify_twrp_image.py`（22 项），缺一项直接判失败：
段与 `资源\twrp_seg_latest.bin` 逐文件一致、救援脚本是本地版且 rc 有 `nf_rescue_check`、
`nf_stock` 默认写 lk、补丁级 `2299-12-05`、rc 启动 `nf_cust_mount` / `nf_splash_hold` 并导出 TZ、
品牌串已换新、`/system/bin/nf/*.sh` 权限 755 等。

---

## 12. 走过的死路（别再试）

| 尝试 | 结果 |
|---|---|
| 从 `lenovocust` 切 `recovery_a`/`recovery_b`（或新建 recovery 分区） | LK 校验 recovery 公钥，我们无私钥、官方不签发 → 拒绝启动（详见 §2.1） |
| 单 lz4 流（`MOVE=true` + `TARGET_NO_RECOVERY=true`） | platform 片被挤成 4 B，recovery 片退化成 AOSP recovery，进不去 |
| lz4 legacy 当 `type=2` 片 | 无限重启 |
| 软链替目录 + `mount` 挂资源 | 无限重启 |
| `fastboot flash lenovocust` | `Bogus chunk size` / `No such file or directory`，必败 → 改用 TWRP 内 `dd`（§7.3） |
| 官方包里的 `lenovocust.img` | 只有 98 KB 的空 sparse，整包线刷会把 `/cust/TWRP-1` 清空 |
| `fastboot -c firmware-upgrade` / SPFT 的 `Firmware Upgrade` 模式 | 都会重写 GPT 并清 `/cust`，日常刷别用 |
| 用 2099-12-31 当补丁级 | TZ 拒绝派生密钥，FBE 解不开；`2299-12` 才是可用上限 |
| **init 钩子里"读 BCB 自动清盘救援"** | TWRP 起机先 `clear_bootloader_message`，读到的永远是空/碎片；FBE 场景下 init 根本不写 `prompt_and_wipe_data` → 判据双重失效，现场两次都没触发 |
| 自动救援走 `twrp install` 壳包安装页（把脚本输出挂到安装控制台） | 只在安装页闪一下，退不回来也停不住，且与 gui2 抢画面 |
| `twrp print` / `tw_action_text` 想直接画屏 | `twrp print` 只闪一下；`tw_action_text` 不渲染整屏，只能改动作条 |
| `getevent` 一次接多个设备参数 | 打印用法直接退出（一次只接一个设备；每个键设备各起一个实例再汇总） |
| 冻屏用硬 `sleep 10`（修闪屏前） | 用户点按钮那一下界面被暂停，恢复后页面排队弹出 → 闪屏 |

> 另：平板上除 `/cust/TWRP-1` 外的内容属于个人数据，抓取资源时只 pull 这一个目录。

---

## 13. 换 ROM / 系统更新后 TWRP 会丢（固定流程）

**结论：不会自动保留，默认必丢。** 这不是镜像本身有问题，是机制决定的：

- 每次系统更新都会写入**新的** `vendor_boot`（platform / dtb / recovery 三片全部换代），A/B 设备
  还会先写到**非活动槽**，重启切槽后那边就是原厂 vendor_boot
- 差分（增量）OTA 会校验分区是否为原厂字节，改过 `vendor_boot` 的机器通常直接更新失败
- `vendor_boot` 本身受 AVB 保护；改了它就是破坏验证链，只是 MTK 新世代 LK 在解锁
  （`verifiedbootstate=orange`）时容忍 verification error，才表现为"还能开机"

**换 ROM 的完整流程（机内，2026-12-01 实录）**

```
1) 进阶功能 →「安装线刷系统包」：选官方 image/ 目录，写到另一个槽（不重启）
2) 进阶功能 →「安装 TWRP」：把 TWRP 注入该槽 vendor_boot（选那个槽 / 两个槽）
3) 重启 → 自动/手动进 TWRP；Decrypt 页大概率报「凭证不正确」（没设密码也这样）
4) 进阶功能 →「换 ROM 救援」→「清 userdata + metadata 并重启」
   音量 + 两次确认 → 格式化 + 两遍 fsck + 特性复验 + BCB 清零 → 自动重启
5) 正常进系统；若首启又回落 TWRP（少见），再进来手动跑一次救援/repair 即可
```

**从 PC 侧更新系统版本时**（不改槽，只换 platform/dtb）：

1. 从新固件包取 `image\vendor_boot.img`（必须是**同一版本**的包，别拿旧包凑）
2. 拼包，三条路任选：
   - 发布版 `One-Click.TWRP.Builder.Version.C1` 的 `一键生成TWRP.bat`（拖 `vendor_boot.img` 上去，自带 Python，3 步出包，按型号选 1 / 2）
   - 仓库 `tools/一键生成/一键生成TWRP.bat`
   - `scripts/splice_platform.py`
   产出 `vendor_boot_TWRP-<时间戳>.img`，发布时改名 `vendor_boot_TWRP-TB375FC_ZUX_<系统版本>.img`
3. 两个槽都写：`fastboot flash vendor_boot_a …`、`fastboot flash vendor_boot_b …`
4. `fastboot reboot` 回系统 → `adb reboot recovery`（**不要** `fastboot reboot recovery`，会进官方 recovery），进 TWRP 后自检：
   - `getprop ro.build.version.security_patch` / `ro.vendor.build.security_patch` → 都是 `2299-12-05`
   - `mount | grep ' /data '` → 能挂上（不弹密码）；弹「凭证不正确」→ 走 §8.1

要点：

- **不要拿旧产物当底料跨版本用**。platform/dtb 换代后底座不匹配（实测：1.5.10.123 的 platform
  套 ColorOS 16 的镜像起不来）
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
