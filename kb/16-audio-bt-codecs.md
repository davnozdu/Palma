# 16. Аудио и Bluetooth-кодеки: что есть, что включается

Проверено на устройстве 2026-12-16 (скрипты `audit/probe_bt_codecs.sh`, `probe_bt_deep.sh`).

## Bluetooth-стек

- `ro.bluetooth.library_name=libbluetooth_qti.so` — стек Qualcomm (не AOSP-шный Fluoride).
- SoC контроллера: `persist.vendor.qcom.bluetooth.soc=cherokee` = **WCN3990** (комбо Wi-Fi/BT, BT 5.0).
- Прошивки: `/vendor/bt_firmware/image/crbtfw21.tlv`, `crnv21.bin` (от 2021-05-17), плюс ap*/cm* варианты.
- A2DP offload включён: `ro.bluetooth.a2dp_offload.supported=true`,
  `persist.bluetooth.a2dp_offload.disabled=false`, split A2DP = true,
  HAL: `android.hardware.bluetooth.audio@2.0-impl.so`, `vendor.qti.hardware.bluetooth_audio@2.0/2.1-impl.so`.

## Какие кодеки заявлены

```
persist.bluetooth.a2dp_offload.cap          = sbc-aac-aptx-aptxhd-ldac
persist.vendor.qcom.bluetooth.a2dp_offload_cap = sbc-aptx-aptxtws-aptxhd-aac-ldac
```
В `Bluetooth.apk` присутствуют конфиги и source, и sink для: SBC, AAC, APTX, APTXHD, APTXADAPTIVE,
APTXTWSPLUS, LDAC (`mSplitA2DPSourceLdac`, `mSplitA2DPSinkAptxHd`, ...), плюс ключи приоритетов
`a2dp_source_codec_priority_aptx_hd`, `..._aptx_adaptive`.

## LDAC — есть полностью

- `/system/lib64/libldacBT_enc.so`, `libldacBT_abr.so` (+ 32-битные, + копии в APEX vndk v30).
- `/vendor/dsp/adsp/LdacModule.so.1` — модуль DSP, то есть LDAC может работать с offload в аудио-DSP.

## aptX — работает через offload только с донорским модулем DSP (см. kb/20)

Энкодер aptX при A2DP offload исполняет DSP (AVS-модуль `capi_v2_aptX_Classic.so`), поэтому
`libaptX_encoder.so` в userspace отсутствует. Но одного «offload включён» мало: в прошивке Palma
нет самого DSP-модуля и нет строки в `adsp_avs_config.acdb`, поэтому до v1.18 aptX согласовывался
и молчал. С файлами от Motorola (та же платформа) и перезапуском ADSP играет аппаратно — детали,
адреса и доказательства в kb/20-bt-aptx-hardware.md.

## aptX Adaptive / Snapdragon Sound — недостижимо

- В строке возможностей нет `aptxadaptive`; в APK есть сообщение
  «Disable Aptx Adaptive. Entry not present in offload property» — код есть, капабилити нет.
- Требуется BT 5.2 + ISO-каналы (FastConnect 6900/7800, WCN6855/6856), у нас BT 5.0 (WCN3990).
- LE Audio в AOSP с Android 13; на 11 нет ни фреймворка, ни HAL. Порт бессмыслен без железа.

## Как включить то, что есть

1. Подключить наушники → Настройки → Для разработчиков → «Аудиокодек Bluetooth» (список появляется
   только при подключённом A2DP-устройстве). Ключи: `bluetooth_select_a2dp_codec_type`,
   `..._sample_rate`, `..._bits_per_sample`, `..._channel_mode` в Settings.Global.
2. Проверить фактическое согласование: `dumpsys bluetooth_manager` (блок A2DP State: Codec ...),
   лог `logcat | grep -iE "codec|ldac|aptx"`.

## Проводной звук

Кодек WCD937x («rouleur»): модули `audio_rouleur.ko`, `audio_rouleur_slave.ko`, `audio_wcd937x*.ko`
загружены, карта `bengal-idp-snd-card` на месте, `audio.usb.default.so` — USB-аудио работает.
К LDAC отношения не имеет.
