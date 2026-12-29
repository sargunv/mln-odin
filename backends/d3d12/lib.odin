// Package mln_backends_d3d12 is the D3D12 backend: `D3d12_Gpu`, the backend's
// `mln_gfx.Gpu`, with its shaders and offscreen frames.
//
// `Shader_Compiler` loads DXC from `dxcompiler.dll` at run time and compiles
// each program's HLSL variants to DXIL.
//
// A `Renderer_Backend` renders on a `Device`, which backends on any thread
// share, into an `Offscreen_Target`, a `Surface_Target`, a `Borrowed_Target` or an
// `Exported_Target` built on it.
//
// D3D12 and DXC exist on Windows only; elsewhere this package has just the
// text that they compile.
package mln_backends_d3d12
