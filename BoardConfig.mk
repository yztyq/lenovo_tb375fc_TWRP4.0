#
# TB375FC (Lenovo Xiaoxin Pad Pro 12.7 2025) — TWRP 4.0 / twrp-16.0
# Layout and build style follow the ZTE SM88XX (RedMagic 11 Pro+) tree, but
# this device is MediaTek MT6897: no libinit, no QCOM bits, and there is no
# standalone recovery partition — the recovery rides in vendor_boot.
#
# Every geometry number below was measured from the stock image
# F:\YX\TB375FC_ZUX_1.1.04.287_Tool\image\vendor_boot.img
# (67,108,864 B, MD5 E60D9F853E08CDE9D099EA1143D760F8, header v4).
#
DEVICE_PATH := device/lenovo/tb375fc

# For building with minimal manifest
ALLOW_MISSING_DEPENDENCIES := true
BUILD_BROKEN_DUP_RULES := true
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true
BUILD_BROKEN_PLUGIN_VALIDATION := soong-libaosprecovery_defaults soong-libguitwrp_defaults soong-libminuitwrp_defaults soong-vold_defaults

# Architecture
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-2a
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_VARIANT := generic
TARGET_CPU_VARIANT_RUNTIME := cortex-a715
TARGET_2ND_ARCH := arm
TARGET_2ND_ARCH_VARIANT := armv8-2a
TARGET_2ND_CPU_ABI := armeabi-v7a
TARGET_2ND_CPU_VARIANT := generic

# Power
ENABLE_CPUSETS := true
ENABLE_SCHEDBOOST := true

# Bootloader / platform
TARGET_NO_BOOTLOADER := true
TARGET_BOARD_PLATFORM := mt6897
TARGET_BOOTLOADER_BOARD_NAME := mt8792

# Kernel: the stock vendor_boot carries NO kernel segment - the v4 vendor_boot
# header has no kernel_size field at all, and KernelAddr 0x40000000 is just the
# load address the bootloader uses for the kernel shipped in the stock boot.img
# (ANDROID! header v4, kernel_size 16,543,287). So the tree must neither
# rebuild nor package a kernel, and must not point at the manifest prebuilts
# (kernel/prebuilts/6.1/arm64 is not synced by twrp-16.0 and does not exist).
TARGET_NO_KERNEL := true
BOARD_KERNEL_IMAGE_NAME := Image
BOARD_BOOT_HEADER_VERSION := 4
BOARD_KERNEL_PAGESIZE := 4096
BOARD_KERNEL_BASE := 0x3fff8000
BOARD_KERNEL_OFFSET := 0x00008000
BOARD_RAMDISK_OFFSET := 0x26f08000
BOARD_TAGS_OFFSET := 0x07c88000
BOARD_DTB_OFFSET := 0x07c88000
BOARD_MKBOOTIMG_ARGS += --header_version $(BOARD_BOOT_HEADER_VERSION)
BOARD_MKBOOTIMG_ARGS += --pagesize $(BOARD_KERNEL_PAGESIZE)
BOARD_MKBOOTIMG_ARGS += --base $(BOARD_KERNEL_BASE)
BOARD_MKBOOTIMG_ARGS += --kernel_offset $(BOARD_KERNEL_OFFSET)
BOARD_MKBOOTIMG_ARGS += --ramdisk_offset $(BOARD_RAMDISK_OFFSET)
BOARD_MKBOOTIMG_ARGS += --tags_offset $(BOARD_TAGS_OFFSET)
BOARD_MKBOOTIMG_ARGS += --dtb_offset $(BOARD_DTB_OFFSET)
BOARD_RAMDISK_USE_LZ4 := true

