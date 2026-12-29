#+test
#+private file
package mln_engine

// The map's update slot: the updates it publishes for its renderer, their
// readers, and command groups.

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import mln_wire "mln:wire"

// Free the map with `map_destroy`.
map_ :: proc(run_loop: ^Queue(struct {})) -> Map {
	options := MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	return test_map(&stub_file_source_on_queue(run_loop, .Asynchronous).file_source, options)
}

// A reader of `map_`'s updates, which counts the times that it woke in
// `wakes` (atomic), which outlives the reader. Free it with
// `update_reader_destroy`.
count_wakes :: proc(map_: ^Map, wakes: ^u64) -> Update_Reader {
	reader := map_update_reader(map_)
	update_reader_set_waker(&reader, support.arc_closure_create(wakes, proc(env: rawptr) {
			sync.atomic_add_explicit((^^u64)(env)^, 1, .Seq_Cst)
		}))
	return reader
}

discard_events :: proc(map_: ^Map) {
	events := map_drain_events(map_)
	support.destroy_all(events[:], map_event_destroy)
	delete(events, context.allocator)
}

// Fails the test `t` with the error, if there is one.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, message := "", loc := #caller_location) {
	if err != nil {
		text := err.message
		if message != "" {
			text = strings.concatenate({message, ": ", text}, context.temp_allocator)
		}
		testing.fail_now(t, text, loc)
	}
}

// Free the update with `update_destroy`.
latest :: proc(t: ^testing.T, reader: ^Update_Reader, loc := #caller_location) -> Update {
	update, ok := update_reader_latest(reader)
	if !ok {
		testing.fail_now(t, "an update", loc)
	}
	return update
}

// Which frames of an update to look at: `parameters.image_frames` or
// `parameters.image_source_frames`.
Carried_Frames :: enum {
	Image_Frames,
	Image_Source_Frames,
}

carries_no_frames :: proc(
	t: ^testing.T,
	reader: ^Update_Reader,
	kind: Carried_Frames,
	loc := #caller_location,
) -> bool {
	update := latest(t, reader, loc)
	defer update_destroy(&update)
	return len(frames_of(&update, kind)) == 0
}

carries_frame :: proc(
	t: ^testing.T,
	reader: ^Update_Reader,
	kind: Carried_Frames,
	id: string,
	loc := #caller_location,
) -> bool {
	update := latest(t, reader, loc)
	defer update_destroy(&update)
	return id in frames_of(&update, kind)
}

// Borrowed: valid while `update` lives.
frames_of :: proc(update: ^Update, kind: Carried_Frames) -> Image_Frames {
	switch kind {
	case .Image_Frames:
		return update.parameters.image_frames.image_frames
	case .Image_Source_Frames:
		return update.parameters.image_source_frames.image_frames
	}
	return nil
}

set_prefetch_zoom_delta :: proc(map_: ^Map, prefetch_zoom_delta: u8) {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	tile := snapshot.tile
	tile.prefetch_zoom_delta = prefetch_zoom_delta
	map_set_tile_settings(map_, &tile)
}

@(test)
map__tests__map_updates__a_command_group_holds_its_updates_until_the_outermost_group_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := map_update_generation(&map_)
	wakes := u64(0) // atomic
	woken := count_wakes(&map_, &wakes)
	defer update_reader_destroy(&woken)

	map_begin_command_group(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	map_begin_command_group(&map_)
	testing.expect_value(t, map_command_group_depth(&map_), 2)
	map_jump_to(&map_, &Camera_Options{zoom = 3.0})
	unwrap(t, map_end_command_group(&map_), "the inner group ends")
	set_prefetch_zoom_delta(&map_, 1)
	testing.expect_value(t, map_update_generation(&map_), before)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 0)

	unwrap(t, map_end_command_group(&map_), "the outer group ends")
	testing.expect_value(t, map_command_group_depth(&map_), 0)
	testing.expect_value(t, map_update_generation(&map_), before + 1)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
	update := latest(t, &reader)
	defer update_destroy(&update)
	testing.expect_value(t, update.generation, before + 1)
	testkit.expect_abs_diff_eq(t, view_zoom(&update.parameters.view), 3.0, epsilon = 1e-9)
	testing.expect_value(t, update.parameters.prefetch_zoom_delta, 1)

	error := map_end_command_group(&map_)
	if error == nil {
		testing.fail_now(t, "no group is open")
	}
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State)
	testing.expect_value(t, map_update_generation(&map_), before + 1)
}

