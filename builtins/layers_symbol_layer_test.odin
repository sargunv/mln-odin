#+test
#+private file
package mln_builtins

import "core:math"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

order_key :: proc(sort_key: f32, is_text: bool, x: i64) -> Draw_Order_Key {
	return {sort_key = sort_key, is_text = is_text, tile_id = mln_engine.unwrapped_tile_id_make(1, x, 0)}
}

@(test)
layers__symbol__layer__tests__both_icon_kinds_have_the_same_draw_order_relative_to_other_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	plain := order_key(5.0, false, 0)
	sdf := order_key(5.0, false, 0)
	next := order_key(5.0, false, 1)
	testing.expect_value(t, draw_order_key_cmp(plain, sdf), slice.Ordering.Equal)
	testing.expect_value(t, draw_order_key_cmp(plain, next), slice.Ordering.Less)
	testing.expect_value(t, draw_order_key_cmp(sdf, next), slice.Ordering.Less)
	testing.expect_value(t, draw_order_key_cmp(next, order_key(5.0, true, 0)), slice.Ordering.Less)
}

@(test)
layers__symbol__layer__tests__draw_order_puts_nan_first_and_treats_both_zeros_as_equal :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := order_key(math.nan_f32(), true, 1)
	zero := order_key(0.0, false, 0)
	testing.expect_value(t, draw_order_key_cmp(first, zero), slice.Ordering.Less)
	negative_zero := math.copy_sign(f32(0.0), f32(-1.0))
	testing.expect_value(t, draw_order_key_cmp(zero, order_key(negative_zero, false, 0)), slice.Ordering.Equal)
}

// Tiles that arrive on different frames, without a `symbol-sort-key`, still draw all
// icons before all text.
@(test)
layers__symbol__layer__tests__cross_tile_sort_groups_all_icons_before_text_regardless_of_arrival_order :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Each draw's tile, and whether it draws text.
	arrived := [?]struct {
		x:       i64,
		is_text: bool,
	}{{2, false}, {2, true}, {0, false}, {0, true}, {1, false}, {1, true}}
	draws: [len(arrived)]Ordered_Draw
	for draw, i in arrived {
		draws[i] = {order_key(0.0, draw.is_text, draw.x), i, nil}
	}
	sort_ordered_draws(draws[:])
	order: [len(arrived)]int
	for draw, i in draws {
		order[i] = draw.tile_index
	}
	testing.expect_value(t, order, [len(arrived)]int{2, 4, 0, 3, 5, 1})
}

// The layer's constant slots are those that its programs have.
@(test)
port__layers__symbol__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_slot :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
		expected: mln_gfx.Texture_Slot,
		loc := #caller_location,
	) {
		slot, ok := mln_gfx.program_texture_slot(program, name)
		testing.expect(t, ok, name, loc = loc)
		testing.expect_value(t, slot, expected, loc)
	}
	expect_slot(t, &programs_symbol_sdf, "ground_depth", SYMBOL_LAYER_GROUND_DEPTH_SLOT)
	expect_slot(t, &programs_symbol_sdf, "texture", SYMBOL_LAYER_TEXTURE_SLOT)
	expect_slot(t, &programs_symbol_text_and_icon, "texture_icon", SYMBOL_LAYER_TEXTURE_ICON_SLOT)

	// `push_draws` and `prepare` bind the slots that they look up in one program to
	// draws of all three, so the three number their textures alike.
	expect_slot(t, &programs_symbol_icon, "ground_depth", SYMBOL_LAYER_GROUND_DEPTH_SLOT)
	expect_slot(t, &programs_symbol_icon, "texture", SYMBOL_LAYER_TEXTURE_SLOT)
	expect_slot(t, &programs_symbol_text_and_icon, "ground_depth", SYMBOL_LAYER_GROUND_DEPTH_SLOT)
	expect_slot(t, &programs_symbol_text_and_icon, "texture", SYMBOL_LAYER_TEXTURE_SLOT)
	for program in ([?]^mln_gfx.Program{&programs_symbol_icon, &programs_symbol_sdf, &programs_symbol_text_and_icon}) {
		expect_slot(t, program, "feature_rows", SYMBOL_ROW_TEXTURE)
	}
	for program in ([?]^mln_gfx.Program{&programs_symbol_icon_buffer, &programs_symbol_sdf_buffer, &programs_symbol_text_and_icon_buffer}) {
		expect_slot(t, program, "ground_depth", SYMBOL_LAYER_GROUND_DEPTH_SLOT)
		expect_slot(t, program, "texture", SYMBOL_LAYER_TEXTURE_SLOT)
		buffer, ok := mln_gfx.program_vertices_binding(program, "featureRows")
		testing.expect(t, ok, "the program has no featureRows")
		testing.expect_value(t, buffer, SYMBOL_ROW_BUFFER)
	}
}

