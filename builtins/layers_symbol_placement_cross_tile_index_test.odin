#+test
#+private file
package mln_builtins

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

unwrapped_lat_lng :: proc(latitude, longitude: f64) -> mln_style.Unwrapped_Lat_Lng {
	location, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no valid LatLng", latitude, longitude)
	return location
}

// A symbol that `bucket` makes: a point and a text.
Bucket_Symbol :: struct {
	x:    f32,
	y:    f32,
	text: string,
}

// A bucket and its placement state, numbered `bucket_instance_id`, of
// symbols at `(x, y)` with the text `key`. Free them with
// `symbol_bucket_destroy` and `symbol_placement_state_destroy`.
bucket :: proc(
	symbols: []Bucket_Symbol,
	bucket_instance_id: u32,
) -> (
	bucket_: Symbol_Bucket,
	state: Symbol_Placement_State,
) {
	pools: Symbol_Instance_Pools
	instances := make([dynamic]Symbol_Instance, 0, len(symbols))
	for symbol in symbols {
		append(
			&instances,
			Symbol_Instance {
				anchor = Anchor{point = {symbol.x, symbol.y}, angle = 0.0, segment = 0},
				key = pool_range_extend(&pools.keys, transmute([]u8)symbol.text),
				data_feature_index = 0,
				sort_index = 0,
				height_offset = 0.0,
				text = nil,
				icon = nil,
			},
		)
	}
	paint_properties: mln_style.Sorted_Map(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol))
	text_size: mln_style.Property_Value(f32) = f32(16.0)
	icon_size: mln_style.Property_Value(f32) = f32(1.0)
	bucket_ = symbol_bucket_make(
		{
			layout = shared_symbol_layout_properties_create({}),
			paint_properties = &paint_properties,
			text_size = &text_size,
			icon_size = &icon_size,
			zoom = 0.0,
			canonical = mln_style.canonical_tile_id_make(0, 0, 0),
			tile_pixel_ratio = 1.0,
			leader_id = support.shared_string_create("test"),
			source_layer_name = support.shared_string_create(""),
			camera_filter = nil,
		},
		{},
		instances,
		pools,
		{},
	)
	state = symbol_placement_state_make(&bucket_)
	state.bucket_instance_id = bucket_instance_id
	return bucket_, state
}

// The cross-tile ids of `state`, 0 for none, in temp memory.
ids_of :: proc(state: ^Symbol_Placement_State) -> []u32 {
	return slice.clone(state.cross_tile_ids[:], context.temp_allocator)
}

expect_ids :: proc(t: ^testing.T, ids, expected: []u32, message := "", loc := #caller_location) {
	testing.expectf(t, slice.equal(ids, expected), "%s: %v, not %v", message, ids, expected, loc = loc)
}

// Free the view with `mln_engine.view_destroy`.
camera_at :: proc(lat, lon, zoom: f64, globe: bool) -> mln_engine.View {
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {width = 512, height = 512})
	if globe {
		mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
	}
	center := unwrapped_lat_lng(lat, lon)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	return mln_engine.view_clone(&state.view)
}

// A layer's index and its ids, under a camera. Free it with
// `fixture_destroy`.
Fixture :: struct {
	index:  Layer_Index, // Owned.
	ids:    Id_Allocator,
	camera: mln_engine.View, // Owned.
}

// Only overscaled tiles check the viewport, so any camera does for
// the others.
fixture_make :: proc() -> Fixture {
	return {index = layer_index_default(), ids = {}, camera = camera_at(0.0, 0.0, 0.0, false)}
}

fixture_destroy :: proc(self: ^Fixture) {
	layer_index_destroy(&self.index)
	mln_engine.view_destroy(&self.camera)
	self^ = {}
}

// Takes ownership of `camera`.
set_camera :: proc(self: ^Fixture, camera: mln_engine.View) {
	mln_engine.view_destroy(&self.camera)
	self.camera = camera
}

// Adds `bucket_` for the tile `z/x/y`, whose ids it returns, in temp memory.
fixture_add :: proc(
	self: ^Fixture,
	z: u8,
	x, y: u32,
	bucket_: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
) -> []u32 {
	fixture_add_tile(self, mln_engine.overscaled_tile_id_with_zxy(z, 0, z, x, y), bucket_, state)
	return ids_of(state)
}