# DTB verified from the stock image (411,876 B)
# AOSP16 only knows BOARD_PREBUILT_DTBIMAGE_DIR when BOARD_INCLUDE_DTB_IN_BOOTIMG
# is true: build/make/core/Makefile runs `cat $(BOARD_PREBUILT_DTBIMAGE_DIR)/*.dtb`
# into $(PRODUCT_OUT)/dtb.img (board_config.mk:985 requires the flag to be true).
# TARGET_PREBUILT_DTB is not an AOSP variable, so dtb.img had no generating rule
# and ninja died with: "'dtb.img', needed by 'vendor_boot.img', missing and no
# known rule to make it". The single .dtb below is the stock dtb segment,
# 411,876 B, MD5 c04d985375c5ed4196d3df00a28d370d.
BOARD_PREBUILT_DTBIMAGE_DIR := $(DEVICE_PATH)/prebuilt/dtb_dir
BOARD_INCLUDE_DTB_IN_BOOTIMG := true

# vendor_boot as recovery (no recovery partition on this tablet)
BOARD_USES_GENERIC_KERNEL_IMAGE := true
# 两片结构在 AOSP 16 里只有一种合法组合：MOVE + INCLUDE 同时为 true。
#   build/make/core/board_config.mk:1069-1074 硬校验：INCLUDE=true 而 MOVE 不为 true
#   时 lunch/dumpvars 直接 $(error)
#     "Should not set BOARD_INCLUDE_RECOVERY_RAMDISK_IN_VENDOR_BOOT if
#      BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT is not set"
#   （2026-11-26 ofox16 的 CI 就死在这一行，run 45793799376）
# 真实语义：
#   MOVE=true    -> board_config.mk 的 MOVE 分支优先，BUILDING_RECOVERY_IMAGE=true：
#                   只编 recovery 资源（TARGET_RECOVERY_ROOT_OUT），不产 recovery.img
#                   （core/Makefile:283-296）
#   INCLUDE=true -> core/Makefile:345-355 把 TARGET_RECOVERY_ROOT_OUT 注册成独立分片，
#                   MKBOOTIMG_ARGS += --ramdisk_type RECOVERY，即 type=2 片
#   两者都 true 时 core/Makefile:1620-1625 不再把 recovery 资源并进默认 vendor ramdisk
#   —— 单流（MOVE 开、INCLUDE 关）当年就是这么把 platform 片挤成 4 字节的。
# platform 片仍取官方原片（first_stage_ramdisk + 222 个 6.1.138 .ko），由
# scripts/splice_platform.py 替换第 0 片。AOSP 没有 BOARD_PREBUILT_PLATFORM_RAMDISK
# 这个变量（只有 BOARD_VENDOR_RAMDISK_FRAGMENT.<name>.PREBUILT），写了也是空转。
BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT := true
BOARD_INCLUDE_RECOVERY_RAMDISK_IN_VENDOR_BOOT := true
# TARGET_NO_RECOVERY := true   # 不要打开：MOVE 已保证不产 recovery.img
BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE := 67108864
# AOSP16 has no BOARD_VENDOR_CMDLINE: board_config.mk:317 sets
# INTERNAL_KERNEL_CMDLINE := $(BOARD_KERNEL_CMDLINE) and core/Makefile:1668
# passes it as --vendor_cmdline to mkbootimg for vendor_boot. The stock vendor_boot
# header stores exactly this string (read from the image, cmdline[2048] at offset 28).
# `androidboot.selinux=permissive` MUST stay on the end: TWRP starts before /vendor
# policy is loaded, the boot HAL then gets EACCES reading /dev/block/sdc1 and SIGABRTs,
# which is what made v1..v6 hang at the logo. Verified on device from v1 onward, keep it.
BOARD_KERNEL_CMDLINE := bootopt=64S3,32N2,64N2 androidboot.selinux=permissive

# A/B
AB_OTA_UPDATER := true
AB_OTA_PARTITIONS := boot init_boot vendor_boot dtbo vbmeta vbmeta_system vbmeta_vendor

