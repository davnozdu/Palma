#!/system/bin/sh
# smartd.sh — adaptive refresh profile: per app group, and fast while swiping, quality while reading.
#
# * No polling: sleeps in a blocking getevent (touchscreen + keys). Zero CPU idle / screen off.
# * App group: on input, at most once per 3 s (+ a re-check after 4 s) it asks which app is in front and whether
#   audio is playing, then sets A2 frame count (turbo) and gcInterval through the OEC service.
# * Swipe detection: a flood of touch lines (>= scroll_lines within one second) switches to the group's fast
#   "scroll" turbo at once; when touches stop for ~1.5 s the group's quality profile returns.
# * Text density (ctl.sh mono, /data/adb/onyxepd.mono) follows too: the chosen value everywhere, firmware 10 for video.
# * Dither threshold (param dither, default 128): the firmware's 255 for ordinary apps makes pictures grainy.
# Config /data/adb/onyxepd.smart is re-read on every decision, so edits apply live. Nothing is written to /data
# except the log line on a change.
#
#   param keys all|paging   (all: volume keys page in every app [firmware setting]; paging: only apps marked "paging")
#   profile <group> <turbo> <gc> [scroll_turbo|-] [contrast, default 30; shipped profiles use 60 and 30 for video]    app <package> <group> [video] [paging]    param scroll_lines <n>
# usage: smartd.sh | smartd.sh once
MODDIR=${0%/*}
FLAG=/data/adb/onyxepd.smart.on
CONF=/data/adb/onyxepd.smart
HOLD=/data/adb/onyxepd.smart.hold
PIDF=/data/adb/onyxepd.smart.pid
LOG=/data/adb/onyxepd.log
MONO=/data/adb/onyxepd.mono
STATE=/dev/.onyxepd.smart.cur
GROUPF=/dev/.onyxepd.smart.group
SCROLLF=/dev/.onyxepd.smart.scroll
MARK=/dev/.onyxepd.smart.mark
REF=/dev/.onyxepd.smart.ref
PAGEF=/dev/.onyxepd.smart.paging

default_conf() {
cat <<'EOT'
profile reader 1 30 4 60
profile news 3 60 6 60
profile social 6 120 6 60
profile video 6 999 - 30
profile default 3 120 5 60
profile launcher 6 120 6 60
app com.flyersoft.moonreaderp reader paging
app com.onyx.kreader reader paging
app org.telegram.messenger social video
app com.android.chrome news video
app com.microsoft.emmx news video
app org.mozilla.firefox news video
app org.mozilla.firefox_beta news video
app com.opera.browser news video
app com.brave.browser news video
app com.vivaldi.browser news video
app com.duckduckgo.mobile.android news video
app com.yandex.browser news video
app com.kiwibrowser.browser news video
app com.google.android.apps.magazines news video
app com.google.android.googlequicksearchbox news video
param scroll_lines 60
param keys all
param dither 128
EOT
}
[ -s "$CONF" ] || default_conf > "$CONF"

apply_profile() {  # group why [scroll]
    t=""; g=""; s=""; c=""; h=128
    while read -r kind n tt gg ss cc _; do
        [ "$kind" = param ] && [ "$n" = dither ] && h=$tt
        [ "$kind" = profile ] && [ "$n" = "$1" ] && { t=$tt; g=$gg; s=$ss; c=$cc; }
    done < "$CONF"
    [ -n "$t" ] || { t=3; g=120; s=""; }
    [ "$s" = "-" ] && s=""
    [ -n "$c" ] || c=30
    d=10; [ "$1" != video ] && [ -s "$MONO" ] && read -r d < "$MONO"
    mode=quality
    [ "$3" = scroll ] && [ -n "$s" ] && { t=$s; mode=scroll; }
    cur=""; [ -r "$STATE" ] && read -r cur < "$STATE"
    [ "$cur" = "$t/$g/$c/$d/$h" ] && return
    service call oec_service 42 i32 "$t" i32 1 >/dev/null 2>&1
    service call oec_service 46 i32 "$g" i32 1 >/dev/null 2>&1
    service call oec_service 31 i32 "$c" i32 1 >/dev/null 2>&1
    service call oec_service 37 i32 "$d" i32 1 >/dev/null 2>&1
    service call oec_service 53 i32 "$h" i32 1 >/dev/null 2>&1
    echo "$t/$g/$c/$d/$h" > "$STATE"
    echo "$(date '+%F %T') smart: $1 $mode turbo=$t gc=$g contrast=$c density=$d dither=$h ($2)" >> "$LOG"
    [ "$ONCE" = 1 ] && echo "decision: $1 $mode turbo=$t gc=$g contrast=$c density=$d dither=$h ($2)"
}

oecint() { printf '%d' "0x$(service call oec_service "$1" 2>/dev/null | awk '{print $3; exit}')" 2>/dev/null; }

# The firmware puts its own values back when it starts some apps, so what we applied last is not proof of what is set now:
# forget it if the live values differ, and the profile is applied again.
check_live() {
    [ -r "$STATE" ] || return
    read -r cur < "$STATE"
    [ "$cur" = "$(oecint 43)/$(oecint 47)/$(oecint 32)/$(oecint 38)/$(oecint 52)" ] || rm -f "$STATE"
}

evaluate() {
    pkg=$(dumpsys activity activities 2>/dev/null | grep -m1 mResumedActivity | sed 's/.* u0 \([^/ ]*\).*/\1/')
    group=default; vid=""; fl=""
    while read -r kind a b c d; do
        [ "$kind" = app ] && [ "$a" = "$pkg" ] && { group=$b; fl="$c $d"; break; }
    done < "$CONF"
    case " $fl " in *" video "*) vid=video ;; esac
    case " $fl " in *" paging "*) : > "$PAGEF" ;; *) rm -f "$PAGEF" ;; esac
    why="$pkg"
    if [ -f "$HOLD" ]; then
        read -r hg hp < "$HOLD"
        if [ "$hp" = "$pkg" ]; then group=$hg; why="$pkg, held"; vid=""
        else rm -f "$HOLD"; fi
    fi
    if [ "$vid" = video ]; then
        n=$(dumpsys audio 2>/dev/null | grep -c 'state:started')
        [ "$n" -gt 0 ] && { group=video; why="$pkg, audio playing"; }
    fi
    echo "$group $why" > "$GROUPF"
    if [ -f "$SCROLLF" ]; then apply_profile "$group" "$why" scroll; else check_live; apply_profile "$group" "$why"; fi
}

