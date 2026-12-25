# База знаний по панели BOOX Palma (onyxepd)

Собрано на живой читалке (root, Magisk, только чтение; единственное изменение в системе — на минуту
включался `kernel.kptr_restrict=0` для снятия адресов символов, потом возвращён в 2).

Все файлы нумерованные; в каждом вверху — статус факта:
- ПРОВЕРЕНО — наблюдалось на устройстве (лог, sysfs, чтение памяти);
- ИЗ ОБРАЗА — вычитано из распакованного `boot_a`/`dtbo_a`/framework.jar;
- ГИПОТЕЗА — вывод, требующий эксперимента.

Состав:
  01-device-panel.md      железо, панель, TCON, тайминги
  02-waveform.md          разбор eink_waveform.wbf: режимы, температуры, фазы
  03-ebc-sysfs.md         интерфейс /sys/class/ebc (что можно, что смертельно)
  04-ebc-ioctl.md         карта ioctl драйвера (0x7000..0x711D и 0x8FFE..0x9024)
  05-tcon-commands.md     команды TCON: какие шлются, какие никогда
  06-oec-service.md       полная таблица OEC (66 транзакций) + живые значения
  07-dt-flags.md          флаги device tree: что включено, что выключено
  08-symbols.md           426 символов ядра по дисплею, со смещениями от kbase
  09-kernel-strings.md    печатки драйвера как карта возможностей
  10-experiments-log.md   журнал экспериментов и замеров с результатами
  11-levers-and-ideas.md  рычаги: эффект/риск/как проверять (ранжировано)
  12-text-legibility.md   тонкий текст при быстрой прокрутке: что реально влияет
  14-hardware.md          железо: датчики, светодиоды, камера, чего нет (полностью см. docs/palma-hardware-inventory.md)
  15-kernel.md            ядро: schedtune, I/O, аффинити, HZ, замер каденции (полностью см. docs/palma-kernel-tuning.md)
  16-audio-bt-codecs.md   аудио: LDAC (есть, с DSP-модулем), aptX через offload, Adaptive/BT5.2 — нет
  17-bt-ldac-and-boot-anr.md  BT-кодеки по факту: LDAC/aptX HD режет таблица SoC; патч стека (адреса, байты), откат, safe mode; ANR «System не отвечает» на загрузке
  18-bt-ldac-state-and-handoff.md  текущее состояние BT, доказательство по HCI (LDAC заявляется), гейт val[1] в updateSocFeatureSupport, неудачный патч HAL (валит включение BT) и два оставшихся пути: JNI и dex

Сырые дампы (большие, не в git): ../audit/dev/ — boot.img, Image, dtbo.img, framework.jar,
framework-res.apk, kallsyms.txt, w.wbf, логи.
Скрипты анализа: ../tools/ (disa.py, ioctl_map*.py, gen_symbols_kb.py), ../audit/tools/ (cadence*.sh).

Модуль: /data/adb/modules/onyxepd (ctl.sh, service.sh, onyx_epd_api.ko) — peek/peekq/dget/dset/poke/wf/call.

  13-modem.md             модем: подсистема жива, но GSM-железа на плате нет- 16-final-tuning.md      итоговая настройка: BLACK 0xC0, turbo по группам, smartd
- [19. Bluetooth-кодеки: причины и решение](19-bt-codecs-solved.md)
- [20. Аппаратный aptX: работает (донорские файлы + перезапуск ADSP)](20-bt-aptx-hardware.md)
