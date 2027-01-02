package mln_backends_glsl

// Vulkan shader composition and variant enumeration.

import "core:crypto/sha2"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"

// `compose` for Vulkan. Adreno 6xx drivers can lose the device on implicit-LOD
// sampling. An explicit bias of zero picks the same level. Only fragments
// support it. Returns memory from `allocator`; the error lives in temp memory.
vulkan_compose :: proc(
	source: ^mln_gfx.Glsl_Source,
	program: ^mln_gfx.Program,
	stage: mln_gfx.Stage,
	defines: string,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	defines := defines
	if stage == .Fragment {
		defines = strings.concatenate(
			{"#define texture(sampler, uv) texture(sampler, uv, 0.0)\n", defines},
			context.temp_allocator,
		)
	}
	return compose(source, program, stage, defines, allocator)
}

// Identifies the composed stages, variant defines and paint bit order for
// freshness checks that run without the Vulkan SDK. The error lives in temp
// memory.
fingerprint :: proc(program: ^mln_gfx.Program) -> (stamp: [sha2.DIGEST_SIZE_256]u8, err: Maybe(string)) {
	source := program.sources.glsl
	if source == nil {
		return {}, "missing GLSL"
	}
	digest: sha2.Context_256
	sha2.init_256(&digest)
	name :: proc(digest: ^sha2.Context_256, s: string) {
		sha2.update(digest, transmute([]u8)s)
		sha2.update(digest, {0})
	}
	for stage in mln_gfx.Stage {
		name(&digest, vulkan_compose(source, program, stage, "", context.temp_allocator) or_return)
	}
	sha2.update(&digest, {u8(program.clip_layer_depth)})
	for define in mln_gfx.program_variant_defines(program, context.temp_allocator) {
		name(&digest, define)
	}
	sha2.update(&digest, {0})
	for property in program.properties {
		name(&digest, string(property))
	}
	if mln_gfx.spirv_has_uniform_variant(program) {
		sha2.update(&digest, transmute([]u8)string("uniform variant"))
	}
	sha2.final(&digest, stamp[:])
	return stamp, nil
}

// The keys that need distinct pairs of stages in the program's pack. Returns
// memory from `allocator`; free each with `mln_gfx.shader_key_destroy`. The
// error lives in temp memory.
variants :: proc(
	program: ^mln_gfx.Program,
	projections: []mln_gfx.Projection_Variant,
	allocator := context.allocator,
) -> (
	keys: []mln_gfx.Shader_Key,
	err: Maybe(string),
) {
	switches := mln_gfx.program_variant_defines(program, context.temp_allocator)
	if len(switches) > mln_gfx.DEFINE_CAPACITY {
		return nil, "too many variant defines"
	}
	// The bits of the switches that rule each other out, 0 for one that the
	// program doesn't have.
	depth_only, wall_occlusion, color_only: int
	for name, i in switches {
		switch name {
		case "DEPTH_ONLY":
			depth_only = 1 << uint(i)
		case "WALL_OCCLUSION":
			wall_occlusion = 1 << uint(i)
		case "SHADOWS", "ELEVATION_COLOR":
			color_only |= 1 << uint(i)
		}
	}
	pulls_vertices := false
	for buffer in program.buffers {
		_, pulled := buffer.kind.(mln_gfx.Vertex_Word)
		pulls_vertices ||= pulled
	}
	uniform := mln_gfx.spirv_has_uniform_variant(program)
	pairs := (len(projections) << uint(len(switches))) * (2 if uniform else 1)
	made := make([dynamic]mln_gfx.Shader_Key, 0, pairs, allocator)
	for bits in 0 ..< 1 << uint(len(switches)) {
		is_depth_only := bits & depth_only != 0
		// Depth alone samples neither the shadow map nor the colors by elevation.
		if is_depth_only && bits & color_only != 0 {
			continue
		}
		for projection in projections {
			// Over terrain, a pulled program's heights are in pairs with wall
			// occlusion, which its depth has to know. Nothing else of it does.
			if is_depth_only &&
			   bits & wall_occlusion != 0 &&
			   !(pulls_vertices && mln_gfx.projection_variant_stands(projection)) {
				continue
			}
			key := mln_gfx.program_variant_key(program, nil, projection)
			for name, i in switches {
				if bits & (1 << uint(i)) == 0 {
					continue
				}
				invalid: mln_gfx.Invalid_Define
				key, invalid = mln_gfx.shader_key_with_named_define(key, name, "", allocator)
				if invalid != nil {
					support.destroy_list(&made, mln_gfx.shader_key_destroy)
					return nil, invalid_define_text(invalid)
				}
			}
			if uniform {
				all := mln_gfx.shader_key_clone(&key)
				all.uniforms = mln_gfx.property_set_of(
					program,
					proc(property: ^mln_gfx.Property) -> bool {return true},
				)
				append(&made, all)
			}
			append(&made, key)
		}
	}
	return made[:], nil
}

// The message of `err`, in temp memory.
@(private)
invalid_define_text :: proc(err: mln_gfx.Invalid_Define) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.invalid_define_format(&b, err)
	return strings.to_string(b)
}
