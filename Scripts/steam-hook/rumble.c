// rumble.c — Steam Input rumble for macOS Steam's virtual Xbox pads (arm64 Steam only).
//
// Ported from NotProton (https://github.com/NotProtonNot/NotProton), dylib/hooks/hook_rumble.c at 15520d0
// (2026-11-27, "Steam Input Haptics support", by NotProtonNot), GPL-3.0-or-later like Silo. The decoding of Steam's code
// below is NotProton's, unchanged apart from logging. Silo's changes: no Dobby — the three calls are caught with dyld
// interposing (this library rides in with DYLD_INSERT_LIBRARIES, see SteamWithSilo.swift) and SetActive with its vtable
// slot; the anchor/RTTI/function-start lookups are written here instead of NotProton's resolver.
//
// Why: Steam for macOS gives games virtual Xbox 360 pads ("GamePad-N", 045e:028e, userspace HID devices) whose
// set-report handler in libsteaminput.dylib is a stub (mov w0,#0; ret), so every rumble report a game sends is dropped
// (Silo measured the pad side 2026-11-27: no output report reaches the controller). The handler is wrapped: an Xbox 360
// rumble report (08 00 <left> <right>) is passed to Steam's own CHIDIOThread::TriggerVibration for the physical
// controller that drives that virtual pad, then to the stub as before.
//
// Off with SILO_STEAM_RUMBLE=0. SILO_HOOK_LOG shows what was found.
#include <Block.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void silo_hook_log(const char *fmt, ...);
void silo_rumble_install(void);

#if defined(__arm64__)
#define LOG(...) silo_hook_log(__VA_ARGS__)

#define THREAD_TYPE   "N16CSteamController12CHIDIOThreadE"
#define XINPUT_TYPE   "25CSteamControllerXInputOSX"
#define THREAD_NAME   "CSteamController::CHIDIO Thread"
#define RESERVE_STR   "Steam Controller reserving XInput slot %d\n"
#define PADS          16
#define VTABLE_MAX    96
#define BODY_MAX      64

typedef void *np_hid_user_device_t;
typedef int (^np_set_report_block_t)(uint32_t type, uint32_t id, const uint8_t *report, CFIndex len);
typedef void (*np_vibrate_fn)(uintptr_t thread, uint32_t appid, uint64_t pad, uint32_t left, uint32_t right);
typedef uint64_t (*np_set_active_fn)(uintptr_t xinput, uint32_t pad, uint32_t on);

// The originals. Calls from this library are not interposed, so these reach IOKit's own functions. Weak: an interpose
// entry for NULL never matches anything.
extern void IOHIDUserDeviceRegisterSetReportBlock(np_hid_user_device_t dev, np_set_report_block_t block)
    __attribute__((weak_import));
extern CFTypeRef IOHIDUserDeviceCopyProperty(np_hid_user_device_t dev, CFStringRef key) __attribute__((weak_import));

// tier0's CThread calls are looked up once steamclient is loaded: tier0 comes in after this library, so a static
// interpose entry for them is bound to NULL (measured) and never matches.
#define SETNAME_SYM "_ZN16SteamThreadTools7CThread7SetNameEPKc"
#define DTOR_SYM    "_ZN16SteamThreadTools7CThreadD2Ev"

static CFTypeRef (*copy_property)(np_hid_user_device_t, CFStringRef) = IOHIDUserDeviceCopyProperty;
static void (*orig_register_set)(np_hid_user_device_t, np_set_report_block_t) = IOHIDUserDeviceRegisterSetReportBlock;
static void (*orig_set_name)(void *thread, const char *name);
static void (*orig_thread_dtor)(void *thread);
static np_set_active_fn orig_set_active;
static _Atomic int g_ready;   // steamclient decoded and SetActive hooked: until then everything passes through

static uintptr_t g_thread_vptr, g_xinput_vptr;
static np_vibrate_fn g_vibrate;
static struct {
    uint32_t cthread;
    uint32_t stride;    // sizeof one controller's state
    uint32_t active;    // uint8
    uint32_t owner;     // pointer, can be NULL
    uint32_t appid;     // in owner
    uint32_t base;
    uint32_t vpad;      // uint8
    uint32_t slot_map;  // uint32[16] in CSteamControllerXInputOSX
} g_off;

