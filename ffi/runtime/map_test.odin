#+test
#+private file
package mln_ffi_runtime

// What a map's commands own, which each test's own allocator checks once the
// runtime's destroy waited for its threads.

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

STYLE ::
	`{"version":8,"sources":{"g":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},` +
	`"layers":[{"id":"bg","type":"background"}]}`

POINT :: `{"type":"Point","coordinates":[1,2]}`

// What a `Waiting` reply got. `err` is a copy from the process's allocator.
Outcome :: struct($T: typeid) {
	value: T,
	err:   mln_style.Error,
}

// A reply, and where its result arrives.
Waiting :: struct($T: typeid) {
	reply: Reply(T), // Owned, until a command takes it.
	rx:    support.Receiver(Outcome(T)),
}

// The callback of a `Waiting` reply, for a command that takes one beside its
// reply.
waiting_callback :: proc($T: typeid) -> (callback: support.Task(Reply_Result(T)), rx: support.Receiver(Outcome(T))) {
	Sender :: support.Sender(Outcome(T))
	tx: Sender
	tx, rx = support.channel_make(Outcome(T))
	callback = support.task_make(tx, proc(tx: ^Sender, result: Reply_Result(T)) {
		err := mln_style.error_clone(result.err, support.process_allocator())
		assert(support.sender_send(tx^, Outcome(T){result.value, err}))
	}, proc(tx: ^Sender) {
		support.sender_destroy(tx)
	})
	return callback, rx
}

waiting :: proc($T: typeid) -> Waiting(T) {
	callback, rx := waiting_callback(T)
	return {reply_callback(callback), rx}
}

// Waits for the result, and gives an error's message in temp memory, or
// "dropped" for a reply that was destroyed without running.
result_of :: proc(self: ^Waiting($T)) -> (value: T, message: string) {
	outcome, ok := support.receiver_recv(self.rx)
	support.receiver_destroy(&self.rx)
	if !ok {
		return {}, "dropped"
	}
	if outcome.err != nil {
		message = strings.clone(outcome.err.message, context.temp_allocator)
		mln_style.error_destroy(&outcome.err, support.process_allocator())
	}
	return outcome.value, message
}

// Expects the result to be the error `message`, or a success for "".
expect_result :: proc(t: ^testing.T, self: ^Waiting($T), message: string, loc := #caller_location) -> T {
	value, got := result_of(self)
	testing.expect_value(t, got, message, loc = loc)
	return value
}

small_map :: proc() -> Map_Options {
	options := MAP_OPTIONS_DEFAULT
	options.map_.size = {256, 256}
	return options
}

// Destroys the runtime, then waits for its workers, which allocate from the
// test's allocator: when the runtime's thread drops the last handle of their
// pool, nothing else does.
runtime_end :: proc(self: ^Runtime) {
	pool := mln_engine.pool_clone(&self.shared.renderer_factory.pool)
	runtime_destroy(self)
	mln_engine.pool_shut_down_and_wait(&pool)
	mln_engine.pool_destroy(&pool)
}

// A handle that is destroyed with commands, their results and data on their way
// leaves none of their memory.
@(test)
port__map__a_dropped_map_drops_the_work_on_its_way :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	options_ := small_map()
	options_.map_.text_language = strings.clone("sr")
	map_, map_err := runtime_create_map(&runtime_, options_, reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return

	testing.expect(t, map_set_style_json(&map_, STYLE, reply_ignore(Applied)) == nil)
	for _ in 0 ..< 3 {
		testing.expect(t, map_set_geojson_source_data(&map_, "g", POINT, reply_ignore(Applied)) == nil)
	}
	testing.expect(t, map_move_style_layer(&map_, "bg", "missing", reply_ignore(Applied)) == nil)
	// The results that nobody takes.
	testing.expect(t, map_loaded_style_json(&map_, reply_ignore(string)) == nil)
	testing.expect(t, map_style_layer_json(&map_, "bg", reply_ignore(Maybe(string))) == nil)
	testing.expect(t, map_style_layers(&map_, reply_ignore([dynamic]mln_engine.Layer_Info)) == nil)
	map_destroy(&map_)
}

