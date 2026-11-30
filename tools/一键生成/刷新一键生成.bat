@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

echo ============================================
echo  刷新一键生成材料（C1 产物下来后先跑这个）
echo  作用：删掉上一轮 zip / 解压目录 / 旧段，
echo        只从最新的 vendor_boot_tb375fc_*.zip
echo        重新抽 recovery 段，并同步本地 nf_lib。
echo ============================================
echo.

python "%~dp0refresh_all.py" %*
set RC=%ERRORLEVEL%

echo.
if "%RC%"=="0" (
    echo [完成] 材料已刷新，接着跑：一键生成TWRP.bat ^<官方目录^>
) else (
    echo [失败] 退出码 %RC%，看上面的 [警告] / [错误] 行
)
echo.
pause
endlocal
