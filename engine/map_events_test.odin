#+test
#+private file
package mln_engine

// Tests of map_events.odin, map_options.odin, map_snapshot.odin and
// map_style_loader.odin on their own; map_tests_style_loader.odin and its
// siblings test them through the map.

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// map_events.odin

// What the event owns, as text in temp memory.
text_of :: proc(event: ^Map_Event) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	#partial switch &e in event {
	case Map_Event_Loading_Failed:
		append(&parts, mln_style.style_load_error_message(e.error))
	case Map_Event_Render_Error:
		append(&parts, e.message)
	case Map_Event_Style_Image_Missing:
		append(&parts, e.id)
	case Map_Event_Tile_Action:
		append(&parts, e.source_id)
	case Map_Event_Source_Changed:
		append(&parts, e.source_id)
	case Map_Event_Glyphs_Requested:
		append(&parts, ..e.font_stack[:])
	case Map_Event_Glyphs_Loaded:
		append(&parts, ..e.font_stack[:])
	case Map_Event_Glyphs_Error:
		append(&parts, ..e.font_stack[:])
		append(&parts, e.error.message)
	case Map_Event_Sprite_Requested:
		sprite, _ := e.sprite.?
		append(&parts, sprite.id, sprite.source.(string) or_else "")
	case Map_Event_Sprite_Loaded:
		append(&parts, "none" if e.sprite == nil else "some")
	case Map_Event_Sprite_Error:
		sprite, _ := e.sprite.?
		append(&parts, sprite.id, sprite.source.(string) or_else "", e.error.message)
	case:
		append(&parts, "nothing")
	}
	return strings.join(parts[:], "|", context.temp_allocator)
}

// A clone of each event shares only the counters: both can be destroyed, in
// any order, and read alike.
@(test)
port__map_events__clones_own_what_they_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_stack :: proc() -> Font_Stack {
		names := make(Font_Stack)
		append(&names, strings.clone("Open Sans"), strings.clone("Noto"))
		return names
	}
	sprite :: proc() -> Maybe(mln_style.Sprite) {return mln_style.sprite_make("default", "http://tiles/sprite")}
	error :: proc() -> mln_style.Error {return mln_style.error_clone(mln_style.error_failed("it broke"))}
	stats := mln_gfx.Rendering_Stats {
		num_frames = 3,
	}
	events := [?]Map_Event {
		Map_Event_Camera_Will_Change{mode = .Animated, source = .Gesture, parts = {zoom = true}},
		Camera_Notch{value = 3},
		Map_Event_Idle{},
		Map_Event_Loading_Failed{mln_style.Style_Load_Error_Load(strings.clone("no route"))},
		Map_Event_Render_Error(error()),
		Render_Frame_Status{needs_repaint = true, rendering_stats = mln_gfx.shared_rendering_stats_create(stats)},
		Render_Mode.Full,
		Map_Event_Style_Image_Missing{strings.clone("icon")},
		Map_Event_Tile_Action{source_id = strings.clone("roads")},
		Map_Event_Source_Changed{strings.clone("roads")},
		Map_Event_Glyphs_Requested{font_stack = font_stack()},
		Map_Event_Glyphs_Loaded{font_stack = font_stack()},
		Map_Event_Glyphs_Error{font_stack = font_stack(), error = error()},
		Map_Event_Sprite_Requested{sprite()},
		Map_Event_Sprite_Loaded{nil},
		Map_Event_Sprite_Error{sprite(), error()},
	}
	for &event in events {
		text := text_of(&event)
		if status, ok := &event.(Render_Frame_Status); ok {
			clone := render_frame_status_clone(status)
			testing.expect(t, render_frame_status_equal(status, &clone))
			clone.needs_repaint = false
			testing.expect(t, !render_frame_status_equal(status, &clone))
			render_frame_status_destroy(&clone)
		}
		clone := map_event_clone(&event)
		map_event_destroy(&event)
		map_event_destroy(&event)
		testing.expect_value(t, text_of(&clone), text)
		map_event_destroy(&clone)
	}
}

@(test)
port__map_events__parts_combine :: proc(t: ^testing.T) {
	testkit.begin(t)
	pan, zoom := Camera_Parts {
			pan = true,
		}, Camera_Parts {
			zoom = true,
		}
	testing.expect_value(t, camera_parts_bitor(pan, zoom), Camera_Parts{pan = true, zoom = true})
	testing.expect(t, camera_parts_is_empty({}) && !camera_parts_is_empty(zoom))
	bearing, pitch := Camera_Parts {
			bearing = true,
		}, Camera_Parts {
			pitch = true,
		}
	testing.expect_value(t, camera_parts_bitor(bearing, pitch), Camera_Parts{bearing = true, pitch = true})
}

