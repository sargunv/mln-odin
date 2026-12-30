#+test
#+private
package mln_backends_gl_tests_unit

// The programs that the tests compose and compile, and their variants.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_gl "mln:backends/gl"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import mln_tools_plugin_programs "mln:tools/plugin_programs"

// Every program the renderer draws with that has GLSL ES. In temp memory.
glsl_es_programs :: proc() -> []^mln_gfx.Program {
	programs := make([dynamic]^mln_gfx.Program, context.temp_allocator)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		if program.sources.glsl_es != nil {
			append(&programs, program)
		}
	}
	return programs[:]
}

// The plugins' programs, in temp memory. Ends the test if one doesn't register.
plugins :: proc(t: ^testing.T, loc := #caller_location) -> []^mln_gfx.Program {
	programs, err := mln_tools_plugin_programs.plugin_programs(allocator = context.temp_allocator)
	if message, failed := err.?; failed {
		testing.fail_now(t, message, loc)
	}
	return programs
}

// The projections that a plugin's layer draws in: it can stand on terrain,
// whatever its program reads there. Borrowed: static.
plugin_projections :: proc() -> []mln_gfx.Projection_Variant {
	return mln_engine.projection_variants(true)
}

// The `#version` of GLSL ES, `defines` after it, and the variant's defines: the
// header of a stage of `key`. In temp memory.
stage_header :: proc(key: ^mln_gfx.Shader_Key, version: string, defines := "") -> string {
	header := strings.builder_make(context.temp_allocator)
	strings.write_string(&header, version)
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		fmt.sbprintf(&header, "#define %s %s\n", define.name, define.value)
	}
	strings.write_string(&header, defines)
	return strings.to_string(header)
}

// The keys of the variants of `program` for `projection`: with every property
// per vertex, with every one from its uniform, with each alone from its uniform,
// and with each define that changes what the program reads, each once. In temp
// memory.
@(private = "file")
variant_keys :: proc(
	t: ^testing.T,
	program: ^mln_gfx.Program,
	projection: mln_gfx.Projection_Variant,
) -> []mln_gfx.Shader_Key {
	keys := make([dynamic]mln_gfx.Shader_Key, context.temp_allocator)
	add :: proc(keys: ^[dynamic]mln_gfx.Shader_Key, key: mln_gfx.Shader_Key) {
		key := key
		for &other in keys {
			if mln_gfx.shader_key_equal(&other, &key) {
				return
			}
		}
		append(keys, key)
	}
	per_vertex := mln_gfx.program_variant_key(program, nil, projection)
	add(&keys, per_vertex)
	add(&keys, mln_gfx.program_variant_key(program, program.properties, projection))
	for property in program.properties {
		add(&keys, mln_gfx.program_variant_key(program, {property}, projection))
	}
	for name in mln_gfx.program_variant_defines(program, context.temp_allocator) {
		key, invalid := mln_gfx.shader_key_with_named_define(per_vertex, name, "", context.temp_allocator)
		if testing.expectf(t, invalid == nil, "%s: %s", program.name, name) {
			add(&keys, key)
		}
	}
	return keys[:]
}

// Every variant's text is what the oracle's is (testdata/README.md).
@(test)
port__shaders__shader_source__the_programs_glsl_es_is_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, read_err := os.read_entire_file(testkit.package_file("testdata/glsl_es.txt"), context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "glsl_es.txt: %v", read_err) do return
	b := strings.builder_make(context.temp_allocator)
	for program in glsl_es_programs() {
		if !write_program(t, &b, program, mln_builtins.projection_variants(program)) do return
	}
	for program in plugins(t) {
		if !write_program(t, &b, program, plugin_projections()) do return
	}
	made, rusts := strings.to_string(b), string(golden)
	line := 1
	for made != rusts {
		ours, _, our_rest := strings.partition(made, "\n")
		theirs, _, their_rest := strings.partition(rusts, "\n")
		if ours != theirs {
			testing.expectf(t, false, "glsl_es.txt:%d:\n%s, not\n%s", line, ours, theirs)
			return
		}
		made, rusts = our_rest, their_rest
		line += 1
	}
}

// GLSL ES has a macro for each member of a uniform block that the shaders read
// by element, and the block's own name stands for nothing: a program that reads
// `MLN_PROJECTION.translate` compiles for Vulkan alone.
@(test)
port__shaders__shader_source__the_programs_read_members_through_macros :: proc(t: ^testing.T) {
	testkit.begin(t)
	programs := make([dynamic]^mln_gfx.Program, context.temp_allocator)
	append(&programs, ..glsl_es_programs())
	append(&programs, ..plugins(t))
	for program in programs {
		source := program.sources.glsl_es
		for stage in ([2]string{source.vertex, source.fragment}) {
			for block in ([2]string{"MLN_PROJECTION.", "MLN_ELEM("}) {
				testing.expectf(t, !strings.contains(stage, block), "%s reads %s", program.name, block)
			}
		}
	}
}

// Writes the lines of a program as glsl_es.txt has them.
@(private = "file")
write_program :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	program: ^mln_gfx.Program,
	projections: []mln_gfx.Projection_Variant,
) -> bool {
	source := program.sources.glsl_es
	if !testing.expectf(t, source != nil, "%s has no GLSL ES", program.name) do return false
	fmt.sbprintfln(b, "program %s", program.name)
	for projection in projections {
		for &key in variant_keys(t, program, projection) {
			names := make([dynamic]string, context.temp_allocator)
			for define in mln_gfx.shader_key_define_values(&key, context.temp_allocator) {
				append(&names, define.name)
			}
			slice.sort(names[:])
			fmt.sbprintf(
				b,
				"  %s [%s]",
				mln_gfx.projection_variant_debug_names[projection],
				strings.join(names[:], ",", context.temp_allocator),
			)
			header := stage_header(&key, "#version 300 es\n")
			for plain_uniforms in ([2]bool{false, true}) {
				for stage in mln_gfx.Stage {
					text, err := mln_gl.testing_compose(
						source,
						&key,
						stage,
						header,
						plain_uniforms,
						context.temp_allocator,
					)
					if !testing.expectf(t, err == nil, "%s: %v", program.name, err) do return false
					fmt.sbprintf(b, " %d:%016x", len(text), hash.fnv64a(transmute([]u8)text))
				}
			}
			strings.write_byte(b, '\n')
		}
	}
	return true
}
