/* Silo's "depth fix" (Correzione profondità): a d3d11.dll proxy in front of D3DMetal's or DXMT's d3d11.
 *
 * God of War (2018, reverse-Z) draws its G-buffer with a read-only EQUAL depth test against a depth prepass;
 * on Metal a few pixels round differently between the two passes and fail it (white specks). GREATER_EQUAL
 * passes the same fragments plus those — but not for every draw: the pass also draws alpha-tested grass and
 * leaves, whose prepass wrote depth only inside their silhouette, and GREATER_EQUAL paints the whole card
 * (solid triangles near the camera). The pass writes a stencil reference per kind of object, so, as
 * MacGameFix's GoW fix measured (legacy/wiki/God-of-War.md, 2026-11-16; reimplemented here, not copied):
 * every read-only EQUAL state gets a GREATER_EQUAL twin, and OMSetDepthStencilState binds the twin only for
 * the references 0x01 (small objects, the axe) and 0x03 (characters). 0x05 holds both the grass and leaves and
 * the rocks, which then kept their specks (seen 2026-11-30): it gets the twin only while the bound rasterizer
 * state culls back or front faces — foliage cards are drawn two-sided (CullMode NONE), rocks are not — and then only
 * under the rocks' pixel shaders (SILO_DEPTH_FIX_CULLED_PS: others draw the far background in blocks). So
 * RSSetState is hooked too, and either call re-decides. Everything else is passed through untouched.
 *
 * Silo puts this file in the game bottle's system32 and launches with d3d11=n,b; the real d3d11 is loaded
 * from the copy Silo keeps beside it in the runtime (d3dm_d3d11.dll — the proxy can't load a second module
 * named d3d11.dll). Environment:
 *   SILO_REAL_D3D11       full DOS path of that copy (set by Silo; falls back to loading it by name)
 *   SILO_DEPTH_EQUAL_FIX  "0" disables the change (for an A/B comparison)
 *   SILO_DEPTH_FIX_REFS   stencil references that get the twin: "all", "none", or a list such as
 *                         "0x01,0x03" (the default)
 *   SILO_DEPTH_FIX_CULLED_REFS  references that get it only with face culling on: a list, "none", or the
 *                         default "0x05"
 *   SILO_DEPTH_FIX_PS     pixel shaders (bytecode hashes, hex) whose two-sided draws of a culled-only reference
 *                         get the twin anyway: "all", "none" or a list; the default is the brambles' shader — the
 *                         brambles that block chests share 0x05 and CullMode NONE with the foliage (2026-12-07),
 *                         not their shaders
 *   SILO_DEPTH_FIX_CULLED_PS pixel shaders whose culled draws of a culled-only reference get the twin: "all" or a
 *                         list; the default is the rocks' shaders (the far background's must not get it, 2027-01-01)
 *   SILO_DEPTH_FIX_XPS    pixel shaders that never get the twin, whatever the reference: a list (none by default)
 *   SILO_DEPTH_FIX_CONTROL DOS path of a file whose "refs=", "culled=", "ps=", "cps=" and "xps=" lines override the
 *                         settings above while the game runs (tests)
 *   SILO_DEPTH_FIX_LOG    DOS path of a log file (off when unset); also lists, every 2 s, the binds of EQUAL states
 *                         by reference, culling and pixel shader
 * Built by Scripts/build-depth-proxy.sh. Verified on God of War (GPTK) 2026-10-12; stencil filter 2026-11-30. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11_4.h>
#include <d3d11on12.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* How Silo recognises its own file in a bottle (GraphicsLinker.depthFixMarker). Keep in sync. */
__attribute__((used)) static const char silo_marker[] = "Silo depth-fix d3d11 proxy";

typedef HRESULT (WINAPI *PFN_CDSS)(ID3D11Device *, const D3D11_DEPTH_STENCIL_DESC *, ID3D11DepthStencilState **);
typedef HRESULT (WINAPI *PFN_CDC)(ID3D11Device *, UINT, ID3D11DeviceContext **);
typedef void (WINAPI *PFN_OMSDSS)(ID3D11DeviceContext *, ID3D11DepthStencilState *, UINT);
typedef void (WINAPI *PFN_RSSS)(ID3D11DeviceContext *, ID3D11RasterizerState *);
typedef HRESULT (WINAPI *PFN_CPS)(ID3D11Device *, const void *, SIZE_T, ID3D11ClassLinkage *, ID3D11PixelShader **);
typedef void (WINAPI *PFN_PSSS)(ID3D11DeviceContext *, ID3D11PixelShader *, ID3D11ClassInstance *const *, UINT);

/* A method's index in its COM vtable, from the SDK's own vtable struct rather than a counted number. */
#define SLOT(iface, method) ((int)(offsetof(iface##Vtbl, method) / sizeof(void *)))
_Static_assert(SLOT(ID3D11Device, CreateDepthStencilState) == 21, "ID3D11Device layout");
_Static_assert(SLOT(ID3D11Device, CreatePixelShader) == 15, "ID3D11Device layout");
_Static_assert(SLOT(ID3D11DeviceContext, OMSetDepthStencilState) == 36, "ID3D11DeviceContext layout");
_Static_assert(SLOT(ID3D11DeviceContext, RSSetState) == 43, "ID3D11DeviceContext layout");
_Static_assert(SLOT(ID3D11DeviceContext, PSSetShader) == 9, "ID3D11DeviceContext layout");