// Newer data replaces the data that waits, and a new URL and the source's
// removal cancel it.
@(test)
port__style__replaced_geojson_data_is_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	testing.expect(t, map_set_style_json(&map_, STYLE, reply_ignore(Applied)) == nil)

	// One task sends them all, so that no build ends between them.
	Env :: struct {
		map_: Map,
		data: [4]Waiting(Applied),
		url:  Waiting(Applied),
	}
	env := Env {
		map_ = map_clone(&map_),
	}
	defer map_destroy(&env.map_)
	for &data in env.data {
		data = waiting(Applied)
	}
	env.url = waiting(Applied)
	sent := waiting(struct {})
	send := support.task_make(&env, proc(env: ^^Env, call: ^Map_With_Core_Call(struct {})) {
		env := env^
		for &data in env.data[:3] {
			assert(map_set_geojson_source_data(&env.map_, "g", POINT, data.reply) == nil)
		}
		assert(map_set_geojson_source_url(&env.map_, "g", "none://data", env.url.reply) == nil)
		assert(map_set_geojson_source_data(&env.map_, "missing", POINT, env.data[3].reply) == nil)
	})
	testing.expect(t, map_with_core(&map_, send, sent.reply, nil) == nil)
	expect_result(t, &sent, "")

	expect_result(t, &env.data[1], "newer data for the source replaced it")
	expect_result(t, &env.data[2], "the source's URL replaced its data")
	expect_result(t, &env.url, "")
	expect_result(t, &env.data[0], "the source's data was replaced before this data was ready")
	expect_result(t, &env.data[3], `source "missing" does not exist`)
}

// A release ends the camera's change and a style load that hasn't completed
// before it completes, and what comes after is refused, its reply unrun.
@(test)
port__map__a_release_ends_what_waits :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)

	update := mln_engine.Camera_Update {
		mode = .Ease,
		camera = {zoom = 9},
	}
	update.animation.duration = 3600 * 1_000_000_000
	Sender :: support.Sender(mln_engine.Transition_End)
	tx, end := support.channel_make(mln_engine.Transition_End)
	defer support.receiver_destroy(&end)
	on_end := support.task_make(tx, proc(tx: ^Sender, result: Reply_Result(mln_engine.Transition_End)) {
		assert(result.err == nil && support.sender_send(tx^, result.value))
	}, proc(tx: ^Sender) {
		support.sender_destroy(tx)
	})
	moved := waiting(Applied)
	testing.expect(t, map_update_camera_then(&map_, update, on_end, moved.reply) == nil)
	testing.expect_value(t, expect_result(t, &moved, "").sequence, 2)

	no_target: Maybe(u64) = 1
	released := waiting(struct {})
	on_retiring :: proc(target: Maybe(u64), seen: ^Maybe(u64)) {seen^ = target}
	testing.expect(t, map_release_with(&map_, released.reply, on_retiring, &no_target) == nil)
	testing.expect(t, no_target == nil)
	expect_result(t, &released, "")
	ended, has_ended, _ := support.receiver_try_recv(end)
	testing.expect(t, has_ended)
	testing.expect_value(t, ended, mln_engine.Transition_End{.Closed, 0})

	late := waiting(Applied)
	refused := map_add_style_layer_json(&map_, "{}", "bg", late.reply)
	testing.expect(t, refused != nil && refused.kind == .Invalid_State && refused.message == "the map was released")
	expect_result(t, &late, "dropped")
	_, refused = map_snapshot(&map_)
	testing.expect(t, refused != nil && refused.message == "the map was released")
}

