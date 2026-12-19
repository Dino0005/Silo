/* Silo: declarations the shim needs that the pinned llvm-mingw (LLVM_MINGW_VERSION, versions.env, shared with the
 * DXMT build) does not have yet. ID3D12DeviceFactory, the Agility SDK factory D3D12GetInterface hands out, as
 * Microsoft's DirectX-Headers d3d12.idl declares it (uuid 61f307d3-d34e-4e7c-8374-3ba4de23cccb). Only defined
 * when the toolchain's d3d12.h lacks it, so a newer toolchain's own declaration wins.
 * Included by d3d12.c right after <d3d12.h>. License: GPL-3.0-or-later, like Silo. */
#ifndef SILO_D3D12_COMPAT_H
#define SILO_D3D12_COMPAT_H

#ifndef __ID3D12DeviceFactory_INTERFACE_DEFINED__
#define __ID3D12DeviceFactory_INTERFACE_DEFINED__

typedef enum D3D12_DEVICE_FACTORY_FLAGS {
    D3D12_DEVICE_FACTORY_FLAG_NONE = 0,
    D3D12_DEVICE_FACTORY_FLAG_ALLOW_RETURNING_EXISTING_DEVICE = 0x1,
    D3D12_DEVICE_FACTORY_FLAG_ALLOW_RETURNING_INCOMPATIBLE_EXISTING_DEVICE = 0x2,
    D3D12_DEVICE_FACTORY_FLAG_DISALLOW_STORING_NEW_DEVICE_AS_SINGLETON = 0x4,
} D3D12_DEVICE_FACTORY_FLAGS;

DEFINE_GUID(IID_ID3D12DeviceFactory, 0x61f307d3, 0xd34e, 0x4e7c, 0x83, 0x74, 0x3b, 0xa4, 0xde, 0x23, 0xcc, 0xcb);

typedef struct ID3D12DeviceFactory ID3D12DeviceFactory;
typedef struct ID3D12DeviceFactoryVtbl {
    /* IUnknown */
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ID3D12DeviceFactory *This, REFIID riid, void **ppvObject);
    ULONG (STDMETHODCALLTYPE *AddRef)(ID3D12DeviceFactory *This);
    ULONG (STDMETHODCALLTYPE *Release)(ID3D12DeviceFactory *This);
    /* ID3D12DeviceFactory */
    HRESULT (STDMETHODCALLTYPE *InitializeFromGlobalState)(ID3D12DeviceFactory *This);
    HRESULT (STDMETHODCALLTYPE *ApplyToGlobalState)(ID3D12DeviceFactory *This);
    HRESULT (STDMETHODCALLTYPE *SetFlags)(ID3D12DeviceFactory *This, D3D12_DEVICE_FACTORY_FLAGS flags);
    D3D12_DEVICE_FACTORY_FLAGS (STDMETHODCALLTYPE *GetFlags)(ID3D12DeviceFactory *This);
    HRESULT (STDMETHODCALLTYPE *GetConfigurationInterface)(ID3D12DeviceFactory *This, REFCLSID clsid, REFIID iid, void **ppv);
    HRESULT (STDMETHODCALLTYPE *EnableExperimentalFeatures)(ID3D12DeviceFactory *This, UINT NumFeatures, const IID *pIIDs,
                                                            void *pConfigurationStructs, UINT *pConfigurationStructSizes);
    HRESULT (STDMETHODCALLTYPE *CreateDevice)(ID3D12DeviceFactory *This, IUnknown *adapter, D3D_FEATURE_LEVEL FeatureLevel,
                                              REFIID riid, void **ppvDevice);
} ID3D12DeviceFactoryVtbl;
struct ID3D12DeviceFactory { const ID3D12DeviceFactoryVtbl *lpVtbl; };

#endif /* __ID3D12DeviceFactory_INTERFACE_DEFINED__ */
#endif /* SILO_D3D12_COMPAT_H */
