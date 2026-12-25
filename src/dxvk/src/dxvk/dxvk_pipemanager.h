
#pragma once

#include <map>
#include <mutex>
#include <queue>
#include <unordered_map>

#include "dxvk_compute.h"
#include "dxvk_graphics.h"
#include "dxvk_gs_emulation.h"

namespace dxvk {

  class DxvkDevice;

  /**
   * \brief Pipeline count
   * 
   * Stores number of graphics and
   * compute pipelines, individually.
   */
  struct DxvkPipelineCount {
    uint32_t numGraphicsPipelines;
    uint32_t numGraphicsLibraries;
    uint32_t numComputePipelines;
  };

  /**
   * \brief Pipeline stats
   */
  struct DxvkPipelineStats {
    std::atomic<uint32_t> numGraphicsPipelines  = { 0u };
    std::atomic<uint32_t> numGraphicsLibraries  = { 0u };
    std::atomic<uint32_t> numComputePipelines   = { 0u };
  };

  struct DxvkPipelineWorkerStats {
    uint64_t tasksCompleted;
    uint64_t tasksTotal;
  };

  /**
   * \brief Pipeline priority
   */
  enum class DxvkPipelinePriority : uint32_t {
    High    = 0,
    Normal  = 1,
    Low     = 2,
  };

  /**
   * \brief Pipelines of earlier starts, in DXVK_PIPELINE_CACHE_FILE
   *
   * MoltenVK compiles every shader in the file while it reads it. That can
   * take long, so a thread of its own reads and writes the file, and nobody
   * waits for it: until it is read, pipelines are compiled without it.
   */
  class DxvkPipelineCache {
    /* Reading takes about a second for each MiB. */
    constexpr static size_t MaxFileSize = 2u << 20;
  public:

    DxvkPipelineCache(DxvkDevice* device);

    ~DxvkPipelineCache();

    /**
     * \brief Cache to create pipelines with, or null
     */
    VkPipelineCache handle();

    /**
     * \brief Has the file written soon
     */
    void notifyAdded();

    /**
     * \brief Writes what is new and ends the thread
     */
    void stop();

    /**
     * \brief Makes the first pipelines slow, for tests
     *
     * Metal's compiler has kept a pipeline waiting for more than a minute.
     * DXVK_TEST_SLOW_PIPELINES=36x1000 lets 36 of them take 1 s longer.
     */
    static void testDelay();

  private:

    Rc<vk::DeviceFn>              m_vkd;
    std::string                   m_path;
    size_t                        m_fileSize  = 0u;

    std::atomic<VkPipelineCache>  m_handle    = { VK_NULL_HANDLE };
    std::atomic<bool>             m_started   = { false };

    dxvk::mutex                   m_mutex;
    dxvk::condition_variable      m_cond;
    bool                          m_added     = false;
    bool                          m_stop      = false;
    dxvk::thread                  m_thread;

    void start();

    void run();

    void load();

    void save();

  };


  /**
   * \brief Pipeline manager worker threads
   *
   * Spawns worker threads to compile shader pipeline
   * libraries and optimized pipelines asynchronously.
   */
  class DxvkPipelineWorkers {

  public:

    DxvkPipelineWorkers(
            DxvkDevice*                     device);

    ~DxvkPipelineWorkers();

    /**
     * \brief Queries worker statistics
     *
     * The returned result may be immediately out of date.
     * \returns Worker statistics
     */
    DxvkPipelineWorkerStats getStats() const {
      DxvkPipelineWorkerStats result;
      result.tasksCompleted = m_tasksCompleted.load();
      result.tasksTotal = m_tasksTotal.load();
      return result;
    }

    /**
     * \brief Compiles a pipeline library
     *
     * Asynchronously compiles a basic variant of
     * the pipeline with default compile arguments.
     * Note that pipeline libraries are high priority.
     * \param [in] library The pipeline library
     * \param [in] priority Pipeline priority
     */
    void compilePipelineLibrary(
            DxvkShaderPipelineLibrary*      library,
            DxvkPipelinePriority            priority);

    /**
     * \brief Compiles an optimized graphics pipeline
     *
     * \param [in] pipeline Compute pipeline
     * \param [in] state Pipeline state
     */
    void compileGraphicsPipeline(
            DxvkGraphicsPipeline*           pipeline,
      const DxvkGraphicsPipelineStateInfo&  state,
            DxvkPipelinePriority            priority);

    /**
     * \brief Compiles an optimized graphics pipeline for a draw that waits
     *
     * Returns when it is there, or when it takes longer than \c WaitMax.
     * \param [in] pipeline Graphics pipeline
     * \param [in] state Pipeline state
     */
    void compileGraphicsPipelineNow(
            DxvkGraphicsPipeline*           pipeline,
      const DxvkGraphicsPipelineStateInfo&  state);

