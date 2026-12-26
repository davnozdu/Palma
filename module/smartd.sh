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
# * Video is brightened (param video_gain, default 1.4, 1 = off): midtones otherwise drown in black. SurfaceFlinger colour
#   matrix, so black stays black; only while the video profile is on, because it would also fade grey text.
# * Everything else gets the opposite (param text_contrast, shipped 1.3, 1 = off): greys darker, white stays white, for clearer text.
# * Outside video the tone follows what is on the screen, in any app (look_at_screen): a photo is brightened, more if it is
#   dark; a text page gets text_contrast; text with pictures stays neutral. A few rows of a screenshot are counted, in RAM only.
# * Ghosting (param clean 1|0): a gentle redraw about 2 s after a swipe or a tone change; after other changes only of
#   the bands where dark turned light since the last cleaning (DIRTM, from the same samples: the panel itself cannot be seen); then on a page that stays still after
#   3 minutes and every 10 minutes. It repaints in the REGAL mode; writing 1 to ebc/update flashes the screen white for a second. Never during video, never with the screen off.
# * Silent video (chat clips, GIFs) is played by the app itself and the system knows nothing of it: it is recognised by the
#   picture changing with no finger on the screen. Then: brighter if it fills the screen, no periodic GC (it flashes),
#   slower and cleaner A2 (turbo 4 at most). No redraws while it plays. A swipe means the clip is no longer watched:
#   the clip mode ends at once and the screen is cleaned as soon as the finger is off.
#   Panel updates alone prove nothing: Telegram sends 60 a second on a page that stands still. Only a picture that differs
#   in two looks in a row is a clip; anything less used to flip A2 on and off every 3 s, with a repaint each time.
# * Fast while moving, quality while reading (param quality 1|0): the app's own mode is Normal (real greys) and A2 is laid
#   over it as SurfaceFlinger's transient mode from the first touch until the picture has settled; clips and video keep it.
#   The reader group gets A2 only for swipes. No flash either way; switching the app's mode itself does flash.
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
GAINF=/dev/.onyxepd.smart.gain
WATCHF=/dev/.onyxepd.smart.watch
CLEANF=/dev/.onyxepd.smart.clean
MOVEF=/dev/.onyxepd.smart.moving
PREVF=/dev/.onyxepd.smart.prev
DIRTM=/dev/.onyxepd.smart.dirtmap
DIRTPCT=8; CLIPLOOK=4      # x 3 s
OWNERF=/dev/.onyxepd.smart.owner
MOVEPCT=8           # a smaller moving spot (sticker, typing dots) is not worth A2 for the whole page
FASTF=/dev/.onyxepd.smart.fast
QUALAPPS=/data/adb/onyxepd.smart.quality    # apps we have ever switched: the firmware stores the mode per app
DIRTYF=/dev/.onyxepd.smart.dirty
SGCF=/dev/.onyxepd.smart.scrollgc
DPMS=/sys/class/drm/card0-DSI-1/dpms
STILL1=180; STILL2=600
BB=/data/adb/magisk/busybox; [ -x "$BB" ] || BB=""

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
param video_gain 1.4
param text_contrast 1.3
param clean 1
param quality 1
EOT
}
[ -s "$CONF" ] || default_conf > "$CONF"

# Touch counter: the main loop writes a new number for every touch line. (Not file times: the shell's -nt sees whole seconds
# only and missed a finger that was still moving.) mark_now remembers it, touched tells whether it has changed since.
mark_now() { MK=""; read -r MK < "$MARK"; } 2>/dev/null
touched() { mk=""; read -r mk < "$MARK"; [ "$mk" != "$MK" ]; } 2>/dev/null

