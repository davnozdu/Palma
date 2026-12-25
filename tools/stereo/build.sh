#!/bin/sh
# 32-bit ARM library for the audio HAL. Needs zig; no NDK, no libc.
cd "$(dirname "$0")" && python3 gen.py && zig cc -target arm-linux-musleabi -mcpu=cortex_a53 -mfloat-abi=softfp -O2 -ffast-math -fno-finite-math-only \
  -fPIC -shared -nostdlib -ffreestanding -fno-stack-protector -fno-sanitize=all -fno-unwind-tables -fno-asynchronous-unwind-tables \
  -fvisibility=hidden -Wall -Wl,-soname,libpalmafx.so -Wl,--hash-style=both -Wl,-z,max-page-size=4096 -s palmafx.c -o libpalmafx.so && ls -l libpalmafx.so
