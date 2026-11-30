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
kill -STOP "$pid" 2>/dev/null || exit 0
nf_note "[splash] 冻结 recovery($pid) ${HOLD}s（gui2 已出现=$already）"
sleep "$HOLD"
kill -CONT "$pid" 2>/dev/null
nf_note "[splash] 已恢复 recovery($pid)"
exit 0
