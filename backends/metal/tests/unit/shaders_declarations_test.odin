#+build darwin
#+test
#+private file
package mln_backends_metal_tests_unit

import "core:strings"
import "core:testing"

import mln_mtl "mln:backends/metal"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(test)
shaders__declarations__tests__a_union_stride_pads_the_block_to_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	blocks, err := mln_mtl.testing_blocks(&mln_builtins.programs_fill_outline_instanced, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%v", err) do return
	testing.expectf(
		t,
		strings.contains(blocks, "    float corner_distance;\n    float4 union_pad0;\n    float4 union_pad1;\n"),
		"%s",
		blocks,
	)
	testing.expect(
		t,
		strings.contains(blocks, "static_assert(sizeof(FillOutlineDrawableUBO) == 48, \"wrong size\");\n"),
	)
}

@(test)
shaders__declarations__tests__a_stage_takes_what_it_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		mln_mtl.testing_parameters(&mln_builtins.programs_circle, .Vertex, context.temp_allocator),
		", device const GlobalPaintParamsUBO& paintParams [[buffer(0)]]\n" +
		", device const uint32_t& uboIndex [[buffer(1)]]\n" +
		", device const CircleDrawableUBO* drawableVector [[buffer(2)]]\n" +
		", device const ProjectionUBO* projectionVector [[buffer(4)]]\n" +
		", device const CircleEvaluatedPropsUBO& props [[buffer(5)]]\n" +
		"#if !defined(HAS_UNIFORM_u_color) || !defined(HAS_UNIFORM_u_radius) || !defined(HAS_UNIFORM_u_blur) || " +
		"!defined(HAS_UNIFORM_u_opacity) || !defined(HAS_UNIFORM_u_stroke_color) || " +
		"!defined(HAS_UNIFORM_u_stroke_width) || !defined(HAS_UNIFORM_u_stroke_opacity)\n" +
		", texture2d<float, access::read> feature_rows [[texture(0)]]\n" +
		"#endif\n" +
		"#if defined(TERRAIN)\n" +
		", texture2d<float, access::read> ground_depth [[texture(1)]]\n" +
		"#endif\n",
	)
	testing.expect_value(
		t,
		mln_mtl.testing_parameters(&mln_builtins.programs_circle, .Fragment, context.temp_allocator),
		", device const GlobalPaintParamsUBO& paintParams [[buffer(0)]]\n" +
		", device const CircleEvaluatedPropsUBO& props [[buffer(5)]]\n",
	)
}

@(test)
shaders__declarations__tests__a_variant_reads_the_feature_index_only_for_data_driven_paint :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := mln_mtl.testing_vertex_input(&mln_builtins.programs_circle, context.temp_allocator)
	testing.expectf(t, strings.contains(input, "    float2 extrude [[attribute(0)]];\n"), "%s", input)
	testing.expectf(t, strings.contains(input, "    short2 pos [[attribute(1)]];\n"), "%s", input)
	guard := mln_gfx.program_variant_condition(
		&mln_builtins.programs_circle,
		mln_gfx.Variants_Per_Vertex{},
		context.temp_allocator,
	)
	feature := strings.concatenate(
		{guard.? or_else "", "\n    uint feature [[attribute(2)]];\n#endif\n"},
		context.temp_allocator,
	)
	testing.expect(t, guard != nil && strings.contains(input, feature))
	testing.expect(
		t,
		strings.contains(input, "#if defined(TERRAIN)\n    float ground_height [[attribute(3)]];\n#endif\n"),
	)
}

@(test)
shaders__declarations__tests__a_pulled_program_reads_its_vertices_as_words :: proc(t: ^testing.T) {
	testkit.begin(t)
	pulled := &mln_builtins.programs_fill_extrusion_pulled
	vertex := mln_mtl.testing_parameters(pulled, .Vertex, context.temp_allocator)
	testing.expectf(t, strings.contains(vertex, ", device const uint* wallVertices [[buffer(7)]]\n"), "%s", vertex)
	paint ::
		"#if !defined(HAS_UNIFORM_u_base) || !defined(HAS_UNIFORM_u_color) || !defined(HAS_UNIFORM_u_height) || !defined(HAS_UNIFORM_u_opacity) || !defined(HAS_UNIFORM_u_roof_color)\n" +
		", device const float4* featureRows [[buffer(8)]]\n#endif\n"
	testing.expectf(t, strings.contains(vertex, paint), "%s", vertex)
	testing.expect_value(t, mln_mtl.testing_vertex_input(pulled, context.temp_allocator), "")
}
