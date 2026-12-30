#+test
#+private file
package mln_engine

import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The fixture drives a store as the tile store does: tiles hold resources,
// the inbox brings the stub file source's answers and `Job_Resource` replies
// from `Jobs`, and the store takes them in.

// A layer type that decodes a UTF-8 file into layout + draw buffers,
// supporting `kind` recorded alongside `url` and `img:<premul|straight>` to
// queue an embedded PNG for host decoding.
Text_Layer :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	decoded_mutex:         sync.Mutex,
	decoded:               [dynamic]Text_Layer_Decoded, // guarded by decoded_mutex. Owned; URLs from the block's allocator.
	png_bytes:             [dynamic]u8, // Owned.
}

// What a `Text_Layer` decoded: a kind and a URL.
Text_Layer_Decoded :: struct {
	kind: u32,
	url:  string, // Owned.
}

@(rodata)
text_layer_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = text_layer_create_instance,
	decode_resource = text_layer_decode_resource,
}

text_layer_destroy :: proc(self: ^Text_Layer) {
	for entry in self.decoded {
		delete(entry.url, self.allocator)
	}
	delete(self.decoded)
	delete(self.png_bytes)
}

No_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	allocator:              runtime.Allocator,
}

@(rodata)
no_instance_vtable := Dynamic_Layer_Instance_VTable {
	destroy = proc(instance: ^Dynamic_Layer_Instance) {
		self := container_of(instance, No_Instance, "dynamic_layer_instance")
		free(self, self.allocator)
	},
}

text_layer_create_instance :: proc(
	_: ^Dynamic_Layer_Handler,
	_: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	self := new_clone(No_Instance{{&no_instance_vtable}, allocator}, allocator)
	return &self.dynamic_layer_instance
}

text_layer_decode_resource :: proc(
	handler: ^Dynamic_Layer_Handler,
	kind: u32,
	url_: string,
	bytes_: []u8,
	out: ^Resource_Decode_Builder,
) -> mln_style.Error {
	self := container_of(handler, Text_Layer, "dynamic_layer_handler")
	if sync.mutex_guard(&self.decoded_mutex) {
		append(&self.decoded, Text_Layer_Decoded{kind, strings.clone(url_, self.allocator)})
	}
	if _, ok := support.utf8_validate(bytes_); !ok {
		return mln_style.error_failed("not UTF-8")
	}
	text := string(bytes_)
	if strings.has_prefix(text, "img:") {
		alpha := text[len("img:"):]
		resource_decode_builder_add_buffer(out, transmute([]u8)alpha)
		resource_decode_builder_add_encoded_image(out, self.png_bytes[:], alpha == "premul")
		return nil
	}
	resource_decode_builder_set_layout(out, transmute([]u8)fmt.tprintf("layout:%d:%s", kind, text))
	resource_decode_builder_add_buffer(out, transmute([]u8)fmt.tprintf("%d:%s", kind, text))
	resource_decode_builder_add_buffer(out, bytes_)
	return nil
}

// Encodes a 1x1 RGBA8 PNG with pixel `(200, 100, 50, 128)` so premultiplied vs
// straight alpha decoding is visibly distinguishable.
//
// `encode_png` takes a premultiplied image, and none unpremultiplies to this
// pixel, so these are the bytes of such a file: its header, the zlib-compressed
// row of filter 0 and the pixel, and the end.
sample_png :: proc(allocator := context.allocator) -> [dynamic]u8 {
	file: string =
		"\x89PNG\r\n\x1a\n" +
		"\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89" +
		"\x00\x00\x00\x0dIDAT\x78\xda\x63\x38\x91\x62\xd4\x00\x00\x05\x35\x01\xdf\xac\x3c\xf1\xcb" +
		"\x00\x00\x00\x00IEND\xae\x42\x60\x82"
	return slice.clone_to_dynamic(transmute([]u8)file, allocator)
}

// A layer type named `name`, a constant, and its handler. The caller owns both:
// release them with `support.arc_release`.
layer_type :: proc(t: ^testing.T, name: string) -> (^Dynamic_Layer_Type, ^Text_Layer) {
	properties := make([dynamic]mln_style.Dynamic_Property_Desc)
	append(
		&properties,
		mln_style.Dynamic_Property_Desc {
			name = strings.clone("model"),
			scope = .Layout,
			data_driven = true,
			default = strings.clone(""),
			attribute = nil,
			paint_lays_out = false,
			resource = mln_style.Resource_Spec{usage = {.Draw}, kind = 0},
			transitions = false,
		},
	)
	style_, err := mln_style.dynamic_style_layer_type_create(
		{
			info = mln_style.Layer_Type_Info{name = name, source = .Geometry, from_json = true},
			properties = properties,
			reports_content_elevation = false,
		},
	)
	testing.expect(t, err == nil)
	handler := support.arc_create(
		Text_Layer{decoded = make([dynamic]Text_Layer_Decoded), png_bytes = sample_png()},
		text_layer_destroy,
	)
	handler.dynamic_layer_handler = {&handler.arc, &text_layer_vtable}
	shared := dynamic_layer_handler_retain(&handler.dynamic_layer_handler)
	return dynamic_layer_type_create(Dynamic_Layer_Config{style = style_}, shared), handler
}

// The caller owns the response.
data :: proc(bytes_: []u8) -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_)))
}

// The caller owns the response.
failure :: proc(reason: Reason) -> Response {
	return response_error(resource_error_make(reason, "failed"))
}

// Borrows `url_`, a constant, so there is nothing to free.
resource_ref :: proc(kind: u32, url_: string, origin: mln_style.Url_Origin) -> Draw_Resource_Ref {
	return {kind = kind, url = url_, origin = origin}
}

// Borrows `url_`, a constant, so there is nothing to free.
url :: proc(url_: string, origin: mln_style.Url_Origin) -> Draw_Resource_Ref {
	return resource_ref(0, url_, origin)
}

// A new strong reference, or nil.
decoded :: proc(resources: ^Held_Resources, index: int) -> ^Decoded_Resource {
	resource := held_resources_get(resources, index)
	if resource == nil {
		return nil
	}
	_, value, _ := layer_resource_loaded(resource)
	return value
}

// In temp memory.
metadata_text :: proc(resources: ^Held_Resources, index: int) -> Maybe(string) {
	value := decoded(resources, index)
	if value == nil {
		return nil
	}
	defer support.arc_release(value)
	if len(value.buffers) == 0 {
		return nil
	}
	bytes_ := value.buffers[0].bytes[:]
	if _, ok := support.utf8_validate(bytes_); !ok {
		return nil
	}
	return strings.clone(string(bytes_), context.temp_allocator)
}

// What a fixture's file source answers for a URL, from any thread.
Fixture_Answer :: support.Closure(proc(env: rawptr, url_: string) -> (body: string, err: Maybe(Reason)))

// The URLs a fixture's file source was asked for, in order.
Fixture_Requests :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	requests:  [dynamic]string, // guarded by mutex. Owned; URLs from the block's allocator.
}

Fixture :: struct {
	store:       Layer_Resource_Store, // Owned.
	inbox:       Inbox, // Owned.
	file_source: ^Stub_File_Source, // Strong.
	pool:        Pool, // Owned.
	jobs:        Jobs, // Owned.
	// The URLs the file source was asked for, in order.
	requests:    ^Fixture_Requests, // Strong.
}

// What the response closure of `fixture_make` captures.
Fixture_Respond_Env :: struct {
	recorded: ^Fixture_Requests, // Strong.
	answer:   Fixture_Answer, // Owned.
}

fixture_respond :: proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
	self := (^Fixture_Respond_Env)(env)
	if sync.mutex_guard(&self.recorded.mutex) {
		append(&self.recorded.requests, strings.clone(resource.url, self.recorded.allocator))
	}
	body, err := self.answer.call(self.answer.env, resource.url)
	if reason, failed := err.?; failed {
		return failure(reason)
	}
	return data(transmute([]u8)body)
}

// A store whose file source answers each URL with its body, or with
// the error `reason` for one whose `err` isn't nil, once the test asks. Takes
// ownership of `answer`. Free it with `fixture_destroy`.
fixture_make :: proc(answer: Fixture_Answer) -> Fixture {
	file_source := stub_file_source_create(.Manual)
	requests := support.arc_create(Fixture_Requests{requests = make([dynamic]string)}, proc(self: ^Fixture_Requests) {
		for request in self.requests {
			delete(request, self.allocator)
		}
		delete(self.requests)
	})
	recorded := support.arc_clone(requests)
	stub_file_source_set_response(
		file_source,
		.Plugin,
		support.closure_create(
			Fixture_Respond_Env{recorded, answer},
			fixture_respond,
			proc(self: ^Fixture_Respond_Env) {
				support.arc_release(self.recorded)
				support.closure_destroy(&self.answer)
			},
		),
	)
	pool := pool_local()
	inbox := inbox_make(support.arc_closure_from_proc(proc(_: rawptr) {}))
	jobs := jobs_make(inline_workers_create(), &inbox.sender)
	return {
		store = layer_resource_store_default(),
		inbox = inbox,
		file_source = file_source,
		pool = pool,
		jobs = jobs,
		requests = requests,
	}
}

fixture_destroy :: proc(self: ^Fixture) {
	layer_resource_store_destroy(&self.store)
	inbox_destroy(&self.inbox)
	support.arc_release(self.file_source)
	pool_destroy(&self.pool)
	jobs_destroy(&self.jobs)
	support.arc_release(self.requests)
	self^ = {}
}

// The caller owns the resources.
fixture_hold :: proc(self: ^Fixture, layer_type_: ^Dynamic_Layer_Type, refs: []Draw_Resource_Ref) -> Held_Resources {
	cx := fixture_load_cx(self)
	return layer_resource_store_hold(&self.store, layer_type_, refs, &cx)
}

// Borrowed: valid while `self` stays where it is.
fixture_load_cx :: proc(self: ^Fixture) -> Load_Cx {
	return {file_source = &self.file_source.file_source, inbox = &self.inbox.sender}
}

// Answers waiting loads, drives `Job_Resource` workers, and takes in replies
// until no more work is pending.
fixture_settle :: proc(self: ^Fixture) {
	for _ in 0 ..< 16 {
		stub_file_source_respond_to_all(self.file_source)
		pool_run_all(&self.pool)
		progressed := false
		for {
			event := inbox_next(&self.inbox) or_break
			defer tile_event_destroy(&event)
			progressed = true
			#partial switch &e in event {
			case Tile_Event_Layer_Resource:
				result := e.result
				e.result = {}
				layer_resource_store_take_response(&self.store, e.url, e.id, result)
			case Tile_Event_Reply:
				if job_id, is_resource := e.id.(u64); is_resource {
					body := e.body
					e.body = {}
					if result, ok := jobs_decode(&self.jobs, e.lane, body); ok {
						layer_resource_store_take_decoded(&self.store, job_id, result)
					}
				}
			case Tile_Workers_Lane:
				layer_resource_store_lane_lost(&self.store, e)
			case:
			}
		}
		layer_resource_store_drive(&self.store, &self.jobs, &self.inbox.sender)
		pool_run_all(&self.pool)
		if !progressed && queue.len(self.store.queued_decodes) == 0 && len(self.store.in_flight_jobs) == 0 {
			break
		}
	}
	layer_resource_store_sweep(&self.store)
}

// A copy of the URLs, in temp memory.
fixture_requests :: proc(self: ^Fixture) -> []string {
	sync.mutex_guard(&self.requests.mutex)
	requests := make([dynamic]string, context.temp_allocator)
	for request in self.requests.requests {
		append(&requests, strings.clone(request, context.temp_allocator))
	}
	return requests[:]
}

// Answers every URL with `$BODY`.
always :: proc($BODY: string) -> Fixture_Answer {
	return {call = proc(_: rawptr, _: string) -> (body: string, err: Maybe(Reason)) {return BODY, nil}}
}

// Answers every URL with `Not_Found`.
always_not_found :: proc() -> Fixture_Answer {
	return {call = proc(_: rawptr, _: string) -> (body: string, err: Maybe(Reason)) {return "", Reason.Not_Found}}
}

// What an answer reads, and its test sets meanwhile.
Flag :: struct {
	using arc: support.Arc,
	value:     bool, // atomic
}

// An answer by `call`, whose `env` is a reference to `flag`. The fixture it is
// given to owns it.
with_flag :: proc(
	flag: ^Flag,
	call: proc(env: rawptr, url_: string) -> (body: string, err: Maybe(Reason)),
) -> Fixture_Answer {
	return support.closure_create(support.arc_clone(flag), call, proc(env: ^^Flag) {support.arc_release(env^)})
}

expect_requests :: proc(t: ^testing.T, fixture: ^Fixture, expected: []string, message := "", loc := #caller_location) {
	requests := fixture_requests(fixture)
	testing.expectf(t, slice.equal(requests, expected), "%s: %q, not %q", message, requests, expected, loc = loc)
}

expect_decoded :: proc(t: ^testing.T, handler: ^Text_Layer, expected: []Text_Layer_Decoded, loc := #caller_location) {
	sync.mutex_guard(&handler.decoded_mutex)
	testing.expectf(t, slice.equal(handler.decoded[:], expected), "%v, not %v", handler.decoded, expected, loc = loc)
}

decoded_len :: proc(handler: ^Text_Layer) -> int {
	sync.mutex_guard(&handler.decoded_mutex)
	return len(handler.decoded)
}

// The `retry` of the resource at `index` of `held`, if it failed.
failed_retry :: proc(held: ^Held_Resources, index: int) -> Maybe(bool) {
	resource := held_resources_get(held, index)
	if resource == nil {
		return nil
	}
	state := layer_resource_state(resource)
	defer resource_state_destroy(&state)
	if failed, ok := state.(Resource_State_Failed); ok {
		return failed.retry
	}
	return nil
}

// A strong reference to a registry with `layer_type_`. Takes ownership of
// `layer_type_`.
registry_of :: proc(t: ^testing.T, layer_type_: ^Dynamic_Layer_Type) -> ^Registry {
	builder := registry_builder_make()
	err := registry_builder_add_dynamic_layer_type(&builder, layer_type_)
	testing.expect(t, err == nil)
	return registry_builder_build(builder)
}

// A set of copies of `keys`.
wants_of :: proc(keys: ..^Layout_Resource_Key) -> mln_style.Sorted_Set(Layout_Resource_Key) {
	items := make([dynamic]Layout_Resource_Key, context.temp_allocator)
	for key in keys {
		append(&items, layout_resource_key_clone(key))
	}
	return mln_style.sorted_set_from_slice(
		items[:],
		proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
		layout_resource_key_cmp,
	)
}

// The layout resource of `key`, borrowed, or nil for one that failed.
resolved_resource :: proc(
	t: ^testing.T,
	resolved: ^Resolved_Layer_Resources,
	key: ^Layout_Resource_Key,
	loc := #caller_location,
) -> ^Layout_Resource {
	resource, found := mln_style.sorted_map_get(&resolved.resources, key^)
	if !testing.expect(t, found, "the resolve settled the key", loc = loc) {
		return nil
	}
	return resource^
}

events_destroy :: proc(events: ^[dynamic]Renderer_Event) {
	support.destroy_all(events[:], renderer_event_destroy)
	delete(events^)
	events^ = nil
}

// Whether the store has no events, which it takes.
reported_nothing :: proc(store: ^Layer_Resource_Store) -> bool {
	events := take_all(&store.events)
	defer events_destroy(&events)
	return len(events) == 0
}