fixture_add_tile :: proc(
	self: ^Fixture,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket_: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
) -> bool {
	projection: mln_engine.Projection_Data
	viewport := viewport_of(&self.camera, tile, &projection)
	return layer_index_add_bucket(&self.index, tile, bucket_, state, &self.ids, viewport)
}

fixture_refresh_viewport :: proc(
	self: ^Fixture,
	tile: mln_engine.Overscaled_Tile_ID,
	bucket_: ^Symbol_Bucket,
	state: ^Symbol_Placement_State,
) -> bool {
	projection: mln_engine.Projection_Data
	viewport := viewport_of(&self.camera, tile, &projection)
	return layer_index_refresh_viewport(&self.index, tile, bucket_, state, &self.ids, viewport)
}

// The viewport of `camera` over `tile`, whose projection it puts in `projection`.
// Borrowed: valid as long as both are.
viewport_of :: proc(
	camera: ^mln_engine.View,
	tile: mln_engine.Overscaled_Tile_ID,
	projection: ^mln_engine.Projection_Data,
) -> Index_Viewport {
	tile_id := mln_engine.overscaled_tile_id_to_unwrapped(tile)
	projection^ = mln_engine.view_projection_data(camera, tile_id)
	return {camera, tile_id, projection, nil}
}

fixture_keep_only :: proc(self: ^Fixture, buckets: []u32) -> bool {
	current := make(map[u32]struct{})
	defer delete(current)
	for id in buckets {
		current[id] = {}
	}
	return layer_index_remove_stale_buckets(&self.index, &current)
}

@(test)
layers__symbol__placement__cross_tile_index__tests__symbols_take_the_ids_of_their_matches_in_parent_and_child_tiles :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	main_, main_state := bucket({{1000.0, 1000.0, "Detroit"}, {2000.0, 2000.0, "Toronto"}}, 1)
	defer symbol_bucket_destroy(&main_)
	defer symbol_placement_state_destroy(&main_state)
	expect_ids(t, fixture_add(&fixture, 6, 8, 8, &main_, &main_state), {1, 2})

	child, child_state := bucket(
		{
			{2000.0, 2000.0, "Detroit"},
			{2000.0, 2000.0, "Windsor"},
			{3000.0, 3000.0, "Toronto"},
			{4001.0, 4001.0, "Toronto"},
		},
		2,
	)
	defer symbol_bucket_destroy(&child)
	defer symbol_placement_state_destroy(&child_state)
	// Detroit matches, Windsor has another key, the first Toronto stands
	// elsewhere, and the second stands near enough.
	expect_ids(t, fixture_add(&fixture, 7, 16, 16, &child, &child_state), {1, 3, 4, 2})

	parent, parent_state := bucket({{500.0, 500.0, "Detroit"}}, 3)
	defer symbol_bucket_destroy(&parent)
	defer symbol_placement_state_destroy(&parent_state)
	expect_ids(t, fixture_add(&fixture, 5, 4, 4, &parent, &parent_state), {1})

	// Once the child is gone, its Windsor matches nothing.
	fixture_keep_only(&fixture, {1})
	grandchild, grandchild_state := bucket({{4000.0, 4000.0, "Detroit"}, {4000.0, 4000.0, "Windsor"}}, 4)
	defer symbol_bucket_destroy(&grandchild)
	defer symbol_placement_state_destroy(&grandchild_state)
	expect_ids(t, fixture_add(&fixture, 8, 32, 32, &grandchild, &grandchild_state), {1, 5})
}

@(test)
layers__symbol__placement__cross_tile_index__tests__a_tile_moved_to_another_wrap_keeps_its_symbols :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The globe moves a loaded tile to another wrap instead of loading it
	// again: its bucket keeps the ids.
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	symbols, state := bucket({{1000.0, 1000.0, "Detroit"}, {2000.0, 2000.0, "Toronto"}}, 1)
	defer symbol_bucket_destroy(&symbols)
	defer symbol_placement_state_destroy(&state)
	tile := mln_engine.overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
	testing.expect(t, fixture_add_tile(&fixture, tile, &symbols, &state))
	expect_ids(t, ids_of(&state), {1, 2})

	testing.expect(t, !fixture_add_tile(&fixture, mln_engine.overscaled_tile_id_unwrap_to(tile, 1), &symbols, &state))
	expect_ids(t, ids_of(&state), {1, 2})
	testing.expect(t, !fixture_keep_only(&fixture, {1}))
}

