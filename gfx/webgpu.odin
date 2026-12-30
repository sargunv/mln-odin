package mln_gfx

// WGSL for WebGPU: a program's stages in full (`webgpu_specialize`), its
// declarations, the shaders of the mip levels, and the cache of render
// bundles.

import "core:fmt"
import "core:strings"

import "mln:support"

// Both stages and their bind group layouts, specialized for a shader variant.
Webgpu_Shader :: struct {
	vertex:      string, // Owned.
	fragment:    string, // Owned.
	declaration: Webgpu_Declaration, // Owned.
}

// Frees what `webgpu_specialize` made in `allocator`.
webgpu_shader_destroy :: proc(self: ^Webgpu_Shader, allocator := context.allocator) {
	delete(self.vertex, allocator)
	delete(self.fragment, allocator)
	webgpu_declaration_destroy(&self.declaration, allocator)
	self^ = {}
}

// The program's WGSL, `source`, with the declarations and defines of the
// variant of `key`. `immediates` says whether the device takes the draw's index
// as immediate data. Fails for a define with a value, which WGSL's preprocessor
// can't substitute, and where the declaration fails.
//
// Returns memory from `allocator`; free it with `webgpu_shader_destroy`. The
// error's text lives in temp memory.
webgpu_specialize :: proc(
	key: ^Shader_Key,
	source: ^Wgsl_Source,
	immediates: bool,
	allocator := context.allocator,
) -> (
	shader: Webgpu_Shader,
	err: Gpu_Error,
) {
	defines := shader_key_define_values(key, context.temp_allocator)
	for define in defines {
		if define.value != "" {
			return {}, Gpu_Error_Unsupported(fmt.tprintf("WGSL shaders do not support valued define `%s=%s`", define.name, define.value))
		}
	}
	declaration := webgpu_declaration_make(key, immediates, allocator) or_return
	fog := WEBGPU_FOG if program_fragment_reads_paint_params(key.program) else ""
	// The common prelude goes through the preprocessor with the program, so
	// its `#ifdef`s see the defines.
	prelude := source.prelude.? or_else ""
	vertex := [?]string {
		WEBGPU_PRELUDE,
		"\n",
		declaration.declarations,
		declaration.vertex_input,
		key.program.sources.vertex_prelude.wgsl,
		prelude,
		source.vertex.? or_else "",
	}
	fragment := [?]string{WEBGPU_PRELUDE, "\n", declaration.declarations, fog, prelude, source.fragment.? or_else ""}
	if shader_key_includes(key, Variants_Per_Vertex{}) {
		// WGSL guards only test single names. Give helpers that read a
		// per-vertex binding the same condition as the binding itself.
		tested := make([]Define_Value, len(defines) + 1, context.temp_allocator)
		copy(tested, defines)
		tested[len(defines)] = {"MLN_PER_VERTEX", ""}
		defines = tested
	}
	return Webgpu_Shader {
			vertex = wgsl_preprocess(strings.concatenate(vertex[:], context.temp_allocator), defines, allocator),
			fragment = wgsl_preprocess(strings.concatenate(fragment[:], context.temp_allocator), defines, allocator),
			declaration = declaration,
		},
		nil
}

// Scales `size` so that neither side exceeds `max_dim`, keeping its aspect
// ratio and each side that isn't 0 at least 1. `size` itself where a side or
// `max_dim` is 0, or both sides fit.
@(require_results)
webgpu_clamp_size_to_limit :: proc(size: Size, max_dim: u32) -> Size {
	if size.width == 0 || size.height == 0 || max_dim == 0 {
		return size
	}
	largest := max(size.width, size.height)
	if largest <= max_dim {
		return size
	}
	// Each product is at most `max_dim`.
	scale := f64(max_dim) / f64(largest)
	if size.width >= size.height {
		return Size{max_dim, clamp(support.saturating_cast(u32, support.round(f64(size.height) * scale)), 1, max_dim)}
	}
	return Size{clamp(support.saturating_cast(u32, support.round(f64(size.width) * scale)), 1, max_dim), max_dim}
}
