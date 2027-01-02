#+test
#+private file
package mln_builtins

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
layers__symbol__placement__tests__an_opacity_settles_once_it_reaches_its_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := mln_engine.opacity_state_make(true, true)
	testing.expect_value(t, state.opacity, 1.0)
	testing.expect(t, mln_engine.opacity_state_is_settled(state))
	faded := mln_engine.opacity_state_from_prev(mln_engine.opacity_state_make(false, false), 0.5, false)
	testing.expect_value(t, faded.opacity, 0.0)
	testing.expect(t, mln_engine.opacity_state_is_hidden(faded))
	testing.expect(t, mln_engine.opacity_state_is_settled(faded))
	fading_in := mln_engine.opacity_state_from_prev(mln_engine.opacity_state_make(true, false), 0.25, true)
	testing.expect_value(t, fading_in.opacity, 0.25)
	testing.expect(t, !mln_engine.opacity_state_is_settled(fading_in))
}

@(test)
layers__symbol__placement__tests__a_placement_settles_once_its_symbols_fade_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `prev`; free the result with `symbols_destroy`.
	place :: proc(prev: Symbols, fade: f32) -> (Symbols, mln_engine.Placed) {
		prev := prev
		defer symbols_destroy(&prev)
		id :: u32(1)
		shown := Joint_Placement {
			text      = true,
			icon      = true,
			skip_fade = false,
		}
		next := symbols_default()
		next.placements[id] = shown
		placed := symbols_continuous_commit(&next, &prev, fade)
		return next, placed
	}
	fading, fading_placed := place(symbols_default(), 1.0)
	testing.expectf(
		t,
		fading_placed == mln_engine.Placed{changed = true, settled = false},
		"a symbol fading in: %v",
		fading_placed,
	)
	faded, faded_placed := place(fading, 1.0)
	defer symbols_destroy(&faded)
	testing.expectf(
		t,
		faded_placed == mln_engine.Placed{changed = false, settled = true},
		"a symbol faded in: %v",
		faded_placed,
	)
	hidden := symbols_default()
	defer symbols_destroy(&hidden)
	placed := symbols_continuous_commit(&hidden, &faded, 0.5)
	testing.expectf(t, placed == mln_engine.Placed{changed = true, settled = false}, "a symbol fading out: %v", placed)
}

// Buckets of which one is laid, or none. An `mln_engine.Laid_Buckets`.
Fake_Buckets :: struct {
	using laid_buckets: mln_engine.Laid_Buckets,
	key:                mln_engine.Bucket_Key,
	id:                 Maybe(mln_engine.Simple_Identity),
}

@(rodata)
fake_buckets_vtable := mln_engine.Laid_Buckets_VTable {
	id = proc(
		self: ^mln_engine.Laid_Buckets,
		key: ^mln_engine.Bucket_Key,
	) -> (
		id: mln_engine.Simple_Identity,
		ok: bool,
	) {
		buckets := container_of(self, Fake_Buckets, "laid_buckets")
		id = buckets.id.? or_return
		return id, buckets.key == key^
	},
	bucket = proc(self: ^mln_engine.Laid_Buckets, key: ^mln_engine.Bucket_Key) -> ^mln_engine.Erased_Bucket {
		return nil
	},
}

@(test)
layers__symbol__placement__tests__sync_bucket_states_evicts_distant_inactive_world_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	canonical := mln_style.canonical_tile_id_make(1, 0, 0)
	key := mln_engine.Bucket_Key {
		tile = mln_engine.data_tile_id_make(1, canonical),
	}
	id :: mln_engine.Simple_Identity(1)
	placement := symbol_placement_default(context.allocator)
	defer symbol_placement_destroy(&placement)
	style := mln_style.layer_style_create(
		&mln_style.symbol_style_layer_type,
		strings.clone("sym"),
		strings.clone("src"),
	)
	defer support.arc_release(style)
	layer := symbol_placement_next_layer(&placement, 0, style)
	overscaled := mln_engine.overscaled_tile_id_make(1, 0, canonical)
	append(
		&layer.placement_data,
		Bucket_Placement_Data {
			bucket = key,
			tile = {id = mln_engine.overscaled_tile_id_to_unwrapped(overscaled), overscaled_id = overscaled},
			source_id = support.shared_string_create("src"),
		},
	)
	bucket: Symbol_Bucket
	for wrap in i16(-2) ..= 2 {
		state := symbol_placement_state_make(&bucket)
		state.bucket_instance_id = 1
		state.bucket_key = key
		placement.bucket_states[{bucket = id, wrap = wrap}] = state
	}
	expect_wraps :: proc(t: ^testing.T, placement: ^Symbol_Placement, expected: []i16, loc := #caller_location) {
		testing.expect_value(t, len(placement.bucket_states), len(expected), loc = loc)
		for wrap in expected {
			testing.expectf(
				t,
				Symbol_Placement_Bucket_State{bucket = id, wrap = wrap} in placement.bucket_states,
				"no state of wrap %d",
				wrap,
				loc = loc,
			)
		}
	}

	// The wraps next to the active 0 stay, and those past them go.
	live := Fake_Buckets {
		laid_buckets = {&fake_buckets_vtable},
		key          = key,
		id           = id,
	}
	symbol_placement_sync_bucket_states(&placement, &live.laid_buckets, false, true)
	expect_wraps(t, &placement, {-1, 0, 1})

	// A wrap jump moves -1 to -2, which the next sync evicts.
	symbol_placement_handle_wrap_jump(&placement, -1)
	symbol_placement_sync_bucket_states(&placement, &live.laid_buckets, false, true)
	expect_wraps(t, &placement, {-1, 0})

	// A map that keeps nothing out of view drops even the wraps next to the active one.
	symbol_placement_sync_bucket_states(&placement, &live.laid_buckets, false, false)
	expect_wraps(t, &placement, {0})

	// Once the bucket isn't laid any more, no wrap stays.
	back := symbol_placement_state_make(&bucket)
	back.bucket_key = key
	placement.bucket_states[{bucket = id, wrap = -1}] = back
	bucket_placement_data_destroy(&layer.placement_data[0])
	clear(&layer.placement_data)
	evicted := Fake_Buckets {
		laid_buckets = {&fake_buckets_vtable},
	}
	symbol_placement_sync_bucket_states(&placement, &evicted.laid_buckets, false, true)
	expect_wraps(t, &placement, {})
}

