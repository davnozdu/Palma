#!/system/bin/sh
# autolight.sh — ambient-light driven frontlight for the Palma.

BR=/sys/class/backlight/onyx_bl_br/brightness
CT=/sys/class/backlight/onyx_bl_ct/brightness
DPMS=/sys/class/drm/card0-DSI-1/dpms
EBCSLEEP=/sys/class/ebc/sleep
FLAG=/data/adb/onyxepd.autolight
PIDF=/data/adb/onyxepd.autolight.pid
LUXF=/data/adb/onyxepd.lux
INTERVAL=${1:-6}

if [ -f "$PIDF" ]; then
    old=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$old" ] && [ "$old" != "$$" ] && [ -d "/proc/$old" ]; then
        run=$(tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null)
        case "$run" in
        *autolight.sh*) exit 0 ;;
        *) rm -f "$PIDF" ;;
        esac
    else
        rm -f "$PIDF"
    fi
fi
echo $$ > "$PIDF"
# whatever stops us (kill, flag removed), the user's own screen timeout must come back
trap 'cleanup; exit 0' TERM INT HUP
[ -f /data/adb/onyxepd.sot ] && [ ! -f /data/adb/onyxepd.hold ] && settings put system screen_off_timeout "$(cat /data/adb/onyxepd.sot)" 2>/dev/null && rm -f /data/adb/onyxepd.sot /data/adb/onyxepd.held

screen_is_off() {
    if [ -r "$DPMS" ] && [ "$(cat "$DPMS" 2>/dev/null)" != "On" ]; then
        return 0
    fi
    wakefulness=$(dumpsys power 2>/dev/null | sed -n 's/^ *mWakefulness=//p' | head -1)
    case "$wakefulness" in
        Asleep|Dozing|Dreaming) return 0 ;;
    esac
    if [ -r "$DPMS" ]; then
        return 1
    fi
    if [ -r "$EBCSLEEP" ]; then
        [ "$(cat "$EBCSLEEP" 2>/dev/null)" = "1" ] && return 0
        return 1
    fi
    b=$(cat "$BR" 2>/dev/null)
    [ -z "$b" ] || [ "$b" = "0" ]
}

blank_frontlight() {
    [ "$(cat "$BR" 2>/dev/null)" = "0" ] || echo 0 > "$BR" 2>/dev/null
    [ "$(cat "$CT" 2>/dev/null)" = "0" ] || echo 0 > "$CT" 2>/dev/null
}

lux_now() {
    dumpsys sensorservice 2>/dev/null | awk '
        /: last [0-9]+ events/ { sec = ($0 ~ /Ambient Light/) }
        sec && /\(ts=/ { last = $0 }
        END { print last }' | sed -n 's/.*) \([0-9.]*\),.*/\1/p'
}

median5() { printf '%s\n' "$@" | sort -n | sed -n '3p'; }

# lux -> "brightness warm" (brightness 0..28, warm 0..24; higher warm = yellower)
# E-Ink is reflective: the frontlight matters most in dim rooms and fades out in bright light / sun.
# The old table was a set of hard steps — 8/28 at 499 lux but 4/28 at 500 lux, and 2/28 in a dark room —
# so ALS noise around a step made the frontlight pump (two "controllers" visibly fighting), and a dark room
# was unreadable. Interpolate between anchors instead; the dark end is a floor the user can move.
# Anchors, lux:brightness and lux:warmth.
FLOOR=$(cat /data/adb/onyxepd.lightfloor 2>/dev/null)
case "$FLOOR" in ''|*[!0-9]*) FLOOR=8 ;; esac
[ "$FLOOR" -gt 28 ] && FLOOR=28

light_for() {
    awk -v L="$1" -v F="$FLOOR" 'BEGIN {
        nb = split("0 8 5 7 30 7 100 9 300 10 600 8 1000 5 3000 2 10000 0", b, " ")
        nw = split("0 20 5 19 30 16 100 11 300 8 600 6 1000 4 3000 2 10000 0", w, " ")
        br = b[nb]; wa = w[nw]      # above the last anchor: full off
        for (i = 1; i + 3 <= nb; i += 2) {
            if (L <= b[i + 2]) {
                br = (b[i + 2] > b[i]) ? b[i + 1] + (b[i + 3] - b[i + 1]) * (L - b[i]) / (b[i + 2] - b[i]) : b[i + 1]
                break
            }
        }
        for (i = 1; i + 3 <= nw; i += 2) {
            if (L <= w[i + 2]) {
                wa = (w[i + 2] > w[i]) ? w[i + 1] + (w[i + 3] - w[i + 1]) * (L - w[i]) / (w[i + 2] - w[i]) : w[i + 1]
                break
            }
        }
        br = int(br + 0.5); wa = int(wa + 0.5)
        if (L < 30 && br < F) br = F        # dark room: the frontlight is the only light source
        if (br > 28) br = 28; if (br < 0) br = 0
        if (wa > 24) wa = 24; if (wa < 0) wa = 0
        printf "%d %d\n", br, wa
    }'
}

