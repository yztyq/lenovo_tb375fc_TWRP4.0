# 一键生成 TWRP（本地打包）

从最新 C1 产物里抽 TWRP recovery 段，套到任意官方 `vendor_boot.img` 上，输出 64 MiB 的
`vendor_boot_TWRP-<时间戳>.img`。

## 用法

1. 把 `vendor_boot_tb375fc_*.zip`（C1 产物）放到本目录；
2. 双击 `刷新一键生成.bat`：清旧 zip/旧解压目录/旧段 → 解压本次产物 → 重抽
   `资源\twrp_seg_latest.bin`（同时同步 `资源\overlay_seg.bin`，避免退回旧段）→
   同步 `_src\nf_lib.sh`；
3. 双击 `一键生成TWRP.bat <官方 vendor_boot.img 或其 image 目录>`：
   强制用最新编译段 + 用 `资源\nf_*.sh` 覆盖段内同名脚本，生成后跑
   `verify_twrp_image.py` 复验，缺一项直接判失败。

## 闸门（缺任一项就不允许出包）

`verify_twrp_image.py` 拆开输出镜像逐项核对：

- 段与 `资源\twrp_seg_latest.bin` 除本地补丁外逐文件一致（证明用的是最新编译）
- 换 ROM 救援 = 本地两遍 fsck 版，且 rc 有 `nf_rescue_check`
- 装 TWRP = 2 MiB 判源版
- `nf_lib` 定义 `nf_u32()`
- `nf_stock` 默认写 lk
- `ro.build.version.security_patch` / `ro.vendor.build.security_patch` = 2299-12-05
- rc 启动 `nf_cust_mount` / `nf_splash_hold`、导出 TZ
- `persist.sys.timezone=Asia/Shanghai`
- 品牌串已换新（无「倚窗听雨潜」）
- `/system/bin/nf/*.sh` 权限 755

## 文件

| 文件 | 作用 |
|---|---|
| `refresh_all.py` | 刷新材料（清旧 → 解压最新 zip → 抽段 → 体检 → 同步 nf_lib），`--check` 只查不动 |
| `make_twrp_vendor_boot.py` | 组装 vendor_boot（platform/dtb 逐字节照搬，段强制最新，注入本地脚本） |
| `verify_twrp_image.py` | 成品复验闸门 |
| `一键生成TWRP.bat` | 打包入口（材料检查 → 抽段 → 生成 → 复验） |
| `刷新一键生成.bat` | 材料刷新入口 |

运行时还需要：`refresh_twrp_seg.py`、`_src\`、`资源\`、Python 3 + `zstandard`。
