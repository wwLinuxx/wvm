#pragma once

#include "dxvk_gs_emulation.h"
#include "dxvk_shader_ir.h"

namespace dxvk {

  /**
   * \brief Converter that merges a vertex and a geometry shader
   */
  class DxvkGsEmulationConverter : public DxvkIrShaderConverter {

  public:

    /// Offset for the register indices of geometry shader resources
    static constexpr uint32_t GsRegisterOffset = 0x100u;

    DxvkGsEmulationConverter(
            Rc<DxvkIrShaderConverter>   vs,
            Rc<DxvkIrShaderConverter>   gs,
      const DxvkIrShaderCreateInfo&     gsInfo,
            DxvkGsEmulationMode         mode);

    ~DxvkGsEmulationConverter();

    void convertShader(
            dxbc_spv::ir::Builder&    builder);

    VkShaderStageFlagBits getStage() const {
      return m_mode == DxvkGsEmulationMode::StreamOutput
        ? VK_SHADER_STAGE_COMPUTE_BIT
        : VK_SHADER_STAGE_VERTEX_BIT;
    }

    uint32_t determineResourceIndex(
            dxbc_spv::ir::ShaderStage stage,
            dxbc_spv::ir::ScalarType  type,
            uint32_t                  regSpace,
            uint32_t                  regIndex) const;

    void dumpSource(const std::string& path) const;

    std::string getDebugName() const;

    /**
     * \brief Queries emulation parameters
     *
     * Only valid after the shader has been converted.
     */
    DxvkGsEmulationInfo getInfo() const {
      return m_info;
    }

  private:

    Rc<DxvkIrShaderConverter> m_vs;
    Rc<DxvkIrShaderConverter> m_gs;

    DxvkIrShaderCreateInfo    m_gsInfo;
    DxvkGsEmulationMode       m_mode = DxvkGsEmulationMode::Rasterize;

    DxvkGsEmulationInfo       m_info = { };

  };

}