struct silo_interpose { const void *r; const void *o; };
static _Atomic uintptr_t g_thread;
static uintptr_t string_function(const struct mach_header_64 *mh, const char *str);
static _Atomic int g_slot_vpad[PADS];  // GamePad slot -> virtual pad, or -1

// A64 fields
static unsigned rd(uint32_t w) { return w & 31; }
static unsigned rn(uint32_t w) { return (w >> 5) & 31; }
static unsigned rm(uint32_t w) { return (w >> 16) & 31; }
static uint32_t imm12(uint32_t w) { return (w >> 10) & 0xfff; }
#define LDR_X(w)    (((w) & 0xFFC00000) == 0xF9400000)
#define LDR_W(w)    (((w) & 0xFFC00000) == 0xB9400000)
#define STR_W(w)    (((w) & 0xFFC00000) == 0xB9000000)
#define LDRB(w)     (((w) & 0xFFC00000) == 0x39400000)
#define ADD_IMM(w)  (((w) & 0xFFC00000) == 0x91000000)
#define ADD_LSL2(w) (((w) & 0xFFE0FC00) == 0x8B000800)
#define MOVZ_W(w)   (((w) & 0xFFE00000) == 0x52800000)
#define UMADDL(w)   (((w) & 0xFFE08000) == 0x9BA00000)
#define BL(w)       (((w) & 0xFC000000) == 0x94000000)
#define RET         0xD65F03C0u

static int body_len(const uint32_t *c) {
    int n = 0;
    while (n < BODY_MAX && c[n] != RET) n++;
    return n;
}

static uintptr_t g_text;
static size_t g_text_sz;

static int in_text(uintptr_t p, size_t len) {
    // p + len overflows on a vtable's offset-to-top (-8).
    return p >= g_text && p - g_text < g_text_sz && len <= g_text_sz - (p - g_text) && !(p & 3);
}

static int vtable_len(uintptr_t vptr) {
    const uintptr_t *v = (const uintptr_t *)vptr;
    int n = 0;
    while (n < VTABLE_MAX && in_text(v[n], BODY_MAX * 4)) n++;
    return n;
}

// TriggerVibrationExtended(appid, pad, left, right, 0, 0)
static int trigger_shape(const uint32_t *c) {
    if (!LDR_X(c[0]) || rn(c[0]) != 0 || imm12(c[0]) != 0) return -1;
    unsigned v = rd(c[0]), t = rd(c[1]);
    if (!LDR_X(c[1]) || rn(c[1]) != v || c[2] != 0x52800005 || c[3] != 0x52800006
        || c[4] != (0xD61F0000u | t << 5))
        return -1;
    return (int)imm12(c[1]);
}

static int decode_extended(const uint32_t *c) {
    int len = body_len(c), have_cthread = 0;
    // CThread::IsAlive()
    for (int i = 0; i + 1 < len && i < 24; i++) {
        if (ADD_IMM(c[i]) && rn(c[i]) == 0 && rd(c[i]) == 0 && BL(c[i + 1])) {
            g_off.cthread = imm12(c[i]);
            have_cthread = 1;
            break;
        }
    }
    if (!have_cthread) return 0;
    for (int i = 0; i + 9 < len && i < 40; i++) {
        const uint32_t *w = c + i;
        // state[pad].active != 1
        if (!MOVZ_W(w[0]) || !UMADDL(w[1]) || rm(w[1]) != rd(w[0])) continue;
        unsigned b = rd(w[1]), f = rd(w[2]), cc = rd(w[5]), o = rd(w[7]);
        if (!LDRB(w[2]) || rn(w[2]) != b
            || (w[3] & 0xFFFFFC1F) != 0x7100041F || rn(w[3]) != f
            || (w[4] & 0xFF00001F) != 0x54000001)
            return 0;
        // owner ? owner->appid : 0
        if (!ADD_IMM(w[5]) || rn(w[5]) != b
            || !LDR_W(w[6]) || rn(w[6]) != cc
            || !LDR_X(w[7]) || rn(w[7]) != cc
            || (w[8] & 0xFF00001F) != (0xB4000000u | o)
            || !LDR_W(w[9]) || rn(w[9]) != o)
            return 0;
        g_off.stride = (w[0] >> 5) & 0xffff;
        g_off.base = imm12(w[5]);
        g_off.active = imm12(w[2]);
        g_off.owner = imm12(w[5]) + imm12(w[7]) * 8;
        g_off.appid = imm12(w[9]) * 4;
        return g_off.stride != 0;
    }
    return 0;
}

