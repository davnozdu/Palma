#!/system/bin/sh
# onyxepd control: refresh-speed presets for Onyx BOOX (Palma-class) e-ink panels.
#
#   ctl.sh status                  current values, read back from the services
#   ctl.sh preset <name>           extreme|max|fast|balanced|clean|quality
#   ctl.sh set <key> <value>       one knob (mode|turbo|gc|af|anim|a2type)
#   ctl.sh gc <n>                  shortcut: gcInterval (1..999, firmware does not clamp)
#   ctl.sh turbo <0..6>            shortcut: turbo
#   ctl.sh a2type <0..3>           driver A2 variant (/sys/class/ebc/a2_mode_type)
#   ctl.sh mono <10..18>           text density (OEC monoLevel): 10 = firmware, higher = bolder text
#   ctl.sh pin on|off [seconds]    hold the driver in UI scheme 2 (no full flashes)
#   ctl.sh web start|stop [port]   web UI (default 8420), served by magisk busybox
#   ctl.sh wf <mode> <idx>         waveform table override (decimal or 0x hex)
#   ctl.sh get <mode>              read one waveform mapping entry (0..15)
#   ctl.sh restore                 firmware defaults
#   ctl.sh softreboot              restart the framework (zygote)
#   ctl.sh reload                  rmmod + insmod the helper module

P=/sys/module/onyxepd/parameters
CONF=/data/adb/onyxepd.conf
MODDIR=/data/adb/modules/onyxepd
PINFLAG=/data/adb/onyxepd.pin
MONO=/data/adb/onyxepd.mono      # own file: apply_preset rewrites $CONF at every boot
MP=/sys/module/msm_performance/parameters/cpu_min_freq

oec() { service call oec_service "$@" >/dev/null 2>&1; }
oecget() { service call oec_service "$1" 2>/dev/null | awk '{print $3}' | tr -d '\r\n'; }
h2d() { printf "%d" "0x$1" 2>/dev/null || echo "$1"; }

is_uint() {
    case "$1" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
    esac
}

ensure() {
    [ -d "$P" ] || { insmod "$MODDIR/onyx_epd_api.ko" 2>/dev/null; sleep 0.5; }
}

set_a2type() {
    if echo "$1" > /sys/class/ebc/a2_mode_type 2>/dev/null; then
        echo "a2type=$1" > /data/adb/onyxepd.a2
        echo "a2_mode_type=$1"
    else
        echo "a2_mode_type: not writable"
        return 1
    fi
}

save() { printf '%s\n' "$@" > "$CONF"; }

start_pin() {
    date +%s > "$PINFLAG"
    setsid sh "$MODDIR/pin.sh" "${1:-1}" </dev/null >/dev/null 2>&1 &
}

kill_by_pidfile() {
    pidf=$1
    pat=$2
    [ -f "$pidf" ] || return 0
    pid=$(cat "$pidf" 2>/dev/null)
    if is_uint "$pid" && [ -d "/proc/$pid" ]; then
        cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
        case "$cmd" in
        *"$pat"*) kill "$pid" 2>/dev/null ;;
        esac
    fi
    rm -f "$pidf"
}

stop_boost() {
    rm -f /data/adb/onyxepd.boost.on /dev/.onyxepd.boost
    for d in /proc/[0-9]*; do
        pid=${d#/proc/}
        [ "$pid" = "$$" ] && continue
        [ -r "$d/cmdline" ] || continue
        cmd=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)
        case "$cmd" in
        *"boostd.sh"*|"getevent -q"*) kill "$pid" 2>/dev/null ;;
        esac
    done
    rm -f /data/adb/onyxepd.boost.pid
}

