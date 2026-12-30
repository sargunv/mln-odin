#+test
#+private file
package mln_engine

// The tile store keeps a tile's data, work and contents apart. Data events name
// their load and never the layout's generation; replies apply only to the
// generation that asked; contents keep the data they were built from while
// newer data lays out; and a tile that leaves and comes back, or a source
// replaced, never takes what was meant for the one before.

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// A response with the bytes of a vector tile with a "water" layer. The caller
// owns it, as the responses of the helpers below.
@(require_results)
water :: proc() -> Response {
	response := response_ok(mln_wire.shared_bytes_create(testdata("test/fixtures/map/issue12432/0-0-0.mvt")))
	response.etag = strings.clone("a")
	return response
}

// `water()` with other bytes: an unknown field the tile's reader skips.
@(require_results)
water_changed :: proc() -> Response {
	unchanged := water()
	defer response_destroy(&unchanged)
	bytes_ := slice.clone_to_dynamic(response_data(&unchanged).bytes[:])
	// Field 15, a varint of 1.
	append(&bytes_, 0x78, 0x01)
	response := response_ok(mln_wire.shared_bytes_create(bytes_))
	response.etag = strings.clone("a")
	return response
}

// `response`, expired: a tile that has it requests it again when required.
// Takes ownership of `response`.
@(require_results)
expired :: proc(response: Response) -> Response {
	response := response
	response.caching.expires = Timestamp(0)
	return response
}

// A `not_modified` answer whose data has expired again.
@(require_results)
not_modified :: proc() -> Response {
	return expired(response_not_modified())
}

// An error response.
@(require_results)
offline :: proc(reason := Reason.Connection) -> Response {
	return response_error(resource_error_make(reason, "offline"))
}

// A strong reference; release it with `erased_evaluated_layer_release`.
@(require_results)
water_layer :: proc(id: string, color: string) -> ^Erased_Evaluated_Layer {
	return tile_test_layer(
		strings.concatenate(
			{`{"id": "`, id, `", "type": "fill", "source-layer": "water", "paint": {"fill-color": "`, color, `"}}`},
			context.temp_allocator,
		),
	)
}

// Features with ids `ids`, at the middle of the tile. Free it with
// `tile_tile_data_destroy`.
@(require_results)
features :: proc(ids: []u64) -> Tile_Tile_Data {
	features_ := make([dynamic]Geo_Json_Feature)
	for id in ids {
		append(
			&features_,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(2048), i16(2048))),
				properties = mln_style.shared_property_map_create({}),
				id = id,
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features_)
}

Test :: struct {
	pool: Task_Group, // Owned.
}

// Free it with `test_destroy`.
@(require_results)
test_make :: proc() -> Test {
	pool_ := pool()
	defer pool_destroy(&pool_)
	return {pool = task_group_make(&pool_)}
}

// Tile 0/0/0 of a vector tileset whose tiles `file_source` answers,
// whose jobs run on `workers`. Takes ownership of `workers`. Free it with
// `one_tile_destroy`.
@(require_results)
test_tileset_tile :: proc(self: ^Test, file_source: ^Stub_File_Source, workers: ^Tile_Workers) -> One_Tile {
	file_source_ := support.arc_clone(file_source)
	store := tile_store(&self.pool, workers)
	source := vector_source(tiles_tileset())
	defer mln_style.source_destroy(&source)
	id := data_tile_id_from_zxy(0, 0, 0)
	return one_tile_with_origin(store, &source, &file_source_.file_source, {id}, .Static)
}

// Tile 0/0/0 of a source of its own, whose jobs run on `workers`. Takes
// ownership of `workers`. Free it with `one_tile_destroy`.
@(require_results)
test_tile :: proc(self: ^Test, workers: ^Tile_Workers) -> One_Tile {
	store := tile_store(&self.pool, workers)
	return one_tile_make(store, .Geometry, data_tile_id_from_zxy(0, 0, 0), .Static)
}

// Waits for the pool's tasks, then destroys the group.
test_destroy :: proc(self: ^Test) {
	task_group_wait(&self.pool)
	task_group_destroy(&self.pool)
}

// A tileset of one URL, `tiles`.
@(require_results)
tiles_tileset :: proc() -> mln_style.Tileset {
	tileset := mln_style.tileset_default()
	append(&tileset.tiles, strings.clone("tiles"))
	return tileset
}

// A vector source of `tileset`, which it lists. Takes ownership of `tileset`.
// Free it with `mln_style.source_destroy`.
@(require_results)
vector_source :: proc(tileset: mln_style.Tileset) -> mln_style.Source {
	options := mln_style.Tileset_Source_Options {
		url = nil,
		tileset = {allocator = context.allocator},
		tile_size = mln_style.TILE_SIZE_I,
		promote_id = nil,
		allocator = context.allocator,
	}
	description := support.arc_erased_create(support.erased_make(tileset, mln_style.tileset_destroy))
	return mln_style.source_make(
		"source",
		mln_style.Source_Data(mln_style.Vector_Source_Type){options = options, description = description},
	)
}

