#+test
#+private file
package mln_backends_vulkan_tests_unit

import "core:slice"
import "core:strings"
import "core:testing"

import mln_glsl "mln:backends/glsl"
import mln_vulkan "mln:backends/vulkan"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// The first program of the map, or the first that `pick` takes.
map_program :: proc(pick: proc(program: ^mln_gfx.Program) -> bool = nil) -> ^mln_gfx.Program {
	programs := mln_builtins.map_programs()
	for program in mln_builtins.map_programs_next(&programs) {
		if pick == nil || pick(program) {
			return program
		}
	}
	return nil
}

words_of :: proc(words: []u32) -> []u32le {
	return slice.reinterpret([]u32le, words)
}

expect_error :: proc(t: ^testing.T, err: Maybe(string), part: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(err.? or_else "", part), "%v, not of %q", err, part, loc = loc)
}

@(test)
offline__tests__corrupted_packs_are_rejected_before_decompression :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := map_program()
	key := mln_gfx.program_variant_key(program, nil, .Mercator)
	pack := slice.clone(program.sources.spirv)
	defer delete(pack)
	_, err := mln_vulkan.testing_stages_unpack(&key, pack[:len(pack) - 1])
	expect_error(t, err, "corrupt")
	pack[3] += 1
	_, err = mln_vulkan.testing_stages_unpack(&key, pack)
	expect_error(t, err, "version")
}

@(test)
offline__tests__a_module_must_contain_main_for_the_requested_stage :: proc(t: ^testing.T) {
	testkit.begin(t)
	key := mln_gfx.program_variant_key(map_program(), nil, .Mercator)
	stages, err := mln_vulkan.testing_stages_load(&key)
	if !testing.expectf(t, err == nil, "%v", err) do return
	defer support.arc_release(stages)
	VERTEX :: mln_vulkan.TESTING_EXECUTION_MODEL_VERTEX
	testing.expect(t, mln_vulkan.testing_check_stage(words_of(stages.vertex), VERTEX) == nil)
	FRAGMENT :: mln_vulkan.TESTING_EXECUTION_MODEL_FRAGMENT
	testing.expect(t, mln_vulkan.testing_check_stage(words_of(stages.vertex), FRAGMENT) != nil)
	testing.expect(t, mln_vulkan.testing_check_stage(words_of(stages.vertex[:5]), VERTEX) != nil)
	words := slice.clone(stages.vertex)
	defer delete(words)
	words[5] = 0
	testing.expect(t, mln_vulkan.testing_check_stage(words_of(words), VERTEX) != nil)
}

@(test)
offline__tests__variant_keys_preserve_values_and_ignore_define_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Named :: struct {
		name, value: string,
	}
	variant :: proc(t: ^testing.T, defines: []Named) -> [16]u8 {
		key := mln_gfx.program_variant_key(map_program(), nil, .Mercator)
		defer mln_gfx.shader_key_destroy(&key)
		for define in defines {
			err: mln_gfx.Invalid_Define
			key, err = mln_gfx.shader_key_with_named_define(key, define.name, define.value)
			testing.expect(t, err == nil)
		}
		return mln_gfx.spirv_variant(&key)
	}
	mode_first := variant(t, {{"MODE", "1"}, {"FOG", ""}})
	testing.expect_value(t, variant(t, {{"FOG", ""}, {"MODE", "1"}}), mode_first)
	testing.expect(t, variant(t, {{"FOG", ""}, {"MODE", "2"}}) != mode_first)
}

@(test)
tests__spirv_test__every_variant_has_current_spirv :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The header is five words. Each instruction starts with its size and opcode.
	check_stage :: proc(t: ^testing.T, name: string, words: []u32) {
		OP_MEMBER_DECORATE :: 72
		OP_IMAGE_SAMPLE_IMPLICIT_LOD :: 87
		DECORATION_BUILT_IN :: 11
		BUILT_IN_POINT_SIZE :: 1
		IMAGE_OPERANDS_BIAS :: 1
		for instructions := words[5:]; len(instructions) > 0; {
			count := int(instructions[0] >> 16)
			if !testing.expect(t, count != 0) do return
			instruction := instructions[:count]
			instructions = instructions[count:]
			switch instruction[0] & 0xffff {
			case OP_MEMBER_DECORATE:
				if instruction[3] == DECORATION_BUILT_IN {
					testing.expectf(t, instruction[4] != BUILT_IN_POINT_SIZE, "%s declares gl_PointSize", name)
				}
			case OP_IMAGE_SAMPLE_IMPLICIT_LOD:
				operands := instruction[5] if len(instruction) > 5 else 0
				testing.expectf(t, operands & IMAGE_OPERANDS_BIAS != 0, "%s samples without a bias", name)
			}
		}
	}
	programs := make([dynamic]^mln_gfx.Program, context.temp_allocator)
	every := mln_builtins.every_program()
	for program in mln_builtins.every_program_next(&every) {
		append(&programs, program)
	}
	append(&programs, &mln_builtins.programs_depth_compare)
	for program in programs {
		if program.sources.glsl == nil {
			continue
		}
		stamp, stamp_err := mln_glsl.fingerprint(program)
		testing.expectf(t, stamp_err == nil, "%s: %v", program.name, stamp_err)
		pack := program.sources.spirv
		if !testing.expectf(t, len(pack) > 36, "%s has no pack", program.name) do continue
		testing.expectf(t, slice.equal(pack[4:36], stamp[:]), "%s needs `mise run gen`", program.name)
		keys, keys_err := mln_glsl.variants(program, mln_builtins.projection_variants(program), context.temp_allocator)
		testing.expectf(t, keys_err == nil, "%s: %v", program.name, keys_err)
		for &key in keys {
			stages, err := mln_vulkan.testing_stages_load(&key)
			if !testing.expectf(t, err == nil, "%v", err) do continue
			check_stage(t, program.name, stages.vertex)
			check_stage(t, program.name, stages.fragment)
			support.arc_release(stages)
		}
	}
}