@(test)
map__tests__map_updates__a_hold_keeps_updates_back_apart_from_the_groups :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)
	before := map_update_generation(&map_)
	wakes := u64(0) // atomic
	woken := count_wakes(&map_, &wakes)
	defer update_reader_destroy(&woken)

	map_hold_updates(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	testing.expect_value(t, map_command_group_depth(&map_), 0)
	error := map_end_command_group(&map_)
	if error == nil {
		testing.fail_now(t, "the hold is no group")
	}
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State)
	map_begin_command_group(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 3.0})
	unwrap(t, map_end_command_group(&map_), "the group ends")
	testing.expect_value(t, map_update_generation(&map_), before)
	testing.expect_value(t, map_pending_update_generation(&map_), before + 1)

	// A group open at the release keeps the update until it ends.
	map_begin_command_group(&map_)
	map_release_updates(&map_)
	testing.expect_value(t, map_update_generation(&map_), before)
	unwrap(t, map_end_command_group(&map_), "the group ends")
	testing.expect_value(t, map_update_generation(&map_), before + 1)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)

	map_hold_updates(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 4.0})
	map_release_updates(&map_)
	testing.expect_value(t, map_update_generation(&map_), before + 2)
}

@(test)
map__tests__map_updates__a_group_without_changes_publishes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)
	before := map_update_generation(&map_)
	map_begin_command_group(&map_)
	unwrap(t, map_end_command_group(&map_), "the group ends")
	testing.expect_value(t, map_update_generation(&map_), before)
}

@(test)
map__tests__map_updates__updates_carry_the_terrain_options_of_the_map_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	terrain := Terrain_Options {
		skirt_length       = .None,
		drape_memory_limit = 1 << 20,
	}
	options := MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	options.terrain = terrain
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	map_ := test_map(&file_source.file_source, options)
	defer map_destroy(&map_)
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	update := latest(t, &reader)
	defer update_destroy(&update)
	testing.expect_value(t, update.parameters.terrain, terrain)
}

// Free it with `mln_style.sorted_map_destroy`, or give it to a map.
hover :: proc(value: bool) -> Feature_State {
	state := feature_state_make()
	mln_style.sorted_map_insert(&state, strings.clone("hover"), value)
	return state
}

// The `hover` state of `points`' feature `1` that the latest update carries.
// Free it with `mln_style.feature_value_destroy`.
carried_hover :: proc(
	t: ^testing.T,
	reader: ^Update_Reader,
	loc := #caller_location,
) -> (
	value: mln_style.Feature_Value,
	ok: bool,
) {
	update := latest(t, reader, loc)
	defer update_destroy(&update)
	states := mln_style.sorted_map_get(&update.parameters.feature_states.feature_states_by_source, "points") or_return
	state := source_feature_states_get(states, "", "1")
	defer mln_style.sorted_map_destroy(&state)
	hover := mln_style.sorted_map_get(&state, "hover") or_return
	return mln_style.feature_value_clone(hover), true
}

expect_carried_hover :: proc(t: ^testing.T, reader: ^Update_Reader, expected: bool, loc := #caller_location) {
	expected := mln_style.Feature_Value(expected)
	value, ok := carried_hover(t, reader, loc)
	defer mln_style.feature_value_destroy(&value)
	testing.expect(t, ok && mln_style.feature_value_equal(&value, &expected), loc = loc)
}

// Takes ownership of `state`.
set_state :: proc(
	t: ^testing.T,
	map_: ^Map,
	selector: ^Feature_State_Selector,
	state: Feature_State,
	loc := #caller_location,
) -> (
	changed: bool,
) {
	err: mln_style.Error
	changed, err = map_set_feature_state(map_, selector, state)
	unwrap(t, err, loc = loc)
	return changed
}

remove_state :: proc(
	t: ^testing.T,
	map_: ^Map,
	selector: ^Feature_State_Selector,
	loc := #caller_location,
) -> (
	changed: bool,
) {
	err: mln_style.Error
	changed, err = map_remove_feature_state(map_, selector)
	unwrap(t, err, loc = loc)
	return changed
}

// Free it with `feature_state_selector_destroy`.
sel :: proc(source, id: string) -> Feature_State_Selector {
	return feature_state_selector_feature(source, strings.clone(id))
}

