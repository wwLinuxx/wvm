#include <map>
#include <vector>

#include "dxvk_device.h"
#include "dxvk_shader_gs.h"

#include <dxvk_gs_helper.h>

#include "../util/log/log.h"
#include "../util/util_error.h"
#include "../util/util_small_vector.h"

namespace dxvk {

  using namespace dxbc_spv;

  uint32_t describeGsEmulationFormat(
          VkFormat                    format,
          DxvkGsEmulationAttribute&   attribute) {
    using F = DxvkGsEmulationFormat;

    struct Component {
      uint8_t offset;
      uint8_t count;
    };

    auto set = [&attribute] (F encoding, bool isInteger, uint32_t byteSize,
        Component x, Component y = { }, Component z = { }, Component w = { }) {
      attribute.format = uint32_t(encoding) | (isInteger ? uint32_t(F::IntegerBit) : 0u);
      attribute.bitOffsets = x.offset | (y.offset << 8) | (z.offset << 16) | (uint32_t(w.offset) << 24);
      attribute.bitCounts = x.count | (y.count << 8) | (z.count << 16) | (uint32_t(w.count) << 24);
      return byteSize;
    };

    constexpr Component a8  = {  0,  8 }, b8  = {  8,  8 }, c8  = { 16,  8 }, d8 = { 24, 8 };
    constexpr Component a16 = {  0, 16 }, b16 = { 16, 16 }, c16 = { 32, 16 }, d16 = { 48, 16 };
    constexpr Component a32 = {  0, 32 }, b32 = { 32, 32 }, c32 = { 64, 32 }, d32 = { 96, 32 };
    constexpr Component a10 = {  0, 10 }, b10 = { 10, 10 }, c10 = { 20, 10 }, d2 = { 30, 2 };

    switch (format) {
      case VK_FORMAT_R8_UNORM:                  return set(F::UNorm, false, 1u, a8);
      case VK_FORMAT_R8_SNORM:                  return set(F::SNorm, false, 1u, a8);
      case VK_FORMAT_R8_UINT:                   return set(F::Raw,   true,  1u, a8);
      case VK_FORMAT_R8_SINT:                   return set(F::SInt,  true,  1u, a8);
      case VK_FORMAT_R8G8_UNORM:                return set(F::UNorm, false, 2u, a8, b8);
      case VK_FORMAT_R8G8_SNORM:                return set(F::SNorm, false, 2u, a8, b8);
      case VK_FORMAT_R8G8_UINT:                 return set(F::Raw,   true,  2u, a8, b8);
      case VK_FORMAT_R8G8_SINT:                 return set(F::SInt,  true,  2u, a8, b8);
      case VK_FORMAT_R8G8B8A8_UNORM:            return set(F::UNorm, false, 4u, a8, b8, c8, d8);
      case VK_FORMAT_R8G8B8A8_SNORM:            return set(F::SNorm, false, 4u, a8, b8, c8, d8);
      case VK_FORMAT_R8G8B8A8_USCALED:          return set(F::UScaled, false, 4u, a8, b8, c8, d8);
      case VK_FORMAT_R8G8B8A8_SSCALED:          return set(F::SScaled, false, 4u, a8, b8, c8, d8);
      case VK_FORMAT_R8G8B8A8_UINT:             return set(F::Raw,   true,  4u, a8, b8, c8, d8);
      case VK_FORMAT_R8G8B8A8_SINT:             return set(F::SInt,  true,  4u, a8, b8, c8, d8);
      case VK_FORMAT_B8G8R8A8_UNORM:            return set(F::UNorm, false, 4u, c8, b8, a8, d8);

      case VK_FORMAT_R16_UNORM:                 return set(F::UNorm, false, 2u, a16);
      case VK_FORMAT_R16_SNORM:                 return set(F::SNorm, false, 2u, a16);
      case VK_FORMAT_R16_UINT:                  return set(F::Raw,   true,  2u, a16);
      case VK_FORMAT_R16_SINT:                  return set(F::SInt,  true,  2u, a16);
      case VK_FORMAT_R16_SFLOAT:                return set(F::Float, false, 2u, a16);
      case VK_FORMAT_R16G16_UNORM:              return set(F::UNorm, false, 4u, a16, b16);
      case VK_FORMAT_R16G16_SNORM:              return set(F::SNorm, false, 4u, a16, b16);
      case VK_FORMAT_R16G16_SSCALED:            return set(F::SScaled, false, 4u, a16, b16);
      case VK_FORMAT_R16G16_UINT:               return set(F::Raw,   true,  4u, a16, b16);
      case VK_FORMAT_R16G16_SINT:               return set(F::SInt,  true,  4u, a16, b16);
      case VK_FORMAT_R16G16_SFLOAT:             return set(F::Float, false, 4u, a16, b16);
      case VK_FORMAT_R16G16B16A16_UNORM:        return set(F::UNorm, false, 8u, a16, b16, c16, d16);
      case VK_FORMAT_R16G16B16A16_SNORM:        return set(F::SNorm, false, 8u, a16, b16, c16, d16);
      case VK_FORMAT_R16G16B16A16_SSCALED:      return set(F::SScaled, false, 8u, a16, b16, c16, d16);
      case VK_FORMAT_R16G16B16A16_UINT:         return set(F::Raw,   true,  8u, a16, b16, c16, d16);
      case VK_FORMAT_R16G16B16A16_SINT:         return set(F::SInt,  true,  8u, a16, b16, c16, d16);
      case VK_FORMAT_R16G16B16A16_SFLOAT:       return set(F::Float, false, 8u, a16, b16, c16, d16);

      case VK_FORMAT_R32_SFLOAT:                return set(F::Raw,   false, 4u, a32);
      case VK_FORMAT_R32G32_SFLOAT:             return set(F::Raw,   false, 8u, a32, b32);
      case VK_FORMAT_R32G32B32_SFLOAT:          return set(F::Raw,   false, 12u, a32, b32, c32);
      case VK_FORMAT_R32G32B32A32_SFLOAT:       return set(F::Raw,   false, 16u, a32, b32, c32, d32);

      case VK_FORMAT_R32_UINT:
      case VK_FORMAT_R32_SINT:                  return set(F::Raw,   true,  4u, a32);
      case VK_FORMAT_R32G32_UINT:
      case VK_FORMAT_R32G32_SINT:               return set(F::Raw,   true,  8u, a32, b32);
      case VK_FORMAT_R32G32B32_UINT:
      case VK_FORMAT_R32G32B32_SINT:            return set(F::Raw,   true,  12u, a32, b32, c32);
      case VK_FORMAT_R32G32B32A32_UINT:
      case VK_FORMAT_R32G32B32A32_SINT:         return set(F::Raw,   true,  16u, a32, b32, c32, d32);

      case VK_FORMAT_A2B10G10R10_UNORM_PACK32:  return set(F::UNorm, false, 4u, a10, b10, c10, d2);
      case VK_FORMAT_A2B10G10R10_SNORM_PACK32:  return set(F::SNorm, false, 4u, a10, b10, c10, d2);
      case VK_FORMAT_A2B10G10R10_UINT_PACK32:   return set(F::Raw,   true,  4u, a10, b10, c10, d2);
      case VK_FORMAT_B10G11R11_UFLOAT_PACK32:   return set(F::UFloat, false, 4u, { 0, 11 }, { 11, 11 }, { 22, 10 });

      default:
        return 0u;
    }
  }


  DxvkMetaGsEmulationObjects::DxvkMetaGsEmulationObjects(DxvkDevice* device)
  : m_device(device) {
    m_layout = m_device->createBuiltInPipelineLayout(0u,
      VK_SHADER_STAGE_COMPUTE_BIT, sizeof(DxvkGsEmulationArgs), 0u, nullptr);

    m_pipeline = m_device->createBuiltInComputePipeline(m_layout,
      util::DxvkBuiltInShaderStage(dxvk_gs_helper, nullptr));
  }


  DxvkMetaGsEmulationObjects::~DxvkMetaGsEmulationObjects() {
    auto vk = m_device->vkd();
    vk->vkDestroyPipeline(vk->device(), m_pipeline, nullptr);
  }


  /**
   * \brief Merges a vertex and a geometry shader
   *
   * The result is a vertex shader that returns one of the vertices that the
   * geometry shader emits, or a compute shader that does the stream output.
   *
   * Works on the code that the DXBC converter emits, before any lowering:
   * inputs and outputs are accessed one component at a time there, and control
   * flow is still structured.
   */
  class DxvkGsMerger {

  public:

    DxvkGsMerger(
            ir::Builder&              builder,
            ir::Builder&              vs,
            ir::Builder&              gs,
      const DxvkIrShaderCreateInfo&   gsInfo,
            DxvkGsEmulationMode       mode)
    : b(builder), m_vs({ vs }), m_gs({ gs }), m_gsInfo(gsInfo),
      m_isCompute(mode == DxvkGsEmulationMode::StreamOutput),
      m_stream(gsInfo.rasterizedStream) { }

    DxvkGsEmulationInfo run() {
      scanGsModes();

      m_mainFn = b.add(ir::Op::Function(ir::ScalarType::eVoid));
      m_entry = b.add(ir::Op::EntryPoint(m_mainFn, m_isCompute
        ? ir::ShaderStage::eCompute : ir::ShaderStage::eVertex));
      b.add(ir::Op::DebugName(m_mainFn, "main"));

      declareState();

      importDeclarations(m_vs, false);
      importDeclarations(m_gs, true);

      if (m_isCompute)
        setupStreamOutput();
      else
        declareCapturedOutputs();

      auto fetchFn = emitFetchFunction();

      importCode(m_vs, false);
      importCode(m_gs, true);

      if (m_isCompute)
        emitComputeMain(fetchFn);
      else
        emitVertexMain(fetchFn);

      return m_info;
    }

  private:

    struct Source {
      ir::Builder& code;

      std::vector<ir::SsaDef> map = { };
      std::vector<ir::SsaDef> fixups = { };
      ir::SsaDef mainFn = { };