apply_preset() {
    case "$1" in
    extreme)  M=2; T=6; G=999; A=10; D=0; Y=1; PIN=1 ;;
    max)      M=2; T=6; G=120; A=10; D=0; Y=1; PIN=0 ;;
    fast)     M=2; T=4; G=30;  A=10; D=0; Y=1; PIN=0 ;;
    balanced) M=2; T=2; G=15;  A=10; D=0; Y=1; PIN=0 ;;
    clean)    M=2; T=0; G=8;   A=20; D=0; Y=0; PIN=0 ;;
    quality)  M=2; T=0; G=2;   A=40; D=0; Y=0; PIN=0 ;;
    *) echo "unknown preset: $1 (extreme|max|fast|balanced|clean|quality)"; return 1 ;;
    esac
    oec 25 i32 "$M" i32 1
    oec 42 i32 "$T" i32 1
    oec 46 i32 "$G" i32 1
    oec 48 i32 "$A" i32 1
    oec 44 i32 "$D" i32 1
    oec 13 s16 "{\"animationDuration\":$D,\"antiFlicker\":$A,\"enable\":true,\"gcInterval\":$G,\"supportRegal\":false,\"turbo\":$T,\"updateMode\":$M,\"useGCForNewSurface\":false}"
    set_a2type "$Y" >/dev/null 2>&1
    if [ "$PIN" = "1" ]; then start_pin 1; else rm -f "$PINFLAG"; fi
    save "preset=$1" "oec mode $M" "oec turbo $T" "oec gc $G" \
         "oec af $A" "oec anim $D" "ebc a2_mode_type $Y"
    echo "preset '$1': mode=$M turbo=$T gc=$G af=$A anim=$D a2type=$Y pin=$PIN"
}

case "$1" in
status)
    echo "mode=$(h2d "$(oecget 26)") turbo=$(h2d "$(oecget 43)") anim=$(h2d "$(oecget 45)") gc=$(h2d "$(oecget 47)") af=$(h2d "$(oecget 49)")"
    echo "pin=$([ -f "$PINFLAG" ] && echo on || echo off) web=$([ -f /data/adb/onyxepd.web ] && echo on || echo off)"
    echo "wake=$([ -f /data/adb/onyxepd.wake ] && echo on || echo off) boost=$([ -f /data/adb/onyxepd.boost.on ] && echo on || echo off) swap=$(cat /proc/sys/vm/swappiness)"
    ensure
    [ -d "$P" ] && echo "module: loaded (kbase $(cat "$P/base" 2>/dev/null))" || echo "module: absent"
    [ -s "$CONF" ] && { echo "config:"; sed 's/^/  /' "$CONF"; }
    ;;
preset) apply_preset "$2" ;;
set)
    is_uint "$3" || { echo "invalid value: $3"; exit 1; }
    case "$2" in
    mode)  oec 25 i32 "$3" i32 1 ;;
    turbo) oec 42 i32 "$3" i32 1 ;;
    gc)    oec 46 i32 "$3" i32 1 ;;
    af)    oec 48 i32 "$3" i32 1 ;;
    anim)  oec 44 i32 "$3" i32 1 ;;
    a2type)
        set_a2type "$3"
        grep -v "^ebc a2_mode_type " "$CONF" 2>/dev/null > "$CONF.tmp"
        echo "ebc a2_mode_type $3" >> "$CONF.tmp"
        mv "$CONF.tmp" "$CONF"
        exit 0
        ;;
    *) echo "unknown key: $2"; exit 1 ;;
    esac
    grep -v "^oec $2 " "$CONF" 2>/dev/null > "$CONF.tmp"
    echo "oec $2 $3" >> "$CONF.tmp"
    mv "$CONF.tmp" "$CONF"
    echo "$2=$3"
    ;;
