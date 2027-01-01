#+test
#+private file
package mln_engine

import "core:math"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Free it with `test_buckets_destroy`.
Test_Buckets :: struct {
	laid_buckets: Laid_Buckets,
	buckets:      map[Bucket_Key]Bucket_Stored(Dynamic_Bucket), // Owned.
}

Test_Buckets_Entry :: struct {
	key:    Bucket_Key,
	stored: Bucket_Stored(Dynamic_Bucket),
}

// Takes ownership of each bucket of `entries`.
test_buckets_make :: proc(entries: []Test_Buckets_Entry) -> Test_Buckets {
	buckets := Test_Buckets {
		laid_buckets = {vtable = &test_buckets_vtable},
		buckets = make(map[Bucket_Key]Bucket_Stored(Dynamic_Bucket)),
	}
	for entry in entries {
		buckets.buckets[entry.key] = entry.stored
	}
	return buckets
}

test_buckets_destroy :: proc(self: ^Test_Buckets) {
	for _, &stored in self.buckets {
		bucket_stored_destroy(&stored)
	}
	delete(self.buckets)
	self^ = {}
}

test_buckets_id_of :: proc(self: ^Test_Buckets, key: ^Bucket_Key) -> Simple_Identity {
	stored, ok := &self.buckets[key^]
	assert(ok, "no bucket at the key")
	return erased_bucket_id(&stored.erased_bucket)
}

@(rodata)
test_buckets_vtable := Laid_Buckets_VTable {
	id     = test_buckets_id,
	bucket = test_buckets_bucket,
}

test_buckets_id :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> (id: Simple_Identity, ok: bool) {
	buckets := container_of(self, Test_Buckets, "laid_buckets")
	stored, found := &buckets.buckets[key^]
	if !found {
		return {}, false
	}
	return erased_bucket_id(&stored.erased_bucket), true
}

test_buckets_bucket :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> ^Erased_Bucket {
	buckets := container_of(self, Test_Buckets, "laid_buckets")
	stored, ok := &buckets.buckets[key^]
	if !ok {
		return nil
	}
	return &stored.erased_bucket
}

placement_state :: proc(
	placement: ^Dynamic_Placement,
	bucket_id: Simple_Identity,
	wrap: i16,
	idx: int,
) -> Dynamic_Placement_State {
	_, states, ok := dynamic_placement_bucket_state(placement, bucket_id, wrap)
	assert(ok, "no state of the bucket")
	return states[idx]
}

// A view of `size`, with the default camera. Free it with `view_destroy`.
view_of_size :: proc(size: mln_style.Size) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, size)
	assert(err == nil, "a view's size")
	camera: Camera_Options
	transform_jump_to(&transform, &camera)
	return view_clone(&transform.state.view)
}

// Free it with `view_destroy`.
make_view :: proc() -> View {
	return view_of_size({256, 256})
}

// Free the bucket with `placed_dynamic_bucket_destroy`.
placed_bucket :: proc(
	layer: int,
	layer_hash: u64,
	bucket_id: Simple_Identity,
	instance_id: u32,
	tile_id: Overscaled_Tile_ID,
	hold_for_fade: bool,
	view: ^View,
	params: Dynamic_Placement_Params,
) -> (
	key: Bucket_Key,
	pb: Placed_Dynamic_Bucket,
) {
	unwrapped := overscaled_tile_id_to_unwrapped(tile_id)
	proj_matrix := view_projection_matrix(view)
	projection := view_projection_data_with(view, unwrapped, &proj_matrix)
	matrix_ := view_tile_matrix(view, unwrapped)
	key = Bucket_Key {
		source = Source_Key(1),
		tile   = overscaled_tile_id_data_id(tile_id),
		slot   = int(instance_id),
		bucket = 0,
	}
	pb = Placed_Dynamic_Bucket {
		layer = layer,
		layer_hash = layer_hash,
		params = params,
		bucket_id = bucket_id,
		instance_id = instance_id,
		data = Bucket_Placement_Data {
			bucket = key,
			tile = Placed_Tile {
				id = unwrapped,
				overscaled_id = tile_id,
				hold_for_fade = hold_for_fade,
				projection = projection,
				matrix_ = matrix_,
			},
			feature_index = nil,
			source_layer = support.shared_string_create("pts"),
			leader_id = support.shared_string_create("layer"),
		},
	}
	return key, pb
}

center_item :: proc(cross_tile_key: u64) -> Dynamic_Collision_Item {
	return {
		anchor = {4096.0, 4096.0},
		elevation = 0.0,
		base_box_px = {-10.0, -10.0, 10.0, 10.0},
		sort_key = 1.0,
		cross_tile_key = cross_tile_key,
		feature_index = 0,
	}
}

// A stored bucket whose one item is `center_item(cross_tile_key)`, and its
// identity. Free it with `bucket_stored_destroy`.
stored_center_item :: proc(cross_tile_key: u64) -> (stored: Bucket_Stored(Dynamic_Bucket), id: Simple_Identity) {
	bucket := dynamic_bucket_default()
	append(&bucket.collision_items, center_item(cross_tile_key))
	stored = bucket_stored_make(bucket, &dynamic_bucket_type)
	id = erased_bucket_id(&stored.erased_bucket)
	return stored, id
}

// Takes ownership of each of `buckets`.
set_buckets :: proc(placement: ^Dynamic_Placement, buckets: []Placed_Dynamic_Bucket) {
	support.destroy_all(placement.buckets[:], placed_dynamic_bucket_destroy)
	clear(&placement.buckets)
	append(&placement.buckets, ..buckets)
}

never_params :: proc() -> Dynamic_Placement_Params {
	params := DYNAMIC_PLACEMENT_PARAMS_DEFAULT
	params.overlap = .Never
	return params
}

run_round :: proc(
	placement: ^Dynamic_Placement,
	buckets: ^Test_Buckets,
	view: ^View,
	layers: []Placing_Layer,
	mode: Map_Mode,
	fade: f32,
) -> Placed {
	index := collision_index_make(view, mode)
	defer collision_index_destroy(&index)
	{
		place_cx := Place_Cx {
			index   = &index,
			view    = view,
			mode    = mode,
			ground  = nil,
			buckets = &buckets.laid_buckets,
			records = nil,
			tested  = nil,
		}
		erased_placement_begin(&placement.erased_placement, &place_cx)
		for &layer in layers {
			erased_placement_place(&placement.erased_placement, &layer, &place_cx)
		}
	}
	commit_cx := Commit_Cx {
		mode    = mode,
		fade    = fade,
		buckets = &buckets.laid_buckets,
	}
	placed := erased_placement_commit(&placement.erased_placement, &commit_cx)
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	update_cx := Placement_Update_Cx {
		view    = view,
		mode    = mode,
		placed  = true,
		ground  = nil,
		index   = &index,
		buckets = &buckets.laid_buckets,
		changed = &changed,
	}
	erased_placement_update(&placement.erased_placement, &update_cx)
	return placed
}

