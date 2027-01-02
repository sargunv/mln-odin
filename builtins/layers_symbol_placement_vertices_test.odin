#+test
#+private file
package mln_builtins

import "core:fmt"
import "core:math/linalg"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A bucket with text, placed at points or `along_line`, whose labels
// may turn upright. Free it with `symbol_bucket_destroy`.
bucket :: proc(along_line: bool) -> Symbol_Bucket {
	layout: mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)
	if along_line {
		layout.symbol_placement = mln_style.Symbol_Placement_Type.Line
	}
	paint_properties: mln_style.Sorted_Map(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol))
	text_size: mln_style.Property_Value(f32) = f32(16.0)
	icon_size: mln_style.Property_Value(f32) = f32(1.0)
	bucket_ := symbol_bucket_make(
		{
			layout = shared_symbol_layout_properties_create(layout),
			paint_properties = &paint_properties,
			text_size = &text_size,
			icon_size = &icon_size,
			zoom = 6.0,
			canonical = mln_style.canonical_tile_id_make(6, 18, 24),
			tile_pixel_ratio = 1.0,
			leader_id = support.shared_string_create("test"),
			source_layer_name = support.shared_string_create(""),
			camera_filter = nil,
		},
		{allow_vertical_placement = true},
		{},
		{},
		{},
	)
	append(&bucket_.text.triangles.segments, segment_base_make(0, 0))
	return bucket_
}

// Free the view with `mln_engine.view_destroy`.
view_at :: proc(lon: f64) -> mln_engine.View {
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {width = 512, height = 512})
	center, err := mln_style.unwrapped_lat_lng_make(39.0, lon)
	fmt.assertf(err == nil, "%v is no valid longitude", lon)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 6.5)
	return mln_engine.view_clone(&state.view)
}

// Updates for frames: each lays `bucket` out at a view, after an
// update of the opacities or not, over the ground or not, and says
// whether that changed its positions. Free it with `frames_destroy`.
Frames :: struct {
	inputs:      Positions_Inputs, // Owned.
	symbols:     Symbols, // Owned.
	bucket:      Symbol_Bucket, // Owned.
	state:       Symbol_Placement_State, // Owned.
	line_placer: Line_Placer_Scratch, // Owned.
}

frames_make :: proc(along_line: bool) -> Frames {
	bucket_ := bucket(along_line)
	state := symbol_placement_state_make(&bucket_)
	return {
		inputs = {},
		symbols = symbols_default(),
		bucket = bucket_,
		state = state,
		line_placer = line_placer_scratch_default(),
	}
}

frames_destroy :: proc(self: ^Frames) {
	positions_inputs_destroy(&self.inputs)
	symbols_destroy(&self.symbols)
	symbol_bucket_destroy(&self.bucket)
	symbol_placement_state_destroy(&self.state)
	line_placer_scratch_destroy(&self.line_placer)
	self^ = {}
}

frames_update :: proc(self: ^Frames, opacities: bool, view: ^mln_engine.View, ground: Maybe(u64)) -> bool {
	stamps := positions_inputs_update(&self.inputs, opacities, view, ground)
	shown := Shown {
		symbols     = &self.symbols,
		ground      = nil,
		stamps      = stamps,
		line_placer = &self.line_placer,
	}
	id := mln_engine.overscaled_tile_id_with_zxy(6, 0, 6, 18, 24)
	tile := mln_engine.Placed_Tile {
		id = mln_engine.overscaled_tile_id_to_unwrapped(id),
		overscaled_id = id,
		hold_for_fade = false,
		// Both matrices are the identity.
		projection = {main_matrix = linalg.MATRIX4F64_IDENTITY, fallback_matrix = linalg.MATRIX4F64_IDENTITY},
		matrix_ = linalg.MATRIX4F64_IDENTITY,
	}
	translate := Symbol_Translate {
		anchor = .Map,
	}
	return shown_update_bucket_positions(&shown, &self.bucket, &self.state, view, &tile, &translate, &translate, nil)
}

