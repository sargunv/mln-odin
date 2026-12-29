#+test
#+private file
package mln_engine

// The style loader, through the map: style documents from JSON and URLs, and
// sprites.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// What answers a stub's requests; nil leaves a request without an answer.
Respond :: support.Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response))

// A path of this package's test data. Returns memory from `allocator`.
testdata :: proc(relative: string, allocator := context.allocator) -> string {
	return testkit.crate_file(
		"crates/core/engine",
		strings.concatenate({"testdata/", relative}, context.temp_allocator),
		allocator,
	)
}

// Takes ownership of `file_source`, a strong reference, and of `options`.
map_over :: proc(file_source: ^Stub_File_Source, options: Map_Options) -> Map {
	return test_map(&file_source.file_source, options)
}

// A map whose style requests `respond` answers. Takes ownership of
// `responder`. Free the map with `map_destroy` and the queue with
// `queue_destroy`.
map_with_style_response :: proc(responder: Respond) -> (map_: Map, run_loop: Queue(struct {})) {
	run_loop = queue_make(struct {})
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Style, responder)
	return map_over(file_source, MAP_OPTIONS_DEFAULT), run_loop
}

style_response :: proc(json_: string) -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)json_)))
}

respond_remote :: proc() -> Respond {
	return {call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return style_response(REMOTE)}}
}

respond_never :: proc() -> Respond {
	return {call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return nil}}
}

respond_with :: proc(response: proc() -> Response) -> Respond {
	return support.closure_create(response, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
		return (^proc() -> Response)(env)^()
	})
}

// Processes queued replies, waits for the loader's background jobs, and
// processes the replies they posted.
finish_style_jobs :: proc(map_: ^Map) {
	map_process_events(map_)
	style_loader_wait_jobs(&map_.loader)
	map_process_events(map_)
}

// A map on a local pool whose background jobs run only when the test runs
// the pool, with a manual file source. Free the map with `map_destroy` and the
// pool with `pool_destroy`.
map_on_local_pool :: proc() -> (map_: Map, pool_: Pool) {
	pool_ = pool_local()
	file_source := stub_file_source_create(.Manual)
	err: mln_style.Error
	map_, err = map_with_file_source(&file_source.file_source, MAP_OPTIONS_DEFAULT, registry(), &pool_)
	fmt.assertf(err == nil, "map: %v", err)
	map_tests_hold_clock(&map_)
	return map_, pool_
}

// The errors are clones in temp memory, as is the list.
load_failures :: proc(events: []Map_Event) -> []mln_style.Style_Load_Error {
	failures := make([dynamic]mln_style.Style_Load_Error, context.temp_allocator)
	for &event in events {
		if failed, ok := event.(Map_Event_Loading_Failed); ok {
			append(&failures, mln_style.style_load_error_clone(failed.error, context.temp_allocator))
		}
	}
	return failures[:]
}

expect_load_failure :: proc(
	t: ^testing.T,
	events: []Map_Event,
	expected: mln_style.Style_Load_Error,
	loc := #caller_location,
) {
	failures := load_failures(events)
	testing.expectf(
		t,
		len(failures) == 1 && mln_style.style_load_error_equal(failures[0], expected),
		"the loads failed with %v, not %v",
		failures,
		expected,
		loc = loc,
	)
}

// For what `map_drain_events` returns.
events_destroy :: proc(events: []Map_Event) {
	support.destroy_all(events[:], map_event_destroy)
	delete(events, context.allocator)
}

discard_events :: proc(map_: ^Map) {
	events_destroy(map_drain_events(map_))
}

expect_no_events :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) {
	events := map_drain_events(map_)
	defer events_destroy(events)
	testing.expectf(t, len(events) == 0, "%v", events, loc = loc)
}

expect_no_load_failures :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) {
	events := map_drain_events(map_)
	defer events_destroy(events)
	testing.expectf(t, len(load_failures(events)) == 0, "%v", events, loc = loc)
}

run_once :: proc(run_loop: ^Queue(struct {})) {
	state: struct{}
	queue_run_once(run_loop, &state)
}

// Borrowed: valid until the map's style changes.
style_of_map :: proc(map_: ^Map) -> ^mln_style.Style {
	return &map_.style.style
}