@(test)
tile_store__layer_resources__tests__tiles_share_one_load_and_one_decode_per_layer_type_and_kind :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	models, models_handler := layer_type(t, "test:share-models")
	defer support.arc_release(models)
	defer support.arc_release(models_handler)
	labels, labels_handler := layer_type(t, "test:share-labels")
	defer support.arc_release(labels)
	defer support.arc_release(labels_handler)
	fixture := fixture_make(always("car"))
	defer fixture_destroy(&fixture)
	car_0 := resource_ref(0, "https://example.com/car.glb", .Style)
	car_1 := resource_ref(1, "https://example.com/car.glb", .Style)

	tile_a := fixture_hold(&fixture, models, {car_0})
	defer held_resources_destroy(&tile_a)
	tile_b := fixture_hold(&fixture, models, {car_0})
	defer held_resources_destroy(&tile_b)
	tile_kind_1 := fixture_hold(&fixture, models, {car_1})
	defer held_resources_destroy(&tile_kind_1)
	tile_c := fixture_hold(&fixture, labels, {car_0})
	defer held_resources_destroy(&tile_c)
	testing.expect(
		t,
		held_resources_get(&tile_a, 0) == held_resources_get(&tile_b, 0),
		"one resource per layer type, kind, and URL",
	)
	testing.expect(
		t,
		held_resources_get(&tile_a, 0) != held_resources_get(&tile_kind_1, 0),
		"distinct kinds decode separately",
	)
	testing.expect(t, !held_resources_are_settled(&tile_a))
	fixture_settle(&fixture)

	expect_requests(t, &fixture, {"https://example.com/car.glb"}, "one network load per URL")
	expect_decoded(t, models_handler, {{0, "https://example.com/car.glb"}, {1, "https://example.com/car.glb"}})
	expect_decoded(t, labels_handler, {{0, "https://example.com/car.glb"}})
	testing.expect_value(t, metadata_text(&tile_a, 0), Maybe(string)("0:car"))
	testing.expect_value(t, metadata_text(&tile_b, 0), Maybe(string)("0:car"))
	testing.expect_value(t, metadata_text(&tile_kind_1, 0), Maybe(string)("1:car"))
	testing.expect_value(t, metadata_text(&tile_c, 0), Maybe(string)("0:car"))
}

@(test)
tile_store__layer_resources__tests__a_failed_file_settles_and_loads_again_only_when_a_retry_may_work :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:failures")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make({
		call = proc(_: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
			switch url_ {
			case "https://example.com/down.glb":
				return "", Reason.Connection
			case "https://example.com/missing.glb":
				return "", Reason.Not_Found
			}
			return "model", nil
		},
	})
	defer fixture_destroy(&fixture)
	Case :: struct {
		url:   string,
		retry: bool,
	}
	cases := [?]Case{{"https://example.com/down.glb", true}, {"https://example.com/missing.glb", false}}
	urls: [len(cases)]Draw_Resource_Ref
	for case_, i in cases {
		urls[i] = url(case_.url, .Style)
	}
	held := fixture_hold(&fixture, layer_type_, urls[:])
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)
	testing.expect(t, held_resources_are_settled(&held), "a failure settles the tile")
	for case_, index in cases {
		testing.expectf(t, failed_retry(&held, index) == Maybe(bool)(case_.retry), "%s", case_.url)
	}
	testing.expect(t, decoded_len(handler) == 0, "nothing to decode")

	// A tile that asks for the files later loads only the one a retry may fix.
	later := fixture_hold(&fixture, layer_type_, urls[:])
	defer held_resources_destroy(&later)
	fixture_settle(&fixture)
	expect_requests(
		t,
		&fixture,
		{"https://example.com/down.glb", "https://example.com/missing.glb", "https://example.com/down.glb"},
	)
	held_resources_destroy(&held)
}

@(test)
tile_store__layer_resources__tests__a_file_that_fails_to_decode_settles_without_a_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:decode-failure")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("model"))
	defer fixture_destroy(&fixture)
	// Not UTF-8, which the layer type fails to decode.
	stub_file_source_set_response(fixture.file_source, .Plugin, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return data({0xff, 0xfe})},
	})
	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/bad.glb", .Style)})
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)
	expect_decoded(t, handler, {{0, "https://example.com/bad.glb"}})
	testing.expect_value(t, failed_retry(&held, 0), Maybe(bool)(false))
	testing.expect_value(t, metadata_text(&held, 0), nil)
}

@(test)
tile_store__layer_resources__tests__a_url_from_tile_data_cant_name_a_local_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:local-files")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("model"))
	defer fixture_destroy(&fixture)
	Case :: struct {
		url:   Draw_Resource_Ref,
		loads: bool,
	}
	cases := [?]Case {
		{url("file:///etc/passwd", .Tile_Data), false},
		{url("MBTILES:///data/tiles.mbtiles", .Tile_Data), false},
		{url("pmtiles:///data/tiles.pmtiles", .Tile_Data), false},
		{url("asset://car.glb", .Tile_Data), false},
		{url("asset://car.glb", .Style), true},
		// The style may name a local file, even one that tile data names too.
		{url("file:///style/car.glb", .Tile_Data), false},
		{url("file:///style/car.glb", .Style), true},
	}
	urls: [len(cases)]Draw_Resource_Ref
	for case_, i in cases {
		urls[i] = case_.url
	}
	held := fixture_hold(&fixture, layer_type_, urls[:])
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)
	for case_, index in cases {
		testing.expectf(t, (metadata_text(&held, index) != nil) == case_.loads, "%v", case_.url)
	}
	expect_requests(t, &fixture, {"asset://car.glb", "file:///style/car.glb"})
}

@(test)
tile_store__layer_resources__tests__a_layout_resource_key_from_tile_data_cant_name_a_local_file :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:layout-refused")
	defer support.arc_release(handler)
	registry_ := registry_of(t, layer_type_)
	defer support.arc_release(registry_)
	fixture := fixture_make(always("bbox"))
	defer fixture_destroy(&fixture)
	key := layout_resource_key_make("test:layout-refused", 0, "file:///etc/passwd", .Tile_Data)
	defer layout_resource_key_destroy(&key)
	wants := wants_of(&key)
	defer mln_style.sorted_set_destroy(&wants)

	wait := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait)
	load_cx := fixture_load_cx(&fixture)
	resolved, ok := layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &load_cx)
	defer resolved_layer_resources_destroy(&resolved)
	if !testing.expect(t, ok, "a refused key settles at once") {
		return
	}
	fixture_settle(&fixture)

	testing.expect(t, resolved_resource(t, &resolved, &key) == nil)
	testing.expect(t, !mln_style.sorted_set_contains(&resolved.failed, key))
	expect_requests(t, &fixture, {})
}

@(test)
tile_store__layer_resources__tests__a_load_that_no_tile_waits_for_anymore_is_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:cancel")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("model"))
	defer fixture_destroy(&fixture)
	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/car.glb", .Style)})
	held_resources_destroy(&held)
	layer_resource_store_sweep(&fixture.store)
	fixture_settle(&fixture)
	testing.expect(t, len(fixture_requests(&fixture)) == 0, "the file source answers no cancelled request")
	testing.expect(t, decoded_len(handler) == 0)
}

@(test)
tile_store__layer_resources__tests__host_image_decoding_supports_premultiplied_and_straight_alpha :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:images")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make({
		call = proc(_: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
			switch url_ {
			case "https://example.com/color":
				return "img:premul", nil
			case "https://example.com/normal":
				return "img:straight", nil
			}
			return "", Reason.Not_Found
		},
	})
	defer fixture_destroy(&fixture)

	held := fixture_hold(
		&fixture,
		layer_type_,
		{url("https://example.com/color", .Style), url("https://example.com/normal", .Style)},
	)
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)

	premul := decoded(&held, 0)
	if !testing.expect(t, premul != nil) || !testing.expect_value(t, len(premul.images), 1) {
		return
	}
	defer support.arc_release(premul)
	testing.expect_value(t, premul.images[0].width, 1)
	testing.expect_value(t, premul.images[0].height, 1)
	testing.expect_value(t, premul.images[0].premultiplied, true)
	// Alpha 128/255 roughly halves (200, 100, 50) -> (100, 50, 25).
	testing.expectf(t, slice.equal(premul.images[0].pixels[:], []u8{100, 50, 25, 128}), "%v", premul.images[0].pixels)

	straight := decoded(&held, 1)
	if !testing.expect(t, straight != nil) || !testing.expect_value(t, len(straight.images), 1) {
		return
	}
	defer support.arc_release(straight)
	testing.expect_value(t, straight.images[0].width, 1)
	testing.expect_value(t, straight.images[0].height, 1)
	testing.expect_value(t, straight.images[0].premultiplied, false)
	testing.expectf(
		t,
		slice.equal(straight.images[0].pixels[:], []u8{200, 100, 50, 128}),
		"%v",
		straight.images[0].pixels,
	)
}

@(test)
tile_store__layer_resources__tests__lane_lost_requeues_in_flight_resource_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:lane-lost")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("mesh"))
	defer fixture_destroy(&fixture)
	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/car.glb", .Style)})
	defer held_resources_destroy(&held)
	// Deliver network response and submit job without running the pool yet.
	stub_file_source_respond_to_all(fixture.file_source)
	for {
		event := inbox_next(&fixture.inbox) or_break
		defer tile_event_destroy(&event)
		if e, ok := &event.(Tile_Event_Layer_Resource); ok {
			result := e.result
			e.result = {}
			layer_resource_store_take_response(&fixture.store, e.url, e.id, result)
		}
	}
	layer_resource_store_drive(&fixture.store, &fixture.jobs, &fixture.inbox.sender)
	// Simulate the worker lane dying before answering.
	layer_resource_store_lane_lost(&fixture.store, Tile_Workers_Lane(0))
	fixture_settle(&fixture)
	testing.expect_value(t, metadata_text(&held, 0), Maybe(string)("0:mesh"))
	testing.expect(t, decoded_len(handler) != 0)
}

@(test)
tile_store__layer_resources__tests__style_authored_and_tile_derived_remote_resources_share_one_decode :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:shared-remote")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make({
		call = proc(_: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
			if url_ == "https://example.com/models/shared.glb" {
				return "verts", nil
			}
			return "", Reason.Not_Found
		},
	})
	defer fixture_destroy(&fixture)

	style_ok := fixture_hold(&fixture, layer_type_, {url("https://example.com/models/shared.glb", .Style)})
	defer held_resources_destroy(&style_ok)
	tile_ok := fixture_hold(&fixture, layer_type_, {url("https://example.com/models/shared.glb", .Tile_Data)})
	defer held_resources_destroy(&tile_ok)
	fixture_settle(&fixture)

	testing.expect(t, held_resources_get(&style_ok, 0) == held_resources_get(&tile_ok, 0))
	testing.expect_value(t, metadata_text(&style_ok, 0), Maybe(string)("0:verts"))
	testing.expect_value(t, metadata_text(&tile_ok, 0), Maybe(string)("0:verts"))
	testing.expect_value(t, len(fixture_requests(&fixture)), 1)
	testing.expect_value(t, decoded_len(handler), 1)
}

@(test)
tile_store__layer_resources__tests__retry_held_restarts_live_transient_failures :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:retry-held")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fail_transient := support.arc_create(Flag{value = true})
	defer support.arc_release(fail_transient)
	fixture := fixture_make(
		with_flag(fail_transient, proc(env: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
				if url_ != "https://example.com/down.glb" {
					return "", Reason.Not_Found
				}
				flag := (^^Flag)(env)^
				if sync.atomic_load_explicit(&flag.value, .Seq_Cst) {
					return "", Reason.Connection
				}
				return "recovered", nil
			}),
	)
	defer fixture_destroy(&fixture)

	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/down.glb", .Style)})
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)
	testing.expect(t, held_resources_are_settled(&held))
	testing.expect_value(t, failed_retry(&held, 0), Maybe(bool)(true))

	// Transient failure clears; retry_held restarts the held resource in place.
	sync.atomic_store_explicit(&fail_transient.value, false, .Seq_Cst)
	cx := fixture_load_cx(&fixture)
	layer_resource_store_retry_held(&fixture.store, &held, &cx)
	testing.expect(t, !held_resources_are_settled(&held))
	fixture_settle(&fixture)
	testing.expect_value(t, metadata_text(&held, 0), Maybe(string)("0:recovered"))
}

@(test)
tile_store__layer_resources__tests__resolve_delivers_layout_bytes_and_reports_recovery_after_failure :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:layout-resolve")
	defer support.arc_release(handler)
	registry_ := registry_of(t, layer_type_)
	defer support.arc_release(registry_)

	fail_first := support.arc_create(Flag{value = true})
	defer support.arc_release(fail_first)
	fixture := fixture_make(with_flag(fail_first, proc(env: rawptr, _: string) -> (body: string, err: Maybe(Reason)) {
			flag := (^^Flag)(env)^
			if sync.atomic_load_explicit(&flag.value, .Relaxed) {
				return "", Reason.Connection
			}
			return "bbox", nil
		}))
	defer fixture_destroy(&fixture)

	key := layout_resource_key_make("test:layout-resolve", 0, "https://example.com/a.glb", .Style)
	defer layout_resource_key_destroy(&key)
	wants := wants_of(&key)
	defer mln_style.sorted_set_destroy(&wants)
	cx := fixture_load_cx(&fixture)
	settled: bool

	// First wait fails with a retryable Connection error.
	wait := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait)
	_, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
	testing.expect(t, !settled)
	fixture_settle(&fixture)
	failed: Resolved_Layer_Resources
	failed, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
	defer resolved_layer_resources_destroy(&failed)
	if !testing.expect(t, settled, "settled after failure") {
		return
	}
	testing.expect(t, mln_style.sorted_set_contains(&failed.failed, key))
	testing.expect(t, resolved_resource(t, &failed, &key) == nil)

	// Now the server recovers; a new wait retries and marks `key` recovered.
	sync.atomic_store_explicit(&fail_first.value, false, .Relaxed)
	wait2 := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait2)
	_, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait2, registry_, &cx)
	testing.expect(t, !settled)
	fixture_settle(&fixture)
	recovered := layer_resource_store_take_recovered(&fixture.store)
	defer mln_style.sorted_set_destroy(&recovered)
	testing.expect(
		t,
		mln_style.sorted_set_contains(
			&recovered,
			Layer_Resource_Store_Failed_Layout{key.layer_type, key.kind, key.url},
		),
		"previously failed layout resource reported as recovered",
	)
	ok: Resolved_Layer_Resources
	ok, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait2, registry_, &cx)
	defer resolved_layer_resources_destroy(&ok)
	if !testing.expect(t, settled, "resolved after recovery") {
		return
	}
	testing.expect(t, mln_style.sorted_set_is_empty(&ok.failed))
	layout := resolved_resource(t, &ok, &key)
	if testing.expect(t, layout != nil, "layout resource") {
		testing.expect_value(t, string(layout.bytes[:]), "layout:0:bbox")
	}
	// `wait2` still holds the resource alive if sibling deps (glyphs/images) aren't ready yet.
	testing.expect(
		t,
		mln_style.sorted_map_contains_key(&wait2.held, key),
		"wait retains strong ref until Store_Context takes it",
	)
	layer_resource_store_sweep(&fixture.store)
	req_count := len(fixture_requests(&fixture))
	ok_again: Resolved_Layer_Resources
	ok_again, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait2, registry_, &cx)
	defer resolved_layer_resources_destroy(&ok_again)
	if !testing.expect(t, settled, "stays resolved across sibling waits") {
		return
	}
	testing.expect(t, resolved_resource(t, &ok_again, &key) != nil)
	testing.expect(t, len(fixture_requests(&fixture)) == req_count, "no re-fetch while wait holds the resource")

	// In-place wait retry: when a wait holds a transiently failed resource
	// alongside a settled sibling (e.g. while waiting on glyphs/images),
	// `layer_resource_wait_retry` restarts only the failed resource on the next
	// `layer_resource_store_resolve`.
	fail_once := support.arc_create(Flag{value = true})
	defer support.arc_release(fail_once)
	fixture2 := fixture_make(
		with_flag(fail_once, proc(env: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
				switch url_ {
				case "https://example.com/flaky.glb":
					flag := (^^Flag)(env)^
					if sync.atomic_load_explicit(&flag.value, .Relaxed) {
						return "", Reason.Connection
					}
					return "fixed", nil
				case "https://example.com/slow.glb":
					return "slow", nil
				}
				return "", Reason.Not_Found
			}),
	)
	defer fixture_destroy(&fixture2)
	flaky := layout_resource_key_make("test:layout-resolve", 0, "https://example.com/flaky.glb", .Style)
	defer layout_resource_key_destroy(&flaky)
	slow := layout_resource_key_make("test:layout-resolve", 0, "https://example.com/slow.glb", .Style)
	defer layout_resource_key_destroy(&slow)
	both := wants_of(&flaky, &slow)
	defer mln_style.sorted_set_destroy(&both)
	cx2 := fixture_load_cx(&fixture2)
	wait3 := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait3)
	_, settled = layer_resource_store_resolve(&fixture2.store, &both, &wait3, registry_, &cx2)
	testing.expect(t, !settled)
	fixture_settle(&fixture2)
	failed_both: Resolved_Layer_Resources
	failed_both, settled = layer_resource_store_resolve(&fixture2.store, &both, &wait3, registry_, &cx2)
	defer resolved_layer_resources_destroy(&failed_both)
	if !testing.expect(t, settled, "settled") {
		return
	}
	testing.expect(t, mln_style.sorted_set_contains(&failed_both.failed, flaky))
	testing.expect(t, resolved_resource(t, &failed_both, &slow) != nil)
	sync.atomic_store_explicit(&fail_once.value, false, .Relaxed)
	layer_resource_wait_retry(&wait3)
	_, settled = layer_resource_store_resolve(&fixture2.store, &both, &wait3, registry_, &cx2)
	testing.expect(t, !settled, "wait.retry() restarts the transiently failed resource in place")
	fixture_settle(&fixture2)
	recovered_both: Resolved_Layer_Resources
	recovered_both, settled = layer_resource_store_resolve(&fixture2.store, &both, &wait3, registry_, &cx2)
	defer resolved_layer_resources_destroy(&recovered_both)
	if !testing.expect(t, settled, "recovered") {
		return
	}
	testing.expect(t, mln_style.sorted_set_is_empty(&recovered_both.failed))
	fixed := resolved_resource(t, &recovered_both, &flaky)
	if testing.expect(t, fixed != nil) {
		testing.expect_value(t, string(fixed.bytes[:]), "layout:0:fixed")
	}
	sibling := resolved_resource(t, &recovered_both, &slow)
	if testing.expect(t, sibling != nil) {
		testing.expect_value(t, string(sibling.bytes[:]), "layout:0:slow")
	}
	testing.expect(
		t,
		slice.count(fixture_requests(&fixture2), "https://example.com/slow.glb") == 1,
		"loaded sibling is not re-fetched",
	)
}