@(test)
layers__symbol__placement__vertices__tests__upright_labels_lay_out_again_only_when_placement_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	here, there := view_at(-76.0), view_at(-75.0)
	defer mln_engine.view_destroy(&here)
	defer mln_engine.view_destroy(&there)
	{
		frames := frames_make(false)
		defer frames_destroy(&frames)
		testing.expect(t, frames_update(&frames, false, &here, nil), "the first frame")
		testing.expect(t, !frames_update(&frames, false, &here, nil), "a frame that changes nothing")
		testing.expect(t, !frames_update(&frames, false, &there, nil), "a pan, which upright labels don't follow")
		testing.expect(t, !frames_update(&frames, false, &there, 1), "terrain, which upright labels don't stand on")
		testing.expect(t, frames_update(&frames, true, &there, nil), "an opacity update")
		testing.expect(t, !frames_update(&frames, false, &there, nil))
		frames.state.cross_tile_ids_revision += 1
		testing.expect(t, frames_update(&frames, false, &there, nil), "a bucket cross-tile id revision change")
		testing.expect(t, !frames_update(&frames, false, &there, nil))
	}

	frames := frames_make(false)
	defer frames_destroy(&frames)
	testing.expect(t, frames_update(&frames, false, &here, nil))
	positions_inputs_forget_placement(&frames.inputs)
	testing.expect(t, frames_update(&frames, false, &here, nil), "a placement dropped")
}

@(test)
layers__symbol__placement__vertices__tests__line_labels_lay_out_again_whenever_the_view_ground_or_placement_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	frames := frames_make(true)
	defer frames_destroy(&frames)
	here, there := view_at(-76.0), view_at(-75.0)
	defer mln_engine.view_destroy(&here)
	defer mln_engine.view_destroy(&there)
	testing.expect(t, frames_update(&frames, false, &here, nil), "the first frame")
	testing.expect(t, !frames_update(&frames, false, &here, nil), "a frame that changes nothing")
	testing.expect(t, frames_update(&frames, false, &there, nil), "a pan")
	testing.expect(t, !frames_update(&frames, false, &there, nil))
	testing.expect(t, frames_update(&frames, true, &there, nil), "an opacity update")
	testing.expect(t, frames_update(&frames, false, &there, 1), "terrain appeared")
	testing.expect(t, !frames_update(&frames, false, &there, 1), "stationary on the same terrain surface")
	testing.expect(t, frames_update(&frames, false, &there, 2), "a new terrain surface under the same view")
	testing.expect(t, !frames_update(&frames, false, &there, 2))
	testing.expect(t, frames_update(&frames, false, &there, nil), "the terrain gone")
	testing.expect(t, !frames_update(&frames, false, &there, nil))
}

@(test)
layers__symbol__placement__vertices__tests__text_only_bucket_keeps_hidden_revision_stable_on_unchanged_opacity_update :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	frames := frames_make(true)
	defer frames_destroy(&frames)
	text := &frames.bucket.text
	resize(mln_engine.geometry_list_values(&text.attribute_data), 4)
	append(&text.pools.glyph_offsets, 0.0)
	append(
		&text.placed_symbols,
		Placed_Symbol {
			lower_size = 16.0,
			upper_size = 16.0,
			writing_modes = .Horizontal,
			glyph_offsets = {start = 0, len = 1},
			glyph_span = {0.0, 1.0},
			glyph_center_span = {0.0, 1.0},
		},
	)
	append(
		&frames.bucket.symbol_instances,
		Symbol_Instance{text = Text_Part{runs = {horizontal = {u32(0), nil, nil}}, box_scale = 1.0}},
	)
	symbol_placement_state_destroy(&frames.state)
	frames.state = symbol_placement_state_make(&frames.bucket)
	frames.state.cross_tile_ids[0] = 1
	frames.symbols.opacities[1] = joint_opacity_state_make({text = true, skip_fade = true})

	view := view_at(-76.0)
	defer mln_engine.view_destroy(&view)
	id := mln_engine.overscaled_tile_id_with_zxy(6, 0, 6, 18, 24)
	data := Bucket_Placement_Data {
		bucket = {tile = mln_engine.data_tile_id_from_canonical_tile_id(id.canonical)},
		tile = {id = mln_engine.overscaled_tile_id_to_unwrapped(id), overscaled_id = id},
	}
	shown := Shown {
		continuous = true,
		symbols = &frames.symbols,
		stamps = {placement = 1, view = 1},
		line_placer = &frames.line_placer,
	}
	revisions: [2]u32
	for &revision in revisions {
		seen: map[u32]struct{}
		defer delete(seen)
		shown_update_bucket_opacities(&shown, &frames.bucket, &frames.state, false, false, false, &view, &data, &seen)
		revision = frames.state.hidden_revision
	}
	testing.expect(t, revisions[0] != 0, "the first update fills the text's opacities")
	testing.expect_value(t, revisions[1], revisions[0])
}