// Borrowed, as `style_of_map`.
style_name :: proc(map_: ^Map) -> string {
	return mln_style.style_name(style_of_map(map_))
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

// `err`, or the end of the test `t` when there is none.
expect_err :: proc(t: ^testing.T, err: mln_style.Error, message: string, loc := #caller_location) -> mln_style.Error {
	if err == nil {
		testing.fail_now(t, message, loc)
	}
	return err
}

edit_loaded_style :: proc(
	map_: ^Map,
	edit: proc(style: ^mln_style.Style) -> mln_style.Error,
) -> (
	err: mln_style.Error,
) {
	next := map_edit_loaded_style(map_) or_return
	return edit(next.style)
}

add_paper :: proc(map_: ^Map) -> mln_style.Error {
	return edit_loaded_style(map_, proc(style: ^mln_style.Style) -> mln_style.Error {
		return mln_style.style_add_layer_json(style, `{"id":"paper","type":"background"}`, nil)
	})
}

REMOTE :: `{"version": 8, "name": "Remote", "sources": {}, "layers": []}`

@(test)
map__tests__style_loader__a_url_loads_the_style_it_answers_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, run_loop := map_with_style_response({
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			testing.expect_value((^testing.T)(env), resource.url, "http://some-url")
			return style_response(REMOTE)
		},
		env = t,
	})
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	testing.expect(t, !map_.loader.document_loaded)
	testing.expect_value(t, map_.loader.url, Maybe(string)("http://some-url"))
	run_once(&run_loop)
	testing.expect(t, map_has_reports(&map_))
	finish_style_jobs(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Remote")
	testing.expect_value(t, map_.loader.url, Maybe(string)("http://some-url"))
}

// A style request that fails, or that is answered without a style, fails
// the load with the reason.
@(test)
map__tests__style_loader__a_url_answered_without_a_style_fails_the_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		response: proc() -> Response,
		message:  string,
	}
	error :: proc() -> Response {return response_not_found("HTTP status code 404")}
	no_content :: proc() -> Response {return response_no_content()}
	not_modified :: proc() -> Response {return response_not_modified()}
	cases := [3]Case {
		{error, "HTTP status code 404"},
		{no_content, "the style request returned no content"},
		{not_modified, "the style request returned not modified, but no earlier response delivered the style"},
	}
	for case_ in cases {
		map_, run_loop := map_with_style_response(respond_with(case_.response))
		defer map_destroy(&map_)
		defer queue_destroy(&run_loop)
		map_load_style_url(&map_, "http://some-url")
		run_once(&run_loop)
		events := map_drain_events(&map_)
		defer events_destroy(events)
		message := strings.concatenate({"loading style failed: ", case_.message}, context.temp_allocator)
		expect_load_failure(t, events, mln_style.Style_Load_Error_Load(message))
		testing.expect(t, !map_.loader.document_loaded)
	}
}

@(test)
map__tests__style_loader__load_url_ignores_no_content_and_not_modified_after_a_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, run_loop := map_with_style_response(respond_remote())
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	run_once(&run_loop)
	finish_style_jobs(&map_)
	discard_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
	// A revalidation that confirms the style the first response brought.
	for response in ([2]Response{response_no_content(), response_not_modified()}) {
		style_loader_push_style_response(&map_.loader, response)
		expect_no_load_failures(t, &map_)
	}
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Remote")
}

connection_error :: proc() -> Response {
	return response_error(resource_error_make(.Connection, "offline"))
}

// The file source answers the style's request again as it retries an error
// and revalidates: a streak of errors fails the load once.
@(test)
map__tests__style_loader__a_streak_of_errors_fails_the_load_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, run_loop := map_with_style_response(respond_with(connection_error))
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	run_once(&run_loop)
	events: [dynamic]Map_Event
	defer delete(events)
	defer for &event in events {
		map_event_destroy(&event)
	}
	for attempt in 0 ..< 3 {
		if attempt > 0 {
			style_loader_push_style_response(&map_.loader, connection_error())
		}
		more := map_drain_events(&map_)
		append(&events, ..more)
		delete(more, context.allocator)
	}
	testing.expect_value(t, len(load_failures(events[:])), 1)
	// A success ends the streak.
	style_loader_push_style_response(&map_.loader, style_response(REMOTE))
	finish_style_jobs(&map_)
	discard_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
}

