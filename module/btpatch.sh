#!/system/bin/sh
# On-device byte patcher for the stock Bluetooth stack of the BOOX Palma (Android 11, QTI stack).
# Nothing proprietary is shipped: the module patches the user's OWN copy of the library at install time,
# after checking that the bytes are exactly the expected ones. A mismatch means "different firmware" -> no patch.

# rd FILE OFFSET COUNT -> lowercase hex of COUNT bytes
rd() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -v -tx1 | tr -d ' \n'; }

# wr FILE OFFSET HEX
wr() {
    _f=$1; _o=$2; _h=$3
    while [ -n "$_h" ]; do
        _b=${_h%"${_h#??}"}; _h=${_h#??}
        printf "\\$(printf '%03o' "0x$_b")" | dd of="$_f" bs=1 seek="$_o" conv=notrunc 2>/dev/null
        _o=$((_o + 1))
    done
}

# bt_patch FILE OFFSET ORIGINAL_HEX NEW_HEX  (0 = patched or already patched, 1 = unexpected bytes)
bt_patch() {
    _n=$((${#3} / 2))
    _cur=$(rd "$1" "$2" "$_n")
    [ "$_cur" = "$4" ] && return 0
    [ "$_cur" = "$3" ] || { echo "btpatch: unexpected bytes at $2 ($_cur)"; return 1; }
    wr "$1" "$2" "$4"
    [ "$(rd "$1" "$2" "$_n")" = "$4" ]
}

# bt_patchz FILE OFFSET NEWHEX : the target area must be zero padding (or already hold NEWHEX)
bt_patchz() {
    _n=$((${#3} / 2)); _z=$(printf '%*s' $((_n * 2)) '' | tr ' ' 0)
    bt_patch "$1" "$2" "$_z" "$3"
}

Z32=0000000000000000000000000000000000000000000000000000000000000000

# le32 N -> 4 bytes little-endian as hex
le32() { printf '%02x%02x%02x%02x' $(($1 & 255)) $((($1 >> 8) & 255)) $((($1 >> 16) & 255)) $((($1 >> 24) & 255)); }

# Codec types as the stack numbers them (BluetoothCodecConfig.mCodecType).
bt_type() {
    case "$1" in aac) echo 1 ;; aptx) echo 2 ;; aptxhd) echo 3 ;; aptxadaptive) echo 4 ;; ldac) echo 5 ;; aptxtws) echo 6 ;; *) return 1 ;; esac
}

# bt_set_disabled FILE "codec codec ..." [hw|sw] : (re)writes the cave at 0x1f270 that sits where the JNI reads each codec's priority
#   (w8 = codec type, w0 = priority). SBC 7001 -> 1 always; listed codecs -> -1 (disabled).
#   aptX is disabled unless BT_APTX=1 (its DSP encoder is installed, see btaptx.sh): the stack and the controller accept it, but
#   without the encoder a headset with aptX picks it by itself and has no sound at all. The other variants are always disabled.
bt_set_disabled() {
    case "$(rd "$1" 127600 4)" in 00000000|e82f40b9) ;; *) echo "btpatch: cave area is not ours"; return 1 ;; esac
    _sn=0; _sb=""
    _sl="aptxhd aptxadaptive aptxtws"; [ "$BT_APTX" = 1 ] || _sl="aptx $_sl"
    for _sc in $2; do case " $_sl " in *" $_sc "*) ;; *) _sl="$_sl $_sc" ;; esac; done
    for _sc in $_sl; do
        _sp=$(bt_type "$_sc") || { echo "btpatch: unknown codec $_sc"; return 1; }
        _sb="$_sb$(le32 $((0x7100011f | (_sp << 10))))$(le32 $((0x54000041)))$(le32 $((0x12800000)))"
        _sn=$((_sn + 1))
    done
    # hw (default): LDAC is offered but ranked below AAC (500 < 1001): AAC on the DSP is used, LDAC is a manual choice.
    # sw: LDAC, encoded by the CPU, is ranked above every other codec (6900; the highest of the others is 6001).
    # Only the stock default 3001 is lowered: the same code also parses the codec picked by hand in Developer options
    # (priority 1000000), and lowering that one too made the manual choice lose to AAC every time.
    [ "$3" = sw ] && _sr=6900 || _sr=500
    _sb="$(le32 $((0x7100011f | (5 << 10))))$(le32 $((0x540000a1)))$(le32 $((0x52800009 | (3001 << 5))))$(le32 $((0x6b09001f)))$(le32 $((0x54000041)))$(le32 $((0x52800000 | (_sr << 5))))$_sb"
    _sn=$((_sn + 2))
    _sk=$((7 + 3 * _sn))                                      # index of the final branch (at most 31: the cave is 32 words)
    _sh="$(le32 $((0xb9402fe8)))$(le32 $((0x35000008 | (5 << 5))))"
    _sh="$_sh$(le32 $((0x52800009 | (7001 << 5))))$(le32 $((0x6b09001f)))$(le32 $((0x54000041)))$(le32 $((0x52800020)))$_sb"
    _sh="${_sh}e02b00b9$(le32 $((0x14000000 | (((209844 - 127600 - 4 * _sk) >> 2) & 0x3ffffff))))"
    wr "$1" 127600 "$(printf '%*s' 256 '' | tr ' ' 0)" && wr "$1" 127600 "$_sh" && [ "$(rd "$1" 127600 $((${#_sh} / 2)))" = "$_sh" ]
}