@(test)
layers__symbol__placement__cross_tile_index__tests__a_bucket_added_again_takes_the_ids_of_the_tiles_indexed_since :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	main_, main_state := bucket({{1000.0, 1000.0, "Detroit"}}, 1)
	defer symbol_bucket_destroy(&main_)
	defer symbol_placement_state_destroy(&main_state)
	expect_ids(t, fixture_add(&fixture, 6, 8, 8, &main_, &main_state), {1})
	fixture_keep_only(&fixture, {})

	child, child_state := bucket({{2000.0, 2000.0, "Detroit"}}, 2)
	defer symbol_bucket_destroy(&child)
	defer symbol_placement_state_destroy(&child_state)
	expect_ids(t, fixture_add(&fixture, 7, 16, 16, &child, &child_state), {2})
	expect_ids(t, fixture_add(&fixture, 6, 8, 8, &main_, &main_state), {2})
}

@(test)
layers__symbol__placement__cross_tile_index__tests__matching_symbols_take_each_id_once_within_a_tile :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The same tile's next bucket, or a child's.
	second_tiles := [?]struct {
		zoom: u8,
		x, y: u32,
	}{{6, 8, 8}, {7, 16, 16}}
	for second_tile in second_tiles {
		fixture := fixture_make()
		defer fixture_destroy(&fixture)
		first, first_state := bucket({{1000.0, 1000.0, ""}, {1000.0, 1000.0, ""}}, 1)
		defer symbol_bucket_destroy(&first)
		defer symbol_placement_state_destroy(&first_state)
		expect_ids(t, fixture_add(&fixture, 6, 8, 8, &first, &first_state), {1, 2})
		at := f32(1000.0) if second_tile.zoom == 6 else f32(2000.0)
		second, second_state := bucket({{at, at, ""}, {at, at, ""}, {at, at, ""}}, 2)
		defer symbol_bucket_destroy(&second)
		defer symbol_placement_state_destroy(&second_state)
		expect_ids(
			t,
			fixture_add(&fixture, second_tile.zoom, second_tile.x, second_tile.y, &second, &second_state),
			{1, 2, 3},
			fmt.tprint(second_tile),
		)
	}
}

@(test)
layers__symbol__placement__cross_tile_index__tests__symbols_off_the_screen_of_an_overscaled_tile_get_no_id :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// On the globe the anchors go through the sphere, not the tile matrix.
	for globe in ([?]bool{false, true}) {
		fixture := fixture_make()
		defer fixture_destroy(&fixture)
		tile := mln_engine.overscaled_tile_id_with_zxy(7, 0, 6, 18, 24)
		symbols, state := bucket({{1000.0, 1000.0, "Washington"}, {2000.0, 2000.0, "Richmond"}}, 1)
		defer symbol_bucket_destroy(&symbols)
		defer symbol_placement_state_destroy(&state)
		message := fmt.tprintf("globe %v", globe)
		set_camera(&fixture, camera_at(60.0, 25.0, 7.0, globe))
		testing.expect(t, fixture_add_tile(&fixture, tile, &symbols, &state), message)
		expect_ids(t, ids_of(&state), {0, 0}, message)

		// Prepare skips viewport reindexing for already-indexed buckets;
		// placement refreshes the viewport right before placing.
		set_camera(&fixture, camera_at(39.0, -76.0, 7.0, globe))
		testing.expect(t, !fixture_add_tile(&fixture, tile, &symbols, &state), message)
		expect_ids(t, ids_of(&state), {0, 0}, message)

		testing.expect(t, fixture_refresh_viewport(&fixture, tile, &symbols, &state), message)
		expect_ids(t, ids_of(&state), {1, 2}, message)
	}
}

