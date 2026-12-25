# Magisk module install script (sourced by install_module).
SKIPUNZIP=0
EXPECT_KERNEL="4.19.157-perf-g062d828d2705-dirty"

ui_print "- Oasis / onyxepd: E-Ink tuner for BOOX Palma"

# onyx_epd_api.ko and tcon.sh use fixed offsets of one kernel build; a wrong kernel can panic.
if [ "$(uname -r)" != "$EXPECT_KERNEL" ]; then
  ui_print "! Unsupported kernel: $(uname -r)"
  ui_print "! This build is for $EXPECT_KERNEL (BOOX Palma, vendor 4.0.2 build 2025-06-17) only."
  abort "! Aborting: nothing was installed."
fi
[ "$(getprop ro.product.model)" = "Palma" ] || ui_print "  note: ro.product.model='$(getprop ro.product.model)', expected 'Palma'"

# executable scripts, plain data files
set_perm_recursive "$MODPATH" 0 0 0755 0644
for f in ctl.sh service.sh tcon.sh smartd.sh wake.sh autolight.sh boostd.sh cpud.sh pin.sh camcct.sh homeguard.sh keepalive.sh audioboost.sh respawn.sh restart.sh btcodec.sh btpatch.sh btldacsw.sh btaptx.sh stereo.sh uninstall.sh; do
  [ -f "$MODPATH/$f" ] && set_perm "$MODPATH/$f" 0 0 0755
done
set_perm "$MODPATH/webroot/cgi-bin/api" 0 0 0755

# Bluetooth audio: AAC / LDAC. The stock QTI stack ranks SBC above everything (priority 7001), hides LDAC from the Java layer
# and cannot map vendor codecs to an index. We patch the user's OWN libraries (nothing proprietary is shipped), and only
# after the expected bytes are verified; on any other firmware the patch is skipped and the module still installs.
. "$MODPATH/btpatch.sh"
. "$MODPATH/btaptx.sh"
BT_APTX=0; aptx_have && BT_APTX=1
BTOFF=$(sed -n 's/^off=//p' /data/adb/onyxepd.bt 2>/dev/null | tail -1)
BTMODE=$(sed -n 's/^mode=//p' /data/adb/onyxepd.bt 2>/dev/null | tail -1); [ "$BTMODE" = sw ] || BTMODE=hw
mkdir -p "$MODPATH/system/lib64" "$MODPATH/system/system_ext/lib64"
if [ -f /system/lib64/libbluetooth_qti_jni.so ] && bt_build_jni /system/lib64/libbluetooth_qti_jni.so "$MODPATH/system/lib64/libbluetooth_qti_jni.so" "$BTOFF" "$BTMODE"; then
  set_perm "$MODPATH/system/lib64/libbluetooth_qti_jni.so" 0 0 0644 u:object_r:system_lib_file:s0
  ui_print "- Bluetooth: AAC is the default codec (runs on the DSP), SBC has the lowest priority"
  if [ -f /system_ext/lib64/libbluetooth_qti.so ] && bt_build_lbs /system_ext/lib64/libbluetooth_qti.so "$MODPATH/system/system_ext/lib64/libbluetooth_qti.so"; then
    set_perm "$MODPATH/system/system_ext/lib64/libbluetooth_qti.so" 0 0 0644 u:object_r:system_lib_file:s0
    BTLDAC=1
  else
    rm -rf "$MODPATH/system/system_ext"
    ui_print "  LDAC patch skipped (different firmware)"
  fi
else
  rm -rf "$MODPATH/system"
  ui_print "  Bluetooth codec patch skipped (different firmware); everything else is installed"
fi

