#+test
#+private file
package mln_builtins

import "base:intrinsics"
import "core:math"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

// A positive offset is to the line's right, y down, even between points
// farther apart than an `i16` holds, and stops at the edge of its range.
@(test)
layers__line__layer__tests__a_line_offsets_to_its_right_across_the_tile_coordinate_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		line:               [2]mln_style.Geometry_Coordinate,
		offset:             f64,
		offset_line_points: [2]mln_style.Geometry_Coordinate,
	}
	cases := [?]Case {
		{{{-20, 0}, {20, 0}}, 10.0, {{-20, 10}, {20, 10}}},
		{{{-20_000, 0}, {20_000, 0}}, 10.0, {{-20_000, 10}, {20_000, 10}}},
		{{{0, 32_760}, {100, 32_760}}, 10.0, {{0, max(i16)}, {100, max(i16)}}},
	}
	for &c in cases {
		rings: mln_style.Tile_Feature_Geometry_Collection
		defer mln_style.tile_feature_geometry_collection_destroy(&rings)
		rings.rings = make([dynamic]mln_style.Geometry_Coordinates)
		append(&rings.rings, slice.clone_to_dynamic(c.line[:]))
		expected := c.offset_line_points[:]

		actual := offset_line(&rings, c.offset)
		defer {
			for ring in actual {
				delete(ring)
			}
			delete(actual, context.allocator)
		}
		testing.expectf(
			t,
			len(actual) == 1 && slice.equal(actual[0][:], expected),
			"%v by %v: got %v, expected %v",
			c.line,
			c.offset,
			actual,
			expected,
		)
	}
}

@(test)
layers__line__layer__tests__a_step_ramp_is_as_wide_as_a_device_allows :: proc(t: ^testing.T) {
	testkit.begin(t)
	EXTENT :: f64(mln_style.EXTENT)
	testing.expect_value(t, step_ramp_width(0.0, 1, 16384), BLENDED_RAMP_WIDTH)
	testing.expect_value(t, step_ramp_width(EXTENT, 1, 16384), 1024)
	testing.expect_value(t, step_ramp_width(EXTENT, 4, 16384), 4096)
	testing.expect_value(t, step_ramp_width(EXTENT, 1 << 20, 16384), 16384)
	testing.expect_value(t, step_ramp_width(math.inf_f64(1), 1, 4096), 4096)
	testing.expect_value(t, step_ramp_width(math.nan_f64(), 1, 4096), BLENDED_RAMP_WIDTH)
	testing.expect_value(t, step_ramp_width(EXTENT, 1, 100), 100)
}

// The slots that the layer binds are the programs'.
@(test)
port__layers__line__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	image, has_image := mln_gfx.program_texture_slot(&programs_line_pattern, "image")
	testing.expect(t, has_image, "the pattern program has no image")
	testing.expect_value(t, LINE_LAYER_IMAGE_SLOT, image)
	// The draws bind the dashes there too.
	sdf_image, has_sdf_image := mln_gfx.program_texture_slot(&programs_line_sdf, "image")
	testing.expect(t, has_sdf_image, "the SDF program has no image")
	testing.expect_value(t, LINE_LAYER_IMAGE_SLOT, sdf_image)
	line_ramp, has_line_ramp := mln_gfx.program_texture_slot(&programs_line, "color_ramp")
	testing.expect(t, has_line_ramp, "the line program has no color_ramp")
	testing.expect_value(t, LINE_LAYER_LINE_RAMP_SLOT, line_ramp)
	sdf_ramp, has_sdf_ramp := mln_gfx.program_texture_slot(&programs_line_sdf, "color_ramp")
	testing.expect(t, has_sdf_ramp, "the SDF program has no color_ramp")
	testing.expect_value(t, LINE_LAYER_SDF_RAMP_SLOT, sdf_ramp)
	for program in ([]^mln_gfx.Program{&programs_line, &programs_line_pattern}) {
		shadow, has_shadow := mln_gfx.program_texture_slot(program, "shadow_map")
		testing.expect(t, has_shadow, "the program has no shadow_map")
		testing.expect_value(t, LINE_LAYER_LINE_SHADOW_SLOT, shadow)
	}
	sdf_shadow, has_sdf_shadow := mln_gfx.program_texture_slot(&programs_line_sdf, "shadow_map")
	testing.expect(t, has_sdf_shadow, "the SDF program has no shadow_map")
	testing.expect_value(t, LINE_LAYER_SDF_SHADOW_SLOT, sdf_shadow)
	for programs in ([][2]^mln_gfx.Program{{&programs_line, &programs_line_buffer}, {&programs_line_viewport, &programs_line_viewport_buffer}, {&programs_line_pattern, &programs_line_pattern_buffer}, {&programs_line_pattern_viewport, &programs_line_pattern_viewport_buffer}, {&programs_line_sdf, &programs_line_sdf_buffer}, {&programs_line_sdf_viewport, &programs_line_sdf_viewport_buffer}}) {
		rows, has_rows := mln_gfx.program_texture_slot(programs[0], "feature_rows")
		testing.expect(t, has_rows, "the program has no feature_rows")
		testing.expect_value(t, LINE_ROW_TEXTURE, rows)
		buffer, has_buffer := mln_gfx.program_vertices_binding(programs[1], "featureRows")
		testing.expect(t, has_buffer, "the program has no featureRows")
		testing.expect_value(t, LINE_ROW_BUFFER, buffer)
	}
}