# Verified boot: the stock vendor_boot is an AVB-signed image, so the replacement is
# signed too (AOSP test key) and padded to the 64 MiB partition.
# build/make defines NO per-partition AVB key defaults: INTERNAL_AVB_VENDOR_BOOT_
# SIGNING_ARGS only exists after _check-and-set-avb-chain-args runs, which requires
# BOARD_AVB_VENDOR_BOOT_KEY_PATH and then hard-$(error)s unless _ALGORITHM,
# _ROLLBACK_INDEX and _ROLLBACK_INDEX_LOCATION are also defined (core/Makefile:4769).
# With them unset, avbtool add_hash_footer would run with no --algorithm/--key.
BOARD_AVB_ENABLE := true
BOARD_AVB_ALGORITHM := SHA256_RSA2048
BOARD_AVB_KEY_PATH := external/avb/test/data/testkey_rsa2048.pem
BOARD_AVB_VENDOR_BOOT_KEY_PATH := $(BOARD_AVB_KEY_PATH)
BOARD_AVB_VENDOR_BOOT_ALGORITHM := $(BOARD_AVB_ALGORITHM)
BOARD_AVB_VENDOR_BOOT_ROLLBACK_INDEX := 0
BOARD_AVB_VENDOR_BOOT_ROLLBACK_INDEX_LOCATION := 1
BOARD_AVB_VENDOR_BOOTIMAGE_KEY_PATH := $(BOARD_AVB_KEY_PATH)

# Partitions
BOARD_PROPERTY_OVERRIDES_SPLIT_ENABLED := true
BOARD_SUPER_PARTITION_SIZE := 9126805504
BOARD_SUPER_PARTITION_GROUPS := main
BOARD_MAIN_SIZE := 9122611200
BOARD_MAIN_PARTITION_LIST := odm odm_dlkm product system system_ext vendor vendor_dlkm
BOARD_USES_METADATA_PARTITION := true
BOARD_USERDATAIMAGE_FILE_SYSTEM_TYPE := f2fs
BOARD_SYSTEMIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_PRODUCTIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_SYSTEM_EXTIMAGE_FILE_SYSTEM_TYPE := erofs
BOARD_ODMIMAGE_FILE_SYSTEM_TYPE := erofs
# board_config.mk:803 aborts lunch when TARGET_COPY_OUT_VENDOR_DLKM is
# 'vendor_dlkm' but neither BOARD_PREBUILT_VENDOR_DLKMIMAGE nor
# BOARD_VENDOR_DLKMIMAGE_FILE_SYSTEM_TYPE is set; odm_dlkm is checked the same
# way. Recovery never builds these images, so any valid type satisfies the
# check; ext4 avoids needing erofs build tools.
BOARD_VENDOR_DLKMIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_ODM_DLKMIMAGE_FILE_SYSTEM_TYPE := ext4
# No BOARD_SYSTEM_DLKMIMAGE_* on purpose: this tablet has no system_dlkm
# partition (absent from BOARD_MAIN_PARTITION_LIST above and from the stock
# fstab). Setting it aborts lunch at board_config.mk:906 with
# "TARGET_COPY_OUT_SYSTEM_DLKM must be set to 'system_dlkm' to use a
# system_dlkm image", because that variable defaults to
# $(TARGET_COPY_OUT_SYSTEM)/dlkm.
TARGET_USERIMAGES_USE_F2FS := true
TARGET_USES_EROFS := true

# File systems / tools
RECOVERY_SDCARD_ON_DATA := true
TARGET_USES_MKE2FS := true
TW_ENABLE_FS_COMPRESSION := true
TW_INCLUDE_FUSE_EXFAT := true
TW_INCLUDE_FUSE_NTFS := true
TW_INCLUDE_NTFS_3G := true
TW_INCLUDE_EROFS := true
TW_INCLUDE_7ZA := true
TW_INCLUDE_REPACKTOOLS := true
TW_INCLUDE_RESETPROP := true
TW_INCLUDE_LIBRESETPROP := true
TW_ENABLE_ALL_PARTITION_TOOLS := true

