#!/system/bin/sh
# Hardware aptX (Classic), sourced by customize.sh and btcodec.sh. See kb/20.
# The Bluetooth controller of the Palma takes aptX, but the firmware lacks the encoder of the audio DSP. The files are
# proprietary and are NOT shipped: whoever has them puts them into /data/adb/onyxepd.aptx and (re)installs the module.
#   capi_v2_aptX_Classic.so   the encoder (from a phone of the same platform)
#   adsp_avs_config.acdb      the list that tells the DSP about it
# The DSP reads the list once, when it starts, so both must be in place at boot: that is why they are part of the overlay.
# Without them aptX stays disabled (bt_set_disabled): headphones that picked it would be silent.
APTX_SRC=/data/adb/onyxepd.aptx
APTX_LIB=vendor/lib/rfsa/adsp/capi_v2_aptX_Classic.so
APTX_CFG=vendor/etc/acdbdata/adsp_avs_config.acdb

# aptx_check LIB CFG : exactly the files that were tested, a truncated or foreign one is refused
aptx_check() {
    [ "$(md5sum < "$1" 2>/dev/null | cut -c1-32)" = 61797e6b7ebea707e0948772df1b6644 ] &&
    [ "$(md5sum < "$2" 2>/dev/null | cut -c1-32)" = 7a6bff4e74f96ba7b77ddf1490f2b199 ]
}
aptx_have()  { aptx_check "$APTX_SRC/${APTX_LIB##*/}" "$APTX_SRC/${APTX_CFG##*/}"; }
aptx_ready() { aptx_check "$1/system/$APTX_LIB" "$1/system/$APTX_CFG"; }      # aptx_ready MODDIR
aptx_remove() { rm -f "$1/system/$APTX_LIB" "$1/system/$APTX_CFG"; rmdir "$1/system/vendor/lib/rfsa/adsp" "$1/system/vendor/lib/rfsa" "$1/system/vendor/etc/acdbdata" 2>/dev/null; }

aptx_install() {   # aptx_install MODDIR
    aptx_have || return 1
    mkdir -p "$1/system/${APTX_LIB%/*}" "$1/system/${APTX_CFG%/*}" &&
    cp "$APTX_SRC/${APTX_LIB##*/}" "$1/system/$APTX_LIB" && cp "$APTX_SRC/${APTX_CFG##*/}" "$1/system/$APTX_CFG" &&
    chmod 755 "$1/system/vendor/lib/rfsa" "$1/system/vendor/lib/rfsa/adsp" "$1/system/vendor/etc/acdbdata" &&
    chmod 644 "$1/system/$APTX_LIB" "$1/system/$APTX_CFG" &&
    chcon u:object_r:vendor_file:s0 "$1/system/vendor/lib/rfsa" "$1/system/vendor/lib/rfsa/adsp" "$1/system/$APTX_LIB" &&
    chcon u:object_r:vendor_configs_file:s0 "$1/system/vendor/etc/acdbdata" "$1/system/$APTX_CFG" &&
    aptx_ready "$1" && return 0
    aptx_remove "$1"; return 1
}