@(test)
tile_store__layer_resources__tests__sweep_evicts_failed_layouts_once_holders_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:evict-failed-layout")
	defer support.arc_release(handler)
	registry_ := registry_of(t, layer_type_)
	defer support.arc_release(registry_)

	fixture := fixture_make(always_not_found())
	defer fixture_destroy(&fixture)
	key := layout_resource_key_make("test:evict-failed-layout", 0, "https://example.com/missing.glb", .Style)
	defer layout_resource_key_destroy(&key)
	wants := wants_of(&key)
	defer mln_style.sorted_set_destroy(&wants)
	cx := fixture_load_cx(&fixture)

	wait := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait)
	_, settled := layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
	testing.expect(t, !settled)
	fixture_settle(&fixture)
	failed: Resolved_Layer_Resources
	failed, settled = layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
	defer resolved_layer_resources_destroy(&failed)
	if !testing.expect(t, settled, "settled") {
		return
	}
	testing.expect(t, mln_style.sorted_set_contains(&failed.failed, key))
	testing.expect_value(t, len(fixture.store.failed_layouts), 1)

	// Sweeping while the holder is still alive keeps the failure bookkeeping.
	layer_resource_store_sweep(&fixture.store)
	testing.expect_value(t, len(fixture.store.failed_layouts), 1)

	// Dropping the last holder lets the sweep evict it.
	layer_resource_wait_destroy(&wait)
	layer_resource_store_sweep(&fixture.store)
	testing.expect(t, len(fixture.store.failed_layouts) == 0)
}

@(test)
tile_store__layer_resources__tests__permanent_failures_are_reported_again_on_new_still_requests :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:still-permanent-failure")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always_not_found())
	defer fixture_destroy(&fixture)
	cx := fixture_load_cx(&fixture)
	missing := url("https://example.com/404.glb", .Style)

	// Still request #1 fails with NotFound (retry = false) and emits one ResourceError.
	layer_resource_store_set_still_mode(&fixture.store, true, true)
	held := fixture_hold(&fixture, layer_type_, {missing})
	defer held_resources_destroy(&held)
	fixture_settle(&fixture)
	events_1 := take_all(&fixture.store.events)
	defer events_destroy(&events_1)
	if testing.expect_value(t, len(events_1), 1) {
		_, is_error := events_1[0].(Renderer_Event_Resource_Error)
		testing.expect(t, is_error)
	}
	testing.expect_value(t, len(fixture_requests(&fixture)), 1)

	// Same still request (new_request = false) does not duplicate the error.
	layer_resource_store_set_still_mode(&fixture.store, true, false)
	layer_resource_store_retry_held(&fixture.store, &held, &cx)
	testing.expect(t, reported_nothing(&fixture.store))

	// Continuous mode does not re-emit cached permanent errors.
	layer_resource_store_set_still_mode(&fixture.store, false, false)
	again := fixture_hold(&fixture, layer_type_, {missing})
	defer held_resources_destroy(&again)
	testing.expect(t, reported_nothing(&fixture.store))

	// Still request #2 reports the cached permanent failure once (without re-fetching).
	layer_resource_store_set_still_mode(&fixture.store, true, true)
	layer_resource_store_retry_held(&fixture.store, &held, &cx)
	other_tile := fixture_hold(&fixture, layer_type_, {missing})
	defer held_resources_destroy(&other_tile)
	events_2 := take_all(&fixture.store.events)
	defer events_destroy(&events_2)
	if testing.expect_value(t, len(events_2), 1) {
		_, is_error := events_2[0].(Renderer_Event_Resource_Error)
		testing.expect(t, is_error)
	}
	testing.expect(t, len(fixture_requests(&fixture)) == 1, "cached permanent failure is not re-fetched")
}

// Dropping the store cancels the loads it has in flight, as dropping each one's
// `Request` does.
@(test)
port__tile_store__layer_resources__destroying_the_store_cancels_its_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:store-dropped")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("model"))
	defer fixture_destroy(&fixture)
	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/car.glb", .Style)})
	defer held_resources_destroy(&held)
	layer_resource_store_destroy(&fixture.store)
	cancelled := stub_file_source_cancelled(fixture.file_source)
	defer stub_file_source_resources_destroy(&cancelled)
	if testing.expect_value(t, len(cancelled), 1) {
		testing.expect_value(t, cancelled[0].url, "https://example.com/car.glb")
	}
	stub_file_source_respond_to_all(fixture.file_source)
	testing.expect(t, len(fixture_requests(&fixture)) == 0, "the file source answers no cancelled request")
}

// Brings the store what the file source answered, and submits the decodes, whose
// replies wait in the inbox.
submit_decodes :: proc(fixture: ^Fixture) {
	stub_file_source_respond_to_all(fixture.file_source)
	for {
		event := inbox_next(&fixture.inbox) or_break
		defer tile_event_destroy(&event)
		if e, ok := &event.(Tile_Event_Layer_Resource); ok {
			result := e.result
			e.result = {}
			layer_resource_store_take_response(&fixture.store, e.url, e.id, result)
		}
	}
	layer_resource_store_drive(&fixture.store, &fixture.jobs, &fixture.inbox.sender)
}

// Losing a lane runs only its own decodes again, and a resource that goes while
// it decodes takes its job with it, whose reply then settles nothing.
@(test)
port__tile_store__layer_resources__a_decode_is_tied_to_its_lane_and_its_resource :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:decode-ties")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always("mesh"))
	defer fixture_destroy(&fixture)
	held := fixture_hold(&fixture, layer_type_, {url("https://example.com/car.glb", .Style)})
	defer held_resources_destroy(&held)
	submit_decodes(&fixture)
	testing.expect_value(t, len(fixture.store.in_flight_jobs), 1)
	layer_resource_store_lane_lost(&fixture.store, Tile_Workers_Lane(1))
	testing.expect_value(t, len(fixture.store.in_flight_jobs), 1)
	testing.expect_value(t, queue.len(fixture.store.queued_decodes), 0)

	held_resources_destroy(&held)
	layer_resource_store_sweep(&fixture.store)
	testing.expect_value(t, len(fixture.store.decodes), 0)
	testing.expect_value(t, len(fixture.store.in_flight_jobs), 0)
	testing.expect(t, !layer_resource_store_take_decoded(&fixture.store, 1, Decoded_Resource{}))
}

// Only the answer to the load under way applies, and of a request's answers only
// the first: a revalidation's `not_modified` isn't one.
@(test)
port__tile_store__layer_resources__the_first_answer_to_the_latest_load_applies :: proc(t: ^testing.T) {
	testkit.begin(t)
	Repeating :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
	}
	@(static, rodata)
	repeating_vtable := File_Source_VTable {
		load = proc(_: ^File_Source, _: ^Resource, responder: Responder) {
			responder := responder
			responder_send(&responder, response_not_modified())
			responder_send(&responder, data({1}))
			responder_send(&responder, data({2}))
			responder_destroy(&responder)
		},
		can_request = proc(_: ^File_Source, _: ^Resource) -> bool {return true},
	}
	layer_type_, handler := layer_type(t, "test:answers")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make(always(""))
	defer fixture_destroy(&fixture)
	repeating := support.arc_create(Repeating{})
	defer support.arc_release(repeating)
	repeating.file_source = {
		owner  = &repeating.arc,
		vtable = &repeating_vtable,
	}
	cx := Load_Cx{&repeating.file_source, &fixture.inbox.sender}
	held := layer_resource_store_hold(&fixture.store, layer_type_, {url("https://example.com/car.glb", .Style)}, &cx)
	defer held_resources_destroy(&held)
	answers := 0
	for {
		event := inbox_next(&fixture.inbox) or_break
		defer tile_event_destroy(&event)
		e, is_answer := &event.(Tile_Event_Layer_Resource)
		if !testing.expect(t, is_answer) do return
		answers += 1
		testing.expect(t, e.result.value != nil && slice.equal(e.result.value.bytes[:], []u8{1}), "the first bytes")
	}
	testing.expect_value(t, answers, 1)

	other := Load_Result {
		value = mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{3})),
	}
	testing.expect(t, !layer_resource_store_take_response(&fixture.store, "https://example.com/car.glb", 7, other))
	testing.expect_value(t, len(fixture.store.loads), 1)
	testing.expect_value(t, len(fixture.store.decodes), 0)
}

// A refused key keeps the resource it failed with while the tile waits, and
// reports it once for each still request; a layer type that the registry lacks
// settles as failed.
@(test)
port__tile_store__layer_resources__keys_that_never_load_settle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:never-loads")
	defer support.arc_release(handler)
	registry_ := registry_of(t, layer_type_)
	defer support.arc_release(registry_)
	fixture := fixture_make(always_not_found())
	defer fixture_destroy(&fixture)
	refused := layout_resource_key_make("test:never-loads", 0, "file:///etc/passwd", .Tile_Data)
	defer layout_resource_key_destroy(&refused)
	unknown := layout_resource_key_make("test:unknown", 0, "https://example.com/a.glb", .Style)
	defer layout_resource_key_destroy(&unknown)
	wants := wants_of(&refused, &unknown)
	defer mln_style.sorted_set_destroy(&wants)
	cx := fixture_load_cx(&fixture)
	wait := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait)

	layer_resource_store_set_still_mode(&fixture.store, true, true)
	// The events of each resolve: the first of the first still request, a second
	// of the same, and the first two of the next.
	for expected, i in ([4]int{1, 0, 1, 0}) {
		layer_resource_store_set_still_mode(&fixture.store, true, i == 2)
		resolved, settled := layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
		defer resolved_layer_resources_destroy(&resolved)
		testing.expect(t, settled)
		testing.expect(t, !mln_style.sorted_set_contains(&resolved.failed, refused))
		testing.expect(t, mln_style.sorted_set_contains(&resolved.failed, unknown))
		testing.expect(t, resolved_resource(t, &resolved, &unknown) == nil)
		events := take_all(&fixture.store.events)
		defer events_destroy(&events)
		testing.expectf(t, len(events) == expected, "resolve %d: %d events", i, len(events))
	}
}

// A file that loads again counts as recovered only for a tile that still holds
// its failure.
@(test)
port__tile_store__layer_resources__a_failure_no_tile_holds_does_not_recover :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:not-held")
	defer support.arc_release(handler)
	registry_ := registry_of(t, layer_type_)
	defer support.arc_release(registry_)
	fails := support.arc_create(Flag{value = true})
	defer support.arc_release(fails)
	fixture := fixture_make(with_flag(fails, proc(env: rawptr, _: string) -> (body: string, err: Maybe(Reason)) {
			if sync.atomic_load_explicit(&(^^Flag)(env)^.value, .Relaxed) {
				return "", Reason.Not_Found
			}
			return "bbox", nil
		}))
	defer fixture_destroy(&fixture)
	key := layout_resource_key_make("test:not-held", 0, "https://example.com/a.glb", .Style)
	defer layout_resource_key_destroy(&key)
	wants := wants_of(&key)
	defer mln_style.sorted_set_destroy(&wants)
	cx := fixture_load_cx(&fixture)
	wait := layer_resource_wait_default()
	defer layer_resource_wait_destroy(&wait)
	for _ in 0 ..< 2 {
		resolved, _ := layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
		resolved_layer_resources_destroy(&resolved)
		fixture_settle(&fixture)
	}
	testing.expect_value(t, len(fixture.store.failed_layouts), 1)

	// Let go of, but not swept, when another tile's wait loads it.
	layer_resource_wait_destroy(&wait)
	wait = layer_resource_wait_default()
	sync.atomic_store_explicit(&fails.value, false, .Relaxed)
	resolved, settled := layer_resource_store_resolve(&fixture.store, &wants, &wait, registry_, &cx)
	resolved_layer_resources_destroy(&resolved)
	testing.expect(t, !settled)
	submit_decodes(&fixture)
	for {
		event := inbox_next(&fixture.inbox) or_break
		defer tile_event_destroy(&event)
		if e, ok := &event.(Tile_Event_Reply); ok {
			body := e.body
			e.body = {}
			result, _ := jobs_decode(&fixture.jobs, e.lane, body)
			testing.expect(t, layer_resource_store_take_decoded(&fixture.store, e.id.(u64) or_else 0, result))
		}
	}
	testing.expect_value(t, len(fixture.store.failed_layouts), 0)
	recovered := layer_resource_store_take_recovered(&fixture.store)
	defer mln_style.sorted_set_destroy(&recovered)
	testing.expect(t, mln_style.sorted_set_is_empty(&recovered))
}

// The renderer hears when a file settles, whether it fails to load or decodes,
// and a file that nothing holds stops loading with the store's next update.
@(test)
port__tile_store__store__a_settled_file_asks_for_a_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer_type_, handler := layer_type(t, "test:settles")
	defer support.arc_release(layer_type_)
	defer support.arc_release(handler)
	fixture := fixture_make({
		call = proc(_: rawptr, url_: string) -> (body: string, err: Maybe(Reason)) {
			if url_ == "https://example.com/missing" {
				return "", Reason.Not_Found
			}
			return "mesh", nil
		},
	})
	defer fixture_destroy(&fixture)
	group := task_group_make(&fixture.pool)
	defer task_group_destroy(&group)
	store := tile_store(&group, inline_workers_create())
	defer tile_store_destroy(&store)
	tile_store_set_file_source(&store, &support.arc_clone(fixture.file_source).file_source)
	// Whether the store asked for a frame since the last call.
	changed :: proc(store: ^Tile_Store) -> bool {
		events := tile_store_take_events(store)
		defer delete(events)
		found := false
		for &event in events {
			_, is_changed := event.(Store_Event_Changed)
			found ||= is_changed
			store_event_destroy(&event, store.ctx.allocator)
		}
		return found
	}

	missing := tile_store_hold_resources(&store, layer_type_, {url("https://example.com/missing", .Style)})
	defer held_resources_destroy(&missing)
	mesh := tile_store_hold_resources(&store, layer_type_, {url("https://example.com/mesh", .Style)})
	defer held_resources_destroy(&mesh)
	unwanted := tile_store_hold_resources(&store, layer_type_, {url("https://example.com/unwanted", .Style)})
	held_resources_destroy(&unwanted)
	testing.expect_value(t, len(store.ctx.layer_resources.loads), 3)
	tile_store_receive(&store)
	testing.expect_value(t, len(store.ctx.layer_resources.loads), 2)
	testing.expect(t, !changed(&store))

	stub_file_source_respond_to_all(fixture.file_source)
	tile_store_receive(&store)
	testing.expect_value(t, failed_retry(&missing, 0), Maybe(bool)(false))
	testing.expect(t, changed(&store), "a file that failed")
	tile_store_drive(&store)
	testing.expect(t, !held_resources_are_settled(&mesh) && !changed(&store))
	tile_store_receive(&store)
	testing.expect(t, held_resources_are_settled(&mesh))
	testing.expect(t, changed(&store), "a file that decoded")
}