static int set_active_shape(const uint32_t *c, uint32_t *map) {
    int len = body_len(c);
    for (int i = 0; i + 1 < len && i < 48; i++) {
        // slot = slot_map[pad]
        if (!ADD_LSL2(c[i]) || !LDR_W(c[i + 1]) || rn(c[i + 1]) != rd(c[i])) continue;
        unsigned self = rn(c[i]), t = rd(c[i + 1]);
        for (int k = i + 2; k + 1 < len; k++) {
            // live[slot] = slot
            if (ADD_LSL2(c[k]) && rn(c[k]) == self && rm(c[k]) == t
                && STR_W(c[k + 1]) && rn(c[k + 1]) == rd(c[k]) && rd(c[k + 1]) == t) {
                *map = imm12(c[i + 1]) * 4;
                return 1;
            }
        }
    }
    return 0;
}

static uint64_t hook_set_active(uintptr_t xinput, uint32_t pad, uint32_t on) {
    uint64_t r = orig_set_active(xinput, pad, on);
    if (pad >= PADS || *(const uintptr_t *)xinput != g_xinput_vptr) return r;
    uint32_t slot = on ? *(const uint32_t *)(xinput + g_off.slot_map + 4 * pad) : PADS;
    for (int s = 0; s < PADS; s++)
        if (g_slot_vpad[s] == (int)pad) g_slot_vpad[s] = -1;
    if (slot < PADS) {
        g_slot_vpad[slot] = (int)pad;
        LOG("[rumble] virtual pad %u is GamePad-%u", pad, slot + 1);
    }
    return r;
}

static void hook_set_name(void *cthread, const char *name) {
    orig_set_name(cthread, name);
    if (!name || strcmp(name, THREAD_NAME) != 0) return;
    uintptr_t obj = (uintptr_t)cthread - g_off.cthread;
    if (*(const uintptr_t *)obj != g_thread_vptr) {
        LOG("[rumble] \"%s\" is not a CHIDIOThread, rumble stays off", name);
        return;
    }
    g_thread = obj;
    LOG("[rumble] Steam's controller thread is %p", (void *)obj);
}

static void hook_thread_dtor(void *cthread) {
    uintptr_t obj = (uintptr_t)cthread - g_off.cthread;
    if (atomic_compare_exchange_strong(&g_thread, &obj, 0)) LOG("[rumble] Steam's controller thread is gone");
    orig_thread_dtor(cthread);
}

static int device_num(np_hid_user_device_t dev, CFStringRef key) {
    CFTypeRef v = copy_property(dev, key);
    int n = -1;
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberIntType, &n);
    if (v) CFRelease(v);
    return n;
}

// Steam's GamePad-N is an Xbox 360 pad.
static int gamepad_slot(np_hid_user_device_t dev) {
    if (device_num(dev, CFSTR("VendorID")) != 0x045e || device_num(dev, CFSTR("ProductID")) != 0x028e) return -1;
    CFTypeRef product = copy_property(dev, CFSTR("Product"));
    char name[32] = "", *end;
    if (product && CFGetTypeID(product) == CFStringGetTypeID())
        CFStringGetCString(product, name, sizeof name, kCFStringEncodingUTF8);
    if (product) CFRelease(product);
    if (strncmp(name, "GamePad-", 8) != 0) return -1;
    long n = strtol(name + 8, &end, 10);
    return *end || n < 1 || n > PADS ? -1 : (int)n - 1;
}

static void once(_Atomic int *flag, const char *what, int slot) {
    if (!atomic_exchange(flag, 1)) LOG("[rumble] GamePad-%d rumble dropped: %s", slot + 1, what);
}