@(test)
map__tests__map_updates__feature_state_changes_publish_updates_that_carry_the_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	sel_empty_layer :: proc(source, id: string) -> Feature_State_Selector {
		return {
			source_id = strings.clone(source),
			source_layer_id = strings.clone(""),
			feature_id = mln_style.Identifier(strings.clone(id)),
			state_key = nil,
		}
	}
	sel_key :: proc(source, id, key: string) -> Feature_State_Selector {
		return {
			source_id = strings.clone(source),
			source_layer_id = nil,
			feature_id = mln_style.Identifier(strings.clone(id)),
			state_key = strings.clone(key),
		}
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{})
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := map_update_generation(&map_)

	points_1 := sel("points", "1")
	defer feature_state_selector_destroy(&points_1)
	points_2 := sel("points", "2")
	defer feature_state_selector_destroy(&points_2)
	points_1_empty_layer := sel_empty_layer("points", "1")
	defer feature_state_selector_destroy(&points_1_empty_layer)
	points_1_count := sel_key("points", "1", "count")
	defer feature_state_selector_destroy(&points_1_count)
	points_1_hover := sel_key("points", "1", "hover")
	defer feature_state_selector_destroy(&points_1_hover)

	testing.expect(t, set_state(t, &map_, &points_1, hover(true)))
	testing.expect_value(t, map_update_generation(&map_), before + 1)
	expect_carried_hover(t, &reader, true)
	{
		state, err := map_feature_state(&map_, &points_1_empty_layer)
		defer mln_style.sorted_map_destroy(&state)
		unwrap(t, err)
		expected := hover(true)
		defer mln_style.sorted_map_destroy(&expected)
		testing.expect(t, mln_style.sorted_map_equal(&state, &expected, mln_style.feature_value_equal))
	}

	// What changes nothing publishes nothing.
	testing.expect(t, !set_state(t, &map_, &points_1, hover(true)))
	testing.expect(t, !set_state(t, &map_, &points_1, feature_state_make()))
	testing.expect(t, !remove_state(t, &map_, &points_2))
	testing.expect(t, !remove_state(t, &map_, &points_1_count))
	testing.expect(t, !map_remove_source_feature_state(&map_, "other"))
	testing.expect_value(t, map_update_generation(&map_), before + 1)

	// A command group holds the update, and the state with it.
	map_begin_command_group(&map_)
	testing.expect(t, set_state(t, &map_, &points_1, hover(false)))
	expect_carried_hover(t, &reader, true)
	unwrap(t, map_end_command_group(&map_), "the group ends")
	expect_carried_hover(t, &reader, false)

	testing.expect(t, remove_state(t, &map_, &points_1_hover))
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expect(t, mln_style.sorted_map_is_empty(&update.parameters.feature_states.feature_states_by_source))
	}

	set_state(t, &map_, &points_1, hover(true))
	testing.expect(t, map_remove_source_feature_state(&map_, "points"))
	value, carried := carried_hover(t, &reader)
	defer mln_style.feature_value_destroy(&value)
	testing.expect(t, !carried)
}

