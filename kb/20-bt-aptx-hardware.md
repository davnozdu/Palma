# 20. Аппаратный aptX на Palma: работает (26.12.2026, проверено на устройстве)

Коротко: aptX Classic **работает аппаратно** (кодирует ADSP через A2DP offload), если положить
три файла с Motorola (та же платформа bengal / SM6115) и **перезапустить ADSP**. «Нет лицензии» —
ложный след. Подробности ниже; скрипты — `tools/bt/aptx/`.

## Что было не так в выводах v1.18

1. `core_get_license_status: cmdrsp_license_result.result = 0x15 for module 0x131ff` — это НЕ отказ
   лицензии при загрузке модуля. Ядро (`audio_q6.ko`, `core_get_license_status`) шлёт в ADSP
   `AVCS_CMD_GET_LICENSE_VALIDATION_RESULT` (0x1291A) по mixer-контролу «APTX Dec License» при
   старте HAL (в dmesg видно 2 вызова на каждой загрузке, ~10.29 с и ~10.92 с). 0x15 = `ADSP_ENOTEXIST`
   («нет лицензии с таким id»), и тот же 0x15 встречается в логах чужих телефонов, где звук работает.
   Путь загрузки модулей (`q6afe_load_avcs_modules` → `q6core_avcs_load_unload_modules`) лицензию
   вообще не спрашивает. Ни `core_set_license`, ни `AVCS_CMD_SET_LICENSE` на Palma не вызываются.
2. Настоящая ошибка в dmesg при попытке играть aptX:
   `aprv2_core_fn_q: Cmd = AVCS_CMD_LOAD__MODULES failed status[ADSP_EFAILED]`,
   `q6core_avcs_load_unload_modules: modules load/unload failed -1`,
   `__afe_port_start:encoder load for port 0x400e failed -1` — и так каждые ~350 мс, пока плеер пытается играть.
3. Причина отказа: ADSP берёт реестр модулей (AMDB) из `adsp_avs_config.acdb`, но читает его
   **один раз при старте ADSP**. Файлы, подложенные в работающую систему, DSP не видит, пока
   ADSP не перезапущен. В тесте: до перезапуска ADSP — 39 отказов `AVCS_CMD_LOAD__MODULES`,
   после (`echo 1 > /sys/kernel/boot_adsp/ssr`, время 921 с) — ни одного, и модуль открылся:
   `adsprpcd: apps_std_imp.c:826: Successfully opened file /vendor/lib/rfsa/adsp/capi_v2_aptX_Classic.so`.

## Куда какие файлы (проверено)

| Файл | Куда | Откуда | Размер / sha256 |
|---|---|---|---|
| `capi_v2_aptX_Classic.so` | `/vendor/lib/rfsa/adsp/` | Motorola guamp (bengal), дамп `msi-user-11-RPXS31.Q2-58-17-4-4-711c1-release-keys` | 37 332 б, `c7deaa23890e2a812634f66cd2199e278073079ccc6e01d6a35dd7abc2222f0c` |
| `capi_v2_aptX_HD.so` | `/vendor/lib/rfsa/adsp/` | там же | 41 428 б, `e52b61595c1f6b28bde63e91eee1e21e6bc8781eed55f893cf188c7c4bae707f` |
| `adsp_avs_config.acdb` | `/vendor/etc/acdbdata/` (корень!) + можно в IDP/ и QRD/ | Moto guamp (`TheMuppets/proprietary_vendor_motorola_guamp`, путь `proprietary/vendor/etc/acdbdata/adsp_avs_config.acdb`) | 384 б |

Почему именно так (доказательства из файлов устройства):
- `libadsprpc.so` задаёт DSP переменные путей: `ADSP_LIBRARY_PATH` = `…;/vendor/lib/rfsa/adsp;/vendor/lib/rfsa/dsp;/vendor/dsp;`
  и `ADSP_AVS_CFG_PATH` = `…;/vendor/etc/acdbdata/;`. Поэтому модуль ищется в `/vendor/lib/rfsa/adsp`,
  а конфиг — в корне `/vendor/etc/acdbdata` (не в `IDP/`).
- В самом ADSP-фирмваре (`adsp.b25` / `adsp.b34` из `/vendor/firmware_mnt/image`) строка
  `file://adsp_avs_config.acdb?env=ADSP_AVS_CFG_PATH&delim=;`. На стоке Palma файла нет — DSP
  работает только со встроенным списком.
- Moto-`adsp_avs_config.acdb` по содержимому совпадает с Pixel 3 (`device_google_bonito`): блок
  `MREGINFO4` с двумя модулями — `APTX_ENC` → `capi_v2_aptX_Classic.so` / `capi_v2_aptx_classic_enc`
  (id 0x131b0..0x131b3, лицензионный id 0x131ff) и `APTX_ENC_HD` → `capi_v2_aptX_HD.so`.
- Moto-модуль — ELF32 Hexagon (`SONAME capi_v2_aptX_Classic_Encoder.so`, сборка
  `APTX.ENC.1.0-00001-HEX-V66-SDK3-4-C8.CLHD.BIN-8`) с двумя дополнительными program header’ами
  (hash+signature), которых нет у родных `LdacModule.so.1`. Подписанный Qualcomm, поставился без
  ругани проверки подписи (в фирмваре есть `/statichashes/<имя>` для 29 родных модулей; aptX там
  нет, но loader всё равно его загрузил).

## Как проверить (без перезагрузки, обратимо)

