// Silo: reserved (tiled) textures in a block-compressed format whose top level is a single block and that have
// more than one mip level are created as ordinary committed textures instead.
//
// Why: Metal mishandles placement-sparse textures of that shape. Once level 0 has been written, copies to and from
// the smaller levels are dropped or read back wrong, without an error. Forza Horizon 6 creates ~200 of them (BC, 4x4,
// three levels), the small tiled textures its building-wall shader reads its brightness from; the walls then come out
// black and glossy up close. Found by Inesh Dey for Highball's KosmicKrisp (highball-engine PR #35, "black buildings",
// highball#636), fixed there in the Vulkan driver the same way: an ordinary texture that still presents one page of
// mip tail and on which binding does nothing. D3DMetal sits on the same Metal sparse textures (its HUD counts "Tile
// Update"s), so the same shape gets the same treatment here, one layer up:
// - CreateReservedResource/1/2 for such a texture → CreateCommittedResource/1/3 in a default heap, same description
//   (64KB_UNDEFINED_SWIZZLE layout dropped, as a committed texture takes none).
// - GetResourceTiling on it: every level is in the packed mip tail, one tile per array slice — the answer a real
//   driver gives for a texture smaller than a tile, so the game maps exactly that.
// - UpdateTileMappings / CopyTileMappings / CopyTiles on it: nothing to do (the memory is always there). Unlike the
//   KosmicKrisp fix, unmapping does not zero the levels; the game re-uploads before it maps again.
// SILO_TSSHIM_SMALL_BC=0 turns it off.
#include "smallbc.h"

static int smallbc_on = 1;

// The textures handed out as committed ones. Pointers stay until the address comes back as a different reserved
// resource (hook_create_* takes it out then); a committed or placed resource at a reused address never sees tile calls.
typedef struct { ID3D12Resource *res; UINT mips, slices, bytes; } entry;
#define MAX_ENTRIES 8192
static entry entries[MAX_ENTRIES];
static int nentries;
static SRWLOCK lock = SRWLOCK_INIT;
static LONG substituted, skipped_maps, skipped_copies;

static int find_locked(ID3D12Resource *r)
{
    int i;
    for (i = 0; i < nentries; i++) if (entries[i].res == r) return i;
    return -1;
}
static int lookup(ID3D12Resource *r, entry *out)
{
    int i;
    if (!r) return 0;
    AcquireSRWLockShared(&lock);
    i = find_locked(r);
    if (i >= 0 && out) *out = entries[i];
    ReleaseSRWLockShared(&lock);
    return i >= 0;
}
static void forget(ID3D12Resource *r)
{
    int i;
    AcquireSRWLockExclusive(&lock);
    if ((i = find_locked(r)) >= 0) entries[i] = entries[--nentries];
    ReleaseSRWLockExclusive(&lock);
}
static int remember(ID3D12Resource *r, UINT mips, UINT slices, UINT bytes)
{
    int i, ok = 1;
    AcquireSRWLockExclusive(&lock);
    if ((i = find_locked(r)) < 0 && nentries < MAX_ENTRIES) i = nentries++;
    if (i >= 0) { entries[i].res = r; entries[i].mips = mips; entries[i].slices = slices; entries[i].bytes = bytes; }
    else ok = 0;
    ReleaseSRWLockExclusive(&lock);
    return ok;
}
static int is_full(void)
{
    int full;
    AcquireSRWLockShared(&lock); full = nentries >= MAX_ENTRIES; ReleaseSRWLockShared(&lock);
    return full;
}