// The counters of two frames compare by value.
@(test)
port__map_events__frames_compare_their_counters :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame :: proc(frames: u64) -> Render_Frame_Status {
		stats := mln_gfx.Rendering_Stats {
			num_frames = frames,
		}
		return {rendering_stats = mln_gfx.shared_rendering_stats_create(stats)}
	}
	a, b, c := frame(3), frame(3), frame(4)
	defer render_frame_status_destroy(&a)
	defer render_frame_status_destroy(&b)
	defer render_frame_status_destroy(&c)
	testing.expect(t, render_frame_status_equal(&a, &b))
	testing.expect(t, !render_frame_status_equal(&a, &c))
}

// map_options.odin

@(test)
port__map_options__a_scale_factor_is_a_finite_positive_f32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ratio, err := validate_scale_factor(1.5)
	testing.expect_value(t, ratio, 1.5)
	testing.expect(t, err == nil)
	Case :: struct {
		scale_factor: f64,
		text:         string,
	}
	// 1e300 and 1e-300 are out of range as an f32 alone.
	for c_ in ([?]Case{{0.0, "0"}, {-1.5, "-1.5"}, {math.nan_f64(), "NaN"}, {math.INF_F64, "inf"}, {1e39, "1000000000000000000000000000000000000000"}, {1e-46, strings.concatenate({"0.", strings.repeat("0", 45, context.temp_allocator), "1"}, context.temp_allocator)}}) {
		_, failed := validate_scale_factor(c_.scale_factor)
		if !testing.expect(t, failed != nil) {
			continue
		}
		testing.expect_value(t, failed.kind, mln_style.Error_Kind.Invalid_Argument)
		expected := strings.concatenate(
			{"scale factor ", c_.text, " isn't finite and positive"},
			context.temp_allocator,
		)
		testing.expect_value(t, failed.message, expected)
	}
}

@(test)
port__map_options__a_clone_owns_its_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := MAP_OPTIONS_DEFAULT
	options.fallback_font_faces = strings.clone("[]")
	options.text_language = strings.clone("sr")
	clone := map_options_clone(&options)
	defer map_options_destroy(&clone)
	map_options_destroy(&options)
	map_options_destroy(&options)
	testing.expect_value(t, clone.fallback_font_faces, "[]")
	testing.expect_value(t, clone.text_language, "sr")
}

// map_snapshot.odin

settings_of_a_map :: proc() -> Camera_Settings {
	return {
		max_zoom = 22,
		max_pitch = PITCH_LIMIT_DEFAULT,
		bearing = BEARING_LIMIT_DEFAULT,
		elasticity = CAMERA_ELASTICITY_DEFAULT,
		notches = support.arc_create(camera_notches_default(), camera_notches_destroy),
	}
}

@(test)
port__map_snapshot__clones_compare_equal_until_one_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot := Map_Snapshot {
		camera_settings = settings_of_a_map(),
		free_camera     = FREE_CAMERA_DEFAULT,
	}
	defer map_snapshot_destroy(&snapshot)
	clone := map_snapshot_clone(&snapshot)
	defer map_snapshot_destroy(&clone)
	testing.expect(t, map_snapshot_equal(&snapshot, &clone))
	testing.expect(t, snapshot.camera_settings.notches == clone.camera_settings.notches)

	// The notches compare by value.
	support.arc_release(clone.camera_settings.notches)
	clone.camera_settings.notches = support.arc_create(camera_notches_default(), camera_notches_destroy)
	testing.expect(t, map_snapshot_equal(&snapshot, &clone))
	append(&clone.camera_settings.notches.zoom, Notch{spacing = 3})
	testing.expect(t, !map_snapshot_equal(&snapshot, &clone))

	// A NaN differs from itself.
	snapshot.tile.lod_zoom_shift = math.nan_f64()
	testing.expect(t, !map_snapshot_equal(&snapshot, &snapshot))
}

@(test)
port__map_snapshot__options_set_every_camera_setting :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := camera_settings_options_from_camera_settings(settings_of_a_map())
	defer camera_settings_options_destroy(&options)
	bounds, bounded := &options.bounds.?
	infinite := mln_style.LAT_LNG_BOUNDS_INFINITE
	testing.expect(t, bounded && mln_style.lat_lng_bounds_equal(bounds, &infinite))
	testing.expect_value(t, options.max_zoom, 22)
	testing.expect_value(t, options.min_zoom, 0)
	testing.expect(t, options.animation == nil)
	notches, notched := &options.notches.?
	expected := camera_notches_default()
	defer camera_notches_destroy(&expected)
	testing.expect(t, notched && camera_notches_equal(notches, &expected))

	camera := FREE_CAMERA_DEFAULT
	free := free_camera_options_from_free_camera(camera)
	testing.expect(t, free.position == camera.position && free.orientation == camera.orientation)
}

