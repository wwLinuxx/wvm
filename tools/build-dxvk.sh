#!/bin/zsh
# src/dxvk + src/wsishim -> .build/dxvk/out: DirectX 9/11 on Vulkan, with MoltenVK and the Vulkan loader from Homebrew
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}/dxvk; out=$build/out; H=$(brew --prefix)
export PATH=$H/bin:$PATH MACOSX_DEPLOYMENT_TARGET=26.0
mkdir -p "$out"
clang -O2 -dynamiclib -o "$out/libvmsvga3d_wsi.dylib" -install_name @rpath/libvmsvga3d_wsi.dylib "$root/src/wsishim/vmsvga3d_wsi_shim.c"
cp -f $H/opt/molten-vk/lib/libMoltenVK.dylib $H/opt/vulkan-loader/lib/libvulkan.1.dylib "$out/"
[[ -f $build/native/build.ninja ]] || meson setup "$build/native" "$root/src/dxvk" --buildtype release \
  -Dnative_sdl2=enabled -Dnative_glfw=disabled -Ddxbc-spirv:cpp_eh=default -Dc_args=-I$H/include -Dcpp_args=-I$H/include
nice ninja -C "$build/native" -j "${WVM_JOBS:-$(( $(sysctl -n hw.ncpu) - 4 ))}"
for l in d3d9/libdxvk_d3d9 d3d11/libdxvk_d3d11 dxgi/libdxvk_dxgi; do cp -f "$build/native/src/$l.0.dylib" "$out/"; done
for f in "$out"/*.dylib; do
  chmod 755 "$f"; install_name_tool -add_rpath @loader_path "$f" 2>/dev/null || true; codesign -f -s - "$f" 2>/dev/null
done