static HMODULE real;
static int fix_enabled = 1;
/* Bit r set: stencil reference r gets the twin. References above 255 are never written by the 8-bit
 * stencil, so only those can be listed; "all" sets every bit. */
static unsigned char twin_refs[32];
/* The same, for references that get the twin only while faces are culled. */
static unsigned char culled_refs[32];
static char log_path[MAX_PATH];
static CRITICAL_SECTION lock;

/* One hooked vtable slot: the vtable, and the function that was there. */
#define MAX_VTBLS 8
struct hook { void **vt; void *orig; };
static struct hook cdss_hooks[MAX_VTBLS], cdc_hooks[MAX_VTBLS], omsdss_hooks[MAX_VTBLS], rsss_hooks[MAX_VTBLS];
static struct hook cps_hooks[MAX_VTBLS], psss_hooks[MAX_VTBLS];
static volatile int ncdss, ncdc, nomsdss, nrsss, ncps, npsss;

/* Pixel shader -> a hash of its bytecode, the same on every run and on both backends. Open addressing, keyed by
 * the shader's address; CreatePixelShader writes (under the lock), PSSetShader reads without it. A freed shader's
 * address coming back is simply overwritten by the new shader's hash. */
#define PS_SLOTS 32768
static ID3D11PixelShader *volatile ps_key[PS_SLOTS];
static volatile UINT64 ps_hash[PS_SLOTS];

/* Two-sided draws of a culled-only reference (0x05: foliage AND, as found 2026-12-07, the brambles that block
 * chests) get the twin only when their pixel shader is listed: SILO_DEPTH_FIX_PS ("all", "none" — the default —
 * or hashes), or, for live A/B tests, the "ps=" line of the file SILO_DEPTH_FIX_CONTROL names (re-read when it
 * changes). Writers swap the whole list under the lock; a reader racing a swap at worst decides one bind
 * with the old list. */
#define MAX_PS_LIST 256
/* The brambles that block chests (found 2026-12-07 on DXMT by bisecting the 55 shaders drawn two-sided with 0x05
 * at a chest but not near foliage: this one alone clears their specks; foliage untouched). */
static const char default_ps_list[] = "437edf538539f467";
struct ps_list { const char *name; UINT64 hash[MAX_PS_LIST]; volatile LONG n, all; };
/* twin_ps: the list above. skip_ps: pixel shaders that never get the twin, whatever the reference
 * (SILO_DEPTH_FIX_XPS or the control file's "xps=" line; none by default). */
static struct ps_list twin_ps = { "two-sided pixel shaders with the twin" };
static struct ps_list skip_ps = { "pixel shaders never given the twin" };
/* The pixel shaders whose CULLED draws of a culled-only reference get the twin (SILO_DEPTH_FIX_CULLED_PS, or the
 * control file's "cps="): twinning every culled 0x05 draw cleared the rocks but drew the far background (sky, distant
 * mountains) in blocks — some zone-specific shaders draw it where the depth prepass left nothing, and GREATER_EQUAL
 * passes there (2027-01-01, D3DMetal on Intel and ARM64). Those shaders differ per zone, so the twin goes only to the
 * listed ones: the shaders seen drawing culled 0x05 at rocks with specks, in play and in the pause menu, none of the
 * background's. An unlisted shader keeps EQUAL (at worst a few specks). Verified 2027-01-01: rocks clean, sky and
 * distant mountains clean. */