      ir::SsaDef lookup(ir::SsaDef def) const {
        return def.getId() < map.size() ? map[def.getId()] : ir::SsaDef();
      }

      void set(ir::SsaDef oldDef, ir::SsaDef newDef) {
        if (oldDef.getId() >= map.size())
          map.resize(std::max<size_t>(oldDef.getId() + 1u, code.getDefCount()));

        map[oldDef.getId()] = newDef;
      }
    };

    struct GsOutput {
      ir::SsaDef  dcl = { };
      ir::Type    type = { };
      uint32_t    key = 0u;
      uint32_t    components = 0u;
      bool        isScalar = false;
    };

    // Component of a geometry shader output that is written to a buffer
    struct XfbOutput {
      uint32_t    key = 0u;
      uint32_t    buffer = 0u;
      uint32_t    offset = 0u;
      uint32_t    slot = 0u;
    };

    struct XfbStream {
      uint32_t    stream = 0u;
      ir::SsaDef  stripPos = { };
      ir::SsaDef  count = { };
      ir::SsaDef  first = { };
      ir::SsaDef  limit = { };

      std::vector<XfbOutput> outputs = { };
    };

    struct VsInput {
      uint32_t    location = 0u;
      uint32_t    componentMask = 0u;
    };

    ir::Builder&  b;

    Source        m_vs;
    Source        m_gs;

    const DxvkIrShaderCreateInfo& m_gsInfo;

    bool          m_isCompute = false;
    int32_t       m_stream = 0;

    DxvkGsEmulationInfo m_info = { };

    ir::SsaDef    m_mainFn = { };
    ir::SsaDef    m_entry = { };

    ir::SsaDef    m_vertexIn = { };
    ir::SsaDef    m_instanceIn = { };
    ir::SsaDef    m_threadIn = { };
    ir::SsaDef    m_dataAddress = { };
    ir::SsaDef    m_xfbAddress = { };
    ir::SsaDef    m_xfbWrite = { };

    // Set up by the main function
    ir::SsaDef    m_corner = { };
    ir::SsaDef    m_primitive = { };
    ir::SsaDef    m_instance = { };
    ir::SsaDef    m_gsInstance = { };

    // Written when fetching vertices
    ir::SsaDef    m_vertexId = { };
    ir::SsaDef    m_primitiveValid = { };
    ir::SsaDef    m_stripStart = { };

    // Used to find the requested vertex of the requested primitive
    ir::SsaDef    m_targetCorner = { };
    ir::SsaDef    m_targetPrimitive = { };
    ir::SsaDef    m_stripBase = { };
    ir::SsaDef    m_stripPos = { };
    ir::SsaDef    m_stripFirst = { };
    ir::SsaDef    m_stripWanted = { };
    ir::SsaDef    m_found = { };

    // Vertex shader outputs for all vertices, vertex shader inputs,
    // and geometry shader outputs. Components are found by their key.
    ir::SsaDef    m_vsOutArray = { };
    ir::SsaDef    m_gsOutArray = { };

    std::map<uint32_t, uint32_t>    m_vsOutSlots;
    std::map<uint32_t, ir::SsaDef>  m_vsInTmps;
    std::map<uint32_t, ir::SsaDef>  m_gsOutTmps;
    std::map<uint32_t, uint32_t>    m_gsOutSlots;

    std::map<uint32_t, uint32_t>    m_fpModes;

    // Last few vertices of all streams
    ir::SsaDef    m_xfbArray = { };

    std::vector<XfbStream>          m_xfbStreams;

    std::vector<VsInput>            m_vsInputs;
    std::vector<GsOutput>           m_gsOutputs;


    // Unique number for an I/O component. Built-ins and
    // regular I/O variables are distinct from each other,
    // and so are the streams of a geometry shader.
    static uint32_t makeKey(const ir::Op& dcl, uint32_t component) {
      uint32_t first = dcl.getFirstLiteralOperandIndex();

      if (dcl.getOpCode() == ir::OpCode::eDclInputBuiltIn
       || dcl.getOpCode() == ir::OpCode::eDclOutputBuiltIn)
        return 0x10000u | (uint32_t(dcl.getOperand(first)) << 8) | component;

      return (uint32_t(dcl.getOperand(first)) << 8) | (uint32_t(dcl.getOperand(first + 1u)) + component);
    }


    static uint32_t makeOutputKey(const ir::Op& dcl, uint32_t component) {
      return (getStream(dcl) << 20) | makeKey(dcl, component);
    }


    static uint32_t getStream(const ir::Op& dcl) {
      uint32_t index = dcl.getFirstLiteralOperandIndex()
        + (dcl.getOpCode() == ir::OpCode::eDclOutputBuiltIn ? 1u : 2u);

      return index < dcl.getOperandCount() ? uint32_t(dcl.getOperand(index)) : 0u;
    }


    static ir::BuiltIn getBuiltIn(const ir::Op& dcl) {
      return ir::BuiltIn(dcl.getOperand(dcl.getFirstLiteralOperandIndex()));
    }


    static uint32_t getComponentCount(const ir::Op& dcl, bool isPerVertexArray) {
      const auto& type = dcl.getType();
      uint32_t dims = type.getArrayDimensions() - (isPerVertexArray ? 1u : 0u);

      if (dims > 1u)
        throw DxvkError("Geometry shader emulation: Unsupported variable type");

      return dims ? type.getArraySize(0u) : type.getBaseType(0u).getVectorSize();
    }


    ir::SsaDef emit(ir::Op op) {
      return op.isDeclarative()
        ? b.add(std::move(op))
        : b.addBefore(m_insert, std::move(op));
    }


    ir::SsaDef u32(uint32_t value) {
      return b.makeConstant(value);
    }


    ir::SsaDef load(ir::SsaDef tmp) {
      return emit(ir::Op::TmpLoad(ir::ScalarType::eU32, tmp));
    }


    void store(ir::SsaDef tmp, ir::SsaDef value) {
      emit(ir::Op::TmpStore(tmp, value));
    }


    ir::SsaDef declareTmp() {
      return b.add(ir::Op::DclTmp(ir::ScalarType::eU32, m_entry));
    }


    // Moves scalars of any type to and from 32-bit integers
    ir::SsaDef toBits(ir::SsaDef value) {
      auto type = b.getOp(value).getType();

      if (!type.isScalarType())
        throw DxvkError("Geometry shader emulation: Unsupported I/O type");

      switch (type.getBaseType(0u).getBaseType()) {
        case ir::ScalarType::eU32:
          return value;

        case ir::ScalarType::eUnknown:
          return emit(ir::Op::ConsumeAs(ir::ScalarType::eU32, value));

        case ir::ScalarType::eI32:
        case ir::ScalarType::eF32:
          return emit(ir::Op::Cast(ir::ScalarType::eU32, value));

        case ir::ScalarType::eMinF10:
        case ir::ScalarType::eMinF16:
        case ir::ScalarType::eF16:
          return emit(ir::Op::Cast(ir::ScalarType::eU32,
            emit(ir::Op::ConvertFtoF(ir::ScalarType::eF32, value))));

        case ir::ScalarType::eMinI16:
        case ir::ScalarType::eI16:
          return emit(ir::Op::Cast(ir::ScalarType::eU32,
            emit(ir::Op::ConvertItoI(ir::ScalarType::eI32, value))));

        case ir::ScalarType::eMinU16:
        case ir::ScalarType::eU16:
          return emit(ir::Op::ConvertItoI(ir::ScalarType::eU32, value));

        case ir::ScalarType::eBool:
          return emit(ir::Op::Select(ir::ScalarType::eU32, value, u32(~0u), u32(0u)));

        default:
          throw DxvkError("Geometry shader emulation: Unsupported I/O type");
      }
    }


    ir::SsaDef fromBits(const ir::Type& type, ir::SsaDef value) {
      if (!type.isScalarType())
        throw DxvkError("Geometry shader emulation: Unsupported I/O type");

      switch (type.getBaseType(0u).getBaseType()) {
        case ir::ScalarType::eU32:
          return value;

        case ir::ScalarType::eUnknown:
          return emit(ir::Op::ConsumeAs(type, value));

        case ir::ScalarType::eI32:
        case ir::ScalarType::eF32:
          return emit(ir::Op::Cast(type, value));

        case ir::ScalarType::eMinF10:
        case ir::ScalarType::eMinF16:
        case ir::ScalarType::eF16:
          return emit(ir::Op::ConvertFtoF(type,
            emit(ir::Op::Cast(ir::ScalarType::eF32, value))));

        case ir::ScalarType::eMinI16:
        case ir::ScalarType::eI16:
          return emit(ir::Op::ConvertItoI(type,
            emit(ir::Op::Cast(ir::ScalarType::eI32, value))));

        case ir::ScalarType::eMinU16:
        case ir::ScalarType::eU16:
          return emit(ir::Op::ConvertItoI(type, value));

        case ir::ScalarType::eBool:
          return emit(ir::Op::INe(ir::ScalarType::eBool, value, u32(0u)));

        default:
          throw DxvkError("Geometry shader emulation: Unsupported I/O type");
      }
    }