// Revalidations that fail keep the style, and don't fail its load.
@(test)
map__tests__style_loader__failed_revalidations_keep_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, run_loop := map_with_style_response(respond_remote())
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	run_once(&run_loop)
	finish_style_jobs(&map_)
	discard_events(&map_)
	for _ in 0 ..< 3 {
		style_loader_push_style_response(&map_.loader, connection_error())
		expect_no_load_failures(t, &map_)
	}
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Remote")
}

@(test)
map__tests__style_loader__json_that_is_no_style_fails_the_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _run_loop := map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	map_load_style_json(&map_, "[]")
	events := map_drain_events(&map_)
	defer events_destroy(events)
	expect_load_failure(t, events, mln_style.Style_Load_Error_Parse("Failed to parse style: style must be an object"))
	testing.expect(t, !map_.loader.document_loaded)
}

// A static map whose style requests `respond` answers. Takes ownership of
// `responder`. Free the map with `map_destroy` and the queue with
// `queue_destroy`.
static_map_with_style_response :: proc(responder: Respond) -> (map_: Map, run_loop: Queue(struct {})) {
	run_loop = queue_make(struct {})
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Style, responder)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	return map_over(file_source, options), run_loop
}

// A still image completes with a frame of a loaded style, so a map that
// was given none refuses the request.
@(test)
map__tests__style_loader__a_still_image_does_not_start_without_a_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _run_loop := static_map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	error := expect_err(t, map_request_still_image(&map_), "the image started")
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State)
}

// A still image asked for after the style's document failed to load fails
// with the document's error.
@(test)
map__tests__style_loader__a_still_image_fails_with_the_error_of_the_url_load__case_1_a_request_that_fails :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	response :: proc() -> Response {return response_not_found("HTTP status code 404")}
	a_still_image_fails_with_the_error_of_the_url_load(t, response, "HTTP status code 404")
}

@(test)
map__tests__style_loader__a_still_image_fails_with_the_error_of_the_url_load__case_2_an_answer_without_content :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	response :: proc() -> Response {return response_no_content()}
	a_still_image_fails_with_the_error_of_the_url_load(t, response, "the style request returned no content")
}

@(test)
map__tests__style_loader__a_still_image_fails_with_the_error_of_the_url_load__case_3_an_answer_that_is_no_style :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	response :: proc() -> Response {return style_response("[]")}
	a_still_image_fails_with_the_error_of_the_url_load(t, response, "style must be an object")
}

a_still_image_fails_with_the_error_of_the_url_load :: proc(
	t: ^testing.T,
	response: proc() -> Response,
	message: string,
) {
	map_, run_loop := static_map_with_style_response(respond_with(response))
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	run_once(&run_loop)
	finish_style_jobs(&map_)
	error := expect_err(t, map_request_still_image(&map_), "the image started")
	testing.expect_value(t, error.message, message)
}

@(test)
map__tests__style_loader__a_still_image_fails_with_the_error_of_json_that_is_no_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _run_loop := static_map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	map_load_style_json(&map_, "[]")
	error := expect_err(t, map_request_still_image(&map_), "the image started")
	testing.expect_value(t, error.message, "style must be an object")
}

// JSON that is no style leaves the loaded style as it is, so a still image
// of it starts as before.
@(test)
map__tests__style_loader__a_still_image_starts_after_json_that_is_no_style_leaves_the_loaded_style :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_, _run_loop := static_map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	map_load_style_json(&map_, REMOTE)
	map_load_style_json(&map_, "[]")
	testing.expect(t, map_.loader.document_loaded)
	unwrap(t, map_request_still_image(&map_), "an image of the style that stays")
}

// A still image waits for a style that is on its way, and starts again
// once a load that failed brings its style after all.
@(test)
map__tests__style_loader__a_still_image_starts_while_a_style_loads_and_once_a_failed_load_recovers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	map_, run_loop := static_map_with_style_response(respond_with(connection_error))
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	map_load_style_url(&map_, "http://some-url")
	unwrap(t, map_request_still_image(&map_), "an image of the style on its way")
	run_once(&run_loop)
	map_process_events(&map_)
	{
		err, ended := map_take_still_image(&map_)
		testing.expect(t, ended, "the image ended")
		testing.expect(t, err != nil)
	}
	testing.expect(t, map_request_still_image(&map_) != nil)

	// The file source's retry brings the style.
	style_loader_push_style_response(&map_.loader, style_response(REMOTE))
	finish_style_jobs(&map_)
	unwrap(t, map_request_still_image(&map_), "an image of the loaded style")
}