static const char default_culled_ps_list[] =
    "0000000000000000 0229704115cdd867 03d140356221f2df 043787d84b53b919 05cbc3b9930b9666 "
    "06061e9efd648901 0772e7ea4ee5a574 0892dce07dc175c5 0a5b3553e7c7c22c 0b53fd0813cb958e "
    "0b976aa3d2fa1ff5 0e37ddcf61be0770 0e56c6e5c031055b 0f4bc8c41096ebf2 118851cff6206914 "
    "12b3d40e4a6c5c8d 15e6b0a556e9b098 184a4e764cff559b 18ee1700ae9aaee8 1c560ca8331a2056 "
    "1d6236f1e0867580 1f6debe753f44620 224e6df170487754 302feee3f439d571 32415fc63007109e "
    "38b45b1aefde854f 395546cc5baa58f7 3b8b6460cee4e40d 3c4472884fdad00c 3dc895ab5760661b "
    "3e031b4e2f16d626 3f2ad512cc8ac6a6 407322d803516333 413766d8a2344b9c 474a6f12028d61ec "
    "4756424f48287c57 4b8fe6674f0ddf69 4e7b9bddb7f6d432 51ad92ca3eb0c85f 563a6f0f9e4d6d87 "
    "564d42eff33f1b11 592bc2c737058644 59bd171cebd3d5ec 5cf2ec63f1412d9f 5d0010de094e2039 "
    "5df6b4c61616351a 5e1f691d2028022c 61bf5e93e79edf22 61e63dfa8efb0155 621944f9dd5c08fa "
    "621cc3c053322c30 64ef617642084074 664e47fa61003a4d 66d4f0cf83f74dfb 68ad6957494ac3ca "
    "6bf9b7c189a36fe2 6eaad10ad01b59e8 70c799481b35c867 748f9ff82758e6f1 75b9091579eb66c8 "
    "782f3f14ad9ca10d 7844095bc6763fd1 79e03a14d2a88fc1 823a032cfed64195 836df087cc19c052 "
    "8436305a17d22c1e 86eaee6d5fcafa0e 8c68b83e048e9121 8e329115abba7802 90d6f7ec3d3b7173 "
    "916a9bd02a30bf5e 9325471acb73b294 9625521df045a4f7 97e7642ede946810 9a0a08b97e1e3406 "
    "9a58a28a1aee9762 9c022a40c3710b02 9c0ce5f7e730daa7 a179fca4efd6b452 a1b36fd0be18d0ed "
    "a39f21cd6b2bcd36 a9aec584d5be4e9e abda625747eb4d5f ac73d09a07d86299 aff18a82422df63d "
    "b8b07a3ff3cce4f3 bce7aaada106d2e6 beca6fe1da0015fc c4379248d41408b0 c4f4c201bd86b458 "
    "c52151e1e2ad18e1 c7c670fe8782de4a c9f0e420eb5bdc22 cd439149a28fe593 cfa9e12419c1286c "
    "d106fe0c312b6ff9 d1945f0dddd5461c d1ba0a8959acf0a5 d68a75e5d45558b2 dd59f0fb6489bdff "
    "e7b2ce3e9781e68a eaaf8febcb294160 ebe0cb4d9f54a717 ec0af7a02ba0e360 ef2fa9c77af2ab53 "
    "efccd8d05430f095 f19bed134ae20a6d f23225de79e4b126 f441b02c7d08079e f5c1ed6dc3348fe2 "
    "fdadeac20e244a5c ffd14bf35d03244b ";
static struct ps_list culled_ps = { "culled pixel shaders with the twin" };
static char control_path[MAX_PATH];
static FILETIME control_time;
static volatile ULONGLONG control_checked;

/* Decisions taken for an EQUAL state with a twin since the last dump, by reference, culling and pixel shader
 * (log only). */
#define MAX_SEEN 1024
static volatile UINT64 seen_hash[MAX_SEEN];
static volatile UINT seen_ref[MAX_SEEN];
static volatile LONG seen_cull_none[MAX_SEEN];
static volatile LONG seen_count[MAX_SEEN], seen_twinned[MAX_SEEN];
static volatile LONG nseen;
static volatile ULONGLONG seen_dumped;

/* EQUAL state -> its GREATER_EQUAL twin. The game creates it about forty times (D3DMetal answers all of them
 * with one object), so a small table is enough. Each original is AddRef'd: freed, its address could come back
 * as a different state, which would then get this twin. */
#define MAX_TWINS 256
static ID3D11DepthStencilState *twin_from[MAX_TWINS], *twin_to[MAX_TWINS];
static volatile LONG ntwins;
static volatile LONG binds_total, binds_twinned;
/* Binds of a culled-only reference, by whether faces were culled then: the check that the guess holds. */
static volatile LONG binds_culled_on, binds_culled_off;

/* What each context was last asked to bind, so a change of rasterizer state can re-decide. A context is the
 * immediate one or a deferred one: a handful per game. Entries are written before the count covers them. */
#define MAX_CTXS 16
struct ctx_state {
    ID3D11DeviceContext *ctx;
    ID3D11DepthStencilState *equal;     /* the game's state, as it asked */
    ID3D11DepthStencilState *twin;      /* its twin, NULL when it has none */
    ID3D11DepthStencilState *bound;     /* what was actually bound for it (the twin or the state itself) */
    UINT ref;
    int cull_none;
    UINT64 ps;                          /* hash of the bound pixel shader, 0 for none */
};
static struct ctx_state ctxs[MAX_CTXS];
static volatile LONG nctxs;

static void plog(const char *fmt, ...) {
    if (!log_path[0]) return;
    FILE *f = fopen(log_path, "a");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fclose(f);
}

static void set_ref(unsigned char *bits, unsigned long r) { if (r < 256) bits[r >> 3] |= (unsigned char)(1u << (r & 7)); }
static int has_ref(const unsigned char *bits, UINT r) { return r < 256 && (bits[r >> 3] >> (r & 7)) & 1; }
static int ref_twinned(UINT r) { return has_ref(twin_refs, r); }

/* A reference list: "all", "none", or numbers such as "0x01,0x03". Built aside, then copied in under the lock; a
 * reader racing the copy at worst decides one bind with a mix of the two lists. */