@(test)
placement__dynamic__tests__hold_for_fade_tile_does_not_block_or_steal_cross_tile_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	layer_hash := hash_layer_id("markers")
	params := never_params()

	held_stored, held_id := stored_center_item(77)
	live_stored, live_id := stored_center_item(77)

	// Held tile appears BEFORE the replacement tile in bucket order.
	held_key, held_pb := placed_bucket(
		0,
		layer_hash,
		held_id,
		1,
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		true,
		&view,
		params,
	)
	live_key, live_pb := placed_bucket(
		0,
		layer_hash,
		live_id,
		2,
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		false,
		&view,
		params,
	)

	buckets := test_buckets_make({{held_key, held_stored}, {live_key, live_stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {held_pb, live_pb})

	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	run_round(&placement, &buckets, &view, layers, .Continuous, 1.0)

	testing.expect(
		t,
		!placement_state(&placement, test_buckets_id_of(&buckets, &held_key), 0, 0).placed,
		"held tile must stay unplaced and not steal cross_tile_key or collision space",
	)
	testing.expect(
		t,
		placement_state(&placement, test_buckets_id_of(&buckets, &live_key), 0, 0).placed,
		"replacement tile must place cleanly despite held tile appearing earlier",
	)
}

@(test)
placement__dynamic__tests__cross_tile_item_retains_owner_while_fading_out_and_hides_duplicates :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	layer_hash := hash_layer_id("markers")
	blocker_hash := hash_layer_id("blocker")
	params := never_params()

	owner_stored, owner_id := stored_center_item(99)
	dup_stored, dup_id := stored_center_item(99)
	blocker_stored, blocker_id := stored_center_item(0)

	// Two buckets share cross_tile_key 99; bucket 1 wins, bucket 2 is a duplicate.
	owner_key, owner_pb := placed_bucket(
		1,
		layer_hash,
		owner_id,
		10,
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		false,
		&view,
		params,
	)
	dup_key, dup_pb := placed_bucket(
		1,
		layer_hash,
		dup_id,
		11,
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		false,
		&view,
		params,
	)
	blocker_key, blocker_pb := placed_bucket(
		0,
		blocker_hash,
		blocker_id,
		12,
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		false,
		&view,
		params,
	)

	buckets := test_buckets_make({{owner_key, owner_stored}, {dup_key, dup_stored}, {blocker_key, blocker_stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)

	// Round 1 & 2: markers alone, fade to full opacity (1.0) on owner, hidden on duplicate.
	set_buckets(&placement, {placed_dynamic_bucket_clone(&owner_pb), placed_dynamic_bucket_clone(&dup_pb)})
	markers_only := []Placing_Layer{{key = 1, position = 1, group = COLLISION_GROUP_ALL}}
	run_round(&placement, &buckets, &view, markers_only, .Continuous, 0.0)
	run_round(&placement, &buckets, &view, markers_only, .Continuous, 1.0)
	testing.expect_value(
		t,
		placement_state(&placement, owner_id, 0, 0),
		Dynamic_Placement_State{opacity = 1.0, placed = true},
	)
	testing.expect_value(t, placement_state(&placement, dup_id, 0, 0), Dynamic_Placement_State{})

	// Round 3: blocker appears above markers and blocks the item; half a fade step later,
	// the original owner must retain opacity > 0 while fading out and the duplicate stays hidden.
	set_buckets(&placement, {blocker_pb, owner_pb, dup_pb})
	with_blocker := []Placing_Layer {
		{key = 0, position = 0, group = COLLISION_GROUP_ALL},
		{key = 1, position = 1, group = COLLISION_GROUP_ALL},
	}
	run_round(&placement, &buckets, &view, with_blocker, .Continuous, 0.25)
	owner_fading := placement_state(&placement, owner_id, 0, 0)
	testing.expect(t, !owner_fading.placed, "blocked cross-tile item must transition to unplaced")
	testing.expect(t, owner_fading.opacity > 0.0, "owner must preserve non-zero opacity while fading out")
	dup_state := placement_state(&placement, dup_id, 0, 0)
	testing.expectf(
		t,
		dup_state == Dynamic_Placement_State{},
		"duplicate copy must stay hidden while owner fades out: %v",
		dup_state,
	)

	// Round 4: after full fade-out, both settle to opacity 0.
	run_round(&placement, &buckets, &view, with_blocker, .Continuous, 1.0)
	testing.expect_value(t, placement_state(&placement, owner_id, 0, 0), Dynamic_Placement_State{})
	testing.expect_value(t, placement_state(&placement, dup_id, 0, 0), Dynamic_Placement_State{})
}

@(test)
placement__dynamic__tests__cross_tile_deduplication_is_scoped_to_world_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Wide viewport at zoom 0 shows multiple world copies (wrap 0 and wrap 1).
	view := view_of_size({1536, 512})
	defer view_destroy(&view)

	layer_hash := hash_layer_id("markers")
	params := never_params()

	wrap0_a_stored, wrap0_a_id := stored_center_item(555)
	wrap0_b_stored, wrap0_b_id := stored_center_item(555)
	wrap1_stored, wrap1_id := stored_center_item(555)

	make_wrapped :: proc(
		layer_hash: u64,
		view: ^View,
		params: Dynamic_Placement_Params,
		bucket_id: Simple_Identity,
		instance_id: u32,
		wrap: i16,
	) -> (
		key: Bucket_Key,
		pb: Placed_Dynamic_Bucket,
	) {
		tile_id := overscaled_tile_id_make(0, wrap, mln_style.canonical_tile_id_make(0, 0, 0))
		return placed_bucket(0, layer_hash, bucket_id, instance_id, tile_id, false, view, params)
	}

	wrap0_a_key, wrap0_a_pb := make_wrapped(layer_hash, &view, params, wrap0_a_id, 20, 0)
	wrap0_b_key, wrap0_b_pb := make_wrapped(layer_hash, &view, params, wrap0_b_id, 21, 0)
	wrap1_key, wrap1_pb := make_wrapped(layer_hash, &view, params, wrap1_id, 22, 1)

	buckets := test_buckets_make(
		{{wrap0_a_key, wrap0_a_stored}, {wrap0_b_key, wrap0_b_stored}, {wrap1_key, wrap1_stored}},
	)
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {wrap0_a_pb, wrap0_b_pb, wrap1_pb})

	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	run_round(&placement, &buckets, &view, layers, .Static, 1.0)

	testing.expect(t, placement_state(&placement, wrap0_a_id, 0, 0).placed, "first tile in wrap 0 must place")
	testing.expect(
		t,
		!placement_state(&placement, wrap0_b_id, 0, 0).placed,
		"duplicate tile in same wrap 0 must be deduplicated",
	)
	testing.expect(
		t,
		placement_state(&placement, wrap1_id, 1, 0).placed,
		"separate visible world copy (wrap 1) must not be suppressed by wrap 0's cross_tile_key",
	)
}

