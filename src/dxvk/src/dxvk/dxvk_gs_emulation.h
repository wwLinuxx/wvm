#pragma once

#include <array>

#include "dxvk_buffer.h"
#include "dxvk_limits.h"
#include "dxvk_shader.h"

namespace dxvk {

  class DxvkDevice;

  /**
   * \file
   * \brief Geometry shaders and stream output for devices that have neither
   *
   * Metal has no geometry shaders. Where the device lacks them, the vertex
   * and the geometry shader are merged into one vertex shader, which reads
   * index and vertex buffers itself, runs the vertex shader for each vertex
   * of its input primitive, then the entire geometry shader, and exports one
   * corner of one of the primitives that the geometry shader emits.
   *
   * Stream output uses the same code in a compute shader that writes all
   * primitives to the buffers. Geometry shaders may emit any number of
   * primitives, and their order must be kept, so this takes up to four steps:
   *  1. The merged shader counts the primitives of each invocation.
   *  2. A helper pass sums these numbers up within each workgroup.
   *  3. A helper pass adds up the workgroups, reads the buffer counters,
   *     checks how much fits, and updates the counters and queries.
   *  4. The merged shader runs again and writes the vertices.
   * The first two are skipped if the number of primitives is always the same.
   *
   * If the GPU provides the draw parameters, a helper pass reads these first.
   */

  /// Workgroup size of all compute shaders used for stream output
  constexpr uint32_t DxvkGsEmulationGroupSize = 64u;

  /// Location used to pass SV_PrimitiveID to the pixel shader, since vertex
  /// shaders cannot export the built-in. D3D shaders only use up to 32.
  constexpr uint32_t DxvkGsEmulationPrimitiveIdLocation = 32u;


  /**
   * \brief Merged shader types
   */
  enum class DxvkGsEmulationMode : uint32_t {
    Rasterize     = 0u,
    StreamOutput  = 1u,
  };


  /**
   * \brief Geometry shader emulation parameters
   */
  struct DxvkGsEmulationInfo {
    /// Vertices per input primitive
    uint32_t inputVertices = 0u;
    /// Geometry shader instance count
    uint32_t instances = 1u;
    /// Maximum number of output primitives per instance
    uint32_t maxPrimitives = 0u;
    /// Vertices per output primitive
    uint32_t outputVertices = 0u;
    /// Output primitive topology
    VkPrimitiveTopology outputTopology = VK_PRIMITIVE_TOPOLOGY_MAX_ENUM;
    /// Mask of vertex attribute locations read by the vertex shader
    uint32_t attributeMask = 0u;
    /// Whether the geometry shader only passes on what the vertex shader
    /// writes. Used for stream output without a geometry shader.
    bool isPassthrough = false;

    /// Number of geometry shader streams written to buffers
    uint32_t streamCount = 0u;
    /// Geometry shader streams that are written to buffers
    std::array<uint32_t, MaxNumXfbStreams> streams = { };
    /// Index of the stream for each buffer
    std::array<uint32_t, MaxNumXfbBuffers> bufferStreams = { };
    /// Vertex strides. Zero if nothing is written to the buffer.
    std::array<uint32_t, MaxNumXfbBuffers> bufferStrides = { };
    /// Whether all invocations emit the same number of primitives
    bool hasFixedPrimitives = false;
    /// Number of primitives emitted per invocation and stream in that case
    std::array<uint32_t, MaxNumXfbStreams> fixedPrimitives = { };

    /// Number of shader invocations per input primitive
    uint32_t invocationsPerPrimitive() const {
      return instances * maxPrimitives * outputVertices;
    }
  };


  /**
   * \brief Vertex attribute info for geometry shader emulation
   *
   * Part of the per-draw data block that the merged shader reads.
   */
  struct DxvkGsEmulationAttribute {
    /// Address of the first element, aligned to four bytes
    VkDeviceAddress address = 0u;
    /// Number of elements that can be read
    uint32_t elementCount = 0u;
    /// Byte stride between elements
    uint32_t stride = 0u;
    /// 0 for per-vertex data, otherwise the divisor with InstanceRate set
    uint32_t rate = 0u;
    /// Component encoding, see DxvkGsEmulationFormat
    uint32_t format = 0u;
    /// Bit offset of each component, one byte each
    uint32_t bitOffsets = 0u;
    /// Bit size of each component, one byte each. 0 if missing.
    uint32_t bitCounts = 0u;