    void scanGsModes() {
      auto [a, e] = m_gs.code.getDeclarations();

      uint32_t maxVertices = 0u;

      for (auto op = a; op != e; op++) {
        switch (op->getOpCode()) {
          case ir::OpCode::eSetGsInstances:
            m_info.instances = std::max(1u, uint32_t(op->getOperand(1u)));
            break;

          case ir::OpCode::eSetGsOutputVertices:
            maxVertices = uint32_t(op->getOperand(1u));
            break;

          case ir::OpCode::eSetGsInputPrimitive:
            switch (ir::PrimitiveType(op->getOperand(1u))) {
              case ir::PrimitiveType::ePoints:       m_info.inputVertices = 1u; break;
              case ir::PrimitiveType::eLines:        m_info.inputVertices = 2u; break;
              case ir::PrimitiveType::eTriangles:    m_info.inputVertices = 3u; break;
              case ir::PrimitiveType::eLinesAdj:     m_info.inputVertices = 4u; break;
              case ir::PrimitiveType::eTrianglesAdj: m_info.inputVertices = 6u; break;
              default: throw DxvkError("Geometry shader emulation: Unsupported input primitive");
            }
            break;

          case ir::OpCode::eSetGsOutputPrimitive:
            switch (ir::PrimitiveType(op->getOperand(1u))) {
              case ir::PrimitiveType::ePoints:
                m_info.outputVertices = 1u;
                m_info.outputTopology = VK_PRIMITIVE_TOPOLOGY_POINT_LIST;
                break;

              case ir::PrimitiveType::eLines:
                m_info.outputVertices = 2u;
                m_info.outputTopology = VK_PRIMITIVE_TOPOLOGY_LINE_LIST;
                break;

              case ir::PrimitiveType::eTriangles:
                m_info.outputVertices = 3u;
                m_info.outputTopology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
                break;

              default:
                throw DxvkError("Geometry shader emulation: Unsupported output primitive");
            }
            break;

          default:
            break;
        }
      }

      if (!m_info.inputVertices || !m_info.outputVertices)
        throw DxvkError("Geometry shader emulation: Incomplete geometry shader");

      if (maxVertices >= m_info.outputVertices)
        m_info.maxPrimitives = maxVertices - m_info.outputVertices + 1u;
    }


    void declareState() {
      auto stage = m_isCompute ? ir::ShaderStage::eCompute : ir::ShaderStage::eVertex;

      m_dataAddress = b.add(ir::Op::DclPushData(ir::ScalarType::eU64,
        m_entry, offsetof(DxvkGsEmulationPushData, drawData), stage));
      b.add(ir::Op::DebugName(m_dataAddress, "drawData"));

      if (m_isCompute) {
        b.add(ir::Op::SetCsWorkgroupSize(m_entry, DxvkGsEmulationGroupSize, 1u, 1u));

        m_threadIn = b.add(ir::Op::DclInputBuiltIn(ir::Type(ir::ScalarType::eU32, 3u),
          m_entry, ir::BuiltIn::eGlobalThreadId));

        m_xfbAddress = b.add(ir::Op::DclPushData(ir::ScalarType::eU64,
          m_entry, offsetof(DxvkGsEmulationPushData, xfbData), stage));
        b.add(ir::Op::DebugName(m_xfbAddress, "xfbData"));

        m_xfbWrite = b.add(ir::Op::DclPushData(ir::ScalarType::eU32,
          m_entry, offsetof(DxvkGsEmulationPushData, writeVertices), stage));
        b.add(ir::Op::DebugName(m_xfbWrite, "writeVertices"));
      } else {
        m_vertexIn = b.add(ir::Op::DclInputBuiltIn(ir::ScalarType::eU32, m_entry, ir::BuiltIn::eVertexId));
        m_instanceIn = b.add(ir::Op::DclInputBuiltIn(ir::ScalarType::eU32, m_entry, ir::BuiltIn::eInstanceId));
      }

      for (auto tmp : { &m_corner, &m_primitive, &m_instance, &m_gsInstance, &m_vertexId,
                        &m_primitiveValid, &m_stripStart, &m_targetCorner, &m_targetPrimitive, &m_stripBase,
                        &m_stripPos, &m_stripFirst, &m_stripWanted, &m_found })
        *tmp = declareTmp();
    }


    // Copies an instruction and translates its operands. Operands which
    // refer to instructions further down are resolved later.
    ir::SsaDef copyOp(Source& src, const ir::Op& op) {
      ir::Op newOp(op);
      newOp.setSsaDef(ir::SsaDef());

      bool needsFixup = false;

      for (uint32_t i = 0u; i < op.getFirstLiteralOperandIndex(); i++) {
        auto oldDef = ir::SsaDef(op.getOperand(i));

        if (oldDef) {
          auto newDef = src.lookup(oldDef);
          newOp.setOperand(i, newDef);
          needsFixup |= !newDef;
        }
      }

      auto def = emit(std::move(newOp));
      src.set(op.getDef(), def);

      if (needsFixup)
        src.fixups.push_back(op.getDef());

      return def;
    }


    void importDeclarations(Source& src, bool isGs) {
      m_insert = m_mainFn;

      auto [a, e] = src.code.getDeclarations();

      for (auto iter = a; iter != e; iter++) {
        const auto& op = *iter;

        switch (op.getOpCode()) {
          case ir::OpCode::eEntryPoint:
            src.mainFn = ir::SsaDef(op.getOperand(0u));
            src.set(op.getDef(), m_entry);
            break;

          case ir::OpCode::eSetGsInstances:
          case ir::OpCode::eSetGsInputPrimitive:
          case ir::OpCode::eSetGsOutputVertices:
          case ir::OpCode::eSetGsOutputPrimitive:
          case ir::OpCode::eDclXfb:
            break;

          case ir::OpCode::eSetFpMode: {
            // Both shaders set the same modes unless they use different types
            if (m_fpModes.insert({ uint32_t(op.getType().getBaseType(0u).getBaseType()), 0u }).second)
              copyOp(src, op);
          } break;

          case ir::OpCode::eDclInput:
          case ir::OpCode::eDclInputBuiltIn: {
            if (!isGs)
              handleVsInput(op);
          } break;

          case ir::OpCode::eDclOutput:
          case ir::OpCode::eDclOutputBuiltIn: {
            if (isGs)
              handleGsOutput(src, op);
            else
              handleVsOutput(op);
          } break;

          case ir::OpCode::eDclSampler:
          case ir::OpCode::eDclCbv:
          case ir::OpCode::eDclSrv:
          case ir::OpCode::eDclUav: {
            auto def = copyOp(src, op);

            if (isGs) {
              // Keep the resources of both shaders apart
              ir::Op newOp = b.getOp(def);
              uint32_t index = newOp.getFirstLiteralOperandIndex() + 1u;
              newOp.setOperand(index, uint32_t(newOp.getOperand(index)) + DxvkGsEmulationConverter::GsRegisterOffset);
              b.rewriteOp(def, std::move(newOp));
            }
          } break;

          case ir::OpCode::eSemantic:
          case ir::OpCode::eDebugName:
          case ir::OpCode::eDebugMemberName: {
            // Drop names of anything that has not been declared
            if (src.lookup(ir::SsaDef(op.getOperand(0u))))
              copyOp(src, op);
          } break;

          case ir::OpCode::eDclPushData:
          case ir::OpCode::eDclSpecConstant:
          case ir::OpCode::eDclInputTarget:
          case ir::OpCode::eDclLds:
            throw DxvkError("Geometry shader emulation: Unsupported declaration");

          default:
            copyOp(src, op);
        }
      }

      if (!isGs) {
        // Vertex shader outputs are only known now
        auto type = ir::Type(ir::ScalarType::eU32)
          .addArrayDimension(std::max<uint32_t>(m_vsOutSlots.size(), 1u))
          .addArrayDimension(m_info.inputVertices);

        m_vsOutArray = b.add(ir::Op::DclScratch(type, m_entry));
        b.add(ir::Op::DebugName(m_vsOutArray, "vertices"));
      }
    }


    void handleVsInput(const ir::Op& op) {
      uint32_t count = getComponentCount(op, false);

      for (uint32_t i = 0u; i < count; i++) {
        auto key = makeKey(op, i);

        if (op.getOpCode() == ir::OpCode::eDclInputBuiltIn) {
          switch (getBuiltIn(op)) {
            case ir::BuiltIn::eVertexId:
              m_vsInTmps.insert({ key, m_vertexId });
              break;

            case ir::BuiltIn::eInstanceId:
              m_vsInTmps.insert({ key, m_instance });
              break;

            default:
              throw DxvkError("Geometry shader emulation: Unsupported vertex shader input");
          }
        } else if (m_vsInTmps.find(key) == m_vsInTmps.end()) {
          m_vsInTmps.insert({ key, declareTmp() });

          uint32_t location = key >> 8;
          uint32_t component = key & 0xffu;

          VsInput* input = nullptr;

          for (auto& e : m_vsInputs) {
            if (e.location == location)
              input = &e;
          }

          if (!input) {
            input = &m_vsInputs.emplace_back();
            input->location = location;
          }

          input->componentMask |= 1u << component;
          m_info.attributeMask |= 1u << location;
        }
      }
    }


    void handleVsOutput(const ir::Op& op) {
      uint32_t count = getComponentCount(op, false);

      for (uint32_t i = 0u; i < count; i++)
        m_vsOutSlots.insert({ makeKey(op, i), uint32_t(m_vsOutSlots.size()) });
    }


    void handleGsOutput(Source& src, const ir::Op& op) {
      uint32_t first = op.getFirstLiteralOperandIndex();
      bool isBuiltIn = op.getOpCode() == ir::OpCode::eDclOutputBuiltIn;
      uint32_t streamIndex = first + (isBuiltIn ? 1u : 2u);

      if (!m_isCompute && int32_t(getStream(op)) != m_stream)
        return;

      GsOutput output;
      output.type = op.getType();
      output.key = makeOutputKey(op, 0u);
      output.components = getComponentCount(op, false);
      output.isScalar = op.getType().isScalarType();

      for (uint32_t i = 0u; i < output.components; i++) {
        auto key = makeOutputKey(op, i);

        if (m_gsOutTmps.insert({ key, ir::SsaDef() }).second) {
          m_gsOutTmps[key] = declareTmp();
          m_gsOutSlots.insert({ key, uint32_t(m_gsOutSlots.size()) });
        }
      }

      if (m_isCompute) {
        m_gsOutputs.push_back(output);
        return;
      }

      if (isBuiltIn && getBuiltIn(op) == ir::BuiltIn::ePrimitiveId) {
        output.dcl = b.add(ir::Op::DclOutput(op.getType(), m_entry, DxvkGsEmulationPrimitiveIdLocation, 0u));
        src.set(op.getDef(), output.dcl);

        m_gsOutputs.push_back(output);
        return;
      }

      auto newOp = ir::Op(op.getOpCode(), op.getType())
        .setFlags(op.getFlags())
        .addOperand(m_entry);

      for (uint32_t i = first; i < streamIndex; i++)
        newOp.addOperand(op.getOperand(i));

      output.dcl = b.add(std::move(newOp));
      src.set(op.getDef(), output.dcl);

      m_gsOutputs.push_back(output);
    }