// Whether `tile`'s tileset load waits for a network-only request, or (with
// `false`) for no request at all.
requesting_network :: proc(tile: ^One_Tile, pending: bool) -> bool {
	tileset := tileset_tile(one_tile_tile(tile))
	return test_tileset_tile_is_requesting(tileset) == pending
}

// Begins a load of `tile`, as a GeoJSON source's `setData` does, and
// returns it.
begin_load :: proc(tile: ^One_Tile) -> u64 {
	tile_mut, source := one_tile_begin(tile)
	defer source_tiles_end_update(source, &tile_mut)
	info, tile_ := tile_update_parts(&tile_mut)
	load := source_info_next(info)
	tile_.load.current = load
	return load
}

// A reply to load `load` of tile `id` of source `key` that gives the tile
// `data`. Takes ownership of `data`.
@(require_results)
data_reply :: proc(key: Source_Key, id: Data_Tile_ID, load: u64, data: Tile_Tile_Data) -> Tile_Event {
	return Tile_Event_Load {
		tile = Job_Tile_Key{source = key, id = id},
		load = load,
		reply = support.erased_make(
			Maybe(Tile_Payload)(Tile_Payload_Geometry{data}),
			proc(reply: ^Maybe(Tile_Payload)) {
				if payload, ok := &reply.?; ok {
					tile_payload_destroy(payload)
				}
			},
		),
	}
}

// The style of a layout job; a run of another job fails the test and gives nil.
// Borrowed: valid while `run` holds it.
job_style :: proc(t: ^testing.T, run: ^Job_Run, loc := #caller_location) -> ^Source_Style {
	job, ok := tile_test_layout_job(t, run, loc)
	return job.style if ok else nil
}

// Takes the oldest held request, which there must be. The caller owns the
// responder.
@(require_results)
take_oldest :: proc(file_source: ^Stub_File_Source) -> Responder {
	resource, responder, held := stub_file_source_take_first(file_source, proc(_: ^Resource) -> bool {return true})
	assert(held, "a held request")
	resource_destroy(&resource)
	return responder
}

// Answers the oldest request that `file_source` holds with `response`. Takes
// ownership of `response`.
respond_to_oldest :: proc(file_source: ^Stub_File_Source, response: Response) {
	responder := take_oldest(file_source)
	defer responder_destroy(&responder)
	responder_send(&responder, response)
}

// How many requests `file_source` holds.
held_len :: proc(file_source: ^Stub_File_Source) -> int {
	held := stub_file_source_held(file_source)
	defer stub_file_source_resources_destroy(&held)
	return len(held)
}

// Checks the operations that the tile reported.
expect_actions :: proc(
	t: ^testing.T,
	tile: ^One_Tile,
	expected: []Tile_Operation,
	message := "",
	loc := #caller_location,
) {
	actions := one_tile_actions(tile)
	defer delete(actions, context.allocator)
	testing.expectf(t, slice.equal(actions, expected), "%s: %v != %v", message, actions, expected, loc = loc)
}

// The features that a geometry tile's `data` has, borrowed; other data fails the
// test and gives nil.
features_of :: proc(t: ^testing.T, data: ^Tile_Tile_Data, loc := #caller_location) -> []Geo_Json_Feature {
	if !testing.expect(t, data != nil, "features", loc = loc) {
		return nil
	}
	shared, are_features := data.(^Shared_Geo_Json_Features)
	if !testing.expect(t, are_features, "features", loc = loc) {
		return nil
	}
	return shared.geo_json_features[:]
}

// Checks that the first of `data`'s features has the id `id`.
expect_first_id :: proc(t: ^testing.T, data: ^Tile_Tile_Data, id: u64, loc := #caller_location) {
	features_ := features_of(t, data, loc)
	if !testing.expect(t, len(features_) > 0, "a feature", loc = loc) {
		return
	}
	expected := mln_style.Identifier(id)
	testing.expectf(
		t,
		mln_style.identifier_equal(&features_[0].id, &expected),
		"%v != %v",
		features_[0].id,
		expected,
		loc = loc,
	)
}

// The layout that the tile shows, or nil. Borrowed: valid until the tile shows
// others.
geometry_of :: proc(tile: ^Tile) -> ^Geometry_Contents {
	contents := tile_contents(tile)
	return contents_geometry(contents) if contents != nil else nil
}

// The key of the data that the tile has; a tile without data fails the test.
data_key :: proc(t: ^testing.T, tile: ^One_Tile, loc := #caller_location) -> Data_Key {
	loaded, ok := &one_tile_layout(tile).data.?
	return loaded.key if testing.expect(t, ok, "data", loc = loc) else {}
}

// A style edit while a tile's data loads changes the layout's generation,
// not the load: the data still applies, and lays out with the newest style.
@(test)
tests__tile_store_test__a_style_edit_while_the_data_loads_lays_the_data_out_in_the_new_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tileset_tile(&test, file_source, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	testing.expect_value(t, held_len(file_source), 1)

	edited := tile_test_style(water_layer("water", "blue"))
	defer support.arc_release(edited)
	one_tile_set_style(&tile, edited)
	respond_to_oldest(file_source, water())
	one_tile_update(&tile)
	testing.expectf(t, manual_submitted(&manual) == 1, "the data applied: %v != 1", manual_submitted(&manual))
	run := manual_take(&manual)
	testing.expect(t, job_style(t, &run) == edited, "with the newest style")
	manual_reply(&manual, inline_workers_run(run))
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))
}