set_tone() {   # set_tone video|text <k> : only on a change (the matrix cannot be read back cheaply)
    [ -f "$FLAG" ] || return                                        # switched off while we were looking
    og=""; [ -r "$GAINF" ] && read -r og < "$GAINF"
    [ "$og" = "$1 $2" ] && return
    o=0                                                             # video: out = k*in, black stays black
    [ "$1" = text ] && o=$(awk -v k="$2" 'BEGIN { print 1 - k }')   # text: out = 1 - k*(1 - in), white stays white
    if [ "$2" = 1 ]; then service call SurfaceFlinger 1015 i32 0 >/dev/null 2>&1
    else service call SurfaceFlinger 1015 i32 1 f "$2" f 0 f 0 f 0 f 0 f "$2" f 0 f 0 f 0 f 0 f "$2" f 0 f "$o" f "$o" f "$o" f 1 >/dev/null 2>&1; fi
    echo "$1 $2" > "$GAINF"; : > "$DIRTYF"
    echo "$(date '+%F %T') smart tone: $1 $2 ($SEEN)" >> "$LOG"
}

# green samples in; "mid% bright% mean changed%" out; the samples are kept for the next comparison
LOOK_AWK='{ g=$2; n++; if ((getline o < prev) > 0) { d=g-o; if (d > 24 || d < -24) ch++; if (d > 60) up[int((n-1)/cols)]++ }; print g > cur
    if (g < 40) next; v++; sum+=g; if (g <= 215) m++; else w++ }
END { if (n) printf "%d %d %d %d", m*100/n, w*100/n, v ? sum/v : 0, ch*100/n
    rows=int((n+cols-1)/cols); while ((getline o < dirt) > 0) old[k++]=o; close(dirt)
    for (i=0; i<rows; i++) print old[i] + int(up[i]*100/cols) > dirt }'

look_at_screen() {   # sets CHG (percent changed since the last look), KIND=photo|text|mix|"" and DARK=1 for a dark photo; the matrix is not part of the screenshot
    KIND=""; DARK=0; CHG=0; shot=/dev/.onyxepd.shot.$BASHPID
    ( umask 077; screencap "$shot" >/dev/null 2>&1 )
    set -- $(od -An -tu4 -N8 "$shot" 2>/dev/null)
    if [ "${1:-0}" -gt 0 ] && [ "${2:-0}" -gt 0 ]; then
        bs=$(($1 * 4)); y=$(($2 / 20)); step=$(($2 / 15)); last=$(($2 - $2 / 20))
        # busybox runs its own applets without starting a program for each row: several times faster than toybox
        [ -f "$PREVF" ] || : > "$PREVF"; [ -f "$DIRTM" ] || : > "$DIRTM"
        SW=$1; SH=$2
        set -- $(ASH_STANDALONE=1 LOOK_AWK="$LOOK_AWK" ${BB:+"$BB"} sh -c '
            y=$2; while [ "$y" -lt "$4" ]; do dd if="$0" bs="$1" skip="$y" count=1 2>/dev/null; y=$((y + $3)); done |
            od -An -v -tu1 -w32 | awk -v prev="$5" -v cur="$0.s" -v dirt="$6" -v cols="$7" "$LOOK_AWK"' "$shot" "$bs" "$y" "$step" "$last" "$PREVF" "$DIRTM" "$(($1 / 8))")
        [ -f "$shot.s" ] && mv "$shot.s" "$PREVF"
        if [ $# = 4 ]; then
            CHG=$4; [ -f "$MOVEF" ] && [ "$1" -ge 40 ] && big=1 || big=0      # a clip that takes up much of the screen
            lim=35; pic=12; og=""; [ -r "$GAINF" ] && read -r og _ < "$GAINF"
            case "$og" in video) lim=42 ;; text) pic=16 ;; mix) pic=9 ;; esac      # no flapping at the edges
            if [ $(($1 + $2)) -lt 3 ]; then KIND=""                      # blank or protected window: nothing to judge by
            elif [ "$2" -lt "$lim" ] && [ "$1" -ge 8 ]; then KIND=photo; [ "$3" -lt 110 ] && DARK=1
            elif [ "$2" -lt "$lim" ] || [ "$1" -ge "$pic" ]; then KIND=mix
            else KIND=text; fi
            [ "$big" = 1 ] && [ "$KIND" = mix ] && KIND=photo
        fi
        SEEN="mid=$1 bright=$2 mean=$3 moving=$4"
    fi
    rm -f "$shot"
}