@(test)
tests__spirv_test__paint_choices_specialize_the_same_modules_in_property_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := map_program(proc(program: ^mln_gfx.Program) -> bool {
		return len(program.properties) >= 3 && program.sources.glsl != nil
	})
	key := mln_gfx.program_variant_key(program, nil, .Mercator)
	mixed := mln_gfx.program_variant_key(program, {program.properties[0], program.properties[2]}, .Mercator)
	testing.expect_value(t, mln_gfx.shader_key_uniform_mask(&key), 0)
	testing.expect_value(t, mln_gfx.shader_key_uniform_mask(&mixed), 0b101)
	stages, err := mln_vulkan.testing_stages_load(&mixed)
	if !testing.expectf(t, err == nil, "%v", err) do return
	defer support.arc_release(stages)
	same, same_err := mln_vulkan.testing_stages_load(&key)
	if !testing.expectf(t, same_err == nil, "%v", same_err) do return
	defer support.arc_release(same)
	testing.expect(t, stages == same)
}

@(test)
tests__spirv_test__uniform_circles_omit_the_feature_row_binding :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := &mln_builtins.programs_circle_buffer
	key := mln_gfx.program_variant_key(program, nil, .Mercator)
	mixed := mln_gfx.program_variant_key(program, program.properties[:1], .Mercator)
	uniform := mln_gfx.program_variant_key(program, program.properties, .Mercator)
	stages, err := mln_vulkan.testing_stages_load(&mixed)
	if !testing.expectf(t, err == nil, "%v", err) do return
	defer support.arc_release(stages)
	same, same_err := mln_vulkan.testing_stages_load(&key)
	if !testing.expectf(t, same_err == nil, "%v", same_err) do return
	defer support.arc_release(same)
	testing.expect(t, same == stages)
	// The rows are the only resource in the drawable uniform set.
	uses_rows :: proc(words: []u32) -> bool {
		OP_DECORATE :: 71
		DECORATION_DESCRIPTOR_SET :: 34
		for code := words[5:]; len(code) > 0; {
			count := int(code[0] >> 16)
			if count == 0 do return false
			instruction := code[:count]
			if instruction[0] & 0xffff == OP_DECORATE &&
			   instruction[2] == DECORATION_DESCRIPTOR_SET &&
			   instruction[3] == u32(mln_gfx.Descriptor_Set_Type.Drawable_Uniform) {
				return true
			}
			code = code[count:]
		}
		return false
	}
	testing.expect(t, uses_rows(stages.vertex))
	without, without_err := mln_vulkan.testing_stages_load(&uniform)
	if !testing.expectf(t, without_err == nil, "%v", without_err) do return
	defer support.arc_release(without)
	testing.expect(t, !uses_rows(without.vertex))
}

@(test)
tests__spirv_test__a_plugin_cannot_select_a_builtin_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := map_program(proc(program: ^mln_gfx.Program) -> bool {return program.sources.glsl != nil})
	plugin := program^
	plugin.sources.spirv = nil
	key := mln_gfx.program_variant_key(&plugin, nil, .Mercator)
	_, err := mln_vulkan.testing_stages_load(&key)
	expect_error(t, err, "missing Vulkan shader pack")
	extra, invalid := mln_gfx.shader_key_with_named_define(
		mln_gfx.program_variant_key(program, nil, .Mercator),
		"PLUGIN",
		"1",
	)
	testing.expect(t, invalid == nil)
	defer mln_gfx.shader_key_destroy(&extra)
	_, err = mln_vulkan.testing_stages_load(&extra)
	expect_error(t, err, "missing SPIR-V variant")
}

@(test)
tests__spirv_test__a_pack_cannot_be_used_with_different_bindings :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := map_program(proc(program: ^mln_gfx.Program) -> bool {
		return len(program.attributes) > 0 && program.sources.spirv != nil
	})
	plugin := program^
	plugin.attributes = nil
	key := mln_gfx.program_variant_key(&plugin, nil, .Mercator)
	_, err := mln_vulkan.testing_stages_load(&key)
	expect_error(t, err, "layout")
}