@(test)
placement__dynamic__tests__returning_cached_bucket_gets_strictly_greater_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	params := never_params()
	stored, bucket_id := stored_center_item(42)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, hash_layer_id("markers"), bucket_id, 1, tile_id, false, &view, params)
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}

	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {placed_dynamic_bucket_clone(&pb)})
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	v1, _, v1_ok := dynamic_placement_bucket_state(&placement, bucket_id, 0)
	testing.expect(t, v1_ok)

	erased_placement_forget_placement(&placement.erased_placement)
	set_buckets(&placement, {pb})
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	v2, _, v2_ok := dynamic_placement_bucket_state(&placement, bucket_id, 0)
	testing.expect(t, v2_ok)
	testing.expectf(t, v2 > v1, "returning cached bucket must advance version monotonically: v1=%d, v2=%d", v1, v2)
}

// Lends `buckets` to `placement` as the frame's one layer, which `collect` gave
// the key 1. Takes ownership of each of `buckets`.
collected_layer :: proc(placement: ^Dynamic_Placement, layer_hash: u64, buckets: []Placed_Dynamic_Bucket) {
	placement.active = 1
	append(&placement.layers, type_of(placement.layers[0]){key = 1, layer_hash = layer_hash, params = never_params()})
	for bucket in buckets {
		append(&placement.layers[0].buckets, bucket.data)
	}
}

// `Dynamic_Placement.prepare` of the layer of `collected_layer`.
prepare :: proc(placement: ^Dynamic_Placement, buckets: ^Test_Buckets, view: ^View) -> Prepared {
	layers := []Placing_Layer{{key = 1, position = 0, group = COLLISION_GROUP_ALL}}
	cx := Placement_Prepare_Cx {
		view    = view,
		mode    = .Continuous,
		buckets = &buckets.laid_buckets,
	}
	return erased_placement_prepare(&placement.erased_placement, layers, &cx)
}

// On the globe, a tile that moves to another world copy takes its instance and
// its items' fade with it; on Mercator they are lost.
moves_to_another_wrap :: proc(t: ^testing.T, globe: bool) {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {256, 256}) == nil)
	if globe {
		transform_set_projection(&transform, view_projection_vertical_perspective())
	}
	camera: Camera_Options
	transform_jump_to(&transform, &camera)
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	testing.expect_value(t, view_is_globe(&view), globe)

	layer_hash := hash_layer_id("markers")
	stored, id := stored_center_item(7)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, layer_hash, id, 1, tile_id, false, &view, never_params())
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	collected_layer(&placement, layer_hash, {pb})

	layers := []Placing_Layer{{key = 1, position = 0, group = COLLISION_GROUP_ALL}}
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{added = true, changed = true})
	instance_id := placement.buckets[0].instance_id
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.5)
	testing.expect_value(
		t,
		placement_state(&placement, id, 0, 0),
		Dynamic_Placement_State{opacity = 0.5, placed = true},
	)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{})
	testing.expect_value(t, placement.buckets[0].instance_id, instance_id)

	placement.layers[0].buckets[0].tile.id.wrap = 1
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{added = !globe, changed = true})
	testing.expect_value(t, placement.buckets[0].instance_id == instance_id, globe)
	_, _, kept := dynamic_placement_bucket_state(&placement, id, 0)
	testing.expect(t, !kept, "the wrap the tile left keeps no state")
	_, states, moved := dynamic_placement_bucket_state(&placement, id, 1)
	testing.expect(t, moved)
	testing.expect_value(t, len(states), 1 if globe else 0)

	// Placement blends on from the opacity the item had.
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.25)
	testing.expect_value(
		t,
		placement_state(&placement, id, 1, 0),
		Dynamic_Placement_State{opacity = 0.75 if globe else 0.0, placed = true},
	)

	erased_placement_forget_buckets(&placement.erased_placement)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
}

@(test)
port__placement__dynamic__state_follows_a_tile_to_another_wrap_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	moves_to_another_wrap(t, true)
}

@(test)
port__placement__dynamic__state_starts_anew_in_another_wrap_on_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	moves_to_another_wrap(t, false)
}

@(test)
port__placement__dynamic__wrap_jump_shifts_all_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	layer_hash := hash_layer_id("markers")
	params := never_params()
	keyed_stored, keyed_id := stored_center_item(7)
	append(&keyed_stored.bucket.collision_items, center_item(0))
	keyed_stored.bucket.collision_items[1].anchor = {5000.0, 4096.0}
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, layer_hash, keyed_id, 1, tile_id, false, &view, params)
	buckets := test_buckets_make({{key, keyed_stored}})
	defer test_buckets_destroy(&buckets)
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}

	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {pb})
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.5)

	erased_placement_handle_wrap_jump(&placement.erased_placement, -1)
	_, _, stayed := dynamic_placement_bucket_state(&placement, keyed_id, 0)
	testing.expect(t, !stayed)
	half := Dynamic_Placement_State {
		opacity = 0.5,
		placed  = true,
	}
	testing.expect_value(t, placement_state(&placement, keyed_id, -1, 0), half)
	testing.expect_value(t, placement_state(&placement, keyed_id, -1, 1), half)

	// Both items fade on: the one with a cross-tile key by its new world copy.
	placement.buckets[0].data.tile.id.wrap = -1
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.25)
	three_quarters := Dynamic_Placement_State {
		opacity = 0.75,
		placed  = true,
	}
	testing.expect_value(t, placement_state(&placement, keyed_id, -1, 0), three_quarters)
	testing.expect_value(t, placement_state(&placement, keyed_id, -1, 1), three_quarters)
}

