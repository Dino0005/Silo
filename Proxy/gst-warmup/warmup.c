/*
 * Silo GStreamer registry warm-up.
 *
 * Wine's winegstreamer starts GStreamer only when a program asks it for a class (DllGetClassObject calls
 * init_gstreamer() before anything else); registering the DLL does not. GStreamer then scans every plugin to
 * write its registry (GST_REGISTRY), which takes seconds under Rosetta. With a freshly installed Wine that scan
 * happened in the middle of the first game video: FATAL FURY's intro stayed black behind its sound, then ran
 * late (2026-12-09). Silo runs this right after a Wine install so the registry is ready before any game.
 *
 * It loads winegstreamer.dll, asks it for the decodebin parser's class factory and exits. Exit code 0 when
 * GStreamer answered, 1 when winegstreamer isn't there, 2 when it refused the class.
 */
#define COBJMACROS
#include <windows.h>
#include <objbase.h>

__attribute__((used)) static const char marker[] = "Silo GStreamer registry warm-up";

/* winegstreamer_classes.idl: coclass decodebin_parser */
static const GUID CLSID_decodebin_parser =
    {0xf9d8d64e, 0xa144, 0x47dc, {0x8e, 0xe0, 0xf5, 0x34, 0x98, 0x37, 0x2c, 0x29}};

typedef HRESULT (WINAPI *get_class_object_fn)(REFCLSID, REFIID, void **);

int main(void)
{
    HMODULE module;
    get_class_object_fn get_class_object;
    IClassFactory *factory = NULL;
    HRESULT hr;

    if (!(module = LoadLibraryW(L"winegstreamer.dll")))
        return 1;
    if (!(get_class_object = (get_class_object_fn)(void *)GetProcAddress(module, "DllGetClassObject")))
        return 1;
    hr = get_class_object(&CLSID_decodebin_parser, &IID_IClassFactory, (void **)&factory);
    if (factory)
        IClassFactory_Release(factory);
    return SUCCEEDED(hr) ? 0 : 2;
}