@(test)
map__tests__map_updates__a_style_load_clears_the_feature_state_that_it_publishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	state_is_empty :: proc(
		t: ^testing.T,
		map_: ^Map,
		selector: ^Feature_State_Selector,
		loc := #caller_location,
	) -> bool {
		state, err := map_feature_state(map_, selector)
		defer mln_style.sorted_map_destroy(&state)
		unwrap(t, err, loc = loc)
		return mln_style.sorted_map_is_empty(&state)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{})
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	points_1 := sel("points", "1")
	defer feature_state_selector_destroy(&points_1)
	other_1 := sel("other", "1")
	defer feature_state_selector_destroy(&other_1)
	set_state(t, &map_, &points_1, hover(true))
	set_state(t, &map_, &other_1, hover(true))

	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`,
	)
	map_process_events(&map_)
	testing.expect(t, state_is_empty(t, &map_, &points_1))
	testing.expect(t, state_is_empty(t, &map_, &other_1))
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expect(t, mln_style.sorted_map_is_empty(&update.parameters.feature_states.feature_states_by_source))
		testing.expect_value(t, mln_style.source_list_len(update.parameters.style.style.sources), 1)
	}

	// State set once the style has loaded stays.
	set_state(t, &map_, &points_1, hover(true))
	expect_carried_hover(t, &reader, true)
}

// A URL style parses in a later batch than the one that loads it, and its
// load comes a batch later again: an update in between, as a renderer's
// invalidation asks for, carries the new style's source.
@(test)
map__tests__map_updates__a_url_style_never_publishes_its_sources_with_the_old_feature_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What the waker shares with the test. It outlives the waker.
	Watched :: struct {
		peek_mutex:    sync.Mutex,
		// The waker's own reader, which goes before `reader`: destroying a
		// reader drops its waker under the slot's lock, which a reader's drop
		// takes.
		peek:          Maybe(Update_Reader), // guarded by peek_mutex. Owned.
		carried_mutex: sync.Mutex,
		// For each update that carries the style's source, whether it carried
		// any feature state.
		carried:       [dynamic]bool, // guarded by carried_mutex. Owned.
	}
	invalidate :: proc(map_: ^Map) {
		events := map_renderer_events(map_)
		defer event_queue_destroy(&events)
		event_queue_push(&events, Renderer_Event_Invalidate{})
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Style, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			style := `{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`
			return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)style)))
		},
	})
	options := MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	map_ := test_map(&file_source.file_source, options)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{})
	points_1 := sel("points", "1")
	defer feature_state_selector_destroy(&points_1)
	set_state(t, &map_, &points_1, hover(true))

	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	watched := Watched {
		peek    = update_reader_clone(&reader),
		carried = make([dynamic]bool),
	}
	defer delete(watched.carried)
	update_reader_set_waker(&reader, support.arc_closure_create(&watched, proc(env: rawptr) {
			watched := (^^Watched)(env)^
			sync.guard(&watched.peek_mutex)
			peek, watching := &watched.peek.?
			if !watching {
				return
			}
			update, ok := update_reader_latest(peek)
			defer update_destroy(&update)
			if ok && !mln_style.source_list_is_empty(update.parameters.style.style.sources) {
				sync.guard(&watched.carried_mutex)
				append(
					&watched.carried,
					!mln_style.sorted_map_is_empty(&update.parameters.feature_states.feature_states_by_source),
				)
			}
		}))

	map_load_style_url(&map_, "http://style")
	map_process_events(&map_)
	state: struct{}
	queue_run_once(&run_loop, &state)
	invalidate(&map_)
	map_process_events(&map_)
	style_loader_wait_jobs(&map_.loader)
	invalidate(&map_)
	map_process_events(&map_)
	{
		sync.guard(&watched.peek_mutex)
		if peek, watching := &watched.peek.?; watching {
			update_reader_destroy(peek)
		}
		watched.peek = nil
	}
	testing.expect(t, map_.loader.document_loaded)
	sync.guard(&watched.carried_mutex)
	testing.expect(t, len(watched.carried) != 0, "no update carried the style's source")
	testing.expectf(
		t,
		!slice.contains(watched.carried[:], true),
		"an update carried the old state: %v",
		watched.carried,
	)
}

@(test)
map__tests__map_updates__the_update_reader_sees_the_map_go :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	generation := update_reader_generation(&reader)
	wakes := u64(0) // atomic
	woken := count_wakes(&map_, &wakes)
	defer update_reader_destroy(&woken)
	{
		update, ok := update_reader_latest(&reader)
		defer update_destroy(&update)
		testing.expect(t, ok)
	}
	testing.expect(t, !update_reader_is_closed(&reader))

	map_destroy(&map_)
	testing.expect(t, update_reader_is_closed(&reader))
	{
		update, ok := update_reader_latest(&reader)
		defer update_destroy(&update)
		testing.expect(t, !ok)
	}
	testing.expect_value(t, update_reader_generation(&reader), generation)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
}

@(test)
map__tests__map_updates__an_update_reaches_a_reader_on_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What the reader's thread takes from the test.
	Reading :: struct {
		receiver: support.Receiver(struct {}), // Owned.
		reader:   Update_Reader, // Owned.
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	reader := map_update_reader(&map_)
	sender, receiver := support.channel_make(struct {})
	update_reader_set_waker(&reader, support.arc_closure_create(sender, proc(env: rawptr) {
				_ = support.sender_send((^support.Sender(struct {}))(env)^)
			}, support.sender_destroy))
	thread, err := spawn(
		"reader",
		support.task_make(Reading{receiver, reader}, proc(self: ^Reading, zoom: ^Maybe(f64)) {
				_, woke := support.receiver_recv(self.receiver)
				assert(woke, "a wake")
				update, ok := update_reader_latest(&self.reader)
				defer update_destroy(&update)
				if ok {
					zoom^ = view_zoom(&update.parameters.view)
				}
			}, proc(self: ^Reading) {
				support.receiver_destroy(&self.receiver)
				update_reader_destroy(&self.reader)
			}),
	)
	if err != platform.NO_ERROR {
		testing.fail_now(t, "the reader thread starts")
	}
	map_jump_to(&map_, &Camera_Options{zoom = 4.0})
	zoom, ok := join_handle_join(thread).?
	testing.expect(t, ok, "an update")
	testkit.expect_abs_diff_eq(t, zoom, 4.0, epsilon = 1e-9)
}

@(test)
map__tests__map_updates__each_reader_wakes_until_it_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	first_wakes, second_wakes: u64 // atomic
	first := count_wakes(&map_, &first_wakes)
	defer update_reader_destroy(&first)
	second := count_wakes(&map_, &second_wakes)
	defer update_reader_destroy(&second)
	set_prefetch_zoom_delta(&map_, 1)
	testing.expect_value(t, sync.atomic_load_explicit(&first_wakes, .Seq_Cst), 1)
	testing.expect_value(t, sync.atomic_load_explicit(&second_wakes, .Seq_Cst), 1)

	update_reader_destroy(&first)
	// A clone starts without a waker.
	clone := update_reader_clone(&second)
	defer update_reader_destroy(&clone)
	set_prefetch_zoom_delta(&map_, 2)
	testing.expect_value(t, sync.atomic_load_explicit(&first_wakes, .Seq_Cst), 1)
	testing.expect_value(t, sync.atomic_load_explicit(&second_wakes, .Seq_Cst), 2)
}

// Whether `update`'s only source updates synchronously.
publishes_synchronous :: proc(t: ^testing.T, update: ^Update, loc := #caller_location) -> bool {
	it := mln_style.source_list_iter(update.parameters.style.style.sources)
	source, ok := mln_style.source_list_iter_next(&it)
	if !ok {
		testing.fail_now(t, "a source", loc)
	}
	data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	return data != nil && data.options.synchronous_update
}

set_override_synchronous_update :: proc(t: ^testing.T, map_: ^Map, value: bool, loc := #caller_location) {
	edit := map_edit_style(map_)
	err := mln_style.style_apply(edit.style, mln_style.geo_json_source_type_set_synchronous("points", value))
	unwrap(t, err, "a GeoJSON source", loc)
}

@(test)
map__tests__map_updates__the_synchronous_update_override_publishes_an_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{})
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"points":{"type":"geojson","synchronousUpdate":true,
            "data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`,
	)
	map_process_events(&map_)
	before := map_update_generation(&map_)
	published := latest(t, &reader)
	defer update_destroy(&published)
	testing.expect(t, publishes_synchronous(t, &published))

	set_override_synchronous_update(t, &map_, false)
	testing.expect_value(t, map_update_generation(&map_), before + 1)
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expect(t, !publishes_synchronous(t, &update))
	}
	// The update the renderer already has keeps its mode.
	testing.expect(t, publishes_synchronous(t, &published))

	// Setting the mode the source has publishes nothing.
	set_override_synchronous_update(t, &map_, false)
	testing.expect_value(t, map_update_generation(&map_), before + 1)
}