// Two overlapping items of a tile, of which the second crosses its left border:
// tile mode places that one first, a still image the first by its sort key.
places_one_of_two :: proc(t: ^testing.T, mode: Map_Mode, first: bool) {
	view := make_view()
	defer view_destroy(&view)
	layer_hash := hash_layer_id("markers")
	stored, id := stored_center_item(0)
	append(&stored.bucket.collision_items, center_item(0))
	// The tile is 512 pixels wide: boxes from 5 to 25 and from -10 to 10.
	stored.bucket.collision_items[0].anchor = {240.0, 4096.0}
	stored.bucket.collision_items[1].anchor = {0.0, 4096.0}
	stored.bucket.collision_items[1].sort_key = 2.0
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, layer_hash, id, 1, tile_id, false, &view, never_params())
	// A render tile's, as `placed_tile_make` reads it.
	pb.data.tile.matrix_ = pb.data.tile.projection.main_matrix
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {pb})

	index := collision_index_make(&view, .Tile)
	defer collision_index_destroy(&index)
	tested: [dynamic]Tested_Shape
	defer delete(tested)
	place_cx := Place_Cx {
		index   = &index,
		view    = &view,
		mode    = mode,
		buckets = &buckets.laid_buckets,
		tested  = &tested,
	}
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	erased_placement_begin(&placement.erased_placement, &place_cx)
	erased_placement_place_crossing(&placement.erased_placement, layers, &place_cx)
	testing.expect_value(t, len(tested), 1 if mode == .Tile else 0)
	erased_placement_place(&placement.erased_placement, &layers[0], &place_cx)
	commit_cx := Commit_Cx {
		mode    = mode,
		buckets = &buckets.laid_buckets,
	}
	testing.expect_value(t, erased_placement_commit(&placement.erased_placement, &commit_cx), Placed{settled = true})
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	update_cx := Placement_Update_Cx {
		view    = &view,
		mode    = mode,
		placed  = true,
		index   = &index,
		buckets = &buckets.laid_buckets,
		changed = &changed,
	}
	erased_placement_update(&placement.erased_placement, &update_cx)

	testing.expect_value(t, placement_state(&placement, id, 0, 0).placed, first)
	testing.expect_value(t, placement_state(&placement, id, 0, 1).placed, !first)
	testing.expect_value(t, len(tested), 2)
	testing.expect_value(t, tested[0].placed, true)
	testing.expect_value(t, tested[1].placed, false)
	testing.expect_value(t, changed.wrapped[{bucket = id, wrap = 0}], Bucket_Changes{opacity = true})
}

@(test)
port__placement__dynamic__tile_mode_places_crossing_items_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	places_one_of_two(t, .Tile, false)
}

@(test)
port__placement__dynamic__a_still_image_places_by_the_sort_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	places_one_of_two(t, .Static, true)
}

@(test)
port__placement__dynamic__box_drops_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	_, pb := placed_bucket(0, 1, simple_identity_make(), 1, tile_id, false, &view, never_params())
	placement := &new_clone(dynamic_placement_make("test:markers")).erased_placement
	testing.expect_value(t, erased_placement_layer_type(placement), "test:markers")
	itself, ok := as_dynamic_placement(placement)
	testing.expect(t, ok)
	erased, is_dynamic := &erased_placement_as_any(placement).(Dynamic_Placement)
	testing.expect(t, is_dynamic && erased == itself)
	set_buckets(itself, {pb})
	erased_placement_destroy(placement)
}

// The index and what one item did to it, placed alone (or after `blocker`) in
// `view` with `params`. Free it with `placed_alone_destroy`.
Placed_Alone :: struct {
	index:  Collision_Index, // Owned.
	tested: [dynamic]Tested_Shape, // Owned.
}

placed_alone_destroy :: proc(self: ^Placed_Alone) {
	collision_index_destroy(&self.index)
	delete(self.tested)
}

// Places `items`, of a bucket of the tile 0/0/0, in the order of their sort
// keys.
place_items :: proc(
	view: ^View,
	params: Dynamic_Placement_Params,
	items: []Dynamic_Collision_Item,
	mode: Map_Mode = .Continuous,
	hold_for_fade := false,
	ground: ^Terrain_Elevation = nil,
) -> Placed_Alone {
	bucket := dynamic_bucket_default()
	append(&bucket.collision_items, ..items)
	stored := bucket_stored_make(bucket, &dynamic_bucket_type)
	id := erased_bucket_id(&stored.erased_bucket)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, hash_layer_id("markers"), id, 5, tile_id, hold_for_fade, view, params)
	pb.data.tile.matrix_ = pb.data.tile.projection.main_matrix
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {pb})

	placed := Placed_Alone {
		index = collision_index_make(view, mode),
	}
	place_cx := Place_Cx {
		index   = &placed.index,
		view    = view,
		mode    = mode,
		ground  = ground,
		buckets = &buckets.laid_buckets,
		tested  = &placed.tested,
	}
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	erased_placement_begin(&placement.erased_placement, &place_cx)
	erased_placement_place_crossing(&placement.erased_placement, layers, &place_cx)
	erased_placement_place(&placement.erased_placement, &layers[0], &place_cx)
	return placed
}

// Expects one shape to have been tested, the box `edges` of the viewport.
expect_box :: proc(t: ^testing.T, placed: ^Placed_Alone, edges: [4]f32, ok: bool, loc := #caller_location) {
	if !testing.expect_value(t, len(placed.tested), 1, loc = loc) {
		return
	}
	box, is_box := placed.tested[0].shape.(Grid_Aabb)
	testing.expect(t, is_box, loc = loc)
	actual := [4]f32{box.min.x, box.min.y, box.max.x, box.max.y}
	testkit.expect_abs_diff_eq(t, actual, edges, epsilon = 0.01, loc = loc)
	testing.expect_value(t, placed.tested[0].placed, ok, loc = loc)
}

// `make_view`'s, with `camera`, on the globe if `globe`. Free it with
// `view_destroy`.
view_with :: proc(t: ^testing.T, camera: Camera_Options, globe := false) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {256, 256}) == nil)
	if globe {
		transform_set_projection(&transform, view_projection_vertical_perspective())
	}
	camera := camera
	transform_jump_to(&transform, &camera)
	return view_clone(&transform.state.view)
}

@(test)
port__placement__dynamic__an_items_box_follows_its_layers_params :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)

	params := never_params()
	params.translate_px = {8.0, -4.0}
	params.translate_anchor = .Viewport
	{
		placed := place_items(&view, params, {center_item(0)})
		defer placed_alone_destroy(&placed)
		expect_box(t, &placed, {126.0, 114.0, 146.0, 134.0}, true)
	}
	params = never_params()
	params.box_scale = 2.0
	{
		placed := place_items(&view, params, {center_item(0)})
		defer placed_alone_destroy(&placed)
		expect_box(t, &placed, {108.0, 108.0, 148.0, 148.0}, true)
	}
	params.box_scale = -2.0
	{
		placed := place_items(&view, params, {center_item(0)})
		defer placed_alone_destroy(&placed)
		expect_box(t, &placed, {128.0, 128.0, 128.0, 128.0}, true)
	}
	// Past the grid, where nothing places.
	{
		item := center_item(0)
		item.anchor = {-20000.0, 4096.0}
		placed := place_items(&view, never_params(), {item})
		defer placed_alone_destroy(&placed)
		expect_box(t, &placed, {-1388.0, 118.0, -1368.0, 138.0}, false)
	}

	// A box on the map keeps its size on the screen at a zoom that isn't the
	// tile's.
	closer := view_with(t, {zoom = 1.0})
	defer view_destroy(&closer)
	params = never_params()
	params.pitch_with_map = true
	{
		placed := place_items(&closer, params, {center_item(0)})
		defer placed_alone_destroy(&placed)
		expect_box(t, &placed, {118.0, 118.0, 138.0, 138.0}, true)
	}
}

