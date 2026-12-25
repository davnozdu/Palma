#!/system/bin/sh
# wake.sh — clear ghosting automatically when the reader wakes up.
#
# Uses DRM DPMS / EBC sleep state to detect actual screen-on transitions,
# working reliably even when reading in daylight with frontlight at 0.

DPMS=/sys/class/drm/card0-DSI-1/dpms
EBCSLEEP=/sys/class/ebc/sleep
BL=/sys/class/backlight/onyx_bl_br/brightness
FLAG=/data/adb/onyxepd.wake
TCONF=/data/adb/onyxepd.tcon
MODDIR=${0%/*}
PIDF=/data/adb/onyxepd.wake.pid
LOG=/data/adb/onyxepd.log
DELAY=${1:-1}

if [ -f "$PIDF" ]; then
    old=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$old" ] && [ "$old" != "$$" ] && [ -d "/proc/$old" ]; then
        run=$(tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null)
        case "$run" in
        *wake.sh*) exit 0 ;;
        *) rm -f "$PIDF" ;;
        esac
    else
        rm -f "$PIDF"
    fi
fi
echo $$ > "$PIDF"

screen_state() {
    if [ -r "$DPMS" ]; then
        [ "$(cat "$DPMS" 2>/dev/null)" = "On" ] && echo 1 || echo 0
        return
    fi
    if [ -r "$EBCSLEEP" ]; then
        [ "$(cat "$EBCSLEEP" 2>/dev/null)" = "0" ] && echo 1 || echo 0
        return
    fi
    b=$(cat "$BL" 2>/dev/null)
    case "$b" in ''|0|*[!0-9]*) echo 0 ;; *) echo 1 ;; esac
}

prev=$(screen_state)
while [ -f "$FLAG" ] || [ -f "$TCONF" ]; do
    cur=$(screen_state)
    if [ "$prev" = "0" ] && [ "$cur" = "1" ]; then
        sleep "$DELAY"
        if [ -f "$FLAG" ]; then
            # GC16 full repaint, about 0.45 s; ebc/update = 1 would run INIT and keep the screen white for a second
            service call SurfaceFlinger 16711715 i32 98 >/dev/null 2>&1 && \
                echo "$(date '+%F %T') wake: full gc refresh" >> "$LOG"
        fi
        # sleep resets the TCON registers: re-apply the saved tuning (twice, the TCON wakes late)
        if [ -f "$TCONF" ]; then
            sh "$MODDIR/tcon.sh" apply >> "$LOG" 2>&1
            sleep 3
            sh "$MODDIR/tcon.sh" apply >> "$LOG" 2>&1
            echo "$(date '+%F %T') wake: tcon tuning re-applied" >> "$LOG"
        fi
    fi
    prev=$cur
    sleep 1
done

rm -f "$PIDF"