// A snapshot equals another only where each of its parts does.
@(test)
port__map_snapshot__each_part_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The default orientation is the identity, not zero.
	testing.expect_value(t, imag(FREE_CAMERA_DEFAULT.orientation), 0)
	testing.expect_value(t, real(FREE_CAMERA_DEFAULT.orientation), 1)

	snapshot := Map_Snapshot {
		camera_settings = settings_of_a_map(),
		free_camera     = FREE_CAMERA_DEFAULT,
	}
	defer map_snapshot_destroy(&snapshot)
	snapshot.camera_settings.bounds = mln_style.LAT_LNG_BOUNDS_WORLD
	PARTS :: 19
	for part in 0 ..< PARTS {
		clone := map_snapshot_clone(&snapshot)
		defer map_snapshot_destroy(&clone)
		settings := &clone.camera_settings
		switch part {
		case 0:
			clone.generation += 1
		case 1:
			clone.update_generation += 1
		case 2:
			clone.fully_loaded = true
		case 3:
			clone.gesture_in_progress = true
		case 4:
			clone.transition_in_progress = true
		case 5:
			clone.tile.prefetch_zoom_delta = 1
		case 6:
			clone.free_camera.position.z = 1
		case 7:
			clone.view.camera.zoom += 1
		case 8:
			clone.globe_rendering = true
		case 9:
			clone.host_transition.placement_transitions = !clone.host_transition.placement_transitions
		case 10:
			clone.clear_color.a = 1
		case 11:
			settings.bounds = nil
		case 12:
			settings.bounds = mln_style.LAT_LNG_BOUNDS_INFINITE
		case 13:
			settings.min_zoom = 1
		case 14:
			settings.max_zoom = 1
		case 15:
			settings.min_pitch = 1
		case 16:
			settings.max_pitch = 1
		case 17:
			settings.momentum.pan = nil if settings.momentum.pan != nil else Momentum_Decay{}
		case 18:
			settings.elasticity = {}
		}
		testing.expectf(t, !map_snapshot_equal(&snapshot, &clone), "part %d", part)
	}
}

// map_style_loader.odin, without a map: whatever way a load ends, the loader
// cancels its requests and drops what nobody took.

DOCUMENT :: `{"version": 8, "sprite": "http://tiles/sprite", "layers": [], "sources": {
	"photo": {"type": "image", "url": "http://tiles/photo.png", "coordinates": [[0, 1], [1, 1], [1, 0], [0, 0]]},
	"roads": {"type": "vector", "url": "http://tiles/roads.json"},
	"listed": {"type": "vector", "tiles": ["http://tiles/{z}/{x}/{y}"]},
	"places": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}
}}`

SPRITE_INDEX :: `{"icon": {"x": 0, "y": 0, "width": 4, "height": 4, "pixelRatio": 1}}`

// A loader on a pool that runs its jobs when the test does, and the style it
// loads into.
Fixture :: struct {
	registry:    ^Registry, // Strong.
	pool:        Pool, // Owned.
	file_source: ^Stub_File_Source, // Strong.
	loader:      Style_Loader, // Owned.
	style:       ^mln_style.Shared_Style, // Strong.
	// The names of the events so far, each error's with its text.
	log:         [dynamic]string, // Owned, its strings in temp memory.
}

fixture_init :: proc(f: ^Fixture, with_file_source := true) {
	f.registry = registry()
	f.pool = pool_local()
	f.file_source = stub_file_source_create(.Manual)
	file_source := file_source_retain(&f.file_source.file_source) if with_file_source else nil
	f.loader = style_loader_make(file_source, &f.pool, 1.0)
	f.style = mln_style.shared_style_create(mln_style.style_make(support.arc_clone(f.registry.style)))
	f.log = make([dynamic]string)
}

fixture_destroy :: proc(f: ^Fixture) {
	style_loader_destroy(&f.loader)
	support.arc_release(f.style)
	support.arc_release(f.file_source)
	pool_destroy(&f.pool)
	support.arc_release(f.registry)
	delete(f.log)
}

body_of :: proc(text: string) -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text)))
}