TERRAIN_STYLE :: `{"version":8,"sources":{
    "dem":{"type":"raster-dem","tiles":["https://example.com/{z}/{x}/{y}.png"]}},"layers":[]}`

// `source` is in temp memory.
published_terrain :: proc(
	t: ^testing.T,
	reader: ^Update_Reader,
	loc := #caller_location,
) -> (
	source: string,
	exaggeration: f32,
	ok: bool,
) {
	update := latest(t, reader, loc)
	defer update_destroy(&update)
	terrain := update.parameters.style.style.terrain
	if terrain == nil {
		return "", 0, false
	}
	return strings.clone(terrain.source, context.temp_allocator), terrain.exaggeration, true
}

@(test)
map__tests__map_updates__a_terrain_only_edit_publishes_a_style_with_the_terrain :: proc(t: ^testing.T) {
	testkit.begin(t)
	set_terrain :: proc(t: ^testing.T, map_: ^Map, json_: string, loc := #caller_location) {
		edit := map_edit_style(map_)
		unwrap(t, mln_style.style_set_root_property_json(edit.style, "terrain", json_), loc = loc)
	}
	expect_terrain :: proc(t: ^testing.T, reader: ^Update_Reader, exaggeration: f32, loc := #caller_location) {
		source, published, ok := published_terrain(t, reader, loc)
		testing.expect(t, ok, loc = loc)
		testing.expect_value(t, source, "dem", loc)
		testing.expect_value(t, published, exaggeration, loc)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, TERRAIN_STYLE)
	map_process_events(&map_)
	discard_events(&map_)
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := map_update_generation(&map_)

	set_terrain(t, &map_, `{"source":"dem"}`)
	testing.expect_value(t, map_update_generation(&map_), before + 1)
	expect_terrain(t, &reader, 1.0)

	set_terrain(t, &map_, `{"source":"dem","exaggeration":2}`)
	testing.expect_value(t, map_update_generation(&map_), before + 2)
	expect_terrain(t, &reader, 2.0)

	// What sets the terrain the style has publishes nothing.
	set_terrain(t, &map_, `{"source":"dem","exaggeration":2}`)
	testing.expect_value(t, map_update_generation(&map_), before + 2)

	set_terrain(t, &map_, "null")
	testing.expect_value(t, map_update_generation(&map_), before + 3)
	_, _, terrain := published_terrain(t, &reader)
	testing.expect(t, !terrain)
}