// The tests from here on are of the tile store (tile_store_store.odin) and of a
// tile's transitions (tile_store_tile_mut.odin), which have no test file: the
// branches that otherwise only whole maps and render tests reach. They keep a
// tile's jobs with `Manual`, and put its work in a state by hand where a map
// would take many frames to.

// What the store asked of a `Tile_Test_Origin`.
Tile_Test_Calls :: struct {
	// Each necessity a tile was given, in order.
	necessities:    [dynamic]Tile_Necessity, // Owned.
	refreshes:      int,
	retries:        int,
	failures:       int,
	source_version: u64,
	// What `refresh` answers.
	catches_up:     bool,
}

// An origin whose tiles load nothing, which notes what the store asks of it.
Tile_Test_Origin :: struct {
	calls: ^Tile_Test_Calls, // Borrowed: valid until the test ends.
	kind:  Tile_Kind,
}

@(rodata)
tile_test_origin_type := Tile_Origin_Type(Tile_Test_Origin, struct {}, struct {}) {
	kind = proc(self: ^Tile_Test_Origin) -> Tile_Kind {return self.kind},
	source_version = proc(self: ^Tile_Test_Origin) -> u64 {return self.calls.source_version},
	update = proc(_: ^Tile_Test_Origin, _: ^Origin_Update) -> Maybe(Cover) {return tile_test_cover()},
	start = proc(_: ^Tile_Test_Origin, _: ^Load_Context) -> struct{} {return {}},
	receive = proc(_: ^Tile_Test_Origin, _: ^struct{}, _: struct{}, _: ^Load_Context) {},
	set_necessity = proc(self: ^Tile_Test_Origin, _: ^struct{}, _: Maybe(Tile_Necessity), cx: ^Load_Context) {
		append(&self.calls.necessities, load_context_necessity(cx))
	},
	refresh = proc(self: ^Tile_Test_Origin, _: ^struct{}, _: ^Load_Context) -> bool {
		self.calls.refreshes += 1
		return self.calls.catches_up
	},
	retry = proc(self: ^Tile_Test_Origin, _: ^struct{}, _: ^Load_Context) {self.calls.retries += 1},
	failed = proc(self: ^Tile_Test_Origin, _: ^struct{}, _: ^Load_Context) {self.calls.failures += 1},
}

// The origin's box, which the caller owns.
@(require_results)
tile_test_origin :: proc(calls: ^Tile_Test_Calls, kind := Tile_Kind.Geometry) -> ^Erased_Origin {
	return erased_origin_create(Tile_Test_Origin{calls, kind}, &tile_test_origin_type)
}

// What a `Tile_Test_Origin`'s tiles cover: 512-pixel tiles of every zoom.
tile_test_cover :: proc() -> Cover {
	return {tile_size = mln_style.TILE_SIZE_I, zoom_range = mln_style.Range(u8){min = 0, max = 22}}
}

// A tile whose jobs wait in `manual`.
Held_Tile :: struct {
	pool:   Task_Group, // Owned.
	manual: Manual, // Owned.
	tile:   One_Tile, // Owned.
}

@(require_results)
held_tile_make :: proc(id := Data_Tile_ID{}, kind := mln_style.Source_Kind.Geometry) -> Held_Tile {
	pool_ := pool()
	defer pool_destroy(&pool_)
	group := task_group_make(&pool_)
	manual := manual_default()
	store := tile_store(&group, manual_create(manual_clone(&manual)))
	return {group, manual, one_tile_make(store, kind, id, .Static)}
}

held_tile_destroy :: proc(self: ^Held_Tile) {
	task_group_wait(&self.pool)
	one_tile_destroy(&self.tile)
	manual_destroy(&self.manual)
	task_group_destroy(&self.pool)
}

// Replaces the tile's origin with one that notes its calls in `calls`.
held_tile_count :: proc(self: ^Held_Tile, calls: ^Tile_Test_Calls) {
	calls.necessities = make([dynamic]Tile_Necessity)
	source := &self.tile.store.sources[self.tile.key]
	erased_origin_destroy(source.info.origin)
	source.info.origin = tile_test_origin(calls, source.info.kind)
}

// Lays the tile out, with a circle for each of its points.
held_tile_show :: proc(t: ^testing.T, self: ^Held_Tile, loc := #caller_location) {
	tile_test_set_layers(&self.tile, tile_test_layer(CIRCLES))
	one_tile_set_data(&self.tile, points())
	one_tile_update(&self.tile)
	manual_run(&self.manual)
	one_tile_update(&self.tile)
	testing.expect(t, one_tile_shows_layout(&self.tile), "a layout", loc = loc)
	actions := one_tile_actions(&self.tile)
	delete(actions, context.allocator)
}

CIRCLES :: `{"id": "dots", "type": "circle"}`

// Answers the oldest job with `result`, and has the store take in the reply but
// start no work. Takes ownership of `result`.
held_tile_reply :: proc(self: ^Held_Tile, result: Job_Result) {
	run := manual_take(&self.manual)
	defer job_run_destroy(&run)
	manual_reply(&self.manual, Job_Reply{id = run.id, result = result})
	tile_store_receive(&self.tile.store)
}

expect_actions :: proc(t: ^testing.T, tile: ^One_Tile, expected: []Tile_Operation, loc := #caller_location) {
	actions := one_tile_actions(tile)
	defer delete(actions, context.allocator)
	testing.expectf(t, slice.equal(actions, expected), "%v != %v", actions, expected, loc = loc)
}

// Puts the work of the tile in a state by hand. Takes ownership of `work`.
set_work :: proc(self: ^Held_Tile, work: Layout_Work) {
	layout := one_tile_layout(&self.tile)
	layout_work_destroy(&layout.work)
	layout.work = work
}

// Work that waits for `needs`, which it takes ownership of.
@(require_results)
waiting_for :: proc(self: ^Held_Tile, needs: Dependencies) -> Waiting {
	return {
		needs = needs,
		wait = dependency_wait_default(),
		images = support.arc_clone(self.tile.store.ctx.images.available_images),
	}
}

@(require_results)
is_queued :: proc(self: ^Held_Tile) -> bool {
	_, queued := one_tile_layout(&self.tile).work.(Layout_Work_Queued)
	return queued
}

@(require_results)
is_idle :: proc(self: ^Held_Tile) -> bool {
	_, idle := one_tile_layout(&self.tile).work.(Layout_Work_Idle)
	return idle
}

@(require_results)
is_outdated :: proc(self: ^Held_Tile) -> bool {
	shown, ok := &one_tile_tile(&self.tile).shown.?
	return ok && shown.answer_outdated
}

// Tells the tiles that image `id` changed.
image_changed :: proc(self: ^Held_Tile, id: string) {
	changed := make(map[string]struct{}, context.temp_allocator)
	changed[id] = {}
	tile_store_images_changed(&self.tile.store, &changed)
}

// Only a tile's first layout is its first load, and a layout with another
// glyphs URL starts without the glyphs it shows. The index it queries has the
// tile's data.
@(test)
port__tile_store__tile_mut__a_new_glyphs_url_outdates_the_answer_a_tile_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
	one_tile_set_data(&held.tile, points())
	one_tile_update(&held.tile)
	first := &queue.front_ptr(&held.manual.state.runs).job.(Layout_Job)
	testing.expect(t, first.params.first_load)
	reply := inline_workers_run(manual_take(&held.manual))
	laid, is_laid := &reply.result.(Layout_Output)
	if testing.expect(t, is_laid) {
		// As from another worker instance.
		query_feature_index_set_data(laid.result.feature_index, nil)
	}
	manual_reply(&held.manual, reply)
	one_tile_update(&held.tile)
	geometry := contents_geometry(tile_contents(one_tile_tile(&held.tile)))
	if !testing.expect(t, geometry != nil, "a layout") do return
	index := geometry.result.feature_index
	testing.expect(t, query_feature_index_data(index) != nil, "the data to query")

	tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
	testing.expect(t, !is_outdated(&held), "the same glyphs")
	other := tile_test_style(tile_test_layer(CIRCLES))
	defer support.arc_release(other)
	delete(other.glyph_url)
	other.glyph_url = strings.clone("other")
	one_tile_set_style(&held.tile, other)
	testing.expect(t, is_outdated(&held))
	one_tile_update(&held.tile)
	next := &queue.front_ptr(&held.manual.state.runs).job.(Layout_Job)
	testing.expect(t, !next.params.first_load)
}

// A layout that waits for images starts anew once one it found unavailable
// comes, or one it needs goes.
@(test)
port__tile_store__tile_mut__a_waiting_layout_starts_anew_when_its_images_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	held_tile_show(t, &held)
	image_store_add_image(&held.tile.store.ctx.images, image("there"))
	Case :: struct {
		unavailable: string,
		needed:      string,
		changed:     string,
		again:       bool,
	}
	cases := [?]Case {
		{unavailable = "there", changed = "there", again = true},
		{unavailable = "gone", changed = "gone", again = false},
		{needed = "gone", changed = "gone", again = true},
		{needed = "there", changed = "there", again = false},
		{needed = "gone", unavailable = "there", changed = "another", again = false},
	}
	for case_ in cases {
		needs := dependencies_default()
		if case_.unavailable != "" {
			mln_style.sorted_set_insert(&needs.unavailable_images, strings.clone(case_.unavailable))
		}
		if case_.needed != "" {
			needs.images[strings.clone(case_.needed)] = .Icon
		}
		set_work(&held, waiting_for(&held, needs))
		image_changed(&held, case_.changed)
		testing.expectf(t, is_queued(&held) == case_.again, "%v", case_)
	}
}

// Before a still image a waiting layout asks its stores again, and one that is
// done, or about to start, drops an answer that lacked what failed.
@(test)
port__tile_store__tile_mut__a_still_image_retries_what_a_layout_lacked :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	held_tile_show(t, &held)
	waiting := waiting_for(&held, dependencies_default())
	waiting.wait.revisions = [3]u64{1, 2, 3}
	waiting.wait.layer_resources.since = 4
	set_work(&held, waiting)
	tile_store_retry_active_layer_resources(&held.tile.store)
	waits, is_waiting := &one_tile_layout(&held.tile).work.(Waiting)
	if !testing.expect(t, is_waiting, "it waits on") do return
	testing.expect_value(t, waits.wait.revisions, nil)
	testing.expect_value(t, waits.wait.layer_resources.since, nil)

	// An answer that lacked a file and glyphs, which no longer load.
	set_work(&held, Layout_Work_Idle{})
	answer := &contents_geometry(tile_contents(one_tile_tile(&held.tile))).answer
	mln_style.sorted_set_insert(
		&answer.failed_layer_resources,
		layout_resource_key_make("type", 0, "https://example.com/a", .Style),
	)
	mln_style.sorted_set_insert(
		&answer.failed_glyphs,
		Glyph_Ranges_Range{font_stack = make(Font_Stack), range = Glyph_Range{first = 0, second = 255}},
	)
	tile_store_retry_active_layer_resources(&held.tile.store)
	testing.expect(t, is_queued(&held) && is_outdated(&held))

	shown, _ := &one_tile_tile(&held.tile).shown.?
	shown.answer_outdated = false
	generation := one_tile_layout(&held.tile).generation
	tile_store_retry_failed(&held.tile.store)
	testing.expect(t, is_outdated(&held), "the queued layout starts without the answer")
	testing.expect_value(t, one_tile_layout(&held.tile).generation, generation)
}

// A parse starts and ends for a tile that installs without a job, a start is
// reported before what follows it, and a reset cancels what is under way.
@(test)
port__tile_store__tile_mut__a_tile_reports_its_parses_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	one_tile_set_missing(&held.tile, held.tile.id)
	expect_actions(t, &held.tile, {.Start_Parse, .End_Parse})

	tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
	{
		tile, source := one_tile_begin(&held.tile)
		tile_update_take_data(&tile, points())
		tile_update_fail(&tile, mln_style.error_failed("the request after the cache's data"))
		source_tiles_end_update(source, &tile)
	}
	expect_actions(t, &held.tile, {.Start_Parse, .Error})

	append(&one_tile_layout(&held.tile).last_aux, Aux_Snapshot{source = Source_Key(9)})
	reset :: proc(tiles: ^One_Tile) {
		tile, source := one_tile_begin(tiles)
		tile_update_reset(&tile)
		source_tiles_end_update(source, &tile)
	}
	reset(&held.tile)
	expect_actions(t, &held.tile, {.Cancelled})
	testing.expect_value(t, len(one_tile_layout(&held.tile).last_aux), 0)
	reset(&held.tile)
	expect_actions(t, &held.tile, {})
}

// A tile of a source without layers shows that it is empty, again after a
// relayout, and sends no job.
@(test)
port__tile_store__tile_mut__a_tile_without_layers_relayouts_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	tile_test_set_layers(&held.tile)
	one_tile_set_data(&held.tile, points())
	for _ in 0 ..< 2 {
		expect_actions(t, &held.tile, {.Start_Parse, .End_Parse})
		_, empty := tile_contents(one_tile_tile(&held.tile)).(Contents_Empty)
		testing.expect(t, empty && is_idle(&held))
		tile, source := one_tile_begin(&held.tile)
		tile_update_relayout(&tile)
		source_tiles_end_update(source, &tile)
	}
	one_tile_update(&held.tile)
	testing.expect_value(t, manual_submitted(&held.manual), 0)
}

// A worker that lacks a job's data is sent all of it again, its auxiliary
// tiles' too.
@(test)
port__tile_store__tile_mut__data_a_worker_lacks_is_sent_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	held.manual.state.caches_data = true
	tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
	one_tile_set_data(&held.tile, points())
	one_tile_update(&held.tile)
	jobs := &held.tile.store.ctx.jobs
	loaded, _ := &one_tile_layout(&held.tile).data.?
	aux := Data_Key {
		source = Source_Key(9),
		load   = 3,
	}
	testing.expect(t, !jobs_is_cached_on(jobs, aux, 0))
	running, _ := &one_tile_layout(&held.tile).work.(Running)
	append(&running.aux_keys, aux)
	testing.expect(t, loaded.key in jobs.hints && aux in jobs.hints)
	held_tile_reply(&held, Job_Result_Needs_Data{})
	testing.expect(t, loaded.key not_in jobs.hints && aux not_in jobs.hints)
	testing.expect(t, is_queued(&held))
}

// A layout that fails while its tile loads anew leaves the load to answer.
@(test)
port__tile_store__tile_mut__a_failed_layout_leaves_a_load_under_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	for loading in ([2]bool{false, true}) {
		held := held_tile_make()
		defer held_tile_destroy(&held)
		calls: Tile_Test_Calls
		held_tile_count(&held, &calls)
		defer delete(calls.necessities)
		tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
		one_tile_set_data(&held.tile, points())
		one_tile_update(&held.tile)
		if loading {
			tile, source := one_tile_begin(&held.tile)
			tile_update_reload(&tile)
			source_tiles_end_update(source, &tile)
		}
		held_tile_reply(&held, job_result_failed(mln_style.error_failed("a broken layout")))
		testing.expect(t, is_idle(&held))
		_, still_loading := one_tile_tile(&held.tile).load.status.(Load_Status_Loading)
		testing.expect_value(t, still_loading, loading)
		testing.expect_value(t, calls.failures, 1)
	}
}