// A reload that the server answers `not_modified` keeps the data the tile
// has: the tile neither changes nor lays out again.
@(test)
tests__tile_store_test__a_not_modified_reload_keeps_the_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tileset_tile(&test, file_source, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	respond_to_oldest(file_source, expired(water()))
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)))
	key := data_key(t, &tile)
	// A strong reference to the shown layout's feature index, or nil after a
	// failed check.
	shown_layout :: proc(t: ^testing.T, tile: ^One_Tile, loc := #caller_location) -> ^Query_Feature_Index {
		contents := geometry_of(one_tile_tile(tile))
		if !testing.expect(t, contents != nil, "contents", loc = loc) {
			return nil
		}
		return support.arc_clone(contents.result.feature_index)
	}
	shown := shown_layout(t, &tile)
	defer support.arc_release(shown)

	// Required again, the tile revalidates its expired data.
	one_tile_set_necessity(&tile, id, .Optional)
	one_tile_set_necessity(&tile, id, .Required)
	testing.expect_value(t, held_len(file_source), 1)
	testing.expect(t, requesting_network(&tile, true))
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)), "a reload keeps the tile complete")
	respond_to_oldest(file_source, not_modified())
	one_tile_update(&tile)
	testing.expect(t, requesting_network(&tile, true), "the request stays open for the next revalidation")
	key_after := data_key(t, &tile)
	testing.expectf(t, key_after == key, "the same data: %v != %v", key_after, key)
	testing.expectf(t, manual_submitted(&manual) == 1, "nothing to lay out again: %v != 1", manual_submitted(&manual))
	shown_after := shown_layout(t, &tile)
	defer support.arc_release(shown_after)
	testing.expect(t, shown_after == shown, "the same contents")
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)))

	// A revalidation that fails, retried and answered `not_modified`: the
	// answer is all the retry brings, and the tile completes.
	one_tile_set_necessity(&tile, id, .Optional)
	one_tile_set_necessity(&tile, id, .Required)
	respond_to_oldest(file_source, offline())
	one_tile_update(&tile)
	tile_store_retry_failed(&tile.store)
	testing.expect(t, !tile_is_complete(one_tile_tile(&tile)), "the tile waits for the retry")
	respond_to_oldest(file_source, not_modified())
	one_tile_update(&tile)
	testing.expectf(t, manual_submitted(&manual) == 1, "nothing to lay out again: %v != 1", manual_submitted(&manual))
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)))
}

// A tile whose data failed to lay out requests it again when required
// again, though the data has no expiry.
@(test)
tests__tile_store_test__failed_data_is_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tileset_tile(&test, file_source, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	not_a_tile := "not a tile"
	response := response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)not_a_tile)))
	respond_to_oldest(file_source, response)
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	actions := one_tile_actions(&tile)
	defer delete(actions, context.allocator)
	testing.expect(t, slice.contains(actions, Tile_Operation.Error))

	one_tile_set_necessity(&tile, id, .Optional)
	one_tile_set_necessity(&tile, id, .Required)
	testing.expect_value(t, held_len(file_source), 1)
}

// A tile let go of while its job runs, and made again before the job
// replies: the new tile's generation is another, so the old reply is
// dropped and the new tile shows only its own layout.
@(test)
tests__tile_store_test__a_revived_tile_drops_the_reply_meant_for_the_one_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tile(&test, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	one_tile_set_data(&tile, features({1}))
	one_tile_update(&tile)
	old := manual_take(&manual)

	one_tile_drop_tile(&tile)
	testing.expect(t, sync.atomic_load_explicit(&old.superseded.superseded, .Relaxed), "a worker may skip it")
	one_tile_add(&tile, id)
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	one_tile_set_data(&tile, features({2}))
	one_tile_update(&tile)
	new_ := manual_take(&manual)
	old_id, old_is_tile := old.id.(Job_Id_Tile)
	new_id, new_is_tile := new_.id.(Job_Id_Tile)
	if !testing.expect(t, old_is_tile && new_is_tile, "expected tile jobs") {
		job_run_destroy(&old)
		job_run_destroy(&new_)
		return
	}
	testing.expect_value(t, old_id.tile, new_id.tile)
	testing.expect(t, old_id.generation != new_id.generation)

	manual_reply(&manual, inline_workers_run(old))
	one_tile_update(&tile)
	testing.expect(t, !one_tile_shows_layout(&tile), "the old tile's layout isn't the new one's")
	manual_reply(&manual, inline_workers_run(new_))
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile))
	contents := geometry_of(one_tile_tile(&tile))
	if !testing.expect(t, contents != nil, "a layout") {
		return
	}
	expect_first_id(t, query_feature_index_data(contents.result.feature_index), 2)
}