@(test)
map__tests__map_updates__tiles_are_subdivided_only_while_the_view_shows_the_sphere :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		projection: string,
		zoom:       f64,
		expected:   mln_style.Subdivision_Granularity_Setting,
	}
	STEP :: `["step", ["zoom"], "vertical-perspective", 6, "mercator"]`
	BLEND :: `["interpolate", ["linear"], ["zoom"], 5, "vertical-perspective", 6, "mercator"]`
	globe := mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE
	none := mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE
	cases := [?]Case {
		{`"mercator"`, 2.0, none},
		{`"globe"`, 2.0, globe},
		{`"globe"`, 11.5, globe},
		{`"globe"`, 12.0, none},
		{`"globe"`, 16.0, none},
		{STEP, 5.0, globe},
		{STEP, 7.0, none},
		{BLEND, 5.5, globe},
		{BLEND, 6.0, none},
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	for case_ in cases {
		map_ := map_(&run_loop)
		defer map_destroy(&map_)
		style := strings.concatenate(
			{`{"version":8,"projection":{"type":`, case_.projection, `},"sources":{},"layers":[]}`},
		)
		defer delete(style)
		map_load_style_json(&map_, style)
		map_jump_to(&map_, &Camera_Options{zoom = case_.zoom})
		reader := map_update_reader(&map_)
		defer update_reader_destroy(&reader)
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expectf(
			t,
			update.parameters.subdivision_granularity == case_.expected,
			"%s at zoom %v",
			case_.projection,
			case_.zoom,
		)
	}
}

// An image named `id` of `source`, with pixel ratio 1 and no stretches or
// content. Takes ownership of `source`.
style_image_of :: proc(
	t: ^testing.T,
	id: string,
	source: mln_style.Style_Image_Source,
	loc := #caller_location,
) -> mln_style.Style_Image {
	image, err := mln_style.style_image_make(strings.clone(id), source, 1.0, false, {}, {}, nil, nil, nil)
	unwrap(t, err, loc = loc)
	return image
}

// `len_` bytes of `value`, which the caller owns.
pixels_frame :: proc(size: mln_style.Size, value: u8, len_: int) -> Image_Frame {
	data := make([dynamic]u8, len_)
	slice.fill(data[:], value)
	return mln_style.Bitmap_Image(mln_style.Premultiplied){size = size, data = data}
}

// Transparent pixels, which the caller owns.
empty_frame :: proc(size: mln_style.Size) -> Image_Frame {
	return mln_style.bitmap_image_make(mln_style.Premultiplied, size)
}

@(test)
map__tests__map_updates__frames_published_together_appear_together_or_not_at_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	map_process_events(&map_)
	size := mln_style.Size{2, 1}
	for id in ([2]string{"one", "two"}) {
		unwrap(t, map_set_style_image(&map_, style_image_of(t, id, size)))
	}
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := latest(t, &reader)
	defer update_destroy(&before)

	testing.expect(
		t,
		map_update_style_images(&map_, {{"one", pixels_frame(size, 1, 8)}, {"missing", pixels_frame(size, 1, 8)}}) !=
		nil,
	)
	testing.expect(
		t,
		map_update_style_images(&map_, {{"one", pixels_frame(size, 1, 8)}, {"one", pixels_frame(size, 2, 8)}}) != nil,
	)
	wrong_size := empty_frame({1, 1})
	testing.expect(t, map_update_style_images(&map_, {{"one", pixels_frame(size, 1, 8)}, {"two", wrong_size}}) != nil)
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expect_value(t, update.generation, before.generation)
	}

	unwrap(t, map_update_style_images(&map_, {{"one", pixels_frame(size, 1, 8)}, {"two", pixels_frame(size, 2, 8)}}))
	after := latest(t, &reader)
	defer update_destroy(&after)
	testing.expect_value(t, len(after.parameters.image_frames.image_frames), 2)
	testing.expect(t, before.parameters.style == after.parameters.style)
}

