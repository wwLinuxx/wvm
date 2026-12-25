#pragma once

#include <stdexcept>
#include <string>

namespace dxbc_spv::util {

/** Reports a failed assertion. Shaders come from programs that may do
 *  anything, so the caller has to be able to go on without the shader. */
[[noreturn]] inline void assertionFailed(const char* what, const char* file, int line) {
  throw std::logic_error(std::string(file) + ":" + std::to_string(line) + ": " + what);
}

}

#define dxbc_spv_assert(cond) do { if (__builtin_expect(!(cond), 0)) \
  ::dxbc_spv::util::assertionFailed(#cond, __FILE_NAME__, __LINE__); } while (0)
#define dxbc_spv_unreachable(cond) \
  ::dxbc_spv::util::assertionFailed("unreachable", __FILE_NAME__, __LINE__)