static void forward(int slot, uint8_t left, uint8_t right) {
    static _Atomic unsigned long sent;
    static _Atomic int no_thread, no_pad, no_ctrl, two_ctrl;
    uintptr_t thread = g_thread;
    if (!thread || *(const uintptr_t *)thread != g_thread_vptr) {
        once(&no_thread, "Steam's controller thread isn't running", slot);
        return;
    }
    int vpad = g_slot_vpad[slot];
    if (vpad < 0) {
        once(&no_pad, "Steam never made it live", slot);
        return;
    }
    int pad = -1;
    uintptr_t state = 0;
    for (int c = 0; c < PADS; c++) {
        uintptr_t s = thread + (uintptr_t)g_off.stride * (uintptr_t)c;
        if (*(const uint8_t *)(s + g_off.active) != 1 || *(const uint8_t *)(s + g_off.vpad) != vpad) continue;
        if (pad >= 0) { once(&two_ctrl, "two connected controllers claim its virtual pad", slot); return; }
        pad = c;
        state = s;
    }
    if (pad < 0) {
        once(&no_ctrl, "no connected controller drives its virtual pad", slot);
        return;
    }
    uintptr_t owner = *(const uintptr_t *)(state + g_off.owner);
    uint32_t appid = owner ? *(const uint32_t *)(owner + g_off.appid) : 0;

    g_vibrate(thread, appid, (uint64_t)pad, left * 257u, right * 257u);
    unsigned long n = ++sent;
    if (n <= 20 || n % 500 == 0)
        LOG("[rumble] GamePad-%d (virtual pad %d) -> controller %d app %u: %u/%u (#%lu)",
               slot + 1, vpad, pad, appid, left, right, n);
}

// Valve's handler is mov w0, #0; ret
static int is_stub(np_set_report_block_t block) {
    const uint32_t *code = *(const uint32_t *const *)((const uint8_t *)(void *)block + 16);
    Dl_info info;
    if (!code || !dladdr(code, &info) || !info.dli_fname) return 0;
    const char *base = strrchr(info.dli_fname, '/');
    if (strcmp(base ? base + 1 : info.dli_fname, "libsteaminput.dylib") != 0) return 0;
    return code[0] == 0x52800000 && code[1] == RET;
}

static void hook_register_set(np_hid_user_device_t dev, np_set_report_block_t block) {
    int slot = block ? gamepad_slot(dev) : -1;
    if (slot < 0) { orig_register_set(dev, block); return; }
    if (!is_stub(block)) {
        LOG("[rumble] GamePad-%d has a set-report handler of Steam's own, leaving it", slot + 1);
        orig_register_set(dev, block);
        return;
    }
    LOG("[rumble] GamePad-%d rumble reports are forwarded", slot + 1);
    np_set_report_block_t wrap = Block_copy(^int(uint32_t type, uint32_t id, const uint8_t *report, CFIndex len) {
        // Xbox 360 rumble report, 08 00 <left> <right>
        if (type == 1 && report && len >= 4 && len <= 8 && report[0] == 0x08 && report[1] == 0x00)
            forward(slot, report[2], report[3]);
        return block(type, id, report, len);
    });
    orig_register_set(dev, wrap);
}

static int vpad_scan(const uint32_t *c, size_t n, uintptr_t text, uintptr_t reserve) {
    int found = 0;
    uint32_t off = 0;
    for (size_t i = 128; i + 2 < n; i++) {
        // vpad = reserve()
        if (!BL(c[i])) continue;
        int64_t d = (int64_t)((int32_t)(c[i] << 6) >> 6) * 4;
        if ((uintptr_t)((intptr_t)(text + i * 4) + d) != reserve) continue;
        if ((c[i + 1] & 0xFFFFFFE0) != 0xAA0003E0) continue;
        unsigned r = rd(c[i + 1]);
        uint32_t st = c[i + 2];
        if ((st & 0xFFC00000) != 0x39000000 || rd(st) != r) continue;
        unsigned b = rn(st);
        int base = -1;
        // add xb, xs, #base
        for (size_t k = i; k-- > i - 128;) {
            if (c[k] == RET) break;
            if (ADD_IMM(c[k]) && rd(c[k]) == b) { base = (int)imm12(c[k]); break; }
        }
        if (base < 0 || (uint32_t)base != g_off.base) continue;
        uint32_t here = (uint32_t)base + imm12(st);
        if (found && here != off) { LOG("[rumble] the virtual pad byte is stored at two places"); return 0; }
        found = 1;
        off = here;
    }
    if (!found) { LOG("[rumble] where Steam keeps a controller's virtual pad wasn't found"); return 0; }
    if (off >= g_off.stride) return 0;
    g_off.vpad = off;
    return 1;
}