static void set_ref_list(unsigned char *bits, const char *v, const char *what) {
    unsigned char next[32] = { 0 };
    while (*v == ' ' || *v == '\t') v++;
    if (!_strnicmp(v, "all", 3)) memset(next, 0xff, sizeof next);
    else if (_strnicmp(v, "none", 4)) {
        for (const char *p = v; *p && *p != '\r' && *p != '\n'; ) {
            char *end;
            unsigned long r = strtoul(p, &end, 0);
            if (end == p) { p++; continue; }
            set_ref(next, r);
            p = end;
        }
    }
    EnterCriticalSection(&lock);
    memcpy(bits, next, sizeof next);
    LeaveCriticalSection(&lock);
    plog("silo-depth-fix: %s:", what);
    for (unsigned r = 0; r < 256; r++) if (has_ref(bits, r)) plog(" 0x%02x", r);
    plog("\n");
}

/* The list in the variable `name`, or `fallback` (a list, ended by -1) when it is unset. */
static void read_ref_list(const char *name, unsigned char *bits, const int *fallback, const char *what) {
    char v[256];
    DWORD n = GetEnvironmentVariableA(name, v, sizeof v);
    if (n && n < sizeof v) { set_ref_list(bits, v, what); return; }
    for (; *fallback >= 0; fallback++) set_ref(bits, (unsigned long)*fallback);
}

static void read_refs(void) {
    static const int twin_default[] = { 0x01, 0x03, -1 }, culled_default[] = { 0x05, -1 };
    read_ref_list("SILO_DEPTH_FIX_REFS", twin_refs, twin_default, "references with the twin");
    read_ref_list("SILO_DEPTH_FIX_CULLED_REFS", culled_refs, culled_default, "references with the twin when culled");
}

/* A pixel-shader list: "all", "none", or 16-digit hex hashes separated by anything else. Swapped under the lock. */
static void set_ps_list(struct ps_list *l, const char *v) {
    UINT64 list[MAX_PS_LIST];
    LONG n = 0, all = 0;
    while (*v == ' ' || *v == '\t') v++;
    if (!_strnicmp(v, "all", 3)) all = 1;
    else if (_strnicmp(v, "none", 4)) {
        for (const char *p = v; *p && *p != '\r' && *p != '\n'; ) {
            char *end;
            UINT64 h = strtoull(p, &end, 16);
            if (end == p) { p++; continue; }
            if (n < MAX_PS_LIST) list[n++] = h;
            p = end;
        }
    }
    EnterCriticalSection(&lock);
    l->n = 0;
    MemoryBarrier();
    memcpy(l->hash, list, (size_t)n * sizeof *list);
    l->all = all;
    MemoryBarrier();
    l->n = n;
    LeaveCriticalSection(&lock);
    plog("silo-depth-fix: %s: %s (%ld listed)\n", l->name, all ? "all" : "list", n);
}

static int ps_listed(const struct ps_list *l, UINT64 ps) {
    if (l->all) return 1;
    LONG n = l->n;
    for (LONG i = 0; i < n; i++) if (l->hash[i] == ps) return 1;
    return 0;
}

/* The control file, re-read at most twice a second and only when it changed; each line it has replaces its
 * setting: "refs=", "culled=" (reference lists), "ps=", "xps=" (pixel-shader lists). For live A/B tests. */
static void check_control(void) {
    if (!control_path[0]) return;
    ULONGLONG now = GetTickCount64();
    if (now - control_checked < 500) return;
    control_checked = now;
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (!GetFileAttributesExA(control_path, GetFileExInfoStandard, &a) ||
        !CompareFileTime(&a.ftLastWriteTime, &control_time)) return;
    control_time = a.ftLastWriteTime;
    FILE *f = fopen(control_path, "r");
    if (!f) return;
    char line[8192];
    while (fgets(line, sizeof line, f)) {
        if (!_strnicmp(line, "ps=", 3)) set_ps_list(&twin_ps, line + 3);
        else if (!_strnicmp(line, "xps=", 4)) set_ps_list(&skip_ps, line + 4);
        else if (!_strnicmp(line, "cps=", 4)) set_ps_list(&culled_ps, line + 4);
        else if (!_strnicmp(line, "refs=", 5)) set_ref_list(twin_refs, line + 5, "references with the twin");
        else if (!_strnicmp(line, "culled=", 7))
            set_ref_list(culled_refs, line + 7, "references with the twin when culled");
    }
    fclose(f);
}

static UINT64 fnv1a(const unsigned char *p, SIZE_T n) {
    UINT64 h = 0xcbf29ce484222325ULL;
    for (SIZE_T i = 0; i < n; i++) h = (h ^ p[i]) * 0x100000001b3ULL;
    return h ? h : 1;
}

static SIZE_T ps_slot(ID3D11PixelShader *ps) { return ((ULONG_PTR)ps >> 4) * 2654435761u % PS_SLOTS; }

static void remember_ps(ID3D11PixelShader *ps, UINT64 h) {
    EnterCriticalSection(&lock);
    SIZE_T i = ps_slot(ps);
    for (SIZE_T k = 0; k < PS_SLOTS; k++, i = (i + 1) % PS_SLOTS) {
        if (ps_key[i] == ps || !ps_key[i]) {
            ps_hash[i] = h;
            MemoryBarrier();
            ps_key[i] = ps;
            break;
        }
    }
    LeaveCriticalSection(&lock);
}

