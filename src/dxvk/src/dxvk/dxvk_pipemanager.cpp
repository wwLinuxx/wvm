#include <version.h>

#include <array>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <memory>
#include <optional>
#include <vector>

#include "../util/util_env.h"
#include "../util/sha1/sha1_util.h"

#include "dxvk_device.h"
#include "dxvk_pipemanager.h"
#include "dxvk_shader_gs.h"

namespace dxvk {

  DxvkPipelineCache::DxvkPipelineCache(DxvkDevice* device)
  : m_vkd (device->vkd()),
    m_path(env::getEnvVar("DXVK_PIPELINE_CACHE_FILE")) {
    if (m_path.empty())
      return;

    // Windows uses D3D11 in any case, so its pipelines are read now, long
    // before the first picture. The D3D9 device has a file of its own, else
    // each would overwrite what the other has saved.
    if (device->instance()->flags().test(DxvkInstanceFlag::ClientApiIsD3D9))
      m_path += "9";
    else
      start();
  }


  DxvkPipelineCache::~DxvkPipelineCache() {
    stop();
    m_vkd->vkDestroyPipelineCache(m_vkd->device(), m_handle.load(), nullptr);
  }


  VkPipelineCache DxvkPipelineCache::handle() {
    if (unlikely(!m_started.load()) && !m_path.empty())
      start();

    return m_handle.load();
  }


  void DxvkPipelineCache::notifyAdded() {
    std::lock_guard lock(m_mutex);
    m_added = true;
    m_cond.notify_one();
  }


  void DxvkPipelineCache::testDelay() {
    static const std::string setting = env::getEnvVar("DXVK_TEST_SLOW_PIPELINES");

    if (likely(setting.empty()))
      return;

    static std::atomic<int> count = { 0 };
    int number = 0, ms = 0;

    if (std::sscanf(setting.c_str(), "%dx%d", &number, &ms) == 2 && count++ < number)
      std::this_thread::sleep_for(std::chrono::milliseconds(ms));
  }


  void DxvkPipelineCache::start() {
    if (!m_started.exchange(true))
      m_thread = dxvk::thread([this] { run(); });
  }


  void DxvkPipelineCache::stop() {
    { std::lock_guard lock(m_mutex);
      m_stop = true;
      m_cond.notify_one();
    }

    if (m_thread.joinable())
      m_thread.join();
  }


  void DxvkPipelineCache::run() {
    env::setThreadName("dxvk-cache");
    load();

    std::unique_lock lock(m_mutex);

    while (!m_stop) {
      m_cond.wait(lock, [this] { return m_stop || m_added; });

      // More of them follow in most cases
      m_cond.wait_for(lock, std::chrono::seconds(2), [this] { return m_stop; });

      if (std::exchange(m_added, false)) {
        lock.unlock();
        save();
        lock.lock();
      }
    }
  }


  static Sha1Hash checksum(const char* data, size_t size) {
    std::array<Sha1Data, 2> chunks = {{ { DXVK_VERSION, std::strlen(DXVK_VERSION) }, { data, size } }};
    return Sha1Hash::compute(chunks.size(), chunks.data());
  }


  void DxvkPipelineCache::load() {
    std::vector<char> data;
    std::ifstream in(m_path, std::ios::binary);

    if (in)
      data.assign(std::istreambuf_iterator<char>(in), {});

    // MoltenVK ends the whole process when a shader in the file is damaged,
    // and it would do so at every start. A checksum follows the data. It also
    // counts the version of DXVK, which may translate shaders in another way:
    // then the old ones would only take up the place of the new ones.
    size_t size = data.size() - std::min(data.size(), sizeof(Sha1Digest));

    if (data.size() > MaxFileSize || std::memcmp(data.data() + size,
        checksum(data.data(), size).digest(), data.size() - size))
      size = 0;

    data.resize(size);
    testDelay();

    VkPipelineCache cache = VK_NULL_HANDLE;
    VkPipelineCacheCreateInfo info = { VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO };
    info.initialDataSize = data.size();
    info.pInitialData    = data.data();

    if (m_vkd->vkCreatePipelineCache(m_vkd->device(), &info, nullptr, &cache)) {
      info.initialDataSize = 0;
      info.pInitialData    = nullptr;

      if (m_vkd->vkCreatePipelineCache(m_vkd->device(), &info, nullptr, &cache))
        return;
    }

    m_fileSize = info.initialDataSize;
    m_handle.store(cache);
  }