# The firmware has its own automatic frontlight (CTMController). With both on, each pulls brightness and warmth to its own
# value every few seconds and the light never rests. Ours runs alone; the saved firmware switches come back in cleanup.
STOCKF=/data/adb/onyxepd.stockauto
stock_auto_off() {
    for k in key_auto_ctm_brightness key_auto_ctm_temperature; do
        [ "$(settings get global $k 2>/dev/null)" = 1 ] || continue
        grep -qx "global $k" "$STOCKF" 2>/dev/null || echo "global $k" >> "$STOCKF"
        settings put global $k 0 2>/dev/null
    done
}
stock_auto_restore() {
    [ -f "$STOCKF" ] || return
    while read -r ns k; do settings put "$ns" "$k" 1 </dev/null 2>/dev/null; done < "$STOCKF"
    rm -f "$STOCKF"
}

# smooth OLD NEW -> a quarter of the way to NEW, at least one step, so it always arrives (OLD empty = take NEW at once)
smooth() {
    case "$1" in ''|-*) echo "$2" ;; *) sd=$(( ($2 - $1) / 4 ))
       [ "$sd" = 0 ] && { [ "$2" -gt "$1" ] && sd=1; [ "$2" -lt "$1" ] && sd=-1; }
       echo $(( $1 + sd )) ;; esac
}

# extra warmth by local time: night reading gets the yellowest light
time_warm() {
    h=$(date +%H); h=${h#0}; [ -z "$h" ] && h=0
    if   [ "$h" -ge 23 ] || [ "$h" -lt 6 ]; then echo 4
    elif [ "$h" -ge 21 ]; then echo 3
    elif [ "$h" -ge 19 ]; then echo 2
    elif [ "$h" -ge 6 ] && [ "$h" -lt 8 ]; then echo 1
    else echo 0; fi
}

# camera sample -> warmth delta: amber light (2700 K) +5 .. blue/cool light (8000 K+) -5
# (the frontlight only has a warm<->cool axis: it follows the room along that axis)
# In a dark room the rear camera sees our own frontlight, not the room: sampling there made the light go
# cool right after the ALS had made it warm (the visible "fighting"). Below 30 lux the camera gets no say.
cam_delta() {
    [ "$CAMK" -gt 0 ] || { echo 0; return; }
    [ "${M:-0}" -ge 30 ] || { echo 0; return; }
    d=$(( (4200 - CAMK) / 300 ))
    [ "$d" -gt 6 ] && d=6
    [ "$d" -lt -5 ] && d=-5
    echo "$d"
}

cam_poll() {
    [ -f "$CAMF" ] || { CAMK=0; rm -f "$CCTF"; return; }
    [ "${M:-0}" -ge 30 ] || return          # dark room: the frame would be our own frontlight
    now=$(date +%s)
    age=$((now - CAMLAST))
    need=0
    [ "$age" -ge "$CAMINT" ] && need=1
    # light level jumped (lamp on/off, moved to another room): look again, at most every 20 s
    if [ "$need" = 0 ] && [ "$age" -ge 20 ] && [ "$CAMLUX" -ge 0 ]; then
        [ "${M:-0}" -gt $((CAMLUX * 2 + 10)) ] && need=1
        [ $(( ${M:-0} * 2 + 10 )) -lt "$CAMLUX" ] && need=1
    fi
    [ "$need" = 1 ] || return
    CAMLAST=$now; CAMLUX=${M:-0}
    r=$("$MODDIR/camcct.sh" 2>/dev/null) && {
        CAMK=${r%% *}; CAMT=$now; echo "$CAMK" > "$CCTF" 2>/dev/null; return; }
    # unusable frame (covered/dark/busy): keep the last value for 20 min, then forget it
    if [ $((now - CAMT)) -gt 1200 ]; then CAMK=0; rm -f "$CCTF"; fi
}

timeout_restore() {
    [ -f "$SOTF" ] || { rm -f "$HELDF"; return; }
    v=$(cat "$SOTF" 2>/dev/null)
    case "$v" in ''|*[!0-9]*) ;; *) settings put system screen_off_timeout "$v" 2>/dev/null ;; esac
    rm -f "$SOTF" "$HELDF"
}

timeout_extend() {
    cur=$(settings get system screen_off_timeout 2>/dev/null)
    case "$cur" in ''|*[!0-9]*) return ;; esac
    if [ "$cur" -ne "$EXTMS" ]; then
        [ -f "$SOTF" ] || echo "$cur" > "$SOTF"
        settings put system screen_off_timeout "$EXTMS" 2>/dev/null
    fi
    date +%s > "$HELDF"
}