// The commands of a map that failed to be built free what they own.
@(test)
port__map__a_map_that_failed_to_be_built_fails_its_commands :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	options_ := small_map()
	options_.map_.fallback_font_faces = strings.clone("{")
	created := waiting(Applied)
	map_, map_err := runtime_create_map(&runtime_, options_, created.reply)
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	_, message := result_of(&created)
	testing.expect(t, message != "" && message != "dropped")

	MISSING :: "the map failed to be built or was released"
	loaded, data, moved := waiting(Applied), waiting(Applied), waiting(Applied)
	testing.expect(t, map_set_style_json(&map_, STYLE, loaded.reply) == nil)
	testing.expect(t, map_set_geojson_source_data(&map_, "g", POINT, data.reply) == nil)
	testing.expect(t, map_update_camera(&map_, {}, moved.reply) == nil)
	expect_result(t, &loaded, MISSING)
	expect_result(t, &data, MISSING)
	expect_result(t, &moved, MISSING)
	_, unbuilt := map_view_converter(&map_, nil)
	testing.expect(t, unbuilt != nil && unbuilt.message == "the map isn't built")
}

// A converter of a view that isn't the map's is made once, and one that the
// caller keeps outlives the map.
@(test)
port__map__a_view_converter_outlives_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	created := waiting(Applied)
	map_, map_err := runtime_create_map(&runtime_, small_map(), created.reply)
	if !testing.expect(t, map_err == nil) do return
	expect_result(t, &created, "")

	snapshot, snapshot_err := map_snapshot(&map_)
	testing.expect(t, snapshot_err == nil)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	for zoom in ([?]f64{view.camera.zoom, 7, 7, 8}) {
		view.camera.zoom = zoom
		converter, view_err := map_view_converter(&map_, view)
		testing.expect(t, view_err == nil)
		testing.expect_value(t, mln_engine.view_converter_camera(&converter).zoom, zoom)
		mln_engine.view_converter_destroy(&converter)
	}
	kept, kept_err := map_view_converter(&map_, nil)
	testing.expect(t, kept_err == nil)
	defer mln_engine.view_converter_destroy(&kept)
	map_destroy(&map_)
	testing.expect_value(t, mln_engine.view_converter_camera(&kept).zoom, 0)
}

// What was destroyed, in order.
Drops :: struct {
	names: [4]string,
	count: int,
}

// A callback of `T` that must not run, whose destroy adds `name` to `drops`.
destroy_recorder :: proc($T: typeid, drops: ^Drops, name: string) -> support.Task(T) {
	Captures :: struct {
		drops: ^Drops,
		name:  string,
	}
	return support.task_make(Captures{drops, name}, proc(c_: ^Captures, _: T) {
		assert(false, "a refused callback ran")
	}, proc(c_: ^Captures) {
		c_.drops.names[c_.drops.count] = c_.name
		c_.drops.count += 1
	})
}

// A refused command destroys its reply first, then what it would have run:
// hosts see the order of their release callbacks.
@(test)
port__map__a_refused_command_drops_its_reply_first :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	no_target: Maybe(u64) = 1
	disposed := waiting(struct {})
	on_retiring :: proc(target: Maybe(u64), seen: ^Maybe(u64)) {seen^ = target}
	testing.expect(t, map_dispose_with(&map_, false, disposed.reply, on_retiring, &no_target) == nil)
	testing.expect(t, no_target == nil)
	expect_result(t, &disposed, "")

	drops: Drops
	refused := map_update_camera_then(
		&map_,
		{},
		destroy_recorder(Reply_Result(mln_engine.Transition_End), &drops, "end"),
		reply_callback(destroy_recorder(Reply_Result(Applied), &drops, "reply")),
	)
	testing.expect(t, refused != nil && refused.message == "the map was released")
	refused = map_with_core(
		&map_,
		destroy_recorder(^Map_With_Core_Call(struct {}), &drops, "work"),
		reply_callback(destroy_recorder(Reply_Result(struct {}), &drops, "reply")),
		nil,
	)
	testing.expect(t, refused != nil && refused.message == "the map was released")
	testing.expect_value(t, drops, Drops{{"reply", "end", "reply", "work"}, 4})
}

