#if defined(DXVK_WSI_SDL2)

#include "wsi_platform_sdl2.h"
#include "../../util/util_error.h"
#include "../../util/util_string.h"
#include "../../util/util_win32_compat.h"

#include <SDL_vulkan.h>

namespace dxvk::wsi {

  Sdl2WsiDriver::Sdl2WsiDriver() {
    libsdl = LoadLibraryA( // FIXME: Get soname as string from meson
#if defined(_WIN32)
        "SDL2.dll"
#elif defined(__APPLE__)
        // qemu-vmvga integration: QEMU already has the real SDL2 loaded for
        // -display sdl, so dlopen("libSDL2-2.0.0.dylib") would hand back that
        // instance rather than QEMU's WSI shim. Upstream dodges this on Linux
        // by synthesizing an ELF object in a sealed memfd; because we build
        // DXVK ourselves we can simply look for a distinct name instead, and
        // let QEMU ship an ordinary dylib under it. Falls back to real SDL2.
        "libvmsvga3d_wsi.dylib"
#else
        "libSDL2-2.0.so.0"
#endif
      );
#if defined(__APPLE__)
    // No shim present: fall back to the genuine SDL2 so a standalone
    // dxvk-native build still works outside QEMU.
    if (libsdl == nullptr)
      libsdl = LoadLibraryA("libSDL2-2.0.0.dylib");
#endif
    if (libsdl == nullptr)
      throw DxvkError("SDL2 WSI: Failed to load SDL2 DLL.");

    #define SDL_PROC(ret, name, params) \
      name = reinterpret_cast<pfn_##name>(GetProcAddress(libsdl, #name)); \
      if (name == nullptr) { \
        FreeLibrary(libsdl); \
        libsdl = nullptr; \
        throw DxvkError("SDL2 WSI: Failed to load " #name "."); \
      }
    #include "wsi_platform_sdl2_funcs.h"
  }

  Sdl2WsiDriver::~Sdl2WsiDriver() {
    FreeLibrary(libsdl);
  }

  std::vector<const char *> Sdl2WsiDriver::getInstanceExtensions() {
    SDL_Vulkan_LoadLibrary(nullptr);

    uint32_t extensionCount = 0;
    if (!SDL_Vulkan_GetInstanceExtensions(nullptr, &extensionCount, nullptr))
      throw DxvkError(str::format("SDL2 WSI: Failed to get instance extension count. ", SDL_GetError()));

    auto extensionNames = std::vector<const char *>(extensionCount);
    if (!SDL_Vulkan_GetInstanceExtensions(nullptr, &extensionCount, extensionNames.data()))
      throw DxvkError(str::format("SDL2 WSI: Failed to get instance extensions. ", SDL_GetError()));

    return extensionNames;
  }

  static bool createSdl2WsiDriver(WsiDriver **driver) {
    try {
      *driver = new Sdl2WsiDriver();
    } catch (const DxvkError& e) {
      return false;
    }
    return true;
  }

  WsiBootstrap Sdl2WSI = {
    "SDL2",
    createSdl2WsiDriver
  };

}

#endif