// Answers the oldest held request for `url`.
answer_request :: proc(t: ^testing.T, f: ^Fixture, url: string, response: Response, loc := #caller_location) {
	resource, responder, ok := stub_file_source_take_first(
		f.file_source,
		proc(resource: ^Resource, url: string) -> bool {
			return resource.url == url
		},
		url,
	)
	testing.expectf(t, ok, "%s isn't requested", url, loc = loc)
	defer resource_destroy(&resource)
	defer responder_destroy(&responder)
	if ok {
		responder_send(&responder, response)
	} else {
		response := response
		response_destroy(&response)
	}
}

// Handles `events` as the map does, and drops them.
handle_events :: proc(f: ^Fixture, events: []Load_Event) {
	note :: proc(f: ^Fixture, parts: ..string) {
		append(&f.log, strings.concatenate(parts, context.temp_allocator))
	}
	describe :: proc(f: ^Fixture, edit: mln_style.Edit) {
		style := support.arc_make_unique(&f.style, mln_style.shared_style_clone)
		_ = mln_style.style_apply(&style.style, edit)
	}
	for &event in events {
		switch &e in event {
		case Load_Event_Loading:
			note(f, "loading")
		case Load_Event_Parsed:
			note(f, "parsed")
			support.arc_release(f.style)
			f.style = support.arc_clone(e.style)
			edits := style_loader_watch_sources(&f.loader, f.registry, &f.style.style)
			for edit in edits {
				describe(f, edit)
			}
			delete(edits, context.allocator)
		case Load_Event_Loaded:
			note(f, "loaded")
		case Load_Event_Failed:
			note(f, "failed: ", mln_style.style_load_error_message(e.error))
		case Load_Event_Resource_Error:
			note(f, "error: ", e.message)
		case Load_Event_Sprite_Requested:
			sprite, _ := e.sprite.?
			note(f, "sprite requested: ", sprite.id)
		case Load_Event_Sprite_Images:
			sprite, _ := e.sprite.?
			note(f, "sprite: ", sprite.id)
			for image in e.images {
				note(f, "image: ", image.id)
			}
		case Load_Event_Sprite_Failed:
			sprite, _ := e.sprite.?
			note(f, "sprite failed: ", sprite.id, ": ", e.error.message)
		case Load_Event_Source_Described:
			id := support.shared_string_text(e.load.id)
			if e.result.err != nil {
				note(f, "source failed: ", id, ": ", e.result.err.message)
				break
			}
			note(f, "source: ", id)
			description, _ := e.result.value.?
			e.result.value = nil
			describe(
				f,
				mln_style.Edit_Set_Source_Description {
					id = strings.clone(id),
					instance = e.load.instance,
					load = e.load.load,
					description = description,
				},
			)
		}
		load_event_destroy(&event)
	}
	delete(events, context.allocator)
}

// Runs the jobs and handles their replies until none are left.
settle :: proc(f: ^Fixture) {
	for {
		pool_run_all(&f.pool)
		if !style_loader_has_replies(&f.loader) {
			return
		}
		replies := style_loader_take_replies(&f.loader)
		for reply in replies {
			handle_events(f, style_loader_on_reply(&f.loader, f.registry, &f.style.style, reply))
		}
		delete(replies, context.allocator)
	}
}

expect_log :: proc(t: ^testing.T, f: ^Fixture, expected: ..string, loc := #caller_location) {
	testing.expectf(t, slice.equal(f.log[:], expected), "the events are %v, not %v", f.log[:], expected, loc = loc)
	clear(&f.log)
}

expect_urls :: proc(t: ^testing.T, resources: [dynamic]Resource, expected: ..string, loc := #caller_location) {
	resources := resources
	urls := make([dynamic]string, context.temp_allocator)
	for resource in resources {
		append(&urls, resource.url)
	}
	slice.sort(urls[:])
	testing.expectf(t, slice.equal(urls[:], expected), "%v, not %v", urls[:], expected, loc = loc)
	stub_file_source_resources_destroy(&resources)
}