start_scroll() {
    : > "$SCROLLF"; : > "$MARK"
    read -r g w < "$GROUPF" 2>/dev/null
    apply_profile "${g:-default}" "$w" scroll
    (   while :; do
            : > "$REF"; sleep 1.5
            [ "$MARK" -nt "$REF" ] || break
        done
        restore_quality ) &
}

restore_quality() {
    rm -f "$SCROLLF"
    g=default; w=""
    [ -r "$GROUPF" ] && read -r g w < "$GROUPF"
    apply_profile "$g" "$w"
}

if [ "$1" = once ]; then ONCE=1; evaluate; exit 0; fi

if [ -f "$PIDF" ]; then
    old=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$old" ] && [ "$old" != "$$" ] && [ -d "/proc/$old" ]; then
        case "$(tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null)" in *smartd.sh*) exit 0 ;; esac
    fi
fi
echo $$ > "$PIDF"
cleanup() { [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] && rm -f "$PIDF"; rm -f "$SCROLLF" "$PAGEF"; }
trap 'cleanup; exit 0' TERM INT

THR=60; KEYS=all
while read -r kind a b _; do
    [ "$kind" = param ] && { [ "$a" = scroll_lines ] && THR=$b; [ "$a" = keys ] && KEYS=$b; }
done < "$CONF"
rm -f "$SCROLLF" "$STATE"
evaluate

NEXT=0; CNT=0; LASTS=$SECONDS; KC=0; KS=0
getevent -q 2>/dev/null | while [ -f "$FLAG" ]; do
    read -r _line || break
    if [ -f "$SCROLLF" ]; then : > "$MARK"; continue; fi
    case "$_line" in
    *"0001 0073 00000001"|*"0001 0072 00000001")      # volume key pressed: paging only in apps marked "paging"
        if [ "$KEYS" = all ] || [ -f "$PAGEF" ]; then
            [ $((SECONDS - KS)) -ge 2 ] && { KC=0; KS=$SECONDS; }
            KC=$((KC + 1))
            [ "$KC" -ge 3 ] && { start_scroll; KC=0; continue; }
        fi ;;
    esac
    [ "$SECONDS" != "$LASTS" ] && { CNT=0; LASTS=$SECONDS; }
    CNT=$((CNT + 1))
    if [ "$CNT" -ge "$THR" ]; then
        start_scroll; CNT=0
    elif [ "$SECONDS" -ge "$NEXT" ]; then
        NEXT=$((SECONDS + 3))
        evaluate
        ( sleep 4; [ -f "$FLAG" ] && [ ! -f "$SCROLLF" ] && evaluate ) &
    fi
done

cleanup