// The defines that the layer sets are the programs'.
@(test)
port__layers__line__programs__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_clip, has_tile_clip := mln_gfx.program_define(&programs_line, "TILE_CLIP")
	testing.expect(t, has_tile_clip, "the program has no TILE_CLIP")
	testing.expect_value(t, LINE_PROGRAMS_TILE_CLIP, tile_clip)
	line_gradient, has_line_gradient := mln_gfx.program_define(&programs_line, "LINE_GRADIENT")
	testing.expect(t, has_line_gradient, "the program has no LINE_GRADIENT")
	testing.expect_value(t, LINE_GRADIENT, line_gradient)
	line_height, has_line_height := mln_gfx.program_define(&programs_line, "LINE_HEIGHT")
	testing.expect(t, has_line_height, "the program has no LINE_HEIGHT")
	testing.expect_value(t, LINE_HEIGHT, line_height)
	shadows, has_shadows := mln_gfx.program_define(&programs_line, "SHADOWS")
	testing.expect(t, has_shadows, "the program has no SHADOWS")
	testing.expect_value(t, LINE_SHADOWS, shadows)
	for program in ([]^mln_gfx.Program{&programs_line, &programs_line_pattern, &programs_line_sdf}) {
		source, has_source := mln_gfx.program_define(program, SOURCE_ROWS_DEFINE)
		testing.expect(t, has_source, "the program has no SOURCE_ROWS")
		testing.expect_value(t, SOURCE_ROWS, source)
	}
}

// The buffers that the programs' initializers make through the generic procs and
// `line_props`: each layer's draws write one buffer of draws and one of tiles, of
// the unions' elements.
@(test)
port__layers__line__programs__buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_buffers :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		blocks: []^mln_gfx.Block,
		names: []string,
		loc := #caller_location,
	) {
		if !testing.expect_value(t, len(program.buffers), len(blocks), loc) do return
		for &buffer, i in program.buffers {
			testing.expect_value(t, buffer.name, names[i], loc)
			testing.expect_value(t, mln_gfx.program_buffer_block(&buffer), blocks[i], loc)
			stride := mln_gfx.program_buffer_stride(&buffer)
			expected: Maybe(int)
			switch names[i] {
			case "drawableVector":
				expected = 112
			case "tilePropsVector":
				expected = 64
			}
			testing.expect(t, stride == expected, names[i], loc = loc)
		}
	}
	props, shadow := &line_evaluated_props_ubo_block, &line_shadow_ubo_block
	expect_buffers(t, &programs_line, {&line_drawable_ubo_block, props, shadow}, {"drawableVector", "props", "shadow"})
	expect_buffers(
		t,
		&programs_line_pattern,
		{&line_pattern_drawable_ubo_block, &line_pattern_tile_props_ubo_block, props, shadow},
		{"drawableVector", "tilePropsVector", "props", "shadow"},
	)
	expect_buffers(
		t,
		&programs_line_sdf,
		{&line_sdf_drawable_ubo_block, &line_sdf_tile_props_ubo_block, props, shadow},
		{"drawableVector", "tilePropsVector", "props", "shadow"},
	)
}