// JSON loaded while a URL's style is on its way replaces it, and the URL's
// answer changes nothing.
@(test)
map__tests__style_loader__json_loaded_during_a_url_load_wins_over_the_url :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Style, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			return style_response(`{"version": 8, "name": "Streets"}`)
		},
	})
	map_ := map_over(support.arc_clone(file_source), MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)

	map_load_style_url(&map_, "http://some-url")
	map_load_style_json(&map_, `{"version": 8, "name": "Test Style", "sources": {}, "layers": []}`)
	testing.expect_value(t, style_name(&map_), "Test Style")
	testing.expect_value(t, map_.loader.url, nil)
	testing.expect(t, strings.contains(mln_style.style_json(style_of_map(&map_)), "Test Style"))

	stub_file_source_respond_to_all(file_source)
	run_once(&run_loop)
	map_process_events(&map_)
	testing.expect_value(t, style_name(&map_), "Test Style")
}

// The style document counts as loaded once it parses, though its sources
// still load, and no longer once another load starts.
@(test)
map__tests__style_loader__the_document_is_loaded_before_its_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_over(stub_file_source_create(.Manual), MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)
	testing.expect(t, !map_.loader.document_loaded)

	map_load_style_json(
		&map_,
		`{
        "version": 8,
        "sources": {
            "pending": {
                "type": "geojson",
                "data": { "type": "FeatureCollection", "features": [] }
            }
        },
        "layers": []
    }`,
	)
	testing.expect(t, map_.loader.document_loaded)

	map_load_style_url(&map_, "http://some-url")
	testing.expect(t, !map_.loader.document_loaded)
}

// The host's transition settings are the map's, so styles that load from
// JSON or a URL keep them.
@(test)
map__tests__style_loader__a_style_that_loads_keeps_the_host_transition_settings :: proc(t: ^testing.T) {
	testkit.begin(t)
	host_transition :: proc(map_: ^Map) -> mln_style.Host_Transition_Settings {
		snapshot := map_snapshot(map_)
		defer map_snapshot_destroy(&snapshot)
		return snapshot.host_transition
	}

	map_, run_loop := map_with_style_response(respond_remote())
	defer map_destroy(&map_)
	defer queue_destroy(&run_loop)
	easing, made := mln_style.cubic_bezier_interpolator_make_checked(0.0, 0.0, 0.25, 1.0)
	testing.expect(t, made)
	host := mln_style.Host_Transition_Settings {
		easing                = easing,
		placement_transitions = false,
	}
	map_set_host_transition_settings(&map_, host)
	testing.expect_value(t, host_transition(&map_), host)

	map_load_style_json(&map_, `{"version": 8, "sources": {}, "layers": []}`)
	testing.expect_value(t, host_transition(&map_), host)

	map_load_style_url(&map_, "http://some-url")
	run_once(&run_loop)
	finish_style_jobs(&map_)
	testing.expect_value(t, style_name(&map_), "Remote")
	testing.expect_value(t, host_transition(&map_), host)
}

// Sprites.

// Returns memory from `allocator`.
default_sprite_path :: proc(allocator := context.allocator) -> string {
	return testdata("test/fixtures/resources/sprite", allocator)
}

// Returns memory from `allocator`.
sprite_style :: proc(sprite_path: string, allocator := context.allocator) -> string {
	style := serde_json.object_from_iter(
		{
			{"version", u64(8)},
			{"sprite", sprite_path},
			{"sources", serde_json.Object{}},
			{"layers", serde_json.Array{}},
		},
		context.temp_allocator,
	)
	return serde_json.to_string(style, allocator)
}

// What a `successful_response` captures.
Successful_Response_Env :: struct {
	t:           ^testing.T, // Borrowed: valid until the test ends.
	extension:   string, // A constant.
	sprite_path: string, // Owned.
	pixel_ratio: f32,
	allocator:   runtime.Allocator,
}