// Re-adding an already-indexed overscaled tile leaves its ids untouched
// until a placement refreshes its viewport. Under the same camera that
// changes nothing, and the index says so; a camera that leaves a symbol
// and comes back gives it a new one. Placement keys symbols by their ids,
// so the bucket's revision counts the changes.
@(test)
layers__symbol__placement__cross_tile_index__tests__refreshing_viewport_revises_the_ids_only_when_they_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	tile := mln_engine.overscaled_tile_id_with_zxy(7, 0, 6, 18, 24)
	symbols, state := bucket({{1000.0, 1000.0, "Pittsburgh"}, {8000.0, 8000.0, "Norfolk"}}, 1)
	defer symbol_bucket_destroy(&symbols)
	defer symbol_placement_state_destroy(&state)
	over := camera_at(40.5, -78.0, 7.0, false)
	defer mln_engine.view_destroy(&over)
	away := camera_at(60.0, 25.0, 7.0, false)
	defer mln_engine.view_destroy(&away)
	// What `frame` adds a bucket's symbols with.
	Frame :: struct {
		fixture: ^Fixture,
		tile:    mln_engine.Overscaled_Tile_ID,
		symbols: ^Symbol_Bucket,
		state:   ^Symbol_Placement_State,
	}
	frames := Frame{&fixture, tile, &symbols, &state}
	frame :: proc(
		self: ^Frame,
		camera: ^mln_engine.View,
		refresh := true,
	) -> (
		changed: bool,
		ids: []u32,
		revision: u32,
	) {
		set_camera(self.fixture, mln_engine.view_clone(camera))
		changed = fixture_add_tile(self.fixture, self.tile, self.symbols, self.state)
		changed |= refresh && fixture_refresh_viewport(self.fixture, self.tile, self.symbols, self.state)
		return changed, ids_of(self.state), self.state.cross_tile_ids_revision
	}

	changed, ids, revision := frame(&frames, &over)
	testing.expect(t, changed)
	if !testing.expect_value(t, len(ids), 2) {
		return
	}
	testing.expectf(t, ids[1] == 0, "a symbol off the screen: %v", ids)
	{
		again, again_ids, again_revision := frame(&frames, &over)
		testing.expect(t, !again, "the same camera")
		expect_ids(t, again_ids, ids, "the same camera")
		testing.expectf(t, again_revision == revision, "the same camera: %v, not %v", again_revision, revision)
	}
	{
		// A non-placement frame only calls `fixture_add_tile`, leaving ids unchanged.
		moved, moved_ids, moved_revision := frame(&frames, &away, refresh = false)
		testing.expect(t, !moved)
		expect_ids(t, moved_ids, ids)
		testing.expect_value(t, moved_revision, revision)
	}
	{
		left, left_ids, left_revision := frame(&frames, &away)
		testing.expect(t, left)
		expect_ids(t, left_ids, {0, 0})
		testing.expect_value(t, left_revision, revision + 1)
	}
	{
		again, _, _ := frame(&frames, &away)
		testing.expect(t, !again, "the same camera, away")
	}
	back_changed, back, back_revision := frame(&frames, &over)
	testing.expect(t, back_changed)
	testing.expectf(t, !slice.equal(back, ids), "a new id for the symbol the camera left: %v", back)
	testing.expect(t, back_revision != revision)
}

// As the view pans back and forth over an overscaled tile, a symbol
// that stays in view keeps its id, one that comes into view takes one,
// and one that leaves gives its id up — even after every symbol in the
// bucket had entered view; placements between change nothing.
@(test)
layers__symbol__placement__cross_tile_index__tests__panning_over_an_overscaled_tile_changes_only_the_ids_that_enter_or_leave_the_view :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	tile := mln_engine.overscaled_tile_id_with_zxy(7, 0, 6, 18, 24)
	// Only Pittsburgh (west) and Norfolk (east), so at `middle` every
	// symbol in the bucket is in view and `has_uninitialized_symbols`
	// becomes false before panning back west.
	symbols, state := bucket({{1000.0, 1000.0, "Pittsburgh"}, {8000.0, 8000.0, "Norfolk"}}, 1)
	defer symbol_bucket_destroy(&symbols)
	defer symbol_placement_state_destroy(&state)
	west := camera_at(40.5, -78.0, 7.0, false)
	defer mln_engine.view_destroy(&west)
	middle := camera_at(38.5, -76.0, 7.0, false)
	defer mln_engine.view_destroy(&middle)
	// What `expect_placed` places a bucket's symbols with.
	Placed :: struct {
		t:       ^testing.T,
		fixture: ^Fixture,
		tile:    mln_engine.Overscaled_Tile_ID,
		symbols: ^Symbol_Bucket,
		state:   ^Symbol_Placement_State,
	}
	placed := Placed{t, &fixture, tile, &symbols, &state}
	// Checks a frame with a placement at `camera`: whether an id changed, the
	// ids, and whether symbols still wait for one.
	expect_placed :: proc(
		self: ^Placed,
		camera: ^mln_engine.View,
		changed: bool,
		ids: []u32,
		uninitialized: bool,
		message := "",
		loc := #caller_location,
	) {
		set_camera(self.fixture, mln_engine.view_clone(camera))
		did_change := fixture_add_tile(self.fixture, self.tile, self.symbols, self.state)
		did_change |= fixture_refresh_viewport(self.fixture, self.tile, self.symbols, self.state)
		testing.expectf(self.t, did_change == changed, "%s: changed %v", message, did_change, loc = loc)
		expect_ids(self.t, ids_of(self.state), ids, message, loc)
		testing.expectf(
			self.t,
			self.state.has_uninitialized_symbols == uninitialized,
			"%s: has uninitialized symbols %v",
			message,
			self.state.has_uninitialized_symbols,
			loc = loc,
		)
	}

	expect_placed(&placed, &west, true, {1, 0}, true)
	expect_placed(&placed, &west, false, {1, 0}, true, "a frame that moves nothing")
	expect_placed(&placed, &middle, true, {1, 2}, false, "Norfolk comes into view")
	expect_placed(&placed, &middle, false, {1, 2}, false)
	expect_placed(&placed, &west, true, {1, 0}, true, "Norfolk leaves the view")
	expect_placed(&placed, &west, false, {1, 0}, true)
	expect_placed(&placed, &middle, true, {1, 3}, false, "Norfolk comes back")
}