// The paint values of a line layer without any in its style, but those that its
// layer's hooks below don't read.
default_paint :: proc() -> mln_style.Line_Paint_Properties(.Possibly_Evaluated) {
	return {
		line_color = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_COLOR,
		line_gap_width = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_GAP_WIDTH,
		line_layer_opacity = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_LAYER_OPACITY,
		line_lighting_mix = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_LIGHTING_MIX,
		line_offset = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_OFFSET,
		line_opacity = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_OPACITY,
		line_translate = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_TRANSLATE,
		line_translate_anchor = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_TRANSLATE_ANCHOR,
		line_width = mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_WIDTH,
	}
}

// A layer draws where its lines have a width, a color and an opacity, a value
// that differs by feature counting as one that shows, and drapes by the bearing
// where the view moves them. A layer without a lighting mix of its own names
// none. A changed layer has a new color ramp.
@(test)
port__layers__line__layer__draws_what_has_a_width_a_color_and_an_opacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	evaluate :: proc(
		paint: mln_style.Line_Paint_Properties(.Possibly_Evaluated),
		layer_changed := false,
		pitch_alignment: Maybe(mln_style.Alignment_Type) = nil,
	) -> (
		evaluation: mln_engine.Evaluation,
		ramp: u64,
	) {
		type := &render_line_layer_type
		style: mln_style.Layer_Style(mln_style.Line)
		if alignment, ok := pitch_alignment.?; ok {
			style.layout.line_pitch_alignment = alignment
		}
		values := mln_engine.Layer_Values(mln_style.Line) {
			style = &style,
		}
		layer := type.new(&values, context.allocator)
		defer type.destroy(&layer)
		evaluated := mln_engine.Evaluated_Layer(mln_style.Line) {
			paint = paint,
		}
		parameters := mln_style.property_evaluation_parameters_make(1.0)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		parameters.layer_changed = layer_changed
		evaluation = type.evaluate(&layer, {values = &values, parameters = &parameters, evaluated = &evaluated})
		return evaluation, layer.color_ramp_version
	}
	expect_draws :: proc(
		t: ^testing.T,
		paint: mln_style.Line_Paint_Properties(.Possibly_Evaluated),
		draws: bool,
		by_bearing := false,
		lighting_mix: Maybe(f32) = nil,
		casts := true,
		loc := #caller_location,
	) {
		expected := mln_engine.EVALUATION_TRANSLUCENT if draws else mln_engine.EVALUATION_NONE
		expected.drapes_by_bearing = by_bearing
		expected.lighting_mix = lighting_mix
		expected.casts_shadow = draws && casts
		evaluation, ramp := evaluate(paint)
		testing.expect_value(t, evaluation, expected, loc)
		testing.expect_value(t, ramp, 0, loc)
	}
	expect_draws(t, default_paint(), true)
	_, ramp := evaluate(default_paint(), true)
	testing.expect_value(t, ramp, 1)

	paint := default_paint()
	paint.line_width = f32(0.0)
	expect_draws(t, paint, false)
	paint.line_width = mln_style.Evaluated_Per_Feature(f32){}
	expect_draws(t, paint, true)

	paint = default_paint()
	paint.line_opacity = f32(0.0)
	expect_draws(t, paint, false)
	paint.line_opacity = mln_style.Evaluated_Per_Feature(f32){}
	expect_draws(t, paint, true)

	paint = default_paint()
	paint.line_color = mln_style.color_rgba(0.0, 0.0, 0.0, 0.0)
	expect_draws(t, paint, false)
	paint.line_color = mln_style.Evaluated_Per_Feature(mln_style.Color){}
	expect_draws(t, paint, true)

	paint = default_paint()
	paint.line_layer_opacity = f32(0.0)
	expect_draws(t, paint, false)
	paint.line_layer_opacity = f32(0.5)
	expect_draws(t, paint, true, casts = false)

	evaluation, _ := evaluate(default_paint(), pitch_alignment = .Map)
	testing.expect(t, evaluation.casts_shadow, "a line in the map plane casts")
	evaluation, _ = evaluate(default_paint(), pitch_alignment = .Viewport)
	testing.expect(t, !evaluation.casts_shadow, "a line that faces the viewport casts nothing")

	paint = default_paint()
	paint.line_lighting_mix = f32(0.0)
	expect_draws(t, paint, true, lighting_mix = f32(0.0))

	paint = default_paint()
	paint.line_translate_anchor = mln_style.Translate_Anchor_Type.Viewport
	expect_draws(t, paint, true)
	paint.line_translate = [2]f32{0.0, 3.0}
	expect_draws(t, paint, true, by_bearing = true)
	paint.line_width = f32(0.0)
	expect_draws(t, paint, false, by_bearing = true)
	paint.line_translate_anchor = mln_style.Translate_Anchor_Type.Map
	expect_draws(t, paint, false)
}

