/* libbluetooth_audio_sw_shim.so (32-bit ARM, vendor).
 *
 * The stock AOSP HAL audio.bluetooth.default.so can play PCM into a Bluetooth session, but it looks for
 * the session in libbluetooth_audio_session.so. On the Palma the Bluetooth stack opens its sessions in
 * libbluetooth_audio_session_qti.so, so the HAL never sees one. This library exports the AOSP names and
 * forwards them to the QTI library. The classes have the same calling convention; the differences are:
 *   - PortStatusCallbacks: AOSP has 2 std::function (48 bytes), QTI has 3 (72 bytes). See RegisterStatusCback.
 *   - AudioConfiguration: AOSP has a tagged union (tag +0, PCM parameters +4, 32 bytes), QTI a plain struct
 *     (PCM parameters +0, codec parameters after them, 76 bytes). See GetAudioConfig.
 */
#define A(n) "_ZN7android9bluetooth5audio" n
#define Q(n) "_ZN6vendor3qti15bluetooth_audio" n
#define EXP __attribute__((visibility("default")))
typedef unsigned u;
typedef unsigned char b8;

#define FWD(id, name, qname, ret, params, args) \
    extern ret q_##id params __asm__(Q(qname)); \
    EXP ret a_##id params __asm__(A(name)); \
    ret a_##id params { return q_##id args; }

FWD(ready,   "21BluetoothAudioSession14IsSessionReadyEv", "21BluetoothAudioSession14IsSessionReadyEv", b8, (void *s), (s))
FWD(start,   "21BluetoothAudioSession11StartStreamEv", "21BluetoothAudioSession11StartStreamEv", b8, (void *s), (s))
FWD(suspend, "21BluetoothAudioSession13SuspendStreamEv", "21BluetoothAudioSession13SuspendStreamEv", b8, (void *s), (s))
FWD(stop,    "21BluetoothAudioSession10StopStreamEv", "21BluetoothAudioSession10StopStreamEv", void, (void *s), (s))
FWD(write,   "21BluetoothAudioSession15OutWritePcmDataEPKvj", "21BluetoothAudioSession15OutWritePcmDataEPKvj", u, (void *s, const void *p, u n), (s, p, n))
FWD(pos,     "21BluetoothAudioSession23GetPresentationPositionEPyS3_P8timespec", "21BluetoothAudioSession23GetPresentationPositionEPyS3_P8timespec", b8, (void *s, void *a, void *b, void *t), (s, a, b, t))
FWD(meta,    "21BluetoothAudioSession20UpdateTracksMetadataEPK15source_metadata", "21BluetoothAudioSession20UpdateTracksMetadataEPK15source_metadata", void, (void *s, const void *m), (s, m))
FWD(unreg,   "21BluetoothAudioSession21UnregisterStatusCbackEt", "21BluetoothAudioSession21UnregisterStatusCbackEt", void, (void *s, u c), (s, c))
/* returns std::shared_ptr through a hidden first argument */
FWD(inst,    "29BluetoothAudioSessionInstance18GetSessionInstanceERKNS_8hardware9bluetooth5audio4V2_011SessionTypeE",
             "29BluetoothAudioSessionInstance18GetSessionInstanceERKNS0_8hardware15bluetooth_audio4V2_011SessionTypeE", void *, (void *ret, const b8 *type), (ret, type))

/* libc++ std::function on 32-bit ARM: 16 bytes of inline storage, pointer to the callable at +16, 4 bytes of padding.
 * The pointer aims at the inline storage when the callable is small, so it must follow the copy. The callables are
 * std::function<> made by the HAL from plain function pointers, so moving their bytes is safe; the QTI library
 * clones them before it returns. */
struct fn { u buf[4]; void *f; u pad; };
struct cb_aosp { struct fn control, session; };
struct cb_qti  { struct fn control, session, params; };
_Static_assert(sizeof(struct cb_aosp) == 48 && sizeof(struct cb_qti) == 72, "callback layout");

static void mv(volatile struct fn *d, const struct fn *s) {
    for (int i = 0; i < 4; i++) d->buf[i] = s->buf[i];
    d->pad = 0;
    d->f = s->f == (const void *)s->buf ? (void *)d->buf : s->f;
}
extern u q_reg(void *s, const struct cb_qti *c) __asm__(Q("21BluetoothAudioSession19RegisterStatusCbackERKNS1_19PortStatusCallbacksE"));
EXP u a_reg(void *s, const struct cb_aosp *c) __asm__(A("21BluetoothAudioSession19RegisterStatusCbackERKNS1_19PortStatusCallbacksE"));
u a_reg(void *s, const struct cb_aosp *c) {
    struct cb_qti q __attribute__((aligned(8)));
    static const struct fn none;
    mv(&q.control, &c->control);
    mv(&q.session, &c->session);
    mv(&q.params, &none);          /* empty std::function: the QTI side must not call it for a software session */
    return q_reg(s, &q);
}

/* PcmParameters: u32 sampleRate, u8 channelMode, u8 bitsPerSample. Same in both, except 24 kHz: 0x60 in QTI, 0x80 in AOSP.
 * The HAL gets a reference and reads it at once; there is one buffer per session type (byte at session+4:
 * 1 = A2DP software, 2 = A2DP hardware, 3 = hearing aid). */
struct pcm { u rate; b8 channels, bits; };
struct cfg_aosp { b8 tag; struct pcm pcm; u rest[5]; };
_Static_assert(sizeof(struct cfg_aosp) == 32 && __builtin_offsetof(struct cfg_aosp, pcm) == 4, "config layout");
extern const struct pcm *q_getcfg(void *s) __asm__(Q("21BluetoothAudioSession14GetAudioConfigEv"));
EXP const struct cfg_aosp *a_getcfg(void *s) __asm__(A("21BluetoothAudioSession14GetAudioConfigEv"));
const struct cfg_aosp *a_getcfg(void *s) {
    static struct cfg_aosp out[4];
    b8 type = ((const b8 *)s)[4] & 3;
    const struct pcm *q = q_getcfg(s);
    struct cfg_aosp *o = &out[type];
    o->tag = type == 2;            /* a hardware session has codec parameters, which this HAL does not use */
    o->pcm.rate = q->rate == 0x60 ? 0x80 : q->rate;
    o->pcm.channels = q->channels;
    o->pcm.bits = q->bits;
    return o;
}

/* android::hardware::bluetooth::audio::V2_0::AudioConfiguration, 32 bytes: tag 0 = PCM, 1 = codec */
EXP u a_inv_sw[8] __asm__(A("21BluetoothAudioSession33invalidSoftwareAudioConfigurationE")) = {0};
EXP u a_inv_off[8] __asm__(A("21BluetoothAudioSession32invalidOffloadAudioConfigurationE")) = {1};