static UINT64 hash_of_ps(ID3D11PixelShader *ps) {
    if (!ps) return 0;
    SIZE_T i = ps_slot(ps);
    for (SIZE_T k = 0; k < PS_SLOTS; k++, i = (i + 1) % PS_SLOTS) {
        ID3D11PixelShader *key = ps_key[i];
        if (key == ps) return ps_hash[i];
        if (!key) return 0;
    }
    return 0;
}

/* Counts a decision for an EQUAL state with a twin by reference, culling and pixel shader, and every two seconds
 * logs what was seen (binds, how many got the twin) — the lists to pick shaders from. */
static void note_seen(UINT ref, int cull_none, UINT64 ps, int twinned) {
    if (!log_path[0]) return;
    LONG n = nseen, i;
#define SEEN_IS(k) (seen_hash[k] == ps && seen_ref[k] == ref && seen_cull_none[k] == cull_none)
    for (i = 0; i < n; i++) if (SEEN_IS(i)) break;
    if (i == n) {
        EnterCriticalSection(&lock);
        for (i = 0; i < nseen; i++) if (SEEN_IS(i)) break;
        if (i == nseen && nseen < MAX_SEEN) {
            seen_hash[i] = ps; seen_ref[i] = ref; seen_cull_none[i] = cull_none;
            seen_count[i] = 0; seen_twinned[i] = 0;
            MemoryBarrier();
            nseen++;
        }
        LeaveCriticalSection(&lock);
        if (i >= MAX_SEEN) return;
    }
#undef SEEN_IS
    InterlockedIncrement(&seen_count[i]);
    if (twinned) InterlockedIncrement(&seen_twinned[i]);
    ULONGLONG now = GetTickCount64();
    if (now - seen_dumped < 2000) return;
    EnterCriticalSection(&lock);
    if (now - seen_dumped >= 2000) {
        seen_dumped = now;
        plog("silo-depth-fix: binds of an EQUAL state in the last 2 s, by reference, culling and pixel shader:\n");
        for (LONG k = 0; k < nseen; k++) {
            LONG c = InterlockedExchange(&seen_count[k], 0), t = InterlockedExchange(&seen_twinned[k], 0);
            if (c) plog("  ref 0x%02x %s ps %016llx  %ld binds, %ld with the twin\n", seen_ref[k],
                        seen_cull_none[k] ? "two-sided" : "culled   ", (unsigned long long)seen_hash[k], c, t);
        }
    }
    LeaveCriticalSection(&lock);
}

/* Lock-free: OMSetDepthStencilState runs thousands of times a second. An entry is complete before the count
 * that covers it is published, and the slot is redirected only after that. */
static void *find_orig(struct hook *hooks, volatile int *n, void **vt) {
    int count = *n;
    for (int i = 0; i < count; i++) if (hooks[i].vt == vt) return hooks[i].orig;
    return NULL;
}

/* Put `fn` in `slot` of `vt`, once per vtable. */
static void hook_slot(struct hook *hooks, volatile int *n, void **vt, int slot, void *fn, const char *what) {
    EnterCriticalSection(&lock);
    int known = 0;
    for (int i = 0; i < *n; i++) if (hooks[i].vt == vt) known = 1;
    if (!known && *n < MAX_VTBLS && vt[slot] != fn) {
        DWORD old;
        if (VirtualProtect(&vt[slot], sizeof(void *), PAGE_EXECUTE_READWRITE, &old)) {
            hooks[*n].vt = vt;
            hooks[*n].orig = vt[slot];
            MemoryBarrier();
            (*n)++;
            vt[slot] = fn;
            VirtualProtect(&vt[slot], sizeof(void *), old, &old);
            plog("silo-depth-fix: hooked %s in vtable %p\n", what, (void *)vt);
        }
    }
    LeaveCriticalSection(&lock);
}

/* Loaded on first use, never from DllMain (loader lock). */
static HMODULE get_real(void) {
    if (!real) {
        char v[8], path[MAX_PATH];
        if (GetEnvironmentVariableA("SILO_DEPTH_EQUAL_FIX", v, sizeof v) && v[0] == '0') fix_enabled = 0;
        read_refs();
        char list[4096];
        DWORD m = GetEnvironmentVariableA("SILO_DEPTH_FIX_PS", list, sizeof list);
        set_ps_list(&twin_ps, m && m < sizeof list ? list : default_ps_list);
        m = GetEnvironmentVariableA("SILO_DEPTH_FIX_XPS", list, sizeof list);
        set_ps_list(&skip_ps, m && m < sizeof list ? list : "none");
        m = GetEnvironmentVariableA("SILO_DEPTH_FIX_CULLED_PS", list, sizeof list);
        set_ps_list(&culled_ps, m && m < sizeof list ? list : default_culled_ps_list);
        m = GetEnvironmentVariableA("SILO_DEPTH_FIX_CONTROL", control_path, sizeof control_path);
        if (!m || m >= sizeof control_path) control_path[0] = 0;
        DWORD n = GetEnvironmentVariableA("SILO_REAL_D3D11", path, sizeof path);
        if (n && n < sizeof path) real = LoadLibraryA(path);
        if (!real) real = LoadLibraryA("d3dm_d3d11.dll");
        plog("silo-depth-fix: real d3d11 = %p (error %lu), fix %s\n", (void *)real, real ? 0 : GetLastError(),
             fix_enabled ? "on" : "off");
    }
    return real;
}