// A parent arriving after a child matches symmetrically even when their
// anchors are 1 parent cell (3 child cells) apart across a cell boundary.
@(test)
layers__symbol__placement__cross_tile_index__tests__parent_arriving_after_child_matches_within_one_parent_cell :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	// One grid cell at z=6 is 8192/256 = 32 tile units; at z=7, 16 z=6 units.
	// Parent anchor 1000.0 -> z=6 cell 31 (range [992, 1024)).
	// Child anchor 2096.0 -> z=7 cell 65 (z=6 cell 32, 1 parent cell away,
	// while 2096 vs 2000 is 3 child cells apart).
	child, child_state := bucket({{2096.0, 2000.0, "Detroit"}}, 1)
	defer symbol_bucket_destroy(&child)
	defer symbol_placement_state_destroy(&child_state)
	expect_ids(t, fixture_add(&fixture, 7, 16, 16, &child, &child_state), {1})

	parent, parent_state := bucket({{1000.0, 1000.0, "Detroit"}}, 2)
	defer symbol_bucket_destroy(&parent)
	defer symbol_placement_state_destroy(&parent_state)
	expect_ids(t, fixture_add(&fixture, 6, 8, 8, &parent, &parent_state), {1})
}

@(test)
layers__symbol__placement__cross_tile_index__tests__overscaled_tile_skips_symbols_behind_the_camera :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for globe in ([?]bool{false, true}) {
		state := mln_engine.transform_state_default()
		defer mln_engine.transform_state_destroy(&state)
		mln_engine.transform_state_set_size(&state, {width = 512, height = 512})
		limits := mln_engine.camera_limits_default()
		limits.max_pitch = f64(85.0)
		if err := mln_engine.transform_state_set_limits(&state, limits); err != nil {
			testing.fail_now(t, err.message)
		}
		if globe {
			mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
		}
		tile_id := mln_engine.overscaled_tile_id_with_zxy(17, 0, 14, 8192, 8192)
		n := f64(math.PI) * (f64(1.0) - f64(2.0) * f64(8192.5) / f64(16384.0))
		center := unwrapped_lat_lng(
			math.to_degrees(support.atan(support.sinh(n))),
			f64(8192.5) / f64(16384.0) * f64(360.0) - f64(180.0),
		)
		mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 17.5)
		mln_engine.transform_state_set_pitch(&state, math.to_radians(f64(85)))

		view := &state.view
		projector := mln_engine.tile_projector_make(view, mln_engine.overscaled_tile_id_to_unwrapped(tile_id))
		behind := mln_engine.tile_projector_project_as_drawn(&projector, &{4096.0, 7500.0}, 0.0)
		testing.expectf(t, behind.signed_distance_from_camera < 0.0, "globe=%v: %v", globe, behind)
		testing.expectf(t, abs(behind.point.x) < 2.0 && abs(behind.point.y) < 2.0, "globe=%v: %v", globe, behind)

		fixture := fixture_make()
		defer fixture_destroy(&fixture)
		set_camera(&fixture, mln_engine.view_clone(view))
		symbols, placed := bucket({{4096.0, 4096.0, "center"}, {4096.0, 7500.0, "behind"}}, 1)
		defer symbol_bucket_destroy(&symbols)
		defer symbol_placement_state_destroy(&placed)
		fixture_add_tile(&fixture, tile_id, &symbols, &placed)

		expect_ids(t, ids_of(&placed), {1, 0}, fmt.tprintf("globe=%v", globe))
	}
}

