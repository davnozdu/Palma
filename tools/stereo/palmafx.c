/* Palma stereo: Android audio effect (32-bit, no libc) for the two unequal speakers of the BOOX Palma.
 * ch0 -> main speaker (AW87390 amplifier), ch1 -> earpiece (codec EAR output, about 26 dB weaker, no lows, shrill top).
 * Works only while the output device is the speaker; everything else passes through untouched.
 * The volume is applied before effects, so the limiters see the real level: at night volume the earpiece gets its full
 * make-up gain, near full volume it is held at a safe peak. Filter coefficients come from gen.py (coef.h). */
#include <stdint.h>
#include <stddef.h>
#include "coef.h"
typedef struct { uint32_t a; uint16_t b, c, d; uint8_t e[6]; } uuid_t;
typedef struct { uuid_t type, uuid; uint32_t api, flags; uint16_t cpu, mem; char name[64], impl[64]; } desc_t;
typedef struct { size_t frames; float *f; } buf_t;
typedef struct { buf_t buf; uint32_t rate, channels; void *get, *rel, *cookie; uint8_t format, access; uint16_t mask; } bcfg_t;
typedef struct { bcfg_t in, out; } cfg_t;
struct itf;
typedef struct itf **handle_t;
struct itf {
    int32_t (*process)(handle_t, buf_t *, buf_t *);
    int32_t (*command)(handle_t, uint32_t, uint32_t, void *, uint32_t *, void *);
    int32_t (*get_descriptor)(handle_t, desc_t *);
    int32_t (*process_reverse)(handle_t, buf_t *, buf_t *);
};
typedef struct {
    struct itf *itf; int used, on, speaker, set; cfg_t cfg;
    float z[NBQ][2], sl, gm, gt, gw;
} fx_t;
#define POOL 48
static fx_t pool[POOL];
static const desc_t D = { { 0x7a1b0c52, 0x3d5e, 0x4f0a, 0x9c11, { 0x50, 0x61, 0x6c, 0x6d, 0x61, 0x31 } },
    { 0x7a1b0c53, 0x3d5e, 0x4f0a, 0x9c11, { 0x50, 0x61, 0x6c, 0x6d, 0x61, 0x32 } },
    0x20000, (2 << 3) | (1 << 9), 10, 4, "Palma stereo", "onyxepd" };   /* insert last, wants SET_DEVICE */
void *memcpy(void *d, const void *s, size_t n) { char *a = d; const char *b = s; while (n--) { *a++ = *b++; __asm__(""); } return d; }
void *memset(void *d, int c, size_t n) { char *a = d; while (n--) { *a++ = (char)c; __asm__(""); } return d; }