gc)    is_uint "$2" || { echo "usage: ctl.sh gc <n>"; exit 1; }; oec 46 i32 "$2" i32 1; echo "gc=$2" ;;
gcscroll) is_uint "$2" || { echo "usage: ctl.sh gcscroll <n>"; exit 1; }; oec 28 i32 "$2" i32 1; echo "gc_after_scrolling=$2" ;;
turbo) is_uint "$2" || { echo "usage: ctl.sh turbo <0..6>"; exit 1; }; oec 42 i32 "$2" i32 1; echo "turbo=$2" ;;
a2type) is_uint "$2" || { echo "usage: ctl.sh a2type <0..3>"; exit 1; }; set_a2type "$2" ;;
mono)
    is_uint "$2" && [ "$2" -ge 10 ] && [ "$2" -le 18 ] || { echo "usage: ctl.sh mono <10..18>"; exit 1; }
    oec 37 i32 "$2" i32 1
    if [ "$2" = 10 ]; then rm -f "$MONO"; else echo "$2" > "$MONO"; fi
    rm -f /dev/.onyxepd.smart.cur      # smart mode re-applies its profile (video keeps 10)
    echo "mono=$(h2d "$(oecget 38)")" ;;
scheme) echo "${2:-2}" > /sys/class/ebc/scheme && echo "scheme=${2:-2}" ;;
pin)
    case "$2" in
    on|1)  start_pin "${3:-1}" ;;
    off|0) rm -f "$PINFLAG" ;;
    *) echo "usage: ctl.sh pin on|off [seconds]"; exit 1 ;;
    esac
    echo "pin=$([ -f "$PINFLAG" ] && echo on || echo off)"
    ;;
wake)
    case "$2" in
    on|1)  date +%s > /data/adb/onyxepd.wake
           setsid sh "$MODDIR/wake.sh" 1 </dev/null >/dev/null 2>&1 &
           echo "wake refresh: on" ;;
    off|0) rm -f /data/adb/onyxepd.wake; echo "wake refresh: off" ;;
    *) echo "usage: ctl.sh wake on|off"; exit 1 ;;
    esac ;;
boost)
    case "$2" in
    on|1)  date +%s > /data/adb/onyxepd.boost.on
           setsid sh "$MODDIR/boostd.sh" </dev/null >/dev/null 2>&1 &
           echo "touch boost: on" ;;
    off|0) stop_boost; echo "touch boost: off" ;;
    *) echo "usage: ctl.sh boost on|off"; exit 1 ;;
    esac ;;
swappiness)
    v=${2:-60}
    is_uint "$v" || { echo "invalid swappiness: $v"; exit 1; }
    echo "$v" > /proc/sys/vm/swappiness 2>/dev/null && echo "swappiness=$v" || echo "swappiness: not writable" ;;
freeze)
    # BOOX "app suspension" (android.onyx.utils.ApplicationFreezeHelper) disables a background app through
    # setApplicationEnabledSettingAsUser(..., DISABLED_USER) and drops its task first. For an app that is playing
    # audio that is a kill, not a pause — the player dies and re-enabling it changes nothing.
    # The decision is per app, in the EAC app config: an app with autoFreeze=false never enters the freeze
    # sequence. Only the vendor screen writes that config (MMKV, /onyxconfig/mmkv/onyx_config); we do not edit
    # the MMKV by hand. Skipped by the helper itself: packages containing "com.onyx" and system apps; apps with
    # a foreground service are protected while Settings.Global freeze_inactive_detect_include_foreground_service=1.
    case "$2" in
    ui) am start -a onyx.settings.action.APP_FREEZE_MANAGEMENT >/dev/null 2>&1 &&
            echo "opened: Пристановка приложений — сними галочку с приложения, которое должно играть в фоне" ;;
    list)
        # OEC 17 getAutoFreezeApps: parcel of UTF-16LE strings, decoded here (no strings/od on this build)
        service call oec_service 17 2>/dev/null | sed 's/\\n/\n/g' | awk '
            function hexv(h) { return (index("0123456789abcdef", substr(h,1,1))-1)*16 + (index("0123456789abcdef", substr(h,2,1))-1) }
            function ch(h, v) { v = hexv(h); if (v >= 32 && v <= 126) return sprintf("%c", v); return "" }
            /^[ ]*0x[0-9a-f]+:/ {
                for (i = 2; i <= 5; i++) {
                    w = $i
                    if (length(w) != 8) continue
                    p1 = substr(w,1,2); p2 = substr(w,3,2); p3 = substr(w,5,2); p4 = substr(w,7,2)
                    if (p3 == "00") s = s ch(p4)
                    if (p1 == "00") s = s ch(p2)
                }
            }
            END { gsub(/(com|org|net|dev|me|fr|ru)\./, "\n&", s); sub(/^\n/, "", s); print s }' | sed '/^$/d' ;;
    *) echo "usage: ctl.sh freeze ui | freeze list   (apps BOOX may suspend in the background)" ;;
    esac
    ;;