@(test)
port__placement__dynamic__an_item_the_camera_does_not_see_is_not_placed :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitched := view_with(t, {zoom = 14.0, pitch = 60.0})
	defer view_destroy(&pitched)
	params := never_params()
	// Far to the north: too small in the distance.
	{
		item := center_item(0)
		item.anchor = {4096.0, 4093.0}
		placed := place_items(&pitched, params, {item})
		defer placed_alone_destroy(&placed)
		if testing.expect_value(t, len(placed.tested), 1) {
			testing.expect(t, !placed.tested[0].placed)
			box := placed.tested[0].shape.(Grid_Aabb)
			padding := placed.index.viewport_padding
			in_grid := Grid_Aabb {
				min = box.min + padding,
				max = box.max + padding,
			}
			testing.expect(t, collision_index_is_inside_grid(&placed.index, &in_grid))
		}
	}
	// Behind the camera: no box to test.
	{
		item := center_item(0)
		item.anchor = {4096.0, 4100.0}
		placed := place_items(&pitched, params, {item})
		defer placed_alone_destroy(&placed)
		testing.expect_value(t, len(placed.tested), 0)
		testing.expect_value(t, len(placed.index.features), 0)
	}
	// Behind the planet.
	globe := view_with(t, {}, true)
	defer view_destroy(&globe)
	for x, i in ([?]f32{4096.0, 1000.0}) {
		item := center_item(0)
		item.anchor = {x, 4096.0}
		placed := place_items(&globe, params, {item})
		defer placed_alone_destroy(&placed)
		if testing.expect_value(t, len(placed.tested), 1) {
			testing.expect_value(t, placed.tested[0].placed, i == 0)
		}
	}
}

// What queries find of a placed item.
@(test)
port__placement__dynamic__placed_items_reach_the_index_with_what_queries_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	items := [3]Dynamic_Collision_Item{center_item(0), center_item(0), center_item(0)}
	items[0].sort_key = 2.0
	items[0].feature_index = 7
	items[0].elevation = 100.0
	items[1].sort_key = math.nan_f32()
	items[1].feature_index = 8
	items[2].sort_key = 1.0
	items[2].feature_index = 9

	// Each blocks the ones after it: the least sort key places, a NaN is last.
	{
		placed := place_items(&view, never_params(), items[:2])
		defer placed_alone_destroy(&placed)
		if testing.expect_value(t, len(placed.index.features), 1) {
			feature := &placed.index.features[0]
			testing.expect_value(t, feature.index, 7)
			testing.expect_value(t, feature.sort_index, 0)
			testing.expect_value(t, feature.bucket_instance_id, 5)
			testing.expect_value(t, support.shared_string_text(feature.source_layer_name), "pts")
			testing.expect_value(t, support.shared_string_text(feature.bucket_leader_id), "layer")
			stands_at, ok := feature.stands_at.?
			testing.expect(t, ok && stands_at.point == {4096.0, 4096.0} && stands_at.height == 100.0)
		}
		testing.expect_value(t, len(placed.index.retained_query_data), 1)
		data, ok := placed.index.retained_query_data[5]
		testing.expect(t, ok && data.source == Source_Key(1))
	}

	// All place where overlap is allowed or ignored, in the order of their keys.
	overlapping := never_params()
	overlapping.overlap = .Always
	ignoring := never_params()
	ignoring.ignore_placement = true
	for params in ([?]Dynamic_Placement_Params{overlapping, ignoring}) {
		placed := place_items(&view, params, items[:])
		defer placed_alone_destroy(&placed)
		if testing.expect_value(t, len(placed.index.features), 3) {
			for expected, i in ([?]int{9, 7, 8}) {
				testing.expect_value(t, placed.index.features[i].index, expected)
				testing.expect_value(t, placed.index.features[i].sort_index, i)
			}
		}
	}

	// A tile held for its fade places nothing, border or not.
	crossing := center_item(0)
	crossing.anchor = {0.0, 4096.0}
	for held in ([?]bool{false, true}) {
		placed := place_items(&view, never_params(), {crossing}, .Tile, held)
		defer placed_alone_destroy(&placed)
		testing.expect_value(t, len(placed.tested), 0 if held else 1)
	}
}

// An item stands on the ground under its own place, wherever its layer's
// translation draws it.
@(test)
port__placement__dynamic__an_item_stands_on_the_ground_under_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	// Terrarium heights of 1000 m in the west half, 2000 m in the east one.
	texels := make([dynamic]u8, 0, 8 * 8 * 4)
	for i in 0 ..< 8 * 8 {
		if i % 8 < 4 {
			append(&texels, 131, 232, 0, 255)
		} else {
			append(&texels, 135, 208, 0, 255)
		}
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {8, 8},
		data = texels,
	}
	tiles := make([dynamic]Drawn_Tile)
	append(
		&tiles,
		Drawn_Tile {
			id = overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
			drawn = true,
			dem = Drawn_Dem {
				id = data_tile_id_from_zxy(0, 0, 0),
				image = mln_style.shared_premultiplied_image_create(image),
				image_id = 1,
				dim = 4,
				coords = {scale = 1.0},
				min = 1000.0,
				max = 2000.0,
			},
		},
	)
	ground := terrain_elevation_of_drawn(tiles, dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}), 1.0, {}, false)
	defer support.arc_release(ground)
	item := center_item(0)
	item.anchor = {1024.0, 4096.0}
	item.elevation = 100.0
	params := never_params()
	params.translate_px = {320.0, 0.0}
	placed := place_items(&view, params, {item}, .Continuous, false, ground)
	defer placed_alone_destroy(&placed)
	if testing.expect_value(t, len(placed.index.features), 1) {
		stands_at, ok := placed.index.features[0].stands_at.?
		testing.expect(t, ok && stands_at.point == {6144.0, 4096.0})
		testing.expect_value(t, stands_at.height, 1100.0)
	}
}

