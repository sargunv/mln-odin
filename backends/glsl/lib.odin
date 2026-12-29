// Offline GLSL compiler for Vulkan programs and plugins.
//
// Each stage starts with the engine's prelude and declares the buffers,
// textures and attributes it reads. Map shaders use Y-up clip space.
// The compiler flips Y for Vulkan.
//
// The descriptor sets (`mln_gfx.Descriptor_Set_Type`) are the global uniform
// buffers, a layer's buffers, a drawable's uniform buffers with the vertex
// buffers its shader reads as storage buffers, and a drawable's textures. The
// renderer's buffer ids are packed: a layer's uniform buffer can have the id of
// another layer's storage buffer, so a buffer's binding follows from its id and
// from whether it is a storage buffer.
//
// `pack` writes a program's modules, for the tool `tools/spirv` and for the
// build tools of plugins. It runs the Vulkan SDK's `glslc`, `spirv-opt` and
// `spirv-val`. The renderer reads the packs without this package.
package mln_backends_glsl