// A tile that waits for its images leaves the cover, its style changes,
// and it comes back: it lays out its newest generation from the start,
// and the wait of the one before is gone with its leases.
@(test)
tests__tile_store_test__a_tile_revived_after_an_edit_lays_out_its_newest_generation :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tile(&test, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	tile_test_set_layers(&tile, icons(`"late"`, 1.0))
	one_tile_set_data(&tile, points())
	one_tile_update(&tile)
	manual_run(&manual)
	// No sprite yet: the tile waits for its image.
	one_tile_update(&tile)
	_, waiting := &one_tile_layout(&tile).work.(Waiting)
	testing.expect(t, waiting)

	edited := tile_test_style(icons(`"late"`, 2.0))
	defer support.arc_release(edited)
	one_tile_set_style(&tile, edited)
	_, queued := &one_tile_layout(&tile).work.(Layout_Work_Queued)
	testing.expect(t, queued, "the wait is gone")
	image_store_add_image(&tile.store.ctx.images, image("late"))
	image_store_set_loaded(&tile.store.ctx.images, true)
	one_tile_update(&tile)
	run := manual_take(&manual)
	testing.expect(t, job_style(t, &run) == edited)
	job, ok := tile_test_layout_job(t, &run)
	if !ok {
		job_run_destroy(&run)
		return
	}
	testing.expect(t, len(job.resolved.icons) == 0, "a first try, not the old wait's resume")
	manual_reply(&manual, inline_workers_run(run))
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))
}

// While new data lays out, the tile shows its old contents, and queries
// and feature state read the data those were built from. A layout that
// installs gets the source's feature state before it draws.
@(test)
tests__tile_store_test__queries_and_feature_state_read_the_shown_contents :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tile(&test, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	one_tile_set_data(&tile, features({1}))
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile))

	one_tile_set_data(&tile, features({2}))
	one_tile_update(&tile)
	testing.expectf(t, manual_submitted(&manual) == 2, "the new data lays out: %v != 2", manual_submitted(&manual))
	key := tile.key
	// Checks that a query of the source finds one feature, whose id is `id`.
	expect_query :: proc(
		t: ^testing.T,
		tile: ^One_Tile,
		key: Source_Key,
		id: u64,
		message := "",
		loc := #caller_location,
	) {
		source := &tile.store.sources[key]
		if !testing.expect(t, source != nil, "the source", loc = loc) {
			return
		}
		source_layers := make([dynamic]string)
		append(&source_layers, strings.clone(""))
		options := source_query_options_make(source_layers, nil)
		defer source_query_options_destroy(&options)
		world: mln_style.World_Mapping
		found, err := source_tiles_query_source_features(source, &options, nil, &world)
		defer {
			support.destroy_list(&found, tile_feature_destroy)
		}
		testing.expectf(t, err == nil, "%v", err, loc = loc)
		if !testing.expectf(t, len(found) == 1, "%s: %v features != 1", message, len(found), loc = loc) {
			return
		}
		expected := mln_style.Identifier(id)
		testing.expectf(
			t,
			mln_style.identifier_equal(&found[0].id, &expected),
			"%s: %v != %v",
			message,
			found[0].id,
			expected,
			loc = loc,
		)
	}
	expect_query(t, &tile, key, 1, "the shown contents' data")

	// A feature state edit reaches the shown contents, over their data.
	state := feature_state_make()
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, strings.clone("hover"), mln_style.Feature_Value(true))
	source, has_source := &tile.store.sources[key]
	if !testing.expect(t, has_source, "the source") {
		return
	}
	source_feature_state_update_state(&source.info.feature_state, nil, "1", &state)
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	source_tiles_coalesce_feature_state(source, &changed)
	version := source.info.feature_state.version
	shown_version :: proc(t: ^testing.T, tile: ^One_Tile, loc := #caller_location) -> u64 {
		shown, ok := &one_tile_tile(tile).shown.?
		return shown.feature_state_version if testing.expect(t, ok, "contents", loc = loc) else 0
	}
	// Not rendered, so the coalesce left it.
	testing.expect_value(t, shown_version(t, &tile), 0)
	{
		tile_mut, source_ := one_tile_begin(&tile)
		info, tile_ := tile_update_parts(&tile_mut)
		updated := changed_buckets_default()
		defer changed_buckets_destroy(&updated)
		shown, ok := &tile_.shown.?
		testing.expect(t, ok, "contents")
		targets := [?]^Feature_State_Target{&shown.feature_state_target}
		source_feature_state_coalesce_changes(&info.feature_state, targets[:], &updated)
		source_tiles_end_update(source_, &tile_mut)
	}
	testing.expect_value(t, shown_version(t, &tile), version)

	manual_run(&manual)
	one_tile_update(&tile)
	expect_query(t, &tile, key, 2)
	installed := shown_version(t, &tile)
	testing.expectf(
		t,
		installed == version,
		"the new layout got the state as it installed: %v != %v",
		installed,
		version,
	)
}

