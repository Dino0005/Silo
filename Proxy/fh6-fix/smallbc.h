// Silo: tiny block-compressed reserved textures become ordinary ones (smallbc.c).
#ifndef TSSHIM_SMALLBC_H
#define TSSHIM_SMALLBC_H
#include <windows.h>
#include <d3d12.h>

void smallbc_init(void);
void smallbc_patch_device(void *iface);
void smallbc_patch_queue(void *iface);
void smallbc_patch_list(void *iface);

// from d3d12.c: one line in the shim's log (HB_TSSHIM_DEBUG)
void tsshim_log(const char *fmt, ...);
#endif
