// Package mln_backends_d3d12 is the D3D12 backend, in progress: so far the
// shaders of its `mln_gfx.Gpu`.
//
// `Shader_Compiler` loads DXC from `dxcompiler.dll` at run time and compiles
// each program's HLSL variants to DXIL.
//
// D3D12 and DXC exist on Windows only; elsewhere this package has just the
// text that they compile.
package mln_backends_d3d12