// Copies `sprite_path`. A request for another URL fails the test `t`.
successful_response :: proc(t: ^testing.T, extension: string, sprite_path: string, pixel_ratio: f32) -> Respond {
	env := Successful_Response_Env {
		t           = t,
		extension   = extension,
		sprite_path = strings.clone(sprite_path),
		pixel_ratio = pixel_ratio,
		allocator   = context.allocator,
	}
	return support.closure_create(env, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
		env := (^Successful_Response_Env)(env)
		suffix := "@2x" if env.pixel_ratio == 2.0 else ""
		url := strings.concatenate({env.sprite_path, suffix, env.extension}, context.temp_allocator)
		testing.expect_value(env.t, resource.url, url)
		data, err := os.read_entire_file(resource.url, context.allocator)
		fmt.assertf(err == nil, "%s: %v", resource.url, err)
		defer delete(data)
		return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(data)))
	}, proc(env: ^Successful_Response_Env) {
		delete(env.sprite_path, env.allocator)
	})
}

failed_sprite_response :: proc() -> Response {
	return response_error(resource_error_make(.Other, "Failed by the test case"))
}

corrupt_sprite_response :: proc() -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)string("CORRUPT"))))
}

// Loads a style whose sprite is at `sprite_path`, and runs the loop until
// the sprite loads or fails. Returns the map and that event.
//
// Takes ownership of `file_source`, a strong reference. Free the map with
// `map_destroy` and the event with `map_event_destroy`.
load_sprite :: proc(
	file_source: ^Stub_File_Source,
	sprite_path: string,
	pixel_ratio: f32,
	run_loop: ^Queue(struct {}),
) -> (
	map_: Map,
	event: Map_Event,
) {
	options := MAP_OPTIONS_DEFAULT
	options.scale_factor = f64(pixel_ratio)
	map_ = map_over(file_source, options)
	map_set_reports_waker(&map_, support.arc_closure_create(queue_clone(run_loop), proc(env: rawptr) {
				queue_stop((^Queue(struct {}))(env))
			}, queue_destroy))
	style := sprite_style(sprite_path)
	defer delete(style)
	map_load_style_json(&map_, style)
	for {
		found := false
		events := map_drain_events(&map_)
		for &drained in events {
			ends := false
			#partial switch _ in drained {
			case Map_Event_Sprite_Loaded, Map_Event_Sprite_Error:
				ends = true
			}
			if ends && !found {
				event = drained
				found = true
			} else {
				map_event_destroy(&drained)
			}
		}
		delete(events, context.allocator)
		if found {
			return map_, event
		}
		state: struct{}
		queue_run(run_loop, &state)
	}
}

// A sprite loads its images, at the map's pixel ratio, and the style
// loads with it.
@(test)
map__tests__style_loader__a_sprite_loads_its_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		sprite_path: string,
		pixel_ratio: f32,
		images:      int,
	}
	default_sprite := default_sprite_path()
	defer delete(default_sprite)
	versatiles := testdata("test/fixtures/resources/versatiles-sprite/sprite")
	defer delete(versatiles)
	for case_ in ([3]Case{{default_sprite, 1.0, 418}, {versatiles, 1.0, 112}, {versatiles, 2.0, 112}}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
		stub_file_source_set_response(
			file_source,
			.Sprite_Image,
			successful_response(t, ".png", case_.sprite_path, case_.pixel_ratio),
		)
		stub_file_source_set_response(
			file_source,
			.Sprite_JSON,
			successful_response(t, ".json", case_.sprite_path, case_.pixel_ratio),
		)

		map_, event := load_sprite(file_source, case_.sprite_path, case_.pixel_ratio, &run_loop)
		defer map_destroy(&map_)
		defer map_event_destroy(&event)
		loaded, ok := event.(Map_Event_Sprite_Loaded)
		testing.expectf(t, ok && loaded.sprite != nil, "%v", event)
		images := len(style_of_map(&map_).images.image_list)
		testing.expectf(
			t,
			images == case_.images,
			"%s at %v: %v images, not %v",
			case_.sprite_path,
			case_.pixel_ratio,
			images,
			case_.images,
		)
		testing.expect(t, map_style_loaded(&map_))
	}
}