@(test)
map__tests__map_updates__dynamic_images_publish_only_the_latest_frame_without_changing_the_style :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	style := `{"version":8,"sources":{},"layers":[]}`
	map_load_style_json(&map_, style)
	map_process_events(&map_)
	size := mln_style.Size{2, 1}
	unwrap(
		t,
		map_set_style_image(
			&map_,
			style_image_of(t, "badge", mln_style.bitmap_image_make(mln_style.Premultiplied, size)),
		),
	)
	testing.expect(t, map_update_style_image(&map_, "badge", pixels_frame(size, 1, 8)) != nil)
	unwrap(t, map_set_style_image(&map_, style_image_of(t, "badge", size)))
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := latest(t, &reader)
	defer update_destroy(&before)
	testing.expect(t, map_update_style_image(&map_, "missing", pixels_frame(size, 1, 8)) != nil)
	testing.expect(t, map_update_style_image(&map_, "badge", empty_frame({1, 2})) != nil)
	testing.expect(t, map_update_style_image(&map_, "badge", pixels_frame(size, 1, 4)) != nil)
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		testing.expect_value(t, update.generation, before.generation)
	}
	unwrap(t, map_update_style_image(&map_, "badge", pixels_frame(size, 2, 8)))
	first: support.Weak(Shared_Image_Frame)
	defer support.weak_release(&first)
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		frame, published := update.parameters.image_frames.image_frames["badge"]
		if !published {
			testing.fail_now(t, "no frame of the badge")
		}
		first = support.arc_downgrade(frame)
	}
	unwrap(t, map_update_style_image(&map_, "badge", pixels_frame(size, 3, 8)))
	{
		upgraded := support.weak_upgrade(first)
		defer support.arc_release(upgraded)
		testing.expect(t, upgraded == nil)
	}
	{
		newest := latest(t, &reader)
		defer update_destroy(&newest)
		testing.expect(t, before.parameters.style == newest.parameters.style)
		testing.expect(t, len(before.parameters.image_frames.image_frames) == 0)
		frame, published := newest.parameters.image_frames.image_frames["badge"]
		if !published {
			testing.fail_now(t, "no frame of the badge")
		}
		pixels, is_pixels := &frame.image_frame.(mln_style.Premultiplied_Image)
		if !is_pixels {
			testing.fail_now(t, "the frame has no pixels")
		}
		testing.expectf(t, slice.equal(pixels.data[:], []u8{3, 3, 3, 3, 3, 3, 3, 3}), "%v", pixels.data)
		unwrap(t, map_remove_style_image(&map_, "badge"))
		testing.expect(t, carries_no_frames(t, &reader, .Image_Frames))
		unwrap(t, map_set_style_image(&map_, style_image_of(t, "badge", size)))
		unwrap(t, map_update_style_image(&map_, "badge", pixels_frame(size, 4, 8)))
		map_load_style_json(&map_, style)
		map_process_events(&map_)
		testing.expect(t, carries_no_frames(t, &reader, .Image_Frames))
	}
}

Stub_Image :: struct {}

upgrades :: proc(weak: ^mln_gfx.Weak_Gpu_Image) -> bool {
	image := support.weak_upgrade(weak^)
	defer support.arc_release(image)
	return image != nil
}

@(test)
map__tests__map_updates__clear_gpu_image_frames_releases_gpu_frames_and_keeps_pixel_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	map_process_events(&map_)

	size := mln_style.Size{2, 2}
	for id in ([2]string{"gpu", "cpu"}) {
		img := style_image_of(t, id, size)
		unwrap(t, map_set_style_image(&map_, img))
	}

	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	gpu_source := mln_gfx.gpu_image_create(Stub_Image{})
	weak := support.arc_downgrade(gpu_source)
	defer support.weak_release(&weak)
	region := mln_gfx.Texture_Region {
		x    = 0,
		y    = 0,
		size = {2, 2},
	}
	unwrap(
		t,
		map_update_style_images(
			&map_,
			{{"gpu", Image_Frame_Texture{source = gpu_source, region = region}}, {"cpu", pixels_frame(size, 9, 16)}},
		),
	)
	testing.expect(t, upgrades(&weak))

	// Also verify a held update inside a command group releases GPU frames.
	map_begin_command_group(&map_)
	held_source := mln_gfx.gpu_image_create(Stub_Image{})
	held_weak := support.arc_downgrade(held_source)
	defer support.weak_release(&held_weak)
	unwrap(t, map_update_style_image(&map_, "gpu", Image_Frame_Texture{source = held_source, region = region}))
	testing.expect(t, upgrades(&held_weak))

	gen_before: u64
	{
		update := latest(t, &reader)
		defer update_destroy(&update)
		gen_before = update.generation
	}
	map_clear_gpu_image_frames(&map_)
	testing.expect(t, !upgrades(&weak), "latest update slot must drop GPU frames")
	testing.expect(t, !upgrades(&held_weak), "held update slot must drop GPU frames")
	after := latest(t, &reader)
	defer update_destroy(&after)
	testing.expectf(t, after.generation == gen_before, "clearing GPU frames must not bump generation")
	testing.expect(t, "gpu" not_in after.parameters.image_frames.image_frames)
	testing.expect(t, "cpu" in after.parameters.image_frames.image_frames)
	unwrap(t, map_end_command_group(&map_))
}

