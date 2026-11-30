/* Silo's "depth fix" (Correzione profondità): a d3d11.dll proxy in front of D3DMetal's or DXMT's d3d11.
 *
 * God of War (2018, reverse-Z) draws its G-buffer with a read-only EQUAL depth test against a depth prepass;
 * on Metal a few pixels round differently between the two passes and fail it (white specks). GREATER_EQUAL
 * passes the same fragments plus those — but not for every draw: the pass also draws alpha-tested grass and
 * leaves, whose prepass wrote depth only inside their silhouette, and GREATER_EQUAL paints the whole card
 * (solid triangles near the camera). The pass writes a stencil reference per kind of object, so, as
 * MacGameFix's GoW fix measured (legacy/wiki/God-of-War.md, 2026-11-16; reimplemented here, not copied):
 * every read-only EQUAL state gets a GREATER_EQUAL twin, and OMSetDepthStencilState binds the twin only for
 * the references 0x01 (small objects, the axe) and 0x03 (characters); 0x05 (grass, leaves) stays EQUAL.
 * Everything else is passed through untouched.
 *
 * Silo puts this file in the game bottle's system32 and launches with d3d11=n,b; the real d3d11 is loaded
 * from the copy Silo keeps beside it in the runtime (d3dm_d3d11.dll — the proxy can't load a second module
 * named d3d11.dll). Environment:
 *   SILO_REAL_D3D11       full DOS path of that copy (set by Silo; falls back to loading it by name)
 *   SILO_DEPTH_EQUAL_FIX  "0" disables the change (for an A/B comparison)
 *   SILO_DEPTH_FIX_REFS   stencil references that get the twin: "all", "none", or a list such as
 *                         "0x01,0x03" (the default)
 *   SILO_DEPTH_FIX_LOG    DOS path of a log file (off when unset)
 * Built by Scripts/build-depth-proxy.sh. Verified on God of War (GPTK) 2026-10-12; stencil filter 2026-11-30. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11_4.h>
#include <d3d11on12.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* How Silo recognises its own file in a bottle (GraphicsLinker.depthFixMarker). Keep in sync. */
__attribute__((used)) static const char silo_marker[] = "Silo depth-fix d3d11 proxy";

typedef HRESULT (WINAPI *PFN_CDSS)(ID3D11Device *, const D3D11_DEPTH_STENCIL_DESC *, ID3D11DepthStencilState **);
typedef HRESULT (WINAPI *PFN_CDC)(ID3D11Device *, UINT, ID3D11DeviceContext **);
typedef void (WINAPI *PFN_OMSDSS)(ID3D11DeviceContext *, ID3D11DepthStencilState *, UINT);

static HMODULE real;
static int fix_enabled = 1;
/* Bit r set: stencil reference r gets the twin. References above 255 are never written by the 8-bit
 * stencil, so only those can be listed; "all" sets every bit. */
static unsigned char twin_refs[32];
static char log_path[MAX_PATH];
static CRITICAL_SECTION lock;

/* One hooked vtable slot: the vtable, and the function that was there. */
#define MAX_VTBLS 8
struct hook { void **vt; void *orig; };
static struct hook cdss_hooks[MAX_VTBLS], cdc_hooks[MAX_VTBLS], omsdss_hooks[MAX_VTBLS];
static volatile int ncdss, ncdc, nomsdss;

/* EQUAL state -> its GREATER_EQUAL twin. The game creates it about forty times (D3DMetal answers all of them
 * with one object), so a small table is enough. Each original is AddRef'd: freed, its address could come back
 * as a different state, which would then get this twin. */
#define MAX_TWINS 256
static ID3D11DepthStencilState *twin_from[MAX_TWINS], *twin_to[MAX_TWINS];
static volatile LONG ntwins;
static volatile LONG binds_total, binds_twinned;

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

static void set_ref(unsigned long r) { if (r < 256) twin_refs[r >> 3] |= (unsigned char)(1u << (r & 7)); }
static int ref_twinned(UINT r) { return r < 256 && (twin_refs[r >> 3] >> (r & 7)) & 1; }

/* SILO_DEPTH_FIX_REFS, or the default 0x01,0x03. */
static void read_refs(void) {
    char v[256];
    DWORD n = GetEnvironmentVariableA("SILO_DEPTH_FIX_REFS", v, sizeof v);
    if (!n || n >= sizeof v) { set_ref(0x01); set_ref(0x03); return; }
    if (!lstrcmpiA(v, "all")) { memset(twin_refs, 0xff, sizeof twin_refs); return; }
    if (!lstrcmpiA(v, "none")) return;
    for (char *p = v; *p; ) {
        char *end;
        unsigned long r = strtoul(p, &end, 0);
        if (end == p) { p++; continue; }
        set_ref(r);
        p = end;
    }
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

/* The twin is bound in place of its EQUAL state for the chosen stencil references only. */
static void WINAPI hooked_omsdss(ID3D11DeviceContext *This, ID3D11DepthStencilState *state, UINT ref) {
    PFN_OMSDSS orig = (PFN_OMSDSS)find_orig(omsdss_hooks, &nomsdss, *(void ***)This);
    if (!orig) return;
    if (state && ntwins) {
        ID3D11DepthStencilState *equal = original_of(state);
        if (equal) state = equal;
        ID3D11DepthStencilState *twin = twin_of(state);
        if (twin) {
            LONG total = InterlockedIncrement(&binds_total);
            if (ref_twinned(ref)) { InterlockedIncrement(&binds_twinned); state = twin; }
            /* Counted while the game runs: nothing is written once the process is exiting. */
            if (log_path[0] && total % 200000 == 0)
                plog("silo-depth-fix: %ld binds of an EQUAL state, %ld with its twin\n", total, binds_twinned);
        }
    }
    orig(This, state, ref);
}

/* OMSetDepthStencilState is slot 36 of ID3D11DeviceContext (and of every ID3D11DeviceContextN). */
static void hook_context(ID3D11DeviceContext *ctx) {
    static const IID *iids[] = { &IID_ID3D11DeviceContext, &IID_ID3D11DeviceContext1, &IID_ID3D11DeviceContext2,
                                 &IID_ID3D11DeviceContext3, &IID_ID3D11DeviceContext4 };
    if (!ctx) return;
    for (unsigned i = 0; i < sizeof iids / sizeof *iids; i++) {
        IUnknown *u = NULL;
        if (SUCCEEDED(ID3D11DeviceContext_QueryInterface(ctx, iids[i], (void **)&u)) && u) {
            hook_slot(omsdss_hooks, &nomsdss, *(void ***)u, 36, (void *)hooked_omsdss, "OMSetDepthStencilState");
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

/* Slots 21 (CreateDepthStencilState) and 27 (CreateDeferredContext) of ID3D11Device and every ID3D11DeviceN. */
static void hook_device(ID3D11Device *dev) {
    static const IID *iids[] = { &IID_ID3D11Device, &IID_ID3D11Device1, &IID_ID3D11Device2,
                                 &IID_ID3D11Device3, &IID_ID3D11Device4, &IID_ID3D11Device5 };
    if (!dev) return;
    for (unsigned i = 0; i < sizeof iids / sizeof *iids; i++) {
        IUnknown *u = NULL;
        if (SUCCEEDED(ID3D11Device_QueryInterface(dev, iids[i], (void **)&u)) && u) {
            void **vt = *(void ***)u;
            hook_slot(cdss_hooks, &ncdss, vt, 21, (void *)hooked_cdss, "CreateDepthStencilState");
            hook_slot(cdc_hooks, &ncdc, vt, 27, (void *)hooked_cdc, "CreateDeferredContext");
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