// Of items that cross the border by the same length, those of the first bucket
// place first, whatever their sort keys.
@(test)
port__placement__dynamic__crossing_items_tie_by_their_bucket :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	first_stored, first_id := stored_center_item(0)
	second_stored, second_id := stored_center_item(0)
	append(&first_stored.bucket.collision_items, center_item(0))
	first_stored.bucket.collision_items[1].anchor = {0.0, 4096.0}
	first_stored.bucket.collision_items[1].sort_key = 2.0
	second_stored.bucket.collision_items[0].anchor = {0.0, 4096.0}
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	first_key, first_pb := placed_bucket(0, 1, first_id, 1, tile_id, false, &view, never_params())
	second_key, second_pb := placed_bucket(0, 1, second_id, 2, tile_id, false, &view, never_params())
	first_pb.data.tile.matrix_ = first_pb.data.tile.projection.main_matrix
	second_pb.data.tile.matrix_ = second_pb.data.tile.projection.main_matrix
	buckets := test_buckets_make({{first_key, first_stored}, {second_key, second_stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {first_pb, second_pb})
	index := collision_index_make(&view, .Tile)
	defer collision_index_destroy(&index)
	place_cx := Place_Cx {
		index   = &index,
		view    = &view,
		mode    = .Tile,
		buckets = &buckets.laid_buckets,
	}
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	erased_placement_begin(&placement.erased_placement, &place_cx)
	erased_placement_place_crossing(&placement.erased_placement, layers, &place_cx)
	if testing.expect_value(t, len(index.features), 1) {
		testing.expect_value(t, index.features[0].bucket_instance_id, 1)
	}
}

// What a commit says of its marks, over an item's life: on the screen, off it,
// blocked, and gone with its tile.
@(test)
port__placement__dynamic__commit_tells_what_changed_and_what_fades :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	stored, id := stored_center_item(7)
	blocker_stored, blocker_id := stored_center_item(0)
	blocker_stored.bucket.collision_items[0].anchor = {1408.0, 4096.0}
	key, pb := placed_bucket(1, 1, id, 1, tile_id, false, &view, never_params())
	defer placed_dynamic_bucket_destroy(&pb)
	blocker_key, blocker_pb := placed_bucket(0, 2, blocker_id, 2, tile_id, false, &view, never_params())
	defer placed_dynamic_bucket_destroy(&blocker_pb)
	buckets := test_buckets_make({{key, stored}, {blocker_key, blocker_stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	layers := []Placing_Layer {
		{key = 0, position = 0, group = COLLISION_GROUP_ALL},
		{key = 1, position = 1, group = COLLISION_GROUP_ALL},
	}
	round :: proc(
		placement: ^Dynamic_Placement,
		buckets: ^Test_Buckets,
		view: ^View,
		layers: []Placing_Layer,
		fade: f32,
	) -> Placed {
		return run_round(placement, buckets, view, layers, .Continuous, fade)
	}

	set_buckets(&placement, {placed_dynamic_bucket_clone(&pb)})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.0), Placed{changed = true, settled = false})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.5), Placed{changed = false, settled = false})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.5), Placed{changed = false, settled = true})
	testing.expect_value(t, len(placement.cross_tile_winners), 1)

	// Off the screen, though in the grid, a new item needs no fade.
	set_buckets(&placement, {placed_dynamic_bucket_clone(&blocker_pb), placed_dynamic_bucket_clone(&pb)})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.1), Placed{changed = false, settled = true})
	testing.expect_value(
		t,
		placement_state(&placement, blocker_id, 0, 0),
		Dynamic_Placement_State{opacity = 1.0, placed = true},
	)

	// Over the item, it blocks it, which fades out but keeps its key until it
	// is gone.
	buckets.buckets[blocker_key].bucket.collision_items[0].anchor = {4096.0, 4096.0}
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.25), Placed{changed = true, settled = false})
	testing.expect_value(t, len(placement.cross_tile_winners), 1)
	testing.expect_value(
		t,
		placement_state(&placement, id, 0, 0),
		Dynamic_Placement_State{opacity = 1.0, placed = false},
	)
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 1.0), Placed{changed = false, settled = true})
	testing.expect_value(t, len(placement.cross_tile_winners), 0)

	// Gone with its tile, an item's opacity fades on without an owner.
	set_buckets(&placement, {placed_dynamic_bucket_clone(&pb)})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.0), Placed{changed = true, settled = false})
	_ = round(&placement, &buckets, &view, layers, 1.0)
	_ = round(&placement, &buckets, &view, layers, 1.0)
	set_buckets(&placement, {})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.25), Placed{changed = true, settled = false})
	testing.expect_value(t, len(placement.current), 1)
	testing.expect_value(t, len(placement.cross_tile_winners), 0)
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 0.25), Placed{changed = false, settled = false})
	testing.expect_value(t, round(&placement, &buckets, &view, layers, 1.0), Placed{changed = false, settled = true})
	testing.expect_value(t, len(placement.current), 0)
}

// Without a placement, an update leaves the states that are there.
@(test)
port__placement__dynamic__an_update_without_a_placement_changes_no_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	stored, id := stored_center_item(0)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, 1, id, 1, tile_id, false, &view, never_params())
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	set_buckets(&placement, {pb})
	layers := []Placing_Layer{{key = 0, position = 0, group = COLLISION_GROUP_ALL}}
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	version, _, _ := dynamic_placement_bucket_state(&placement, id, 0)

	for _, &state in placement.current {
		state.opacity = 0.5
	}
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	update_cx := Placement_Update_Cx {
		view    = &view,
		mode    = .Continuous,
		placed  = false,
		buckets = &buckets.laid_buckets,
		changed = &changed,
	}
	erased_placement_update(&placement.erased_placement, &update_cx)
	testing.expect_value(t, placement_state(&placement, id, 0, 0).opacity, 0.0)
	testing.expect_value(t, len(changed.wrapped), 0)
	kept, _, _ := dynamic_placement_bucket_state(&placement, id, 0)
	testing.expect_value(t, kept, version)

	// But a bucket that gained items gets their states.
	grown := &buckets.buckets[key]
	append(&grown.bucket.collision_items, center_item(0))
	erased_placement_update(&placement.erased_placement, &update_cx)
	testing.expect_value(t, placement_state(&placement, id, 0, 0).opacity, 0.5)
	testing.expect_value(t, placement_state(&placement, id, 0, 1), Dynamic_Placement_State{})
	testing.expect_value(t, len(changed.wrapped), 1)
	next, _, _ := dynamic_placement_bucket_state(&placement, id, 0)
	testing.expect(t, next > version)
}

