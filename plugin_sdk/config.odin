package mln_plugin_sdk

// Whether a plugin gives a program its WGSL (`Program_Desc.wgsl`), as a host
// that draws with WebGPU needs. It is the define that has the host keep that
// text.
FEATURE_WGSL :: #config(MLN_GFX_WGSL, ODIN_OS == .JS)

// Whether a plugin gives a program its HLSL (`Program_Desc.hlsl`), as a host that
// draws with D3D12 needs. It is the define that has the host keep that text.
FEATURE_HLSL :: #config(MLN_GFX_HLSL, ODIN_OS == .Windows)