@(test)
port__map_style_loader__loads_a_document_its_sprite_and_its_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	expect_log(t, &f, "loading")
	testing.expect_value(t, f.loader.url, "http://tiles/style")
	testing.expect(t, style_loader_document_requested(&f.loader))
	testing.expect(t, !f.loader.document_loaded)

	answer_request(t, &f, "http://tiles/style", body_of(DOCUMENT))
	settle(&f)
	expect_log(t, &f, "parsed", "sprite requested: default", "loaded", "source: places")
	testing.expect(t, f.loader.document_loaded)
	testing.expect(t, style_loader_source_loaded(&f.loader, "listed"))
	testing.expect(t, style_loader_source_loaded(&f.loader, "places"))
	testing.expect(t, !style_loader_sources_loaded(&f.loader, &f.style.style))
	testing.expect(t, !style_loader_sprites_loaded(&f.loader))

	image := png_(8, 8)
	defer support.arc_release(image)
	answer_request(t, &f, "http://tiles/roads.json", body_of(`{"tilejson": "3.0.0", "tiles": ["http://tiles/{z}"]}`))
	answer_request(t, &f, "http://tiles/photo.png", response_ok(support.arc_clone(image)))
	answer_request(t, &f, "http://tiles/sprite.json", body_of(SPRITE_INDEX))
	answer_request(t, &f, "http://tiles/sprite.png", response_ok(support.arc_clone(image)))
	settle(&f)
	slice.sort(f.log[:])
	expect_log(t, &f, "image: icon", "source: photo", "source: roads", "sprite: default")
	testing.expect(t, style_loader_sources_loaded(&f.loader, &f.style.style))
	testing.expect(t, style_loader_sprites_loaded(&f.loader))
	testing.expect(t, f.loader.last_error == nil)

	// The same version again loads nothing, and a source the style lost is
	// forgotten.
	edits := style_loader_watch_sources(&f.loader, f.registry, &f.style.style)
	testing.expect_value(t, len(edits), 0)
	delete(edits, context.allocator)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, `{"version": 8}`))
	testing.expect(t, !style_loader_source_loaded(&f.loader, "roads"))
	testing.expect(t, f.loader.url == nil)
	testing.expect(t, !style_loader_document_requested(&f.loader))
}

@(test)
port__map_style_loader__a_dropped_loader_cancels_its_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	answer_request(t, &f, "http://tiles/style", body_of(DOCUMENT))
	settle(&f)
	// Replies nobody takes, and a job that answers after the loader is gone.
	style_loader_push_style_response(&f.loader, body_of("unread"))
	answer_request(t, &f, "http://tiles/roads.json", response_error(resource_error_make(.Other, "gone")))
	style_loader_push_reply(
		&f.loader,
		Style_Loader_Reply_Style_Parsed{result = {err = mln_style.error_clone(mln_style.error_failed("unread"))}},
	)
	style_loader_push_reply(
		&f.loader,
		Style_Loader_Reply_Sprite_Parsed {
			id = strings.clone("unread"),
			result = {value = make([dynamic]^mln_style.Style_Image)},
		},
	)
	entry_ := Source_Load_Id {
		id = support.shared_string_create("photo"),
	}
	style_loader_push_reply(&f.loader, Style_Loader_Reply_Source_Described{load = entry_})
	style_loader_destroy(&f.loader)
	pool_run_all(&f.pool)
	// A request stays open once answered, as its file source may answer again.
	expect_urls(
		t,
		stub_file_source_cancelled(f.file_source),
		"http://tiles/photo.png",
		"http://tiles/roads.json",
		"http://tiles/sprite.json",
		"http://tiles/sprite.png",
		"http://tiles/style",
	)
	expect_urls(t, stub_file_source_held(f.file_source))
	// Idempotent.
	style_loader_destroy(&f.loader)
}

@(test)
port__map_style_loader__jobs_outlive_their_loader :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	answer_request(t, &f, "http://tiles/style", body_of(DOCUMENT))
	settle(&f)
	image := png_(8, 8)
	defer support.arc_release(image)
	// Its replies are taken but its jobs stay queued.
	turn :: proc(f: ^Fixture) {
		replies := style_loader_take_replies(&f.loader)
		for reply in replies {
			handle_events(f, style_loader_on_reply(&f.loader, f.registry, &f.style.style, reply))
		}
		delete(replies, context.allocator)
	}
	answer_request(t, &f, "http://tiles/photo.png", response_ok(support.arc_clone(image)))
	answer_request(t, &f, "http://tiles/roads.json", body_of(`{"tiles": []}`))
	answer_request(t, &f, "http://tiles/sprite.json", body_of(SPRITE_INDEX))
	answer_request(t, &f, "http://tiles/sprite.png", response_ok(support.arc_clone(image)))
	turn(&f)
	style_loader_destroy(&f.loader)
	pool_run_all(&f.pool)

	// Or the pool stops first, and drops them unrun.
	g: Fixture
	fixture_init(&g)
	defer fixture_destroy(&g)
	handle_events(&g, style_loader_load_url(&g.loader, "http://tiles/style"))
	answer_request(t, &g, "http://tiles/style", body_of(DOCUMENT))
	settle(&g)
	answer_request(t, &g, "http://tiles/photo.png", response_ok(support.arc_clone(image)))
	answer_request(t, &g, "http://tiles/roads.json", body_of(`{"tiles": []}`))
	answer_request(t, &g, "http://tiles/sprite.json", body_of(SPRITE_INDEX))
	answer_request(t, &g, "http://tiles/sprite.png", response_ok(support.arc_clone(image)))
	style_loader_push_style_response(&g.loader, body_of(DOCUMENT))
	turn(&g)
	pool_shut_down(&g.pool)
	// The TileJSON was described on this thread; no job answered.
	replies := style_loader_take_replies(&g.loader)
	testing.expect_value(t, len(replies), 1)
	support.destroy_all(replies[:], style_loader_reply_destroy)
	delete(replies, context.allocator)
}