static ID3D11DepthStencilState *twin_of(ID3D11DepthStencilState *state) {
    LONG n = ntwins;   /* entries below n are complete (published after being written) */
    for (LONG i = 0; i < n; i++) if (twin_from[i] == state) return twin_to[i];
    return NULL;
}

/* The game can get a twin back from OMGetDepthStencilState and bind it again, with any reference. */
static ID3D11DepthStencilState *original_of(ID3D11DepthStencilState *twin) {
    LONG n = ntwins;
    for (LONG i = 0; i < n; i++) if (twin_to[i] == twin) return twin_from[i];
    return NULL;
}

/* The game's state is created as asked; a read-only EQUAL one also gets its GREATER_EQUAL twin. */
static HRESULT WINAPI hooked_cdss(ID3D11Device *This, const D3D11_DEPTH_STENCIL_DESC *desc, ID3D11DepthStencilState **out) {
    PFN_CDSS orig = (PFN_CDSS)find_orig(cdss_hooks, &ncdss, *(void ***)This);
    if (!orig) return E_FAIL; /* cannot happen: installed only on vtables recorded here */
    HRESULT hr = orig(This, desc, out);
    if (FAILED(hr) || !fix_enabled || !out || !*out || !desc || !desc->DepthEnable ||
        desc->DepthWriteMask != D3D11_DEPTH_WRITE_MASK_ZERO || desc->DepthFunc != D3D11_COMPARISON_EQUAL)
        return hr;
    EnterCriticalSection(&lock);
    if (!twin_of(*out) && ntwins < MAX_TWINS) {
        D3D11_DEPTH_STENCIL_DESC d = *desc;
        ID3D11DepthStencilState *twin = NULL;
        d.DepthFunc = D3D11_COMPARISON_GREATER_EQUAL;
        if (SUCCEEDED(orig(This, &d, &twin)) && twin) {
            ID3D11DepthStencilState_AddRef(*out);
            twin_from[ntwins] = *out;
            twin_to[ntwins] = twin;
            MemoryBarrier();
            ntwins++;
            plog("silo-depth-fix: EQUAL state %p -> twin %p (stencil %s)\n", (void *)*out, (void *)twin,
                 desc->StencilEnable ? "on" : "off");
        }
    }
    LeaveCriticalSection(&lock);
    return hr;
}

/* The context's entry, made on first use; NULL only if the table is full (then nothing is re-decided). */
static struct ctx_state *ctx_of(ID3D11DeviceContext *ctx) {
    LONG n = nctxs;
    for (LONG i = 0; i < n; i++) if (ctxs[i].ctx == ctx) return &ctxs[i];
    struct ctx_state *found = NULL;
    EnterCriticalSection(&lock);
    for (LONG i = 0; i < nctxs; i++) if (ctxs[i].ctx == ctx) found = &ctxs[i];
    if (!found && nctxs < MAX_CTXS) {
        found = &ctxs[nctxs];
        memset(found, 0, sizeof *found);
        found->ctx = ctx;
        MemoryBarrier();
        nctxs++;
    }
    LeaveCriticalSection(&lock);
    return found;
}

/* What to bind for an EQUAL state that has a twin: never the twin under an excluded pixel shader; otherwise the
 * twin for the chosen references; for the culled-only ones, the twin while faces are culled, and when drawn
 * two-sided only under a listed pixel shader; the game's own state otherwise. */
static ID3D11DepthStencilState *decide(ID3D11DepthStencilState *equal, ID3D11DepthStencilState *twin, UINT ref,
                                       int cull_none, UINT64 ps) {
    if (ps_listed(&skip_ps, ps)) return equal;
    if (ref_twinned(ref)) return twin;
    if (has_ref(culled_refs, ref)) {
        if (!cull_none) return ps_listed(&culled_ps, ps) ? twin : equal;
        return ps_listed(&twin_ps, ps) ? twin : equal;
    }
    return equal;
}

static ID3D11DepthStencilState *choose(ID3D11DepthStencilState *equal, ID3D11DepthStencilState *twin, UINT ref,
                                       int cull_none, UINT64 ps) {
    ID3D11DepthStencilState *chosen = decide(equal, twin, ref, cull_none, ps);
    note_seen(ref, cull_none, ps, chosen == twin);
    return chosen;
}

static void count_bind(ID3D11DepthStencilState *chosen, ID3D11DepthStencilState *twin, UINT ref, int cull_none) {
    LONG total = InterlockedIncrement(&binds_total);
    if (chosen == twin) InterlockedIncrement(&binds_twinned);
    if (has_ref(culled_refs, ref) && !ref_twinned(ref))
        InterlockedIncrement(cull_none ? &binds_culled_off : &binds_culled_on);
    /* Counted while the game runs: nothing is written once the process is exiting. */
    if (log_path[0] && total % 200000 == 0)
        plog("silo-depth-fix: %ld binds of an EQUAL state, %ld with its twin; culled-only refs: %ld culled, "
             "%ld two-sided\n", total, binds_twinned, binds_culled_on, binds_culled_off);
}