static int decode_vpad(const struct mach_header_64 *mh) {
    uintptr_t reserve = string_function(mh, RESERVE_STR);
    if (!reserve) { LOG("[rumble] Steam's XInput slot reservation wasn't found"); return 0; }
    return vpad_scan((const uint32_t *)g_text, g_text_sz / 4, g_text, reserve);
}

static int find_offsets(void) {
    const uintptr_t *tv = (const uintptr_t *)g_thread_vptr;
    int tn = vtable_len(g_thread_vptr), trig = -1, ext = -1;
    for (int i = 0; i < tn; i++) {
        int e = trigger_shape((const uint32_t *)tv[i]);
        if (e < 0) continue;
        if (trig >= 0) { LOG("[rumble] more than one TriggerVibration in CHIDIOThread"); return 0; }
        trig = i;
        ext = e;
    }
    if (trig < 0 || ext >= tn) { LOG("[rumble] no TriggerVibration in CHIDIOThread"); return 0; }
    if (!decode_extended((const uint32_t *)tv[ext])) {
        LOG("[rumble] TriggerVibrationExtended is not the shape this was written for");
        return 0;
    }
    g_vibrate = (np_vibrate_fn)tv[trig];

    const uintptr_t *xv = (const uintptr_t *)g_xinput_vptr;
    int xn = vtable_len(g_xinput_vptr), set_active = -1;
    for (int i = 0; i < xn; i++) {
        uint32_t map;
        if (!set_active_shape((const uint32_t *)xv[i], &map)) continue;
        if (set_active >= 0) { LOG("[rumble] more than one SetActive in CSteamControllerXInputOSX"); return 0; }
        set_active = i;
        g_off.slot_map = map;
    }
    if (set_active < 0) { LOG("[rumble] no SetActive in CSteamControllerXInputOSX"); return 0; }
    orig_set_active = (np_set_active_fn)xv[set_active];

    LOG("[rumble] TriggerVibration slot %d, SetActive slot %d, CThread at %u, controllers %u apart "
           "(active %u, owner %u, app %u), slot map %u",
           trig, set_active, g_off.cthread, g_off.stride, g_off.active, g_off.owner,
           g_off.appid, g_off.slot_map);
    return 1;
}


// ---- Silo: lookups NotProton's resolver did ----

static int find_segment(const struct mach_header_64 *mh, const char *seg, uintptr_t *base, size_t *size) {
    unsigned long sz = 0;
    uint8_t *p = getsegmentdata(mh, seg, &sz);
    if (!p || !sz) return -1;
    *base = (uintptr_t)p;
    *size = sz;
    return 0;
}

static const char *const data_segs[] = {"__DATA_CONST", "__DATA"};

// NotProton's vptr_from_typeinfo: a primary vtable has offset-to-top 0 below the typeinfo slot and code above it.
static uintptr_t vptr_from_typeinfo(const struct mach_header_64 *mh, uintptr_t ti) {
    uintptr_t found = 0;
    for (int s = 0; s < 2; s++) {
        uintptr_t base; size_t size;
        if (find_segment(mh, data_segs[s], &base, &size) != 0 || size < 3 * sizeof(uintptr_t)) continue;
        const uintptr_t *p = (const uintptr_t *)base;
        size_t n = size / sizeof(uintptr_t);
        for (size_t i = 1; i + 1 < n; i++) {
            if (p[i] != ti || p[i - 1] != 0) continue;
            uintptr_t fn = p[i + 1];
            if (fn < g_text || fn >= g_text + g_text_sz || (fn & 3)) continue;
            if (found) return 0;
            found = base + (i + 1) * sizeof(uintptr_t);
        }
    }
    return found;
}