@(test)
port__map_style_loader__failures_report_once_per_streak :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	failure :: proc() -> Response {return response_error(resource_error_make(.Connection, "no route"))}

	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	clear(&f.log)
	style_loader_push_style_response(&f.loader, failure())
	style_loader_push_style_response(&f.loader, failure())
	settle(&f)
	expect_log(t, &f, "failed: loading style failed: no route", "error: no route")
	testing.expect_value(
		t,
		log_capture_count(&logs, .Error, LOG_TARGET_SETUP, "Loading the style failed error=no route"),
		1,
	)
	testing.expect_value(t, f.loader.last_error.message, "no route")
	style_loader_push_style_response(&f.loader, response_no_content())
	style_loader_push_style_response(&f.loader, response_not_modified())
	settle(&f)
	expect_log(
		t,
		&f,
		"failed: loading style failed: the style request returned no content",
		"error: the style request returned no content",
		"failed: loading style failed: the style request returned not modified, but no earlier response delivered the style",
		"error: the style request returned not modified, but no earlier response delivered the style",
	)

	style_loader_push_style_response(&f.loader, body_of(DOCUMENT))
	settle(&f)
	clear(&f.log)
	testing.expect(t, f.loader.last_error == nil)
	// The document is there now, so its request's failure is only an error.
	style_loader_push_style_response(&f.loader, failure())
	settle(&f)
	expect_log(t, &f, "error: no route")
	style_loader_push_style_response(&f.loader, body_of("not a style"))
	settle(&f)
	testing.expect_value(t, len(f.log), 2)
	testing.expect(t, f.loader.last_error == nil)
	clear(&f.log)

	answer_request(t, &f, "http://tiles/roads.json", failure())
	answer_request(t, &f, "http://tiles/photo.png", response_no_content())
	settle(&f)
	expect_log(t, &f, "source failed: roads: no route", "source failed: photo: unexpectedly empty image url")
	answer_request(t, &f, "http://tiles/sprite.json", failure())
	settle(&f)
	expect_log(t, &f, "error: no route", "sprite failed: default: no route")
	testing.expect(t, style_loader_sprites_loaded(&f.loader))
	testing.expect_value(t, f.loader.last_error.message, "no route")
}

@(test)
port__map_style_loader__bad_images_fail_what_they_are_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, DOCUMENT))
	settle(&f)
	clear(&f.log)
	answer_request(t, &f, "http://tiles/photo.png", body_of("not an image"))
	answer_request(t, &f, "http://tiles/sprite.json", body_of(SPRITE_INDEX))
	answer_request(t, &f, "http://tiles/sprite.png", response_no_content())
	settle(&f)
	testing.expect_value(t, len(f.log), 3)
	testing.expect(t, style_loader_sprites_loaded(&f.loader))
	testing.expect(t, !style_loader_source_loaded(&f.loader, "photo"))
}

@(test)
port__map_style_loader__a_new_pixel_ratio_replaces_the_sprites_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, DOCUMENT))
	clear(&f.log)
	handle_events(&f, style_loader_set_pixel_ratio(&f.loader, 1.0))
	expect_log(t, &f)
	handle_events(&f, style_loader_set_pixel_ratio(&f.loader, 2.0))
	expect_log(t, &f, "sprite requested: default")
	expect_urls(t, stub_file_source_cancelled(f.file_source), "http://tiles/sprite.json", "http://tiles/sprite.png")
	answer_request(t, &f, "http://tiles/sprite@2x.json", body_of(SPRITE_INDEX))
}

