#+test
#+private
package mln_backends_d3d12_tests_unit

// The programs that the tests compose and compile, and their variants.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_d3d12 "mln:backends/d3d12"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import mln_tools_plugin_programs "mln:tools/plugin_programs"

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

// The keys of the variants of `program` for `projection`: with every property
// per vertex, with every one from its uniform, with each alone from its uniform,
// and with each define that changes what the program reads, each once. In temp
// memory.
variant_keys :: proc(
	t: ^testing.T,
	program: ^mln_gfx.Program,
	projection: mln_gfx.Projection_Variant,
	loc := #caller_location,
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
		if testing.expectf(t, invalid == nil, "%s: %s", program.name, name, loc = loc) {
			add(&keys, key)
		}
	}
	return keys[:]
}

// Every variant's text is what the oracle's is (testdata/README.md).
@(test)
port__shaders__hlsl__the_programs_hlsl_is_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, read_err := os.read_entire_file(testkit.package_file("testdata/hlsl.txt"), context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "hlsl.txt: %v", read_err) do return
	b := strings.builder_make(context.temp_allocator)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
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
			testing.expectf(t, false, "hlsl.txt:%d:\n%s, not\n%s", line, ours, theirs)
			return
		}
		made, rusts = our_rest, their_rest
		line += 1
	}
}

// Writes the lines of a program as hlsl.txt has them.
@(private = "file")
write_program :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	program: ^mln_gfx.Program,
	projections: []mln_gfx.Projection_Variant,
) -> bool {
	source := program.sources.hlsl
	if !testing.expectf(t, source != nil, "%s has no HLSL", program.name) do return false
	offsets := mln_d3d12.testing_uses_draw_offsets(source.vertex)
	fmt.sbprintfln(b, "program %s draw-offsets=%v", program.name, offsets)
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
			for stage in mln_gfx.Stage {
				text, err := mln_d3d12.testing_compose(&key, stage, source, context.temp_allocator)
				if !testing.expectf(t, err == nil, "%s: %v", program.name, err) do return false
				fmt.sbprintf(b, " %d:%016x", len(text), hash.fnv64a(transmute([]u8)text))
			}
			strings.write_byte(b, '\n')
		}
	}
	return true
}
