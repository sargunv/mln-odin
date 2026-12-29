#+test
#+private file
package mln_gfx

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// derive(UniformBlock)
@(private = "package")
Sample_UBO :: struct #align (16) {
	value: [4]f32,
}

test_program := Program {
	name                = "TestProgram",
	buffers             = []Program_Buffer{program_buffer_uniform(&sample_ubo_block, "sample", 0, .Fragment)},
	paint_params        = Stages.Vertex,
	projection          = .Per_Draw,
	clip_layer_depth    = false,
	attributes          = []Attribute {
		{name = "pos", format = .Float2},
		{name = "opacity", format = .Float},
		{name = "ground_height", format = .Float, variants = Variants_Standing{}},
		{name = "elevation", format = .Float, variants = "ELEVATION_COLOR"},
	},
	instance_attributes = {},
	textures            = {},
	properties          = []Property{"opacity", "elevation"},
	defines             = []string{"ELEVATION_COLOR"},
	sources             = SOURCES_NONE,
}

expect_strings :: proc(t: ^testing.T, got: []string, want: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "%v != %v", got, want, loc = loc)
}

@(test)
shaders__program__tests__variant_defines_are_those_of_the_items_and_of_the_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_defines := program_variant_defines(&test_program, context.temp_allocator)
	expect_strings(t, test_defines, {"ELEVATION_COLOR"})
	sources := sources_defines(SOURCES_NONE, {"WALL_OCCLUSION", "ELEVATION_COLOR"})
	program := Program {
		name                = "TestProgram",
		buffers             = {},
		paint_params        = nil,
		projection          = .None,
		clip_layer_depth    = false,
		attributes          = test_program.attributes,
		instance_attributes = {},
		textures            = {},
		properties          = {},
		defines             = {"ELEVATION_COLOR", "WALL_OCCLUSION"},
		sources             = sources,
	}
	program_defines := program_variant_defines(&program, context.temp_allocator)
	expect_strings(t, program_defines, {"ELEVATION_COLOR", "WALL_OCCLUSION"})
}

@(test)
shaders__program__tests__stage_and_stages_membership_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		stage:    Stage,
		stages:   Stages,
		expected: bool,
	}
	cases := [?]Case {
		{.Vertex, .Vertex, true},
		{.Vertex, .Fragment, false},
		{.Vertex, .Both, true},
		{.Fragment, .Vertex, false},
		{.Fragment, .Fragment, true},
		{.Fragment, .Both, true},
	}
	for c_ in cases {
		testing.expectf(
			t,
			stage_reads(c_.stage, c_.stages) == c_.expected,
			"%s vs %s",
			stage_debug_names[c_.stage],
			stages_debug_names[c_.stages],
		)
		testing.expectf(
			t,
			stages_includes(c_.stages, c_.stage) == c_.expected,
			"%s vs %s",
			stages_debug_names[c_.stages],
			stage_debug_names[c_.stage],
		)
	}
}

@(test)
shaders__program__tests__all_buffers_lists_paint_params_projection_and_own_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	Name :: struct {
		name:   string,
		stages: Stages,
	}
	names := make([dynamic]Name, context.temp_allocator)
	it := program_all_buffers(&test_program)
	for b in program_all_buffers_next(&it) {
		append(&names, Name{b.name, b.stages})
	}
	want := []Name{{"paintParams", .Vertex}, {"projectionVector", .Vertex}, {"sample", .Fragment}}
	testing.expectf(t, slice.equal(names[:], want), "%v != %v", names, want)
}

@(test)
shaders__program__tests__variant_and_attribute_conditions_format_guards :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		program_variant_condition(&test_program, Variants_All{}, context.temp_allocator),
		Maybe(string)(nil),
	)
	testing.expect_value(
		t,
		program_variant_condition(&test_program, Variants_Standing{}, context.temp_allocator),
		Maybe(string)("#if defined(TERRAIN)"),
	)
	testing.expect_value(
		t,
		program_variant_condition(&test_program, Variants_Per_Vertex{}, context.temp_allocator),
		Maybe(string)("#if !defined(HAS_UNIFORM_u_opacity) || !defined(HAS_UNIFORM_u_elevation)"),
	)
	testing.expect_value(
		t,
		program_variant_condition(&test_program, "ELEVATION_COLOR", context.temp_allocator),
		Maybe(string)("#if defined(ELEVATION_COLOR)"),
	)

	expected_attrs := [?]Maybe(string) {
		nil,
		"#if !defined(HAS_UNIFORM_u_opacity)",
		"#if defined(TERRAIN)",
		"#if defined(ELEVATION_COLOR)\n#if !defined(HAS_UNIFORM_u_elevation)",
	}
	for &attr, i in test_program.attributes {
		if i >= len(expected_attrs) {
			break
		}
		testing.expectf(
			t,
			program_attribute_condition(&test_program, &attr, context.temp_allocator) == expected_attrs[i],
			"%s",
			attr.name,
		)
	}
}

@(test)
shaders__program__tests__write_conditional_matches_endif_count_and_propagates_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	write_conditional(&out, nil, "body;\n")
	testing.expect_value(t, strings.to_string(out), "body;\n")

	strings.builder_reset(&out)
	write_conditional(&out, "#if A\n#if B", "body;\n")
	testing.expect_value(t, strings.to_string(out), "#if A\n#if B\nbody;\n#endif\n#endif\n")

	err := try_write_conditional(Maybe(string), &out, "#if A", proc(out: ^strings.Builder) -> Maybe(string) {
		return "boom"
	})
	testing.expectf(t, err == Maybe(string)("boom"), "%v", fmt.tprint(err))
}