# --- hold-in-hand, event driven -------------------------------------------------
# MotionWatch (resident, started once) arms the hardware motion/stationary trigger
# sensors and writes "<held|still> <epoch>" to MWSTATE only when something happens.
# Here we merely read that file: no sensor polling at all.
MWSTATE=/data/local/tmp/motion.state
MWPID=/data/adb/onyxepd.motion.pid
MWJAR=/data/local/tmp/camprobe.jar

mw_alive() {
    p=$(cat "$MWPID" 2>/dev/null)
    [ -n "$p" ] && [ -d "/proc/$p" ] && case "$(tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)" in *MotionWatch*) return 0 ;; esac
    return 1
}

mw_kill() {
    for p in /proc/[0-9]*; do
        case "$(tr '\0' ' ' < $p/cmdline 2>/dev/null)" in
        "app_process "*MotionWatch*|"su 1000 -c CLASSPATH="*MotionWatch*|"/system/bin/sh -c CLASSPATH="*MotionWatch*)
            kill "${p#/proc/}" 2>/dev/null ;;
        esac
    done
    rm -f "$MWPID"
}

mw_start() {
    cmp -s "$MODDIR/camprobe.jar" "$MWJAR" 2>/dev/null || { cp "$MODDIR/camprobe.jar" "$MWJAR" && chmod 644 "$MWJAR"; }
    : > "$MWSTATE"; chmod 666 "$MWSTATE"
    setsid su 1000 -c "CLASSPATH=$MWJAR app_process /system/bin MotionWatch $MWSTATE" </dev/null >/dev/null 2>&1 &
    n=0
    while [ "$n" -lt 8 ]; do
        sleep 0.5; n=$((n + 1))
        for p in /proc/[0-9]*; do
            case "$(tr '\0' ' ' < $p/cmdline 2>/dev/null)" in
            "app_process "*MotionWatch*) echo "${p#/proc/}" > "$MWPID"; return ;;
            esac
        done
    done
}

# held -> long timeout at once; still for 40 s (+5 s the sensor needs) -> user's value back
hold_poll() {
    if [ ! -f "$HOLDF" ]; then
        mw_alive && mw_kill
        [ -f "$SOTF" ] && { HELD=0; timeout_restore; }
        return
    fi
    mw_alive || mw_start
    read -r st ts < "$MWSTATE" 2>/dev/null
    case "$ts" in ''|*[!0-9]*) return ;; esac
    now=$(date +%s)
    case "$st" in
    held)  [ "$HELD" = 1 ] || { HELD=1; timeout_extend; } ;;
    # also covers a stale SOTF left by a killed predecessor
    still) { [ "$HELD" = 1 ] || [ -f "$SOTF" ]; } && [ $((now - ts)) -ge 40 ] && { HELD=0; timeout_restore; } ;;
    esac
}

# Stop-time cleanup, only while we still own the pid file: a successor that already
# started (restart race) owns the helper and the saved timeout, hands off.
cleanup() {
    [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] || return
    timeout_restore
    stock_auto_restore
    mw_kill
    rm -f "$PIDF"
}

# interruptible sleep: lets the TERM trap (timeout restore) run at once
nap() { sleep "$1" & wait $!; }

# move $1 toward $2 by at most $3
approach() {
    d=$(( $2 - $1 ))
    if   [ "$d" -gt "$3" ]; then echo $(( $1 + $3 ))
    elif [ "$d" -lt -"$3" ]; then echo $(( $1 - $3 ))
    else echo "$2"; fi
}

