#!/bin/sh
# Usage: build.sh <libbluetooth_audio_session_qti.so from /vendor/lib> <output dir>. Needs zig.
set -e
D="$(cd "$(dirname "$0")" && pwd)"
zig cc -target arm-linux-musleabi -mcpu=cortex_a53 -mfloat-abi=soft -mthumb -Os -fPIC -fvisibility=hidden -fno-stack-protector -fno-sanitize=all \
  -fno-builtin -fno-unwind-tables -fno-asynchronous-unwind-tables -nostdlib -shared -s \
  -Wl,-soname,libbluetooth_audio_sw_shim.so -Wl,-z,max-page-size=4096 -Wl,--hash-style=both \
  "$D/shim.c" "$1" -o "$2/libbluetooth_audio_sw_shim.so"