// Dependencies that lack nothing but `unavailable`, an image a layout found
// unavailable.
@(require_results)
found_unavailable :: proc(unavailable: string) -> Dependencies {
	needs := dependencies_default()
	mln_style.sorted_set_insert(&needs.unavailable_images, strings.clone(unavailable))
	return needs
}

// A layout that found an image unavailable which came since runs again, as
// another generation and without the answer it shows; one that a resume finds
// needs to wait for more waits again, and only asks in vain for what it had.
@(test)
port__tile_store__tile_mut__replies_that_name_other_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	held_tile_show(t, &held)
	one_tile_set_data(&held.tile, points())
	one_tile_update(&held.tile)
	generation := one_tile_layout(&held.tile).generation
	image_store_add_image(&held.tile.store.ctx.images, image("came"))
	held_tile_reply(&held, found_unavailable("came"))
	testing.expect(t, is_queued(&held) && is_outdated(&held))
	testing.expect(t, one_tile_layout(&held.tile).generation > generation, "another generation")

	for expected in ([2]string{"more", "known"}) {
		one_tile_set_data(&held.tile, points())
		one_tile_update(&held.tile)
		running, is_running := &one_tile_layout(&held.tile).work.(Running)
		if !testing.expect(t, is_running, "a job in flight") do return
		running.known = found_unavailable("known")
		held_tile_reply(&held, found_unavailable(expected))
		_, waits := one_tile_layout(&held.tile).work.(Waiting)
		testing.expectf(t, waits == (expected == "more"), "%s", expected)
	}
	errors := one_tile_errors(&held.tile)
	defer {
		for error in errors do delete(error)
		delete(errors, context.allocator)
	}
	if testing.expect_value(t, len(errors), 1) {
		testing.expect_value(t, errors[0], "a layout asked again for the dependencies it was given")
	}
}

// A file that loads after it failed lays out again the tiles whose layout lacked
// it.
@(test)
port__tile_store__store__a_recovered_file_lays_out_what_lacked_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	held_tile_show(t, &held)
	answer := &contents_geometry(tile_contents(one_tile_tile(&held.tile))).answer
	mln_style.sorted_set_insert(
		&answer.failed_layer_resources,
		layout_resource_key_make("type", 0, "https://example.com/a", .Style),
	)
	for kind in u32(0) ..= 1 {
		// The same file of another kind is another resource.
		recovered := Layer_Resource_Store_Failed_Layout {
			strings.clone("type"),
			1 - kind,
			strings.clone("https://example.com/a"),
		}
		mln_style.sorted_set_insert(&held.tile.store.ctx.layer_resources.recovered, recovered)
		tile_store_receive(&held.tile.store)
		testing.expect_value(t, is_queued(&held), kind == 1)
	}
}

// Work superseded on a lane that goes is queued again only if it was to be.
@(test)
port__tile_store__tile_mut__a_lost_lane_leaves_dropped_work_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	for requeue in ([2]bool{false, true}) {
		held := held_tile_make()
		defer held_tile_destroy(&held)
		tile_test_set_layers(&held.tile, tile_test_layer(CIRCLES))
		one_tile_set_data(&held.tile, points())
		one_tile_update(&held.tile)
		// `held_tile_destroy` drops the run the lane had.
		one_tile_set_data(&held.tile, points() if requeue else nil)
		_, superseded := one_tile_layout(&held.tile).work.(Layout_Work_Superseded)
		testing.expect(t, superseded)
		inbox_sender_send(&held.tile.store.ctx.inbox, Tile_Workers_Lane(0))
		tile_store_receive(&held.tile.store)
		testing.expect(t, is_queued(&held) if requeue else is_idle(&held))
	}
}

// An origin hears of a tile's necessity when it changes, of a new version until
// the tile has caught up with it, and of a retry only for a required tile in the
// cover.
@(test)
port__tile_store__tile_mut__an_origin_hears_only_of_what_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	calls: Tile_Test_Calls
	held_tile_count(&held, &calls)
	defer delete(calls.necessities)
	tile := &held.tile
	one_tile_set_necessity(tile, tile.id, .Optional)
	one_tile_set_necessity(tile, tile.id, .Optional)
	tile_store_retry_failed(&tile.store)
	testing.expect_value(t, calls.retries, 0)
	one_tile_set_necessity(tile, tile.id, .Required)
	testing.expectf(t, slice.equal(calls.necessities[:], []Tile_Necessity{.Optional, .Required}), "%v", calls)
	tile_store_retry_failed(&tile.store)
	testing.expect_value(t, calls.retries, 1)
	source := &tile.store.sources[tile.key]
	slot, _ := mln_style.sorted_map_get(&source.tiles, tile.id)
	source_tiles_slot_set_place(slot, Place_Cached{since = 1})
	tile_store_retry_failed(&tile.store)
	testing.expect_value(t, calls.retries, 1)
	source_tiles_slot_set_place(slot, Place_Cover{order = TILE_LOAD_ORDER_UNWANTED})

	refresh :: proc(tiles: ^One_Tile) {
		tile, source := one_tile_begin(tiles)
		tile_update_refresh_if_stale(&tile)
		source_tiles_end_update(source, &tile)
	}
	refresh(tile)
	testing.expect_value(t, calls.refreshes, 0)
	calls.source_version = 5
	refresh(tile)
	refresh(tile)
	testing.expect_value(t, calls.refreshes, 2)
	calls.catches_up = true
	refresh(tile)
	refresh(tile)
	testing.expect_value(t, calls.refreshes, 3)
	testing.expect_value(t, one_tile_tile(tile).load.source_version, 5)

	// The reply to its job refreshes a tile that fell behind meanwhile.
	tile_test_set_layers(tile, tile_test_layer(CIRCLES))
	one_tile_set_data(tile, points())
	one_tile_update(tile)
	calls.source_version = 6
	manual_run(&held.manual)
	tile_store_receive(&tile.store)
	testing.expect_value(t, calls.refreshes, 4)
}

// A layout that waits tries its stores again only once one of them has changed.
@(test)
port__tile_store__store__a_wait_tries_again_only_after_a_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	ctx := &held.tile.store.ctx
	waiting := waiting_for(&held, dependencies_default())
	defer waiting_destroy(&waiting)
	waiting.wait.revisions = [3]u64{ctx.glyphs.revision, ctx.images.revision, ctx.layer_resources.revision}
	resume, resolved := store_context_resolve(ctx, &waiting)
	testing.expect(t, !resolved)
	image_store_add_image(&held.tile.store.ctx.images, image("new"))
	resume, resolved = store_context_resolve(ctx, &waiting)
	defer resume_destroy(&resume)
	testing.expect(t, resolved)
}

// The tiles' jobs start in their load order, whatever their ids.
@(test)
port__tile_store__store__jobs_start_in_load_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := data_tile_id_from_zxy(1, 1, 1)
	second := data_tile_id_from_zxy(1, 0, 0)
	held := held_tile_make(first)
	defer held_tile_destroy(&held)
	one_tile_add(&held.tile, second)
	source := &held.tile.store.sources[held.tile.key]
	style_ := tile_test_style(tile_test_layer(CIRCLES))
	defer support.arc_release(style_)
	for id, rank in ([2]Data_Tile_ID{first, second}) {
		held.tile.id = id
		one_tile_set_style(&held.tile, style_)
		one_tile_set_data(&held.tile, points())
		slot, _ := mln_style.sorted_map_get(&source.tiles, id)
		source_tiles_slot_set_place(slot, Place_Cover{order = tile_load_order_ideal(rank)})
	}
	one_tile_update(&held.tile)
	for id in ([2]Data_Tile_ID{first, second}) {
		run := manual_take(&held.manual)
		defer job_run_destroy(&run)
		tile_id, _ := job_id_tile(run.id)
		testing.expect_value(t, tile_id.id, id)
	}
}

// A source of the store beside the tile's own, whose tiles are auxiliary to it.
Aux_Test :: struct {
	using held: Held_Tile, // Owned.
	aux:        ^Source_Tiles, // Borrowed: valid until the store's sources change.
	aux_key:    Source_Key,
}

// Tile 2/1/1 of a source whose layers read the source "aux", of zooms
// `zooms`, with its data loaded.
@(require_results)
aux_test_make :: proc(zooms := mln_style.Range(u8){0, 1}, runs_on_empty := false) -> Aux_Test {
	held := held_tile_make(data_tile_id_from_zxy(2, 1, 1))
	key := tile_store_add_source(&held.tile.store, strings.clone("aux"), given(.Geometry))
	cover := tile_test_cover()
	cover.zoom_range = zooms
	aux := &held.tile.store.sources[key]
	aux.info.cover = cover
	style_ := tile_test_style(tile_test_layer(CIRCLES))
	defer support.arc_release(style_)
	append(&style_.transforms.external_aux, key)
	if runs_on_empty {
		append(&style_.transforms.runs_on_empty_aux, key)
	}
	source := &held.tile.store.sources[held.tile.key]
	source.style = support.arc_clone(style_)
	one_tile_set_style(&held.tile, style_)
	one_tile_set_data(&held.tile, points())
	return {held = held, aux = aux, aux_key = key}
}

// Adds the auxiliary tile `id`, of which nothing has loaded.
aux_test_add :: proc(self: ^Aux_Test, id: Data_Tile_ID) {
	key := self.tile.key
	self.tile.key = self.aux_key
	defer self.tile.key = key
	one_tile_add(&self.tile, id)
}

// Gives the auxiliary tile `id` its `data`, which it takes ownership of.
aux_test_load :: proc(self: ^Aux_Test, id: Data_Tile_ID, data: Maybe(Tile_Tile_Data)) {
	key, tile_id := self.tile.key, self.tile.id
	self.tile.key, self.tile.id = self.aux_key, id
	defer self.tile.key, self.tile.id = key, tile_id
	one_tile_set_data(&self.tile, data)
}

// A tile's job waits until its auxiliary tile has loaded, and reads the part of
// a coarser one that is its own; the tile lays out again once that data
// changes.
@(test)
port__tile_store__store__a_job_waits_for_its_auxiliary_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := aux_test_make()
	defer held_tile_destroy(&test.held)
	coarse := data_tile_id_from_zxy(1, 0, 0)
	one_tile_update(&test.tile)
	testing.expect_value(t, manual_submitted(&test.manual), 0)
	aux_test_add(&test, coarse)
	one_tile_update(&test.tile)
	testing.expect(t, manual_submitted(&test.manual) == 0, "a tile still loading")
	aux_test_load(&test, coarse, points())
	one_tile_update(&test.tile)
	if !testing.expect_value(t, manual_submitted(&test.manual), 1) do return
	run := manual_take(&test.manual)
	job, is_layout := tile_test_layout_job(t, &run)
	if !is_layout || !testing.expect_value(t, len(job.aux_tiles), 1) do return
	input, is_full := &job.aux_tiles[0].data.(Data_Input_Full)
	if !testing.expect(t, is_full) do return
	testing.expect_value(t, job.aux_tiles[0].source, test.aux_key)
	testing.expect_value(t, input.key.source, test.aux_key)
	testing.expect(t, input.key.tile == test.tile.id.canonical, "the cut tile's own key")
	cut, is_cut := input.data.?.(^Cut_Data)
	if testing.expect(t, is_cut) {
		testing.expect_value(t, cut.cut, Cut{dz = 1, x = 1, y = 1})
	}
	testing.expect_value(t, len(one_tile_layout(&test.tile).last_aux), 1)
	testing.expect(t, !one_tile_layout(&test.tile).last_aux[0].known_empty)
	manual_reply(&test.manual, inline_workers_run(run))
	one_tile_update(&test.tile)
	testing.expect(t, one_tile_shows_layout(&test.tile) && is_idle(&test.held))

	one_tile_update(&test.tile)
	testing.expect_value(t, manual_submitted(&test.manual), 1)
	aux_test_load(&test, coarse, points())
	one_tile_update(&test.tile)
	testing.expect(t, manual_submitted(&test.manual) == 2, "the auxiliary data changed")
}

// Where an auxiliary source has no tiles, below its zooms or past its bounds, a
// job runs without waiting for one.
@(test)
port__tile_store__store__a_job_needs_no_auxiliary_tile_where_there_is_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	for bounded in ([2]bool{false, true}) {
		test := aux_test_make({0, 4} if bounded else {3, 4})
		defer held_tile_destroy(&test.held)
		if bounded {
			// The world's west edge, which tile 2/1/1 isn't at.
			bounds := mln_style.World_Box {
				min = {0.0, 0.0},
				max = {0.1, 0.1},
			}
			world: mln_style.World_Mapping
			test.aux.last_tile_range = tile_range_from_world_box_for(&world, &bounds, 0, 4)
		}
		one_tile_update(&test.tile)
		testing.expectf(t, manual_submitted(&test.manual) == 1, "bounded: %v", bounded)
		last_aux := one_tile_layout(&test.tile).last_aux
		testing.expect(t, len(last_aux) == 1 && last_aux[0].known_empty && last_aux[0].data_key == nil)
	}
}

// An auxiliary tile that turns out empty lays its dependents out again only for
// transforms that run on empty tiles.
@(test)
port__tile_store__store__an_empty_auxiliary_tile_changes_only_what_runs_on_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	for runs_on_empty in ([2]bool{false, true}) {
		test := aux_test_make(runs_on_empty = runs_on_empty)
		defer held_tile_destroy(&test.held)
		coarse := data_tile_id_from_zxy(1, 0, 0)
		aux_test_add(&test, coarse)
		aux_test_load(&test, coarse, nil)
		one_tile_update(&test.tile)
		testing.expect_value(t, manual_submitted(&test.manual), 1)
		manual_run(&test.manual)
		empty: Tile_Tile_Data = shared_geo_json_features_create(make([dynamic]Geo_Json_Feature))
		aux_test_load(&test, coarse, empty)
		one_tile_update(&test.tile)
		testing.expectf(t, manual_submitted(&test.manual) == (2 if runs_on_empty else 1), "%v", runs_on_empty)
	}
}

// Letting go of memory drops the tiles in the cache, and an origin hears that
// one still loading there isn't needed any more.
@(test)
port__tile_store__store__reducing_memory_use_empties_the_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := held_tile_make()
	defer held_tile_destroy(&held)
	calls: Tile_Test_Calls
	held_tile_count(&held, &calls)
	defer delete(calls.necessities)
	cached := data_tile_id_from_zxy(1, 0, 0)
	one_tile_add(&held.tile, cached)
	one_tile_set_necessity(&held.tile, cached, .Required)
	source := &held.tile.store.sources[held.tile.key]
	slot, _ := mln_style.sorted_map_get(&source.tiles, cached)
	source_tiles_slot_set_place(slot, Place_Cached{since = 1})
	source.cached_count = 1
	tile_store_reduce_memory_use(&held.tile.store)
	testing.expect(t, source_tiles_tile(source, cached) == nil)
	testing.expect(t, source_tiles_tile(source, held.tile.id) != nil)
	testing.expect_value(t, source.cached_count, 0)
	testing.expectf(t, slice.equal(calls.necessities[:], []Tile_Necessity{.Required, .Optional}), "%v", calls)
}

// The tests from here on are of a source's tiles, their cover update and their
// queries (tile_store_source_tiles.odin, _cover.odin and _query.odin), which have
// no test file either.

// What a cover update of `Frames` is given beside its camera.
Given_Update :: struct {
	mode:           Map_Mode,
	glyph_url:      string, // Borrowed: a constant.
	needs_relayout: bool,
	idle:           bool,
	external_aux:   []Source_Key, // Borrowed: valid until the update ends.
	bounds:         Maybe(mln_style.Lat_Lng_Bounds),
	terrain:        ^Terrain_Cover, // Borrowed: valid until the update ends.
	min_zoom:       f64,
	max_zoom:       f64,
}

GIVEN_UPDATE :: Given_Update {
	mode      = .Continuous,
	glyph_url = "glyphs/{fontstack}/{range}.pbf",
	min_zoom  = 0.0,
	max_zoom  = 25.5,
}