// A delta moves the camera from where it is, and one that no camera can take
// says why, ends as cancelled and leaves the camera.
@(test)
port__map__a_camera_delta_moves_the_camera_or_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)

	moved := waiting(Applied)
	testing.expect(t, map_apply_camera_delta(&map_, {scale = 4}, moved.reply) == nil)
	applied := expect_result(t, &moved, "")
	testing.expect_value(t, applied.sequence, 2)

	SCALE :: "camera delta scale must be finite and positive"
	bad := waiting(Applied)
	testing.expect(t, map_apply_camera_delta(&map_, {scale = -1}, bad.reply) == nil)
	expect_result(t, &bad, SCALE)
	bad = waiting(Applied)
	on_end, end_rx := waiting_callback(mln_engine.Transition_End)
	testing.expect(t, map_apply_camera_delta_then(&map_, {scale = 0}, on_end, bad.reply) == nil)
	expect_result(t, &bad, SCALE)
	end := Waiting(mln_engine.Transition_End) {
		rx = end_rx,
	}
	testing.expect_value(t, expect_result(t, &end, ""), mln_engine.Transition_End{.Cancelled, applied.generation})

	query := waiting(Camera_Query)
	testing.expect(t, map_camera(&map_, query.reply) == nil)
	camera := expect_result(t, &query, "")
	testing.expect_value(t, camera.camera.zoom, 2)
	testing.expect_value(t, camera.generation, applied.generation)

	bounds := waiting(mln_style.Lat_Lng_Bounds)
	testing.expect(t, map_lat_lng_bounds_for_camera(&map_, {zoom = 1}, bounds.reply) == nil)
	shown := expect_result(t, &bounds, "")
	testing.expect(t, abs(shown.sw.lon + 45) < 1e-6 && abs(shown.ne.lon - 45) < 1e-6)

	free := waiting(Applied)
	testing.expect(t, map_set_free_camera_options(&map_, {position = [3]f64{0.25, 0.5, 1}}, free.reply) == nil)
	expect_result(t, &free, "")
	query = waiting(Camera_Query)
	testing.expect(t, map_camera(&map_, query.reply) == nil)
	testing.expect(t, abs(expect_result(t, &query, "").camera.center.lon + 90) < 1e-9)
}

// Settings and the event mask change in one command, or not at all, and a mask
// that the map has already isn't a change.
@(test)
port__map__settings_change_together_or_not_at_all :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	testing.expect_value(t, map_mode(&map_), mln_engine.Map_Mode.Continuous)
	owner := map_runtime(&map_)
	testing.expect(t, owner.shared == runtime_.shared)
	runtime_destroy(&owner)

	RED :: mln_style.Color{1, 0, 0, 1}
	MASK :: Event_Mask{.Map_Idle}
	set, refused, same, other := waiting(Applied), waiting(Applied), waiting(Applied), waiting(Applied)
	settings := Map_Settings {
		map_ = {clear_color = RED, camera = {max_zoom = 5}},
		event_mask = MASK,
	}
	testing.expect(t, map_set_settings(&map_, &settings, set.reply) == nil)
	settings = {
		map_ = {clear_color = mln_style.Color{}, camera = {min_zoom = 10, max_zoom = 6}},
		event_mask = Event_Mask{},
	}
	testing.expect(t, map_set_settings(&map_, &settings, refused.reply) == nil)
	testing.expect(t, map_set_event_mask(&map_, MASK, same.reply) == nil)
	applied := expect_result(t, &set, "")
	_, message := result_of(&refused)
	testing.expect_value(t, message, "the minimum zoom must be at most the maximum zoom")
	testing.expect_value(t, expect_result(t, &same, "").generation, applied.generation)

	snapshot, mask, snapshot_err := map_snapshot_and_event_mask(&map_)
	testing.expect(t, snapshot_err == nil)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	testing.expect_value(t, snapshot.generation, applied.generation)
	testing.expect_value(t, snapshot.clear_color, RED)
	testing.expect_value(t, snapshot.camera_settings.max_zoom, 5)
	testing.expect_value(t, mask, MASK)

	testing.expect(t, map_set_event_mask(&map_, {}, other.reply) == nil)
	testing.expect(t, expect_result(t, &other, "").generation > applied.generation)
	testing.expect_value(t, map_event_mask(&map_), Event_Mask{})
}