radios)
    case "$2" in
    on|1)
        touch /data/adb/onyxepd.smart_radios
        rm -f /data/adb/onyxepd.nokeepalive /data/adb/onyxepd.no_smart_radios
        setsid sh "$MODDIR/keepalive.sh" </dev/null >/dev/null 2>&1 &
        ;;
    off|0)
        touch /data/adb/onyxepd.no_smart_radios
        rm -f /data/adb/onyxepd.smart_radios
        ;;
    status|"") ;;
    *) echo "usage: ctl.sh radios on|off|status"; exit 1 ;;
    esac
    echo "smart radios: $([ -f /data/adb/onyxepd.smart_radios ] && echo on || echo off)"
    ;;
light)
    case "$2" in
    auto)
        case "$3" in
        on|1)  date +%s > /data/adb/onyxepd.autolight
               setsid sh "$MODDIR/autolight.sh" 6 </dev/null >/dev/null 2>&1 &
               echo "autolight on" ;;
        off|0) rm -f /data/adb/onyxepd.autolight
               echo "autolight off" ;;
        *) echo "usage: ctl.sh light auto on|off"; exit 1 ;;
        esac ;;
    mix)
        case "$3" in
        on|1)  date +%s > /data/adb/onyxepd.ctmix; echo "warm mix: on" ;;
        off|0) rm -f /data/adb/onyxepd.ctmix; echo "warm mix: off" ;;
        *) echo "usage: ctl.sh light mix on|off"; exit 1 ;;
        esac ;;
    cam)
        case "$3" in
        on|1)  date +%s > /data/adb/onyxepd.camlight; echo "camera colour: on" ;;
        off|0) rm -f /data/adb/onyxepd.camlight /data/adb/onyxepd.cct; echo "camera colour: off" ;;
        *) echo "usage: ctl.sh light cam on|off"; exit 1 ;;
        esac ;;
    hold)
        case "$3" in
        on|1)  date +%s > /data/adb/onyxepd.hold; echo "hold screen in hand: on" ;;
        off|0) rm -f /data/adb/onyxepd.hold; echo "hold screen in hand: off (timeout restored by autolight)" ;;
        *) echo "usage: ctl.sh light hold on|off"; exit 1 ;;
        esac ;;
    bias)
        v=${3:-0}
        case "$v" in ''|*[!0-9-]*) v=0 ;; esac
        [ "$v" -lt -12 ] && v=-12
        [ "$v" -gt 12 ] && v=12
        echo "$v" > /data/adb/onyxepd.ctbias
        echo "ct_bias=$v" ;;
    floor)
        v=${3:-8}
        case "$v" in ''|*[!0-9]*) echo "usage: ctl.sh light floor <0..28>"; exit 1 ;; esac
        [ "$v" -gt 28 ] && v=28
        echo "$v" > /data/adb/onyxepd.lightfloor
        echo "dark-room floor: $v/28 (applied by the next autolight tick)" ;;
    set)
        is_uint "$3" && echo "$3" > /sys/class/backlight/onyx_bl_br/brightness 2>/dev/null
        is_uint "$4" && echo "$4" > /sys/class/backlight/onyx_bl_ct/brightness 2>/dev/null
        echo "br=$(cat /sys/class/backlight/onyx_bl_br/brightness) ct=$(cat /sys/class/backlight/onyx_bl_ct/brightness)" ;;
    status|"")
        echo "autolight=$([ -f /data/adb/onyxepd.autolight ] && echo on || echo off) br=$(cat /sys/class/backlight/onyx_bl_br/brightness) ct=$(cat /sys/class/backlight/onyx_bl_ct/brightness) bias=$(cat /data/adb/onyxepd.ctbias 2>/dev/null || echo 0) mix=$([ -f /data/adb/onyxepd.ctmix ] && echo on || echo off)" ;;
    *) echo "usage: ctl.sh light auto on|off | light cam on|off | light hold on|off | light set <br> <ct> | light bias <-12..12> | light floor <0..28> | light status" ;;
    esac
    ;;