    static constexpr uint32_t InstanceRate = 1u << 31;
  };

  static_assert(sizeof(DxvkGsEmulationAttribute) == 32u);


  /**
   * \brief Per-draw data for geometry shader emulation
   *
   * The helper shader knows this layout as well.
   */
  struct DxvkGsEmulationData {
    /// Index buffer address, aligned to four bytes. Must be readable.
    VkDeviceAddress indexAddress = 0u;
    /// Number of indices that can be read
    uint32_t indexLimit = 0u;
    /// 0: Draw is not indexed, 1: 16-bit indices, 2: 32-bit indices
    uint32_t indexType = 0u;
    /// First index or first vertex
    uint32_t firstIndex = 0u;
    /// Index bias
    int32_t vertexOffset = 0;
    /// First instance
    uint32_t firstInstance = 0u;
    /// Whether the input topology is a strip
    uint32_t isStrip = 0u;
    /// Number of primitives per instance
    uint32_t primitiveCount = 0u;
    /// Whether the highest index starts a new strip
    uint32_t primitiveRestart = 0u;
    /// Indices to skip to compensate the alignment of the index buffer
    uint32_t indexBias = 0u;
    /// Unused
    uint32_t reserved = 0u;
    /// Draw parameters if these are computed by the GPU
    VkDrawIndirectCommand drawArgs = { };

    std::array<DxvkGsEmulationAttribute, MaxNumVertexAttributes> attributes = { };
  };

  static_assert(offsetof(DxvkGsEmulationData, attributes) == 64u);


  /**
   * \brief Stream output buffer
   */
  struct DxvkGsEmulationXfbBuffer {
    /// Address of the buffer, or zero if none is bound
    VkDeviceAddress address = 0u;
    /// Address of the counter that stores the current byte offset
    VkDeviceAddress counterAddress = 0u;
    /// Buffer size, in bytes
    uint32_t size = 0u;
    /// Vertex stride, in bytes
    uint32_t stride = 0u;
    /// Index of the stream that goes to this buffer
    uint32_t stream = 0u;
    /// Byte offset of the first vertex of the draw, set by the GPU
    uint32_t offset = 0u;
  };

  static_assert(sizeof(DxvkGsEmulationXfbBuffer) == 32u);


  /**
   * \brief Per-draw data for stream output emulation
   *
   * The helper shader knows this layout as well.
   */
  struct DxvkGsEmulationXfbData {
    /// Address of a scratch buffer with primitive counts
    VkDeviceAddress countAddress = 0u;
    /// Index of the first entry with sums inside of a workgroup
    uint32_t prefixOffset = 0u;
    /// Index of the first entry with sums of entire workgroups
    uint32_t sumOffset = 0u;
    /// Total number of geometry shader invocations
    uint32_t invocations = 0u;
    /// Number of invocations that the scratch buffer has space for
    uint32_t maxInvocations = 0u;
    /// Number of geometry shader instances
    uint32_t gsInstances = 0u;
    /// Number of streams
    uint32_t streamCount = 0u;
    /// Whether to use fixed primitive counts
    uint32_t isFixed = 0u;
    /// Number of vertices per output primitive
    uint32_t outputVertices = 0u;
    /// Number of points that make up one actual primitive
    uint32_t pointsPerPrimitive = 1u;
    /// Unused
    uint32_t reserved = 0u;
    /// Number of primitives for each invocation if fixed
    std::array<uint32_t, MaxNumXfbStreams> fixedPrimitives = { };
    /// Number of primitives that can be written, set by the GPU
    std::array<uint32_t, MaxNumXfbStreams> capacity = { };
    /// Dispatch parameters
    VkDispatchIndirectCommand dispatchArgs = { };
    uint32_t dispatchPadding = 0u;
    /// Where to write query results, or zero
    std::array<VkDeviceAddress, MaxNumXfbStreams> queryAddress = { };
    /// Buffers
    std::array<DxvkGsEmulationXfbBuffer, MaxNumXfbBuffers> buffers = { };
  };

  static_assert(offsetof(DxvkGsEmulationXfbData, queryAddress) == 96u);
  static_assert(offsetof(DxvkGsEmulationXfbData, buffers) == 128u);


