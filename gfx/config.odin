package mln_gfx

// The shading languages whose text the programs keep (`Sources`): a build
// without a language's feature leaves its text out. Those of the platform's
// backends are on by default.
FEATURE_WGSL :: #config(MLN_GFX_WGSL, ODIN_OS == .JS)
FEATURE_MSL :: #config(MLN_GFX_MSL, ODIN_OS == .Darwin)
FEATURE_GLSL :: #config(MLN_GFX_GLSL, false)
FEATURE_SPIRV :: #config(MLN_GFX_SPIRV, ODIN_OS == .Linux || ODIN_OS == .Windows)
FEATURE_HLSL :: #config(MLN_GFX_HLSL, ODIN_OS == .Windows)
FEATURE_GLSL_ES :: #config(MLN_GFX_GLSL_ES, ODIN_OS == .Linux)