// The tile's matrices are compared by value: a 0 equals a -0, and a NaN equals
// nothing.
@(test)
port__placement__dynamic__a_frame_changes_with_its_layers_params_and_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	stored, id := stored_center_item(7)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, 1, id, 1, tile_id, false, &view, never_params())
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	collected_layer(&placement, 1, {pb})
	layers := []Placing_Layer{{key = 1, position = 0, group = COLLISION_GROUP_ALL}}
	layer := &placement.layers[0]
	tile := &layer.buckets[0].tile
	tile.matrix_[0, 1] = 0.0

	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{added = true, changed = true})
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{})
	tile.matrix_[0, 1] = math.copy_sign(f64(0.0), -1.0)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{})
	tile.matrix_[0, 1] = 1.0
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
	tile.matrix_[0, 1] = 0.0
	matrices := [?]^matrix[4, 4]f64{&tile.matrix_, &tile.projection.main_matrix, &tile.projection.fallback_matrix}
	for m in matrices {
		was := m[3, 3]
		m[3, 3] = was + 1.0
		testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
		m[3, 3] = was
	}
	tile.projection.translate.x += 1.0
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
	tile.projection.translate.x -= 1.0
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{})
	layer.params.box_scale = 2.0
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
	layer.params.box_scale = 1.0
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{})
	tile.matrix_[0, 1] = math.nan_f64()
	run_round(&placement, &buckets, &view, layers, .Continuous, 0.0)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})

	// A frame that collects no layer drops the last one's buckets.
	erased_placement_begin_frame(&placement.erased_placement)
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})
	testing.expect_value(t, len(placement.buckets), 0)
	testing.expect_value(t, len(layer.buckets), 0)
	_, _, kept := dynamic_placement_bucket_state(&placement, id, 0)
	testing.expect(t, !kept)
}

// A tile that moves to another world copy on the globe takes only the keys it
// owns there, and none that a tile of that copy has.
@(test)
port__placement__dynamic__a_moved_tile_takes_its_own_keys_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_with(t, {}, true)
	defer view_destroy(&view)
	stored, id := stored_center_item(7)
	tile_id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	key, pb := placed_bucket(0, 1, id, 1, tile_id, false, &view, never_params())
	buckets := test_buckets_make({{key, stored}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	collected_layer(&placement, 1, {pb})
	prepare(&placement, &buckets, &view)
	moving := placement.buckets[0].instance_id

	winners := &placement.cross_tile_winners
	winners[{layer_hash = 1, wrap = 0, cross_tile_key = 7}] = {moving, 0}
	winners[{layer_hash = 1, wrap = 0, cross_tile_key = 8}] = {moving, 1}
	winners[{layer_hash = 1, wrap = 0, cross_tile_key = 9}] = {moving + 1, 2}
	winners[{layer_hash = 1, wrap = 1, cross_tile_key = 8}] = {moving + 1, 3}
	winners[{layer_hash = 1, wrap = 5, cross_tile_key = 7}] = {moving, 4}
	for id_, owner in winners {
		placement.current[id_] = {
			opacity = f32(owner.item_index) / 10.0,
			placed  = true,
		}
	}
	placement.layers[0].buckets[0].tile.id.wrap = 1
	testing.expect_value(t, prepare(&placement, &buckets, &view), Prepared{changed = true})

	testing.expect_value(t, len(winners), 4)
	testing.expect_value(t, len(placement.current), 4)
	moved, ok := winners[{layer_hash = 1, wrap = 1, cross_tile_key = 7}]
	testing.expect(t, ok && moved.bucket_instance_id == moving && moved.item_index == 0)
	other, other_ok := winners[{layer_hash = 1, wrap = 0, cross_tile_key = 9}]
	testing.expect(t, other_ok && other.bucket_instance_id == moving + 1 && other.item_index == 2)
	there, there_ok := winners[{layer_hash = 1, wrap = 1, cross_tile_key = 8}]
	testing.expect(t, there_ok && there.bucket_instance_id == moving + 1 && there.item_index == 3)
	elsewhere, elsewhere_ok := winners[{layer_hash = 1, wrap = 5, cross_tile_key = 7}]
	testing.expect(t, elsewhere_ok && elsewhere.bucket_instance_id == moving && elsewhere.item_index == 4)
	for id_, owner in winners {
		testing.expect_value(t, placement.current[id_].opacity, f32(owner.item_index) / 10.0)
	}
}

// A layer as `collect` reads it: only its base.
Based_Layer :: struct {
	render_layer: Render_Layer,
	base:         Render_Layer_Base, // Owned.
}

@(rodata)
based_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {
		return &container_of(self, Based_Layer, "render_layer").base
	},
}