// A feature's state reads back until a removal, and a selector without what a
// call needs is refused at once.
@(test)
port__map__feature_state_reads_back_until_it_is_removed :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	testing.expect(t, map_set_style_json(&map_, STYLE, reply_ignore(Applied)) == nil)

	state_of :: proc(keys: []string) -> mln_engine.Feature_State {
		state := mln_style.value_object_make()
		for key in keys {
			mln_style.sorted_map_insert(&state, strings.clone(key), mln_style.Feature_Value(true))
		}
		return state
	}
	// The keys of the feature's state, in temp memory.
	keys_of :: proc(t: ^testing.T, map_: ^Map, selector: ^mln_engine.Feature_State_Selector) -> string {
		read := waiting(mln_engine.Feature_State)
		testing.expect(t, map_feature_state(map_, selector, read.reply) == nil)
		state := expect_result(t, &read, "")
		defer mln_style.sorted_map_destroy(&state)
		return strings.join(mln_style.sorted_map_keys(&state), ",", context.temp_allocator)
	}

	feature := mln_engine.Feature_State_Selector {
		source_id  = "g",
		feature_id = u64(7),
	}
	set, removed := waiting(Applied), waiting(Applied)
	testing.expect(t, map_set_feature_state(&map_, &feature, state_of({"hover", "on"}), set.reply) == nil)
	expect_result(t, &set, "")
	testing.expect_value(t, keys_of(t, &map_, &feature), "hover,on")
	feature.state_key = "hover"
	testing.expect(t, map_remove_feature_state(&map_, &feature, removed.reply) == nil)
	expect_result(t, &removed, "")
	testing.expect_value(t, keys_of(t, &map_, &feature), "on")

	// Without a feature, a removal clears the source, and nothing else runs.
	NEEDS_FEATURE :: "feature state selector requires feature_id"
	unset, unread, unkeyed := waiting(Applied), waiting(mln_engine.Feature_State), waiting(Applied)
	source := mln_engine.Feature_State_Selector {
		source_id = "g",
	}
	refused := map_set_feature_state(&map_, &source, state_of({"hover"}), unset.reply)
	testing.expect(t, refused != nil && refused.message == NEEDS_FEATURE)
	expect_result(t, &unset, "dropped")
	refused = map_feature_state(&map_, &source, unread.reply)
	testing.expect(t, refused != nil && refused.message == NEEDS_FEATURE)
	expect_result(t, &unread, "dropped")
	source.state_key = "on"
	refused = map_remove_feature_state(&map_, &source, unkeyed.reply)
	testing.expect(t, refused != nil && refused.message == "feature state selector state_key requires feature_id")
	expect_result(t, &unkeyed, "dropped")
	source.state_key = nil
	testing.expect(t, map_remove_feature_state(&map_, &source, reply_ignore(Applied)) == nil)
	testing.expect_value(t, keys_of(t, &map_, &feature), "")
}

// The global state reads back as it was set, and commands for a source that is
// not of their kind say so.
@(test)
port__style__global_state_and_source_commands_reach_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)

	paused := Video_Source_Update {
		playback = .Paused,
	}
	early, missing, wrong := waiting(Applied), waiting(Applied), waiting(Applied)
	testing.expect(t, map_update_video_source(&map_, "g", paused, early.reply) == nil)
	expect_result(t, &early, "style is not loaded")
	testing.expect(t, map_set_style_json(&map_, STYLE, reply_ignore(Applied)) == nil)
	testing.expect(t, map_update_video_source(&map_, "missing", paused, missing.reply) == nil)
	expect_result(t, &missing, `source "missing" does not exist`)
	testing.expect(t, map_update_video_source(&map_, "g", paused, wrong.reply) == nil)
	expect_result(t, &wrong, `source "g" is not a video source`)

	missing, wrong = waiting(Applied), waiting(Applied)
	testing.expect(
		t,
		map_invalidate_source_tiles(&map_, "missing", mln_engine.Tile_Selection_All{}, missing.reply) == nil,
	)
	expect_result(t, &missing, `source "missing" does not exist`)
	testing.expect(t, map_invalidate_source_tiles(&map_, "g", mln_engine.Tile_Selection_All{}, wrong.reply) == nil)
	expect_result(t, &wrong, `source "g" does not support tile invalidation`)

	set, read := waiting(Applied), waiting(string)
	testing.expect(t, map_set_global_state_property(&map_, "size", "[1,\"b\"]", set.reply) == nil)
	expect_result(t, &set, "")
	testing.expect(t, map_global_state(&map_, read.reply) == nil)
	state := expect_result(t, &read, "")
	defer delete(state)
	testing.expect_value(t, state, `{"size":[1,"b"]}`)
}