/* The rasterizer state or the pixel shader changed while an EQUAL state with a twin is bound: bind again if the
 * decision changes. */
static void redecide(ID3D11DeviceContext *This, struct ctx_state *st) {
    ID3D11DepthStencilState *twin = st->twin;
    if (!st->equal || !twin) return;
    PFN_OMSDSS om = (PFN_OMSDSS)find_orig(omsdss_hooks, &nomsdss, *(void ***)This);
    if (!om) return;
    ID3D11DepthStencilState *chosen = choose(st->equal, twin, st->ref, st->cull_none, st->ps);
    if (chosen == st->bound) return;
    count_bind(chosen, twin, st->ref, st->cull_none);
    st->bound = chosen;
    om(This, chosen, st->ref);
}

/* The twin is bound in place of its EQUAL state for the chosen stencil references only. */
static void WINAPI hooked_omsdss(ID3D11DeviceContext *This, ID3D11DepthStencilState *state, UINT ref) {
    PFN_OMSDSS orig = (PFN_OMSDSS)find_orig(omsdss_hooks, &nomsdss, *(void ***)This);
    if (!orig) return;
    check_control();
    struct ctx_state *st = ctx_of(This);
    ID3D11DepthStencilState *equal = state ? original_of(state) : NULL;
    if (equal) state = equal;       /* a twin got back from OMGetDepthStencilState */
    if (st) { st->equal = state; st->ref = ref; }
    ID3D11DepthStencilState *twin = state && ntwins ? twin_of(state) : NULL;
    if (st) st->twin = twin;
    if (twin) {
        int cull_none = st ? st->cull_none : 0;
        state = choose(state, twin, ref, cull_none, st ? st->ps : 0);
        count_bind(state, twin, ref, cull_none);
    }
    if (st) st->bound = state;
    orig(This, state, ref);
}

static void WINAPI hooked_rsss(ID3D11DeviceContext *This, ID3D11RasterizerState *rs) {
    PFN_RSSS orig = (PFN_RSSS)find_orig(rsss_hooks, &nrsss, *(void ***)This);
    if (!orig) return;
    orig(This, rs);
    int cull_none = 0;      /* no state: D3D11's default, which culls back faces */
    if (rs) {
        D3D11_RASTERIZER_DESC d;
        ID3D11RasterizerState_GetDesc(rs, &d);
        cull_none = d.CullMode == D3D11_CULL_NONE;
    }
    struct ctx_state *st = ctx_of(This);
    if (!st || st->cull_none == cull_none) return;
    st->cull_none = cull_none;
    redecide(This, st);
}

static void WINAPI hooked_psss(ID3D11DeviceContext *This, ID3D11PixelShader *ps, ID3D11ClassInstance *const *ci,
                               UINT n) {
    PFN_PSSS orig = (PFN_PSSS)find_orig(psss_hooks, &npsss, *(void ***)This);
    if (!orig) return;
    orig(This, ps, ci, n);
    struct ctx_state *st = ctx_of(This);
    UINT64 h = hash_of_ps(ps);
    if (!st || st->ps == h) return;
    st->ps = h;
    redecide(This, st);
}

/* Each pixel shader is remembered by a hash of its bytecode. */
static HRESULT WINAPI hooked_cps(ID3D11Device *This, const void *code, SIZE_T len, ID3D11ClassLinkage *link,
                                 ID3D11PixelShader **out) {
    PFN_CPS orig = (PFN_CPS)find_orig(cps_hooks, &ncps, *(void ***)This);
    if (!orig) return E_FAIL;
    HRESULT hr = orig(This, code, len, link, out);
    if (SUCCEEDED(hr) && out && *out && code && len) remember_ps(*out, fnv1a(code, len));
    return hr;
}

/* OMSetDepthStencilState and RSSetState of ID3D11DeviceContext and of every ID3D11DeviceContextN. */
static void hook_context(ID3D11DeviceContext *ctx) {
    static const IID *iids[] = { &IID_ID3D11DeviceContext, &IID_ID3D11DeviceContext1, &IID_ID3D11DeviceContext2,
                                 &IID_ID3D11DeviceContext3, &IID_ID3D11DeviceContext4 };
    if (!ctx) return;
    for (unsigned i = 0; i < sizeof iids / sizeof *iids; i++) {
        IUnknown *u = NULL;
        if (SUCCEEDED(ID3D11DeviceContext_QueryInterface(ctx, iids[i], (void **)&u)) && u) {
            hook_slot(omsdss_hooks, &nomsdss, *(void ***)u, SLOT(ID3D11DeviceContext, OMSetDepthStencilState),
                      (void *)hooked_omsdss, "OMSetDepthStencilState");
            hook_slot(rsss_hooks, &nrsss, *(void ***)u, SLOT(ID3D11DeviceContext, RSSetState),
                      (void *)hooked_rsss, "RSSetState");
            hook_slot(psss_hooks, &npsss, *(void ***)u, SLOT(ID3D11DeviceContext, PSSetShader),
                      (void *)hooked_psss, "PSSetShader");
            IUnknown_Release(u);
        }
    }
}