    /**
     * \brief Stops all worker threads
     *
     * Stops threads and waits for their current work
     * to complete. Queued work will be discarded.
     */
    void stopWorkers();

  private:

    /* A draw waits for its pipeline: Windows does not draw a part of the
     * desktop again that has not changed, so a draw that is left out leaves a
     * hole. But Metal's compiler has kept one waiting for more than a minute,
     * and the whole VM can stand still behind the thread that draws. Windows
     * resets a graphics card that does not answer for 2 s, and the longest
     * normal compile took 0.22 s. */
    constexpr static auto WaitMax = std::chrono::milliseconds(1500);

    /* While one is later than that, the next ones must not cost 1.5 s each. */
    constexpr static auto WaitMaxBehindLate = std::chrono::milliseconds(150);

    struct PipelineEntry {
      PipelineEntry()
      : pipelineLibrary(nullptr), graphicsPipeline(nullptr) { }

      PipelineEntry(DxvkShaderPipelineLibrary* l)
      : pipelineLibrary(l), graphicsPipeline(nullptr) { }

      PipelineEntry(DxvkGraphicsPipeline* p, const DxvkGraphicsPipelineStateInfo& s)
      : pipelineLibrary(nullptr), graphicsPipeline(p), graphicsState(s) { }

      DxvkShaderPipelineLibrary*    pipelineLibrary;
      DxvkGraphicsPipeline*         graphicsPipeline;
      DxvkGraphicsPipelineStateInfo graphicsState;
    };

    struct PipelineBucket {
      dxvk::condition_variable  cond;
      std::queue<PipelineEntry> queue;
      uint32_t                  idleWorkers = 0;
    };

    DxvkDevice*                       m_device;

    std::atomic<uint64_t>             m_tasksTotal     = { 0ull };
    std::atomic<uint64_t>             m_tasksCompleted = { 0ull };

    dxvk::mutex                       m_lock;
    std::array<PipelineBucket, 3>     m_buckets;

    bool                              m_workersRunning = false;
    std::vector<dxvk::thread>         m_workers;

    std::atomic<uint32_t>             m_lateCount      = { 0u };
    std::vector<dxvk::thread>         m_lateThreads;

    void notifyWorkers(DxvkPipelinePriority priority);

    void startWorkers();

    void runWorker(DxvkPipelinePriority maxPriority);

  };

  
  /**
   * \brief Pipeline manager
   * 
   * Creates and stores graphics pipelines and compute
   * pipelines for each combination of shaders that is
   * used within the application. This is necessary
   * because DXVK does not expose the concept of shader
   * pipeline objects to the client API.
   */
  class DxvkPipelineManager {
    friend class DxvkComputePipeline;
    friend class DxvkGraphicsPipeline;
    friend class DxvkShaderPipelineLibrary;
  public:
    
    DxvkPipelineManager(
            DxvkDevice*         device);
    
    ~DxvkPipelineManager();
    
    /**
     * \brief Retrieves a compute pipeline object
     * 
     * If a pipeline for the given shader stage object
     * already exists, it will be returned. Otherwise,
     * a new pipeline will be created.
     * \param [in] shaders Shaders for the pipeline
     * \returns Compute pipeline object
     */
    DxvkComputePipeline* createComputePipeline(
      const DxvkComputePipelineShaders& shaders);
    
    /**
     * \brief Retrieves a graphics pipeline object
     * 
     * If a pipeline for the given shader stage objects
     * already exists, it will be returned. Otherwise,
     * a new pipeline will be created.
     * \param [in] shaders Shaders for the pipeline
     * \returns Graphics pipeline object
     */
    DxvkGraphicsPipeline* createGraphicsPipeline(
      const DxvkGraphicsPipelineShaders& shaders);

    /**
     * \brief Retrieves a shader that emulates a geometry shader
     *
     * \param [in] vs Vertex shader
     * \param [in] gs Geometry shader
     * \param [in] mode Whether to rasterize or to write buffers
     * \returns Shader that does the work of both, or \c nullptr
     *    if the given shaders are not supported.
     */
    const DxvkGsEmulationShader* createGsEmulationShader(
      const Rc<DxvkShader>&             vs,
      const Rc<DxvkShader>&             gs,
            DxvkGsEmulationMode         mode);

    /**
     * \brief Creates a pipeline library with a given set of shaders
     *
     * If a pipeline library already exists, it will be returned.
     * Otherwise, a new pipeline library will be created.
     * \param [in] key Shader set
     */
    DxvkShaderPipelineLibrary* createShaderPipelineLibrary(
      const DxvkShaderPipelineLibraryKey& key);

    /**
     * \brief Retrieves a vertex input pipeline library
     *
     * \param [in] state Vertex input state
     * \returns Pipeline library object
     */
    DxvkGraphicsPipelineVertexInputLibrary* createVertexInputLibrary(
      const DxvkGraphicsPipelineVertexInputState& state);

