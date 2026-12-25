# Palma stereo

`palmafx.c` is the audio effect behind `module/stereo.sh`: the main speaker and the earpiece as a stereo pair.
`build.sh` builds `libpalmafx.so` (zig, no NDK, no libc); copy it to `module/stereo/`. `test.c` is the host test. The tuning is in `gen.py`.
Measured with a laptop microphone: the earpiece is about 26 dB weaker than the main speaker, has no lows and a shrill top.