// The vtable of the class whose RTTI name is `type`: name string in __TEXT -> typeinfo (name at +8) -> vtable.
static uintptr_t rtti_vptr(const struct mach_header_64 *mh, const char *type) {
    size_t len = strlen(type);
    uintptr_t names[8]; int count = 0;
    const char *region = (const char *)g_text;
    for (size_t off = 0; off + len < g_text_sz && count < 8; off++) {
        if (region[off] != type[0] || memcmp(region + off, type, len) != 0 || region[off + len]) continue;
        names[count++] = g_text + off;
        off += len;
    }
    uintptr_t found = 0;
    for (int s = 0; s < 2; s++) {
        uintptr_t base; size_t size;
        if (find_segment(mh, data_segs[s], &base, &size) != 0 || size < 2 * sizeof(uintptr_t)) continue;
        const uintptr_t *p = (const uintptr_t *)base;
        size_t n = size / sizeof(uintptr_t);
        for (size_t i = 1; i < n; i++) {
            uintptr_t v = p[i] & ~((uintptr_t)1 << 63);   // bit 63: Apple's non-unique RTTI flag
            int hit = 0;
            for (int k = 0; k < count; k++) hit |= v == names[k];
            if (!hit || !p[i - 1]) continue;
            uintptr_t vptr = vptr_from_typeinfo(mh, base + (i - 1) * sizeof(uintptr_t));
            if (!vptr) continue;
            if (found && found != vptr) { LOG("[rumble] %s reaches more than one vtable", type); return 0; }
            found = vptr;
        }
    }
    return found;
}

// adrp x, page ; add x, x, #off  -> the address it makes, or 0.
static uintptr_t adrp_add(const uint32_t *w, uintptr_t pc) {
    uint32_t a = w[0], b = w[1];
    if ((a & 0x9f000000) != 0x90000000 || (b & 0xffc00000) != 0x91000000 || (b & 31) != (a & 31) || ((b >> 5) & 31) != (a & 31))
        return 0;
    int64_t imm = (int64_t)((((a >> 5) & 0x7ffff) << 2) | ((a >> 29) & 3));
    imm = (imm << 43) >> 43;   // sign-extend 21 bits
    return (pc & ~(uintptr_t)0xfff) + (uintptr_t)(imm << 12) + ((b >> 10) & 0xfff);
}

// The function that makes the address of the unique C string `str` (NotProton's NP_MATCH_STRING anchor): its start,
// from LC_FUNCTION_STARTS.
static uintptr_t string_function(const struct mach_header_64 *mh, const char *str) {
    unsigned long csz = 0;
    const char *cs = (const char *)getsectiondata(mh, "__TEXT", "__cstring", &csz);
    if (!cs) return 0;
    size_t len = strlen(str);
    uintptr_t s = 0;
    for (unsigned long o = 0; o + len < csz; o++)
        if (cs[o] == str[0] && memcmp(cs + o, str, len + 1) == 0) { if (s) return 0; s = (uintptr_t)(cs + o); }
    if (!s) return 0;
    unsigned long tsz = 0;
    const uint32_t *t = (const uint32_t *)getsectiondata(mh, "__TEXT", "__text", &tsz);
    uintptr_t site = 0;
    for (size_t i = 0; t && i + 1 < tsz / 4; i++)
        if (adrp_add(t + i, (uintptr_t)(t + i)) == s) { if (site) return 0; site = (uintptr_t)(t + i); }
    if (!site) return 0;
    // LC_FUNCTION_STARTS: ULEB128 deltas from the __TEXT segment start, in __LINKEDIT.
    const struct load_command *lc = (const void *)(mh + 1);
    const struct linkedit_data_command *fs = NULL;
    uintptr_t linkedit = 0, text_vm = 0;
    for (uint32_t i = 0; i < mh->ncmds; i++, lc = (const void *)((const char *)lc + lc->cmdsize)) {
        if (lc->cmd == LC_FUNCTION_STARTS) fs = (const void *)lc;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *sg = (const void *)lc;
            if (!strcmp(sg->segname, "__TEXT")) text_vm = sg->vmaddr;
            if (!strcmp(sg->segname, "__LINKEDIT")) linkedit = sg->vmaddr - sg->fileoff;
        }
    }
    if (!fs || !linkedit) return 0;
    intptr_t slide = (intptr_t)mh - (intptr_t)text_vm;
    const uint8_t *p = (const uint8_t *)(linkedit + slide + fs->dataoff), *end = p + fs->datasize;
    uintptr_t addr = (uintptr_t)mh, best = 0;
    while (p < end) {
        uint64_t d = 0; int shift = 0;
        do { d |= (uint64_t)(*p & 0x7f) << shift; shift += 7; } while (*p++ & 0x80 && p < end);
        if (!d) break;
        addr += d;
        if (addr > site) break;
        best = addr;
    }
    return best;
}