// Data that a GeoJSON source or a custom source sends a tile that went
// since applies to no tile made in its place: the new tile's load is
// another.
@(test)
tests__tile_store_test__source_data_for_an_evicted_tile_reaches_no_tile_in_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	tile := test_tile(&test, inline_workers_create())
	defer one_tile_destroy(&tile)
	id := tile.id
	key := tile.key
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	// A load under way, as a GeoJSON source's `setData` starts.
	old_load := begin_load(&tile)
	one_tile_drop_tile(&tile)
	one_tile_add(&tile, id)
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	new_load := begin_load(&tile)

	inbox := inbox_sender_clone(&tile.store.ctx.inbox)
	defer inbox_sender_destroy(&inbox)
	inbox_sender_send(&inbox, data_reply(key, id, old_load, features({1})))
	one_tile_update(&tile)
	testing.expect(t, one_tile_layout(&tile).data == nil, "the old tile's data goes nowhere")
	inbox_sender_send(&inbox, data_reply(key, id, new_load, features({2})))
	inbox_sender_send(&inbox, data_reply(key, id, old_load, features({3})))
	// One update starts the layout, whose reply the next takes in.
	one_tile_update(&tile)
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile))
	loaded, ok := &one_tile_layout(&tile).data.?
	if !testing.expect(t, ok, "data") {
		return
	}
	expect_first_id(t, &loaded.data, 2)
}

// A source removed while its tiles load and lay out, and one of the same
// id added in its place, as when a style is replaced mid-load: what
// arrives for the old source's tiles reaches none of the new one's.
@(test)
tests__tile_store_test__a_replaced_source_takes_nothing_meant_for_the_old_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tileset_tile(&test, file_source, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id := tile.id
	layer_ := water_layer("water", "red")
	defer erased_evaluated_layer_release(layer_)
	tile_test_set_layers(&tile, erased_evaluated_layer_retain(layer_))
	one_tile_set_necessity(&tile, id, .Required)
	respond_to_oldest(file_source, expired(water()))
	one_tile_update(&tile)
	old_job := manual_take(&manual)
	// A reload under way.
	one_tile_set_necessity(&tile, id, .Optional)
	one_tile_set_necessity(&tile, id, .Required)
	reload := take_oldest(file_source)
	defer responder_destroy(&reload)

	// The new style's source of the same id.
	params := one_tile_tile_params(&tile)
	old_key := tile.key
	tile_store_remove_source(&tile.store, old_key)
	testing.expect(t, sync.atomic_load_explicit(&old_job.superseded.superseded, .Relaxed))
	testing.expect(t, responder_is_cancelled(&reload), "the old tile's request goes with it")
	new_source := vector_source(tiles_tileset())
	defer mln_style.source_destroy(&new_source)
	new_key := tile_store_add_source(&tile.store, strings.clone("source"), origin_of(&new_source))
	testing.expect(t, new_key != old_key, "keys aren't reused")
	source, has_source := &tile.store.sources[new_key]
	ctx := &tile.store.ctx
	if !testing.expect(t, has_source, "the source") {
		job_run_destroy(&old_job)
		return
	}
	settings := map_settings(.Static, &support.arc_clone(file_source).file_source)
	defer source_map_settings_destroy(&settings)
	source_tiles_update_origin(source, &new_source, ctx, &settings, false)
	testing.expect(t, source_tiles_add_tile(source, id, params, ctx), "a tile")
	tile.key = new_key
	tile_test_set_layers(&tile, erased_evaluated_layer_retain(layer_))

	// The old job's reply, and an old response sent before the cancel.
	manual_reply(&manual, inline_workers_run(old_job))
	old_response := Tile_Event_Load {
		tile = Job_Tile_Key{source = old_key, id = id},
		load = 1,
		reply = support.erased_make(water(), response_destroy),
	}
	inbox_sender_send(&tile.store.ctx.inbox, old_response)
	one_tile_update(&tile)
	testing.expect(t, &tile.store.sources[old_key] == nil)
	testing.expect(
		t,
		tile_contents(one_tile_tile(&tile)) == nil &&
		one_tile_layout(&tile).data == nil &&
		requesting_network(&tile, false),
	)
	testing.expectf(
		t,
		manual_submitted(&manual) == 1,
		"nothing for the new tile yet: %v != 1",
		manual_submitted(&manual),
	)

	one_tile_set_necessity(&tile, id, .Required)
	respond_to_oldest(file_source, water())
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))
}

