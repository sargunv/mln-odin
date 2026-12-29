package mln_plugin_sdk

// Whether a plugin gives a program its WGSL (`Program_Desc.wgsl`), as a host
// that draws with WebGPU needs. It is the define that has the host keep that
// text.
FEATURE_WGSL :: #config(MLN_GFX_WGSL, ODIN_OS == .JS)

// Whether a plugin gives a program its MSL (`Program_Desc.msl`), as a host that
// draws with Metal needs. It is the define that has the host keep that text.
FEATURE_MSL :: #config(MLN_GFX_MSL, ODIN_OS == .Darwin)

// Whether a plugin gives a program its HLSL (`Program_Desc.hlsl`), as a host that
// draws with D3D12 needs. It is the define that has the host keep that text.
FEATURE_HLSL :: #config(MLN_GFX_HLSL, ODIN_OS == .Windows)

// Whether a plugin gives a program its Vulkan modules (`Program_Desc.spirv`), as
// a host that draws with Vulkan needs. It is the define that has the host keep
// them.
FEATURE_SPIRV :: #config(MLN_GFX_SPIRV, ODIN_OS == .Linux || ODIN_OS == .Windows)

// Whether a plugin gives a program its GLSL (`Program_Desc.glsl_es`), as a host
// that draws with OpenGL needs, and the tool that compiles the Vulkan modules
// from it. It is the define that has the host keep that text.
FEATURE_GLSL_ES :: #config(MLN_GFX_GLSL_ES, ODIN_OS == .Linux)