cpu)
    CPUSYS=/sys/devices/system/cpu
    cpu_min() { echo -n "  little=$(cat $CPUSYS/cpu0/cpufreq/scaling_min_freq) big=$(cat $CPUSYS/cpu4/cpufreq/scaling_min_freq)"; echo " cur=$(cat $CPUSYS/cpu0/cpufreq/scaling_cur_freq)/$(cat $CPUSYS/cpu4/cpufreq/scaling_cur_freq)"; }
    case "$2" in
    eco)   printf 'LOW_ON=300000\nHIGH_ON=614400\nOFF=300000\n' > /data/adb/onyxepd.cpu ;;
    read)  printf 'LOW_ON=300000\nHIGH_ON=806400\nOFF=300000\n' > /data/adb/onyxepd.cpu ;;
    auto)  printf 'LOW_ON=300000\nHIGH_ON=1056000\nOFF=300000\n' > /data/adb/onyxepd.cpu ;;
    perf)  printf 'LOW_ON=1305600\nHIGH_ON=1401600\nOFF=1056000\n' > /data/adb/onyxepd.cpu ;;
    off)   rm -f /data/adb/onyxepd.cpud /data/adb/onyxepd.cpu
           echo "0:1305600 1:1305600 2:1305600 3:1305600 4:1401600 5:1401600 6:1401600 7:1401600" > "$MP" 2>/dev/null
           echo 1305600 > $CPUSYS/cpu0/cpufreq/scaling_min_freq
           echo 1401600 > $CPUSYS/cpu4/cpufreq/scaling_min_freq
           echo "cpu: daemon off, vendor floor restored"; cpu_min; exit 0 ;;
    status|"") echo "cpu profile: $(cat /data/adb/onyxepd.cpu 2>/dev/null | tr '\n' ' ')"; cpu_min; exit 0 ;;
    *) echo "usage: ctl.sh cpu read|eco|auto|perf|off|status"; exit 1 ;;
    esac
    date +%s > /data/adb/onyxepd.cpud
    setsid sh "$MODDIR/cpud.sh" </dev/null >/dev/null 2>&1 &
    echo "cpu profile=$2, daemon on"; sleep 2; cpu_min
    ;;
web)
    BB=/data/adb/magisk/busybox
    PORT=${3:-8420}
    case "$2" in
    start)
        touch /data/adb/onyxepd.web
        kill_by_pidfile /data/adb/onyxepd.webpid "httpd"
        sleep 0.3
        ( $BB httpd -f -p "$PORT" -h "$MODDIR/webroot" >/dev/null 2>&1 & echo $! > /data/adb/onyxepd.webpid )
        sleep 0.3
        echo "web: http://$(ip addr show wlan0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p'):$PORT/"
        ;;
    stop)
        rm -f /data/adb/onyxepd.web
        kill_by_pidfile /data/adb/onyxepd.webpid "httpd"
        echo "web stopped"
        ;;
    *) echo "usage: ctl.sh web start|stop [port]" ;;
    esac
    ;;
wf)
    ensure
    [ -n "$2" ] && [ -n "$3" ] || { echo "usage: ctl.sh wf <mode> <idx>"; exit 1; }
    echo "$2 $3" > "$P/wf" && cat "$P/ret" || { echo "wf failed (invalid mode or idx)"; exit 1; }
    ;;