/* Deferred contexts bind states too (God of War creates none, measured by MacGameFix; cheap to cover). */
static HRESULT WINAPI hooked_cdc(ID3D11Device *This, UINT flags, ID3D11DeviceContext **out) {
    PFN_CDC orig = (PFN_CDC)find_orig(cdc_hooks, &ncdc, *(void ***)This);
    if (!orig) return E_FAIL;
    HRESULT hr = orig(This, flags, out);
    if (SUCCEEDED(hr) && out) hook_context(*out);
    return hr;
}

/* CreateDepthStencilState and CreateDeferredContext of ID3D11Device and every ID3D11DeviceN. */
static void hook_device(ID3D11Device *dev) {
    static const IID *iids[] = { &IID_ID3D11Device, &IID_ID3D11Device1, &IID_ID3D11Device2,
                                 &IID_ID3D11Device3, &IID_ID3D11Device4, &IID_ID3D11Device5 };
    if (!dev) return;
    for (unsigned i = 0; i < sizeof iids / sizeof *iids; i++) {
        IUnknown *u = NULL;
        if (SUCCEEDED(ID3D11Device_QueryInterface(dev, iids[i], (void **)&u)) && u) {
            void **vt = *(void ***)u;
            hook_slot(cdss_hooks, &ncdss, vt, SLOT(ID3D11Device, CreateDepthStencilState),
                      (void *)hooked_cdss, "CreateDepthStencilState");
            hook_slot(cdc_hooks, &ncdc, vt, SLOT(ID3D11Device, CreateDeferredContext),
                      (void *)hooked_cdc, "CreateDeferredContext");
            hook_slot(cps_hooks, &ncps, vt, SLOT(ID3D11Device, CreatePixelShader),
                      (void *)hooked_cps, "CreatePixelShader");
            IUnknown_Release(u);
        }
    }
    ID3D11DeviceContext *ctx = NULL;
    ID3D11Device_GetImmediateContext(dev, &ctx);
    if (ctx) { hook_context(ctx); ID3D11DeviceContext_Release(ctx); }
}

typedef HRESULT (WINAPI *PFN_CD)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT, const D3D_FEATURE_LEVEL *, UINT,
                                 UINT, ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
typedef HRESULT (WINAPI *PFN_CDSC)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT, const D3D_FEATURE_LEVEL *, UINT,
                                   UINT, const DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **, ID3D11Device **,
                                   D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
typedef HRESULT (WINAPI *PFN_11ON12)(IUnknown *, UINT, const D3D_FEATURE_LEVEL *, UINT, IUnknown *const *, UINT,
                                     UINT, ID3D11Device **, ID3D11DeviceContext **, D3D_FEATURE_LEVEL *);

HRESULT WINAPI D3D11CreateDevice(IDXGIAdapter *a, D3D_DRIVER_TYPE t, HMODULE s, UINT f, const D3D_FEATURE_LEVEL *fl,
                                 UINT n, UINT v, ID3D11Device **dev, D3D_FEATURE_LEVEL *ofl, ID3D11DeviceContext **ctx) {
    PFN_CD p = (PFN_CD)GetProcAddress(get_real(), "D3D11CreateDevice");
    if (!p) return E_FAIL;
    HRESULT hr = p(a, t, s, f, fl, n, v, dev, ofl, ctx);
    if (SUCCEEDED(hr) && dev) hook_device(*dev);
    return hr;
}

HRESULT WINAPI D3D11CreateDeviceAndSwapChain(IDXGIAdapter *a, D3D_DRIVER_TYPE t, HMODULE s, UINT f,
                                             const D3D_FEATURE_LEVEL *fl, UINT n, UINT v,
                                             const DXGI_SWAP_CHAIN_DESC *scd, IDXGISwapChain **sc,
                                             ID3D11Device **dev, D3D_FEATURE_LEVEL *ofl, ID3D11DeviceContext **ctx) {
    PFN_CDSC p = (PFN_CDSC)GetProcAddress(get_real(), "D3D11CreateDeviceAndSwapChain");
    if (!p) return E_FAIL;
    HRESULT hr = p(a, t, s, f, fl, n, v, scd, sc, dev, ofl, ctx);
    if (SUCCEEDED(hr) && dev) hook_device(*dev);
    return hr;
}

HRESULT WINAPI D3D11On12CreateDevice(IUnknown *d12, UINT f, const D3D_FEATURE_LEVEL *fl, UINT n,
                                     IUnknown *const *q, UINT nq, UINT node, ID3D11Device **dev,
                                     ID3D11DeviceContext **ctx, D3D_FEATURE_LEVEL *ofl) {
    PFN_11ON12 p = (PFN_11ON12)GetProcAddress(get_real(), "D3D11On12CreateDevice");
    if (!p) return E_FAIL;
    HRESULT hr = p(d12, f, fl, n, q, nq, node, dev, ctx, ofl);
    if (SUCCEEDED(hr) && dev) hook_device(*dev);
    return hr;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        InitializeCriticalSection(&lock);
        DWORD n = GetEnvironmentVariableA("SILO_DEPTH_FIX_LOG", log_path, sizeof log_path);
        if (!n || n >= sizeof log_path) log_path[0] = 0;
    }
    return TRUE;
}