# Crypto — FBE v2 + metadata encryption (confirmed on device:
# ro.crypto.state=encrypted, ro.crypto.type=file)
TW_INCLUDE_CRYPTO := true
TW_INCLUDE_CRYPTO_FBE := true
TW_INCLUDE_FBE_METADATA_DECRYPT := true
TW_USE_FSCRYPT_POLICY := 2
TW_INCLUDE_CRYPTO_FBE_ICE := true

# Recovery
BOARD_EXCLUDE_KERNEL_FROM_RECOVERY_IMAGE := true
TARGET_RECOVERY_PIXEL_FORMAT := RGBX_8888
TW_INCLUDE_FASTBOOTD := true
TW_NO_NETWORK := false
TW_SKIP_ADDITIONAL_FSTAB := true
TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery/root/system/etc/recovery.fstab

# Display: 2944 x 1840 landscape panel
TW_THEME := portrait_hdpi
TW_SCREEN_W := 2944
TW_SCREEN_H := 1840
TARGET_SCREEN_WIDTH := 2944
TARGET_SCREEN_HEIGHT := 1840
TW_MAX_BRIGHTNESS := 2047
TW_DEFAULT_BRIGHTNESS := 600
TW_NO_SCREEN_BLANK := true
TW_SCREEN_BLANK_ON_BOOT := false
TW_FRAMERATE := 120
TW_NO_HAPTICS := true
TW_BRIGHTNESS_PATH := "/sys/class/leds/lcd-backlight/brightness"
TW_CUSTOM_CPU_TEMP_PATH := "/sys/class/thermal/thermal_zone8/temp"
TW_INPUT_BLACKLIST := "gpio-keys"

# Debug
TARGET_USES_LOGD := true
TWRP_INCLUDE_LOGCAT := true
TARGET_RECOVERY_DEVICE_MODULES += debuggerd
TARGET_RECOVERY_DEVICE_MODULES += strace

# Version — 统一口径见 README §5：三处补丁级一律 2299-12-05（缩写 229912）。
# 本机 KeyMint 只做 ">= 比较"：2099-12-31 会被 TZ 拒（FBE 解不开），2299-12 实测放行。
# 只抬系统行、厂商行还停在 2024-10-05 时，TEE 仍会报 KEY_REQUIRES_UPGRADE 弹密码框，
# 所以 PLATFORM / VENDOR / BOOT 三条必须同一个值，改就一起改。
PLATFORM_VERSION := 16
PLATFORM_VERSION_LAST_STABLE := 16
PLATFORM_SECURITY_PATCH := 2299-12-05
VENDOR_SECURITY_PATCH := 2299-12-05
BOOT_SECURITY_PATCH := 2299-12-05
TW_DEVICE_VERSION := TB375FC

# Other
TW_EXCLUDE_APEX := true
TW_EXCLUDE_DEFAULT_USB_INIT := true
TW_DEFAULT_LANGUAGE := zh_CN
TW_EXTRA_LANGUAGES := true
TW_USE_TOOLBOX := true
TW_USE_SERIALNO_PROPERTY_FOR_DEVICE_ID := true
# Modules: recovery/root 里不再放 222 个 .ko —— 它们由 platform 分片
# (prebuilt/platform_ramdisk.lz4) 提供，文件名/大小/vermagic
# 6.1.138-android14-11-g56ef1ebb4dca 与可用包逐一对齐，init 从那里的
# modules.load / modules.load.recovery 加载。放进 recovery 分片会把该片从 ~30 MB
# 撑到 ~45 MB，64 MiB 装不下 platform + recovery 两片。
# 也仍然不要在这里点名单个模块 —— 早先引用过不存在的 mtk_tinysys_scp.ko，
# 每次启动 init 都报 "service not found"。

# COPY
TARGET_COPY_OUT_VENDOR := vendor
TARGET_COPY_OUT_PRODUCT := product
TARGET_COPY_OUT_SYSTEM_EXT := system_ext
TARGET_COPY_OUT_ODM := odm
TARGET_COPY_OUT_VENDOR_DLKM := vendor_dlkm
TARGET_COPY_OUT_ODM_DLKM := odm_dlkm
