@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title 一键生成 TWRP vendor_boot^|TB375FC

cd /d "%~dp0"

rem ================= 1. 找 python =================
set "PYCMD="
if exist "%~dp0python\python.exe" set "PYCMD="%~dp0python\python.exe""
if not defined PYCMD (
    for /d %%D in ("%LOCALAPPDATA%\Doubao\User Data\sandbox_runtime\bases\*") do (
        if exist "%%D\python\python.exe" if not defined PYCMD set "PYCMD="%%D\python\python.exe""
    )
)
if not defined PYCMD (
    where py >nul 2>nul && set "PYCMD=py -3"
)
if not defined PYCMD (
    where python >nul 2>nul && set "PYCMD=python"
)
if not defined PYCMD (
    echo.
    echo [错误] 没找到 Python 3。请安装 Python 3 并勾选 "Add python.exe to PATH" 后重跑。
    echo        生成时需要 zstandard ^(pip install zstandard^)。
    echo.
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 1
)
echo Python    : %PYCMD%

rem ================= 2. 找 base 镜像 =================
set "TARGET="
if not "%~1"=="" (
    if exist "%~1\" (
        for %%F in ("%~1\vendor_boot.img") do if not defined TARGET set "TARGET=%%~fF"
        if not defined TARGET for %%F in ("%~1\vendor_boot\*vendor_boot*.img") do if not defined TARGET set "TARGET=%%~fF"
        if not defined TARGET for %%F in ("%~1\*vendor_boot*.img") do if not defined TARGET set "TARGET=%%~fF"
        if not defined TARGET for %%F in ("%~1\image\vendor_boot.img") do if not defined TARGET set "TARGET=%%~fF"
        if not defined TARGET for %%F in ("%~1\image\vendor_boot\*vendor_boot*.img") do if not defined TARGET set "TARGET=%%~fF"
        if not defined TARGET for %%F in ("%~1\image\*vendor_boot*.img") do if not defined TARGET set "TARGET=%%~fF"
    ) else (
        set "TARGET=%~1"
    )
)
if not defined TARGET (
    for %%F in ("%~dp0vendor_boot\*.img") do if not defined TARGET set "TARGET=%%~fF"
)
if not defined TARGET (
    echo.
    echo 用法：把官方 vendor_boot.img ^(或它所在的 image 目录^)拖到本 bat 上；
    echo       或把官方 vendor_boot.img 放进本文件夹下的 vendor_boot\ 目录后双击。
    echo.
    set /p "TARGET=也可直接输入官方 vendor_boot.img 的完整路径: "
)
if not defined TARGET (
    echo [错误] 没拿到输入镜像。
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 1
)
if not exist "!TARGET!" (
    echo [错误] 文件不存在：!TARGET!
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 1
)

echo 输入镜像  : !TARGET!

rem ---- 型号：第 2 个参数 TB373FU / TB375FC；默认 auto = TB375FC（与以往完全一致）----
set "MODEL=auto"
if /i "%~2"=="TB373FU" set "MODEL=TB373FU"
if /i "!MODEL!"=="TB373FU" echo 型号        : TB373FU（会替换 4 份原厂触摸固件 + 加 nt36532.ko）

rem ================= 3.5 抽“最新编译 TWRP 段” =================
rem 不管来的是哪个版本的官方 vendor_boot，recovery 段一律用最新编译那份；
rem 但先做一次材料体检：目录里有比段更新的 C1 产物，就拒绝打包，
rem 必须先把 刷新一键生成.bat 跑一遍（它会清掉旧 zip / 旧解压目录 / 旧段）。
set "SEG=%~dp0资源\twrp_seg_latest.bin"
echo.
%PYCMD% "%~dp0refresh_all.py" --check
if errorlevel 1 (
    echo.
    echo [中止] 材料检查没通过（见上一行）：有新 C1 产物还没刷新，或根本没有可用段。
    echo        先双击 刷新一键生成.bat，再回来双击本脚本。
    echo.
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 2
)
echo [TWRP 段] 从最新编译产物重抽 recovery 段...
%PYCMD% "%~dp0refresh_twrp_seg.py"
if errorlevel 1 (
    echo.
    echo [错误] 抽取最新 TWRP 段失败：把最新的 vendor_boot_tb375fc_*.img 放进本文件夹再跑。
    echo.
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 1
)
rem 段和 overlay 必须同一份：老流程在 base 段解不开时会退回 资源\overlay_seg.bin，
rem 若那份还是上代段，就会打出“界面是上代、没有换 ROM 救援”的镜像。
copy /y "%~dp0资源\twrp_seg_latest.bin" "%~dp0资源\overlay_seg.bin" >nul

