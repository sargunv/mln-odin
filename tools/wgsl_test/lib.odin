// Compiles the WGSL of every program in a browser's WebGPU: the built-in
// layers', the engine's and the plugins', in each variant that a layer can draw
// with, as the WebGPU backend makes its shaders, and makes a pipeline of each
// whose layouts are its declaration's. The browser is a headless Chrome, driven
// over its DevTools protocol.
//
// The package always has the programs' WGSL: build.sh defines `MLN_GFX_WGSL`
// for it.
package mln_tools_wgsl_test

import "core:fmt"
import "core:slice"
import "core:strings"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_tools_plugin_programs "mln:tools/plugin_programs"

#assert(mln_gfx.FEATURE_WGSL, "the shaders are missing: build with -define:MLN_GFX_WGSL=true")

// The define with which a draw clips its fragments to its tile.
@(private = "file")
TILE_CLIP :: "TILE_CLIP"

// A program with WGSL.
Wgsl_Program :: struct {
	program:  ^mln_gfx.Program, // Borrowed: static.
	source:   ^mln_gfx.Wgsl_Source, // Borrowed: static.
	variants: []mln_gfx.Projection_Variant, // Borrowed: static.
}

// Every program that the renderer and the layer types of `plugins` draw with
// and that has WGSL, the built-in ones first. Returns memory from `allocator`.
// The error lives in temp memory.
@(require_results)
programs :: proc(allocator := context.allocator) -> (all: []Wgsl_Program, err: Maybe(string)) {
	found := make([dynamic]Wgsl_Program, allocator)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		if source := program.sources.wgsl; source != nil {
			append(&found, Wgsl_Program{program, source, mln_builtins.projection_variants(program)})
		}
	}
	plugins, plugins_err := mln_tools_plugin_programs.plugin_programs(allocator = context.temp_allocator)
	if message, failed := plugins_err.?; failed {
		delete(found)
		return nil, message
	}
	for program in plugins {
		if source := program.sources.wgsl; source != nil {
			// A plugin's layer can stand on terrain, whatever its program reads there.
			append(&found, Wgsl_Program{program, source, mln_engine.projection_variants(true)})
		}
	}
	return found[:], nil
}

// The keys of the variants of `program` to compile for `projection`: with every
// property per vertex, with every one from its uniform, with each define that
// changes what the program reads or tests, and clipped to the tile where it can
// be. Each once. Returns memory from `allocator`.
@(require_results)
variant_keys :: proc(
	program: ^Wgsl_Program,
	projection: mln_gfx.Projection_Variant,
	allocator := context.allocator,
) -> []mln_gfx.Shader_Key {
	keys := make([dynamic]mln_gfx.Shader_Key, allocator)
	add :: proc(keys: ^[dynamic]mln_gfx.Shader_Key, key: mln_gfx.Shader_Key) {
		key := key
		for &other in keys {
			if mln_gfx.shader_key_equal(&other, &key) {
				return
			}
		}
		append(keys, key)
	}
	per_vertex := mln_gfx.program_variant_key(program.program, nil, projection)
	uniform := mln_gfx.program_variant_key(program.program, program.program.properties, projection)
	add(&keys, per_vertex)
	add(&keys, uniform)
	for define in mln_gfx.program_variant_defines(program.program, context.temp_allocator) {
		// A plugin's program declares none, and its draws name them.
		key, invalid := mln_gfx.shader_key_with_named_define(per_vertex, define, "", allocator)
		if invalid == nil {
			add(&keys, key)
		}
	}
	// The globe's surfaces end at their tiles' edges.
	clip, clips := mln_gfx.program_define(program.program, TILE_CLIP)
	if clips && !mln_gfx.projection_variant_is_globe(projection) {
		add(&keys, mln_gfx.shader_key_with_define(per_vertex, clip))
		add(&keys, mln_gfx.shader_key_with_define(uniform, clip))
	}
	return keys[:]
}

// `<program> <projection> [<defines>]`, in temp memory.
@(require_results)
variant_name :: proc(key: ^mln_gfx.Shader_Key) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s %s [", key.program.name, mln_gfx.projection_variant_debug_names[key.projection])
	strings.write_string(&b, variant_defines(key))
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// The names of the variant's defines, sorted, with commas between them. In temp
// memory.
@(require_results)
variant_defines :: proc(key: ^mln_gfx.Shader_Key) -> string {
	names := make([dynamic]string, context.temp_allocator)
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		append(&names, define.name)
	}
	slice.sort(names[:])
	return strings.join(names[:], ",", context.temp_allocator)
}