// 0 stands for none, so the ids go from the last `u32` to 1.
@(test)
port__layers__symbol__placement__cross_tile_index__ids_wrap_around_past_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make()
	defer fixture_destroy(&fixture)
	fixture.ids.last = max(u32) - 1
	symbols, state := bucket({{1000.0, 1000.0, "a"}, {2000.0, 2000.0, "b"}, {3000.0, 3000.0, "c"}}, 1)
	defer symbol_bucket_destroy(&symbols)
	defer symbol_placement_state_destroy(&state)
	expect_ids(t, fixture_add(&fixture, 6, 8, 8, &symbols, &state), {max(u32), 1, 2})
}

// The ids are of the symbols of a layer, and follow its tiles where the camera
// crosses the antimeridian.
@(test)
port__layers__symbol__placement__cross_tile_index__layers_shift_and_are_forgotten :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := cross_tile_symbol_index_default()
	defer cross_tile_symbol_index_destroy(&index)
	camera := camera_at(0.0, 0.0, 0.0, false)
	defer mln_engine.view_destroy(&camera)

	// The ids that a new bucket of one symbol gets in the layer `id`, in the
	// world copy `wrap`.
	add :: proc(
		index: ^Cross_Tile_Symbol_Index,
		camera: ^mln_engine.View,
		id: string,
		wrap: i16,
		bucket_instance_id: u32,
	) -> []u32 {
		layer := mln_style.sorted_map_get_or_insert_with(
			&index.layers,
			id,
			proc() -> Layer_Index {return layer_index_default()},
		)
		symbols, state := bucket({{1000.0, 1000.0, "Detroit"}}, bucket_instance_id)
		defer symbol_bucket_destroy(&symbols)
		defer symbol_placement_state_destroy(&state)
		tile := mln_engine.overscaled_tile_id_with_zxy(6, wrap, 6, 8, 8)
		projection: mln_engine.Projection_Data
		layer_index_add_bucket(layer, tile, &symbols, &state, &index.ids, viewport_of(camera, tile, &projection))
		return ids_of(&state)
	}

	expect_ids(t, add(&index, &camera, "a", 0, 1), {1}, "a")
	expect_ids(t, add(&index, &camera, "b", 0, 2), {2}, "b")
	cross_tile_symbol_index_handle_wrap_jump(&index, 1)
	expect_ids(t, add(&index, &camera, "a", 1, 3), {1}, "a, shifted")
	expect_ids(t, add(&index, &camera, "b", 1, 4), {2}, "b, shifted")
	expect_ids(t, add(&index, &camera, "b", 0, 5), {3}, "b, where its tile was")

	only := "a"
	cross_tile_symbol_index_retain_layers(&index, proc(id: string, only: ^string) -> bool {
			return id == only^
		}, &only)
	expect_ids(t, add(&index, &camera, "a", 1, 6), {1}, "a, kept")
	expect_ids(t, add(&index, &camera, "b", 1, 7), {4}, "b, forgotten")

	cross_tile_symbol_index_reset(&index)
	expect_ids(t, add(&index, &camera, "a", 1, 8), {5}, "a, after a reset")
}

// Buckets under their keys. An `mln_engine.Laid_Buckets`.
Keyed_Buckets :: struct {
	using laid_buckets: mln_engine.Laid_Buckets,
	keys:               [2]mln_engine.Bucket_Key,
	buckets:            [2]^mln_engine.Erased_Bucket, // Owned.
}

keyed_buckets_find :: proc(self: ^mln_engine.Laid_Buckets, key: ^mln_engine.Bucket_Key) -> ^mln_engine.Erased_Bucket {
	buckets := container_of(self, Keyed_Buckets, "laid_buckets")
	for other, i in buckets.keys {
		if other == key^ {
			return buckets.buckets[i]
		}
	}
	return nil
}

