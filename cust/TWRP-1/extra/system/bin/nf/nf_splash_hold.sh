#!/system/bin/sh
# nf_splash_hold.sh -- 让启动 splash 多停留一会儿（默认 10 s）
#
# TWRP 的 splash 由 gui2 画。这里把 recovery 主进程 SIGSTOP 住，帧缓冲不再更新，
# 屏幕上就停在那一帧；HOLD 秒后 SIGCONT，主页面照常出来。期间 nf_cust_mount.sh
# 把 /cust 的 ext4 日志回放等重活做完，恢复后主页面出来就不那么卡。
#
# 时长：默认 10 s。可写 /cust/TWRP-1/tools/splash_hold_seconds，
#       或 /sdcard/TWRP/splash_hold_seconds（/cust 写满时用这个）；
#       写 0，或建 /sdcard/TWRP/nf_no_splash_hold 即关闭。
#       2026-12-01：冻屏期间一旦出现 GUI 作业（/tmp/nf_run.log 或 /tmp/nf_gui_job），
#       立即解冻，避免“点了按钮界面闪一下才回来”。
HOLD=10
for f in /cust/TWRP-1/tools/splash_hold_seconds /sdcard/TWRP/splash_hold_seconds; do
    [ -r "$f" ] && HOLD=$(cat "$f" 2>/dev/null)
done
[ -f /sdcard/TWRP/nf_no_splash_hold ] && exit 0
case "$HOLD" in ''|*[!0-9]*) HOLD=10 ;; esac
[ "$HOLD" -le 0 ] && exit 0

nf_note() { echo "$*" >>/tmp/nf.log 2>/dev/null; }

# ---- 先取 recovery 主进程 pid（要在等 splash 之前做完，否则会错过时机）----
# 1) pidof 最快；2) 日志第 2 行的 "(pid N)"；3) 最后才扫 /proc（用 read 内建，不 fork）
pid=""
for p in $(pidof recovery 2>/dev/null); do
    case "$p" in ''|*[!0-9]*) continue ;; esac
    if [ -z "$pid" ] || [ "$p" -lt "$pid" ]; then pid=$p; fi
done
if [ -z "$pid" ]; then
    pid=$(sed -n '2p' /tmp/recovery.log 2>/dev/null | sed -n 's/.*(pid *\([0-9][0-9]*\)).*/\1/p')
fi
if [ -z "$pid" ]; then
    for d in /proc/[0-9]*; do
        read c < "$d/comm" 2>/dev/null || continue
        [ "$c" = "recovery" ] || continue
        p=${d#/proc/}
        if [ -z "$pid" ] || [ "$p" -lt "$pid" ]; then pid=$p; fi
    done
fi
[ -z "$pid" ] && exit 0

# ---- 等 splash 画出来（recovery.log 里 "^gui2:" 那一行）----
# 启动时这一行往往已经写了，那就说明我们已在 splash 期间，直接冻，不再多等。
already=0
grep -q "^gui2:" /tmp/recovery.log 2>/dev/null && already=1
i=0
while [ "$already" -eq 0 ] && [ "$i" -lt 200 ]; do
    grep -q "^gui2:" /tmp/recovery.log 2>/dev/null && break
    i=$((i + 1))
    sleep 0.05
done
[ "$already" -eq 0 ] && sleep 0.6

kill -0 "$pid" 2>/dev/null || exit 0

# 冻屏期间只要用户点了 GUI 里的按钮（gui2 的 nf_start_job 会把作业日志落到
# /tmp/nf_run.log），就把 recovery 立刻解冻——否则界面切换/重绘要等到 10 s 结束
# 才一次性生效，看起来就是“闪一下到别的界面又回来”。
_job_seen() {
    [ -f /tmp/nf_gui_job ] && return 0
    [ -f /tmp/nf_run.log ] || return 1
    # nf_start_job 一启动就把 nf_run.log 截成 0 字节，不能只看“非空”，
    # 要看 mtime 是否晚于本次冻屏起点（空文件同样算作业已启动）。
    if [ -f /tmp/.nfsplash_mark ]; then
        find /tmp/nf_run.log -newer /tmp/.nfsplash_mark 2>/dev/null | grep -q . && return 0
        return 1
    fi
    return 0
}
: > /tmp/.nfsplash_mark 2>/dev/null
_job_seen && { nf_note "[splash] 已有 GUI 作业在跑，跳过冻结"; rm -f /tmp/.nfsplash_mark; exit 0; }

kill -STOP "$pid" 2>/dev/null || exit 0
_jt=$(date +%s 2>/dev/null)
nf_note "[splash] 冻结 recovery($pid) ${HOLD}s（gui2 已出现=$already）"
_held=0
while [ "$_held" -lt "$((HOLD * 10))" ]; do
    if _job_seen; then
        nf_note "[splash] 检测到 GUI 作业启动，提前解冻（已停留 $((_held / 10)).$((_held % 10)) s）"
        break
    fi
    sleep 0.1
    _held=$((_held + 1))
done
kill -CONT "$pid" 2>/dev/null
rm -f /tmp/.nfsplash_mark 2>/dev/null
if [ "$_held" -ge "$((HOLD * 10))" ]; then
    nf_note "[splash] 已恢复 recovery($pid)（满 ${HOLD}s）"
else
    nf_note "[splash] 已恢复 recovery($pid)（提前解冻，停留 $((_held / 10)).$((_held % 10)) s）"
fi
exit 0
