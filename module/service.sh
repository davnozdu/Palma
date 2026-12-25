#!/system/bin/sh
# Boot hook: load the EPD internals module, then apply the saved preset.
MODDIR=${0%/*}
KO="$MODDIR/onyx_epd_api.ko"
CONF=/data/adb/onyxepd.conf
LOG=/data/adb/onyxepd.log
CTL="$MODDIR/ctl.sh"
P=/sys/module/onyxepd/parameters

exec >>"$LOG" 2>&1
echo "--- $(date) boot hook"

i=0
while [ $i -lt 30 ]; do
    [ -d /sys/module ] && break
    sleep 1; i=$((i + 1))
done
[ -d "$P" ] || { insmod "$KO" && echo "insmod ok" || echo "insmod failed"; }

# default launcher chosen by the user (ctl.sh home): set it FIRST, before anything that waits for the OEC service,
# which lives in the (possibly disabled) stock launcher process and can come up a minute late.
if [ -s /data/adb/onyxepd.home ]; then
    ( sh "$CTL" home ensure; sleep 30; sh "$CTL" home apply ) </dev/null >>"$LOG" 2>&1 &
fi

i=0
while [ $i -lt 180 ]; do
    [ "$(getprop sys.boot_completed)" = "1" ] && break
    sleep 2; i=$((i + 2))
done
echo "boot_completed=$(getprop sys.boot_completed)"

# apps that must keep playing/syncing with the screen off (one package per line); Doze would pause them after a while
if [ -s /data/adb/onyxepd.idlewl ]; then
    while read -r pk; do [ -n "$pk" ] && cmd deviceidle whitelist "+$pk" >/dev/null 2>&1; done < /data/adb/onyxepd.idlewl
    echo "doze whitelist applied"
fi

# Safety net for the volumes overlay: a broken audio_policy_volumes.xml makes audioserver report STREAM_MUSIC max
# volume 0, and then EVERY Bluetooth start dies in Avrcp_ext.<init> with "divide by zero" — a crash loop that looks
# like a Bluetooth fault. Quarantine the overlay so the next boot falls back to the stock curve.
MV=$(dumpsys audio 2>/dev/null | sed -n '/^- STREAM_MUSIC:/,/^- STREAM_[A-Z]/p' | sed -n 's/^ *Max: *//p' | head -1)
if [ "$MV" = "0" ]; then
    VF="$MODDIR/system/vendor/etc/audio_policy_volumes.xml"
    if [ -f "$VF" ]; then
        mv "$VF" "$VF.broken"
        echo "$(date '+%F %T') guard: STREAM_MUSIC max volume is 0 (broken volumes overlay) — quarantined as audio_policy_volumes.xml.broken, reboot to restore the stock curve"
    else
        echo "$(date '+%F %T') guard: STREAM_MUSIC max volume is 0 and no volumes overlay is installed — audio policy itself is suspect"
    fi
fi

# Bluetooth codec properties (AAC VBR, codec list); restarts Bluetooth only when something actually changed
sh "$MODDIR/btcodec.sh" apply </dev/null &

# Do not pause music when the screen is locked: Onyx's power manager (AudioUnit) sends a media Pause and grabs audio focus
# on every lock unless this "low power audio wakelock" timeout is set (in ms, kept in memory only). 0 = stock behaviour.
# Sent several times: right after boot the power manager may not be listening yet.
if [ ! -f /data/adb/onyxepd.pausemusic ]; then
    ( for d in 5 35 80; do sleep $d
        am broadcast -a onyx.action.pm.set.lowwork.audio.timeout --el args_timeout 36000000 >/dev/null 2>&1
      done ) </dev/null >/dev/null 2>&1 &
fi

# the OEC binder service answers late; wait until a getter returns a sane value
i=0
while [ $i -lt 60 ]; do
    V=$(service call oec_service 47 2>/dev/null | awk '{print $3}')
    case "$V" in ""|*ffffffff*) sleep 2; i=$((i + 1)); continue ;; esac
    break
done
echo "oec ready after $((i * 2))s (gcInterval reply $V)"
[ -s /data/adb/onyxepd.mono ] && sh "$CTL" mono "$(cat /data/adb/onyxepd.mono)"

