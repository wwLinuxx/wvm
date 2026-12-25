#include <mutex>

#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>

namespace dxvk {

  // Metal has had a LOD bias in its samplers since macOS 26, but MoltenVK 1.4
  // ignores the one of Vulkan. It makes the Metal sampler inside vkCreateSampler,
  // on the same thread, so set the bias right there.
  static thread_local float t_metalLodBias = 0.0f;

  using MetalNewSampler = id (*)(id, SEL, id);
  static MetalNewSampler s_metalNewSampler = nullptr;

  static id metalNewSampler(id device, SEL sel, id descriptor) {
    if (t_metalLodBias)
      reinterpret_cast<void (*)(id, SEL, float)>(objc_msgSend)(descriptor, sel_registerName("setLodBias:"), t_metalLodBias);

    return s_metalNewSampler(device, sel, descriptor);
  }

  static void hookMetalSamplers() {
    static std::once_flag s_once;

    std::call_once(s_once, [] {
      auto createDevice = reinterpret_cast<id (*)()>(dlsym(RTLD_DEFAULT, "MTLCreateSystemDefaultDevice"));
      auto descriptorClass = objc_getClass("MTLSamplerDescriptor");
      id device = createDevice ? createDevice() : nullptr;

      if (!device || !descriptorClass)
        return;

      auto descriptor = reinterpret_cast<id (*)(id, SEL)>(objc_msgSend)(id(descriptorClass), sel_registerName("new"));
      auto method = class_getInstanceMethod(object_getClass(device), sel_registerName("newSamplerStateWithDescriptor:"));

      if (method && class_respondsToSelector(object_getClass(descriptor), sel_registerName("setLodBias:"))) {
        s_metalNewSampler = reinterpret_cast<MetalNewSampler>(method_getImplementation(method));
        method_setImplementation(method, reinterpret_cast<IMP>(&metalNewSampler));
      }

      reinterpret_cast<void (*)(id, SEL)>(objc_msgSend)(descriptor, sel_registerName("release"));
      reinterpret_cast<void (*)(id, SEL)>(objc_msgSend)(device, sel_registerName("release"));
    });
  }


  void setMetalLodBias(float bias) {
    if (bias)
      hookMetalSamplers();

    t_metalLodBias = bias;
  }

}