  void DxvkPipelineCache::save() {
    VkPipelineCache cache = m_handle.load();
    size_t size = 0;

    // The same size: all pipelines came out of the file. A file that is full
    // stays as it is: what Windows needs at its start is in it. Metal has a
    // cache of its own for the others.
    if (m_vkd->vkGetPipelineCacheData(m_vkd->device(), cache, &size, nullptr)
     || size == m_fileSize || size + sizeof(Sha1Digest) > MaxFileSize)
      return;

    std::vector<char> data(size);

    if (m_vkd->vkGetPipelineCacheData(m_vkd->device(), cache, &size, data.data()))
      return;

    // A crash leaves the old file or the new one, never a half
    std::string tmp = m_path + ".tmp";
    std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
    Sha1Hash hash = checksum(data.data(), size);
    out.write(data.data(), std::streamsize(size));
    out.write(reinterpret_cast<const char*>(hash.digest()), std::streamsize(hash.digestLength()));
    out.close();

    if (out && !std::rename(tmp.c_str(), m_path.c_str()))
      m_fileSize = size;
  }


  DxvkPipelineWorkers::DxvkPipelineWorkers(
          DxvkDevice*                     device)
  : m_device(device) {

  }


  DxvkPipelineWorkers::~DxvkPipelineWorkers() {
    this->stopWorkers();
  }


  void DxvkPipelineWorkers::compilePipelineLibrary(
          DxvkShaderPipelineLibrary*      library,
          DxvkPipelinePriority            priority) {
    std::unique_lock lock(m_lock);
    this->startWorkers();

    m_tasksTotal += 1;

    m_buckets[uint32_t(priority)].queue.emplace(library);
    notifyWorkers(priority);
  }


  void DxvkPipelineWorkers::compileGraphicsPipeline(
          DxvkGraphicsPipeline*           pipeline,
    const DxvkGraphicsPipelineStateInfo&  state,
          DxvkPipelinePriority            priority) {
    std::unique_lock lock(m_lock);
    this->startWorkers();

    pipeline->acquirePipeline();
    m_tasksTotal += 1;

    m_buckets[uint32_t(priority)].queue.emplace(pipeline, state);
    notifyWorkers(priority);
  }


  void DxvkPipelineWorkers::compileGraphicsPipelineNow(
          DxvkGraphicsPipeline*           pipeline,
    const DxvkGraphicsPipelineStateInfo&  state) {
    struct Job {
      dxvk::mutex               mutex;
      dxvk::condition_variable  cond;
      bool                      done = false;
      bool                      late = false;
    };

    auto job = std::make_shared<Job>();
    auto start = dxvk::high_resolution_clock::now();

    pipeline->acquirePipeline();

    // Not one of the workers: they may have a long queue, and they run with
    // the lowest priority, behind the guest CPUs. Metal's compiler works with
    // the priority of the thread that asks.
    dxvk::thread thread([this, job, start, pipeline, state] {
      env::setThreadName("dxvk-pipeline");
      env::setThreadInteractive();

      pipeline->compilePipeline(state);
      pipeline->releasePipeline();

      std::lock_guard lock(job->mutex);
      job->done = true;
      job->cond.notify_one();

      if (job->late) {
        m_lateCount -= 1;
        Logger::warn(str::format("AERO-PIPELINE-LATE ready after ",
          std::chrono::duration_cast<std::chrono::milliseconds>(
            dxvk::high_resolution_clock::now() - start).count(), " ms"));
      }
    });

    std::unique_lock lock(job->mutex);

    if (job->cond.wait_for(lock, m_lateCount.load() ? WaitMaxBehindLate : WaitMax, [&job] { return job->done; })) {
      lock.unlock();
      thread.join();
      return;
    }

    job->late = true;
    m_lateCount += 1;
    m_lateThreads.push_back(std::move(thread));
    Logger::warn("AERO-PIPELINE-LATE: going on without its draws until it is ready");
  }