apply_tone() {   # apply_tone <group> : video by group, anything else by what is on the screen
    vg=1.4; tc=1.3
    while read -r kind n tt _; do
        [ "$kind" = param ] && { [ "$n" = video_gain ] && vg=$tt; [ "$n" = text_contrast ] && tc=$tt; }
    done < "$CONF"
    look_at_screen
    [ "$1" = video ] && [ "$KIND" != text ] && { set_tone video "$vg"; return; }
    case "$KIND" in
        photo) [ "$DARK" = 1 ] && [ "$vg" != 1 ] && vg=$(awk -v k="$vg" 'BEGIN { print k + 0.3 }'); set_tone video "$vg" ;;
        mix)   set_tone mix 1 ;;
        *)     set_tone text "$tc" ;;
    esac
    [ "$ONCE" = 1 ] && echo "screen: ${KIND:-unknown} $SEEN"
}

# One watcher at a time: waits until the finger is off for 0.3 s, looks, then looks once more for a page that opened late.
watch_tone() {
    [ -f "$WATCHF" ] && return
    : > "$WATCHF"
    (   echo "$BASHPID" > "$OWNERF"        # an older watcher still following a clip sees this and leaves
        for pause in 0.3 0.5; do
            while :; do
                mark_now; sleep $pause
                [ -f "$FLAG" ] || { rm -f "$WATCHF"; exit; }
                touched || break
            done
            g=default; [ -r "$GROUPF" ] && read -r g _ < "$GROUPF"
            [ "$pause" = 0.5 ] && rm -f "$WATCHF"          # a touch from here on gets its own watcher
            apply_tone "$g"
            # after a swipe do not wait for the second look; if the page is still gliding, that one cleans again
            [ "$pause" = 0.3 ] && [ -f "$DIRTYF" ] && [ ! -f "$FASTF" ] && gentle_redraw "swipe ended"
        done
        [ "$g" = video ] || follow_motion ) &
}

# Runs in the watcher after its two looks. A touch ends it: the next watcher decides again.
follow_motion() {
    seen=0; turn=0; quiet=0
    mine() { [ -f "$FLAG" ] || return 1; ow=""; read -r ow < "$OWNERF"; [ "$ow" = "$BASHPID" ]; }
    while mine; do
        if [ ! -f "$MOVEF" ]; then
            if [ "$CHG" -lt $MOVEPCT ]; then
                settle && return
                seen=1; continue        # settle has already seen the picture change twice
            fi
            # two changes in a row: a late page or the end of a fling gives only one
            seen=$((seen + 1))
            if [ "$seen" -ge 2 ]; then : > "$MOVEF"; turn=0; rm -f "$DIRTYF"; reapply; [ "$KIND" = mix ] && apply_tone "$g"; continue; fi
            sleep 1; mine && apply_tone "$g"; continue
        fi
        # the clip goes on as long as the panel keeps being updated: the interrupt counter tells it without screenshots
        i0=$(panel_irq); sleep 3; mine || return
        [ "$(cat "$DPMS" 2>/dev/null)" = On ] || { rm -f "$MOVEF"; return; }
        [ -f "$MOVEF" ] || return
        # an app that never stops updating the panel would keep the clip mode for ever: look now and then as well
        turn=$((turn + 1))
        if [ "$turn" -ge $CLIPLOOK ]; then
            turn=0; look_at_screen; mine || return
            if [ "$CHG" -lt $MOVEPCT ]; then quiet=$((quiet + 1)); else quiet=0; fi
        fi
        if [ $(($(panel_irq) - i0)) -lt 30 ] || [ "$quiet" -ge 2 ]; then
            rm -f "$MOVEF"; reapply; apply_tone "$g"; quality_on && fast_off || gentle_redraw "clip ended"; return
        fi
    done
}
reapply() { rg=default; rw=""; [ -r "$GROUPF" ] && read -r rg rw < "$GROUPF"; [ -f "$SCROLLF" ] || apply_profile "$rg" "$rw"; }