// The message of the sprite error that loading the default sprite with
// these responses ends in, in temp memory. Takes ownership of `image` and
// `json_`.
sprite_error :: proc(t: ^testing.T, image, json_: Respond, loc := #caller_location) -> string {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Sprite_Image, image)
	stub_file_source_set_response(file_source, .Sprite_JSON, json_)
	sprite_path := default_sprite_path()
	defer delete(sprite_path)
	map_, event := load_sprite(file_source, sprite_path, 1.0, &run_loop)
	defer map_destroy(&map_)
	defer map_event_destroy(&event)
	failed, ok := event.(Map_Event_Sprite_Error)
	if !ok || failed.sprite == nil {
		testing.fail_now(t, fmt.tprintf("%v", event), loc)
	}
	error := failed.error
	// A failed sprite stops failing still images only with the next style
	// that loads: JSON that is none leaves the style, and its error.
	testing.expect(t, mln_style.error_equal(error, map_.loader.last_error), loc = loc)
	map_load_style_json(&map_, "[]")
	testing.expect(t, mln_style.error_equal(error, map_.loader.last_error), loc = loc)
	return strings.clone(error.message, context.temp_allocator)
}

// A sprite whose image or JSON fails to load or to parse fails with the
// reason.
@(test)
map__tests__style_loader__a_sprite_that_fails_to_load_or_parse_reports_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	image :: proc(t: ^testing.T) -> Respond {
		sprite_path := default_sprite_path()
		defer delete(sprite_path)
		return successful_response(t, ".png", sprite_path, 1.0)
	}
	json_ :: proc(t: ^testing.T) -> Respond {
		sprite_path := default_sprite_path()
		defer delete(sprite_path)
		return successful_response(t, ".json", sprite_path, 1.0)
	}
	failed :: proc() -> Respond {return respond_with(failed_sprite_response)}
	corrupt :: proc() -> Respond {return respond_with(corrupt_sprite_response)}
	testing.expect_value(t, sprite_error(t, image(t), failed()), "Failed by the test case")
	testing.expect_value(t, sprite_error(t, failed(), json_(t)), "Failed by the test case")
	// serde_json's message, after the parser's prefix.
	error := sprite_error(t, image(t), corrupt())
	testing.expect(t, strings.has_prefix(error, "Failed to parse JSON: "), error)
	// The image decoder's message depends on the platform.
	sprite_error(t, corrupt(), json_(t))
}

// A sprite whose requests get no answer stays requested, and the style
// doesn't load.
@(test)
map__tests__style_loader__a_sprite_without_answers_keeps_the_style_loading :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A responder that stops `run_loop` and answers nothing.
	end :: proc(run_loop: ^Queue(struct {})) -> Respond {
		return support.closure_create(queue_clone(run_loop), proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				queue_stop((^Queue(struct {}))(env))
				return nil
			}, queue_destroy)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Sprite_Image, end(&run_loop))
	stub_file_source_set_response(file_source, .Sprite_JSON, end(&run_loop))

	map_ := map_over(file_source, MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)
	sprite_path := default_sprite_path()
	defer delete(sprite_path)
	style := sprite_style(sprite_path)
	defer delete(style)
	map_load_style_json(&map_, style)
	state: struct{}
	queue_run(&run_loop, &state)
	events := map_drain_events(&map_)
	defer events_destroy(events)
	requested, loaded := false, false
	for &event in events {
		#partial switch e in event {
		case Map_Event_Sprite_Requested:
			requested ||= e.sprite != nil
		case Map_Event_Sprite_Loaded:
			loaded = true
		}
	}
	testing.expectf(t, requested, "%v", events)
	testing.expect(t, !loaded, "Should never be called")
	testing.expect(t, !map_style_loaded(&map_))
}

@(test)
map__tests__style_loader__a_style_without_a_sprite_loads_an_empty_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, _run_loop := map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	map_load_style_json(&map_, REMOTE)
	events := map_drain_events(&map_)
	defer events_destroy(events)
	loaded := false
	for &event in events {
		if e, ok := event.(Map_Event_Sprite_Loaded); ok {
			loaded ||= e.sprite == nil
		}
	}
	testing.expectf(t, loaded, "%v", events)
	testing.expect(t, map_style_loaded(&map_))
}

