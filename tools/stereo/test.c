/* host test: cc -O2 test.c -o t && ./t */
#include "palmafx.c"
#include <stdio.h>
#include <math.h>
#include <time.h>
#include <stdlib.h>
#define N 480
#define TOPDB (20 * log10(GAIN_TOP))
static float b[2 * N], o[2 * N]; static int bad;
#define OK(c, t) do { int q = (c); printf("%s %s\n", q ? "ok  " : "FAIL", t); if (!q) bad = 1; } while (0)
static handle_t mk(uint32_t rate, uint32_t dev) {
    handle_t h; int32_t r; uint32_t rs = 4; cfg_t c; memset(&c, 0, sizeof c); c.in.rate = c.out.rate = rate; c.in.channels = c.out.channels = 3; c.in.format = c.out.format = 5; c.out.access = 1;
    if (AELI.create(&D.uuid, 0, 0, &h)) return 0;
    (*h)->command(h, 1, sizeof c, &c, &rs, &r); (*h)->command(h, 9, 4, &dev, 0, 0); (*h)->command(h, 3, 0, 0, &rs, &r); return h;
}
static void run(handle_t h, float f, float al, float ar, float rate, float *pl, float *pr) {
    double p = 0; *pl = *pr = 0; double sl = 0, sr = 0; int c = 0;
    for (int k = 0; k < 100; k++) {
        for (int i = 0; i < N; i++, p += 2 * M_PI * f / rate) { b[2 * i] = al * sin(p); b[2 * i + 1] = ar * sin(p); }
        buf_t in = { N, b }, out = { N, o }; (*h)->process(h, &in, &out);
        if (k > 50) for (int i = 0; i < N; i++) { sl += o[2 * i] * o[2 * i]; sr += o[2 * i + 1] * o[2 * i + 1]; c++; }
    }
    *pl = 10 * log10(2 * sl / c + 1e-20); *pr = 10 * log10(2 * sr / c + 1e-20);
}
int main() {
    float l, r, F[] = { 200, 500, 1000, 2000, 4500, 8000, 12000 };
    puts("mono -60 dB: gain main / top"); for (int i = 0; i < 7; i++) { handle_t h = mk(48000, 2); run(h, F[i], .001, .001, 48000, &l, &r); printf("  %5.0f %6.1f %6.1f\n", F[i], l + 60, r + 60); AELI.release(h); }
    handle_t h = mk(48000, 2); run(h, 2000, .001, 0, 48000, &l, &r); OK(l + 60 > -1 && (TOPDB - 0.2) - (r + 60) > 12, "left goes to main"); printf("   %.1f %.1f\n", l + 60, r + 60);
    run(h, 2000, 0, .001, 48000, &l, &r); printf("   right only: %.1f %.1f\n", l + 60, r + 60); OK(r + 60 > TOPDB - 2, "right goes to top");
    float pk = 0, pt = 0; for (int k = 0; k < 200; k++) { for (int i = 0; i < 2 * N; i++) b[i] = (rand() / (float)RAND_MAX * 2 - 1); buf_t in = { N, b }, out = { N, o }; (*h)->process(h, &in, &out); for (int i = 0; i < N; i++) { pk = fmaxf(pk, fabsf(o[2 * i])); pt = fmaxf(pt, fabsf(o[2 * i + 1])); } }
    printf("   full scale noise peaks %.3f %.3f\n", pk, pt); OK(pk <= .9442f && pt <= .7081f, "limiters hold");
    for (int i = 0; i < 2 * N; i++) b[i] = i % 7 ? NAN : INFINITY; buf_t in = { N, b }, out = { N, o }; (*h)->process(h, &in, &out); (*h)->process(h, &in, &out);
    run(h, 1000, .001, .001, 48000, &l, &r); OK(l + 60 > 0 && l + 60 < 6, "recovers after NaN");
    uint32_t dev = 0x80; (*h)->command(h, 9, 4, &dev, 0, 0); for (int i = 0; i < 2 * N; i++) b[i] = i * 1e-4f; (*h)->process(h, &in, &out); int s = 1; for (int i = 0; i < 2 * N; i++) s &= o[i] == b[i]; OK(s, "headphones untouched");
    handle_t g = mk(96000, 2); (*g)->process(g, &in, &out); s = 1; for (int i = 0; i < 2 * N; i++) s &= o[i] == b[i]; OK(s, "unknown rate untouched");
    handle_t w = mk(44100, 2); run(w, 1000, .001, .001, 44100, &l, &r); printf("   44.1k at 1 kHz %.1f %.1f\n", l + 60, r + 60); OK(r + 60 > TOPDB - 1, "44.1k works");
    int n = 0; handle_t x[POOL + 2]; while (n < POOL + 2 && (x[n] = mk(48000, 2))) n++; OK(n == POOL - 3, "pool limit is clean"); for (int i = 0; i < n; i++) AELI.release(x[i]); OK(mk(48000, 2) != 0, "slots come back");
    clock_t t = clock(); run(h, 1000, .1, .1, 48000, &l, &r); (*h)->command(h, 9, 4, &(uint32_t){2}, 0, 0); t = clock(); run(h, 1000, .1, .1, 48000, &l, &r); printf("   1 s of sound: %.2f ms\n", (clock() - t) * 1000. / CLOCKS_PER_SEC);
    uint32_t rs = 4; int32_t rp; OK((*h)->command(h, 1, 5, b, &rs, &rp) == -22 && (*h)->command(h, 9, 0, 0, 0, 0) == -22 && (*h)->command(h, 77, 0, 0, 0, 0) == -22, "bad commands refused");
    puts(bad ? "FAILED" : "ALL OK"); return bad;
}