// A raster-dem tile whose DEM arrives backfills its border from each loaded
// neighbour, and theirs from it, whichever arrives first; a tile of the
// first and last row has no neighbours above and below it.
@(test)
tests__tile_store_test__dems_fill_their_neighbours_borders_as_they_arrive :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	store := tile_store(&test.pool, inline_workers_create())
	left, right := data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)
	tiles := one_tile_make(store, .Raster_Dem, right, .Static)
	defer one_tile_destroy(&tiles)
	one_tile_add(&tiles, left)
	// Each update starts the decode, whose reply the next takes in.
	one_tile_set_image(&tiles, right, png_(16, 16))
	one_tile_update(&tiles)
	one_tile_update(&tiles)
	testing.expect(t, tile_is_renderable(one_tile_tile_at(&tiles, right)))

	one_tile_set_image(&tiles, left, png_(16, 16))
	one_tile_update(&tiles)
	one_tile_update(&tiles)
	assert_borders_match(t, &tiles, left, right)

	// The world's one tile at zoom 0 is in the first and the last row.
	root_store := tile_store(&test.pool, inline_workers_create())
	root := data_tile_id_from_zxy(0, 0, 0)
	root_tile := one_tile_make(root_store, .Raster_Dem, root, .Static)
	defer one_tile_destroy(&root_tile)
	one_tile_set_image(&root_tile, root, png_(16, 16))
	one_tile_update(&root_tile)
	one_tile_update(&root_tile)
	testing.expect(t, tile_is_renderable(one_tile_tile(&root_tile)))
}

// The DEMs of tiles `left` and `right`, neighbours in a row; not ok after a
// failed check that both have one. Borrowed: valid until a tile shows others.
dems :: proc(
	t: ^testing.T,
	tiles: ^One_Tile,
	left, right: Data_Tile_ID,
	loc := #caller_location,
) -> (
	found: [2]^DEM_Data,
	ok: bool,
) {
	for id, i in ([2]Data_Tile_ID{left, right}) {
		contents := tile_contents(one_tile_tile_at(tiles, id))
		if !testing.expect(t, contents != nil, "a DEM", loc = loc) {
			return
		}
		dem, is_dem := &contents.(Dem_Contents)
		if !testing.expect(t, is_dem, "a DEM", loc = loc) {
			return
		}
		found[i] = &dem.dem
	}
	return found, true
}

// Asserts that each of the DEMs of `left` and `right` has the other's edge
// as its border.
assert_borders_match :: proc(t: ^testing.T, tiles: ^One_Tile, left, right: Data_Tile_ID, loc := #caller_location) {
	found, ok := dems(t, tiles, left, right, loc)
	if !ok {
		return
	}
	left_dem, right_dem := found[0], found[1]
	expect_heights :: proc(t: ^testing.T, a, b: f32, y: i32, border: string, loc := #caller_location) {
		testing.expectf(t, a == b, "row %d of the %s border: %v != %v", y, border, a, b, loc = loc)
	}
	for y in i32(0) ..< 16 {
		expect_heights(t, dem_data_get(left_dem, 16, y), dem_data_get(right_dem, 0, y), y, "left tile's inner", loc)
		expect_heights(t, dem_data_get(left_dem, 17, y), dem_data_get(right_dem, 1, y), y, "left tile's outer", loc)
		expect_heights(t, dem_data_get(right_dem, -1, y), dem_data_get(left_dem, 15, y), y, "right tile's inner", loc)
		expect_heights(t, dem_data_get(right_dem, -2, y), dem_data_get(left_dem, 14, y), y, "right tile's outer", loc)
	}
}

// A DEM that reloads with other heights refills its border from its
// neighbours, and theirs from it, as at its first load.
@(test)
tests__tile_store_test__a_reloaded_dem_refills_both_borders :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	store := tile_store(&test.pool, inline_workers_create())
	left, right := data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)
	tiles := one_tile_make(store, .Raster_Dem, right, .Static)
	defer one_tile_destroy(&tiles)
	one_tile_add(&tiles, left)
	for id in ([2]Data_Tile_ID{left, right}) {
		one_tile_set_image(&tiles, id, dem_png(1))
		one_tile_update(&tiles)
		one_tile_update(&tiles)
	}
	assert_borders_match(t, &tiles, left, right)
	edge :: proc(t: ^testing.T, tiles: ^One_Tile, left, right: Data_Tile_ID) -> (heights: [16]f32) {
		found, ok := dems(t, tiles, left, right)
		if !ok {
			return
		}
		for y in 0 ..< 16 {
			heights[y] = dem_data_get(found[1], 0, i32(y))
		}
		return
	}
	before := edge(t, &tiles, left, right)

	one_tile_set_image(&tiles, right, dem_png(2))
	one_tile_update(&tiles)
	one_tile_update(&tiles)
	testing.expect(t, edge(t, &tiles, left, right) != before, "the reload has other heights")
	assert_borders_match(t, &tiles, left, right)
}

// At zoom 1 a tile's neighbour across the antimeridian is the row's other
// canonical tile: the borders there fill from it.
@(test)
tests__tile_store_test__dem_borders_across_the_antimeridian_at_zoom_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	store := tile_store(&test.pool, inline_workers_create())
	west := data_tile_id_from_zxy(1, 1, 0)
	east := data_tile_id_from_zxy(1, 0, 0)
	tiles := one_tile_make(store, .Raster_Dem, east, .Static)
	defer one_tile_destroy(&tiles)
	one_tile_add(&tiles, west)
	seeds := [?]u32{1, 2}
	for id, i in ([2]Data_Tile_ID{west, east}) {
		one_tile_set_image(&tiles, id, dem_png(seeds[i]))
		one_tile_update(&tiles)
		one_tile_update(&tiles)
	}
	assert_borders_match(t, &tiles, west, east)
}