    void declareCapturedOutputs() {
      auto type = ir::Type(ir::ScalarType::eU32)
        .addArrayDimension(std::max<uint32_t>(m_gsOutSlots.size(), 1u));

      m_gsOutArray = b.add(ir::Op::DclScratch(type, m_entry));
      b.add(ir::Op::DebugName(m_gsOutArray, "result"));
    }


    // Splits the address of an I/O access into vertex and component index
    std::pair<ir::SsaDef, ir::SsaDef> resolveAddress(const ir::Type& dclType, ir::SsaDef address, bool isPerVertexArray) {
      ir::SsaDef vertex = { };
      ir::SsaDef component = { };

      bool hasComponent = !dclType.getSubType(0u).isVoidType() && (dclType.isArrayType()
        ? dclType.getArrayDimensions() > (isPerVertexArray ? 1u : 0u) || dclType.getBaseType(0u).isVector()
        : dclType.isVectorType());

      if (!address) {
        if (hasComponent || isPerVertexArray)
          throw DxvkError("Geometry shader emulation: Unsupported I/O access");

        return std::make_pair(vertex, component);
      }

      uint32_t operands = b.getOp(address).getType().getBaseType(0u).getVectorSize();

      if (operands != uint32_t(hasComponent) + uint32_t(isPerVertexArray))
        throw DxvkError("Geometry shader emulation: Unsupported I/O access");

      if (operands == 1u) {
        (isPerVertexArray ? vertex : component) = address;
      } else {
        vertex = extractIndex(address, 0u);
        component = extractIndex(address, 1u);
      }

      return std::make_pair(vertex, component);
    }


    ir::SsaDef extractIndex(ir::SsaDef address, uint32_t index) {
      const auto& op = b.getOp(address);

      if (op.isConstant())
        return u32(uint32_t(op.getOperand(index)));

      if (op.getOpCode() == ir::OpCode::eCompositeConstruct)
        return toBits(ir::SsaDef(op.getOperand(index)));

      return emit(ir::Op::CompositeExtract(ir::ScalarType::eU32, address, u32(index)));
    }


    uint32_t constantComponent(ir::SsaDef component) {
      if (!component)
        return 0u;

      const auto& op = b.getOp(component);

      if (!op.isConstant())
        throw DxvkError("Geometry shader emulation: Dynamic component index");

      return uint32_t(op.getOperand(0u));
    }


    void importCode(Source& src, bool isGs) {
      m_insert = m_mainFn;

      auto [a, e] = src.code.getCode();

      for (auto iter = a; iter != e; iter++) {
        const auto& op = *iter;

        switch (op.getOpCode()) {
          case ir::OpCode::eInputLoad: {
            src.set(op.getDef(), isGs ? emitGsInputLoad(src, op) : emitVsInputLoad(src, op));
          } break;

          case ir::OpCode::eOutputStore: {
            if (isGs)
              emitGsOutputStore(src, op);
            else
              emitVsOutputStore(src, op);
          } break;

          case ir::OpCode::eOutputLoad:
            throw DxvkError("Geometry shader emulation: Unsupported output load");

          case ir::OpCode::eEmitVertex: {
            uint32_t stream = uint32_t(op.getOperand(0u));

            if (m_isCompute)
              emitXfbVertex(stream);
            else if (int32_t(stream) == m_stream)
              emitVertex();
          } break;

          case ir::OpCode::eEmitPrimitive: {
            uint32_t stream = uint32_t(op.getOperand(0u));

            if (m_isCompute)
              emitXfbPrimitive(stream);
            else if (int32_t(stream) == m_stream)
              emitPrimitive();
          } break;

          default:
            copyOp(src, op);
        }
      }

      for (auto def : src.fixups) {
        const auto& oldOp = src.code.getOp(def);
        ir::Op newOp = b.getOp(src.lookup(def));

        for (uint32_t i = 0u; i < oldOp.getFirstLiteralOperandIndex(); i++) {
          auto oldDef = ir::SsaDef(oldOp.getOperand(i));

          if (oldDef) {
            auto newDef = src.lookup(oldDef);

            if (!newDef)
              throw DxvkError("Geometry shader emulation: Unresolved operand");

            newOp.setOperand(i, newDef);
          }
        }

        b.rewriteOp(src.lookup(def), std::move(newOp));
      }
    }


    ir::SsaDef translate(Source& src, const ir::Op& op, uint32_t index) {
      auto oldDef = ir::SsaDef(op.getOperand(index));

      if (!oldDef)
        return oldDef;

      auto newDef = src.lookup(oldDef);

      if (!newDef)
        throw DxvkError("Geometry shader emulation: Unresolved operand");

      return newDef;
    }


    ir::SsaDef emitVsInputLoad(Source& src, const ir::Op& op) {
      const auto& dcl = src.code.getOpForOperand(op, 0u);
      auto [vertex, component] = resolveAddress(dcl.getType(), translate(src, op, 1u), false);

      auto tmp = m_vsInTmps.find(makeKey(dcl, constantComponent(component)));

      if (tmp == m_vsInTmps.end())
        throw DxvkError("Geometry shader emulation: Unknown vertex shader input");

      return fromBits(op.getType(), load(tmp->second));
    }


    void emitVsOutputStore(Source& src, const ir::Op& op) {
      const auto& dcl = src.code.getOpForOperand(op, 0u);
      auto [vertex, component] = resolveAddress(dcl.getType(), translate(src, op, 1u), false);

      auto slot = m_vsOutSlots.at(makeKey(dcl, constantComponent(component)));
      auto address = emit(ir::Op::CompositeConstruct(
        ir::Type(ir::ScalarType::eU32, 2u), load(m_corner), u32(slot)));

      emit(ir::Op::ScratchStore(m_vsOutArray, address, toBits(translate(src, op, 2u))));
    }


    ir::SsaDef emitGsInputLoad(Source& src, const ir::Op& op) {
      const auto& dcl = src.code.getOpForOperand(op, 0u);

      if (dcl.getOpCode() == ir::OpCode::eDclInputBuiltIn) {
        switch (getBuiltIn(dcl)) {
          case ir::BuiltIn::eGsVertexCountIn:
            return u32(m_info.inputVertices);

          case ir::BuiltIn::eGsInstanceId:
            return fromBits(op.getType(), load(m_gsInstance));

          case ir::BuiltIn::ePrimitiveId:
            return fromBits(op.getType(), load(m_primitive));

          default:
            break;
        }
      }

      auto [vertex, component] = resolveAddress(dcl.getType(), translate(src, op, 1u), true);
      auto slot = m_vsOutSlots.find(makeKey(dcl, constantComponent(component)));

      // The vertex shader may not write everything the geometry shader reads
      if (slot == m_vsOutSlots.end())
        return fromBits(op.getType(), u32(0u));

      vertex = toBits(vertex);

      if (!b.getOp(vertex).isConstant()) {
        vertex = emit(ir::Op::UMin(ir::ScalarType::eU32, vertex, u32(m_info.inputVertices - 1u)));
      } else if (uint32_t(b.getOp(vertex).getOperand(0u)) >= m_info.inputVertices) {
        return fromBits(op.getType(), u32(0u));
      }

      auto address = emit(ir::Op::CompositeConstruct(
        ir::Type(ir::ScalarType::eU32, 2u), vertex, u32(slot->second)));

      return fromBits(op.getType(), emit(ir::Op::ScratchLoad(
        ir::ScalarType::eU32, m_vsOutArray, address)));
    }


    void emitGsOutputStore(Source& src, const ir::Op& op) {
      const auto& dcl = src.code.getOpForOperand(op, 0u);
      auto [vertex, component] = resolveAddress(dcl.getType(), translate(src, op, 1u), false);

      auto tmp = m_gsOutTmps.find(makeOutputKey(dcl, constantComponent(component)));

      // Goes to a stream that is not rasterized
      if (tmp == m_gsOutTmps.end())
        return;

      store(tmp->second, toBits(translate(src, op, 2u)));
    }


    // Layer and viewport index are taken from the first vertex of a primitive
    static bool isPerPrimitive(uint32_t key) {
      uint32_t variable = (key & 0xfffffu) >> 8;

      return variable == (0x100u | uint32_t(ir::BuiltIn::eLayerIndex))
          || variable == (0x100u | uint32_t(ir::BuiltIn::eViewportIndex));
    }


    // Finds the vertices of the requested primitive in the current strip. If
    // the primitive number is less than zero, the primitive has been found.
    void updateStrip() {
      const auto type = ir::ScalarType::eU32;

      auto first = emit(ir::Op::ISub(type, load(m_targetPrimitive), load(m_stripBase)));
      auto corner = load(m_targetCorner);

      if (m_info.outputVertices == 3u) {
        // Odd triangles of a strip have the opposite winding order. Keep
        // the first vertex in place since it provides flat attributes.
        auto isOdd = emit(ir::Op::INe(ir::ScalarType::eBool,
          emit(ir::Op::IAnd(type, first, u32(1u))), u32(0u)));
        auto swap = emit(ir::Op::BAnd(ir::ScalarType::eBool, isOdd,
          emit(ir::Op::INe(ir::ScalarType::eBool, corner, u32(0u)))));

        corner = emit(ir::Op::Select(type, swap,
          emit(ir::Op::ISub(type, u32(3u), corner)), corner));
      }

      store(m_stripFirst, first);
      store(m_stripWanted, emit(ir::Op::IAdd(type, first, corner)));
    }