static void clear(fx_t *x) { memset(x->z, 0, sizeof x->z); x->sl = 0; x->gm = x->gt = x->gw = 1; }
static inline float bq(const float *c, float *z, float v) {
    float y = c[0] * v + z[0]; z[0] = c[1] * v - c[3] * y + z[1]; z[1] = c[2] * v - c[4] * y; return y;
}
/* peak limiter: instant attack, about 150 ms release */
static inline float lim(float v, float *g, float top) {
    float a = v < 0 ? -v : v; *g += (1 - *g) * 0.00014f;
    if (a * *g > top) *g = top / a;
    return v * *g;
}
static int32_t process(handle_t h, buf_t *in, buf_t *out) {
    fx_t *x = (fx_t *)h;
    if (!x || !in || !out || !in->f || !out->f) return -22;
    if (!x->on) return -61;                                        /* -ENODATA */
    size_t n = in->frames < out->frames ? in->frames : out->frames;
    const float *i = in->f; float *o = out->f; int add = x->cfg.out.access == 2;
    int run = x->speaker && x->set >= 0; const float (*c)[5] = run ? COEF[x->set] : 0;
    for (; n--; i += 2, o += 2) {
        float l = i[0], r = i[1];
        if (run) {
            float m = (l + r) * .5f, s = (l - r) * .5f;
            x->sl += SPLIT * (s - x->sl); s -= x->sl;              /* lows stay in the middle */
            float a = (m + SIDE_MAIN * s) * GAIN_MAIN, b = (m - s) * GAIN_TOP;
            float w = lim(bq(c[NTOP], x->z[NTOP], a) * WARM, &x->gw, TOP_WARM);
            for (int k = 0; k < NMAIN; k++) a = bq(c[k], x->z[k], a);
            for (int k = NMAIN; k < NTOP; k++) b = bq(c[k], x->z[k], b);
            l = lim(a + w, &x->gm, TOP_MAIN); r = lim(b, &x->gt, TOP_TOP);
        }
        if (add) { o[0] += l; o[1] += r; } else { o[0] = l; o[1] = r; }
    }
    if (run) for (int k = 0; k < NBQ; k++) for (int j = 0; j < 2; j++) {   /* no denormals, no NaN left behind */
        float v = x->z[k][j]; if (!(v > 1e-15f || v < -1e-15f) || v > 1e6f || v < -1e6f) x->z[k][j] = 0;
    }
    if (!(x->gm > 0 && x->gm <= 1)) x->gm = 1;
    if (!(x->gt > 0 && x->gt <= 1)) x->gt = 1;
    if (!(x->gw > 0 && x->gw <= 1)) x->gw = 1;
    if (!(x->sl > -1e6f && x->sl < 1e6f)) x->sl = 0;
    return 0;
}
static int32_t reply(uint32_t *rs, void *r, int32_t v) { if (!rs || *rs < 4 || !r) return -22; *(int32_t *)r = v; *rs = 4; return 0; }
static int32_t command(handle_t h, uint32_t cmd, uint32_t n, void *p, uint32_t *rs, void *r) {
    fx_t *x = (fx_t *)h; if (!x) return -22;
    switch (cmd) {
    case 0: clear(x); return reply(rs, r, 0);
    case 1: {
        if (n < sizeof(cfg_t) || !p) return -22;
        cfg_t *c = p;
        if (c->in.format != 5 || c->out.format != 5 || c->in.channels != 3 || c->out.channels != 3 || c->in.rate != c->out.rate) return reply(rs, r, -22);
        x->cfg = *c; x->set = c->in.rate == 48000 ? 0 : c->in.rate == 44100 ? 1 : -1; clear(x); return reply(rs, r, 0); }
    case 2: clear(x); return 0;
    case 3: x->on = 1; return reply(rs, r, 0);
    case 4: x->on = 0; return reply(rs, r, 0);
    case 5: return reply(rs, r, 0);
    case 9: if (n < 4 || !p) return -22; { int s = *(uint32_t *)p == 2 || *(uint32_t *)p == 0x400000; if (s != x->speaker) clear(x); x->speaker = s; } return 0;
    case 10: case 11: case 13: return 0;
    case 14: if (!rs || *rs < sizeof(cfg_t) || !r) return -22; *(cfg_t *)r = x->cfg; *rs = sizeof(cfg_t); return 0;
    }
    return -22;
}
static int32_t get_desc(handle_t h, desc_t *d) { if (!h || !d) return -22; *d = D; return 0; }
static struct itf ITF = { process, command, get_desc, 0 };
static int same(const uuid_t *u) { const char *a = (const char *)u, *b = (const char *)&D.uuid; for (int i = 0; i < 16; i++) if (a[i] != b[i]) return 0; return 1; }
static int32_t create(const uuid_t *u, int32_t session, int32_t io, handle_t *h) {
    (void)session; (void)io; if (!u || !h) return -22; if (!same(u)) return -2;
    for (int i = 0; i < POOL; i++) if (!__atomic_exchange_n(&pool[i].used, 1, __ATOMIC_ACQUIRE)) {
        fx_t *x = &pool[i]; x->itf = &ITF; x->on = 0; x->speaker = 0; x->set = -1; memset(&x->cfg, 0, sizeof x->cfg); clear(x);
        *h = (handle_t)x; return 0;
    }
    return -12;
}
static int32_t release(handle_t h) { if (!h) return -22; ((fx_t *)h)->on = 0; __atomic_store_n(&((fx_t *)h)->used, 0, __ATOMIC_RELEASE); return 0; }
static int32_t descriptor(const uuid_t *u, desc_t *d) { if (!u || !d) return -22; if (!same(u)) return -2; *d = D; return 0; }
__attribute__((visibility("default"))) struct {
    uint32_t tag, version; const char *name, *impl;
    int32_t (*create)(const uuid_t *, int32_t, int32_t, handle_t *); int32_t (*release)(handle_t); int32_t (*desc)(const uuid_t *, desc_t *);
} AELI = { 0x41454c54, 0x30000, "Palma stereo", "onyxepd", create, release, descriptor };
_Static_assert(sizeof(uuid_t) == 16 && sizeof(desc_t) == 172, "layout");