gentle_redraw() {   # gentle_redraw <why> [<top> <height>]
    [ -f "$MOVEF" ] && return
    grep -q '^param clean 0' "$CONF" && return
    [ "$(cat "$DPMS" 2>/dev/null)" = On ] || return
    cg=""; [ -r "$GROUPF" ] && read -r cg _ < "$GROUPF"; [ "$cg" = video ] && return
    rm -f "$DIRTM"
    if [ -n "$3" ]; then service call SurfaceFlinger 16711681 i32 0 i32 "$2" i32 "$SW" i32 "$3" i32 6 >/dev/null 2>&1      # REFRESH_SCREEN
    else service call SurfaceFlinger 16711715 i32 6 >/dev/null 2>&1; fi && echo "$(date '+%F %T') smart: gentle redraw ($1)" >> "$LOG"   # REPAINT_EVERY_THING_WITH_MODE
}

quality_on() { ! grep -q '^param quality 0' "$CONF"; }
fast_on() { : > "$FASTF"; service call SurfaceFlinger 16711782 i32 2308 >/dev/null 2>&1; }      # APPLY_TRANSIENT_UPDATE, A2
# OEC 28: after every scroll the firmware asks for a full update, in every app that is not in A2 itself. Under our transient A2
# that becomes the white GC: a flash for each swipe in YouTube. Our own gentle redraw does this job, so it is off.
scroll_gc() { service call oec_service 28 i32 "$1" >/dev/null 2>&1; echo "$1" > "$SGCF"; }
fast_off() {   # the flag goes last: a touch during the call then still finds it gone afterwards and turns A2 on again
    [ -f "$FASTF" ] || return 1
    service call SurfaceFlinger 16711783 i32 0 >/dev/null 2>&1
    rm -f "$FASTF"
    if touched; then fast_on; fi
    return 0
}

# The page has settled: greys back (the firmware repaints by itself), then watch for a clip that starts on its own. The panel
# interrupt counter hardly moves on a still page and gains 60 a second with a clip. That is only a reason to look: the picture
# must really change, twice in a row. After three looks at a still picture we leave it alone until the next touch. rc 1 = it moves.
settle() {
    mark_now
    quality_on || { clean_dirty; return 0; }
    if fast_off; then rm -f "$DIRTYF" "$DIRTM"; else clean_dirty; fi
    sleep 1; i0=$(panel_irq); n=0; still=0
    while [ "$n" -lt 40 ]; do
        if [ "$n" -lt 10 ]; then nap=1; else nap=3; fi
        sleep $nap; n=$((n + 1)); mine || return 0
        touched && return 0
        [ "$(cat "$DPMS" 2>/dev/null)" = On ] || return 0
        i1=$(panel_irq)
        if [ $((i1 - i0)) -ge $((nap * 30)) ]; then
            look_at_screen
            [ "$CHG" -ge $MOVEPCT ] && { sleep 1; look_at_screen; }
            mine || return 0
            touched && return 0
            [ "$CHG" -ge $MOVEPCT ] && { fast_on; return 1; }
            still=$((still + 1)); [ "$still" -ge 3 ] && return 0
            i1=$(panel_irq)
        fi
        i0=$i1
    done
    return 0
}
panel_irq() { awk '$NF == "msm_drm" { for (i=2; i<NF; i++) if ($i ~ /^[0-9]+$/) n+=$i; print n; exit }' /proc/interrupts; }
# After the hand has left and the picture has settled: everything after a swipe, otherwise only the bands that need it.
clean_dirty() {
    if [ -f "$DIRTYF" ]; then rm -f "$DIRTYF"; gentle_redraw "after moving"; return; fi
    set -- $(awk -v lim=$DIRTPCT '$1 >= lim { if (!f) f=NR; l=NR } END { if (f) print f, l }' "$DIRTM" 2>/dev/null)
    [ $# = 2 ] || return
    st=$((SH / 15)); y0=$((SH / 20 + ($1 - 1) * st - st)); y1=$((SH / 20 + ($2 - 1) * st + st))
    [ "$y0" -lt 0 ] && y0=0; [ "$y1" -gt "$SH" ] && y1=$SH
    gentle_redraw "bands $1-$2 of $(wc -l < "$DIRTM")" "$y0" "$((y1 - y0))"
}

# CLEANF exists while the first stage waits for the hand to leave; after that a touch replaces the whole waiter.
watch_ghosts() {
    [ -f "$CLEANF" ] && return
    if [ -n "$CPID" ]; then
        case "$(tr '\0' ' ' < "/proc/$CPID/cmdline" 2>/dev/null)" in *smartd.sh*) kill "$CPID" 2>/dev/null ;; esac
    fi
    : > "$CLEANF"
    (   SP=""; trap '[ -n "$SP" ] && kill $SP 2>/dev/null; exit' TERM INT      # do not leave the long sleep behind
        while :; do
            mark_now; sleep 2
            [ -f "$FLAG" ] || { rm -f "$CLEANF"; exit; }
            touched || break
        done
        rm -f "$CLEANF"
        wait=$STILL1
        while sleep "$wait" & SP=$!; wait $SP; [ -f "$FLAG" ] && [ "$(cat "$DPMS" 2>/dev/null)" = On ]; do
            gentle_redraw "still page"; wait=$STILL2
        done ) &
    CPID=$!
}