@(rodata)
keyed_buckets_vtable := mln_engine.Laid_Buckets_VTable {
	id = proc(
		self: ^mln_engine.Laid_Buckets,
		key: ^mln_engine.Bucket_Key,
	) -> (
		id: mln_engine.Simple_Identity,
		ok: bool,
	) {
		found := keyed_buckets_find(self, key)
		if found == nil {
			return
		}
		return mln_engine.erased_bucket_id(found), true
	},
	bucket = keyed_buckets_find,
}

@(test)
layers__symbol__placement__tests__clear_offscreen_drops_inactive_states_and_index_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	ACTIVE :: 0
	OFFSCREEN :: 1
	buckets := Keyed_Buckets {
		laid_buckets = {&keyed_buckets_vtable},
	}
	defer for erased in buckets.buckets {
		mln_engine.erased_bucket_destroy(erased)
	}
	tiles: [2]Bucket_Placement_Data
	ids: [2]mln_engine.Simple_Identity
	defer for &tile in tiles {
		bucket_placement_data_destroy(&tile)
	}
	for label, i in ([2]string{"Active", "Offscreen"}) {
		canonical := mln_style.canonical_tile_id_make(2, 1 + u32(i), 1)
		bucket_, state := bucket({{1000.0, 1000.0, label}}, 0)
		symbol_placement_state_destroy(&state)
		buckets.keys[i] = {
			tile = mln_engine.data_tile_id_make(1, canonical),
		}
		buckets.buckets[i] = mln_engine.erase(bucket_, &symbol_bucket_type)
		ids[i] = mln_engine.erased_bucket_id(buckets.buckets[i])
		overscaled := mln_engine.overscaled_tile_id_make(2, 0, canonical)
		tiles[i] = {
			bucket = buckets.keys[i],
			tile = {id = mln_engine.overscaled_tile_id_to_unwrapped(overscaled), overscaled_id = overscaled},
			source_id = support.shared_string_create("src"),
		}
	}

	style := mln_style.layer_style_create(
		&mln_style.symbol_style_layer_type,
		strings.clone("test"),
		strings.clone("src"),
	)
	defer support.arc_release(style)
	view := mln_engine.view_default()
	defer mln_engine.view_destroy(&view)
	cx := mln_engine.Placement_Prepare_Cx {
		view    = &view,
		mode    = .Continuous,
		buckets = &buckets.laid_buckets,
	}
	placement := symbol_placement_default(context.allocator)
	defer symbol_placement_destroy(&placement)
	prepare :: proc(
		placement: ^Symbol_Placement,
		style: ^mln_style.Layer_Style(mln_style.Symbol),
		cx: ^mln_engine.Placement_Prepare_Cx,
		tiles: []Bucket_Placement_Data,
	) -> mln_engine.Prepared {
		symbol_placement_begin_frame(placement)
		layer := symbol_placement_next_layer(placement, 0, style)
		for &tile in tiles {
			append(&layer.placement_data, bucket_placement_data_clone(&tile))
		}
		return symbol_placement_prepare(placement, {{}}, cx)
	}
	expect_tiles :: proc(t: ^testing.T, placement: ^Symbol_Placement, count: int, loc := #caller_location) {
		testing.expect_value(t, len(placement.bucket_states), count, loc = loc)
		layer, indexed := mln_style.sorted_map_get(&placement.index.layers, "test")
		testing.expect(t, indexed, loc = loc)
		testing.expect_value(t, len(layer.tiles), count, loc = loc)
	}

	// Both tiles are drawn, and then one leaves the view while it stays cached.
	prepare(&placement, style, &cx, tiles[:])
	instance := symbol_placement_bucket_state(&placement, ids[ACTIVE], 0).bucket_instance_id
	prepare(&placement, style, &cx, tiles[:1])
	expect_tiles(t, &placement, 2)

	symbol_placement_clear_offscreen(&placement)
	expect_tiles(t, &placement, 1)
	testing.expect(t, symbol_placement_bucket_state(&placement, ids[OFFSCREEN], 0) == nil)
	testing.expect_value(t, symbol_placement_bucket_state(&placement, ids[ACTIVE], 0).bucket_instance_id, instance)

	// A tile that returns is indexed again, and the drawn one keeps its state.
	testing.expect(t, prepare(&placement, style, &cx, tiles[:]).added)
	expect_tiles(t, &placement, 2)
	testing.expect_value(t, symbol_placement_bucket_state(&placement, ids[ACTIVE], 0).bucket_instance_id, instance)
}