// A tile keeps its draw while the layer draws in its passes, but the opaque
// one, and has the ramp it was made of.
@(test)
port__layers__line__layer__a_tile_keeps_its_draw_with_its_passes_and_ramp :: proc(t: ^testing.T) {
	testkit.begin(t)
	type := &render_line_layer_type
	evaluated: mln_engine.Evaluated_Layer(mln_style.Line)
	values := mln_engine.Layer_Values(mln_style.Line) {
		evaluated = &evaluated,
	}
	// The engine's `Render_Layer_Base`, whose name it keeps to itself.
	base: intrinsics.type_elem_type(intrinsics.type_field_type(mln_engine.Tile_Cx(mln_style.Line), "base"))
	frame: mln_engine.Layer_Frame
	cx := mln_engine.Tile_Cx(mln_style.Line) {
		base   = &base,
		values = &values,
		frame  = &frame,
	}
	layer := type.new(&values, context.allocator)
	defer type.destroy(&layer)
	layer.color_ramp_version = 2
	translucent := mln_engine.Passes{.Translucent}
	tile := Line_Tile {
		passes = translucent,
	}
	testing.expect(t, !type.keeps(&layer, &cx, &tile), "a layer in no pass")
	evaluated.render_passes = translucent
	testing.expect(t, type.keeps(&layer, &cx, &tile), "the same pass")
	evaluated.render_passes = mln_engine.PASSES_ALL
	testing.expect(t, type.keeps(&layer, &cx, &tile), "the opaque pass too")
	tile.color_ramp_version = 2
	testing.expect(t, type.keeps(&layer, &cx, &tile), "the same ramp")
	tile.color_ramp_version = 1
	testing.expect(t, !type.keeps(&layer, &cx, &tile), "a ramp before")
	tile.color_ramp_version = nil
	base.writes_late_depth = true
	testing.expect(t, type.keeps(&layer, &cx, &tile), "a translucent layer writes no depth")
	evaluated.paint.line_layer_opacity = 1.0
	testing.expect(t, !type.keeps(&layer, &cx, &tile), "a later volume needs its depth")
	base.writes_late_depth = false
	shadow: mln_engine.Frame_Shadow
	frame.shadow = &shadow
	testing.expect(t, type.keeps(&layer, &cx, &tile), "a line on the ground casts nothing")
	tile.map_aligned = true
	testing.expect(t, !type.keeps(&layer, &cx, &tile), "a shadow needs its depth")
}