@(test)
port__map_style_loader__without_a_file_source_nothing_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f, with_file_source = false)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	expect_log(t, &f, "failed: Unable to find resource provider for style url.")
	faces := make(Font_Faces)
	style_loader_set_fallback_font_faces(&f.loader, shared_font_faces_create(faces))
	style_loader_set_fallback_font_faces(&f.loader, nil)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, DOCUMENT))
	settle(&f)
	expect_log(
		t,
		&f,
		"loading",
		"parsed",
		"error: Unable to find resource provider for sprite url.",
		"sprite failed: : Unable to find resource provider for sprite url.",
		"loaded",
		"source: places",
	)
	testing.expect(t, !style_loader_sprites_loaded(&f.loader))
	testing.expect(t, !style_loader_source_loaded(&f.loader, "roads"))
}

// Hands `reply` to the loader, whatever its inbox holds.
reply_now :: proc(f: ^Fixture, reply: Style_Loader_Reply) {
	handle_events(f, style_loader_on_reply(&f.loader, f.registry, &f.style.style, reply))
}

// A response to the request `fetch` of the source `id`'s present load.
source_reply :: proc(f: ^Fixture, id: string, response: Response, fetch_offset: u64 = 0) -> Style_Loader_Reply {
	entry := &f.loader.sources[id]
	return Style_Loader_Reply_Source {
		load = source_load_id_clone(&entry.load),
		fetch = entry.fetch + fetch_offset,
		response = response,
	}
}

// A sprite's response of its load `load`.
sprite_reply :: proc(load: u64, part: Sprite_Part, response: Response) -> Style_Loader_Reply {
	return Style_Loader_Reply_Sprite{id = strings.clone("default"), load = load, part = part, response = response}
}

parsed_reply :: proc(load, parsing: u64) -> Style_Loader_Reply {
	return Style_Loader_Reply_Style_Parsed {
		load = load,
		parsing = parsing,
		result = {err = mln_style.error_clone(mln_style.error_failed("late"))},
	}
}

// A new load of the document starts over, and what an earlier one still answers
// is dropped.
@(test)
port__map_style_loader__a_new_load_drops_the_replies_of_the_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	failure :: proc() -> Response {return response_error(resource_error_make(.Connection, "no route"))}
	testing.expect(t, !style_loader_sprites_loaded(&f.loader), "no document parsed")

	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	first := f.loader.style_load
	style_loader_push_style_response(&f.loader, failure())
	settle(&f)
	testing.expect(t, f.loader.last_error != nil)
	clear(&f.log)

	// The new load has no error yet, and reports its own.
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/other"))
	expect_log(t, &f, "loading")
	testing.expect(t, f.loader.last_error == nil)
	reply_now(&f, Style_Loader_Reply_Style{load = first, response = failure()})
	expect_log(t, &f)
	style_loader_push_style_response(&f.loader, failure())
	settle(&f)
	expect_log(t, &f, "failed: loading style failed: no route", "error: no route")

	// Of two documents in a row, the later one is the style.
	style_loader_push_style_response(&f.loader, body_of(`{"version": 8}`))
	style_loader_push_style_response(&f.loader, body_of(DOCUMENT))
	settle(&f)
	expect_log(t, &f, "parsed", "sprite requested: default", "loaded", "source: places")
	reply_now(&f, parsed_reply(first, f.loader.style_parsing))
	reply_now(&f, parsed_reply(f.loader.style_load, f.loader.style_parsing - 1))
	expect_log(t, &f)
	// What confirms the document changes nothing.
	style_loader_push_style_response(&f.loader, response_no_content())
	settle(&f)
	expect_log(t, &f)

	// A load of JSON is another load. A document without a sprite has its
	// sprites at once.
	second := f.loader.style_load
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, `{"version": 8}`))
	expect_log(t, &f, "loading", "parsed", "sprite: ", "loaded")
	testing.expect(t, style_loader_sprites_loaded(&f.loader))
	reply_now(&f, Style_Loader_Reply_Style{load = second, response = failure()})
	expect_log(t, &f)

	// A URL's load has no document until one arrives.
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	testing.expect(t, !f.loader.document_loaded)
	clear(&f.log)
	style_loader_push_style_response(&f.loader, response_no_content())
	settle(&f)
	expect_log(
		t,
		&f,
		"failed: loading style failed: the style request returned no content",
		"error: the style request returned no content",
	)
}

// Once an edit changed the style, a later answer to its request doesn't replace
// it, until a new document is asked for.
@(test)
port__map_style_loader__an_edited_style_stays :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	style_loader_push_style_response(&f.loader, body_of(`{"version": 8}`))
	settle(&f)
	clear(&f.log)
	style_loader_edited(&f.loader)
	reply_now(&f, parsed_reply(f.loader.style_load, f.loader.style_parsing))
	style_loader_push_style_response(&f.loader, body_of(`{"version": 8}`))
	style_loader_push_style_response(&f.loader, response_error(resource_error_make(.Connection, "no route")))
	settle(&f)
	expect_log(t, &f)

	handle_events(&f, style_loader_load_url(&f.loader, "http://tiles/style"))
	for _ in 0 ..< 2 {
		clear(&f.log)
		style_loader_push_style_response(&f.loader, body_of(`{"version": 8}`))
		settle(&f)
		expect_log(t, &f, "parsed", "sprite: ", "loaded")
	}
}