// The protection of the page holding `addr` now (VM_PROT_READ if it can't be read back).
static vm_prot_t page_protection(vm_address_t addr) {
    vm_address_t region = addr;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    if (vm_region_64(mach_task_self(), &region, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count,
                     &object) != KERN_SUCCESS || region > addr)
        return VM_PROT_READ;
    return info.protection;
}

// Point a pointer slot in steamclient's data at `fn`, the page left as it was (read-only once dyld is done with
// __DATA_CONST; writable in __DATA, where Steam keeps writing its own data next to it).
static int write_slot(uintptr_t *slot, uintptr_t fn) {
    vm_address_t page = (vm_address_t)slot & ~(vm_address_t)(vm_page_size - 1);
    vm_prot_t was = page_protection(page);
    if (!(was & VM_PROT_WRITE)
        && vm_protect(mach_task_self(), page, vm_page_size, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS)
        return 0;
    *slot = fn;
    if (!(was & VM_PROT_WRITE)) vm_protect(mach_task_self(), page, vm_page_size, 0, was);
    return 1;
}

// Point steamclient's own import slots for `symbol` at `fn` (NotProton's np_rebind_import, the fishhook way: the
// indirect symbol table names each __got / __la_symbol_ptr slot). Returns how many slots it rewrote.
static int rebind_import(const struct mach_header_64 *mh, const char *symbol, uintptr_t fn) {
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct segment_command_64 *text = NULL, *linkedit = NULL;
    const uint8_t *cursor = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++, cursor += ((const struct load_command *)cursor)->cmdsize) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)lc;
        else if (lc->cmd == LC_DYSYMTAB) dysymtab = (const struct dysymtab_command *)lc;
        else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__TEXT") == 0) text = seg;
            else if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
        }
    }
    if (!symtab || !dysymtab || !text || !linkedit) return 0;
    uintptr_t slide = (uintptr_t)mh - text->vmaddr;
    uintptr_t base = slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *nl = (const struct nlist_64 *)(base + symtab->symoff);
    const char *strings = (const char *)(base + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab->indirectsymoff);
    int rebound = 0;
    cursor = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++, cursor += ((const struct load_command *)cursor)->cmdsize) {
        const struct load_command *lc = (const struct load_command *)cursor;
        if (lc->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
        const struct section_64 *sect = (const struct section_64 *)(seg + 1);
        for (uint32_t j = 0; j < seg->nsects; j++, sect++) {
            uint32_t type = sect->flags & SECTION_TYPE;
            if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) continue;
            uintptr_t *slots = (uintptr_t *)(slide + sect->addr);
            for (uint64_t k = 0; k < sect->size / sizeof(uintptr_t); k++) {
                uint64_t at = (uint64_t)sect->reserved1 + k;
                if (at >= dysymtab->nindirectsyms) break;
                uint32_t sym = indirect[at];
                if (sym & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS) || sym >= symtab->nsyms) continue;
                const char *name = strings + nl[sym].n_un.n_strx;
                // Mach-O names carry the leading underscore.
                if (name[0] != '_' || strcmp(name + 1, symbol) != 0) continue;
                if (write_slot(&slots[k], fn)) rebound++;
            }
        }
    }
    return rebound;
}