    void captureOutputs(ir::SsaDef pos, ir::SsaDef wanted, ir::SsaDef pending, bool perPrimitive) {
      bool any = false;

      for (const auto& e : m_gsOutTmps)
        any |= isPerPrimitive(e.first) == perPrimitive;

      if (!any)
        return;

      auto cond = emit(ir::Op::BAnd(ir::ScalarType::eBool, pending,
        emit(ir::Op::IEq(ir::ScalarType::eBool, pos, load(wanted)))));

      auto ifDef = emit(ir::Op::ScopedIf(ir::SsaDef(), cond));

      for (const auto& e : m_gsOutTmps) {
        if (isPerPrimitive(e.first) == perPrimitive)
          emit(ir::Op::ScratchStore(m_gsOutArray, u32(m_gsOutSlots.at(e.first)), load(e.second)));
      }

      auto endDef = emit(ir::Op::ScopedEndIf(ifDef));
      b.rewriteOp(ifDef, ir::Op::ScopedIf(endDef, cond));
    }


    void emitVertex() {
      const auto type = ir::ScalarType::eU32;

      auto pos = load(m_stripPos);
      auto pending = emit(ir::Op::IEq(ir::ScalarType::eBool, load(m_found), u32(0u)));

      captureOutputs(pos, m_stripWanted, pending, false);
      captureOutputs(pos, m_stripFirst, pending, true);

      auto isLast = emit(ir::Op::IEq(ir::ScalarType::eBool, pos,
        emit(ir::Op::IAdd(type, load(m_stripFirst), u32(m_info.outputVertices - 1u)))));

      store(m_found, emit(ir::Op::Select(type,
        emit(ir::Op::BAnd(ir::ScalarType::eBool, pending, isLast)), u32(1u), load(m_found))));
      store(m_stripPos, emit(ir::Op::IAdd(type, pos, u32(1u))));
    }


    void emitPrimitive() {
      const auto type = ir::ScalarType::eU32;

      auto pos = load(m_stripPos);
      auto rest = u32(m_info.outputVertices - 1u);

      auto count = emit(ir::Op::Select(type,
        emit(ir::Op::UGe(ir::ScalarType::eBool, pos, rest)),
        emit(ir::Op::ISub(type, pos, rest)), u32(0u)));

      store(m_stripBase, emit(ir::Op::IAdd(type, load(m_stripBase), count)));
      store(m_stripPos, u32(0u));
      updateStrip();
    }


    template<typename Proc>
    void emitIf(ir::SsaDef cond, const Proc& proc) {
      auto ifDef = emit(ir::Op::ScopedIf(ir::SsaDef(), cond));
      proc();
      auto endDef = emit(ir::Op::ScopedEndIf(ifDef));
      b.rewriteOp(ifDef, ir::Op::ScopedIf(endDef, cond));
    }


    // Matches stream output declarations with geometry shader outputs
    void setupStreamOutput() {
      struct Output {
        std::string name;
        uint32_t    index = 0u;
        uint32_t    stream = 0u;
        uint32_t    key = 0u;
        uint32_t    components = 0u;
      };

      std::vector<Output> outputs;

      auto [a, e] = m_gs.code.getDeclarations();

      for (auto iter = a; iter != e; iter++) {
        if (iter->getOpCode() != ir::OpCode::eSemantic)
          continue;

        const auto& dcl = m_gs.code.getOpForOperand(*iter, 0u);

        if (dcl.getOpCode() != ir::OpCode::eDclOutput
         && dcl.getOpCode() != ir::OpCode::eDclOutputBuiltIn)
          continue;

        auto& output = outputs.emplace_back();
        output.name = iter->getLiteralString(iter->getFirstLiteralOperandIndex() + 1u);
        output.index = uint32_t(iter->getOperand(iter->getFirstLiteralOperandIndex()));
        output.stream = getStream(dcl);
        output.key = makeOutputKey(dcl, 0u);
        output.components = getComponentCount(dcl, false);
      }

      for (const auto& entry : m_gsInfo.xfbEntries) {
        // One semantic may consist of multiple variables with different types
        uint32_t first = ~0u;

        for (const auto& output : outputs) {
          if (matchesXfbEntry(output, entry))
            first = std::min(first, output.key);
        }

        uint32_t offset = entry.offset;

        for (uint32_t i = 0u; i < 4u; i++) {
          if (!(entry.componentMask & (1u << i)))
            continue;

          for (const auto& output : outputs) {
            if (matchesXfbEntry(output, entry) && first + i >= output.key && first + i < output.key + output.components)
              addXfbOutput(entry, first + i, offset);
          }

          offset += sizeof(uint32_t);
        }
      }

      m_info.streamCount = m_xfbStreams.size();

      uint32_t slots = 0u;

      for (size_t i = 0u; i < m_xfbStreams.size(); i++) {
        auto& stream = m_xfbStreams[i];
        stream.stripPos = declareTmp();
        stream.count = declareTmp();
        stream.first = declareTmp();
        stream.limit = declareTmp();

        for (auto& output : stream.outputs) {
          output.slot = slots++;
          m_info.bufferStreams.at(output.buffer) = i;
        }

        m_info.streams.at(i) = stream.stream;
      }

      auto type = ir::Type(ir::ScalarType::eU32)
        .addArrayDimension(std::max(slots, 1u))
        .addArrayDimension(m_info.outputVertices);

      m_xfbArray = b.add(ir::Op::DclScratch(type, m_entry));
      b.add(ir::Op::DebugName(m_xfbArray, "strip"));

      countFixedPrimitives();
    }


    template<typename T>
    static bool matchesXfbEntry(const T& output, const ir::IoXfbInfo& entry) {
      return output.stream == entry.stream
          && output.index == entry.semanticIndex
          && dxbc_spv::util::compareCaseInsensitive(output.name.c_str(), entry.semanticName.c_str());
    }


    void addXfbOutput(const ir::IoXfbInfo& entry, uint32_t key, uint32_t offset) {
      XfbStream* stream = nullptr;

      for (auto& e : m_xfbStreams) {
        if (e.stream == entry.stream)
          stream = &e;
      }

      if (!stream) {
        stream = &m_xfbStreams.emplace_back();
        stream->stream = entry.stream;
      }

      auto& output = stream->outputs.emplace_back();
      output.key = key;
      output.buffer = entry.buffer;
      output.offset = offset;

      m_info.bufferStrides.at(entry.buffer) = entry.stride;
    }


    // Without any control flow, the number of primitives is known
    void countFixedPrimitives() {
      std::array<uint32_t, MaxNumXfbStreams> pos = { };
      std::array<uint32_t, MaxNumXfbStreams> count = { };

      uint32_t functions = 0u;

      auto [a, e] = m_gs.code.getCode();

      for (auto iter = a; iter != e; iter++) {
        switch (iter->getOpCode()) {
          case ir::OpCode::eFunction:
            if (functions++)
              return;
            break;

          case ir::OpCode::eFunctionCall:
          case ir::OpCode::eScopedIf:
          case ir::OpCode::eScopedLoop:
          case ir::OpCode::eScopedSwitch:
          case ir::OpCode::eLabel:
            return;

          case ir::OpCode::eEmitVertex: {
            uint32_t stream = uint32_t(iter->getOperand(0u));

            if (++pos.at(stream) >= m_info.outputVertices)
              count.at(stream) += 1u;
          } break;

          case ir::OpCode::eEmitPrimitive:
            pos.at(uint32_t(iter->getOperand(0u))) = 0u;
            break;

          default:
            break;
        }
      }

      m_info.hasFixedPrimitives = true;

      for (uint32_t i = 0u; i < m_info.streamCount; i++)
        m_info.fixedPrimitives.at(i) = count.at(m_info.streams.at(i));
    }


    XfbStream* findXfbStream(uint32_t stream) {
      for (auto& e : m_xfbStreams) {
        if (e.stream == stream)
          return &e;
      }

      return nullptr;
    }


    // Pointer to the stream output data as an array of the given type
    ir::SsaDef xfbPointer(ir::ScalarType type) {
      auto size = type == ir::ScalarType::eU64 ? 8u : 4u;

      return emit(ir::Op::Pointer(ir::Type(type).addArrayDimension(sizeof(DxvkGsEmulationXfbData) / size),
        emit(ir::Op::PushDataLoad(ir::ScalarType::eU64, m_xfbAddress, ir::SsaDef())), ir::UavFlag::eReadOnly));
    }


    ir::SsaDef xfbDword(size_t byteOffset) {
      return loadMemory(ir::ScalarType::eU32, xfbPointer(ir::ScalarType::eU32), u32(byteOffset / 4u));
    }


    ir::SsaDef xfbQword(size_t byteOffset) {
      return loadMemory(ir::ScalarType::eU64, xfbPointer(ir::ScalarType::eU64), u32(byteOffset / 8u));
    }


    ir::SsaDef bufferPointer(ir::SsaDef address, ir::UavFlags flags) {
      return emit(ir::Op::Pointer(ir::Type(ir::ScalarType::eU32).addArrayDimension(0u), address, flags));
    }


    void emitXfbVertex(uint32_t streamIndex) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      auto stream = findXfbStream(streamIndex);

      if (!stream)
        return;

      // Keep as many vertices as there are in a primitive
      auto size = u32(m_info.outputVertices);
      auto pos = load(stream->stripPos);
      auto row = emit(ir::Op::UMod(type, pos, size));

      auto address = [&] (ir::SsaDef rowIndex, uint32_t slot) {
        return emit(ir::Op::CompositeConstruct(ir::Type(type, 2u), rowIndex, u32(slot)));
      };

      for (const auto& output : stream->outputs)
        emit(ir::Op::ScratchStore(m_xfbArray, address(row, output.slot), load(m_gsOutTmps.at(output.key))));

      auto rest = u32(m_info.outputVertices - 1u);