# bt_build_jni SRC DST : libbluetooth_qti_jni.so (Android 11, 491280 bytes)
#   SBC priority 7001 -> 1 (the QTI default makes SBC beat every other codec); other values and an explicit user choice are untouched.
bt_build_jni() {   # bt_build_jni SRC DST [disabled codecs, e.g. "ldac aptx"] [hw|sw]
    [ "$(wc -c < "$1" | tr -d ' ')" = 491280 ] || { echo "btpatch: jni size differs, firmware not supported"; return 1; }
    # the source must be the stock file apart from our own SBC patch: foreign patches (offload NOP, LDAC hook) are refused
    case "$(rd "$1" 397220 4)" in 60033fd6|a3f8fe17) ;; *) false ;; esac && [ "$(rd "$1" 206276 4)" = 1c030094 ] ||
        { echo "btpatch: jni is already modified by something else, refusing"; return 1; }
    cp "$1" "$2" || return 1
    bt_set_disabled "$2" "$3" "$4" &&
    bt_patch "$2" 209840 e02b00b9 b0afff17 &&
    # LDAC: tell the Java layer the SoC supports it (cave + hook at the Vendor property callback)
    bt_patchz "$2" 127536 c80240b91f150071e10000543f0b0071ab000054490740390a01805229010a2a4907003960033fd654070114 &&
    bt_patch "$2" 397220 60033fd6 a3f8fe17 &&
    true || { rm -f "$2"; return 1; }
}

# bt_build_lbs SRC DST : libbluetooth_qti.so (Android 11, 4222440 bytes, stock md5 f8e6bd54...)
#   A2DP_SourceCodecIndex only knew SBC and AAC; vendor codecs (LDAC, aptX, aptX HD, Adaptive, TWS+) were rejected as "unsupported 0xff".
#   Two small caves in zero padding map (vendor id, codec id) to the codec index.
bt_build_lbs() {
    [ "$(wc -c < "$1" | tr -d ' ')" = 4222440 ] || { echo "btpatch: stack size differs, firmware not supported"; return 1; }
    cp "$1" "$2" || return 1
    bt_patchz "$2" 1003808 9ffc037121040054893240b88a7240783fb50471a10000545fa9027161000054a00080521b0000143f3d0171a10000545f0500716100005440008052150000143f5d0371a10000545f91007161000054600080520f0000143f5d0371a10000545fb502716100005480008052090000143f5d0371a10000545f95007161000054c000805203000014c1f9ffd0fa880514e488051400000000 &&
    bt_patchz "$2" 1004032 9ffc037121040054693240b86a7240783fb50471a10000545fa9027161000054a00080521b0000143f3d0171a10000545f0500716100005440008052150000143f5d0371a10000545f91007161000054600080520f0000143f5d0371a10000545fb502716100005480008052090000143f5d0371a10000545f95007161000054c000805203000014c1f9ffd02d890514f30b40f934890514 &&
    bt_patch "$2" 2454928 c1eeff90 e476fa17 &&
    bt_patch "$2" 2455356 c1eeff90 b176fa17 &&
    true || { rm -f "$2"; return 1; }
}