if [ -s "$CONF" ]; then
    if [ -f /data/adb/onyxepd.failed ]; then
        echo "previous apply failed; skipping (remove /data/adb/onyxepd.failed to retry)"
    else
        touch /data/adb/onyxepd.failed

        PRESET=$(grep -m1 '^preset=' "$CONF" | cut -d= -f2)
        [ -n "$PRESET" ] && sh "$CTL" preset "$PRESET" && echo "preset=$PRESET applied"

        while read -r kind key val; do
            case "$kind" in
            oec) case "$key" in
                 gcscroll) sh "$CTL" gcscroll "$val" ;;
                 *) sh "$CTL" set "$key" "$val" ;;
                 esac ;;
            ebc) [ "$key" = "a2_mode_type" ] && sh "$CTL" a2type "$val" ;;
            wf)  echo "wf override not applied automatically (unsafe)" ;;
            esac
        done < "$CONF"

        rm -f /data/adb/onyxepd.failed
        echo "done: $(sh "$CTL" status | head -1)"
    fi
else
    echo "no config, nothing to apply"
fi

# Start optional daemons before delayed re-apply so they are up immediately
[ -f /data/adb/onyxepd.web ]       && sh "$CTL" web start && echo "web started"
[ -f /data/adb/onyxepd.pin ]       && sh "$CTL" pin on 1 && echo "scheme pinned"
echo 60 > /proc/sys/vm/swappiness 2>/dev/null

# storage: UFS is flash, so noop beats cfq; larger read-ahead helps big books/PDFs. Volatile -> set at every boot.
for q in /sys/block/sd[a-f]/queue; do
    echo noop > "$q/scheduler" 2>/dev/null
    echo 512 > "$q/read_ahead_kb" 2>/dev/null
done
for q in /sys/block/dm-*/queue; do echo 512 > "$q/read_ahead_kb" 2>/dev/null; done
echo "storage tuning applied"

# vendor init.target.rc writes sched_boost=1 at boot and never clears it: big cores then idle at max freq.
echo 0 > /proc/sys/kernel/sched_boost 2>/dev/null && echo "sched_boost cleared"

# no modem/SIM hardware on this board: telephony helper daemons only waste RAM. NOT touched: cnss-daemon, dpmd (Wi-Fi)
for svc in vendor.ims_rtp_daemon vendor.imsqmidaemon vendor.imsrcsservice vendor.imsdatadaemon \
           vendor.ipacm vendor.ipacm-diag vendor.port-bridge; do
    stop "$svc" 2>/dev/null
done
echo "telephony helper daemons stopped"
# optimize: stopping HAL services while system_server is still connecting to them hung it (watchdog restart loop),
# so wait for a finished boot plus a quiet minute first
if [ -f /data/adb/onyxepd.opt ]; then
    ( while [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 3; done; sleep 90; sh "$CTL" optimize apply ) </dev/null >>"$LOG" 2>&1 &
fi

setsid sh "$MODDIR/homeguard.sh" </dev/null >/dev/null 2>&1 & echo "app guard started"
# Keep screen-off playback alive: BOOX freezes background apps (a playing one too) and Onyx's "do not pause
# audio on lock" window lives in memory only. Off with: touch /data/adb/onyxepd.nokeepalive
[ -f /data/adb/onyxepd.nokeepalive ] || { setsid sh "$MODDIR/keepalive.sh" </dev/null >/dev/null 2>&1 & echo "playback keepalive started"; }
# an app that still runs a foreground service (a player) must not be frozen by the freeze detector (1 = protected)
settings put global freeze_inactive_detect_include_foreground_service 1 2>/dev/null
if [ -f /data/adb/onyxepd.autolight ]; then setsid sh "$MODDIR/autolight.sh" 6 </dev/null >/dev/null 2>&1 & echo "autolight started"; fi
sh "$MODDIR/tcon.sh" apply && echo "tcon tuning applied"
if { [ -f /data/adb/onyxepd.wake ] || [ -f /data/adb/onyxepd.tcon ]; }; then setsid sh "$MODDIR/wake.sh" 1 </dev/null >/dev/null 2>&1 & echo "wake watcher started"; fi
if [ -f /data/adb/onyxepd.smart.on ]; then setsid sh "$MODDIR/smartd.sh" </dev/null >/dev/null 2>&1 & echo "smart profile started"; fi
if [ -f /data/adb/onyxepd.boost.on ]; then setsid sh "$MODDIR/boostd.sh" </dev/null >/dev/null 2>&1 & echo "touch boost started"; fi
if [ -f /data/adb/onyxepd.cpud ]; then setsid sh "$MODDIR/cpud.sh" </dev/null >/dev/null 2>&1 & echo "cpu daemon started"; fi

# the OEC service accepts per-app values only once an app is resumed, so
# re-apply a couple of times while the user is still on the launcher
if [ -n "$PRESET" ]; then
    for d in 20 45; do
        sleep "$d"
        sh "$CTL" preset "$PRESET" >/dev/null 2>&1 && echo "re-applied at +${d}s"
    done
fi
