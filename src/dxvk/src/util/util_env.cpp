#include <array>
#include <cstdlib>
#include <filesystem>
#include <numeric>

#ifdef __linux__
#include <unistd.h>
#include <limits.h>
#elif defined(__FreeBSD__)
#include <sys/sysctl.h>
#include <unistd.h>
#include <limits.h>
#endif

#include "util_env.h"

#if defined(__APPLE__)
#include <mach-o/dyld.h>
#include <limits.h>
#include <stdlib.h>
#endif

#include "./com/com_include.h"

namespace dxvk::env {

  std::string getEnvVar(const char* name) {
#ifdef _WIN32
    std::vector<WCHAR> result;
    result.resize(MAX_PATH + 1);

    DWORD len = ::GetEnvironmentVariableW(str::tows(name).c_str(), result.data(), MAX_PATH);
    if (!len || len >= MAX_PATH)
      return "";
    result.resize(len + 1);

    return str::fromws(result.data());
#else
    const char* result = std::getenv(name);
    return result ? result : "";
#endif
  }


  bool isWineVulkan() {
#ifdef _WIN32
    return bool(::GetModuleHandleA("winevulkan.dll"));
#else
    return false;
#endif
  }


  size_t matchFileExtension(const std::string& name, const char* ext) {
    auto pos = name.find_last_of('.');

    if (pos == std::string::npos)
      return pos;

    bool matches = std::accumulate(name.begin() + pos + 1, name.end(), true,
      [&ext] (bool current, char a) {
        if (a >= 'A' && a <= 'Z')
          a += 'a' - 'A';
        return current && *ext && a == *(ext++);
      });

    return matches ? pos : std::string::npos;
  }


  std::string getExeName() {
    std::string fullPath = getExePath();
    auto n = fullPath.find_last_of(env::PlatformDirSlash);
    
    return (n != std::string::npos)
      ? fullPath.substr(n + 1)
      : fullPath;
  }


  std::string getExeBaseName() {
    auto exeName = getExeName();
#ifdef _WIN32
    auto extp = matchFileExtension(exeName, "exe");

    if (extp != std::string::npos)
      exeName.erase(extp);
#endif

    return exeName;
  }


  std::string getExePath() {
#if defined(_WIN32)
    std::vector<WCHAR> exePath;
    exePath.resize(MAX_PATH + 1);

    DWORD len = ::GetModuleFileNameW(NULL, exePath.data(), MAX_PATH);
    if (!len || len == MAX_PATH)
      return "";
    exePath.resize(len + 1);

    return str::fromws(exePath.data());
#elif defined(__linux__)
    std::array<char, PATH_MAX> exePath = {};

    size_t count = readlink("/proc/self/exe", exePath.data(), exePath.size());

    return std::string(exePath.begin(), exePath.begin() + count);
#elif defined(__FreeBSD__)
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, getpid()};
    char exePath[PATH_MAX] = {};
    size_t size = PATH_MAX;

    if (sysctl(mib, 4, exePath, &size, NULL, 0) != 0) {
        // throw error here?
        return "";
    }

    return std::string(exePath);
#elif defined(__APPLE__)
    // macOS has no /proc. _NSGetExecutablePath() may return a path containing
    // symlinks or '..', so resolve it; fall back to the raw path if realpath
    // fails. Without this branch the function falls off the end without
    // returning, which is UB - clang emits a trap and DXVK dies with SIGTRAP
    // the first time anything calls getExeName().
    uint32_t bufSize = 0;
    _NSGetExecutablePath(nullptr, &bufSize);

    std::vector<char> exePath(bufSize + 1, '\0');

    if (_NSGetExecutablePath(exePath.data(), &bufSize) != 0)
      return "";

    char resolved[PATH_MAX] = {};

    if (realpath(exePath.data(), resolved) != nullptr)
      return std::string(resolved);

    return std::string(exePath.data());
#else
#error "getExePath() has no implementation for this platform"
#endif
  }
  
  
  void setThreadName(const std::string& name) {
#ifdef _WIN32
    using SetThreadDescriptionProc = HRESULT (WINAPI *) (HANDLE, PCWSTR);

    static auto SetThreadDescription = reinterpret_cast<SetThreadDescriptionProc>(
      ::GetProcAddress(::GetModuleHandleW(L"kernel32.dll"), "SetThreadDescription"));

    if (SetThreadDescription) {
      std::array<wchar_t, 16> wideName = { };

      str::transcodeString(
        wideName.data(), wideName.size() - 1,
        name.data(), name.size());

      SetThreadDescription(::GetCurrentThread(), wideName.data());
    }
#else
    std::array<char, 16> posixName = {};
    dxvk::str::strlcpy(posixName.data(), name.c_str(), 16);
#ifdef __APPLE__
    ::pthread_setname_np(posixName.data());
#else
    ::pthread_setname_np(pthread_self(), posixName.data());
#endif
#endif
  }


  void setThreadInteractive() {
#ifdef __APPLE__
    ::pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
  }


  bool createDirectory(const std::string& path) {
#ifdef _WIN32
    std::array<WCHAR, MAX_PATH + 1> widePath;

    size_t length = str::transcodeString(
      widePath.data(), widePath.size() - 1,
      path.data(), path.size());

    widePath[length] = L'\0';

    if (!CreateDirectoryW(widePath.data(), nullptr))
      return GetLastError() == ERROR_ALREADY_EXISTS;

    return true;
#else
    return std::filesystem::is_directory(path) || std::filesystem::create_directories(path);
#endif
  }
  
}
