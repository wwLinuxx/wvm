// What features.cpp needs from Windows, for a run on the Mac against the DXVK of WVM: tools/test-dxvk.sh.
#pragma once
#include <d3d11_1.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <unistd.h>
#include "vmsvga3d_wsi_shim.h"
struct Blob { std::string code; void *GetBufferPointer() { return &code[0]; } size_t GetBufferSize() { return code.size(); } };
#define ID3DBlob Blob
#define ExitProcess _exit
#define Sleep(ms) usleep((ms) * 1000)
#define CoInitializeEx(a, b) (void)0
static int wsi_extensions(void *, unsigned *n, const char **p) { if (p) { p[0] = "VK_KHR_surface"; p[1] = "VK_EXT_metal_surface"; } *n = 2; return 1; }
typedef VMSVGA3DDxvkSdlDisplayMode Mode;
// DXVK wants a window system even when it draws only into textures; QEMU has a stand-in as well (vmware_vga_dxvk_wsi.c).
static HRESULT native_create(IDXGIAdapter *a, D3D_DRIVER_TYPE t, HMODULE m, UINT flags, const D3D_FEATURE_LEVEL *l, UINT n, UINT sdk, ID3D11Device **d, D3D_FEATURE_LEVEL *got, ID3D11DeviceContext **c) {
  static decltype(&D3D11CreateDevice) create; if (!create) { VMSVGA3DWsiTable w = {}; w.size = sizeof w; w.get_error = []() -> const char * { return ""; }; w.get_num_video_displays = [] { return 1; };
    w.vulkan_load_library = [](const char *) { return 0; }; w.vulkan_get_instance_extensions = wsi_extensions; w.get_closest_display_mode = [](int, const Mode *x, Mode *y) { *y = *x; return y; };
    w.get_current_display_mode = w.get_desktop_display_mode = [](int, Mode *x) { *x = { 0, 1920, 1080, 60, 0 }; return 0; }; w.get_display_mode = [](int, int, Mode *x) { *x = { 0, 1920, 1080, 60, 0 }; return 0; };
    w.get_display_bounds = [](int, VMSVGA3DDxvkSdlRect *r) { *r = { 0, 0, 1920, 1080 }; return 0; };
    void *s = dlopen("libvmsvga3d_wsi.dylib", RTLD_NOW | RTLD_GLOBAL), *x = dlopen("libdxvk_d3d11.0.dylib", RTLD_NOW); if (!s || !x) { fprintf(stderr, "%s\n", dlerror()); return E_FAIL; }
    ((int (*)(const VMSVGA3DWsiTable *))dlsym(s, "vmsvga3d_wsi_register"))(&w); create = (decltype(create))dlsym(x, "D3D11CreateDevice"); }
  return create(a, t, m, flags, l, n, sdk, d, got, c); }
#define D3D11CreateDevice native_create