apply_profile() {  # group why [scroll]
    t=""; g=""; s=""; c=""; h=128
    while read -r kind n tt gg ss cc _; do
        [ "$kind" = param ] && [ "$n" = dither ] && h=$tt
        [ "$kind" = profile ] && [ "$n" = "$1" ] && { t=$tt; g=$gg; s=$ss; c=$cc; }
    done < "$CONF"
    [ -n "$t" ] || { t=3; g=120; s=""; }
    [ "$s" = "-" ] && s=""
    # with quality on, every stop repaints in greys: the periodic white GC is not needed (books keep theirs)
    [ "$1" != reader ] && quality_on && g=999
    [ -f "$MOVEF" ] && { g=999; [ "$t" -gt 4 ] && t=4; }      # a clip is playing: no flashes over it, fewer traces
    [ -n "$c" ] || c=30
    d=10; [ "$1" != video ] && [ -s "$MONO" ] && read -r d < "$MONO"
    mode=quality
    # the firmware does a full white GC every <gc> updates; a swipe makes 30 updates a second, so none while swiping
    [ "$3" = scroll ] && { g=999; mode=scroll; [ -n "$s" ] && t=$s; }
    cur=""; [ -r "$STATE" ] && read -r cur < "$STATE"
    [ "$cur" = "$t/$g/$c/$d/$h" ] && return
    IFS=/ read -r t0 g0 c0 d0 h0 <<EOT
$cur
EOT
    # only what differs: a swipe changes turbo alone and must not wait for the other four calls
    [ "$t0" = "$t" ] || service call oec_service 42 i32 "$t" i32 1 >/dev/null 2>&1
    [ "$g0" = "$g" ] || service call oec_service 46 i32 "$g" i32 1 >/dev/null 2>&1
    [ "$c0" = "$c" ] || service call oec_service 31 i32 "$c" i32 1 >/dev/null 2>&1
    [ "$d0" = "$d" ] || service call oec_service 37 i32 "$d" i32 1 >/dev/null 2>&1
    [ "$h0" = "$h" ] || service call oec_service 53 i32 "$h" i32 1 >/dev/null 2>&1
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
        # only sound of the app in front: music from another app does not make a chat a video
        n=0; for ap in $(pidof "$pkg"); do n=$((n + $(dumpsys audio 2>/dev/null | grep 'state:started' | grep -c "/$ap ")));  done
        [ "$n" -gt 0 ] && { group=video; why="$pkg, audio playing"; }
    fi
    pg=""; pp=""; [ -r "$GROUPF" ] && read -r pg pp _ < "$GROUPF"; pp=${pp%,}
    echo "$group $why" > "$GROUPF"
    # said again for each new app, in case something else has changed it; the value cannot be read back
    sg=1; quality_on && sg=0; os=""; [ -r "$SGCF" ] && read -r os < "$SGCF"
    if [ "$os" != "$sg" ] || [ "$pp" != "$pkg" ]; then scroll_gc $sg; fi
    base=$(oecint 26)
    if quality_on; then
        # out of A2 once per app (the firmware remembers it); a DU, Regal or X mode chosen by the user stays
        if [ "$base" = 2 ]; then
            grep -qx "$pkg" "$QUALAPPS" 2>/dev/null || echo "$pkg" >> "$QUALAPPS"
            service call oec_service 25 i32 0 i32 1 >/dev/null 2>&1; [ -f "$FASTF" ] && fast_on
        fi
    elif [ "$base" = 0 ] && grep -qx "$pkg" "$QUALAPPS" 2>/dev/null; then service call oec_service 25 i32 2 i32 1 >/dev/null 2>&1; fi
    # video is over: nobody else would take the fast mode off
    [ "$pg" = video ] && [ "$group" != video ] && watch_tone
    # another app came to the front: the firmware may have dropped the transient mode with the old one
    [ "$pp" != "$pkg" ] && [ -f "$FASTF" ] && fast_on
    [ -f "$SCROLLF" ] || { [ "$1" = notone ] || apply_tone "$group"; check_live; }
    if [ -f "$SCROLLF" ]; then apply_profile "$group" "$why" scroll; else apply_profile "$group" "$why"; fi   # a swipe may have begun meanwhile
}