      emitIf(emit(ir::Op::UGe(boolean, pos, rest)), [&] {
        auto count = load(stream->count);
        auto primitive = emit(ir::Op::IAdd(type, load(stream->first), count));

        store(stream->count, emit(ir::Op::IAdd(type, count, u32(1u))));

        emitIf(emit(ir::Op::ULt(boolean, primitive, load(stream->limit))), [&] {
          auto first = emit(ir::Op::ISub(type, pos, rest));
          auto isOdd = emit(ir::Op::INe(boolean, emit(ir::Op::IAnd(type, first, u32(1u))), u32(0u)));
          auto firstVertex = emit(ir::Op::IMul(type, primitive, size));

          for (uint32_t i = 0u; i < MaxNumXfbBuffers; i++) {
            bool isUsed = false;

            for (const auto& output : stream->outputs)
              isUsed |= output.buffer == i;

            if (!isUsed)
              continue;

            size_t base = offsetof(DxvkGsEmulationXfbData, buffers) + i * sizeof(DxvkGsEmulationXfbBuffer);

            emitIf(emit(ir::Op::INe(boolean, xfbDword(base + offsetof(DxvkGsEmulationXfbBuffer, size)), u32(0u))), [&] {
              auto pointer = bufferPointer(xfbQword(base + offsetof(DxvkGsEmulationXfbBuffer, address)), ir::UavFlag::eWriteOnly);
              auto offset = xfbDword(base + offsetof(DxvkGsEmulationXfbBuffer, offset));
              auto stride = xfbDword(base + offsetof(DxvkGsEmulationXfbBuffer, stride));

              for (uint32_t c = 0u; c < m_info.outputVertices; c++) {
                // Odd triangles of a strip have the opposite winding order
                auto corner = u32(c);

                if (m_info.outputVertices == 3u && c)
                  corner = emit(ir::Op::Select(type, isOdd, u32(3u - c), corner));

                auto cornerRow = emit(ir::Op::UMod(type, emit(ir::Op::IAdd(type, first, corner)), size));
                auto vertexOffset = emit(ir::Op::IAdd(type, offset, emit(ir::Op::IMul(type,
                  emit(ir::Op::IAdd(type, firstVertex, u32(c))), stride))));

                for (const auto& output : stream->outputs) {
                  if (output.buffer != i)
                    continue;

                  auto value = emit(ir::Op::ScratchLoad(type, m_xfbArray, address(cornerRow, output.slot)));
                  auto index = emit(ir::Op::UShr(type, emit(ir::Op::IAdd(type, vertexOffset, u32(output.offset))), u32(2u)));
                  emit(ir::Op::MemoryStore(pointer, index, value, sizeof(uint32_t)));
                }
              }
            });
          }
        });
      });

      store(stream->stripPos, emit(ir::Op::IAdd(type, pos, u32(1u))));
    }


    void emitXfbPrimitive(uint32_t streamIndex) {
      if (auto stream = findXfbStream(streamIndex))
        store(stream->stripPos, u32(0u));
    }


    // Computes the number of an input vertex within the draw
    ir::SsaDef emitVertexNumber(ir::SsaDef p, ir::SsaDef i, ir::SsaDef isStrip, ir::SsaDef primitiveCount) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      auto list = emit(ir::Op::IAdd(type, emit(ir::Op::IMul(type, p, u32(m_info.inputVertices))), i));

      if (m_info.inputVertices == 1u)
        return m_isCompute ? emitPointNumber(p, isStrip) : list;

      ir::SsaDef strip = { };

      auto isOdd = emit(ir::Op::INe(boolean, emit(ir::Op::IAnd(type,
        emit(ir::Op::ISub(type, p, load(m_stripStart))), u32(1u))), u32(0u)));

      if (m_info.inputVertices == 3u) {
        auto swap = emit(ir::Op::BAnd(boolean, isOdd, emit(ir::Op::INe(boolean, i, u32(0u)))));
        strip = emit(ir::Op::IAdd(type, p, emit(ir::Op::Select(type,
          swap, emit(ir::Op::ISub(type, u32(3u), i)), i))));
      } else if (m_info.inputVertices == 6u) {
        // Every other vertex is an adjacent one. The triangles before and
        // after share an edge, so their vertices are adjacent there.
        auto base = emit(ir::Op::IMul(type, p, u32(2u)));
        auto isFirst = emit(ir::Op::IEq(boolean, p, u32(0u)));
        auto isLast = emit(ir::Op::UGe(boolean, emit(ir::Op::IAdd(type, p, u32(1u))), primitiveCount));

        auto prev = emit(ir::Op::Select(type, isFirst, u32(1u),
          emit(ir::Op::ISub(type, base, u32(2u)))));
        auto next = emit(ir::Op::IAdd(type, base,
          emit(ir::Op::Select(type, isLast, u32(5u), u32(6u)))));
        auto b2 = emit(ir::Op::IAdd(type, base, u32(2u)));
        auto b3 = emit(ir::Op::IAdd(type, base, u32(3u)));
        auto b4 = emit(ir::Op::IAdd(type, base, u32(4u)));

        std::array<std::pair<ir::SsaDef, ir::SsaDef>, 6u> order = {{
          { base, base }, { prev, b3   }, { b2, b4 },
          { next, next }, { b4,   b2   }, { b3, prev },
        }};

        strip = base;

        for (uint32_t n = 1u; n < order.size(); n++) {
          strip = emit(ir::Op::Select(type, emit(ir::Op::IEq(boolean, i, u32(n))),
            emit(ir::Op::Select(type, isOdd, order[n].second, order[n].first)), strip));
        }
      } else {
        strip = emit(ir::Op::IAdd(type, p, i));
      }