// Updates the source's cover at the camera's place, as `frames_update_rendering`
// does, with what `given` says.
update_cover :: proc(frames: ^Frames, given: Given_Update) {
	parameters := source_test_parameters(&frames.test, given.mode, nil)
	defer tile_parameters_destroy(&parameters)
	parameters.prefetch_zoom_delta = frames.prefetch_zoom_delta
	parameters.placement_commits = frames.placement_commits
	parameters.time = frames.time
	parameters.glyph_url = given.glyph_url
	parameters.min_zoom = given.min_zoom
	parameters.max_zoom = given.max_zoom
	parameters.terrain = given.terrain
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	append(&transforms.external_aux, ..given.external_aux)
	key, _ := render_source_tiles(&frames.render_source)
	tiles, _ := &frames.store.sources[key]
	ctx := &frames.store.ctx
	cover, _ := tiles.info.cover.?
	cover.bounds = given.bounds
	update := Cover_Update {
		layers          = frames.layers[:],
		transforms      = &transforms,
		needs_rendering = !given.idle,
		needs_relayout  = given.needs_relayout,
		parameters      = &parameters,
		style_source    = &frames.source,
		cover           = cover,
	}
	source_tiles_update_cover(tiles, &update, ctx)
}

count_cached :: proc(source: ^Source_Tiles) -> int {
	cached := 0
	for &slot in source_tiles_slots(source) {
		if place_is_cached(slot.place) {
			cached += 1
		}
	}
	return cached
}

// Pans `frames` away from the tiles it has at `zoom` until they are in the cache.
pan_away :: proc(frames: ^Frames, longitude, zoom: f64) {
	for _ in 0 ..< 3 {
		frames_update(frames, longitude, zoom)
		frames.placement_commits += 1
	}
}

// Adds a cached tile `id`, which is empty, as of `since`.
add_cached :: proc(frames: ^Frames, id: Data_Tile_ID, since: u64) {
	key, _ := render_source_tiles(&frames.render_source)
	tiles, _ := &frames.store.sources[key]
	ctx := &frames.store.ctx
	added := source_tiles_add_tile(
		tiles,
		id,
		{mode = .Continuous, pixel_ratio = 1.0, subdivision_granularity = tiles.last_subdivision_granularity},
		ctx,
	)
	assert(added, "a tile")
	if tile, ok := source_tiles_begin_update(tiles, id, ctx); ok {
		tile_update_take_data(&tile, nil)
		source_tiles_end_update(tiles, &tile)
	}
	slot, _ := mln_style.sorted_map_get(&tiles.tiles, id)
	source_tiles_slot_set_place(slot, Place_Cached{since = since})
	tiles.cached_count += 1
	tiles.cache_clock = max(tiles.cache_clock, since)
}

// A tile's place among the others is a hint: one that names another tile finds
// the tile all the same, and a shift moves all of what it covers.
@(test)
port__tile_store__source_tiles__a_stale_slot_finds_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 3.0)
	source := frames_pyramid(&frames)
	slots := source_tiles_slots(source)
	if !testing.expect(t, len(slots) >= 2, "two tiles") do return
	first, second := &slots[0], &slots[1]
	contents := tile_contents(&second.tile)
	testing.expect(t, contents != nil)
	testing.expect(t, source_tiles_contents_at(source, second.tile.id, 1) == contents)
	testing.expect(t, source_tiles_contents_at(source, second.tile.id, 0) == contents)
	testing.expect(t, source_tiles_contents_at(source, second.tile.id, 1000) == contents)
	testing.expect(t, source_tiles_contents_at(source, second.tile.id, nil) == contents)
	testing.expect(t, source_tiles_contents_at(source, first.tile.id, 1) == tile_contents(&first.tile))

	occluder := Unwrapped_Tile_ID{-1, {z = 2, x = 1, y = 1}}
	append(&source.occluders, occluder)
	append(&source.clip_occluders, occluder)
	tile_store_shift_rendered_wraps(&frames.store, 1)
	occluder.wrap = 0
	testing.expect(t, slice.equal(source.occluders[:], []Unwrapped_Tile_ID{occluder}))
	testing.expect(t, slice.equal(source.clip_occluders[:], []Unwrapped_Tile_ID{occluder}))
	rendered := source_tiles_rendered(source)
	for tile in source_tiles_rendered_next(&rendered) {
		testing.expect_value(t, tile.id.wrap, 1)
	}
}

// The buckets of the tile that is asked for move to the context, though its place
// among the tiles is another's.
@(test)
port__tile_store__source_tiles__a_stale_slot_uploads_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, _: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		pool_ := pool()
		defer pool_destroy(&pool_)
		group := task_group_make(&pool_)
		defer task_group_destroy(&group)
		first, second := data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)
		tiles := one_tile_make(tile_store(&group, inline_workers_create()), .Geometry, first, .Static)
		defer {
			task_group_wait(&group)
			one_tile_destroy(&tiles)
		}
		one_tile_add(&tiles, second)
		for id in ([2]Data_Tile_ID{first, second}) {
			tiles.id = id
			tile_test_set_layers(&tiles, tile_test_layer(`{"id": "dots", "type": "circle"}`))
			one_tile_set_data(&tiles, points())
		}
		one_tile_settle(&tiles, {first, second})
		source := &tiles.store.sources[tiles.key]
		waits :: proc(source: ^Source_Tiles, id: Data_Tile_ID) -> bool {
			return geometry_contents_needs_upload(contents_geometry(source_tiles_contents_at(source, id, nil)))
		}
		testing.expect(t, waits(source, first) && waits(source, second))
		source_tiles_upload_at(source, second, 0, &tiles.store.ctx.atlas, context_)
		testing.expect(t, waits(source, first) && !waits(source, second))
	})
}

// The highest content a source has shown is that of its layers' constants and,
// for the layers whose heights are expressions, of the cover's buckets. It
// stays until a relayout.
@(test)
port__tile_store__source_tiles__the_highest_content_is_remembered :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	water := testdata("test/fixtures/map/issue12432/0-0-0.mvt")
	frames_answer_with(&frames, response_ok(mln_wire.shared_bytes_create(water)))
	extrusion :: proc(frames: ^Frames, height: string) {
		layers_destroy(&frames.layers)
		text := strings.concatenate(
			{
				`{"id": "id", "type": "fill-extrusion", "source-layer": "water", "paint": {"fill-extrusion-height": `,
				height,
				`}}`,
			},
			context.temp_allocator,
		)
		frames.layers = slice.clone_to_dynamic([]^Erased_Evaluated_Layer{tile_test_layer(text)})
	}
	extrusion(&frames, `["to-number", ["get", "height"]]`)
	frames_load(&frames, 0.0, 0.0)
	source := frames_pyramid(&frames)
	testing.expect_value(t, source.max_content_elevation, 0.0)
	// The tests' buckets have no height: this one is 50 m high.
	style_ := erased_evaluated_layer_style(frames.layers[0])
	bucket := contents_bucket(source_tiles_contents_at(source, data_tile_id_from_zxy(0, 0, 0), nil), style_)
	if !testing.expect(t, bucket != nil, "a bucket") do return
	table, shared := bucket.vtable^, bucket.vtable
	table.max_elevation = proc(_: ^Erased_Bucket) -> f32 {return 50.0}
	bucket.vtable = &table
	defer bucket.vtable = shared
	frames_update(&frames, 0.0, 0.0)
	testing.expect_value(t, source.max_content_elevation, 50.0)
	extrusion(&frames, "20")
	frames_update(&frames, 0.0, 0.0)
	testing.expect(t, source.max_content_elevation == 50.0, "it doesn't fall")
	extrusion(&frames, "80")
	frames_update(&frames, 0.0, 0.0)
	testing.expect_value(t, source.max_content_elevation, 80.0)
	extrusion(&frames, "20")
	given := GIVEN_UPDATE
	given.needs_relayout = true
	update_cover(&frames, given)
	testing.expect_value(t, source.max_content_elevation, 20.0)
}

// Letting go of a source's tiles starts another version of its data.
@(test)
port__tile_store__source_tiles__clearing_starts_another_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 3.0)
	pan_away(&frames, 120.0, 3.0)
	source := frames_pyramid(&frames)
	version := source.info.data_version
	source_tiles_clear_all(source, &frames.store.ctx)
	testing.expect_value(t, source.info.data_version, version + 1)
	testing.expect_value(t, source.cached_count, 0)
	testing.expect_value(t, source_tiles_rendered_count(source), 0)
	testing.expect(t, mln_style.sorted_map_is_empty(&source.tiles))
}

// Other transforms drop the cached tiles, laid out without them, as a relayout
// does; another glyphs URL lays out the cover's tiles in a new style and keeps
// the cache.
@(test)
port__tile_store__source_tiles__what_lays_tiles_out_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 3.0)
	pan_away(&frames, 120.0, 3.0)
	source := frames_pyramid(&frames)
	cached := count_cached(source)
	testing.expect(t, cached > 0)
	update_cover(&frames, GIVEN_UPDATE)
	version := source.style.version
	given := GIVEN_UPDATE
	given.glyph_url = "other"
	update_cover(&frames, given)
	testing.expect_value(t, count_cached(source), cached)
	testing.expect_value(t, source.style.version, version + 1)
	cover := source_tiles_cover(source)
	tiles := 0
	for tile in source_tiles_cover_next(&cover) {
		tiles += 1
		testing.expect(t, pipeline_layout(&tile.pipeline).style == source.style, "the cover's tiles have the style")
	}
	testing.expect(t, tiles > 0)

	given.external_aux = {Source_Key(99)}
	update_cover(&frames, given)
	testing.expect_value(t, count_cached(source), 0)
	testing.expect_value(t, source.style.version, version + 2)
}

// The tiles of a source that nothing draws wait in the cache for no one: none
// is required any more.
@(test)
port__tile_store__source_tiles__an_idle_source_requires_no_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 3.0)
	given := GIVEN_UPDATE
	given.idle = true
	update_cover(&frames, given)
	source := frames_pyramid(&frames)
	testing.expect(t, count_cached(source) > 0)
	for &slot in source_tiles_slots(source) {
		testing.expect_value(t, slot.tile.load.necessity, Maybe(Tile_Necessity)(.Optional))
	}
}

// The globe keeps the source's first level loaded beside the coarser tiles that
// it prefetches.
@(test)
port__tile_store__source_tiles__the_globe_keeps_its_base_level_and_the_prefetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames.prefetch_zoom_delta = 2
	frames_update(&frames, 0.0, 3.0)
	for z in ([3]u8{0, 1, 3}) {
		tiles := frames_tiles_at(&frames, z)
		defer delete(tiles, context.allocator)
		testing.expectf(t, len(tiles) > 0, "tiles of zoom %d", z)
	}
}

// Tile mode draws one tile, however many its camera covers, and says so.
@(test)
port__tile_store__source_tiles__tile_mode_takes_one_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_update(&frames, 0.0, 0.0)
	source_test_look_at(&frames.test, mln_style.Lat_Lng{}, 2.0)
	given := GIVEN_UPDATE
	given.mode = .Tile
	update_cover(&frames, given)
	tiles := frames_tiles_at(&frames, 2)
	defer delete(tiles, context.allocator)
	testing.expect_value(t, len(tiles), 1)
	if len(tiles) != 1 do return
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "The camera options cover several tiles, but Tile mode takes only one count=4 tile=")
	data_tile_id_format(&b, data_tile_id_from_canonical_tile_id(tiles[0]))
	testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_GENERAL, strings.to_string(b)), 1)
}

// The cache holds what the size and the zooms of the view suggest, and at least
// three views' tiles; the tiles that left first go first.
@(test)
port__tile_store__source_tiles__the_cache_lets_go_of_the_oldest :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	// The view is inside tile 1/1/0.
	frames.latitude = 66.5
	frames_load(&frames, 90.0, 1.8)
	source := frames_pyramid(&frames)
	given := GIVEN_UPDATE
	given.max_zoom = 15.0
	update_cover(&frames, given)
	testing.expect(t, source.cache_size == 8, "half of 16 zooms' worth of one tile")
	given.max_zoom = 1.0
	update_cover(&frames, given)
	testing.expect(t, source.cache_size == 3, "three views of one tile")

	// Ids fall as times grow, so that no order of ids passes for that of times.
	id_of :: proc(since: u64) -> Data_Tile_ID {
		return data_tile_id_from_zxy(5, 20 - u32(since), 3)
	}
	kept :: proc(t: ^testing.T, source: ^Source_Tiles, from, to: u64, loc := #caller_location) {
		testing.expect_value(t, count_cached(source), int(to - from) + 1, loc = loc)
		testing.expect_value(t, source.cached_count, int(to - from) + 1, loc = loc)
		for since in from ..= to {
			testing.expect(t, source_tiles_tile(source, id_of(since)) != nil, loc = loc)
		}
	}
	for since in u64(1) ..= 4 {
		add_cached(&frames, id_of(since), since)
	}
	update_cover(&frames, given)
	kept(t, source, 2, 4)
	for since in u64(5) ..= 8 {
		add_cached(&frames, id_of(since), since)
	}
	update_cover(&frames, given)
	kept(t, source, 6, 8)
}

// The bounds of a source leave out the tiles outside them, also for the sources
// that read it.
@(test)
port__tile_store__source_tiles__bounds_limit_the_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	// The source has a cover, but no tiles yet.
	frames_update_rendering(&frames, false)
	source := frames_pyramid(&frames)
	source_test_look_at(&frames.test, mln_style.Lat_Lng{}, 1.0)
	west, east := mln_style.Canonical_Tile_ID {
			z = 1,
			x = 0,
			y = 0,
		}, mln_style.Canonical_Tile_ID {
			z = 1,
			x = 1,
			y = 0,
		}
	testing.expect(t, source_tiles_contains_in_bounds(source, east), "without bounds")
	given := GIVEN_UPDATE
	given.bounds = mln_style.lat_lng_bounds_hull(
		mln_style.lat_lng_make(1.0, -170.0) or_else {},
		mln_style.lat_lng_make(80.0, -10.0) or_else {},
	)
	update_cover(&frames, given)
	testing.expect(t, source_tiles_contains_in_bounds(source, west))
	testing.expect(t, !source_tiles_contains_in_bounds(source, east))
	tiles := frames_tiles_at(&frames, 1)
	defer delete(tiles, context.allocator)
	testing.expectf(t, slice.equal(tiles, []mln_style.Canonical_Tile_ID{west}), "%v", tiles)
	given.idle = true
	update_cover(&frames, given)
	testing.expect(t, source_tiles_contains_in_bounds(source, east), "an idle source has no bounds")
}

// Sets the tile `id` of `frames` as missing, whose stand-ins are no coarser than
// `lowest_zoom`.
set_missing :: proc(frames: ^Frames, id: Data_Tile_ID, lowest_zoom: u8) {
	key, _ := render_source_tiles(&frames.render_source)
	tiles, _ := &frames.store.sources[key]
	ctx := &frames.store.ctx
	if tile, ok := source_tiles_begin_update(tiles, id, ctx); ok {
		tile_update_take_missing_down_to(&tile, lowest_zoom)
		source_tiles_end_update(tiles, &tile)
	}
}

// A missing tile without a stand-in keeps the coarser tile that stands in for its
// neighbours off its area: by clipping, and by the coarser tile's mask in a
// source that can lack tiles.
@(test)
port__tile_store__source_tiles__a_missing_tile_stays_uncovered :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	water := testdata("test/fixtures/map/issue12432/0-0-0.mvt")
	frames_answer_with(&frames, response_ok(mln_wire.shared_bytes_create(water)))
	frames_load(&frames, 0.0, 0.0)
	frames_update(&frames, 0.0, 1.0)
	missing := data_tile_id_from_zxy(1, 1, 0)
	set_missing(&frames, missing, 1)
	source := frames_pyramid(&frames)
	parent_mask :: proc(source: ^Source_Tiles) -> ^Tile_Mask {
		it := source_tiles_rendered(source)
		for tile in source_tiles_rendered_next(&it) {
			if tile.id.canonical.z == 0 {
				return tile.mask
			}
		}
		return nil
	}
	expected := []Unwrapped_Tile_ID{Unwrapped_Tile_ID{0, missing.canonical}}

	source.info.sparse = false
	frames_update(&frames, 0.0, 1.0)
	testing.expectf(t, slice.equal(source.clip_occluders[:], expected), "%v", source.clip_occluders)
	mask := parent_mask(source)
	if !testing.expect(t, mask != nil, "the parent stands in") do return
	_, whole := mask.(Tile_Mask_Whole)
	testing.expect(t, whole, "a source with every tile needs no masks")

	source.info.sparse = true
	frames_update(&frames, 0.0, 1.0)
	testing.expect(t, slice.equal(source.clip_occluders[:], expected))
	mask = parent_mask(source)
	if !testing.expect(t, mask != nil) do return
	parts, split := mask.([dynamic]mln_style.Canonical_Tile_ID)
	testing.expectf(t, split && len(parts) == 3 && !slice.contains(parts[:], missing.canonical), "%v", mask)
}

