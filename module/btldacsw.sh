#!/system/bin/sh
# Software LDAC: give Android an audio output that feeds the Bluetooth stack's software encoder.
#
# The Palma's Bluetooth controller refuses hardware LDAC (vendor command fc0a/0a answers 0x12), so LDAC can
# only be encoded by the CPU. The stock policy sends every A2DP codec to the DSP path of the "primary" module,
# where a software session has no sound. We build, from the device's own files:
#   - the audio policy: LDAC leaves "primary", and a "bluetooth" module takes it. Other codecs do not move.
#   - audio.bluetooth.default.so: same file, one dependency name changed so that it loads our shim
#     (ldac_sw_shim.so, source tools/bt/ldac_sw/shim.c), which connects it to the QTI Bluetooth session.
# A source file that does not look as expected gives no output file and a non-zero status.

# Our shim is mounted over /vendor/lib/libreference-ril.so: a 32-bit sample modem library that nothing on this
# device loads (no modem; rild.libpath points elsewhere). Replacing an existing file is one plain bind mount, while
# a new name in /vendor/lib would make Magisk rebuild that whole directory on tmpfs.
LSW_SHIM=libreference-ril.so
LSW_STOCK=/data/adb/onyxepd.policy.stock    # pristine policy: after installation /vendor shows our own copy
LSW_POLICY=vendor/etc/audio/audio_policy_configuration.xml
LSW_HAL=vendor/lib/hw/audio.bluetooth.default.so

# lsw_build_policy <stock audio_policy_configuration.xml> <out>
lsw_build_policy() {
    [ -s "$1" ] || return 1
    grep -q '<module name="bluetooth"' "$1" && return 1
    [ "$(grep -c '</modules>' "$1")" = 1 ] || return 1
    [ "$(grep -c 'encodedFormats=.*AUDIO_FORMAT_LDAC' "$1")" = 3 ] || return 1
    awk '
    /encodedFormats=/ { gsub(/AUDIO_FORMAT_LDAC /, ""); gsub(/ AUDIO_FORMAT_LDAC/, "") }
    /<\/modules>/ {
        print "        <!-- onyxepd: software LDAC -->"
        print "        <module name=\"bluetooth\" halVersion=\"2.0\">"
        print "            <mixPorts>"
        print "                <mixPort name=\"a2dp output\" role=\"source\"/>"
        print "            </mixPorts>"
        print "            <devicePorts>"
        n = split("Out HEADPHONES SPEAKER", k, " ")
        for (i = 1; i <= n; i++) {
            t = "AUDIO_DEVICE_OUT_BLUETOOTH_A2DP" (i == 1 ? "" : "_" k[i])
            print "                <devicePort tagName=\"BT LDAC " k[i] "\" type=\"" t "\" role=\"sink\" encodedFormats=\"AUDIO_FORMAT_LDAC\">"
            print "                    <profile name=\"\" format=\"AUDIO_FORMAT_PCM_16_BIT\""
            print "                             samplingRates=\"44100,48000,88200,96000\" channelMasks=\"AUDIO_CHANNEL_OUT_STEREO\"/>"
            print "                </devicePort>"
        }
        print "            </devicePorts>"
        print "            <routes>"
        for (i = 1; i <= n; i++) print "                <route type=\"mix\" sink=\"BT LDAC " k[i] "\" sources=\"a2dp output\"/>"
        print "            </routes>"
        print "        </module>"
    }
    { print }' "$1" > "$2.tmp" || { rm -f "$2.tmp"; return 1; }
    if [ "$(grep -c 'AUDIO_FORMAT_LDAC' "$2.tmp")" = 3 ] && [ "$(grep -c '<module name="bluetooth"' "$2.tmp")" = 1 ] \
       && tail -n 3 "$2.tmp" | grep -q '</audioPolicyConfiguration>'; then
        mv "$2.tmp" "$2"
    else
        rm -f "$2.tmp"; return 1
    fi
}

# lsw_build_hal <audio.bluetooth.default.so, stock or already ours> <out>    (needs btpatch.sh)
#   66144 bytes; the dependency name "libbluetooth_audio_session.so" at 12375 becomes $LSW_SHIM, zero padded.
#   No grep -b / -a here: the installer runs in Magisk's busybox, which has neither.
lsw_build_hal() {
    [ "$(wc -c < "$1" | tr -d ' ')" = 66144 ] || return 1
    cp "$1" "$2" || return 1
    bt_patch "$2" 12375 6c6962626c7565746f6f74685f617564696f5f73657373696f6e2e736f 6c69627265666572656e63652d72696c2e736f00000000000000000000 || { rm -f "$2"; return 1; }
}

# lsw_ready <module dir> : 0 when all three parts are in place
lsw_ready() { [ -s "$1/system/$LSW_POLICY" ] && [ -s "$1/system/$LSW_HAL" ] && [ -s "$1/system/vendor/lib/$LSW_SHIM" ]; }

lsw_remove() { rm -f "$1/system/$LSW_POLICY" "$1/system/$LSW_HAL" "$1/system/vendor/lib/$LSW_SHIM"; }

# lsw_install <module dir> : all three parts or none
lsw_install() {
    [ -f /vendor/lib/$LSW_SHIM ] && [ -f /vendor/lib/libbluetooth_audio_session_qti.so ] || return 1
    case "$(getprop rild.libpath)" in *reference-ril*) return 1 ;; esac
    # a policy without our module is the firmware's own: keep a copy of it for later updates
    if [ -s /$LSW_POLICY ] && ! grep -q '<module name="bluetooth"' /$LSW_POLICY; then cp /$LSW_POLICY "$LSW_STOCK" || return 1; fi
    mkdir -p "$1/system/vendor/etc/audio" "$1/system/vendor/lib/hw"
    if lsw_build_policy "$LSW_STOCK" "$1/system/$LSW_POLICY" && lsw_build_hal /$LSW_HAL "$1/system/$LSW_HAL" &&
       cp "$1/ldac_sw_shim.so" "$1/system/vendor/lib/$LSW_SHIM"; then
        chown 0:0 "$1/system/$LSW_POLICY" "$1/system/$LSW_HAL" "$1/system/vendor/lib/$LSW_SHIM"
        chmod 644 "$1/system/$LSW_POLICY" "$1/system/$LSW_HAL" "$1/system/vendor/lib/$LSW_SHIM"
        chcon u:object_r:vendor_configs_file:s0 "$1/system/$LSW_POLICY" &&
        chcon u:object_r:vendor_file:s0 "$1/system/$LSW_HAL" "$1/system/vendor/lib/$LSW_SHIM" && return 0
    fi
    lsw_remove "$1"; return 1
}