Скрипты в `tools/bt/aptx/` (на устройство кладутся в `/data/local/tmp/aptx/`):
- `01_stage.sh` — bind-mount’ы: копии `/vendor/lib/rfsa/adsp` и `/vendor/etc/acdbdata` с
  добавленными файлами Moto; метки SELinux копиям проставляются (`vendor_file` / `vendor_configs_file`).
  `/vendor` сам read-only, поэтому только bind-mount.
- `02_build_jni_aptx.sh` — из установленного `btpatch.sh` (модуль onyxepd) делает вариант
  `jni_aptx.so`: строка `_sl="aptx aptxhd aptxadaptive aptxtws"` → `_sl=""`, затем
  `bt_set_disabled $FILE "" hw`. Пещеры: aptX не получает -1, остаётся заводской приоритет
  (aptX 4001 / TWS+ 5001), LDAC 500, AAC 1001, SBC 1.
- `03_apply_jni_aptx.sh` — положить JNI **в файл модуля** `/data/adb/modules/onyxepd/system/lib64/libbluetooth_qti_jni.so`
  через `dd conv=notrunc` (путь `/system/lib64/…` только для чтения: «Read-only file system»;
  запись в файл модуля меняет тот же inode, и оверлей сразу отдаёт новые байты), затем
  `svc bluetooth disable; sleep 3; svc bluetooth enable` — процесс `com.android.bluetooth`
  перезапускается (pid меняется), читает новый JNI, гарнитура сама переподключается и выбирает aptX.
- **Перезапуск ADSP**: `echo 1 > /sys/kernel/boot_adsp/ssr` (под root). dmesg: `apr_adsp_down: Q6 is Down`
  → перезагрузка образа → `apr_adsp_up: Q6 is Up` (~0.7 с), `adsprpcd` поднимается заново
  (`received signal 11` — это штатный рестарт при SSR). Bluetooth-соединение и аудио-HAL
  переживают, полная перезагрузка не нужна.
- `04_check.sh` — dmesg/logcat/dumpsys: кодек, ошибки загрузки модулей, открытие файла.

Запуск воспроизведения в тесте: mp3 в `/sdcard/Music`, `am start -a android.intent.action.VIEW -t audio/mpeg -d file:///sdcard/Music/x.mp3`,
через 2 с `input keyevent 126` (PLAY). Музыкальный плеер Onyx (`com.onyx.musicplayer`) обрабатывает VIEW.

## Что подтверждено (25.12.2026, Noble FoKus Apollo)

```
Current Codec: aptX
A2DP aptX State: Priority 4001, Config Rate=44100 Bits=16 Mode=STEREO, Selectable: да
logcat adsprpcd: Successfully opened file /vendor/lib/rfsa/adsp/capi_v2_aptX_Classic.so
logcat a2dp_vendor_aptx_encoder: aptX is running in offload mode
audio_flinger: Output thread type 4 (OFFLOAD), AUDIO_DEVICE_OUT_BLUETOOTH_A2DP, Standby: no
dmesg после SSR: __afe_port_start: port id: 0x400e — без ошибок; до SSR — 39 отказов ADSP_EFAILED
```
Звук слышен в наушниках (проверено на слух).

Состояние кодеков на Palma (аппаратный = кодирует DSP):
- **aptX Classic** — аппаратно, только с донорским модулем + avs config + перезапуском ADSP.
- **AAC** — аппаратно (DSP), приоритет 1001 (по умолчанию).
- **SBC** — аппаратно, приоритет 1.
- **LDAC** — только программно (CPU, `ldac_sw_shim` из 1.17): контроллер LDAC не принимает.
- **aptX TWS+** — чип заявляет, Apollo не поддерживает → Selectable: Invalid.
- **aptX HD** — модуль `capi_v2_aptX_HD.so` подложен, но чип бит aptX HD (0x20) не заявляет → в списке нет.
- **aptX Adaptive** — недостижимо (BT 5.0).

## Что не сделано / опасно

- **Перезагрузка**: bind-mount’ы и перезапуск ADSP не переживают ребут. Если просто перезагрузиться
  с JNI «aptX включён» без донорских файлов — вернётся баг 1.18 (наушники выбирают aptX и молчат).
  Для постоянной работы нужен Magisk-оверлей с файлами (`$MODID/system/vendor/lib/rfsa/adsp/…`,
  `$MODID/system/vendor/etc/acdbdata/adsp_avs_config.acdb`), чтобы они были видны до старта ADSP,
  и включение aptX в JNI только при наличии модуля. После ребута не проверялось.
- Файлы Qualcomm/Motorola — не в репозиторий и не в релизный zip; только локально на устройстве.
- aptX HD не проверялся дальше «нет в списке» (нужен бит в маске HAL/стеке и гарнитура с aptX HD).
- Опыт с `capi_v2_aptX_HD.so` и `adsp_avs_config.acdb` без перезапуска ADSP (24.12) давал ADSP_EFAILED
  именно из-за того, что DSP не перечитал конфиг.

## Обновление: закреплено в модуле v1.19 (25.12.2026)
Файлы лежат в `/data/adb/onyxepd.aptx` (только на устройстве), `module/btaptx.sh` при установке сверяет их md5 и кладёт в оверлей. aptX в JNI разрешён, только если они на месте (`BT_APTX=1`), HD, Adaptive и TWS+ всегда отключены. После перезагрузки проверено: ADSP стартует уже с файлами, `adsprpcd` открывает кодировщик, отказов `AVCS_CMD_LOAD__MODULES` 0, кодек aptX, воспроизведение идёт. Ручной перезапуск ADSP не нужен; скрипты `tools/bt/aptx` рассчитаны на v1.18 и в репозиторий не входят.