// An empty raster tile keeps the coarser one that stands in for its neighbours
// off its area, as it is what the source has there.
@(test)
port__tile_store__source_tiles__an_empty_raster_tile_covers_its_area :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_answer_with(&frames, response_ok(png_(4, 4)))
	frames_load(&frames, 0.0, 0.0)
	frames_update(&frames, 0.0, 1.0)
	key, _ := render_source_tiles(&frames.render_source)
	tiles, _ := &frames.store.sources[key]
	ctx := &frames.store.ctx
	empty := data_tile_id_from_zxy(1, 1, 0)
	tile, updated := source_tiles_begin_update(tiles, empty, ctx)
	if !testing.expect(t, updated, "a tile that loads") do return
	tile_update_take_image(&tile, nil)
	source_tiles_end_update(tiles, &tile)
	frames_update(&frames, 0.0, 1.0)
	stands_in := false
	it := source_tiles_rendered(tiles)
	for tile in source_tiles_rendered_next(&it) {
		if tile.id.canonical.z != 0 {
			continue
		}
		stands_in = true
		parts, split := tile.mask.([dynamic]mln_style.Canonical_Tile_ID)
		testing.expectf(t, split && len(parts) == 3 && !slice.contains(parts[:], empty.canonical), "%v", tile.mask)
	}
	testing.expect(t, stands_in)
}

// Under terrain, whose drapes keep what they drew, no raster tile fades.
@(test)
port__tile_store__source_tiles__no_tile_fades_under_terrain :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	for drapes in ([2]bool{false, true}) {
		frames := frames_of(.Raster, "mercator", {512, 512}, 0)
		defer frames_destroy(&frames)
		frames_load(&frames, 0.0, 2.0)
		frames.time = start_time()
		terrain := Terrain_Cover {
			source_id = "dem",
			ranges    = elevation_ranges_default(),
		}
		defer elevation_ranges_destroy(&terrain.ranges)
		given := GIVEN_UPDATE
		given.terrain = &terrain if drapes else nil
		// The tiles start rendering again, from now on.
		mln_style.sorted_map_clear(&frames_pyramid(&frames).rendered)
		update_cover(&frames, given)
		testing.expect(t, source_tiles_rendered_count(frames_pyramid(&frames)) > 0)
		testing.expect_value(t, tile_store_has_tile_fades(&frames.store), !drapes)
	}
}

// Raster tiles that have no time to fade by stop fading at once, and one that
// comes back from the cache fades from a parent that is only there.
@(test)
port__tile_store__source_tiles__fades_take_parents_from_the_cache_and_end_without_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	start := start_time()
	frames.time = start
	frames_load(&frames, 0.0, 2.0)
	frames.time = time.tick_add(start, time.Second)
	frames_load(&frames, 0.0, 3.0)
	frames.time = time.tick_add(start, 2 * time.Second)
	pan_away(&frames, 150.0, 3.0)
	source := frames_pyramid(&frames)
	parents := frames_tiles_at(&frames, 2)
	defer delete(parents, context.allocator)
	for parent in parents {
		testing.expectf(t, parent.x != 1 && parent.x != 2, "%v is cached", parent)
	}
	frames.time = time.tick_add(start, 3 * time.Second)
	frames_update(&frames, 0.0, 3.0)
	fading := 0
	it := source_tiles_rendered(source)
	for tile in source_tiles_rendered_next(&it) {
		if tile.id.canonical.z != 3 {
			continue
		}
		fade, fades := tile.fade.?
		parent, has_parent := fade.parent.?
		testing.expectf(t, fades && has_parent && parent.canonical.z == 2, "%v: %v", tile.id, tile.fade)
		fading += 1
	}
	testing.expect(t, fading > 0 && source_tiles_has_tile_fades(source))
	frames.time = nil
	frames_update(&frames, 0.0, 3.0)
	testing.expect(t, !source_tiles_has_tile_fades(source))
}

// A tile across the antimeridian is next to one the view wants; rows end at the
// poles.
@(test)
port__tile_store__source_tiles__cover__near_tiles_cross_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	wanted := make(Wanted_Tiles)
	defer wanted_tiles_destroy(&wanted)
	wanted_tiles_set(&wanted, {data_tile_id_from_zxy(3, 7, 0)})
	near := [?][2]u32{{7, 0}, {0, 0}, {0, 1}, {6, 1}}
	for xy in near {
		testing.expectf(t, wanted_tiles_is_near(&wanted, data_tile_id_from_zxy(3, xy.x, xy.y)), "%v", xy)
	}
	far := [?][2]u32{{1, 0}, {7, 2}, {7, 7}, {5, 0}}
	for xy in far {
		testing.expectf(t, !wanted_tiles_is_near(&wanted, data_tile_id_from_zxy(3, xy.x, xy.y)), "%v", xy)
	}
	testing.expect(t, !wanted_tiles_is_near(&wanted, data_tile_id_from_zxy(4, 7, 0)), "another zoom level")
}

// Tile 1/0/0 of a source of `calls`, in the cover.
Counted_Source :: struct {
	pool:   Task_Group, // Owned.
	store:  Tile_Store, // Owned.
	source: ^Source_Tiles, // Borrowed: valid until the store goes.
	id:     Data_Tile_ID,
}

counted_source_make :: proc(calls: ^Tile_Test_Calls) -> Counted_Source {
	calls.necessities = make([dynamic]Tile_Necessity)
	pool_ := pool()
	defer pool_destroy(&pool_)
	group := task_group_make(&pool_)
	store := tile_store(&group, inline_workers_create())
	key := tile_store_add_source(&store, strings.clone("s"), tile_test_origin(calls))
	counted := Counted_Source {
		pool  = group,
		store = store,
		id    = data_tile_id_from_zxy(1, 0, 0),
	}
	counted.source = &counted.store.sources[key]
	counted.source.info.cover = tile_test_cover()
	added := source_tiles_add_tile(counted.source, counted.id, {}, &counted.store.ctx)
	assert(added, "a tile")
	return counted
}

counted_source_destroy :: proc(self: ^Counted_Source) {
	task_group_wait(&self.pool)
	tile_store_destroy(&self.store)
	task_group_destroy(&self.pool)
}

// A tile that the view no longer wants, but whose origin has another version,
// refreshes as an optional one; planning a cover refreshes the tiles that could
// stand in, and takes from a tile that isn't wanted what it doesn't need.
@(test)
port__tile_store__source_tiles__cover__stale_tiles_refresh_as_they_are_needed :: proc(t: ^testing.T) {
	testkit.begin(t)
	calls: Tile_Test_Calls
	counted := counted_source_make(&calls)
	defer delete(calls.necessities)
	defer counted_source_destroy(&counted)
	calls.catches_up = true
	source, id, ctx := counted.source, counted.id, &counted.store.ctx
	wanted := make(Wanted_Tiles)
	defer wanted_tiles_destroy(&wanted)
	newly_added := make(map[Data_Tile_ID]struct{})
	defer delete(newly_added)
	style_ := style({})
	defer support.arc_release(style_)
	parameters: Tile_Parameters
	storage := cover_tile_storage_make(source, ctx, style_, &parameters, &wanted, &newly_added)
	cover := &storage.cover_storage
	necessity :: proc(source: ^Source_Tiles, id: Data_Tile_ID) -> Maybe(Tile_Necessity) {
		return source_tiles_tile(source, id).load.necessity
	}

	// Asked for as wanted, then as a fallback: only a stale one that isn't
	// wanted steps down.
	_, _ = cover_storage_ensure(cover, id, .Required, TILE_LOAD_ORDER_UNWANTED)
	_, _ = cover_storage_ensure(cover, id, .Optional, TILE_LOAD_ORDER_UNWANTED)
	testing.expect_value(t, necessity(source, id), Maybe(Tile_Necessity)(.Required))
	calls.source_version = 1
	wanted_tiles_set(&wanted, {id})
	_, _ = cover_storage_ensure(cover, id, .Optional, TILE_LOAD_ORDER_UNWANTED)
	testing.expect_value(t, necessity(source, id), Maybe(Tile_Necessity)(.Required))
	testing.expect_value(t, calls.refreshes, 1)
	calls.source_version = 2
	wanted_tiles_set(&wanted, {})
	_, _ = cover_storage_ensure(cover, id, .Optional, TILE_LOAD_ORDER_UNWANTED)
	testing.expect_value(t, necessity(source, id), Maybe(Tile_Necessity)(.Optional))
	testing.expect_value(t, calls.refreshes, 2)

	// Looked at for its status, a stale tile refreshes, and steps down unless
	// wanted.
	for is_wanted, i in ([2]bool{true, false}) {
		_, _ = cover_storage_ensure(cover, id, .Required, TILE_LOAD_ORDER_UNWANTED)
		calls.source_version += 1
		wanted_tiles_set(&wanted, {id} if is_wanted else {})
		_, _ = cover_storage_status(cover, id)
		testing.expect_value(t, calls.refreshes, 3 + i)
		expected: Tile_Necessity = .Required if is_wanted else .Optional
		testing.expect_value(t, necessity(source, id), Maybe(Tile_Necessity)(expected))
	}

	// The tiles that could stand in refresh before any is told to be renderable.
	calls.source_version += 1
	none := support.Closure(proc(env: rawptr, id: Data_Tile_ID)) {
		call = proc(_: rawptr, _: Data_Tile_ID) {},
	}
	cover_storage_for_each_renderable(cover, 0, none)
	testing.expect_value(t, calls.refreshes, 4)
	cover_storage_for_each_renderable(cover, 1, none)
	testing.expect_value(t, calls.refreshes, 5)
}

// The ids of the features of layer "dots" that `source` renders in the box from
// `from` to `to`, screen points. Returns temp memory.
query :: proc(
	t: ^testing.T,
	source: ^Source_Tiles,
	view: ^View,
	from, to: Screen_Coordinate,
	volume := false,
	ground: ^Terrain_Elevation = nil,
	loc := #caller_location,
) -> []u64 {
	registry_ := registry()
	defer support.arc_release(registry_)
	style_layer, _ := mln_style.layer_make(registry_.style, "circle", "dots", "s")
	defer mln_style.layer_destroy(&style_layer)
	layer_ := render_layer(style_layer.style)
	defer render_layer_destroy(layer_)
	parameters := mln_style.property_evaluation_parameters_make(0.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_layer_evaluate(layer_, &parameters)
	// The tests' layers hit nothing: this one hits every feature it is asked of.
	vtable := layer_.vtable^
	vtable.hit = proc(
		_: ^Render_Layer,
		_: ^Query_Region,
		_: ^mln_style.Geometry_Tile_Feature,
		_: ^mln_style.Tile_Feature_Geometry_Collection,
		_: ^mln_style.Feature_State,
	) -> Hit {
		return Hit_In_Place{}
	}
	layer_.vtable = &vtable
	layers := make(Query_Layers)
	defer delete(layers)
	layers["dots"] = layer_
	options: Rendered_Query_Options
	proj_matrix := view_projection_matrix_with(view, view_near_z(view), false)
	screen := [5]Screen_Coordinate{from, {to.x, from.y}, to, {from.x, to.y}, from}
	request := Rendered_Feature_Query {
		screen      = screen[:],
		view        = view,
		layers      = &layers,
		options     = &options,
		proj_matrix = &proj_matrix,
	}
	if ground != nil {
		request.ground = Query_Ground {
			elevation = ground,
		}
	}
	results, err := source_tiles_query_rendered_features(source, &request, request.screen, volume)
	defer query_results_destroy(&results)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	ids := make([dynamic]u64, context.temp_allocator)
	for &found in results["dots"] {
		id, _ := found.feature.id.(u64)
		append(&ids, id)
	}
	return ids[:]
}

// Points at `positions`, in tile units, whose ids count from `first`.
numbered_points :: proc(first: u64, positions: ..[2]i16) -> Tile_Tile_Data {
	features := make([dynamic]Geo_Json_Feature)
	for position, i in positions {
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(position.x, position.y)),
				properties = mln_style.shared_property_map_create({}),
				id = first + u64(i),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features)
}

// A flat map returns a feature once, however many world copies show it, and the
// tiles' features by row, then from west to east across the copies.
@(test)
port__tile_store__source_tiles__query__world_copies_return_a_feature_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	testing.expect(t, transform_resize(&test.transform, {2048, 1024}) == nil)
	source_test_look_at(&test, mln_style.Lat_Lng{}, 1.0)
	view := &test.transform.state.view
	ids := [4]Data_Tile_ID {
		data_tile_id_from_zxy(1, 0, 0),
		data_tile_id_from_zxy(1, 1, 0),
		data_tile_id_from_zxy(1, 0, 1),
		data_tile_id_from_zxy(1, 1, 1),
	}
	tiles := one_tile_make(tile_store(&test.thread_pool, inline_workers_create()), .Geometry, ids[0], .Continuous)
	defer one_tile_destroy(&tiles)
	source := &tiles.store.sources[tiles.key]
	for id, i in ids {
		if i > 0 {
			one_tile_add(&tiles, id)
		}
		tiles.id = id
		tile_test_set_layers(&tiles, tile_test_layer(`{"id": "dots", "type": "circle"}`))
		// Two alike points, which are two features of one tile.
		one_tile_set_data(&tiles, numbered_points(u64(10 * (i + 1)), {4096, 4096}, {2048, 4096}))
	}
	one_tile_settle(&tiles, ids[:])
	for id in ids {
		for wrap in i16(-1) ..= 1 {
			unwrapped := Unwrapped_Tile_ID{wrap, id.canonical}
			source_tiles_insert_rendered(source, unwrapped, rendered_ideal(id))
		}
	}
	all := query(t, source, view, {0, 0}, {2048, 1024})
	// Every tile's points once, though the view shows each in two copies.
	sorted := slice.clone(all, context.temp_allocator)
	slice.sort(sorted)
	testing.expectf(t, slice.equal(sorted, []u64{10, 11, 20, 21, 30, 31, 40, 41}), "%v", all)
	rows := make([dynamic]u64, context.temp_allocator)
	for id in all {
		if len(rows) == 0 || rows[len(rows) - 1] != id / 10 {
			append(&rows, id / 10)
		}
	}
	// The view spans from the east half of the world west of the main one to
	// the west half of the one east of it: tile 1/1 comes first in each row.
	testing.expectf(t, slice.equal(rows[:], []u64{2, 1, 4, 3}), "%v", all)

	// Volume layers find what stands along the lines of sight, from the camera
	// over the view's center to the box.
	testing.expect(t, slice.equal(query(t, source, view, {900, 300}, {910, 310}), []u64{}))
	testing.expect(t, slice.equal(query(t, source, view, {900, 300}, {910, 310}, true), []u64{}))
	testing.expect(t, slice.equal(query(t, source, view, {700, 200}, {710, 210}), []u64{}))
	testing.expect(t, slice.equal(query(t, source, view, {700, 200}, {710, 210}, true), []u64{10}))
}