@(test)
port__layers__symbol__placement__a_leader_places_its_buckets_in_order_of_sort_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	style: mln_style.Layer_Style(mln_style.Symbol)
	style.id = "leader"
	style.source = "source"
	values := mln_engine.Evaluated_Layer(mln_style.Symbol) {
		style = &style,
	}
	layer := Symbol_Layer {
		source_id      = support.shared_string_create(""),
		placement_data = make([dynamic]Bucket_Placement_Data),
		follower_data  = make([dynamic]Bucket_Placement_Data),
		allocator      = context.allocator,
	}
	defer symbol_layer_destroy(&layer)
	bucket := Symbol_Bucket {
		bucket_leader_id = support.shared_string_create("leader"),
		sort_key_ranges  = make([dynamic]Sort_Key_Range),
	}
	defer support.arc_release(bucket.bucket_leader_id)
	defer delete(bucket.sort_key_ranges)
	index := support.arc_create(mln_engine.Query_Feature_Index{})
	defer support.arc_release(index)
	add :: proc(
		layer: ^Symbol_Layer,
		values: ^mln_engine.Evaluated_Layer(mln_style.Symbol),
		bucket: ^Symbol_Bucket,
		index: ^mln_engine.Query_Feature_Index,
	) {
		tile: mln_engine.Placed_Tile
		symbol_layer_add_bucket(layer, values, &tile, {}, bucket, index, {anchor = .Map}, {anchor = .Map})
	}

	append(&bucket.sort_key_ranges, Sort_Key_Range{3.0, 0, 1}, Sort_Key_Range{4.0, 1, 2})
	add(&layer, &values, &bucket, index)
	testing.expect_value(t, support.arc_strong_count(index), 3)
	clear(&bucket.sort_key_ranges)
	append(&bucket.sort_key_ranges, Sort_Key_Range{1.0, 2, 3}, Sort_Key_Range{3.0, 3, 4}, Sort_Key_Range{5.0, 4, 5})
	add(&layer, &values, &bucket, index)
	testing.expect_value(t, len(layer.placement_data), 5)
	// The ranges of the key 3 keep their order.
	for start, i in ([5]int{2, 0, 3, 1, 4}) {
		range, ok := layer.placement_data[i].sort_key_range.?
		testing.expect(t, ok)
		testing.expect_value(t, range.start, start)
		testing.expect_value(t, support.shared_string_text(layer.placement_data[i].source_id), "source")
	}

	// A layer that doesn't lead the bucket draws it, without its features.
	style.id = "follower"
	add(&layer, &values, &bucket, index)
	testing.expect_value(t, len(layer.placement_data), 5)
	testing.expect_value(t, len(layer.follower_data), 1)
	testing.expect(t, layer.follower_data[0].feature_index == nil)
	testing.expect(t, layer.follower_data[0].sort_key_range == nil)
	testing.expect_value(t, support.arc_strong_count(index), 6)

	clone := symbol_layer_clone(&layer)
	testing.expect_value(t, support.arc_strong_count(index), 11)
	testing.expect(t, bucket_placement_data_equal(&clone.placement_data[1], &layer.placement_data[1]))
	testing.expect(t, !bucket_placement_data_equal(&clone.placement_data[1], &layer.placement_data[2]))
	clone.placement_data[1].tile.matrix_[0, 0] = 1.0
	testing.expect(t, !bucket_placement_data_equal(&clone.placement_data[1], &layer.placement_data[1]))
	symbol_layer_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(index), 6)
}

