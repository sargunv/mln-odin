#+test
#+private file
package mln_backends_d3d12_tests_unit

// What `compose` writes for a stage. The package always has the programs' HLSL:
// build.sh defines `MLN_GFX_HLSL` for it.

import "core:strings"
import "core:testing"

import mln_d3d12 "mln:backends/d3d12"
import mln_builtins "mln:builtins"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

#assert(mln_gfx.FEATURE_HLSL, "the shaders are missing: build with -define:MLN_GFX_HLSL=true")

// The `stage` of the variant of `program` whose `uniforms` aren't per vertex, in
// temp memory. A failure to compose it fails the test and is the empty text.
composed :: proc(
	t: ^testing.T,
	program: ^mln_gfx.Program,
	uniforms: []mln_gfx.Property,
	projection: mln_gfx.Projection_Variant,
	stage: mln_gfx.Stage,
	loc := #caller_location,
) -> string {
	key := mln_gfx.program_variant_key(program, uniforms, projection)
	text, err := mln_d3d12.testing_compose(&key, stage, program.sources.hlsl, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", program.name, err, loc = loc)
	return text
}

expect_contains :: proc(t: ^testing.T, text: string, part: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(text, part), "no %q in:\n%s", part, text, loc = loc)
}

expect_lacks :: proc(t: ^testing.T, text: string, part: string, loc := #caller_location) {
	testing.expectf(t, !strings.contains(text, part), "%q is in:\n%s", part, text, loc = loc)
}

@(test)
shaders__hlsl__tests__a_union_stride_pads_the_block_to_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertex := composed(t, &mln_builtins.programs_fill_outline_instanced, nil, .Mercator, .Vertex)
	expect_contains(t, vertex, "struct FillOutlineDrawableUBO_48 {")
	expect_contains(t, vertex, "    float4 mln_pad[2];\n};")
	expect_contains(t, vertex, "StructuredBuffer<FillOutlineDrawableUBO_48> drawableVector")
}

@(test)
shaders__hlsl__tests__a_stage_declares_only_what_it_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertex := composed(t, &mln_builtins.programs_circle, nil, .Terrain, .Vertex)
	expect_contains(t, vertex, "ConstantBuffer<GlobalPaintParamsUBO> paintParams : register(b0, space0);")
	expect_contains(t, vertex, "StructuredBuffer<CircleDrawableUBO> drawableVector : register(t0, space1);")
	expect_contains(t, vertex, "StructuredBuffer<ProjectionUBO> projectionVector : register(t2, space1);")
	expect_contains(t, vertex, "ConstantBuffer<CircleEvaluatedPropsUBO> props : register(b4, space1);")
	expect_contains(t, vertex, "Texture2D<float4> ground_depth_texture : register(t1, space3);")
	// A texture that is read by texel needs no sampler.
	expect_lacks(t, vertex, "ground_depth_sampler")

	fragment := composed(t, &mln_builtins.programs_circle, nil, .Terrain, .Fragment)
	expect_contains(t, fragment, "ConstantBuffer<CircleEvaluatedPropsUBO> props : register(b4, space1);")
	expect_lacks(t, fragment, "drawableVector")
	expect_lacks(t, fragment, "projectionVector")
	expect_lacks(t, fragment, "ground_depth_texture")
	expect_lacks(t, fragment, "struct VertexInput")
}

@(test)
shaders__hlsl__tests__a_variant_reads_the_feature_index_only_for_data_driven_paint :: proc(t: ^testing.T) {
	testkit.begin(t)
	circle := &mln_builtins.programs_circle
	per_vertex := composed(t, circle, nil, .Terrain, .Vertex)
	expect_contains(t, per_vertex, "    float2 a_extrude : LOC0;\n")
	expect_contains(t, per_vertex, "    int2 a_pos : LOC1;\n")
	expect_contains(t, per_vertex, "    uint a_feature : LOC2;\n")
	expect_contains(t, per_vertex, "Texture2D<float4> feature_rows_texture : register(t0, space3);\n")
	expect_contains(t, per_vertex, "    float a_ground_height : LOC3;\n")

	all_uniforms := composed(t, circle, circle.properties, .Mercator, .Vertex)
	expect_contains(t, all_uniforms, "    float2 a_extrude : LOC0;\n")
	expect_contains(t, all_uniforms, "    int2 a_pos : LOC1;\n")
	expect_lacks(t, all_uniforms, "a_feature : LOC")
	expect_lacks(t, all_uniforms, "feature_rows_texture : register")
	expect_lacks(t, all_uniforms, "a_ground_height : LOC")
}

@(test)
shaders__hlsl__tests__a_pulled_program_reads_its_vertices_as_words_and_omits_vertex_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertex := composed(t, &mln_builtins.programs_fill_extrusion_pulled, nil, .Mercator, .Vertex)
	expect_contains(t, vertex, "StructuredBuffer<uint> wallVertices : register(t5, space2);")
	expect_contains(t, vertex, "StructuredBuffer<float4> featureRows : register(t6, space2);")
	expect_contains(t, vertex, "cbuffer DrawOffsets : register(b1, space4)")
	expect_lacks(t, vertex, "struct VertexInput")
}

@(test)
shaders__hlsl__tests__uses_draw_offsets_matches_whole_identifiers_outside_comments :: proc(t: ^testing.T) {
	testkit.begin(t)
	uses := mln_d3d12.testing_uses_draw_offsets
	testing.expect(t, uses({"uint v = vertex_id + first_vertex;"}))
	testing.expect(t, uses({"uint i = instance_id + first_instance;"}))
	testing.expect(t, !uses({"uint my_first_vertex = 0; uint first_instance_id = 1;"}))
	testing.expect(t, !uses({"// first_vertex\n/* first_instance */ uint x = 0;"}))
	testing.expect(t, uses({"/* comment */ uint i = first_instance;"}))
}