  void DxvkPipelineWorkers::stopWorkers() {
    for (auto& thread : m_lateThreads)
      thread.join();

    m_lateThreads.clear();

    { std::unique_lock lock(m_lock);

      if (!m_workersRunning)
        return;

      m_workersRunning = false;

      for (uint32_t i = 0; i < m_buckets.size(); i++)
        m_buckets[i].cond.notify_all();
    }

    for (auto& worker : m_workers)
      worker.join();

    m_workers.clear();
  }


  void DxvkPipelineWorkers::notifyWorkers(DxvkPipelinePriority priority) {
    uint32_t index = uint32_t(priority);

    // If any workers are idle in a suitable set, notify the corresponding
    // condition variable. If all workers are busy anyway, we know that the
    // job is going to be picked up at some point anyway.
    for (uint32_t i = index; i < m_buckets.size(); i++) {
      if (m_buckets[i].idleWorkers) {
        m_buckets[i].cond.notify_one();
        break;
      }
    }
  }


  void DxvkPipelineWorkers::startWorkers() {
    if (!std::exchange(m_workersRunning, true)) {
      // Determine number of available CPU cores, and clamp to a useful
      // range. DXVK is not tested on extremely high core counts, and
      // parallelism may be limited past a certain point.
      uint32_t coreCount = dxvk::thread::hardware_concurrency();
      coreCount = std::clamp(coreCount, 1u, 64u);

      if (m_device->config().numCompilerThreads > 0)
        coreCount = m_device->config().numCompilerThreads;

      // Reduce worker count on 32-bit to save adderss space
      uint32_t workerCount = coreCount;

      if (env::is32BitHostPlatform())
        workerCount = std::min(workerCount, 8u);

      // Number of workers that can process pipeline pipelines with normal
      // priority. Any other workers can only build high-priority pipelines.
      // Base this on the available core count, not the worker count, since
      // that is what determines the impact of having multiple threads do
      // heavy CPU work.
      uint32_t npWorkerCount = std::clamp(((coreCount - 1) * 5) / 7, 1u, workerCount);
      uint32_t lpWorkerCount = std::clamp(((coreCount - 1) * 2) / 7, 1u, workerCount);

      m_workers.reserve(workerCount);

      for (size_t i = 0; i < workerCount; i++) {
        DxvkPipelinePriority priority = DxvkPipelinePriority::Normal;

        if (i >= npWorkerCount)
          priority = DxvkPipelinePriority::High;
        else if (i < lpWorkerCount)
          priority = DxvkPipelinePriority::Low;

        auto& worker = m_workers.emplace_back([this, priority] {
          runWorker(priority);
        });
        
        worker.set_priority(ThreadPriority::Lowest);
      }

      Logger::info(str::format("DXVK: Using ", workerCount, " compiler threads"));
    }
  }