# Headphone loudness: a flatter media volume curve for headsets (stock: only the top step is audible). Level 2 by default,
# change with `sh /data/adb/modules/onyxepd/audioboost.sh set 0|1|2|3`.
# Built from a PRISTINE copy only: during an update /vendor/etc/audio_policy_volumes.xml is already our own overlay, and
# rebuilding from it duplicates the block -> invalid XML -> STREAM_MUSIC max volume 0 -> Bluetooth dies (AVRCP 127/0).
. "$MODPATH/audioboost.sh"
ABL=$(sed -n 's/^audioboost=//p' /data/adb/onyxepd.bt 2>/dev/null | tail -1); [ -n "$ABL" ] || ABL=2
ASRC=$(pristine)
if [ "$ABL" != 0 ] && [ -n "$ASRC" ] && audio_build "$ASRC" "$MODPATH/system/vendor/etc/audio_policy_volumes.xml" "$ABL"; then
  set_perm "$MODPATH/system/vendor/etc/audio_policy_volumes.xml" 0 0 0644 u:object_r:vendor_configs_file:s0
  ui_print "- Headphones: louder volume curve (level $ABL)"
else
  rm -rf "$MODPATH/system/vendor/etc"
  [ "$ABL" = 0 ] && ui_print "- Headphones: stock volume curve (level 0)" \
    || ui_print "  Headphone loudness skipped (no pristine audio policy file on disk)"
fi

# Software LDAC: an audio output for the CPU encoder (see btldacsw.sh). Must run after the loudness step, which may
# remove system/vendor/etc. Without the output LDAC would connect and stay silent, so it is switched off then.
. "$MODPATH/btldacsw.sh"
if [ "$BTLDAC" = 1 ] && lsw_install "$MODPATH"; then
  [ "$BTMODE" = sw ] && ui_print "- Bluetooth mode: software (LDAC)" || ui_print "- Bluetooth mode: hardware (AAC); LDAC can be chosen in the WebUI"
elif [ -f "$MODPATH/system/lib64/libbluetooth_qti_jni.so" ]; then
  case " $BTOFF " in *" ldac "*) ;; *) BTOFF="${BTOFF:+$BTOFF }ldac" ;; esac
  bt_set_disabled "$MODPATH/system/lib64/libbluetooth_qti_jni.so" "$BTOFF" hw
  ui_print "  LDAC output skipped (different firmware), LDAC switched off"
fi

# Hardware aptX: only with the user's own encoder files. Also after the loudness step.
if [ "$BT_APTX" = 1 ] && [ -f "$MODPATH/system/lib64/libbluetooth_qti_jni.so" ]; then
  if aptx_install "$MODPATH"; then
    ui_print "- Bluetooth: aptX encoder found, hardware aptX is available"
  else
    BT_APTX=0; bt_set_disabled "$MODPATH/system/lib64/libbluetooth_qti_jni.so" "$BTOFF" "$BTMODE"
    ui_print "  aptX encoder could not be installed, aptX stays off"
  fi
fi

# Both speakers (main + earpiece) as a stereo pair with a balance filter, see stereo.sh. Also after the loudness step.
. "$MODPATH/stereo.sh"
if [ "$(cat /data/adb/onyxepd.stereo 2>/dev/null)" = 0 ]; then ui_print "- Speakers: stock (one speaker)"
elif stereo_build "$MODPATH" 1; then ui_print "- Speakers: stereo on both speakers"
else ui_print "  Stereo skipped (sound files of this firmware are not as expected)"; fi

# first install only: enable the two features that make the difference; never overwrite the user's own files.
[ -f /data/adb/onyxepd.tcon ] || { echo "black=192" > /data/adb/onyxepd.tcon; ui_print "- TCON A2 black threshold 0xC0 (crisper text) enabled"; }
[ -f /data/adb/onyxepd.smart.on ] || { date +%s > /data/adb/onyxepd.smart.on; ui_print "- adaptive refresh profile enabled"; }
[ -f /data/adb/onyxepd.wake ] || date +%s > /data/adb/onyxepd.wake
[ -f /data/adb/onyxepd.no_smart_radios ] || touch /data/adb/onyxepd.smart_radios

ui_print "- Done. Reboot to start. Control: sh /data/adb/modules/onyxepd/ctl.sh status"
ui_print "- WebUI: open the module in WebUI X / KernelSU / MMRL. The LAN web server stays OFF unless you start it."