// Data that arrives in the inbox starts its tile's job in the update that
// takes it in, without waiting for another.
@(test)
tests__tile_store_test__data_from_the_inbox_starts_a_job_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tile(&test, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	id, key := tile.id, tile.key
	tile_test_set_layers(&tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	load := begin_load(&tile)
	Moved :: struct {
		inbox: Inbox_Sender, // Owned.
		key:   Source_Key,
		id:    Data_Tile_ID,
		load:  u64,
	}
	moved := Moved {
		inbox = inbox_sender_clone(&tile.store.ctx.inbox),
		key   = key,
		id    = id,
		load  = load,
	}
	// From another thread, as a GeoJSON source's tiles cut on a pool answer.
	sending := thread.create_and_start_with_poly_data(&moved, proc(moved: ^Moved) {
			inbox_sender_send(&moved.inbox, data_reply(moved.key, moved.id, moved.load, features({1})))
			inbox_sender_destroy(&moved.inbox)
		}, init_context = context)
	thread.join(sending)
	thread.destroy(sending)
	one_tile_update(&tile)
	testing.expect_value(t, manual_submitted(&manual), 1)
	run := manual_take(&manual)
	defer job_run_destroy(&run)
	job, ok := tile_test_layout_job(t, &run)
	if !ok {
		return
	}
	_, full := &job.data.(Data_Input_Full)
	testing.expect(t, full)
}

// A relayout that needs less than the layout before it keeps leases on only
// what it uses: the bins of the images it no longer draws go back to the
// atlas.
@(test)
tests__tile_store_test__a_relayout_keeps_only_the_bins_it_uses :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	manual := manual_default()
	defer manual_destroy(&manual)
	tile := test_tile(&test, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tile)
	for id in ([?]string{"a", "b"}) {
		image_store_add_image(&tile.store.ctx.images, image(id))
	}
	image_store_set_loaded(&tile.store.ctx.images, true)
	icon :: proc(id: string) -> ^Erased_Evaluated_Layer {
		return tile_test_layer(
			strings.concatenate(
				{`{"id": "`, id, `", "type": "symbol", "layout": {"icon-image": "`, id, `"}}`},
				context.temp_allocator,
			),
		)
	}
	tile_test_set_layers(&tile, icon("a"), icon("b"))
	one_tile_set_data(&tile, points())
	for _ in 0 ..< 2 {
		one_tile_update(&tile)
		manual_run(&manual)
	}
	one_tile_update(&tile)
	// Checks the icons that the shown layout's answer resolved, and how many
	// bins it leases.
	expect_icons :: proc(t: ^testing.T, tile: ^One_Tile, expected: []string, leased: int, loc := #caller_location) {
		contents := geometry_of(one_tile_tile(tile))
		if !testing.expect(t, contents != nil, "a layout", loc = loc) {
			return
		}
		ids := make([dynamic]string, context.temp_allocator)
		for id in contents.answer.resolved.icons {
			append(&ids, id)
		}
		slice.sort(ids[:])
		testing.expectf(t, slice.equal(ids[:], expected), "%q != %q", ids[:], expected, loc = loc)
		atlases := contents.answer.atlases
		if !testing.expect(t, atlases != nil, "atlases", loc = loc) {
			return
		}
		testing.expect_value(t, len(atlases.images.texture_handles), leased, loc)
	}
	expect_icons(t, &tile, {"a", "b"}, 2)

	// The relayout carries both, and needs one.
	tile_test_set_layers(&tile, icon("a"))
	one_tile_update(&tile)
	manual_run(&manual)
	one_tile_update(&tile)
	testing.expectf(t, manual_submitted(&manual) == 3, "the relayout took one job: %v != 3", manual_submitted(&manual))
	expect_icons(t, &tile, {"a"}, 1)
}

// A required tile's network request stays open, and the tile takes each
// answer the file source gives it: after errors, of which a streak fails
// the tile once, its retry's data; when the data expires, a revalidation's
// `not_modified`, which keeps the data, or new data, which lays out again.
@(test)
tests__tile_store_test__a_tile_takes_every_answer_to_its_open_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	tile := test_tileset_tile(&test, file_source, inline_workers_create())
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	responder := take_oldest(file_source)
	defer responder_destroy(&responder)
	responder_send(&responder, offline())
	responder_send(&responder, offline())
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Requested_From_Network, .Error}, "one error for the streak")
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)), "a failed tile has done what it can for now")

	// The retry's answer.
	responder_send(&responder, water())
	one_tile_update(&tile)
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Load_From_Network, .Start_Parse, .End_Parse})
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))

	// Revalidations: unchanged, failed, then new data.
	responder_send(&responder, not_modified())
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Load_From_Network})
	responder_send(&responder, offline())
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Error})
	testing.expect(t, one_tile_shows_layout(&tile), "a failed revalidation keeps the data")
	responder_send(&responder, water_changed())
	one_tile_update(&tile)
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Load_From_Network, .Start_Parse, .End_Parse})
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))

	testing.expect(t, !responder_is_cancelled(&responder), "the request stays open")
	held := held_len(file_source)
	testing.expectf(t, held == 0, "no new request: %v != 0", held)
	one_tile_set_necessity(&tile, id, .Optional)
	testing.expect(t, responder_is_cancelled(&responder), "an optional tile drops it")
}