// Bytes per 4x4 block of a block-compressed format, 0 for any other format.
static UINT block_bytes(DXGI_FORMAT f)
{
    switch (f) {
    case DXGI_FORMAT_BC1_TYPELESS: case DXGI_FORMAT_BC1_UNORM: case DXGI_FORMAT_BC1_UNORM_SRGB:
    case DXGI_FORMAT_BC4_TYPELESS: case DXGI_FORMAT_BC4_UNORM: case DXGI_FORMAT_BC4_SNORM:
        return 8;
    case DXGI_FORMAT_BC2_TYPELESS: case DXGI_FORMAT_BC2_UNORM: case DXGI_FORMAT_BC2_UNORM_SRGB:
    case DXGI_FORMAT_BC3_TYPELESS: case DXGI_FORMAT_BC3_UNORM: case DXGI_FORMAT_BC3_UNORM_SRGB:
    case DXGI_FORMAT_BC5_TYPELESS: case DXGI_FORMAT_BC5_UNORM: case DXGI_FORMAT_BC5_SNORM:
    case DXGI_FORMAT_BC6H_TYPELESS: case DXGI_FORMAT_BC6H_UF16: case DXGI_FORMAT_BC6H_SF16:
    case DXGI_FORMAT_BC7_TYPELESS: case DXGI_FORMAT_BC7_UNORM: case DXGI_FORMAT_BC7_UNORM_SRGB:
        return 16;
    default:
        return 0;
    }
}

// The level count a description asks for (0 = the full chain).
static UINT level_count(UINT64 w, UINT h, UINT mips)
{
    UINT64 m = w > h ? w : h; UINT n = 1;
    if (mips) return mips;
    while (m > 1) { m >>= 1; n++; }
    return n;
}

// The shape Metal gets wrong: a 2D BC texture whose top level is one block, with more than one level.
static int affected(const D3D12_RESOURCE_DESC *d, UINT *mips)
{
    if (!smallbc_on || !d || d->Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D) return 0;
    if (!block_bytes(d->Format) || d->Width > 4 || d->Height > 4 || d->SampleDesc.Count > 1) return 0;
    *mips = level_count(d->Width, d->Height, d->MipLevels);
    return *mips > 1 && !is_full();
}

static ID3D12Resource *as_resource(void *obj)
{
    ID3D12Resource *r = NULL; IUnknown *u = obj;
    if (!u || FAILED(u->lpVtbl->QueryInterface(u, &IID_ID3D12Resource, (void **)&r)) || !r) return NULL;
    r->lpVtbl->Release(r);   // the game's reference keeps it alive; only the address is kept
    return r;
}

// After the committed texture is created: keep it, or give it back as a failure if it can't be kept (a texture the
// tile hooks don't know would reach D3DMetal's UpdateTileMappings as a non-reserved resource).
static HRESULT adopted(HRESULT hr, const D3D12_RESOURCE_DESC *d, UINT mips, void **out)
{
    ID3D12Resource *r;
    if (FAILED(hr) || !out || !*out) {
        tsshim_log("small BC: committed texture for format=%u %llux%u mips=%u failed hr=0x%08lx", (unsigned)d->Format,
                   (unsigned long long)d->Width, (unsigned)d->Height, mips, (unsigned long)hr);
        return hr;
    }
    r = as_resource(*out);
    if (!r || !remember(r, mips, d->DepthOrArraySize ? d->DepthOrArraySize : 1, block_bytes(d->Format))) {
        ((IUnknown *)*out)->lpVtbl->Release((IUnknown *)*out); *out = NULL;
        return E_OUTOFMEMORY;
    }
    {
        LONG n = InterlockedIncrement(&substituted);
        tsshim_log("small BC #%ld: reserved format=%u %llux%u array=%u mips=%u made committed, res=%p", (long)n,
                   (unsigned)d->Format, (unsigned long long)d->Width, (unsigned)d->Height, (unsigned)d->DepthOrArraySize, mips, (void *)r);
    }
    return hr;
}
static void passed_through(HRESULT hr, void **out)
{
    ID3D12Resource *r;
    if (SUCCEEDED(hr) && out && *out && (r = as_resource(*out))) forget(r);
}

static const D3D12_HEAP_PROPERTIES default_heap = { D3D12_HEAP_TYPE_DEFAULT, D3D12_CPU_PAGE_PROPERTY_UNKNOWN, D3D12_MEMORY_POOL_UNKNOWN, 0, 0 };