// A tile's segments draw apart, each in the order of its vertices, where the
// layer sorts them or where its icons turn with the map and don't; else each
// buffer draws whole. Without a constant key or a sort, their keys are equal, which
// keeps them in the order they were added.
@(test)
port__layers__symbol__layer__a_tile_draws_its_segments_in_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		constant_sort_key, sort_segments: bool,
		expected:                         []Draw_Group,
	}

	fill :: proc(triangles: ^Triangles, segments: [][2]int) {
		for offset_and_key in segments {
			segment := segment_base_make(offset_and_key[0], 0)
			segment.sort_key = f32(offset_and_key[1])
			append(&triangles.segments, segment)
		}
	}
	// Vertices and sort keys.
	mixed, turning, plain := buffer_default(), buffer_default(), buffer_default()
	empty := buffer_default()
	defer {
		buffer_destroy(&mixed)
		buffer_destroy(&turning)
		buffer_destroy(&plain)
		buffer_destroy(&empty)
	}
	fill(&mixed.triangles, {{4, 30}, {12, 10}})
	fill(&mixed.map_triangles, {{0, 40}, {8, 20}})
	fill(&turning.map_triangles, {{0, 7}, {4, 6}})
	fill(&plain.triangles, {{0, 9}, {4, 8}})

	cases := [?]Case {
		{
			false,
			false,
			{
				{.Icon_RGBA, true, 0, 0},
				{.Icon_RGBA, false, 0, 0},
				{.Icon_RGBA, true, 0, 1},
				{.Icon_RGBA, false, 0, 1},
				{.Icon_SDF, true, 0, nil},
				{.Text, false, 0, nil},
			},
		},
		{
			true,
			false,
			{
				{.Icon_RGBA, true, 40, 0},
				{.Icon_RGBA, false, 30, 0},
				{.Icon_RGBA, true, 20, 1},
				{.Icon_RGBA, false, 10, 1},
				{.Icon_SDF, true, 7, nil},
				{.Text, false, 9, nil},
			},
		},
		{
			false,
			true,
			{
				{.Icon_RGBA, true, 40, 0},
				{.Icon_RGBA, false, 30, 0},
				{.Icon_RGBA, true, 20, 1},
				{.Icon_RGBA, false, 10, 1},
				{.Icon_SDF, true, 7, 0},
				{.Icon_SDF, true, 6, 1},
				{.Text, false, 9, 0},
				{.Text, false, 8, 1},
			},
		},
	}
	for c in cases {
		groups: [dynamic]Draw_Group
		defer delete(groups)
		add_draw_groups(&groups, &mixed, .Icon_RGBA, c.constant_sort_key, c.sort_segments)
		add_draw_groups(&groups, &turning, .Icon_SDF, c.constant_sort_key, c.sort_segments)
		add_draw_groups(&groups, &empty, .Icon_SDF, c.constant_sort_key, c.sort_segments)
		add_draw_groups(&groups, &plain, .Text, c.constant_sort_key, c.sort_segments)
		if !testing.expect_value(t, len(groups), len(c.expected)) {
			continue
		}
		for expected, i in c.expected {
			testing.expectf(t, groups[i] == expected, "%d: %v, not %v", i, groups[i], expected)
		}
	}
}

// A layer draws where its icons or its text have an opacity and they or their
// halos have a color, a value that differs by feature counting as one that
// shows.
@(test)
port__layers__symbol__layer__draws_what_has_a_color_and_an_opacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	draws :: proc(paint: mln_style.Symbol_Paint_Properties(.Possibly_Evaluated)) -> bool {
		type := &render_symbol_layer_type
		style: mln_style.Layer_Style(mln_style.Symbol)
		values := mln_engine.Layer_Values(mln_style.Symbol) {
			style = &style,
		}
		layer := type.new(&values, context.allocator)
		defer type.destroy(&layer)
		evaluated := mln_engine.Evaluated_Layer(mln_style.Symbol) {
			paint = paint,
		}
		parameters := mln_style.property_evaluation_parameters_make(1.0)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		cx := mln_engine.Evaluate_Cx(mln_style.Symbol) {
			values     = &values,
			parameters = &parameters,
			evaluated  = &evaluated,
		}
		evaluated.paint.symbol_lighting_mix = f32(0.25)
		evaluation := type.evaluate(&layer, cx)
		expected := mln_engine.EVALUATION_TRANSLUCENT
		expected.lighting_mix = f32(0.25)
		return evaluation == expected
	}
	CLEAR := mln_style.color_rgba(0.0, 0.0, 0.0, 0.0)
	BLACK := mln_style.COLOR_BLACK
	hidden := mln_style.Symbol_Paint_Properties(.Possibly_Evaluated) {
		icon_opacity    = f32(0.0),
		icon_color      = BLACK,
		icon_halo_color = BLACK,
		text_opacity    = f32(0.0),
		text_color      = BLACK,
		text_halo_color = BLACK,
	}
	testing.expect(t, !draws(hidden), "no opacity")

	icons := hidden
	icons.icon_opacity = f32(0.5)
	testing.expect(t, draws(icons), "icons")
	icons.icon_color = CLEAR
	testing.expect(t, draws(icons), "only the icons' halos")
	icons.icon_halo_color = CLEAR
	testing.expect(t, !draws(icons), "icons without a color")
	icons.icon_color = mln_style.Evaluated_Per_Feature(mln_style.Color){}
	testing.expect(t, draws(icons), "an icon color that differs by feature")

	text := hidden
	text.text_opacity = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect(t, draws(text), "text of an opacity that differs by feature")
	text.text_color = CLEAR
	testing.expect(t, draws(text), "only the text's halos")
	text.text_halo_color = CLEAR
	testing.expect(t, !draws(text), "text without a color")
	// A halo color that differs by feature counts as the default, which is clear.
	text.text_halo_color = mln_style.Evaluated_Per_Feature(mln_style.Color){}
	testing.expect(t, !draws(text), "a halo color that differs by feature")
}