@(test)
port__layers__symbol__placement__a_layers_buckets_are_a_view_of_the_placed_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	buckets := [4]Placed_Bucket{{layer = 0}, {layer = 2}, {layer = 2}, {layer = 3}}
	testing.expect_value(t, len(symbol_placement_layer_buckets(buckets[:], 0)), 1)
	testing.expect_value(t, len(symbol_placement_layer_buckets(buckets[:], 1)), 0)
	two := symbol_placement_layer_buckets(buckets[:], 2)
	testing.expect_value(t, len(two), 2)
	testing.expect(t, raw_data(two) == &buckets[1])
	testing.expect_value(t, len(symbol_placement_layer_buckets(buckets[:], 4)), 0)
	testing.expect_value(t, len(symbol_placement_layer_buckets(nil, 0)), 0)
}

@(test)
port__layers__symbol__placement__state__follower_layers_have_their_own_positions :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := buffer_placement_state_make(2)
	defer buffer_placement_state_destroy(&state)
	leader, hidden := buffer_placement_state_positions_and_hidden(&state, nil, 4)
	testing.expect_value(t, len(hidden), 2)
	testing.expect(t, !hidden[0] && !hidden[1])
	append(leader, Symbol_Dynamic_Layout_Vertex{{1.0, 0.0, 0.0, 0.0}})
	testing.expect_value(t, len(buffer_placement_state_dynamic_attribute_data(&state, "a")), 1)
	follower, _ := buffer_placement_state_positions_and_hidden(&state, "a", 4)
	testing.expect_value(t, cap(follower), 4)
	append(
		follower,
		Symbol_Dynamic_Layout_Vertex{{2.0, 0.0, 0.0, 0.0}},
		Symbol_Dynamic_Layout_Vertex{{3.0, 0.0, 0.0, 0.0}},
	)
	clone := buffer_placement_state_clone(&state)
	defer buffer_placement_state_destroy(&clone)
	for state_ in ([2]^Buffer_Placement_State{&state, &clone}) {
		testing.expect_value(t, len(buffer_placement_state_dynamic_attribute_data(state_, "a")), 2)
		testing.expect_value(t, len(buffer_placement_state_dynamic_attribute_data(state_, "b")), 1)
	}
	// Laying them out again clears them.
	again, _ := buffer_placement_state_positions_and_hidden(&state, "a", 4)
	testing.expect_value(t, len(again), 0)
	testing.expect_value(t, len(buffer_placement_state_dynamic_attribute_data(&clone, "a")), 2)
	state.sorted_indexes = make([dynamic]u16, 3)
	testing.expect_value(t, len(buffer_placement_state_indexes(&state, nil, false)), 3)
}

@(test)
port__layers__symbol__placement__state__symbols_take_their_cross_tile_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket: Symbol_Bucket
	bucket.symbol_instances = make([dynamic]Symbol_Instance, 2)
	defer delete(bucket.symbol_instances)
	state := symbol_placement_state_make(&bucket)
	defer symbol_placement_state_destroy(&state)
	testing.expect_value(t, symbol_placement_state_cross_tile_id(&state, 1), 0)
	testing.expect(t, symbol_placement_state_set_cross_tile_id(&state, 1, 7))
	testing.expect(t, !symbol_placement_state_set_cross_tile_id(&state, 1, 7))
	testing.expect(t, !symbol_placement_state_set_cross_tile_id(&state, 2, 7))
	testing.expect_value(t, symbol_placement_state_cross_tile_id(&state, 1), 7)
	testing.expect_value(t, symbol_placement_state_cross_tile_id(&state, 2), 0)
	state.feature_sort_order = support.shared_slice_create([]int{1, 0})
	clone := symbol_placement_state_clone(&state)
	defer symbol_placement_state_destroy(&clone)
	testing.expect_value(t, symbol_placement_state_cross_tile_id(&clone, 1), 7)
	testing.expect(t, clone.feature_sort_order == state.feature_sort_order)
	testing.expect_value(t, support.arc_strong_count(state.feature_sort_order), 2)
}

@(test)
port__layers__symbol__placement__symbol__a_variable_anchor_shifts_its_label :: proc(t: ^testing.T) {
	testkit.begin(t)
	offset := Variable_Offset {
		offset         = {1.0, 2.0},
		width          = 40.0,
		height         = 10.0,
		anchor         = .Top_Left,
		text_box_scale = 2.0,
	}
	testing.expect_value(t, variable_offset_layout_shift(&offset), [2]f32{22.0, 9.0})
	testing.expect_value(t, variable_offset_render_shift(&offset, 3.0), [2]f32{33.0, 13.5})
	viewport := Label_Alignment {
		pitch    = .Viewport,
		rotation = .Viewport,
	}
	testing.expect_value(t, variable_offset_screen_shift(&offset, viewport, 1.0), [2]f32{22.0, 9.0})
	quarter := f32(1.5707964)
	on_map := Label_Alignment {
		pitch    = .Map,
		rotation = .Map,
	}
	turned := variable_offset_screen_shift(&offset, on_map, quarter)
	testkit.expect_abs_diff_eq(t, turned, [2]f32{-9.0, 22.0}, epsilon = 1.0e-5)
	turning := Label_Alignment {
		pitch    = .Viewport,
		rotation = .Map,
	}
	turned = variable_offset_screen_shift(&offset, turning, quarter)
	testkit.expect_abs_diff_eq(t, turned, [2]f32{9.0, -22.0}, epsilon = 1.0e-5)
}