# first touch line: A2 at once, except in the reader group, where a page turn is better drawn in greys right away
touch_fast() {
    tg=""; [ -r "$GROUPF" ] && read -r tg _ < "$GROUPF"
    [ "$tg" = reader ] || ! quality_on || fast_on
}

start_scroll() {
    : > "$SCROLLF"; : > "$DIRTYF"; rm -f "$MOVEF"
    [ -f "$FASTF" ] || { quality_on && fast_on; }
    read -r g w < "$GROUPF" 2>/dev/null
    apply_profile "${g:-default}" "$w" scroll
    (   while :; do
            mark_now; sleep 1.5
            touched || break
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
leave_quality() { fast_off; scroll_gc 1; m=$(oecint 26); [ "$m" = 0 ] && [ -f "$QUALAPPS" ] && service call oec_service 25 i32 2 i32 1 >/dev/null 2>&1; }
cleanup() { [ -f "$FLAG" ] || leave_quality; [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] && rm -f "$PIDF"; rm -f "$SCROLLF" "$PAGEF" "$WATCHF" "$CLEANF" "$MOVEF" "$PREVF" "$DIRTM" "$OWNERF"; }
trap 'cleanup; exit 0' TERM INT

THR=60; KEYS=all
while read -r kind a b _; do
    [ "$kind" = param ] && { [ "$a" = scroll_lines ] && THR=$b; [ "$a" = keys ] && KEYS=$b; }
done < "$CONF"
rm -f "$SCROLLF" "$STATE" "$GAINF" "$SGCF" "$WATCHF" "$CLEANF" "$DIRTYF" "$MOVEF" "$PREVF" "$DIRTM" /dev/.onyxepd.shot.*
fast_on; fast_off            # a predecessor may have died in the fast mode
echo 0 > "$MARK"
evaluate
watch_tone          # a clip may already be playing: do not wait for a touch

NEXT=0; CNT=0; LASTS=$SECONDS; KC=0; KS=0
SEQ=0
getevent -q 2>/dev/null | while [ -f "$FLAG" ]; do
    read -r _line || break
    SEQ=$((SEQ + 1)); echo "$SEQ" > "$MARK"; [ -f "$FASTF" ] || [ -f "$SCROLLF" ] || touch_fast
    [ -f "$WATCHF" ] || watch_tone; [ -f "$CLEANF" ] || watch_ghosts
    [ -f "$SCROLLF" ] && continue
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
        # in the background, so that a swipe is noticed at once; the tone is the watcher's job
        ( evaluate notone; sleep 4
          [ -f "$FLAG" ] && [ ! -f "$SCROLLF" ] && evaluate ) &
    fi
done

cleanup