// Edits of the loaded document.

DOTS :: `{"id":"dots","type":"circle","source":"points"}`

@(test)
map__tests__style_loader__edits_fail_while_the_style_is_not_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	not_loaded :: proc(t: ^testing.T, result: mln_style.Error, loc := #caller_location) {
		error := expect_err(t, result, "the edit should fail", loc)
		testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State, loc = loc)
		testing.expect_value(t, error.message, "style is not loaded", loc = loc)
	}

	map_, _run_loop := map_with_style_response(respond_never())
	defer map_destroy(&map_)
	defer queue_destroy(&_run_loop)
	testing.expect(t, !map_.loader.document_loaded)
	not_loaded(t, edit_loaded_style(&map_, proc(style: ^mln_style.Style) -> mln_style.Error {
			return mln_style.style_add_layer_json(style, DOTS, nil)
		}))
	not_loaded(t, edit_loaded_style(&map_, proc(style: ^mln_style.Style) -> mln_style.Error {
			return mln_style.style_set_layer_property_json(style, "dots", "circle-radius", "4")
		}))
	not_loaded(t, edit_loaded_style(&map_, proc(style: ^mln_style.Style) -> mln_style.Error {
			return mln_style.style_set_root_property_json(style, "light", `{"intensity":0.5}`)
		}))
	not_loaded(t, edit_loaded_style(&map_, proc(style: ^mln_style.Style) -> mln_style.Error {
			return mln_style.style_set_global_state_property_json(style, "theme", "true")
		}))
	style := style_of_map(&map_)
	layers := mln_style.style_layers(style)
	_, has_layers := mln_style.style_layers_next(&layers)
	testing.expect(t, mln_style.source_list_is_empty(style.sources) && !has_layers)
}

@(test)
map__tests__style_loader__edits_fail_during_a_url_load_and_the_old_version_stays_published :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The style of the reader's latest update: a new strong reference.
	published_style :: proc(
		t: ^testing.T,
		reader: ^Update_Reader,
		loc := #caller_location,
	) -> ^mln_style.Shared_Style {
		update, ok := update_reader_latest(reader)
		if !ok {
			testing.fail_now(t, "an update", loc)
		}
		defer update_destroy(&update)
		return support.arc_clone(update.parameters.style)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Style, respond_remote())
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_over(support.arc_clone(file_source), options)
	defer map_destroy(&map_)
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	map_load_style_json(&map_, `{"version": 8, "name": "Local", "sources": {}, "layers": []}`)
	published := published_style(t, &reader)
	defer support.arc_release(published)
	local := support.arc_clone(map_.style)
	defer support.arc_release(local)

	map_load_style_url(&map_, "http://some-url")
	testing.expect(t, !map_.loader.document_loaded)
	error := expect_err(t, add_paper(&map_), "the edit should fail")
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State)
	// The version from before the load stays, and stays published.
	testing.expect(t, local == map_.style)
	testing.expect(t, local == published)
	latest := published_style(t, &reader)
	defer support.arc_release(latest)
	testing.expect(t, published == latest)

	stub_file_source_respond_to_all(file_source)
	run_once(&run_loop)
	finish_style_jobs(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Remote")
	unwrap(t, add_paper(&map_))
}

FIRST :: `{"version": 8, "name": "First", "sources": {}, "layers": []}`
SECOND :: `{"version": 8, "name": "Second", "sources": {}, "layers": []}`