get)
    ensure
    is_uint "$2" && [ "$2" -lt 16 ] || { echo "usage: ctl.sh get <0..15>"; exit 1; }
    echo "0x$(printf %x $((0x161ad28 + 4 * $2)))" > "$P/peek" && cat "$P/ret"
    ;;
restore)
    rm -f "$PINFLAG"
    oec 25 i32 0 i32 1
    oec 42 i32 0 i32 1
    oec 46 i32 20 i32 1
    oec 48 i32 10 i32 1
    oec 44 i32 50 i32 1
    oec 37 i32 10 i32 1; rm -f "$MONO"
    set_a2type 0
    : > "$CONF"
    echo "restored firmware defaults (mode 0, turbo 0, gc 20, af 10, anim 50)"
    ;;
home)  # default launcher. The system re-assigns the HOME role to com.onyx at every boot (and shows it until our boot
    # hook runs), so "hard" mode also disables the other HOME activities (never the Settings FallbackHome safety net).
    HF=/data/adb/onyxepd.home
    HD=/data/adb/onyxepd.home.disabled
    home_acts() { cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | grep '/' | tr -d ' '; }
    case "$2" in
    set)  [ -n "$3" ] || { echo "usage: ctl.sh home set <package/.Activity> [hard]  (e.g. fr.neamar.kiss/.MainActivity hard)"; exit 1; }
          echo "$3" > "$HF"; [ "$4" = hard ] && : > "$HF.hard"
          # the launcher gets the fastest e-ink profile (it is where you scroll through apps)
          SCL=/data/adb/onyxepd.smart
          if [ -s "$SCL" ]; then
              grep -q "^profile launcher " "$SCL" || echo "profile launcher 6 120 6 60" >> "$SCL"
              grep -v "^app ${3%%/*} " "$SCL" > "$SCL.tmp"; echo "app ${3%%/*} launcher" >> "$SCL.tmp"; mv "$SCL.tmp" "$SCL"
          fi
          sh "$0" home apply; sh "$0" home status ;;
    apply) [ -s "$HF" ] || exit 0
          c=$(cat "$HF"); pm enable "${c%%/*}" >/dev/null 2>&1       # "disabled until used" packages cannot hold the HOME role
          if [ -f "$HF.hard" ]; then
              for a in $(home_acts); do
                  [ "$a" = "$c" ] && continue
                  case "$a" in com.android.settings/*) continue ;; esac
                  pm disable "$a" >/dev/null 2>&1 && grep -qx "$a" "$HD" 2>/dev/null || echo "$a" >> "$HD"
              done
          fi
          cmd package set-home-activity --user 0 "$c" >/dev/null 2>&1 ;;
    ensure) # retry until the chosen launcher is really the HOME handler; only after a full minute of failures restore the stock one
          [ -s "$HF" ] || exit 0; c=$(cat "$HF"); i=0
          while [ $i -lt 30 ]; do
              sh "$0" home apply
              [ "$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -1)" = "$c" ] && { echo "home: $c active (try $i)"; exit 0; }
              sleep 2; i=$((i + 1))
          done
          [ -s "$HD" ] && while read -r a; do pm enable "$a" >/dev/null 2>&1; done < "$HD"
          echo "$(date '+%F %T') home: $c did not take over after 60s, stock launcher re-enabled" >> /data/adb/onyxepd.log ;;
    off)  [ -s "$HD" ] && while read -r a; do pm enable "$a" >/dev/null 2>&1; done < "$HD"
          rm -f "$HF" "$HF.hard" "$HD"; echo "home: not managed, stock launcher components re-enabled" ;;
    *)    echo "home: $(cat "$HF" 2>/dev/null || echo "not managed")$([ -f "$HF.hard" ] && echo ' (hard)'); current: $(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME | tail -1)"
          [ -s "$HD" ] && echo "disabled: $(tr '\n' ' ' < "$HD")" ;;
    esac
    ;;
optimize) # "Optimize system": stop vendor services this device never uses (Miracast).
    # The launcher is deliberately NOT touched here (that is the personal "ctl.sh home" setting).
    OF=/data/adb/onyxepd.opt
    # Only Miracast (Wi-Fi Display) helpers. Stopping vendor.cnd, gnss_service, vendor.tlocd, nqnfc and cas-hal as well made
    # system_server hang a few minutes later (watchdog restart loop, v1.2) - do not add them back.
    OPT_SVCS="wfdhdcphalservice wfdvndservice wifidisplayhalservice"
    opt_running() { n=0; for x in $OPT_SVCS; do [ "$(getprop init.svc.$x)" = running ] && n=$((n + 1)); done; echo $n; }
    case "$2" in
    on|apply) [ "$2" = on ] && date +%s > "$OF"
          [ -f "$OF" ] || exit 0
          for x in $OPT_SVCS; do [ "$(getprop init.svc.$x)" = running ] && stop "$x"; done
          echo "optimize: on, still running: $(opt_running)/$(echo $OPT_SVCS | wc -w)" ;;
    off)  rm -f "$OF"; for x in $OPT_SVCS; do start "$x" 2>/dev/null; done; echo "optimize: off, services started" ;;
    *)    echo "optimize: $([ -f "$OF" ] && echo on || echo off), running: $(opt_running)/$(echo $OPT_SVCS | wc -w)"; echo "list: $OPT_SVCS" ;;
    esac
    ;;
smart)
    SC=/data/adb/onyxepd.smart
    case "$2" in
    on|1)  sp=$(cat /data/adb/onyxepd.smart.pid 2>/dev/null); [ -n "$sp" ] && [ -d "/proc/$sp" ] && { echo "smart profile: already on"; exit 0; }; date +%s > /data/adb/onyxepd.smart.on; setsid sh "$MODDIR/smartd.sh" </dev/null >/dev/null 2>&1 & echo "smart profile: on" ;;
    off|0) rm -f /data/adb/onyxepd.smart.on /data/adb/onyxepd.smart.hold; sp=$(cat /data/adb/onyxepd.smart.pid 2>/dev/null); [ -n "$sp" ] && pkill -P "$sp" 2>/dev/null; kill_by_pidfile /data/adb/onyxepd.smart.pid smartd.sh; echo "smart profile: off"; [ -s "$MONO" ] && oec 37 i32 "$(cat "$MONO")" i32 1; service call SurfaceFlinger 1015 i32 0 >/dev/null 2>&1; rm -f /dev/.onyxepd.smart.gain ;;
    once)  sh "$MODDIR/smartd.sh" once ;;
    list)  [ -s "$SC" ] || sh "$MODDIR/smartd.sh" once >/dev/null; cat "$SC" ;;
    auto)  # sort installed third-party apps into groups by package name; keeps existing assignments
        [ -s "$SC" ] || sh "$MODDIR/smartd.sh" once >/dev/null
        for pk in $(pm list packages -3 | sed 's/package://'); do
            grep -q "^app $pk " "$SC" && continue
            case "$pk" in
            *reader*|*book*|*kindle*|*epub*|*pdf*|*moonreader*|*fbreader*|*librera*|*lithium*|*kobo*|*comic*|*manga*|*koreader*|*documents*|*docviewer*) g=reader; v="" ;;
            *news*|*rss*|*feed*|*flipboard*|*pocket*|*reuters*|*bbc*|*habr*|*lenta*|*rbc*|*browser*|*chrome*|*firefox*|*opera*|*brave*|*emmx*|*edge*|*vivaldi*|*duckduckgo*|*kiwi*|*magazines*|*googlequicksearchbox*) g=news; v="video" ;;
            *telegram*|*whatsapp*|*viber*|*vkontakte*|*vk.*|*instagram*|*twitter*|*facebook*|*reddit*|*mastodon*|*discord*|*signal*|*messenger*|*tiktok*) g=social; v="video" ;;
            *youtube*|*vlc*|*mxtech*|*netflix*|*twitch*|*kodi*|*video*|*player*|*rutube*|*ivi*|*kinopoisk*) g=social; v="video" ;;
            *) continue ;;
            esac
            echo "app $pk $g $v" >> "$SC"; echo "$pk -> $g $v"
        done ;;
    add)   # smart add <group> <package> [video]
        [ -n "$3" ] && [ -n "$4" ] || { echo "usage: ctl.sh smart add <group> <package> [video]"; exit 1; }
        grep -q "^profile $3 " "$SC" || { echo "no such group: $3"; exit 1; }
        grep -v "^app $4 " "$SC" > "$SC.tmp"; echo "app $4 $3 $5" >> "$SC.tmp"; mv "$SC.tmp" "$SC"; echo "app $4 -> $3" ;;
    del)   grep -v "^app $3 " "$SC" > "$SC.tmp"; mv "$SC.tmp" "$SC"; echo "removed $3" ;;
    prof)  # smart prof <group> <turbo> <gc> [scroll_turbo|-] [contrast]
        is_uint "$4" && is_uint "$5" || { echo "usage: ctl.sh smart prof <group> <turbo 0-6> <gc> [scroll_turbo|-] [contrast]"; exit 1; }
        awk -v g="$3" -v l="profile $3 $4 $5 ${6:--} ${7:-30}" '$1=="profile" && $2==g {print l; next} {print}' "$SC" > "$SC.tmp" && mv "$SC.tmp" "$SC"
        echo "profile $3 = turbo $4 gc $5 scroll ${6:--} contrast ${7:-30}" ;;
    param) # smart param <scroll_lines|keys|dither|video_gain|text_contrast|clean|quality> <value>
        case "$3:$4" in
        scroll_lines:[0-9]*|keys:all|keys:paging|video_gain:1|video_gain:1.[0-9]|video_gain:2|text_contrast:1|text_contrast:1.[0-9]|text_contrast:2|clean:0|clean:1|quality:0|quality:1) ;;
        dither:*) is_uint "$4" && [ "$4" -le 255 ] || { echo "usage: ctl.sh smart param dither <0..255>"; exit 1; } ;;
        *) echo "usage: ctl.sh smart param scroll_lines <n> | keys all|paging | dither <0..255> | video_gain <1..2> | text_contrast <1..2> | clean 0|1 | quality 0|1"; exit 1 ;;
        esac
        grep -v "^param $3 " "$SC" > "$SC.tmp"; echo "param $3 $4" >> "$SC.tmp"; mv "$SC.tmp" "$SC"; echo "param $3 = $4" ;;
    hold)  # smart hold <group>: force a group while the current app stays in front
        pk=$(dumpsys activity activities 2>/dev/null | grep -m1 mResumedActivity | sed 's/.* u0 \([^/ ]*\).*/\1/')
        echo "$3 $pk" > /data/adb/onyxepd.smart.hold; echo "hold $3 for $pk"; sh "$MODDIR/smartd.sh" once ;;
    release) rm -f /data/adb/onyxepd.smart.hold; sh "$MODDIR/smartd.sh" once ;;
    *) echo "smart: $([ -f /data/adb/onyxepd.smart.on ] && echo on || echo off)"; grep smart /data/adb/onyxepd.log | tail -3 ;;
    esac
    ;;
tcon)   shift; sh "$MODDIR/tcon.sh" "$@" ;;
softreboot) echo "restarting framework..."; setprop ctl.restart zygote ;;
reload) rmmod onyxepd 2>/dev/null; insmod "$MODDIR/onyx_epd_api.ko" && echo reloaded || echo "reload failed" ;;
*)
    echo "usage: ctl.sh {status|preset ...|cpu read|eco|auto|perf|off|light auto on|off|light floor N|freeze ui|freeze list|wake on|off|boost on|off|swappiness N|pin on|off|web start|stop|wf M I|get M|home set|off|status|smart on|off|once|list|auto|add|del|prof|hold|release|tcon set|apply|off|status|restore|softreboot|reload}"
    ;;
esac