// On the globe a box across the antimeridian finds what lies on both sides of
// it, and only that.
@(test)
port__tile_store__source_tiles__query__a_box_crosses_the_antimeridian_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	transform_set_projection(&test.transform, view_projection_vertical_perspective())
	center, _ := mln_style.lat_lng_make(0.0, 180.0)
	source_test_look_at(&test, center, 1.0)
	view := &test.transform.state.view
	west, east := data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)
	tiles := one_tile_make(tile_store(&test.thread_pool, inline_workers_create()), .Geometry, west, .Continuous)
	defer one_tile_destroy(&tiles)
	one_tile_add(&tiles, east)
	source := &tiles.store.sources[tiles.key]
	for id in ([2]Data_Tile_ID{west, east}) {
		tiles.id = id
		tile_test_set_layers(&tiles, tile_test_layer(`{"id": "dots", "type": "circle"}`))
		// One point near the antimeridian and the equator, one at longitude 0
		// and one between.
		near, far := i16(300), i16(8000)
		if id == east {
			near, far = far, near
		}
		one_tile_set_data(&tiles, numbered_points(10 if id == west else 20, {near, 8000}, {far, 8000}, {4096, 8000}))
	}
	one_tile_settle(&tiles, {west, east})
	for id in ([2]Data_Tile_ID{west, east}) {
		source_tiles_insert_rendered(source, Unwrapped_Tile_ID{0, id.canonical}, rendered_ideal(id))
	}
	found := query(t, source, view, {216, 216}, {296, 296})
	sorted := slice.clone(found, context.temp_allocator)
	slice.sort(sorted)
	testing.expectf(t, slice.equal(sorted, []u64{10, 20}), "%v", found)

	// On ground a frame drew, whose points are all on the main world, too.
	cover := Terrain_Cover {
		source_id  = strings.clone("dem"),
		tile_size  = 512,
		tiles      = slice.clone_to_dynamic([]Terrain_Tile{{id = overscaled_tile_id_from_zxy(0, 0, 0)}}),
		dem_tiles  = make([dynamic]Data_Tile_ID),
		ranges     = elevation_ranges_default(),
		full_globe = true,
		allocator  = context.allocator,
	}
	defer terrain_cover_destroy(&cover)
	ground := terrain_elevation_create(&cover, nil, dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}), 1.0)
	defer support.arc_release(ground)
	found = query(t, source, view, {216, 216}, {296, 296}, ground = ground)
	sorted = slice.clone(found, context.temp_allocator)
	slice.sort(sorted)
	testing.expectf(t, slice.equal(sorted, []u64{10, 20}), "%v", found)

	// Its corners in space, the whole view goes by its center.
	whole := query(t, source, view, {0, 0}, {512, 512})
	testing.expectf(t, slice.contains(whole, 10) && slice.contains(whole, 20), "%v", whole)
	testing.expectf(t, !slice.contains(whole, 11) && !slice.contains(whole, 21), "%v", whole)

	// Turned aside, the antimeridian is near the globe's edge.
	center, _ = mln_style.lat_lng_make(0.0, 120.0)
	source_test_look_at(&test, center, 1.0)
	view = &test.transform.state.view
	aside := query(t, source, view, {360, 216}, {425, 296})
	testing.expectf(t, slice.contains(aside, 10) && slice.contains(aside, 20), "%v", aside)
	testing.expectf(t, !slice.contains(aside, 11) && !slice.contains(aside, 21), "%v", aside)

	// No line of sight to the globe is straight, so any feature may stand in it.
	testing.expect_value(t, len(query(t, source, view, {250, 250}, {251, 251}, true)), 6)
}

// The tests from here on are of the tile workers' lanes
// (worker_tile_workers.odin), the worker's data cache and the comparison of
// source styles (worker_job.odin), here as those have no test file of their own.

// Workers with a lane per entry of `capacities`, which drop what they are
// given: the test says when a job is done.
Lanes :: struct {
	tile_workers: Tile_Workers,
	capacities:   []int, // Borrowed: valid until the test ends.
	caches_data:  bool,
}

@(rodata)
lanes_vtable := Tile_Workers_VTable {
	lanes = proc(self: ^Tile_Workers) -> int {return len(container_of(self, Lanes, "tile_workers").capacities)},
	capacity = proc(self: ^Tile_Workers, lane: Tile_Workers_Lane) -> int {
		return container_of(self, Lanes, "tile_workers").capacities[lane]
	},
	caches_data = proc(self: ^Tile_Workers) -> bool {return container_of(self, Lanes, "tile_workers").caches_data},
	submit = proc(_: ^Tile_Workers, _: Tile_Workers_Lane, run: Job_Run, _: ^Inbox_Sender) {
		run := run
		job_run_destroy(&run)
	},
	destroy = proc(_: ^Tile_Workers) {},
}

test_inbox :: proc() -> Inbox {
	return inbox_make(support.arc_closure_from_proc(proc(_: rawptr) {}))
}

key_of :: proc(x: u32) -> Data_Key {
	return {source = Source_Key(1), tile = mln_style.canonical_tile_id_make(5, x, 0), load = 1}
}

submit :: proc(jobs: ^Jobs, lane: Tile_Workers_Lane, id: u64, inbox: ^Inbox) {
	jobs_submit(jobs, lane, Job_Run{id = id}, &inbox.sender)
}

expect_place :: proc(
	t: ^testing.T,
	jobs: ^Jobs,
	key: Data_Key,
	full: bool,
	expected_lane: Tile_Workers_Lane,
	expected_cached: bool,
	loc := #caller_location,
) {
	lane, cached, ok := jobs_place(jobs, key, full)
	testing.expect(t, ok, "a lane with room", loc = loc)
	testing.expect_value(t, lane, expected_lane, loc = loc)
	testing.expect_value(t, cached, expected_cached, loc = loc)
}

// A job goes to the lane that has its data while that has room, and else to the
// least loaded lane, which then has the data.
@(test)
port__worker__tile_workers__a_job_follows_its_data_to_a_lane_with_room :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := test_inbox()
	defer inbox_destroy(&inbox)
	capacities := [3]int{2, 2, 0}
	lanes := Lanes{{&lanes_vtable}, capacities[:], true}
	jobs := jobs_make(&lanes.tile_workers, &inbox.sender)
	defer jobs_destroy(&jobs)
	a, b := key_of(1), key_of(2)

	expect_place(t, &jobs, a, false, 0, false)
	submit(&jobs, 0, 1, &inbox)
	expect_place(t, &jobs, a, false, 0, true)
	// The worker lacked the data: the least loaded lane gets it.
	expect_place(t, &jobs, a, true, 1, false)
	expect_place(t, &jobs, a, false, 1, true)
	submit(&jobs, 1, 2, &inbox)
	submit(&jobs, 1, 3, &inbox)
	expect_place(t, &jobs, a, false, 0, false)
	expect_place(t, &jobs, b, false, 0, false)
	submit(&jobs, 0, 4, &inbox)
	_, has_room := jobs_lane(&jobs)
	testing.expect(t, !has_room)
	_, _, ok := jobs_place(&jobs, a, false)
	testing.expect(t, !ok, "no lane has room")

	done := Job_Id(u64(3))
	testing.expect(t, jobs_replied(&jobs, &done, {}))
	testing.expect(t, !jobs_replied(&jobs, &done, {}), "a job replies once")
	lane: Tile_Workers_Lane
	lane, has_room = jobs_lane(&jobs)
	testing.expect(t, has_room && lane == 1)
	expect_place(t, &jobs, a, false, 1, false)
	jobs_forget(&jobs, a)
	expect_place(t, &jobs, a, false, 1, false)
	expect_place(t, &jobs, a, false, 1, true)

	// Its worker gone, a lane has neither jobs nor data.
	jobs_lost(&jobs, 1)
	expect_place(t, &jobs, a, false, 1, false)
	lost := Job_Id(u64(2))
	testing.expect(t, !jobs_replied(&jobs, &lost, {}))
	kept := Job_Id(u64(1))
	testing.expect(t, jobs_replied(&jobs, &kept, {}))
}

// An auxiliary tile's data crosses once to each lane, and never to workers that
// keep none.
@(test)
port__worker__tile_workers__a_lane_is_sent_auxiliary_data_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := test_inbox()
	defer inbox_destroy(&inbox)
	capacities := [2]int{2, 2}
	lanes := Lanes{{&lanes_vtable}, capacities[:], true}
	jobs := jobs_make(&lanes.tile_workers, &inbox.sender)
	defer jobs_destroy(&jobs)
	a := key_of(1)
	testing.expect(t, !jobs_is_cached_on(&jobs, a, 0))
	testing.expect(t, jobs_is_cached_on(&jobs, a, 0))
	testing.expect(t, !jobs_is_cached_on(&jobs, a, 1), "another lane lacks it")
	testing.expect(t, jobs_is_cached_on(&jobs, a, 1))
	lanes.caches_data = false
	testing.expect(t, !jobs_is_cached_on(&jobs, a, 1))
	expect_place(t, &jobs, a, false, 0, false)
	expect_place(t, &jobs, a, false, 0, false)
}

// A job superseded before it starts answers without running.
@(test)
port__worker__tile_workers__the_pool_skips_a_superseded_job :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	workers := pool_workers_create(pool_workers_make(task_group_make(&pool_), 4))
	defer tile_workers_destroy(workers)
	inbox := test_inbox()
	defer inbox_destroy(&inbox)
	for skipped in ([2]bool{false, true}) {
		superseded := support.arc_create(In_Flight_Superseded{})
		sync.atomic_store_explicit(&superseded.superseded, skipped, .Relaxed)
		run := Job_Run {
			id         = u64(1),
			job        = layout_job(nil),
			superseded = superseded,
		}
		tile_workers_submit(workers, 0, run, &inbox.sender)
		pool_run_all(&pool_)
		event, answered := inbox_next(&inbox)
		defer tile_event_destroy(&event)
		reply, is_reply := &event.(Tile_Event_Reply)
		if !testing.expect(t, answered && is_reply, "a reply") do return
		body := reply.body
		reply.body = {}
		result, _ := tile_workers_decode(workers, 0, body)
		defer job_result_destroy(&result)
		failed, is_failed := result.(Job_Result_Failed)
		if !testing.expect(t, is_failed) do return
		message := "superseded" if skipped else "layout job without a tile id"
		testing.expect_value(t, failed.error.message, message)
	}
}

// `count` points. Free it with `tile_tile_data_destroy`.
points_of :: proc(count: int) -> Tile_Tile_Data {
	features := make([dynamic]Geo_Json_Feature)
	for _ in 0 ..< count {
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(1), i16(1))),
				properties = mln_style.shared_property_map_create({}),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features)
}

// A layout of `data` without layers. nil: of a tile without data.
layout_job :: proc(data: Maybe(Data_Input), aux: ..Aux_Tile_Input) -> Layout_Job {
	aux_tiles := make([dynamic]Aux_Tile_Input)
	append(&aux_tiles, ..aux)
	return {
		style = style({}),
		available_images = support.arc_create(
			mln_style.Shared_Sorted_Set(string) {
				sorted_set = mln_style.sorted_set_make(string, mln_style.value_object_destroy_key),
			},
			mln_style.shared_sorted_set_destroy,
		),
		data = data.? or_else Data_Input(Data_Input_Full{key = key_of(0)}),
		aux_tiles = aux_tiles,
		params = {mode = .Static, pixel_ratio = 1.0},
		resolved = support.arc_create(resolved_default(), resolved_destroy),
	}
}

// Whether the job lays out, rather than answer that the worker lacks data.
lays_out :: proc(cache: ^Data_Cache, job: Layout_Job) -> bool {
	laid := false
	run := Job_Run {
		id = Job_Id_Tile{tile = {source = Source_Key(1), id = data_tile_id_from_zxy(5, 0, 0)}, generation = 1},
		job = job,
	}
	run_job(run, cache, nil, support.task_make(&laid, proc(laid: ^^bool, done: Run_Job_Done) {
			done := done
			_, laid^^ = done.reply.result.(Layout_Output)
			job_reply_destroy(&done.reply)
		}))
	return laid
}

// The cache keeps the data that jobs used last, up to its budget, but always the
// data just added.
@(test)
port__worker__job__the_data_cache_keeps_the_data_used_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	size := size_of(Geo_Json_Feature) + 4
	cache := data_cache_make(2 * size)
	defer data_cache_destroy(&cache)
	full :: proc(x: u32, count := 1) -> Data_Input {
		return Data_Input_Full{key = key_of(x), data = points_of(count)}
	}
	testing.expect(t, !lays_out(&cache, layout_job(key_of(1))), "data it never had")
	testing.expect(t, lays_out(&cache, layout_job(full(1))))
	testing.expect(t, lays_out(&cache, layout_job(full(2))))
	testing.expect_value(t, cache.retained, 2 * size)
	testing.expect(t, lays_out(&cache, layout_job(key_of(1))), "still kept, and used now")
	testing.expect(t, lays_out(&cache, layout_job(full(3))))
	testing.expect(t, key_of(1) in cache.entries && key_of(2) not_in cache.entries && key_of(3) in cache.entries)
	testing.expect(t, lays_out(&cache, layout_job(full(3))), "added again")
	testing.expect_value(t, cache.retained, 2 * size)
	testing.expect(t, lays_out(&cache, layout_job(full(4, 5))), "over the budget alone")
	testing.expect_value(t, cache.retained, 5 * size)
	testing.expect_value(t, len(cache.entries), 1)
	testing.expect(t, key_of(4) in cache.entries)
}

// A tile cut from an ancestor counts as its share of the ancestor's data.
@(test)
port__worker__job__a_cut_tile_takes_its_share_of_the_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	cache := data_cache_make(DEFAULT_DATA_CACHE_BYTES)
	defer data_cache_destroy(&cache)
	cut, is_cut := cut_of(mln_style.canonical_tile_id_make(2, 1, 1), 0)
	testing.expect(t, is_cut)
	ancestor := support.arc_create(ancestor_make(points_of(32)), ancestor_destroy)
	data: Tile_Tile_Data = support.arc_create(cut_data_make(ancestor, cut), cut_data_destroy)
	testing.expect(t, lays_out(&cache, layout_job(Data_Input_Full{key = key_of(1), data = data})))
	testing.expect_value(t, cache.retained, 2 * (size_of(Geo_Json_Feature) + 4))
}

// A job whose auxiliary tile's data the worker lacks asks for it too.
@(test)
port__worker__job__missing_auxiliary_data_needs_sending :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	cache := data_cache_make(DEFAULT_DATA_CACHE_BYTES)
	defer data_cache_destroy(&cache)
	key := key_of(9)
	testing.expect(t, !lays_out(&cache, layout_job(nil, Aux_Tile_Input{Source_Key(2), key})))
	testing.expect(t, lays_out(&cache, layout_job(nil, {Source_Key(2), Data_Input_Full{key, points_of(1)}})))
	testing.expect(t, lays_out(&cache, layout_job(nil, Aux_Tile_Input{Source_Key(2), key})))
}

// A source's style is reused only while each of its values stays the same, and
// its text's glyphs only with the same glyphs URL and font faces.
@(test)
port__worker__job__a_source_style_tells_its_values_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := style({}), style({})
	defer support.arc_release(a)
	defer support.arc_release(b)
	is :: proc(
		self: ^Source_Style,
		transforms: ^Source_Transforms,
		global_state: ^mln_style.Shared_Global_State_Map = nil,
		font_faces: ^Shared_Font_Faces = nil,
		glyph_url := "glyphs/{fontstack}/{range}.pbf",
	) -> bool {
		return source_style_is(self, {}, transforms, global_state, font_faces, glyph_url, &self.world)
	}
	testing.expect(t, is(a, b.transforms), "equal transforms")
	append(&b.transforms.external_aux, Source_Key(3))
	testing.expect(t, !is(a, b.transforms), "other transforms")
	testing.expect(t, !is(a, a.transforms, glyph_url = "other"), "another glyphs URL")
	state := support.arc_create(mln_style.Shared_Global_State_Map{})
	defer support.arc_release(state)
	testing.expect(t, !is(a, a.transforms, state), "a global state")
	faces := shared_font_faces_create({})
	testing.expect(t, !is(a, a.transforms, nil, faces), "font faces")

	testing.expect(t, source_style_glyphs_as(a, b))
	b.font_faces = faces
	testing.expect(t, !source_style_glyphs_as(a, b), "other font faces")
	support.arc_release(b.font_faces)
	b.font_faces = nil
	delete(b.glyph_url)
	b.glyph_url = strings.clone("other")
	testing.expect(t, !source_style_glyphs_as(a, b), "another glyphs URL")
}