IDLE=0
S1=0; S2=0; S3=0; S4=0; S5=0
SMB=""; SMC=""          # smoothed brightness / warmth targets
PEND=""; PENDN=0; ZN=0
LOG=/data/adb/onyxepd.log
# the daemon logs every light change now; keep the log bounded
[ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 524288 ] && { tail -c 262144 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"; }
BIASF=/data/adb/onyxepd.ctbias
MIXF=/data/adb/onyxepd.ctmix
CAMF=/data/adb/onyxepd.camlight   # flag: take room colour from the rear camera
CCTF=/data/adb/onyxepd.cct        # last room colour temperature (K), for the web UI
CAMINT=300                        # seconds between camera samples
CAMK=0; CAMT=0; CAMLAST=0; CAMLUX=-1
WAKE=1; FAST=0; GLIDE=0
MODDIR=${0%/*}
HOLDF=/data/adb/onyxepd.hold      # flag: keep the screen on while the reader is in a hand
HELDF=/data/adb/onyxepd.held      # present while the timeout is extended (for the web UI)
SOTF=/data/adb/onyxepd.sot        # the user's own screen_off_timeout, saved while extended
EXTMS=900000                      # screen-off timeout while held: 15 min
HELD=0

while [ -f "$FLAG" ]; do
    if screen_is_off; then
        blank_frontlight
        WAKE=1; nap 2; continue
    fi
    hold_poll
    L=$(lux_now); L=${L%%.*}
    case "$L" in ''|*[!0-9]*) L=0 ;; esac
    if [ "$WAKE" = 1 ]; then
        stock_auto_off &       # not to delay the first light after waking
        # just woke up / first run: seed the history so the first decision is
        # immediate, and let the next few ticks jump instead of glide
        S1=$L; S2=$L; S3=$L; S4=$L; S5=$L
        PEND=""; PENDN=0; ZN=3; IDLE=0; CAMLAST=0; FAST=3
    else
        S5=$S4; S4=$S3; S3=$S2; S2=$S1; S1=$L
    fi
    M=$(median5 "$S1" "$S2" "$S3" "$S4" "$S5")
    echo "$M" > "$LUXF" 2>/dev/null
    if [ "${M:-0}" -eq 0 ]; then ZN=$((ZN + 1)); else ZN=0; fi
    if [ -n "$M" ] && { [ "$M" -gt 0 ] || [ "$ZN" -ge 3 ]; }; then
        set -- $(light_for "$M")
        nb=$1; nc=$2
        # damp ALS noise: jump at once right after wake, glide by quarters afterwards
        if [ "$WAKE" = 1 ]; then SMB=$nb; SMC=$nc
        else SMB=$(smooth "$SMB" "$nb"); SMC=$(smooth "$SMC" "$nc"); nb=$SMB; nc=$SMC; fi
        # time-of-day warmth only matters when the light is actually on
        [ "$nb" -gt 0 ] && nc=$((nc + $(time_warm)))
        [ "$WAKE" = 1 ] || cam_poll        # on wake: apply the lux decision first, camera next tick
        [ "$nb" -gt 0 ] && nc=$((nc + $(cam_delta)))
        bias=$(cat "$BIASF" 2>/dev/null)
        case "$bias" in ''|*[!0-9-]*) bias=0 ;; esac
        nc=$((nc + bias))
        [ "$nc" -lt 0 ] && nc=0
        [ "$nc" -gt 24 ] && nc=24
        if [ "$nb $nc" = "$PEND" ]; then PENDN=$((PENDN + 1)); else PEND="$nb $nc"; PENDN=1; fi
        cb=$(cat "$BR" 2>/dev/null); cc=$(cat "$CT" 2>/dev/null)
        case "$cb" in ''|*[!0-9]*) cb=$nb ;; esac
        case "$cc" in ''|*[!0-9]*) cc=$nc ;; esac
        [ "$WAKE" = 1 ] && PENDN=2
        if [ "$PENDN" -ge 2 ]; then
            # The display may have entered standby while sampling lux or the camera.
            if screen_is_off; then
                blank_frontlight
                WAKE=1; nap 2; continue
            fi
            # glide: one step per tick, ticks are short while gliding (full jump right after wake)
            sb=1; sc=1
            # at rest, a target one step away is sensor noise: stay put
            if [ "$GLIDE" = 0 ] && [ "$FAST" = 0 ]; then
                [ $((nb - cb)) -le 1 ] && [ $((cb - nb)) -le 1 ] && [ "$nb" -gt 0 ] && nb=$cb
                [ $((nc - cc)) -le 1 ] && [ $((cc - nc)) -le 1 ] && nc=$cc
            fi
            if [ "$FAST" -gt 0 ]; then sb=28; sc=24; FAST=$((FAST - 1)); fi
            ab=$(approach "$cb" "$nb" "$sb")
            ac=$(approach "$cc" "$nc" "$sc")
            lg=""
            [ "$ab" != "$cb" ] && { echo "$ab" > "$BR" 2>/dev/null; lg="br $cb->$ab"; }
            [ -f "$MIXF" ] && [ "$ac" != "$cc" ] && { echo "$ac" > "$CT" 2>/dev/null; lg="$lg ct $cc->$ac"; }
            [ -n "$lg" ] && echo "$(date '+%F %T') light: lux=$M $lg (target $nb/$nc camk=${CAMK:-0})" >> "$LOG"
            if [ "$ab" = "$nb" ] && { [ ! -f "$MIXF" ] || [ "$ac" = "$nc" ]; }; then
                IDLE=$((IDLE + 1)); GLIDE=0; else IDLE=0; GLIDE=1; fi
        fi
    fi
    if [ "$WAKE" = 1 ]; then WAKE=0; nap 1; continue; fi
    if [ "$FAST" -gt 0 ] || [ "$GLIDE" = 1 ]; then nap 2; continue; fi
    if [ "$IDLE" -ge 5 ]; then nap $((INTERVAL * 3)); else nap "$INTERVAL"; fi
done

cleanup