// An older response whose background parse finishes after a newer response
// does not overwrite or preempt the newer response.
@(test)
map__tests__style_loader__a_late_parse_of_an_older_response_does_not_overwrite_a_newer_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		// Response #1 finishes parsing after response #2 has already applied.
		map_, pool_ := map_on_local_pool()
		defer map_destroy(&map_)
		defer pool_destroy(&pool_)
		map_load_style_url(&map_, "http://some-url")
		style_loader_push_style_response(&map_.loader, style_response(FIRST))
		map_process_events(&map_)
		pool_run_all(&pool_)
		late_first := style_loader_take_replies(&map_.loader)
		defer delete(late_first, context.allocator)
		testing.expect_value(t, len(late_first), 1)

		style_loader_push_style_response(&map_.loader, style_response(SECOND))
		map_process_events(&map_)
		pool_run_all(&pool_)
		discard_events(&map_)
		testing.expect(t, map_.loader.document_loaded)
		testing.expect_value(t, style_name(&map_), "Second")

		for reply in late_first {
			style_loader_push_reply(&map_.loader, reply)
		}
		expect_no_events(t, &map_)
		testing.expect_value(t, style_name(&map_), "Second")
	}

	// Response #2 arrives while response #1 is still queued; response #1's
	// parse finishes first and is discarded rather than applying before #2.
	map_, pool_ := map_on_local_pool()
	defer map_destroy(&map_)
	defer pool_destroy(&pool_)
	map_load_style_url(&map_, "http://some-url")
	style_loader_push_style_response(&map_.loader, style_response(FIRST))
	map_process_events(&map_)
	style_loader_push_style_response(&map_.loader, style_response(SECOND))
	discard_events(&map_)

	_ = pool_run_until(&pool_, proc() -> bool {return true})
	expect_no_events(t, &map_)
	testing.expect(t, !map_.loader.document_loaded)

	pool_run_all(&pool_)
	map_process_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Second")
}

// Starting a JSON load or another URL load while a URL style is parsing
// discards the in-flight parse.
@(test)
map__tests__style_loader__a_new_load_discards_an_in_flight_url_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		// A JSON load discards an in-flight URL parse.
		map_, pool_ := map_on_local_pool()
		defer map_destroy(&map_)
		defer pool_destroy(&pool_)
		map_load_style_url(&map_, "http://first")
		style_loader_push_style_response(&map_.loader, style_response(FIRST))
		map_process_events(&map_)
		testing.expect(t, !map_.loader.document_loaded)

		map_load_style_json(&map_, SECOND)
		discard_events(&map_)
		testing.expect(t, map_.loader.document_loaded)
		testing.expect_value(t, style_name(&map_), "Second")
		testing.expect_value(t, map_.loader.url, nil)

		pool_run_all(&pool_)
		expect_no_events(t, &map_)
		testing.expect_value(t, style_name(&map_), "Second")
		testing.expect_value(t, map_.loader.url, nil)
	}

	// A newer URL load discards the earlier URL's in-flight parse.
	map_, pool_ := map_on_local_pool()
	defer map_destroy(&map_)
	defer pool_destroy(&pool_)
	map_load_style_url(&map_, "http://first")
	style_loader_push_style_response(&map_.loader, style_response(FIRST))
	map_process_events(&map_)

	map_load_style_url(&map_, "http://second")
	discard_events(&map_)

	pool_run_all(&pool_)
	expect_no_events(t, &map_)
	testing.expect(t, !map_.loader.document_loaded)
	testing.expect(t, style_name(&map_) != "First")

	style_loader_push_style_response(&map_.loader, style_response(SECOND))
	map_process_events(&map_)
	pool_run_all(&pool_)
	map_process_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "Second")
	testing.expect_value(t, map_.loader.url, Maybe(string)("http://second"))
}

// Editing an already-loaded style while a revalidation response is parsing
// prevents the stale revalidation from replacing the edited style.
@(test)
map__tests__style_loader__editing_a_loaded_style_discards_an_in_flight_revalidation_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_, pool_ := map_on_local_pool()
	defer map_destroy(&map_)
	defer pool_destroy(&pool_)
	map_load_style_url(&map_, "http://some-url")
	style_loader_push_style_response(&map_.loader, style_response(FIRST))
	map_process_events(&map_)
	pool_run_all(&pool_)
	discard_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testing.expect_value(t, style_name(&map_), "First")

	// Revalidation arrives before the edit and queues its parse on the pool.
	style_loader_push_style_response(&map_.loader, style_response(SECOND))
	discard_events(&map_)

	// The style is edited while the revalidation is still parsing.
	unwrap(t, add_paper(&map_))
	discard_events(&map_)

	pool_run_all(&pool_)
	expect_no_events(t, &map_)
	testing.expect_value(t, style_name(&map_), "First")
	testing.expect(t, mln_style.style_layer(style_of_map(&map_), "paper") != nil)
}