// A query hits a line, in the middle of the tile and of an upright view, as far
// from it as half its width, and its gap, reach, where its offset and its
// translation draw it.
@(test)
port__layers__line__layer__a_query_hits_a_line_where_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		width, gap, offset: f32,
		translate:          [2]f32,
		anchor:             mln_style.Translate_Anchor_Type,
		bearing:            f64, // In degrees.
		// The query's point, in tile units, 16 to a pixel, from the middle of the
		// line, which goes 20 pixels to its left and right.
		query:              [2]i16,
		hits:               bool,
	}
	cases := [?]Case {
		{10, 0, 0, {}, .Map, 0, {0, 79}, true},
		{10, 0, 0, {}, .Map, 0, {0, 81}, false},
		{10, 0, 0, {}, .Map, 0, {0, -79}, true},
		{10, 0, 0, {}, .Map, 0, {0, -81}, false},
		// A line on each side of the gap.
		{4, 20, 0, {}, .Map, 0, {0, 223}, true},
		{4, 20, 0, {}, .Map, 0, {0, 225}, false},
		// The line's right is down.
		{4, 0, 10, {}, .Map, 0, {0, 191}, true},
		{4, 0, 10, {}, .Map, 0, {0, 193}, false},
		{4, 0, 10, {}, .Map, 0, {0, 129}, true},
		{4, 0, 10, {}, .Map, 0, {0, 127}, false},
		{4, 0, -10, {}, .Map, 0, {0, -160}, true},
		{4, 0, -10, {}, .Map, 0, {0, 160}, false},
		{4, 0, 0, {20, 5}, .Map, 0, {600, 80}, true},
		{4, 0, 0, {20, 5}, .Map, 0, {-300, 80}, false},
		{4, 0, 0, {20, 5}, .Map, 0, {0, -80}, false},
		// With east up, the map's south is the view's right.
		{4, 0, 0, {40, 0}, .Map, 90, {640, 0}, true},
		{4, 0, 0, {40, 0}, .Viewport, 90, {0, 640}, true},
		{4, 0, 0, {40, 0}, .Viewport, 90, {0, -640}, false},
		{4, 0, 0, {40, 0}, .Viewport, 90, {640, 0}, false},
	}
	for c in cases {
		paint := default_paint()
		paint.line_width, paint.line_gap_width, paint.line_offset = c.width, c.gap, c.offset
		paint.line_translate, paint.line_translate_anchor = c.translate, c.anchor
		hit := hit_at(paint, c.bearing, c.query)
		testing.expectf(t, hit == c.hits, "%v: %v", c, hit)
	}
}

// Whether a query at the tile units `query` from the middle of the tile 0/0/0,
// which the view fills at 16 units a pixel, `bearing` degrees up, hits the line
// from 20 pixels to the left of there to 20 pixels to the right.
hit_at :: proc(paint: mln_style.Line_Paint_Properties(.Possibly_Evaluated), bearing: f64, query: [2]i16) -> bool {
	SIZE :: 512
	CENTER :: i16(mln_style.EXTENT / 2)
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {SIZE, SIZE})
	center, _ := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 0.0)
	mln_engine.transform_state_set_bearing_rad(&state, math.to_radians(bearing))
	view := mln_engine.view_clone(&state.view)
	defer mln_engine.view_destroy(&view)
	region := mln_engine.Query_Region {
		geometry             = {CENTER + query},
		view                 = &view,
		pixels_to_tile_units = f32(mln_style.EXTENT / SIZE),
	}

	type := &render_line_layer_type
	evaluated := mln_engine.Evaluated_Layer(mln_style.Line) {
		paint = paint,
	}
	values := mln_engine.Layer_Values(mln_style.Line) {
		evaluated = &evaluated,
	}
	layer := type.new(&values, context.allocator)
	defer type.destroy(&layer)
	geometry := collection({{{CENTER - 320, CENTER}, {CENTER + 320, CENTER}}})
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	feature := test_feature_make(.Line_String, &geometry)
	defer test_feature_destroy(&feature)
	feature_state: mln_style.Feature_State
	hit := type.hit(&layer, &values, &region, &feature.geometry_tile_feature, &geometry, &feature_state)
	_, in_place := hit.(mln_engine.Hit_In_Place)
	return in_place
}