// A tile that becomes optional while its failed request waits for the file
// source's retry cancels it, and requests anew when required again.
@(test)
tests__tile_store_test__an_optional_tile_stops_retrying :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	tile := test_tileset_tile(&test, file_source, inline_workers_create())
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	responder := take_oldest(file_source)
	defer responder_destroy(&responder)
	responder_send(&responder, offline())
	one_tile_update(&tile)

	one_tile_set_necessity(&tile, id, .Optional)
	testing.expect(t, responder_is_cancelled(&responder))
	one_tile_set_necessity(&tile, id, .Required)
	held := held_len(file_source)
	testing.expectf(t, held == 1, "a new request: %v != 1", held)
}

// A required tile whose load failed requests again when retried and parses
// once its retry delivers data: `.Requested_From_Network` on retry, then
// `.Load_From_Network`, `.Start_Parse`, and `.End_Parse` once its layout shows.
@(test)
tests__tile_store_test__a_retried_load_starts_parsing_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	tile := test_tileset_tile(&test, file_source, inline_workers_create())
	defer one_tile_destroy(&tile)
	id := tile.id
	tile_test_set_layers(&tile, water_layer("water", "red"))
	one_tile_set_necessity(&tile, id, .Required)
	respond_to_oldest(file_source, offline())
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Requested_From_Network, .Error})
	testing.expect(t, tile_is_complete(one_tile_tile(&tile)))

	tile_store_retry_failed(&tile.store)
	expect_actions(t, &tile, {.Requested_From_Network})
	testing.expect(t, !tile_is_complete(one_tile_tile(&tile)))
	respond_to_oldest(file_source, water())
	one_tile_update(&tile)
	one_tile_update(&tile)
	expect_actions(t, &tile, {.Load_From_Network, .Start_Parse, .End_Parse})
	testing.expect(t, one_tile_shows_layout(&tile) && tile_is_complete(one_tile_tile(&tile)))
}

// A tile laid out without the glyphs of a range that failed lays out again
// with them once another tile's wait loads the range, without a retry.
@(test)
tests__tile_store_test__a_tile_lays_out_again_once_a_failed_glyph_range_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := test_make()
	defer test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	store := tile_store(&test.pool, inline_workers_create())
	first := data_tile_id_from_zxy(1, 0, 0)
	second := data_tile_id_from_zxy(1, 1, 0)
	tiles := one_tile_make(store, .Geometry, first, .Continuous)
	defer one_tile_destroy(&tiles)
	one_tile_add(&tiles, second)
	glyph_source := support.arc_clone(file_source)
	tile_store_set_file_source(&tiles.store, &glyph_source.file_source)
	glyph_store_set_url(&tiles.store.ctx.glyphs, "test://{fontstack}/{range}.pbf")
	labels := tile_test_style(tile_test_layer(`{"id": "labels", "type": "symbol", "layout": {"text-field": "a"}}`))
	defer support.arc_release(labels)
	has_glyph :: proc(t: ^testing.T, tiles: ^One_Tile, id: Data_Tile_ID, loc := #caller_location) -> bool {
		contents := geometry_of(one_tile_tile_at(tiles, id))
		if !testing.expect(t, contents != nil, "a layout", loc = loc) {
			return false
		}
		for &positions in mln_style.sorted_map_values(&contents.answer.resolved.glyphs.glyphs) {
			it := mln_style.sorted_map_iter(&positions)
			for glyph, position in mln_style.sorted_map_iter_next(&it) {
				if testkit.maybe(glyph_id_char(glyph)) == 'a' && position^ != nil {
					return true
				}
			}
		}
		return false
	}

	one_tile_set_style(&tiles, labels)
	one_tile_set_data(&tiles, points())
	one_tile_update(&tiles)
	one_tile_update(&tiles)
	held := held_len(file_source)
	testing.expectf(t, held == 1, "the glyph range's request: %v != 1", held)
	respond_to_oldest(file_source, offline(.Other))
	one_tile_settle(&tiles, {first})
	testing.expect(t, !has_glyph(t, &tiles, first), "laid out without the glyph")

	{
		tile, source := one_tile_begin_at(&tiles, second)
		tile_update_set_style(&tile, labels, 1.0, mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE)
		tile_update_take_data(&tile, points())
		source_tiles_end_update(source, &tile)
	}
	one_tile_update(&tiles)
	one_tile_update(&tiles)
	held = held_len(file_source)
	testing.expectf(t, held == 1, "the range's request again: %v != 1", held)
	glyphs := response_ok(mln_wire.shared_bytes_create(testdata("test/fixtures/resources/glyphs.pbf")))
	respond_to_oldest(file_source, glyphs)
	one_tile_settle(&tiles, {first, second})
	testing.expect(t, has_glyph(t, &tiles, second))
	testing.expect(t, has_glyph(t, &tiles, first), "laid out again with the glyph")
}
