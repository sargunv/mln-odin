package mln_gfx

// The shading languages whose text the programs keep (`Sources`): a build
// without a language's feature leaves its text out. Metal is the only
// backend, so the other languages are off by default.
FEATURE_WGSL :: #config(MLN_GFX_WGSL, false)
FEATURE_MSL :: #config(MLN_GFX_MSL, ODIN_OS == .Darwin)
FEATURE_GLSL :: #config(MLN_GFX_GLSL, false)
FEATURE_SPIRV :: #config(MLN_GFX_SPIRV, false)
FEATURE_HLSL :: #config(MLN_GFX_HLSL, false)
FEATURE_GLSL_ES :: #config(MLN_GFX_GLSL_ES, false)