    /**
     * \brief Retrieves a fragment output pipeline library
     *
     * \param [in] state Fragment output state
     * \returns Pipeline library object
     */
    DxvkGraphicsPipelineFragmentOutputLibrary* createFragmentOutputLibrary(
      const DxvkGraphicsPipelineFragmentOutputState& state);

    /**
     * \brief Creates a descriptor set layout
     *
     * \param [in] key Descriptor set layout key
     * \returns Descriptor set layout object
     */
    const DxvkDescriptorSetLayout* createDescriptorSetLayout(
      const DxvkDescriptorSetLayoutKey& key);

    /**
     * \brief Creates a pipeline layout
     *
     * \param [in] key Pipeline layout key
     * \returns Descriptor set layout object
     */
    const DxvkPipelineLayout* createPipelineLayout(
      const DxvkPipelineLayoutKey& key);

    /**
     * \brief Registers a shader
     * 
     * Starts compiling pipelines asynchronously
     * in case the state cache contains state
     * vectors for this shader.
     * \param [in] shader Newly compiled shader
     */
    void registerShader(
      const Rc<DxvkShader>&         shader);

    /**
     * \brief Prioritizes compilation of a given shader
     *
     * Adds the pipeline library for the given shader
     * to the high-priority queue of the background
     * workers to make sure it gets compiled quickly.
     * \param [in] shader Newly compiled shader
     */
    void requestCompileShader(
      const Rc<DxvkShader>&         shader);

    /**
     * \brief Retrieves total pipeline count
     * \returns Number of compute/graphics pipelines
     */
    DxvkPipelineCount getPipelineCount() const;

    /**
     * \brief Checks whether async compiler is busy
     * \returns \c true if shaders are being compiled
     */
    DxvkPipelineWorkerStats getWorkerStats() const {
      return m_workers.getStats();
    }

    /**
     * \brief Pipelines of earlier starts
     */
    DxvkPipelineCache& pipelineCache() {
      return m_pipelineCache;
    }

    /**
     * \brief Queries descriptor layout for spec data UBO
     * \returns Descriptor set layout with an inline UBO
     */
    VkDescriptorSetLayout getSpecDataSetLayout() const {
      return m_specLayout;
    }

    /**
     * \brief Stops async compiler threads
     */
    void stopWorkerThreads();
    
  private:
    
    DxvkDevice*               m_device;
    DxvkPipelineWorkers       m_workers;
    DxvkPipelineCache         m_pipelineCache;
    DxvkPipelineStats         m_stats;

    VkDescriptorSetLayout     m_specLayout = VK_NULL_HANDLE;

    dxvk::mutex               m_layoutMutex;

    std::unordered_map<
      DxvkDescriptorSetLayoutKey,
      DxvkDescriptorSetLayout,
      DxvkHash, DxvkEq> m_descriptorSetLayouts;

    std::unordered_map<
      DxvkPipelineLayoutKey,
      DxvkPipelineLayout,
      DxvkHash, DxvkEq> m_pipelineLayouts;

    dxvk::mutex m_pipelineMutex;

    std::unordered_map<
      DxvkGraphicsPipelineVertexInputState,
      DxvkGraphicsPipelineVertexInputLibrary,
      DxvkHash, DxvkEq> m_vertexInputLibraries;

    std::unordered_map<
      DxvkGraphicsPipelineFragmentOutputState,
      DxvkGraphicsPipelineFragmentOutputLibrary,
      DxvkHash, DxvkEq> m_fragmentOutputLibraries;

    std::unordered_map<
      DxvkShaderPipelineLibraryKey,
      DxvkShaderPipelineLibrary,
      DxvkHash, DxvkEq> m_shaderLibraries;

    std::unordered_map<
      DxvkComputePipelineShaders,
      DxvkComputePipeline,
      DxvkHash, DxvkEq> m_computePipelines;

    std::unordered_map<
      DxvkGraphicsPipelineShaders,
      DxvkGraphicsPipeline,
      DxvkHash, DxvkEq> m_graphicsPipelines;

    std::map<
      std::tuple<uint32_t, uint32_t, DxvkGsEmulationMode>,
      DxvkGsEmulationShader> m_gsEmulationShaders;

    DxvkShaderPipelineLibrary* createPipelineLibraryLocked(
      const DxvkShaderPipelineLibraryKey& key);

    DxvkShaderPipelineLibrary* createNullFsPipelineLibrary();

    DxvkShaderPipelineLibrary* findPipelineLibrary(
      const DxvkShaderPipelineLibraryKey& key);

    DxvkShaderPipelineLibrary* findPipelineLibraryLocked(
      const DxvkShaderPipelineLibraryKey& key);

    VkDescriptorSetLayout createSpecDataSetLayout();

  };
  
}