// A source takes the answers of its own request, load and instance, and the
// description of its last data.
@(test)
port__map_style_loader__a_source_takes_its_last_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, DOCUMENT))
	testing.expect(t, !style_loader_source_loaded(&f.loader, "places"), "its job didn't run")
	settle(&f)
	testing.expect(t, style_loader_source_loaded(&f.loader, "places"))
	clear(&f.log)

	reply_now(&f, source_reply(&f, "photo", response_not_modified()))
	reply_now(&f, source_reply(&f, "photo", response_no_content(), fetch_offset = 1))
	settle(&f)
	expect_log(t, &f)
	// The same source in another version of the style, which replaced it.
	other, err := mln_style.style_from_json(f.registry.style, DOCUMENT)
	testing.expect(t, err == nil)
	defer mln_style.style_destroy(&other)
	handle_events(
		&f,
		style_loader_on_reply(
			&f.loader,
			f.registry,
			&other,
			source_reply(&f, "roads", body_of(`{"tiles": ["http://tiles/{z}"]}`)),
		),
	)
	settle(&f)
	expect_log(t, &f)

	image := png_(8, 8)
	defer support.arc_release(image)
	for _ in 0 ..< 2 {
		reply_now(&f, source_reply(&f, "photo", response_ok(support.arc_clone(image))))
	}
	settle(&f)
	expect_log(t, &f, "source: photo")

	testing.expect(t, f.loader.last_error == nil)
	reply_now(&f, source_reply(&f, "photo", body_of("not an image")))
	settle(&f)
	testing.expect_value(t, len(f.log), 1)
	testing.expect(t, f.loader.last_error != nil, "why it wasn't described")
	reply_now(&f, source_reply(&f, "roads", response_error(resource_error_make(.Other, "gone"))))
	testing.expect_value(t, f.loader.last_error.message, "gone")
}

// A sprite takes the answers of its own load, and one that confirms a part keeps
// it.
@(test)
port__map_style_loader__a_sprite_takes_the_answers_of_its_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	handle_events(&f, style_loader_load_json(&f.loader, f.registry.style, DOCUMENT))
	settle(&f)
	first := f.loader.sprites[0].load
	handle_events(&f, style_loader_set_pixel_ratio(&f.loader, 2.0))
	clear(&f.log)
	second := f.loader.sprites[0].load
	image := png_(8, 8)
	defer support.arc_release(image)
	reply_now(&f, sprite_reply(first, .Json, body_of(SPRITE_INDEX)))
	reply_now(&f, sprite_reply(first, .Image, response_ok(support.arc_clone(image))))
	settle(&f)
	expect_log(t, &f)

	reply_now(&f, sprite_reply(second, .Json, body_of(SPRITE_INDEX)))
	reply_now(&f, sprite_reply(second, .Json, response_not_modified()))
	reply_now(&f, sprite_reply(second, .Image, response_ok(support.arc_clone(image))))
	settle(&f)
	expect_log(t, &f, "sprite: default", "image: icon")
	testing.expect(t, style_loader_sprites_loaded(&f.loader))
}

// A load of a source is another one in another world square.
@(test)
port__map_style_loader__a_load_id_compares_its_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator: mln_style.World_Mapping
	identity := mln_style.world_mapping_make(support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy))
	defer mln_style.world_mapping_destroy(&identity)
	id_of :: proc(id: string, world: ^mln_style.World_Mapping) -> Source_Load_Id {
		load := Source_Load_Id {
			id = support.shared_string_create(id),
		}
		if world != nil {
			load.world = mln_style.world_mapping_clone(world)
		}
		return load
	}
	loads := [4]Source_Load_Id{id_of("s", nil), id_of("s", &mercator), id_of("s", &identity), id_of("x", nil)}
	for &a, i in loads {
		clone := source_load_id_clone(&a)
		testing.expect(t, source_load_id_equal(&a, &clone))
		for &b, j in loads {
			testing.expectf(t, source_load_id_equal(&clone, &b) == (i == j), "%d, %d", i, j)
		}
		source_load_id_destroy(&clone)
	}
	support.destroy_all(loads[:], source_load_id_destroy)
}