@(test)
map__tests__map_updates__dynamic_image_source_frames_update_without_reloading_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_image :: proc(id: string) -> Dynamic_Image_Target {
		return Dynamic_Image_Target_Style_Image(strings.clone(id))
	}
	image_source :: proc(id: string) -> Dynamic_Image_Target {
		return Dynamic_Image_Target_Image_Source(strings.clone(id))
	}
	lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> mln_style.Lat_Lng {
		lat_lng, err := mln_style.lat_lng_make(lat, lon)
		unwrap(t, err, loc = loc)
		return lat_lng
	}
	px :: proc() -> Image_Frame {
		return mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {1, 1},
			data = slice.clone_to_dynamic([]u8{1, 2, 3, 4}),
		}
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	style := `{
        "version": 8,
        "sources": {
            "overlay": {
                "type": "image",
                "coordinates": [[0, 10], [10, 10], [10, 0], [0, 0]]
            }
        },
        "layers": []
    }`
	map_load_style_json(&map_, style)
	map_process_events(&map_)

	badge := style_image_of(t, "badge", {2, 2})
	unwrap(t, map_set_style_image(&map_, badge))

	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	before := latest(t, &reader)
	defer update_destroy(&before)

	// Atomic validation: unknown source leaves style image untouched.
	sheet := mln_gfx.gpu_image_create(Stub_Image{})
	region := mln_gfx.Texture_Region {
		x    = 0,
		y    = 0,
		size = {2, 2},
	}
	testing.expect(
		t,
		map_update_dynamic_frames(
			&map_,
			{
				{style_image("badge"), Image_Frame_Texture{source = support.arc_clone(sheet), region = region}},
				{image_source("missing"), Image_Frame_Texture{source = support.arc_clone(sheet), region = region}},
			},
		) !=
		nil,
	)
	testing.expect(t, carries_no_frames(t, &reader, .Image_Frames))

	// Publishing both together updates neither the style nor the source load count.
	weak := support.arc_downgrade(sheet)
	defer support.weak_release(&weak)
	unwrap(
		t,
		map_update_dynamic_frames(
			&map_,
			{
				{style_image("badge"), Image_Frame_Texture{source = support.arc_clone(sheet), region = region}},
				{image_source("overlay"), Image_Frame_Texture{source = sheet, region = region}},
			},
		),
	)
	after := latest(t, &reader)
	defer update_destroy(&after)
	testing.expect(t, before.parameters.style == after.parameters.style)
	testing.expect(t, "badge" in after.parameters.image_frames.image_frames)
	testing.expect(t, "overlay" in after.parameters.image_source_frames.image_frames)

	// Updating coordinates keeps the dynamic frame intact.
	moved := [4]mln_style.Lat_Lng {
		lat_lng(t, 12.0, 0.0),
		lat_lng(t, 12.0, 10.0),
		lat_lng(t, 0.0, 10.0),
		lat_lng(t, 0.0, 0.0),
	}
	{
		edit, err := map_edit_loaded_style(&map_)
		unwrap(t, err)
		unwrap(t, mln_style.style_apply(edit.style, mln_style.image_source_type_set_coordinates("overlay", moved)))
	}
	testing.expect(t, carries_frame(t, &reader, .Image_Source_Frames, "overlay"))

	// map_clear_gpu_image_frames drops GPU frames from both style images and image sources.
	update_destroy(&before)
	update_destroy(&after)
	map_clear_gpu_image_frames(&map_)
	testing.expect(t, !upgrades(&weak))
	cleared := latest(t, &reader)
	defer update_destroy(&cleared)
	testing.expect(t, len(cleared.parameters.image_source_frames.image_frames) == 0)

	// Replacing the source with a brand-new source of the same ID in one edit
	// drops the old frame even when both start with `load == 0`.
	unwrap(t, map_update_dynamic_frames(&map_, {{image_source("overlay"), px()}}))
	testing.expect(t, carries_frame(t, &reader, .Image_Source_Frames, "overlay"))
	{
		edit, err := map_edit_loaded_style(&map_)
		unwrap(t, err)
		allocator := edit.style.allocator
		unwrap(t, mln_style.style_apply(edit.style, mln_style.Edit_Remove_Source(strings.clone("overlay", allocator))))
		source := mln_style.image_source("overlay", moved, allocator)
		unwrap(t, mln_style.style_apply(edit.style, mln_style.Edit_Add_Source(source)))
	}
	testing.expect(t, carries_no_frames(t, &reader, .Image_Source_Frames))

	// Setting a CPU frame and then switching to a URL clears the dynamic frame
	// and rejects subsequent dynamic frames as static (`.Invalid_State`).
	unwrap(t, map_update_dynamic_frames(&map_, {{image_source("overlay"), px()}}))
	testing.expect(t, carries_frame(t, &reader, .Image_Source_Frames, "overlay"))
	{
		edit, err := map_edit_loaded_style(&map_)
		unwrap(t, err)
		unwrap(
			t,
			mln_style.style_apply(
				edit.style,
				mln_style.image_source_type_set_url("overlay", "https://example.com/a.png"),
			),
		)
	}
	testing.expect(t, carries_no_frames(t, &reader, .Image_Source_Frames))
	err := map_update_dynamic_frames(&map_, {{image_source("overlay"), px()}})
	if err == nil {
		testing.fail_now(t, "the source took a dynamic frame")
	}
	testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State)
}