static D3D12_RESOURCE_DESC committed_desc(const D3D12_RESOURCE_DESC *d)
{
    D3D12_RESOURCE_DESC c = *d;
    c.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    c.Alignment = 0;
    return c;
}

// ---- creation ---------------------------------------------------------------------------------

static HRESULT (STDMETHODCALLTYPE *real_CreateReservedResource)(ID3D12Device *, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateReservedResource(ID3D12Device *dev, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES s, const D3D12_CLEAR_VALUE *cv, REFIID riid, void **out)
{
    UINT mips; HRESULT hr;
    if (affected(d, &mips)) {
        D3D12_RESOURCE_DESC c = committed_desc(d);
        return adopted(dev->lpVtbl->CreateCommittedResource(dev, &default_heap, D3D12_HEAP_FLAG_NONE, &c, s, cv, riid, out), d, mips, out);
    }
    hr = real_CreateReservedResource(dev, d, s, cv, riid, out);
    passed_through(hr, out);
    return hr;
}

static HRESULT (STDMETHODCALLTYPE *real_CreateReservedResource1)(ID3D12Device4 *, const D3D12_RESOURCE_DESC *, D3D12_RESOURCE_STATES, const D3D12_CLEAR_VALUE *, ID3D12ProtectedResourceSession *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateReservedResource1(ID3D12Device4 *dev, const D3D12_RESOURCE_DESC *d, D3D12_RESOURCE_STATES s, const D3D12_CLEAR_VALUE *cv, ID3D12ProtectedResourceSession *ps, REFIID riid, void **out)
{
    UINT mips; HRESULT hr;
    if (affected(d, &mips)) {
        D3D12_RESOURCE_DESC c = committed_desc(d);
        return adopted(dev->lpVtbl->CreateCommittedResource1(dev, &default_heap, D3D12_HEAP_FLAG_NONE, &c, s, cv, ps, riid, out), d, mips, out);
    }
    hr = real_CreateReservedResource1(dev, d, s, cv, ps, riid, out);
    passed_through(hr, out);
    return hr;
}

static HRESULT (STDMETHODCALLTYPE *real_CreateReservedResource2)(ID3D12Device10 *, const D3D12_RESOURCE_DESC *, D3D12_BARRIER_LAYOUT, const D3D12_CLEAR_VALUE *, ID3D12ProtectedResourceSession *, UINT32, DXGI_FORMAT *, REFIID, void **);
static HRESULT STDMETHODCALLTYPE hook_CreateReservedResource2(ID3D12Device10 *dev, const D3D12_RESOURCE_DESC *d, D3D12_BARRIER_LAYOUT lay, const D3D12_CLEAR_VALUE *cv, ID3D12ProtectedResourceSession *ps, UINT32 nf, DXGI_FORMAT *f, REFIID riid, void **out)
{
    UINT mips; HRESULT hr;
    if (affected(d, &mips)) {
        D3D12_RESOURCE_DESC c = committed_desc(d);
        D3D12_RESOURCE_DESC1 c1;
        ZeroMemory(&c1, sizeof c1);
        c1.Dimension = c.Dimension; c1.Alignment = c.Alignment; c1.Width = c.Width; c1.Height = c.Height;
        c1.DepthOrArraySize = c.DepthOrArraySize; c1.MipLevels = c.MipLevels; c1.Format = c.Format;
        c1.SampleDesc = c.SampleDesc; c1.Layout = c.Layout; c1.Flags = c.Flags;
        return adopted(dev->lpVtbl->CreateCommittedResource3(dev, &default_heap, D3D12_HEAP_FLAG_NONE, &c1, lay, cv, ps, nf, f, riid, out), d, mips, out);
    }
    hr = real_CreateReservedResource2(dev, d, lay, cv, ps, nf, f, riid, out);
    passed_through(hr, out);
    return hr;
}

// ---- tiling --------------------------------------------------------------------------------------

static void (STDMETHODCALLTYPE *real_GetResourceTiling)(ID3D12Device *, ID3D12Resource *, UINT *, D3D12_PACKED_MIP_INFO *, D3D12_TILE_SHAPE *, UINT *, UINT, D3D12_SUBRESOURCE_TILING *);
static void STDMETHODCALLTYPE hook_GetResourceTiling(ID3D12Device *dev, ID3D12Resource *res, UINT *total, D3D12_PACKED_MIP_INFO *packed, D3D12_TILE_SHAPE *shape,
                                                     UINT *count, UINT first, D3D12_SUBRESOURCE_TILING *tilings)
{
    entry e; UINT subresources, i, n;
    if (!lookup(res, &e)) { real_GetResourceTiling(dev, res, total, packed, shape, count, first, tilings); return; }
    // Smaller than one 64 KB tile: every level is in the packed tail, one tile per array slice.
    if (total) *total = e.slices;
    if (packed) { packed->NumStandardMips = 0; packed->NumPackedMips = (UINT8)e.mips; packed->NumTilesForPackedMips = 1; packed->StartTileIndexInOverallResource = 0; }
    if (shape) {
        // The standard 64 KB shape of the format: 512x256 texels for 8-byte blocks, 256x256 for 16-byte ones.
        shape->WidthInTexels = e.bytes == 8 ? 512 : 256; shape->HeightInTexels = 256; shape->DepthInTexels = 1;
    }
    if (count) {
        subresources = e.mips * e.slices;
        n = first < subresources ? subresources - first : 0;
        if (n > *count) n = *count;
        for (i = 0; tilings && i < n; i++) {
            tilings[i].WidthInTiles = 0; tilings[i].HeightInTiles = 0; tilings[i].DepthInTiles = 0;
            tilings[i].StartTileIndexInOverallResource = D3D12_PACKED_TILE;
        }
        *count = n;
    }
}

static void (STDMETHODCALLTYPE *real_UpdateTileMappings)(ID3D12CommandQueue *, ID3D12Resource *, UINT, const D3D12_TILED_RESOURCE_COORDINATE *,
    const D3D12_TILE_REGION_SIZE *, ID3D12Heap *, UINT, const D3D12_TILE_RANGE_FLAGS *, const UINT *, const UINT *, D3D12_TILE_MAPPING_FLAGS);
static void STDMETHODCALLTYPE hook_UpdateTileMappings(ID3D12CommandQueue *q, ID3D12Resource *res, UINT nreg, const D3D12_TILED_RESOURCE_COORDINATE *coords,
    const D3D12_TILE_REGION_SIZE *sizes, ID3D12Heap *heap, UINT nranges, const D3D12_TILE_RANGE_FLAGS *flags, const UINT *offsets, const UINT *counts, D3D12_TILE_MAPPING_FLAGS f)
{
    if (lookup(res, NULL)) {
        LONG n = InterlockedIncrement(&skipped_maps);
        if (n == 1 || n == 10 || n == 100 || n % 1000 == 0) tsshim_log("small BC: %ld tile mappings skipped", (long)n);
        return;
    }
    real_UpdateTileMappings(q, res, nreg, coords, sizes, heap, nranges, flags, offsets, counts, f);
}

static void (STDMETHODCALLTYPE *real_CopyTileMappings)(ID3D12CommandQueue *, ID3D12Resource *, const D3D12_TILED_RESOURCE_COORDINATE *, ID3D12Resource *,
    const D3D12_TILED_RESOURCE_COORDINATE *, const D3D12_TILE_REGION_SIZE *, D3D12_TILE_MAPPING_FLAGS);
static void STDMETHODCALLTYPE hook_CopyTileMappings(ID3D12CommandQueue *q, ID3D12Resource *dst, const D3D12_TILED_RESOURCE_COORDINATE *dc, ID3D12Resource *src,
    const D3D12_TILED_RESOURCE_COORDINATE *sc, const D3D12_TILE_REGION_SIZE *size, D3D12_TILE_MAPPING_FLAGS f)
{
    if (lookup(dst, NULL) || lookup(src, NULL)) { InterlockedIncrement(&skipped_maps); return; }
    real_CopyTileMappings(q, dst, dc, src, sc, size, f);
}

static void (STDMETHODCALLTYPE *real_CopyTiles)(ID3D12GraphicsCommandList *, ID3D12Resource *, const D3D12_TILED_RESOURCE_COORDINATE *,
    const D3D12_TILE_REGION_SIZE *, ID3D12Resource *, UINT64, D3D12_TILE_COPY_FLAGS);
static void STDMETHODCALLTYPE hook_CopyTiles(ID3D12GraphicsCommandList *list, ID3D12Resource *tiled, const D3D12_TILED_RESOURCE_COORDINATE *c,
    const D3D12_TILE_REGION_SIZE *size, ID3D12Resource *buffer, UINT64 off, D3D12_TILE_COPY_FLAGS f)
{
    if (lookup(tiled, NULL)) {
        // A packed tail's tile layout is the driver's own; a game uploads it with CopyTextureRegion. Counted to see.
        LONG n = InterlockedIncrement(&skipped_copies);
        if (n == 1 || n == 10 || n == 100 || n % 1000 == 0) tsshim_log("small BC: %ld tile copies skipped", (long)n);
        return;
    }
    real_CopyTiles(list, tiled, c, size, buffer, off, f);
}

// ---- patching ----------------------------------------------------------------------------------

void patch_slot(void **slot, void *hook, void **saved);

void smallbc_init(void)
{
    char v[8];
    if (GetEnvironmentVariableA("SILO_TSSHIM_SMALL_BC", v, sizeof v) == 1 && v[0] == '0') smallbc_on = 0;
    tsshim_log("small BC reserved textures: %s", smallbc_on ? "made committed" : "left to D3DMetal (SILO_TSSHIM_SMALL_BC=0)");
}

void smallbc_patch_device(void *iface)
{
    ID3D12DeviceVtbl *vt = *(ID3D12DeviceVtbl **)iface; IUnknown *u = iface; void *p = NULL;
    if (!smallbc_on) return;
    patch_slot((void **)&vt->CreateReservedResource, (void *)hook_CreateReservedResource, (void **)&real_CreateReservedResource);
    patch_slot((void **)&vt->GetResourceTiling, (void *)hook_GetResourceTiling, (void **)&real_GetResourceTiling);
    if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12Device4, &p)) && p) {
        ID3D12Device4Vtbl *v4 = *(ID3D12Device4Vtbl **)p;
        patch_slot((void **)&v4->CreateReservedResource1, (void *)hook_CreateReservedResource1, (void **)&real_CreateReservedResource1);
        ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p); p = NULL;
    }
    if (SUCCEEDED(u->lpVtbl->QueryInterface(u, &IID_ID3D12Device10, &p)) && p) {
        ID3D12Device10Vtbl *v10 = *(ID3D12Device10Vtbl **)p;
        patch_slot((void **)&v10->CreateReservedResource2, (void *)hook_CreateReservedResource2, (void **)&real_CreateReservedResource2);
        ((IUnknown *)p)->lpVtbl->Release((IUnknown *)p);
    }
}

void smallbc_patch_queue(void *iface)
{
    ID3D12CommandQueueVtbl *vt = *(ID3D12CommandQueueVtbl **)iface;
    if (!smallbc_on) return;
    patch_slot((void **)&vt->UpdateTileMappings, (void *)hook_UpdateTileMappings, (void **)&real_UpdateTileMappings);
    patch_slot((void **)&vt->CopyTileMappings, (void *)hook_CopyTileMappings, (void **)&real_CopyTileMappings);
}

void smallbc_patch_list(void *iface)
{
    ID3D12GraphicsCommandListVtbl *vt = *(ID3D12GraphicsCommandListVtbl **)iface;
    if (!smallbc_on) return;
    patch_slot((void **)&vt->CopyTiles, (void *)hook_CopyTiles, (void **)&real_CopyTiles);
}