// Commands that carry frames of dynamic images free each frame that they don't
// publish, and one that the map refuses never builds its frames.
@(test)
port__style__a_command_frees_the_frames_it_does_not_publish :: proc(t: ^testing.T) {
	testkit.begin(t)

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_end(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, small_map(), reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	testing.expect(t, map_set_style_json(&map_, STYLE, reply_ignore(Applied)) == nil)

	frame :: proc(side: u32) -> mln_engine.Image_Frame {
		return mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{side, side})
	}
	for id in ([?]string{"a", "b"}) {
		image, image_err := mln_style.style_image_make(
			strings.clone(id),
			mln_style.Size{2, 2},
			1,
			false,
			nil,
			nil,
			nil,
			nil,
			nil,
		)
		testing.expect(t, image_err == nil)
		testing.expect(t, map_set_style_image(&map_, image, reply_ignore(Applied)) == nil)
	}

	one, wrong := waiting(Applied), waiting(Applied)
	testing.expect(t, map_update_style_image(&map_, "a", frame(2), one.reply) == nil)
	shown := expect_result(t, &one, "")
	testing.expect(t, map_update_style_image(&map_, "a", frame(3), wrong.reply) == nil)
	expect_result(t, &wrong, "frame dimensions differ from style image a")

	images_of :: proc(ids: ..string) -> (frames: [dynamic]Map_Update_Style_Images_Frame) {
		for id in ids {
			append(&frames, Map_Update_Style_Images_Frame{strings.clone(id), frame(2)})
		}
		return frames
	}
	both, unknown := waiting(Applied), waiting(Applied)
	testing.expect(t, map_update_style_images(&map_, images_of("a", "missing"), unknown.reply) == nil)
	expect_result(t, &unknown, "unknown image missing")
	testing.expect(t, map_update_style_images(&map_, images_of("a", "b"), both.reply) == nil)
	testing.expect(
		t,
		expect_result(t, &both, "").render_update_generation > shown.render_update_generation,
		"the frames show with an update of their own",
	)

	built := 0
	build :: proc(built: ^int) -> (frames: [dynamic]Map_Update_Dynamic_Frames_Frame) {
		built^ += 1
		for _ in 0 ..< 2 {
			target := mln_engine.Dynamic_Image_Target_Style_Image(strings.clone("a"))
			append(&frames, Map_Update_Dynamic_Frames_Frame{target, frame(2)})
		}
		return frames
	}
	twice, direct, late := waiting(Applied), waiting(Applied), waiting(Applied)
	testing.expect(t, map_update_dynamic_frames_with(&map_, twice.reply, build, &built) == nil)
	expect_result(t, &twice, "duplicate style image a")
	testing.expect(t, map_update_dynamic_frames(&map_, build(&built), direct.reply) == nil)
	expect_result(t, &direct, "duplicate style image a")
	testing.expect_value(t, built, 2)
	released := waiting(struct {})
	testing.expect(t, map_release(&map_, released.reply) == nil)
	expect_result(t, &released, "")
	refused := map_update_dynamic_frames_with(&map_, late.reply, build, &built)
	testing.expect(t, refused != nil && refused.message == "the map was released")
	expect_result(t, &late, "dropped")
	testing.expect_value(t, built, 2)
}
