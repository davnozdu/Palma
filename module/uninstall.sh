#!/system/bin/sh
# Module removal: put the Bluetooth codec properties back to the firmware values.
setprop persist.vendor.qcom.bluetooth.aac_vbr_ctl.enabled false
setprop persist.vendor.qcom.bluetooth.a2dp_offload_cap sbc-aptx-aptxtws-aptxhd-aac-ldac
setprop persist.bluetooth.a2dp_offload.cap sbc-aac-aptx-aptxhd-ldac
rm -f /data/adb/onyxepd.bt /data/adb/onyxepd.policy.stock