      return emit(ir::Op::Select(type, isStrip, strip, list));
    }


    // Stream output without a geometry shader writes all vertices of a
    // primitive, but treats these as individual points.
    ir::SsaDef emitPointNumber(ir::SsaDef p, ir::SsaDef isStrip) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      auto size = xfbDword(offsetof(DxvkGsEmulationXfbData, pointsPerPrimitive));
      auto primitive = emit(ir::Op::UDiv(type, p, size));
      auto corner = emit(ir::Op::UMod(type, p, size));

      auto swap = emit(ir::Op::INe(boolean, emit(ir::Op::IAnd(type,
        emit(ir::Op::ISub(type, primitive, load(m_stripStart))), u32(1u))), u32(0u)));
      swap = emit(ir::Op::BAnd(boolean, swap, emit(ir::Op::IEq(boolean, size, u32(3u)))));
      swap = emit(ir::Op::BAnd(boolean, swap, emit(ir::Op::INe(boolean, corner, u32(0u)))));

      auto strip = emit(ir::Op::IAdd(type, primitive, emit(ir::Op::Select(type, swap,
        emit(ir::Op::ISub(type, u32(3u), corner)), corner))));

      return emit(ir::Op::Select(type, isStrip, strip, p));
    }


    ir::SsaDef loadMemory(const ir::Type& type, ir::SsaDef pointer, ir::SsaDef index) {
      return emit(ir::Op::MemoryLoad(type, pointer, index, type.byteSize()));
    }


    ir::SsaDef drawDword(size_t byteOffset) {
      return loadMemory(ir::ScalarType::eU32, drawPointer(ir::ScalarType::eU32), u32(byteOffset / 4u));
    }


    ir::SsaDef drawQword(size_t byteOffset) {
      return loadMemory(ir::ScalarType::eU64, drawPointer(ir::ScalarType::eU64), u32(byteOffset / 8u));
    }


    // Pointer to the draw data as an array of the given type
    ir::SsaDef drawPointer(ir::ScalarType type) {
      auto size = type == ir::ScalarType::eU64 ? 8u : 4u;

      return emit(ir::Op::Pointer(ir::Type(type).addArrayDimension(sizeof(DxvkGsEmulationData) / size),
        emit(ir::Op::PushDataLoad(ir::ScalarType::eU64, m_dataAddress, ir::SsaDef())), ir::UavFlag::eReadOnly));
    }


    // Loads the index of a vertex, and checks whether it starts a new strip.
    // Draws without an index buffer set the limit to zero, so that they read
    // the first dword of the buffer.
    std::pair<ir::SsaDef, ir::SsaDef> loadIndex(ir::SsaDef number) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      auto first = drawDword(offsetof(DxvkGsEmulationData, firstIndex));
      auto position = emit(ir::Op::IAdd(type, first, number));

      auto indexType = drawDword(offsetof(DxvkGsEmulationData, indexType));
      auto isIndexed = emit(ir::Op::INe(boolean, indexType, u32(0u)));
      auto isShort = emit(ir::Op::IEq(boolean, indexType, u32(1u)));
      auto isInBounds = emit(ir::Op::ULt(boolean, position, drawDword(offsetof(DxvkGsEmulationData, indexLimit))));

      auto element = emit(ir::Op::IAdd(type, position, drawDword(offsetof(DxvkGsEmulationData, indexBias))));
      auto indexDword = emit(ir::Op::Select(type, isInBounds,
        emit(ir::Op::Select(type, isShort, emit(ir::Op::UShr(type, element, u32(1u))), element)), u32(0u)));

      auto index = loadMemory(type, bufferPointer(
        drawQword(offsetof(DxvkGsEmulationData, indexAddress)), ir::UavFlag::eReadOnly), indexDword);

      index = emit(ir::Op::Select(type, isShort,
        emit(ir::Op::UBitExtract(type, index,
          emit(ir::Op::IShl(type, emit(ir::Op::IAnd(type, element, u32(1u))), u32(4u))), u32(16u))), index));
      index = emit(ir::Op::Select(type, isInBounds, index, u32(0u)));

      auto isRestart = emit(ir::Op::IEq(boolean, index,
        emit(ir::Op::Select(type, isShort, u32(0xffffu), u32(0xffffffffu)))));
      isRestart = emit(ir::Op::BAnd(boolean, isRestart, emit(ir::Op::BAnd(boolean, isIndexed,
        emit(ir::Op::INe(boolean, drawDword(offsetof(DxvkGsEmulationData, primitiveRestart)), u32(0u)))))));

      return std::make_pair(index, isRestart);
    }


    // Finds out whether the primitive contains the restart index, in which
    // case it does not exist, and where the current strip starts. The latter
    // matters because the winding order of its triangles alternates.
    void emitPrimitiveRestart() {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      store(m_primitiveValid, u32(1u));
      store(m_stripStart, u32(0u));

      bool isPoint = m_isCompute && m_info.inputVertices == 1u;

      if (m_info.inputVertices != 3u && !isPoint)
        return;

      auto hasRestart = emit(ir::Op::INe(boolean, drawDword(offsetof(DxvkGsEmulationData, primitiveRestart)), u32(0u)));

      emitIf(hasRestart, [&] {
        auto size = u32(m_info.inputVertices);
        auto first = load(m_primitive);

        if (isPoint) {
          size = xfbDword(offsetof(DxvkGsEmulationXfbData, pointsPerPrimitive));
          first = emit(ir::Op::UDiv(type, first, size));
        }

        for (uint32_t i = 0u; i < 3u; i++) {
          auto isRestart = loadIndex(emit(ir::Op::IAdd(type, first, u32(i)))).second;
          isRestart = emit(ir::Op::BAnd(boolean, isRestart, emit(ir::Op::ULt(boolean, u32(i), size))));
          store(m_primitiveValid, emit(ir::Op::Select(type, isRestart, u32(0u), load(m_primitiveValid))));
        }

        store(m_stripStart, first);

        auto loop = emit(ir::Op::ScopedLoop(ir::SsaDef()));

        emitIf(emit(ir::Op::IEq(boolean, load(m_stripStart), u32(0u))), [&] {
          emit(ir::Op::ScopedLoopBreak(loop));
        });

        auto prev = emit(ir::Op::ISub(type, load(m_stripStart), u32(1u)));

        emitIf(loadIndex(prev).second, [&] {
          emit(ir::Op::ScopedLoopBreak(loop));
        });

        store(m_stripStart, prev);

        auto endLoop = emit(ir::Op::ScopedEndLoop(loop));
        b.rewriteOp(loop, ir::Op::ScopedLoop(endLoop));
      });
    }


    ir::SsaDef emitFetchFunction() {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      m_insert = m_mainFn;

      auto function = emit(ir::Op::Function(ir::ScalarType::eVoid));
      b.add(ir::Op::DebugName(function, "fetch"));

      auto dword = [&] (size_t byteOffset) { return drawDword(byteOffset); };
      auto qword = [&] (size_t byteOffset) { return drawQword(byteOffset); };

      // Compute vertex number and load the index
      auto isStrip = emit(ir::Op::INe(boolean, dword(offsetof(DxvkGsEmulationData, isStrip)), u32(0u)));
      auto number = emitVertexNumber(load(m_primitive), load(m_corner), isStrip,
        dword(offsetof(DxvkGsEmulationData, primitiveCount)));

      auto position = emit(ir::Op::IAdd(type, dword(offsetof(DxvkGsEmulationData, firstIndex)), number));
      auto isIndexed = emit(ir::Op::INe(boolean, dword(offsetof(DxvkGsEmulationData, indexType)), u32(0u)));

      auto [index, isRestart] = loadIndex(number);
      store(m_primitiveValid, emit(ir::Op::Select(type, isRestart, u32(0u), load(m_primitiveValid))));

      // As opposed to Vulkan, the vertex ID does not include any offsets
      store(m_vertexId, emit(ir::Op::Select(type, isIndexed, index, number)));

      auto vertexIndex = emit(ir::Op::Select(type, isIndexed,
        emit(ir::Op::IAdd(type, index, dword(offsetof(DxvkGsEmulationData, vertexOffset)))), position));

      auto instance = load(m_instance);
      auto firstInstance = dword(offsetof(DxvkGsEmulationData, firstInstance));

      for (const auto& input : m_vsInputs) {
        size_t base = offsetof(DxvkGsEmulationData, attributes) + input.location * sizeof(DxvkGsEmulationAttribute);

        auto pointer = bufferPointer(qword(base + offsetof(DxvkGsEmulationAttribute, address)), ir::UavFlag::eReadOnly);
        auto elementCount = dword(base + offsetof(DxvkGsEmulationAttribute, elementCount));
        auto stride = dword(base + offsetof(DxvkGsEmulationAttribute, stride));
        auto rate = dword(base + offsetof(DxvkGsEmulationAttribute, rate));
        auto format = dword(base + offsetof(DxvkGsEmulationAttribute, format));
        auto bitOffsets = dword(base + offsetof(DxvkGsEmulationAttribute, bitOffsets));
        auto bitCounts = dword(base + offsetof(DxvkGsEmulationAttribute, bitCounts));

        // A divisor of zero repeats the first element for all instances
        auto divisor = emit(ir::Op::IAnd(type, rate, u32(~DxvkGsEmulationAttribute::InstanceRate)));
        auto hasDivisor = emit(ir::Op::INe(boolean, divisor, u32(0u)));
        auto step = emit(ir::Op::Select(type, hasDivisor, emit(ir::Op::UDiv(type, instance,
          emit(ir::Op::Select(type, hasDivisor, divisor, u32(1u))))), u32(0u)));

        auto elementIndex = emit(ir::Op::Select(type,
          emit(ir::Op::INe(boolean, rate, u32(0u))),
          emit(ir::Op::IAdd(type, firstInstance, step)), vertexIndex));

        auto isValid = emit(ir::Op::ULt(boolean, elementIndex, elementCount));
        auto elementOffset = emit(ir::Op::IMul(type, elementIndex, stride));

        auto encoding = emit(ir::Op::IAnd(type, format, u32(0xffu)));
        auto isInteger = emit(ir::Op::INe(boolean, emit(ir::Op::IAnd(type, format,
          u32(uint32_t(DxvkGsEmulationFormat::IntegerBit)))), u32(0u)));

        for (uint32_t c = 0u; c < 4u; c++) {
          if (!(input.componentMask & (1u << c)))
            continue;

          auto bitOffset = emit(ir::Op::UBitExtract(type, bitOffsets, u32(8u * c), u32(8u)));
          auto bitCount = emit(ir::Op::UBitExtract(type, bitCounts, u32(8u * c), u32(8u)));

          auto byteOffset = emit(ir::Op::IAdd(type, elementOffset, emit(ir::Op::UShr(type, bitOffset, u32(3u)))));
          auto dwordIndex = emit(ir::Op::Select(type, isValid, emit(ir::Op::UShr(type, byteOffset, u32(2u))), u32(0u)));
          auto shift = emit(ir::Op::IAdd(type,
            emit(ir::Op::IShl(type, emit(ir::Op::IAnd(type, byteOffset, u32(3u))), u32(3u))),
            emit(ir::Op::IAnd(type, bitOffset, u32(7u)))));

          auto bits = loadMemory(type, pointer, dwordIndex);
          auto value = emitDecode(bits, shift, bitCount, encoding);

          auto missing = c == 3u
            ? emit(ir::Op::Select(type, isInteger, u32(1u), u32(0x3f800000u)))
            : u32(0u);

          value = emit(ir::Op::Select(type, isValid, value, u32(0u)));
          value = emit(ir::Op::Select(type, emit(ir::Op::IEq(boolean, bitCount, u32(0u))), missing, value));

          store(m_vsInTmps.at((input.location << 8) | c), value);
        }
      }

      emit(ir::Op::Return());
      emit(ir::Op::FunctionEnd());
      return function;
    }


    // Extracts and converts one component of a vertex attribute
    ir::SsaDef emitDecode(ir::SsaDef bits, ir::SsaDef shift, ir::SsaDef count, ir::SsaDef encoding) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;
      const auto f32 = ir::ScalarType::eF32;

      auto uintValue = emit(ir::Op::UBitExtract(type, bits, shift, count));
      auto sintValue = emit(ir::Op::SBitExtract(ir::ScalarType::eI32,
        emit(ir::Op::Cast(ir::ScalarType::eI32, bits)), shift, count));

      auto uintFloat = emit(ir::Op::ConvertItoF(f32, uintValue));
      auto sintFloat = emit(ir::Op::ConvertItoF(f32, sintValue));

      // Normalized components have no more than 16 bits
      auto smallCount = emit(ir::Op::UMin(type, count, u32(16u)));
      auto uintMax = emit(ir::Op::ISub(type, emit(ir::Op::IShl(type, u32(1u), smallCount)), u32(1u)));
      auto sintMax = emit(ir::Op::UShr(type, uintMax, u32(1u)));

      auto normalize = [&] (ir::SsaDef value, ir::SsaDef max) {
        auto divisor = emit(ir::Op::ConvertItoF(f32, emit(ir::Op::Select(type,
          emit(ir::Op::IEq(boolean, max, u32(0u))), u32(1u), max))));
        return emit(ir::Op::FDiv(f32, value, divisor));
      };

      auto unorm = normalize(uintFloat, uintMax);
      auto snorm = emit(ir::Op::FMax(f32, normalize(sintFloat, sintMax), b.makeConstant(-1.0f)));

      // Small floats are half floats without a sign and with fewer mantissa bits
      auto unpackHalf = [&] (ir::SsaDef value) {
        return emit(ir::Op::CompositeExtract(f32,
          emit(ir::Op::ConvertPackedF16toF32(ir::BasicType(f32, 2u), value)), u32(0u)));
      };

      auto half = unpackHalf(uintValue);
      auto ufloat = unpackHalf(emit(ir::Op::IShl(type, uintValue,
        emit(ir::Op::ISub(type, u32(15u), emit(ir::Op::UMin(type, count, u32(15u))))))));

      std::array<std::pair<DxvkGsEmulationFormat, ir::SsaDef>, 7u> cases = {{
        { DxvkGsEmulationFormat::SInt,    sintValue },
        { DxvkGsEmulationFormat::UNorm,   unorm     },
        { DxvkGsEmulationFormat::SNorm,   snorm     },
        { DxvkGsEmulationFormat::UScaled, uintFloat },
        { DxvkGsEmulationFormat::SScaled, sintFloat },
        { DxvkGsEmulationFormat::Float,   half      },
        { DxvkGsEmulationFormat::UFloat,  ufloat    },
      }};

      auto result = uintValue;

      for (const auto& e : cases) {
        result = emit(ir::Op::Select(type,
          emit(ir::Op::IEq(boolean, encoding, u32(uint32_t(e.first)))),
          emit(ir::Op::Cast(type, e.second)), result));
      }

      return result;
    }


    void emitVertexMain(ir::SsaDef fetchFn) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      // Append code to the end of the shader
      m_insert = ir::SsaDef();

      // Find out which vertex of which primitive to return
      auto vertex = emit(ir::Op::InputLoad(type, m_vertexIn, ir::SsaDef()));
      auto count = u32(m_info.outputVertices);
      auto primitives = u32(std::max(m_info.maxPrimitives, 1u));
      auto instances = u32(m_info.instances);

      auto primitive = emit(ir::Op::UDiv(type, vertex, count));
      auto invocation = emit(ir::Op::UDiv(type, primitive, primitives));

      store(m_targetCorner, emit(ir::Op::UMod(type, vertex, count)));
      store(m_targetPrimitive, emit(ir::Op::UMod(type, primitive, primitives)));
      store(m_gsInstance, emit(ir::Op::UMod(type, invocation, instances)));
      store(m_primitive, emit(ir::Op::UDiv(type, invocation, instances)));
      store(m_instance, emit(ir::Op::InputLoad(type, m_instanceIn, ir::SsaDef())));

      emitVertexShaderCalls(fetchFn);

      store(m_stripBase, u32(0u));
      store(m_stripPos, u32(0u));
      store(m_found, u32(0u));
      updateStrip();

      emit(ir::Op::FunctionCall(ir::Type(), m_gs.lookup(m_gs.mainFn)));

      auto isValid = emit(ir::Op::BAnd(boolean,
        emit(ir::Op::INe(boolean, load(m_found), u32(0u))),
        emit(ir::Op::INe(boolean, load(m_primitiveValid), u32(0u)))));

      for (const auto& output : m_gsOutputs) {
        bool isPosition = (output.key & 0xfffffu) == (0x10000u | (uint32_t(ir::BuiltIn::ePosition) << 8));

        for (uint32_t i = 0u; i < output.components; i++) {
          auto value = emit(ir::Op::ScratchLoad(type, m_gsOutArray, u32(m_gsOutSlots.at(output.key + i))));

          // Primitives that the geometry shader has not emitted get the same
          // position for all vertices, which is also outside of the view.
          uint32_t invalid = isPosition ? (i == 3u ? 0x3f800000u : (i == 2u ? 0u : 0xc0800000u)) : 0u;
          value = emit(ir::Op::Select(type, isValid, value, u32(invalid)));

          emit(ir::Op::OutputStore(output.dcl,
            output.isScalar ? ir::SsaDef() : u32(i),
            fromBits(output.type.getBaseType(0u).getBaseType(), value)));
        }
      }

      emit(ir::Op::Return());
      emit(ir::Op::FunctionEnd());
    }


    void emitVertexShaderCalls(ir::SsaDef fetchFn) {
      emitPrimitiveRestart();

      for (uint32_t i = 0u; i < m_info.inputVertices; i++) {
        store(m_corner, u32(i));
        emit(ir::Op::FunctionCall(ir::Type(), fetchFn));
        emit(ir::Op::FunctionCall(ir::Type(), m_vs.lookup(m_vs.mainFn)));
      }
    }


    void emitComputeMain(ir::SsaDef fetchFn) {
      const auto type = ir::ScalarType::eU32;
      const auto boolean = ir::ScalarType::eBool;

      m_insert = ir::SsaDef();

      auto thread = emit(ir::Op::InputLoad(type, m_threadIn, u32(0u)));
      auto isWrite = emit(ir::Op::INe(boolean, emit(ir::Op::PushDataLoad(type, m_xfbWrite, ir::SsaDef())), u32(0u)));
      auto isValid = emit(ir::Op::ULt(boolean, thread, xfbDword(offsetof(DxvkGsEmulationXfbData, invocations))));

      for (auto& stream : m_xfbStreams)
        store(stream.count, u32(0u));

      emitIf(isValid, [&] {
        // Invocations are ordered by instance first, then by primitive
        auto dataVa = emit(ir::Op::PushDataLoad(ir::ScalarType::eU64, m_dataAddress, ir::SsaDef()));
        auto primitiveCount = loadMemory(type, bufferPointer(dataVa, ir::UavFlag::eReadOnly),
          u32(offsetof(DxvkGsEmulationData, primitiveCount) / 4u));

        auto instances = u32(m_info.instances);
        auto primitive = emit(ir::Op::UDiv(type, thread, instances));
        auto divisor = emit(ir::Op::UMax(type, primitiveCount, u32(1u)));

        store(m_gsInstance, emit(ir::Op::UMod(type, thread, instances)));
        store(m_primitive, emit(ir::Op::UMod(type, primitive, divisor)));
        store(m_instance, emit(ir::Op::UDiv(type, primitive, divisor)));

        emitVertexShaderCalls(fetchFn);

        // Find out where to write the first primitive. If the number
        // of primitives is not fixed, a previous pass has counted them.
        auto isFixed = emit(ir::Op::INe(boolean, xfbDword(offsetof(DxvkGsEmulationXfbData, isFixed)), u32(0u)));
        auto counts = bufferPointer(xfbQword(offsetof(DxvkGsEmulationXfbData, countAddress)), ir::UavFlag::eReadOnly);
        auto group = emit(ir::Op::UDiv(type, thread, u32(DxvkGsEmulationGroupSize)));

        auto mayWrite = emit(ir::Op::BAnd(boolean, isWrite,
          emit(ir::Op::INe(boolean, load(m_primitiveValid), u32(0u)))));

        for (size_t i = 0u; i < m_xfbStreams.size(); i++) {
          auto& stream = m_xfbStreams[i];

          auto loadCount = [&] (size_t byteOffset, ir::SsaDef row) {
            auto index = emit(ir::Op::IAdd(type, xfbDword(byteOffset), emit(ir::Op::IAdd(type,
              emit(ir::Op::IMul(type, row, u32(m_xfbStreams.size()))), u32(i)))));
            auto cond = emit(ir::Op::BAnd(boolean, isWrite, emit(ir::Op::BNot(boolean, isFixed))));
            return loadMemory(type, counts, emit(ir::Op::Select(type, cond, index, u32(0u))));
          };

          auto counted = emit(ir::Op::IAdd(type,
            loadCount(offsetof(DxvkGsEmulationXfbData, prefixOffset), thread),
            loadCount(offsetof(DxvkGsEmulationXfbData, sumOffset), group)));
          auto fixed = emit(ir::Op::IMul(type, thread, u32(m_info.fixedPrimitives.at(i))));

          store(stream.first, emit(ir::Op::Select(type, isFixed, fixed, counted)));
          store(stream.limit, emit(ir::Op::Select(type, mayWrite,
            xfbDword(offsetof(DxvkGsEmulationXfbData, capacity) + i * sizeof(uint32_t)), u32(0u))));
          store(stream.stripPos, u32(0u));
        }

        emit(ir::Op::FunctionCall(ir::Type(), m_gs.lookup(m_gs.mainFn)));

        // Nothing is written for primitives that contain the restart index
        for (auto& stream : m_xfbStreams) {
          store(stream.count, emit(ir::Op::Select(type,
            emit(ir::Op::INe(boolean, load(m_primitiveValid), u32(0u))), load(stream.count), u32(0u))));
        }
      });

      emitIf(emit(ir::Op::BNot(boolean, isWrite)), [&] {
        auto counts = bufferPointer(xfbQword(offsetof(DxvkGsEmulationXfbData, countAddress)), ir::UavFlag::eWriteOnly);

        for (size_t i = 0u; i < m_xfbStreams.size(); i++) {
          auto index = emit(ir::Op::IAdd(type, emit(ir::Op::IMul(type, thread, u32(m_xfbStreams.size()))), u32(i)));
          emit(ir::Op::MemoryStore(counts, index, load(m_xfbStreams[i].count), sizeof(uint32_t)));
        }
      });

      emit(ir::Op::Return());
      emit(ir::Op::FunctionEnd());
    }

    ir::SsaDef m_insert = { };

  };


  DxvkGsEmulationConverter::DxvkGsEmulationConverter(
          Rc<DxvkIrShaderConverter>   vs,
          Rc<DxvkIrShaderConverter>   gs,
    const DxvkIrShaderCreateInfo&     gsInfo,
          DxvkGsEmulationMode         mode)
  : m_vs(std::move(vs)), m_gs(std::move(gs)), m_gsInfo(gsInfo), m_mode(mode) {

  }


  DxvkGsEmulationConverter::~DxvkGsEmulationConverter() {

  }


  void DxvkGsEmulationConverter::convertShader(
          ir::Builder&              builder) {
    ir::Builder vs;
    m_vs->convertShader(vs);

    ir::Builder gs;
    m_gs->convertShader(gs);

    DxvkGsMerger merger(builder, vs, gs, m_gsInfo, m_mode);
    m_info = merger.run();
    m_info.isPassthrough = m_gs->isPassthroughGs();
  }


  uint32_t DxvkGsEmulationConverter::determineResourceIndex(
          ir::ShaderStage           stage,
          ir::ScalarType            type,
          uint32_t                  regSpace,
          uint32_t                  regIndex) const {
    if (regIndex >= GsRegisterOffset) {
      return m_gs->determineResourceIndex(ir::ShaderStage::eGeometry,
        type, regSpace, regIndex - GsRegisterOffset);
    }

    return m_vs->determineResourceIndex(ir::ShaderStage::eVertex, type, regSpace, regIndex);
  }


  void DxvkGsEmulationConverter::dumpSource(const std::string& path) const {
    // Both shaders have been dumped already
  }


  std::string DxvkGsEmulationConverter::getDebugName() const {
    return str::format(m_vs->getDebugName(), "+", m_gs->getDebugName(),
      m_mode == DxvkGsEmulationMode::StreamOutput ? "+so" : "");
  }

}