  /**
   * \brief Push data of merged shaders
   *
   * Vertex shaders only use the first member.
   */
  struct DxvkGsEmulationPushData {
    /// Address of \c DxvkGsEmulationData
    VkDeviceAddress drawData = 0u;
    /// Address of \c DxvkGsEmulationXfbData
    VkDeviceAddress xfbData = 0u;
    /// Whether to count or to write primitives
    uint32_t writeVertices = 0u;
    uint32_t reserved = 0u;
  };


  /**
   * \brief Where draw parameters come from
   */
  enum class DxvkGsEmulationSourceType : uint32_t {
    Direct        = 0u, ///< Known in advance
    Draw          = 1u, ///< \c VkDrawIndirectCommand
    DrawIndexed   = 2u, ///< \c VkDrawIndexedIndirectCommand
    Counter       = 3u, ///< Stream output counter
  };


  /**
   * \brief Draw parameters
   */
  struct DxvkGsEmulationDraw {
    DxvkGsEmulationSourceType source = DxvkGsEmulationSourceType::Direct;
    /// Parameters for direct draws. Indices are vertices for non-indexed draws.
    VkDrawIndexedIndirectCommand args = { };
    /// Buffer that contains the parameters otherwise
    DxvkBufferSlice buffer = { };
    /// Vertex stride and first byte for stream output counters
    uint32_t counterDivisor = 1u;
    uint32_t counterBias = 0u;
  };


  /**
   * \brief Helper passes
   */
  enum class DxvkGsEmulationPass : uint32_t {
    Prepare       = 0u, ///< Read draw parameters written by the GPU
    Scan          = 1u, ///< Sum up primitive counts within a workgroup
    Commit        = 2u, ///< Compute offsets, update counters and queries
  };


  /**
   * \brief Helper shader arguments
   */
  struct DxvkGsEmulationArgs {
    VkDeviceAddress           drawData = 0u;
    VkDeviceAddress           xfbData = 0u;
    VkDeviceAddress           source = 0u;
    DxvkGsEmulationSourceType sourceType = DxvkGsEmulationSourceType::Direct;
    DxvkGsEmulationPass       pass = DxvkGsEmulationPass::Prepare;
    uint32_t                  inputVertices = 1u;
    uint32_t                  isStrip = 0u;
    uint32_t                  invocationsPerPrimitive = 1u;
    uint32_t                  pointsPerPrimitive = 1u;
    uint32_t                  counterDivisor = 1u;
    uint32_t                  counterBias = 0u;
  };


  /**
   * \brief Vertex component encodings
   */
  enum class DxvkGsEmulationFormat : uint32_t {
    Raw     = 0u, ///< Unsigned integer or 32-bit float
    SInt    = 1u,
    UNorm   = 2u,
    SNorm   = 3u,
    UScaled = 4u,
    SScaled = 5u,
    Float   = 6u, ///< 16-bit float
    UFloat  = 7u, ///< 10-bit and 11-bit floats

    /// Set for integer formats, where a missing component reads 1 instead of 1.0
    IntegerBit = 1u << 8,
  };


  /**
   * \brief Describes a vertex attribute format for the merged shader
   *
   * \param [in] format Vertex format
   * \param [out] attribute Receives format, bit offsets and bit counts
   * \returns Byte size of an element, or 0 if the format is not supported
   */
  uint32_t describeGsEmulationFormat(
          VkFormat                    format,
          DxvkGsEmulationAttribute&   attribute);


  /**
   * \brief Merged shader and its parameters
   */
  struct DxvkGsEmulationShader {
    Rc<DxvkShader>            shader;
    DxvkGsEmulationInfo       info;
  };


  /**
   * \brief Pipeline for the helper passes
   */
  class DxvkMetaGsEmulationObjects {

  public:

    DxvkMetaGsEmulationObjects(DxvkDevice* device);

    ~DxvkMetaGsEmulationObjects();

    const DxvkPipelineLayout* getLayout() const {
      return m_layout;
    }

    VkPipeline getPipeline() const {
      return m_pipeline;
    }

  private:

    DxvkDevice*               m_device = nullptr;
    const DxvkPipelineLayout* m_layout = nullptr;
    VkPipeline                m_pipeline = VK_NULL_HANDLE;

  };

}