// `collect` keeps each tile's bucket of the layer that has items to place: not
// another layer's, an empty one, or one that isn't laid out.
@(test)
port__placement__dynamic__collect_keeps_the_layers_buckets :: proc(t: ^testing.T) {
	testkit.begin(t)
	json_layer :: proc(t: ^testing.T, text: string) -> ^Erased_Evaluated_Layer {
		value, err := serde_json.from_str(text)
		testing.expect(t, err == nil)
		return layer(value)
	}
	dots := Based_Layer {
		render_layer = {vtable = &based_layer_vtable},
		base = render_layer_base_make(json_layer(t, `{"id": "dots", "type": "circle", "source-layer": "pts"}`)),
	}
	defer render_layer_base_destroy(&dots.base)

	buckets := layout_buckets_with_capacity(3)
	leaders := [3]string{"", "dots", "other"}
	names := [3]string{"a", "b", "c"}
	for leader, i in leaders {
		bucket := dynamic_bucket_default()
		append(&bucket.collision_items, center_item(0))
		bucket.bucket_leader_id = strings.clone(leader)
		layout_buckets_add(&buckets, erase(bucket, &dynamic_bucket_type), {{names[i], dots.base.evaluated_properties}})
	}
	layout_buckets_add(
		&buckets,
		erase(dynamic_bucket_default(), &dynamic_bucket_type),
		{{"d", dots.base.evaluated_properties}},
	)
	builder := feature_index_builder_make(nil)
	index := support.arc_create(feature_index_feature_index_builder_finish(builder), query_feature_index_destroy)
	contents := Contents(
		new_clone(
			geometry_contents_make(
				Layout_Result{layer_render_data = buckets, feature_index = index},
				answer_default(),
				dependencies_default(),
			),
		),
	)
	defer contents_destroy(&contents)

	data_id := data_tile_id_from_zxy(1, 1, 0)
	tiles := [2]Render_Tile {
		render_tile_of_data_id(Unwrapped_Tile_ID{0, data_id.canonical}, data_id, false),
		render_tile_of_data_id(Unwrapped_Tile_ID{1, data_id.canonical}, data_id, true),
	}
	tiles[1].slot = 3
	shown := [2]Maybe(Tile_Content){&contents, &contents}
	found := [?]Found_Tile {
		{0, 0}, // Not of the layer's range of found tiles.
		{0, 0},
		{1, 1},
		{0, 2}, // The bucket of the layer `other`.
		{0, 3}, // Without items.
		{0, nil},
		{0, View_Place_Own{}},
		{0, 4}, // No such place.
		{2, 0}, // No such tile.
	}
	render_layer_base_set_found(&dots.base, {1, len(found)})
	source_tiles := Frame_Source_Tiles {
		tiles     = tiles[:],
		contents  = shown[:],
		found     = found[:],
		occluders = nil,
	}

	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	collect :: proc(
		placement: ^Dynamic_Placement,
		layer: ^Based_Layer,
		tiles: Maybe(Frame_Source_Tiles),
		source: Maybe(Source_Key),
	) -> bool {
		return erased_placement_collect(&placement.erased_placement, 4, &layer.render_layer, tiles, source)
	}
	testing.expect(t, !collect(&placement, &dots, source_tiles, Source_Key(9)))
	dots.base.evaluation.placement = never_params()
	testing.expect(t, !collect(&placement, &dots, nil, Source_Key(9)))
	testing.expect(t, !collect(&placement, &dots, source_tiles, nil))
	testing.expect_value(t, placement.active, 0)

	testing.expect(t, collect(&placement, &dots, source_tiles, Source_Key(9)))
	testing.expect_value(t, placement.active, 1)
	frame := &placement.layers[0]
	testing.expect_value(t, frame.key, 4)
	testing.expect_value(t, frame.layer_hash, hash_layer_id("dots"))
	if testing.expect_value(t, len(frame.buckets), 2) {
		first, second := &frame.buckets[0], &frame.buckets[1]
		testing.expect_value(t, first.bucket, Bucket_Key{source = Source_Key(9), tile = data_id, bucket = 0})
		testing.expect_value(
			t,
			second.bucket,
			Bucket_Key{source = Source_Key(9), tile = data_id, slot = 3, bucket = 1},
		)
		testing.expect(t, !first.tile.hold_for_fade && second.tile.hold_for_fade)
		testing.expect_value(t, second.tile.id, tiles[1].id)
		for data in frame.buckets {
			testing.expect_value(t, support.shared_string_text(data.source_layer), "pts")
			testing.expect_value(t, support.shared_string_text(data.leader_id), "dots")
			testing.expect(t, data.feature_index == index)
		}
	}

	// The next frame takes the layer's new values in the same place; a layer of
	// another style, that style's.
	erased_placement_begin_frame(&placement.erased_placement)
	params := never_params()
	params.box_scale = 3.0
	dots.base.evaluation.placement = params
	testing.expect(t, collect(&placement, &dots, source_tiles, Source_Key(9)))
	testing.expect_value(t, len(placement.layers), 1)
	testing.expect_value(t, len(placement.layers[0].buckets), 2)
	testing.expect_value(t, placement.layers[0].params.box_scale, 3.0)
	squares := Based_Layer {
		render_layer = {vtable = &based_layer_vtable},
		base = render_layer_base_make(json_layer(t, `{"id": "squares", "type": "circle", "source-layer": "pts"}`)),
	}
	defer render_layer_base_destroy(&squares.base)
	squares.base.evaluation.placement = params
	erased_placement_begin_frame(&placement.erased_placement)
	testing.expect(
		t,
		!collect(
			&placement,
			&squares,
			Frame_Source_Tiles{tiles = nil, contents = nil, found = nil, occluders = nil},
			Source_Key(9),
		),
	)
	testing.expect_value(t, placement.layers[0].layer_hash, hash_layer_id("squares"))
	testing.expect(t, placement.layers[0].style == squares.base.style)
	testing.expect_value(t, len(placement.layers[0].buckets), 0)
}

// Items of one sort key place in their order in the bucket.
@(test)
port__placement__dynamic__equal_sort_keys_place_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	items := [3]Dynamic_Collision_Item{center_item(0), center_item(0), center_item(0)}
	for key in ([2]f32{1.0, math.nan_f32()}) {
		for &item, i in items {
			item.sort_key = key
			// Apart, so that each places.
			item.base_box_px += {40.0 * f32(i), 0.0, 40.0 * f32(i), 0.0}
		}
		placed := place_items(&view, never_params(), items[:])
		defer placed_alone_destroy(&placed)
		if !testing.expect_value(t, len(placed.tested), 3) {
			return
		}
		for i in 1 ..< 3 {
			before, after := placed.tested[i - 1].shape.(Grid_Aabb), placed.tested[i].shape.(Grid_Aabb)
			testing.expectf(t, before.min.x < after.min.x, "%v: %d", key, i)
		}
		for &item, i in items {
			item.base_box_px -= {40.0 * f32(i), 0.0, 40.0 * f32(i), 0.0}
		}
	}
}

// Each new bucket's state has a version of its own from the start.
@(test)
port__placement__dynamic__a_new_bucket_has_a_new_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view()
	defer view_destroy(&view)
	first, first_id := stored_center_item(0)
	second, second_id := stored_center_item(0)
	tile_ids := [2]Overscaled_Tile_ID {
		overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0)),
		overscaled_tile_id_make(0, 1, mln_style.canonical_tile_id_make(0, 0, 0)),
	}
	first_key, a := placed_bucket(0, 1, first_id, 1, tile_ids[0], false, &view, never_params())
	second_key, b := placed_bucket(0, 1, second_id, 2, tile_ids[1], false, &view, never_params())
	buckets := test_buckets_make({{first_key, first}, {second_key, second}})
	defer test_buckets_destroy(&buckets)
	placement := dynamic_placement_make("test:markers")
	defer dynamic_placement_destroy(&placement)
	collected_layer(&placement, 1, {a, b})
	testing.expect(t, prepare(&placement, &buckets, &view).added)
	one, _, has_one := dynamic_placement_bucket_state(&placement, first_id, 0)
	two, _, has_two := dynamic_placement_bucket_state(&placement, second_id, 1)
	testing.expect(t, has_one && has_two)
	testing.expect(t, one != 0 && two != 0 && one != two)
	testing.expect_value(t, placement.next_version, 2)
	testing.expect(t, !prepare(&placement, &buckets, &view).added)
	testing.expect_value(t, placement.next_version, 2)
}

// Past Mercator's far plane, where the view shows the horizon, an item has no
// box to test, but one that lies on the map has.
@(test)
port__placement__dynamic__an_item_past_the_horizon_has_no_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {256, 256}) == nil)
	limits := transform.state.limits
	limits.max_pitch = 85.0
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	camera := Camera_Options {
		zoom  = 14.0,
		pitch = 85.0,
	}
	transform_jump_to(&transform, &camera)
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	testing.expect(t, view_shows_horizon(&view))
	params := never_params()
	item := center_item(0)
	item.anchor = {4096.0, 1000.0}
	for on_the_map in ([2]bool{false, true}) {
		params.pitch_with_map = on_the_map
		placed := place_items(&view, params, {item})
		defer placed_alone_destroy(&placed)
		testing.expect_value(t, len(placed.tested), 1 if on_the_map else 0)
	}
}
