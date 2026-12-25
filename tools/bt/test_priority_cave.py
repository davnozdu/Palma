#!/usr/bin/env python3
"""Runs the priority cave that module/btpatch.sh writes into libbluetooth_qti_jni.so and checks what priority the stack gets.
Usage: test_priority_cave.py <stock libbluetooth_qti_jni.so>   (md5 0e6e307f..., not in the repo: proprietary)
The same JNI code parses the default priorities at start AND the codec picked by hand in Developer options (1000000)."""
import itertools, os, struct, subprocess, sys, tempfile

SITE, CAVE, END, RET = 0x333B0, 0x1F270, 0x1F2F0, 0x333B4
HIGHEST = 1000000
MODULE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "module")


def build(stock, out, off, mode, aptx=0):
    subprocess.run(["sh", "-c", '. "$1"; bt_build_jni "$2" "$3" "$4" "$5"', "sh",
                    os.path.join(MODULE, "btpatch.sh"), stock, out, off, mode], check=True,
                   env={**os.environ, "BT_APTX": str(aptx)})
    return open(out, "rb").read()


def sx(v, bits):
    return v - (1 << bits) if v >> (bits - 1) else v


def run(lib, codec, prio):
    """Tiny interpreter for the few A64 instructions the cave uses; anything else is an error."""
    r, stored, nz, pc = {0: prio & 0xFFFFFFFF, 31: 0}, None, None, SITE
    for _ in range(64):
        if pc == RET:
            return sx(stored, 32)
        assert pc == SITE or CAVE <= pc < END, f"left the cave: {pc:#x}"
        i, = struct.unpack_from("<I", lib, pc)
        nxt = pc + 4
        if i == 0xB9402FE8: r[8] = codec                                             # ldr w8,[sp,#0x2c]
        elif i == 0xB9002BE0: stored = r[0]                                          # str w0,[sp,#0x28]
        elif i & 0xFC000000 == 0x14000000: nxt = pc + 4 * sx(i & 0x3FFFFFF, 26)      # b
        elif i & 0xFF000000 == 0x35000000:                                           # cbnz w
            if r[i & 31]: nxt = pc + 4 * sx(i >> 5 & 0x7FFFF, 19)
        elif i & 0xFF00001F == 0x54000001:                                           # b.ne
            if nz: nxt = pc + 4 * sx(i >> 5 & 0x7FFFF, 19)
        elif i & 0xFFC0001F == 0x7100001F: nz = r[i >> 5 & 31] != (i >> 10 & 0xFFF)  # cmp w,#imm
        elif i & 0xFFE0FC1F == 0x6B00001F: nz = r[i >> 5 & 31] != r[i >> 16 & 31]    # cmp w,w
        elif i & 0xFFE00000 == 0x52800000: r[i & 31] = i >> 5 & 0xFFFF               # movz w
        elif i & 0xFFE00000 == 0x12800000: r[i & 31] = ~(i >> 5 & 0xFFFF) & 0xFFFFFFFF  # movn w
        else: raise AssertionError(f"unexpected instruction {i:08x} at {pc:#x}")
        pc = nxt
    raise AssertionError("endless loop")


def main():
    stock, bad = sys.argv[1], 0
    codecs = {"aac": (1, 1001), "aptx": (2, 4001), "aptxhd": (3, 2001), "aptxadaptive": (4, 6001),
              "ldac": (5, 3001), "aptxtws": (6, 5001)}
    with tempfile.TemporaryDirectory() as t:
        for off, mode, aptx in itertools.product(("", "ldac", "aac", "aac aptx ldac", "aptx aptxhd", " ".join(codecs)), ("hw", "sw"), (0, 1)):
            lib = build(stock, os.path.join(t, "j.so"), off, mode, aptx)
            cases = [("sbc default", 0, 7001, 1), ("sbc by hand", 0, HIGHEST, HIGHEST)]
            for name, (typ, dflt) in codecs.items():
                gone = name in off.split() or (name == "aptx" and not aptx) or name in ("aptxhd", "aptxadaptive", "aptxtws")
                cases.append((name + " default", typ, dflt, -1 if gone else (6900 if mode == "sw" else 500) if name == "ldac" else dflt))
                cases.append((name + " by hand", typ, HIGHEST, -1 if gone else HIGHEST))
            for name, typ, prio, want in cases:
                got = run(lib, typ, prio)
                if got != want:
                    bad += 1
                    print(f"FAIL off=[{off}] {mode} {name}: {prio} -> {got}, expected {want}")
            # an update rebuilds from the already patched library: must give the same bytes as from stock
            if build(os.path.join(t, "j.so"), os.path.join(t, "k.so"), off, mode, aptx) != lib:
                bad += 1; print(f"FAIL off=[{off}] {mode} rebuild from a patched library differs")
    print("OK" if not bad else f"{bad} failed")
    return bool(bad)


sys.exit(main())
