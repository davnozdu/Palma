#!/system/bin/sh
# Two speakers instead of one. The Palma has a main speaker (AW87390 amplifier, AUX path) and an earpiece (codec EAR output);
# stock plays everything through the first one only. We patch COPIES of the device's own files:
#   mixer_paths.xml    path "speaker": two channels, left -> main, right -> earpiece, one common stream. Every combination that
#                      reuses it (speaker + headphones, calls, ...) is pointed at "speaker-one", the untouched stock route.
#   audio_effects.xml  libpalmafx.so (tools/stereo) on music streams: balance, equaliser and limiters for the unequal pair.
#   stereo.sh set 1|0 | status         takes effect after a reboot
# As with audioboost.sh: never build from /vendor once installed (that is our own overlay), only from the saved stock copy.
MODDIR=${0%/*}
CONF=/data/adb/onyxepd.stereo
STOCKD=/data/adb/onyxepd.stereo.stock

# stereo_mixer SRC DST
stereo_mixer() {
    [ "$(grep -c '<path name="speaker">' "$1")" = 1 ] && ! grep -q 'speaker-one' "$1" || return 1
    awk '
        /<path name="speaker">/ { on = 1; body = ""; next }
        on && /<\/path>/ {
            on = 0
            if (body !~ /RX_CDC_DMA_RX_1 Channels" value="One"/ || body !~ /RX_MACRO RX2 MUX" value="AIF2_PB"/ || body !~ /AW_SpkrL_MODE Switch" value="1"/) exit 3
            print "    <path name=\"speaker-one\">"; printf "%s", body; print "    </path>\n"
            sub(/RX_CDC_DMA_RX_1 Channels" value="One"/, "RX_CDC_DMA_RX_1 Channels\" value=\"Two\"", body)
            print "    <path name=\"speaker\">"; printf "%s", body
            n = split("RX_MACRO RX3 MUX=AIF2_PB|RX INT0_1 MIX1 INP0=RX3|RX INT0 DEM MUX=CLSH_DSM_OUT|EAR_RDAC Switch=1|RDAC3_MUX=RX1|RX_EAR Mode=ON", c, "|")
            for (i = 1; i <= n; i++) { split(c[i], kv, "="); print "        <ctl name=\"" kv[1] "\" value=\"" kv[2] "\" />" }
            print; next
        }
        on { body = body $0 "\n"; next }
        { gsub(/<path name="speaker" *\/>/, "<path name=\"speaker-one\" />"); print }
        END { if (on) exit 4 }' "$1" > "$2" || return 1
    [ "$(grep -c '<path name=' "$2")" = "$(($(grep -c '<path name=' "$1") + 1))" ] && [ "$(grep -c '</path>' "$2")" = "$(($(grep -c '</path>' "$1") + 1))" ]
}

# stereo_effects SRC DST
stereo_effects() {
    [ "$(grep -c '<apply effect="music_helper"/>' "$1")" = 1 ] && [ "$(grep -c '</libraries>' "$1")" = 1 ] && [ "$(grep -c '</effects>' "$1")" = 1 ] && ! grep -q palmafx "$1" || return 1
    awk '
        /<\/libraries>/ { print "        <library name=\"palmafx\" path=\"libpalmafx.so\"/>" }
        /<\/effects>/   { print "        <effect name=\"palma_stereo\" library=\"palmafx\" uuid=\"7a1b0c53-3d5e-4f0a-9c11-50616c6d6132\"/>" }
        { print }
        /<apply effect="music_helper"\/>/ { print "            <apply effect=\"palma_stereo\"/>" }' "$1" > "$2" && [ "$(grep -c palma "$2")" = 3 ]
}

# stereo_build MODULE_ROOT 1|0 : 0 on success, 1 = files are not as expected and nothing is installed
stereo_build() {
    _v="$1/system/vendor"
    rm -f "$_v/etc/mixer_paths.xml" "$_v/etc/audio_effects.xml" "$_v/lib/soundfx/libpalmafx.so"
    [ "$2" = 1 ] || return 0
    mkdir -p "$STOCKD" "$_v/etc" "$_v/lib/soundfx"
    for _f in mixer_paths.xml audio_effects.xml; do
        [ -s "$STOCKD/$_f" ] || { grep -qE 'speaker-one|palmafx' "/vendor/etc/$_f" && return 1; cp "/vendor/etc/$_f" "$STOCKD/$_f" || return 1; }
    done
    if stereo_mixer "$STOCKD/mixer_paths.xml" "$_v/etc/mixer_paths.xml" && stereo_effects "$STOCKD/audio_effects.xml" "$_v/etc/audio_effects.xml" \
        && cp "$1/stereo/libpalmafx.so" "$_v/lib/soundfx/"; then
        chmod 644 "$_v/etc/mixer_paths.xml" "$_v/etc/audio_effects.xml" "$_v/lib/soundfx/libpalmafx.so"
        chcon u:object_r:vendor_configs_file:s0 "$_v/etc/mixer_paths.xml" "$_v/etc/audio_effects.xml" 2>/dev/null
        chcon u:object_r:vendor_file:s0 "$_v/lib/soundfx" "$_v/lib/soundfx/libpalmafx.so" 2>/dev/null
        return 0
    fi
    rm -f "$_v/etc/mixer_paths.xml" "$_v/etc/audio_effects.xml" "$_v/lib/soundfx/libpalmafx.so"; return 1
}

if [ "${0##*/}" = stereo.sh ]; then
    case "$1" in
    set) case "$2" in 0|1) ;; *) echo "usage: stereo.sh set 0|1"; exit 1 ;; esac
         stereo_build "$MODDIR" "$2" || { echo "sound files of this firmware are not as expected, nothing changed"; exit 1; }
         echo "$2" > "$CONF"; echo "stereo: $2 (after a reboot)" ;;
    status) echo "set: $(cat "$CONF" 2>/dev/null)"; grep -q speaker-one /vendor/etc/mixer_paths.xml && echo "active: 1" || echo "active: 0" ;;
    *) echo "usage: stereo.sh set 0|1 | status"; exit 1 ;;
    esac
fi