rem ================= 3. 固定项（不再询问） =================
echo.
echo [补丁级] 固定 2299-12-05（两行：build + vendor）
echo [段]     强制用 资源\twrp_seg_latest.bin（最新编译），base 自带的段一律不用
echo [本地]   换 ROM 救援 nf_rescue.sh（两遍 fsck）+ nf_rescue_check 钩子
echo          nf_twrp / nf_stock / nf_lib 等 资源\nf_*.sh 强制覆盖段内同名文件
echo [闸门]   生成后逐项体检：段 md5 一致 / 救援两遍 fsck / 钩子 / 2MiB 判源 /
echo          时区 / cust+splash 服务 / 品牌串；缺一项就判失败
echo.

rem ================= 4. 生成 =================
%PYCMD% "%~dp0make_twrp_vendor_boot.py" --base "!TARGET!" --seg "%~dp0资源\twrp_seg_latest.bin" --force-seg --shdir "%~dp0资源" --model !MODEL!
set "RC=!errorlevel!"
echo.
if not "!RC!"=="0" (
    echo [失败] 生成退出码 !RC!，请看上面的错误提示。
    echo.
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b !RC!
)

rem ================= 5. 成品复验（拆开输出镜像再查一遍） =================
set "OUT="
if /i "!MODEL!"=="TB373FU" (
    for /f "delims=" %%F in ('dir /b /o-d "%~dp0vendor_boot_TWRP-TB373FU-*.img" 2^>nul') do if not defined OUT set "OUT=%~dp0%%F"
) else (
    for /f "delims=" %%F in ('dir /b /o-d "%~dp0vendor_boot_TWRP-2*.img" 2^>nul') do if not defined OUT set "OUT=%~dp0%%F"
)
if /i "!MODEL!"=="TB373FU" (
    echo [复验] TB373FU 产物：跳过 TB375FC 专用复验 ^(verify_twrp_image.py 基准写死 TB375FC^)
    echo        自校验已含 nt36532.ko / 加载钩子 / 4 份原厂触摸固件 4 项
    goto :afterverify
)
echo [复验] 拆开 !OUT! 逐项检查...
%PYCMD% "%~dp0verify_twrp_image.py" "!OUT!"
if errorlevel 1 (
    echo.
    echo [中止] 复验没通过，这份镜像不要刷 ^(缺最新段或本地补丁^)。
    echo.
    if not "%NF_NO_PAUSE%"=="1" pause
    exit /b 2
)

:afterverify

echo.
echo 生成成功并通过复验：!OUT!
echo.
rem ================= 6. 汇总给 lenovocust 用的补丁段 =================
set "SEGNEW="
for /f "delims=" %%F in ('dir /b /o-d "%~dp0资源\twrp_seg_*.bin" 2^>nul') do if not defined SEGNEW set "SEGNEW=%~dp0资源\%%F"
echo [lenovocust] 本次打好的 recovery 段（含本地补丁）：
if defined SEGNEW (
    echo              !SEGNEW!
    echo              md5 见上方「补丁段」一行
    echo              lenovocust 里的 /TWRP-1/tools/overlay_seg_229912.bin 要换成这一份，
    echo              否则在 TWRP 里点“安装 TWRP”会把旧脚本写回 vendor_boot。
    echo              合并需 Linux 的 debugfs（本机没有）：在云主机跑
    echo                bash tools/merge_lenovocust.sh   （取最新的 lenovocust*.img + 段 + 资源\nf_*.sh）
) else (
    echo              [警告] 没找到 资源\twrp_seg_*.bin，段没落盘
)
echo.
echo 刷写： fastboot flash vendor_boot_a "!OUT!"
echo       或改名 vendor_boot.img 放进线刷工具 image 目录（scatter 已开 a/b 两槽）
echo.
if not "%NF_NO_PAUSE%"=="1" pause
exit /b 0