static void interposed_set_name(void *thread, const char *name);
static void interposed_thread_dtor(void *thread);

static void decode_steamclient(const struct mach_header_64 *mh) {
    if (find_segment(mh, "__TEXT", &g_text, &g_text_sz) != 0) return;
    g_thread_vptr = rtti_vptr(mh, THREAD_TYPE);
    g_xinput_vptr = rtti_vptr(mh, XINPUT_TYPE);
    if (!g_thread_vptr || !g_xinput_vptr) {
        LOG("[rumble] no %s vtable, rumble stays off", !g_thread_vptr ? THREAD_TYPE : XINPUT_TYPE);
        return;
    }
    if (!find_offsets() || !decode_vpad(mh)) { LOG("[rumble] rumble stays off"); return; }
    LOG("[rumble] a controller's virtual pad is the byte at %u", g_off.vpad);
    for (int s = 0; s < PADS; s++) g_slot_vpad[s] = -1;
    orig_set_name = (void (*)(void *, const char *))dlsym(RTLD_DEFAULT, SETNAME_SYM);
    orig_thread_dtor = (void (*)(void *))dlsym(RTLD_DEFAULT, DTOR_SYM);
    if (!copy_property || !orig_register_set || !orig_set_name || !orig_thread_dtor) {
        LOG("[rumble] IOKit or tier0 calls missing, rumble stays off");
        return;
    }
    // steamclient's own calls to them, as NotProton rebinds its imports.
    int names = rebind_import(mh, SETNAME_SYM, (uintptr_t)interposed_set_name);
    int dtors = rebind_import(mh, DTOR_SYM, (uintptr_t)interposed_thread_dtor);
    if (!names || !dtors) {
        LOG("[rumble] steamclient's CThread imports not found (%d, %d), rumble stays off", names, dtors);
        return;
    }
    // SetActive: its vtable slot, in place of NotProton's inline hook.
    const uintptr_t *xv = (const uintptr_t *)g_xinput_vptr;
    int idx = -1;
    for (int i = 0; i < vtable_len(g_xinput_vptr); i++) if (xv[i] == (uintptr_t)orig_set_active) idx = i;
    if (idx < 0 || !write_slot((uintptr_t *)&xv[idx], (uintptr_t)hook_set_active)) {
        LOG("[rumble] SetActive not hooked, rumble stays off");
        return;
    }
    g_ready = 1;
    LOG("[rumble] virtual pad rumble goes to CHIDIOThread::TriggerVibration");
}

static void on_image(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    Dl_info info;
    if (g_ready || !dladdr(mh, &info) || !info.dli_fname) return;
    const char *name = strrchr(info.dli_fname, '/');
    if (name && strcmp(name, "/steamclient.dylib") == 0) decode_steamclient((const struct mach_header_64 *)mh);
}

// ---- dyld interposing (this library is inserted at Steam's launch) ----

static void interposed_set_name(void *thread, const char *name) {
    static _Atomic int seen;
    if (!seen++) LOG("[rumble] steamclient's thread names reach the hook");
    if (g_ready) hook_set_name(thread, name); else orig_set_name(thread, name);
}
static void interposed_thread_dtor(void *thread) {
    if (g_ready) hook_thread_dtor(thread); else orig_thread_dtor(thread);
}
static void interposed_register_set(np_hid_user_device_t dev, np_set_report_block_t block) {
    if (g_ready) hook_register_set(dev, block); else orig_register_set(dev, block);
}

#define INTERPOSE(replacement, replacee) \
    __attribute__((used, visibility("hidden"))) const struct silo_interpose interpose_##replacement \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&replacement, (const void *)&replacee }
INTERPOSE(interposed_register_set, IOHIDUserDeviceRegisterSetReportBlock);

void silo_rumble_install(void) {
    const char *off = getenv("SILO_STEAM_RUMBLE");
    if (off && strcmp(off, "0") == 0) { LOG("[rumble] off (SILO_STEAM_RUMBLE=0)"); return; }
    _dyld_register_func_for_add_image(on_image);
}
#else
void silo_rumble_install(void) {}
#endif