  void DxvkPipelineWorkers::runWorker(DxvkPipelinePriority maxPriority) {
    static const std::array<char, 3> suffixes = { 'h', 'n', 'l' };

    const uint32_t maxPriorityIndex = uint32_t(maxPriority);
    env::setThreadName(str::format("dxvk-shader-", suffixes.at(maxPriorityIndex)));

    while (true) {
      PipelineEntry entry;

      { std::unique_lock lock(m_lock);
        auto& bucket = m_buckets[maxPriorityIndex];

        bucket.idleWorkers += 1;
        bucket.cond.wait(lock, [this, maxPriorityIndex, &entry] {
          // Attempt to fetch a work item from the
          // highest-priority queue that is not empty
          for (uint32_t i = 0; i <= maxPriorityIndex; i++) {
            if (!m_buckets[i].queue.empty()) {
              entry = m_buckets[i].queue.front();
              m_buckets[i].queue.pop();
              return true;
            }
          }

          return !m_workersRunning;
        });

        bucket.idleWorkers -= 1;

        // Skip pending work, exiting early is
        // more important in this case.
        if (!m_workersRunning)
          break;
      }

      if (entry.pipelineLibrary) {
        entry.pipelineLibrary->compilePipeline();
      } else if (entry.graphicsPipeline) {
        entry.graphicsPipeline->compilePipeline(entry.graphicsState);
        entry.graphicsPipeline->releasePipeline();
      }

      m_tasksCompleted += 1;
    }
  }


  DxvkPipelineManager::DxvkPipelineManager(
          DxvkDevice*         device)
  : m_device    (device),
    m_workers   (device),
    m_pipelineCache(device) {
    Logger::info(str::format("Graphics pipeline libraries ",
      (m_device->canUseGraphicsPipelineLibrary() ? "supported" : "not supported")));

    if (!m_device->canUseDescriptorHeap())
      m_specLayout = createSpecDataSetLayout();

    createNullFsPipelineLibrary()->compilePipeline();
  }
  
  
  DxvkPipelineManager::~DxvkPipelineManager() {
    auto vk = m_device->vkd();

    if (!m_device->canUseDescriptorHeap())
      vk->vkDestroyDescriptorSetLayout(vk->device(), m_specLayout, nullptr);
  }
  
  
  DxvkComputePipeline* DxvkPipelineManager::createComputePipeline(
    const DxvkComputePipelineShaders& shaders) {
    if (shaders.cs == nullptr)
      return nullptr;
    
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);
    
    auto pair = m_computePipelines.find(shaders);
    if (pair != m_computePipelines.end())
      return &pair->second;

    DxvkShaderPipelineLibraryKey key;
    key.addShader(shaders.cs);

    auto library = findPipelineLibraryLocked(key);

    auto iter = m_computePipelines.emplace(
      std::piecewise_construct,
      std::tuple(shaders),
      std::tuple(m_device, this, shaders, library));
    return &iter.first->second;
  }
  
  
  DxvkGraphicsPipeline* DxvkPipelineManager::createGraphicsPipeline(
    const DxvkGraphicsPipelineShaders& shaders) {
    if (shaders.vs == nullptr)
      return nullptr;
    
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);

    auto pair = m_graphicsPipelines.find(shaders);
    if (pair != m_graphicsPipelines.end())
      return &pair->second;

    DxvkShaderPipelineLibraryKey vsKey;
    vsKey.addShader(shaders.vs);

    if (shaders.tcs != nullptr) vsKey.addShader(shaders.tcs);
    if (shaders.tes != nullptr) vsKey.addShader(shaders.tes);
    if (shaders.gs  != nullptr) vsKey.addShader(shaders.gs);

    DxvkShaderPipelineLibrary* vsLibrary = findPipelineLibraryLocked(vsKey);

    if (!vsLibrary) {
      // If multiple shader stages are participating, create a
      // pipeline library so that it can potentially be reused.
      // Don't dispatch the pipeline library to a worker thread
      // since it should be compiled on demand anyway.
      vsLibrary = createPipelineLibraryLocked(vsKey);
    }

    DxvkShaderPipelineLibraryKey fsKey;

    if (shaders.fs != nullptr)
      fsKey.addShader(shaders.fs);

    DxvkShaderPipelineLibrary* fsLibrary = findPipelineLibraryLocked(fsKey);

    auto iter = m_graphicsPipelines.emplace(
      std::piecewise_construct,
      std::tuple(shaders),
      std::tuple(m_device, this, shaders, vsLibrary, fsLibrary));
    return &iter.first->second;
  }

  
  const DxvkGsEmulationShader* DxvkPipelineManager::createGsEmulationShader(
    const Rc<DxvkShader>&             vs,
    const Rc<DxvkShader>&             gs,
          DxvkGsEmulationMode         mode) {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);

    auto [entry, isNew] = m_gsEmulationShaders.emplace(std::piecewise_construct,
      std::tuple(DxvkShader::getCookie(vs), DxvkShader::getCookie(gs), mode), std::tuple());

    if (isNew) {
      auto vsIr = dynamic_cast<DxvkIrShader*>(vs.ptr());
      auto gsIr = dynamic_cast<DxvkIrShader*>(gs.ptr());

      if (vsIr && gsIr && vsIr->getConverter() && gsIr->getConverter()) {
        try {
          // Everything specific to the geometry shader is resolved when merging
          DxvkIrShaderCreateInfo info = gsIr->getShaderCreateInfo();

          Rc<DxvkGsEmulationConverter> converter = new DxvkGsEmulationConverter(
            vsIr->getConverter(), gsIr->getConverter(), info, mode);

          info.rasterizedStream = 0;
          info.xfbEntries = { };

          Rc<DxvkIrShader> shader = new DxvkIrShader(info, converter);

          if (shader->isValid()) {
            entry->second.info = converter->getInfo();
            entry->second.shader = std::move(shader);
          }
        } catch (const DxvkError& e) {
          Logger::err(e.message());
        }
      }

      if (!entry->second.shader) {
        Logger::err(str::format("Cannot emulate geometry shader ",
          gs->debugName(), " with vertex shader ", vs->debugName()));
      }
    }

    return entry->second.shader ? &entry->second : nullptr;
  }


  DxvkShaderPipelineLibrary* DxvkPipelineManager::createShaderPipelineLibrary(
    const DxvkShaderPipelineLibraryKey& key) {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);
    return createPipelineLibraryLocked(key);
  }


  DxvkGraphicsPipelineVertexInputLibrary* DxvkPipelineManager::createVertexInputLibrary(
    const DxvkGraphicsPipelineVertexInputState& state) {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);

    auto pair = m_vertexInputLibraries.find(state);
    if (pair != m_vertexInputLibraries.end())
      return &pair->second;

    auto iter = m_vertexInputLibraries.emplace(
      std::piecewise_construct,
      std::tuple(state),
      std::tuple(m_device, state));
    return &iter.first->second;
  }


  DxvkGraphicsPipelineFragmentOutputLibrary* DxvkPipelineManager::createFragmentOutputLibrary(
    const DxvkGraphicsPipelineFragmentOutputState& state) {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);

    auto pair = m_fragmentOutputLibraries.find(state);
    if (pair != m_fragmentOutputLibraries.end())
      return &pair->second;

    auto iter = m_fragmentOutputLibraries.emplace(
      std::piecewise_construct,
      std::tuple(state),
      std::tuple(m_device, state));
    return &iter.first->second;
  }
  
  
  void DxvkPipelineManager::registerShader(
    const Rc<DxvkShader>&         shader) {
    DxvkShaderPipelineLibraryKey key;
    key.addShader(shader);

    auto library = createShaderPipelineLibrary(key);
    m_workers.compilePipelineLibrary(library, DxvkPipelinePriority::Normal);
  }


  void DxvkPipelineManager::requestCompileShader(
    const Rc<DxvkShader>&         shader) {
    // Notify immediately so that this only gets called
    // once, even if compilation does ot start immediately
    if (!shader->notifyCompile())
      return;

    // Dispatch high-priority compile job
    DxvkShaderPipelineLibraryKey key;
    key.addShader(shader);

    auto library = findPipelineLibrary(key);

    if (library)
      m_workers.compilePipelineLibrary(library, DxvkPipelinePriority::High);
  }


  DxvkPipelineCount DxvkPipelineManager::getPipelineCount() const {
    DxvkPipelineCount result;
    result.numGraphicsPipelines = m_stats.numGraphicsPipelines.load();
    result.numGraphicsLibraries = m_stats.numGraphicsLibraries.load();
    result.numComputePipelines  = m_stats.numComputePipelines.load();
    return result;
  }


  void DxvkPipelineManager::stopWorkerThreads() {
    m_workers.stopWorkers();
    m_pipelineCache.stop();
  }


  const DxvkDescriptorSetLayout* DxvkPipelineManager::createDescriptorSetLayout(
    const DxvkDescriptorSetLayoutKey& key) {
    std::lock_guard<dxvk::mutex> lock(m_layoutMutex);

    auto pair = m_descriptorSetLayouts.find(key);
    if (pair != m_descriptorSetLayouts.end())
      return &pair->second;

    auto iter = m_descriptorSetLayouts.emplace(
      std::piecewise_construct,
      std::tuple(key),
      std::tuple(m_device, key));
    return &iter.first->second;
  }


  const DxvkPipelineLayout* DxvkPipelineManager::createPipelineLayout(
    const DxvkPipelineLayoutKey& key) {
    std::lock_guard<dxvk::mutex> lock(m_layoutMutex);

    auto pair = m_pipelineLayouts.find(key);
    if (pair != m_pipelineLayouts.end())
      return &pair->second;

    auto iter = m_pipelineLayouts.emplace(
      std::piecewise_construct,
      std::tuple(key),
      std::tuple(m_device, key));
    return &iter.first->second;
  }


  DxvkShaderPipelineLibrary* DxvkPipelineManager::createPipelineLibraryLocked(
    const DxvkShaderPipelineLibraryKey& key) {
    auto iter = m_shaderLibraries.emplace(
      std::piecewise_construct,
      std::tuple(key),
      std::tuple(m_device, this, key));
    return &iter.first->second;
  }


  DxvkShaderPipelineLibrary* DxvkPipelineManager::createNullFsPipelineLibrary() {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);
    DxvkShaderPipelineLibraryKey key;

    auto iter = m_shaderLibraries.emplace(
      std::piecewise_construct,
      std::tuple(key),
      std::tuple(m_device, this, key));
    return &iter.first->second;
  }


  DxvkShaderPipelineLibrary* DxvkPipelineManager::findPipelineLibrary(
    const DxvkShaderPipelineLibraryKey& key) {
    std::lock_guard<dxvk::mutex> lock(m_pipelineMutex);
    return findPipelineLibraryLocked(key);
  }


  DxvkShaderPipelineLibrary* DxvkPipelineManager::findPipelineLibraryLocked(
    const DxvkShaderPipelineLibraryKey& key) {
    auto pair = m_shaderLibraries.find(key);

    if (pair != m_shaderLibraries.end())
      return &pair->second;

    return createPipelineLibraryLocked(key);
  }


  VkDescriptorSetLayout DxvkPipelineManager::createSpecDataSetLayout() {
    auto vk = m_device->vkd();

    VkDescriptorSetLayoutBinding binding = {};
    binding.stageFlags = VK_SHADER_STAGE_ALL_GRAPHICS;

    if (m_device->canUseDescriptorBuffer()) {
      binding.descriptorType = VK_DESCRIPTOR_TYPE_INLINE_UNIFORM_BLOCK;
      binding.descriptorCount = sizeof(DxvkScInfo);
    } else {
      binding.descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
      binding.descriptorCount = 1u;
    }

    VkDescriptorSetLayoutCreateInfo info = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO };
    info.bindingCount = 1u;
    info.pBindings = &binding;

    if (m_device->canUseDescriptorBuffer())
      info.flags |= VK_DESCRIPTOR_SET_LAYOUT_CREATE_DESCRIPTOR_BUFFER_BIT_EXT;

    VkDescriptorSetLayout layout = VK_NULL_HANDLE;
    VkResult vr = vk->vkCreateDescriptorSetLayout(vk->device(), &info, nullptr, &layout);

    if (vr != VK_SUCCESS)
      throw DxvkError("DXVK: Failed to create spec data fallback layout");

    return layout;
  }

}
