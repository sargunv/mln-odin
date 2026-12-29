#+test
#+private file
package mln_engine

// The discovery memo, which keeps what a job that answered `Dependencies`
// discovered for the job's resume.

import "base:runtime"
import "core:container/queue"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Job `generation` of tile 2/`x`/0.
id :: proc(x: u32, generation: u64) -> Job_Id {
	return Job_Id_Tile {
		tile = Job_Tile_Key{source = Source_Key(1), id = data_tile_id_from_zxy(2, x, 0)},
		generation = generation,
	}
}

params :: proc() -> Layout_Params {
	return {
		mode = .Static,
		pixel_ratio = 1.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		first_load = true,
	}
}

// A strong reference; release it with `support.arc_release`.
images :: proc() -> ^mln_style.Shared_Sorted_Set(string) {
	return support.arc_create(
		mln_style.Shared_Sorted_Set(string) {
			sorted_set = mln_style.sorted_set_make(string, proc(item: ^string) {delete(item^)}),
		},
		mln_style.shared_sorted_set_destroy,
	)
}

// An entry for `style_` and `images_`, of a tile without data. Free it with
// `memoized_destroy`.
memoized :: proc(
	t: ^testing.T,
	style_: ^Source_Style,
	images_: ^mln_style.Shared_Sorted_Set(string),
	loc := #caller_location,
) -> Memoized {
	input := Layout_Input {
		id               = overscaled_tile_id_from_zxy(0, 0, 0),
		primary_source   = Source_Key(1),
		layers           = nil,
		groups           = source_style_layer_groups(style_),
		transforms       = style_.transforms,
		aux_tiles        = {},
		global_state     = nil,
		font_faces       = nil,
		glyph_pbfs       = true,
		world            = &style_.world,
		available_images = &images_.sorted_set,
		params           = params(),
	}
	defer layout_input_destroy(&input)
	discovered, err := discover(&input)
	if err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&text, err)
		testing.expectf(t, false, "a discovery: %s", strings.to_string(text), loc = loc)
	}
	return {
		style = support.arc_clone(style_),
		available_images = support.arc_clone(images_),
		discovered = discovered,
		deps = dependencies_default(),
	}
}

// One point. Free it with `tile_tile_data_destroy`.
point :: proc() -> Tile_Tile_Data {
	return shared_geo_json_features_create(
		slice.clone_to_dynamic(
			[]Geo_Json_Feature {
				{
					geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(100), i16(100))),
					properties = mln_style.shared_property_map_create({}),
					id = mln_style.Identifier_Null{},
					destroy_p = mln_style.shared_property_map_release,
				},
			},
		),
	)
}

// The reply to job `id_`, which lays out a tile of one point with `style_`,
// `images_` and `resolved`, with `memo`. Takes ownership of `resolved`. Free the
// result with `job_result_destroy`; not ok after a failed check.
run :: proc(
	t: ^testing.T,
	memo: ^Discovery_Memo,
	id_: Job_Id,
	style_: ^Source_Style,
	images_: ^mln_style.Shared_Sorted_Set(string),
	resolved: Resolved,
	loc := #caller_location,
) -> (
	result: Job_Result,
	ok: bool,
) {
	tile, is_tile := job_id_tile(id_)
	if !testing.expect(t, is_tile, "tile job", loc = loc) {
		unused := resolved
		resolved_destroy(&unused)
		return
	}
	key := Data_Key {
		source = tile.source,
		tile   = mln_style.canonical_tile_id_make(2, tile.id.canonical.x, 0),
		load   = 1,
	}
	job := Layout_Job {
		style = support.arc_clone(style_),
		available_images = support.arc_clone(images_),
		data = Data_Input_Full{key = key, data = point()},
		aux_tiles = make([dynamic]Aux_Tile_Input),
		params = params(),
		resolved = support.arc_create(resolved, resolved_destroy),
	}
	sender, reply := support.channel_make(Job_Result, job_result_destroy)
	defer support.receiver_destroy(&reply)
	run_ := Job_Run {
		id         = id_,
		job        = job,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	run_job(run_, nil, memo, support.task_make(sender, proc(sender: ^support.Sender(Job_Result), done: Run_Job_Done) {
			_ = support.sender_send(sender^, done.reply.result)
		}, proc(sender: ^support.Sender(Job_Result)) {
			support.sender_destroy(sender)
		}))
	received: bool
	result, received, _ = support.receiver_try_recv(reply)
	ok = testing.expect(t, received, "a reply before returning", loc = loc)
	return
}

// Destroys what it took.
takes :: proc(
	memo: ^Discovery_Memo,
	id_: Job_Id,
	style_: ^Source_Style,
	images_: ^mln_style.Shared_Sorted_Set(string),
) -> bool {
	taker := id_
	discovered, deps, ok := discovery_memo_take(memo, &taker, style_, images_)
	discovered_destroy(&discovered)
	dependencies_destroy(&deps)
	return ok
}

// A job that answers `Dependencies` leaves what it discovered for its resume,
// which takes it.
@(test)
worker__job__tests__a_job_that_needs_dependencies_leaves_its_discovery_for_its_resume :: proc(t: ^testing.T) {
	testkit.begin(t)
	memo := discovery_memo_make(4)
	defer discovery_memo_destroy(&memo)
	json, json_err := serde_json.from_str(`{"id": "icons", "type": "symbol", "layout": {"icon-image": "a"}}`)
	if !testing.expectf(t, json_err == nil, "%v", json_err) {
		return
	}
	icons := layer(json)
	defer erased_evaluated_layer_release(icons)
	style_ := style({icons})
	defer support.arc_release(style_)
	images_ := images()
	defer support.arc_release(images_)

	first, first_ok := run(t, &memo, id(0, 1), style_, images_, resolved_default())
	defer job_result_destroy(&first)
	if !first_ok {
		return
	}
	needs, needs_deps := &first.(Dependencies)
	if !testing.expect(t, needs_deps, "expected the dependencies") {
		return
	}
	first_id := id(0, 1)
	discovered, kept, taken := discovery_memo_take(&memo, &first_id, style_, images_)
	defer discovered_destroy(&discovered)
	defer dependencies_destroy(&kept)
	if !testing.expect(t, taken, "the first try's discovery") {
		return
	}
	testing.expect_value(t, len(kept.images), len(needs.images))
	for image, needed in needs.images {
		type, found := kept.images[image]
		testing.expectf(t, found && type == needed, "%s: %v, %v != %v", image, found, type, needed)
	}

	second, second_ok := run(t, &memo, id(0, 2), style_, images_, resolved_default())
	defer job_result_destroy(&second)
	if !second_ok {
		return
	}
	_, needs_deps = second.(Dependencies)
	if !testing.expect(t, needs_deps, "expected the dependencies") {
		return
	}
	missing := resolved_default()
	mln_style.sorted_set_insert(&missing.missing_images, strings.clone("a"))
	resumed, resumed_ok := run(t, &memo, id(0, 2), style_, images_, missing)
	defer job_result_destroy(&resumed)
	if !resumed_ok {
		return
	}
	_, laid := resumed.(Layout_Output)
	testing.expect(t, laid)
	sync.guard(&memo.entries_mutex)
	testing.expect(t, queue.len(memo.entries) == 0, "the resume took the entry and kept nothing")
}

// A take serves only a job of the entry's generation, style and images, and
// removes the entry of its tile whether it serves it or not.
@(test)
worker__job__tests__an_entry_serves_only_the_job_of_its_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_ := style({})
	defer support.arc_release(style_)
	images_ := images()
	defer support.arc_release(images_)
	other_style := style({})
	defer support.arc_release(other_style)
	other_images := images()
	defer support.arc_release(other_images)
	Case :: struct {
		name:         string,
		taker:        Job_Id,
		style_taken:  ^Source_Style,
		images_taken: ^mln_style.Shared_Sorted_Set(string),
		served:       bool,
		stays:        bool,
	}
	cases := [?]Case {
		{"the same job", id(0, 1), style_, images_, true, false},
		{"another generation", id(0, 2), style_, images_, false, false},
		{"another style", id(0, 1), other_style, images_, false, false},
		{"other images", id(0, 1), style_, other_images, false, false},
		{"another tile", id(1, 1), style_, images_, false, true},
	}
	for c in cases {
		memo := discovery_memo_make(4)
		defer discovery_memo_destroy(&memo)
		discovery_memo_keep(&memo, id(0, 1), memoized(t, style_, images_))
		served := takes(&memo, c.taker, c.style_taken, c.images_taken)
		testing.expectf(t, served == c.served, "%s: %v != %v", c.name, served, c.served)
		stays := takes(&memo, id(0, 1), style_, images_)
		testing.expectf(t, stays == c.stays, "%s: the entry stays: %v != %v", c.name, stays, c.stays)
	}
}

// Past its capacity, the memo destroys its oldest entries.
@(test)
worker__job__tests__the_memo_keeps_its_latest_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	memo := discovery_memo_make(2)
	defer discovery_memo_destroy(&memo)
	style_ := style({})
	defer support.arc_release(style_)
	images_ := images()
	defer support.arc_release(images_)
	for x in u32(0) ..< 3 {
		discovery_memo_keep(&memo, id(x, 1), memoized(t, style_, images_))
	}
	kept: [3]bool
	for x in u32(0) ..< 3 {
		kept[x] = takes(&memo, id(x, 1), style_, images_)
	}
	testing.expect_value(t, kept, [3]bool{false, true, true})
}

// What the `done` of a job was given.
Reply_Log :: struct {
	replies:  int,
	// How often the captures of `done` were released.
	released: int,
	id:       Job_Id,
	result:   Job_Result, // Owned.
}

// Runs `job`, which it takes ownership of, as job `id_`, without a cache or a
// memo, and checks that it replied once, as `id_`, before returning. The caller
// owns the result: free it with `job_result_destroy`.
reply_to :: proc(t: ^testing.T, name: string, id_: Job_Id, job: Job, loc := #caller_location) -> Job_Result {
	log_: Reply_Log
	run_ := Job_Run {
		id         = id_,
		job        = job,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	run_job(run_, nil, nil, support.task_make(&log_, proc(log_: ^^Reply_Log, done: Run_Job_Done) {
			job_result_destroy(&log_^.result)
			log_^.replies += 1
			log_^.id = done.reply.id
			log_^.result = done.reply.result
		}, proc(log_: ^^Reply_Log) {log_^.released += 1}))
	testing.expectf(t, log_.replies == 1, "%s: %d replies", name, log_.replies, loc = loc)
	testing.expectf(t, log_.released == 1, "%s: released %d times", name, log_.released, loc = loc)
	testing.expectf(t, log_.id == id_, "%s: %v replied", name, log_.id, loc = loc)
	return log_.result
}

// Checks that `reply_to`'s result is a failure with `message`.
expect_failure :: proc(t: ^testing.T, name: string, id_: Job_Id, job: Job, message: string, loc := #caller_location) {
	result := reply_to(t, name, id_, job, loc)
	defer job_result_destroy(&result)
	failed, ok := result.(Job_Result_Failed)
	if testing.expectf(t, ok, "%s: didn't fail", name, loc = loc) {
		testing.expectf(t, failed.error.message == message, "%s: %q", name, failed.error.message, loc = loc)
	}
}

// How a resource decodes, by its `kind`: with an error, into two images of
// which the first can't be decoded, into two images, and into its layout alone.
RESOURCE_FAILS :: 0
RESOURCE_BROKEN_IMAGE :: 1
RESOURCE_IMAGES :: 2
RESOURCE_LAYOUT :: 3

Resource_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

@(rodata)
resource_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = resource_handler_create_instance,
	decode_resource = resource_handler_decode_resource,
}

resource_handler_create_instance :: proc(
	self: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	panic("unreachable")
}

resource_handler_decode_resource :: proc(
	self: ^Dynamic_Layer_Handler,
	kind: u32,
	url: string,
	bytes_: []u8,
	out: ^Resource_Decode_Builder,
) -> mln_style.Error {
	switch kind {
	case RESOURCE_BROKEN_IMAGE:
		resource_decode_builder_add_encoded_image(out, {1, 2, 3}, true)
		resource_decode_builder_add_encoded_image(out, bytes_, true)
	case RESOURCE_IMAGES:
		resource_decode_builder_add_encoded_image(out, bytes_, true)
		resource_decode_builder_add_encoded_image(out, bytes_, false)
	case RESOURCE_LAYOUT:
		resource_decode_builder_set_layout(out, {4, 5})
	case:
		// What the handler had made goes with the failure.
		resource_decode_builder_set_layout(out, {4, 5})
		return mln_style.error_failed("a broken resource")
	}
	return nil
}

// Every kind of job, and every way it can fail, replies exactly once and
// releases what `done` captured.
@(test)
port__worker__job__a_job_replies_once_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	style_ := style({})
	defer support.arc_release(style_)
	images_ := images()
	defer support.arc_release(images_)
	key := Data_Key {
		source = Source_Key(1),
		tile   = mln_style.canonical_tile_id_make(2, 0, 0),
		load   = 1,
	}
	layout_of :: proc(style_: ^Source_Style, images_: ^mln_style.Shared_Sorted_Set(string), data: Data_Input) -> Job {
		return Layout_Job {
			style = support.arc_clone(style_),
			available_images = support.arc_clone(images_),
			data = data,
			aux_tiles = make([dynamic]Aux_Tile_Input),
			params = params(),
			resolved = support.arc_create(resolved_default(), resolved_destroy),
		}
	}

	needs_data := reply_to(t, "data no cache holds", id(0, 1), layout_of(style_, images_, key))
	defer job_result_destroy(&needs_data)
	_, is_needs_data := needs_data.(Job_Result_Needs_Data)
	testing.expect(t, is_needs_data)
	laid := reply_to(t, "a layout", id(0, 1), layout_of(style_, images_, Data_Input_Full{key = key, data = point()}))
	defer job_result_destroy(&laid)
	_, is_laid := laid.(Layout_Output)
	testing.expect(t, is_laid)
	expect_failure(
		t,
		"a layout without a tile",
		u64(1),
		layout_of(style_, images_, Data_Input_Full{key = key}),
		"layout job without a tile id",
	)

	garbage :: proc() -> mln_wire.Payload {
		return slice.clone_to_dynamic([]u8{1, 2, 3})
	}
	expect_failure(t, "a raster of no image", id(0, 1), Job_Raster{data = garbage()}, UNSUPPORTED)
	expect_failure(
		t,
		"a DEM of no image",
		id(0, 1),
		Job_Dem{data = garbage(), encoding = mln_style.Raster_Encoding_Mapbox{}},
		UNSUPPORTED,
	)

	style_type, err := mln_style.dynamic_style_layer_type_create(
		{info = mln_style.Layer_Type_Info{name = "test:resource", source = .Geometry, from_json = true}},
	)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	handler := support.arc_create(Resource_Handler{})
	handler.dynamic_layer_handler = {
		owner  = &handler.arc,
		vtable = &resource_handler_vtable,
	}
	layer_type := dynamic_layer_type_create(Dynamic_Layer_Config{style = style_type}, &handler.dynamic_layer_handler)
	defer support.arc_release(layer_type)
	png_bytes := png_(2, 2)
	defer support.arc_release(png_bytes)
	resource_of :: proc(layer_type: ^Dynamic_Layer_Type, png_bytes: Data, kind: u32) -> Job {
		return Job_Resource {
			layer_type = support.arc_clone(layer_type),
			kind = kind,
			url = strings.clone("resource"),
			bytes = support.arc_clone(png_bytes),
			allocator = context.allocator,
		}
	}
	expect_failure(
		t,
		"a resource that fails",
		u64(1),
		resource_of(layer_type, png_bytes, RESOURCE_FAILS),
		"a broken resource",
	)
	expect_failure(
		t,
		"a resource with a broken image",
		u64(1),
		resource_of(layer_type, png_bytes, RESOURCE_BROKEN_IMAGE),
		UNSUPPORTED,
	)
	decoded := reply_to(t, "a resource with images", u64(1), resource_of(layer_type, png_bytes, RESOURCE_IMAGES))
	defer job_result_destroy(&decoded)
	with_images, is_decoded := &decoded.(Decoded_Resource)
	if testing.expect(t, is_decoded) && testing.expect_value(t, len(with_images.images), 2) {
		testing.expect(t, with_images.images[0].premultiplied && !with_images.images[1].premultiplied)
	}
	plain := reply_to(t, "a resource without images", u64(1), resource_of(layer_type, png_bytes, RESOURCE_LAYOUT))
	defer job_result_destroy(&plain)
	without_images, is_plain := &plain.(Decoded_Resource)
	if testing.expect(t, is_plain) {
		testing.expect_value(t, len(without_images.images), 0)
		testing.expect(t, slice.equal(without_images.layout[:], []u8{4, 5}))
	}
}

// The lanes of `Jobs`, the replies of the pool's and the inline workers, and
// the workers' data cache.

// Workers of `lanes` that keep tile data and never reply.
Silent_Workers :: struct {
	tile_workers: Tile_Workers,
	capacities:   [3]int,
	caches:       bool,
	connected:    int,
	submitted:    [3]int,
}

@(rodata)
silent_workers_vtable := Tile_Workers_VTable {
	connect = proc(self: ^Tile_Workers, _: ^Inbox_Sender) {
		silent_workers(self).connected += 1
	},
	lanes = proc(self: ^Tile_Workers) -> int {
		return len(silent_workers(self).capacities)
	},
	capacity = proc(self: ^Tile_Workers, lane: Tile_Workers_Lane) -> int {
		return silent_workers(self).capacities[int(lane)]
	},
	caches_data = proc(self: ^Tile_Workers) -> bool {
		return silent_workers(self).caches
	},
	submit = proc(self: ^Tile_Workers, lane: Tile_Workers_Lane, run: Job_Run, _: ^Inbox_Sender) {
		run := run
		job_run_destroy(&run)
		silent_workers(self).submitted[int(lane)] += 1
	},
	bytes = proc(self: ^Tile_Workers) -> (sent, received: u64) {
		return 900, 401
	},
	destroy = proc(self: ^Tile_Workers) {
		free(silent_workers(self))
	},
}

silent_workers :: proc(self: ^Tile_Workers) -> ^Silent_Workers {
	return container_of(self, Silent_Workers, "tile_workers")
}

silent_workers_create :: proc(capacities: [3]int, caches: bool) -> ^Silent_Workers {
	return new_clone(
		Silent_Workers{tile_workers = {vtable = &silent_workers_vtable}, capacities = capacities, caches = caches},
	)
}

// An inbox that wakes no one.
quiet_inbox :: proc() -> Inbox {
	return inbox_make(support.arc_closure_from_proc(proc(env: rawptr) {}))
}

key :: proc(load: u64) -> Data_Key {
	return {source = Source_Key(1), tile = mln_style.canonical_tile_id_make(2, 0, 0), load = load}
}

tile_job :: proc(generation: u64) -> Job_Id {
	return Job_Id_Tile {
		tile = Job_Tile_Key{source = Source_Key(1), id = data_tile_id_from_zxy(2, 0, 0)},
		generation = generation,
	}
}

// A job that fails: a raster tile's of no image.
broken_run :: proc(id: Job_Id, superseded := false) -> Job_Run {
	return {
		id = id,
		job = Job_Raster{data = slice.clone_to_dynamic([]u8{1, 2, 3})},
		superseded = support.arc_create(In_Flight_Superseded{superseded = superseded}),
	}
}

expect_place :: proc(
	t: ^testing.T,
	jobs: ^Jobs,
	key: Data_Key,
	full: bool,
	lane: Tile_Workers_Lane,
	cached: bool,
	loc := #caller_location,
) {
	at, has, ok := jobs_place(jobs, key, full)
	testing.expectf(t, ok && at == lane && has == cached, "%v, %v, %v", at, has, ok, loc = loc)
}

// A job goes to the lane that has its data while that has room, or else to the
// least loaded one, which has the data from then on.
@(test)
port__worker__tile_workers__jobs_go_to_the_lane_of_their_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	workers := silent_workers_create({2, 2, 1}, true)
	jobs := jobs_make(&workers.tile_workers, &inbox.sender)
	defer jobs_destroy(&jobs)
	testing.expect_value(t, workers.connected, 1)
	testing.expect(t, jobs_is_idle(&jobs))

	expect_place(t, &jobs, key(1), false, 0, false)
	expect_place(t, &jobs, key(1), false, 0, true)
	expect_place(t, &jobs, key(1), true, 0, false)
	jobs_submit(&jobs, 0, broken_run(tile_job(1)), &inbox.sender)
	testing.expect(t, !jobs_is_idle(&jobs))
	// The first of the least loaded lanes.
	expect_place(t, &jobs, key(2), false, 1, false)
	expect_place(t, &jobs, key(1), false, 0, true)
	jobs_submit(&jobs, 0, broken_run(tile_job(2)), &inbox.sender)
	// Lane 0 is full, so the data moves on.
	expect_place(t, &jobs, key(1), false, 1, false)
	expect_place(t, &jobs, key(1), false, 1, true)
	jobs_forget(&jobs, key(1))
	expect_place(t, &jobs, key(1), false, 1, false)

	testing.expect(t, jobs_is_cached_on(&jobs, key(2), 1))
	testing.expect(t, !jobs_is_cached_on(&jobs, key(2), 2))
	testing.expect(t, jobs_is_cached_on(&jobs, key(2), 2))

	for lane, i in ([3]Tile_Workers_Lane{1, 2, 1}) {
		least, has_room := jobs_lane(&jobs)
		testing.expect(t, has_room && least == lane)
		jobs_submit(&jobs, lane, broken_run(tile_job(3 + u64(i))), &inbox.sender)
	}
	_, has_room := jobs_lane(&jobs)
	testing.expect(t, !has_room)
	_, _, placed := jobs_place(&jobs, key(3), false)
	testing.expect(t, !placed)

	// A lost lane's jobs and data go.
	jobs_lost(&jobs, 1)
	expect_place(t, &jobs, key(1), false, 1, false)
	gone, kept := tile_job(3), tile_job(1)
	testing.expect(t, !jobs_replied(&jobs, &gone, {}))
	testing.expect(t, jobs_replied(&jobs, &kept, {}))
	testing.expect(t, !jobs_replied(&jobs, &kept, {}))
	testing.expect_value(t, workers.submitted, [3]int{2, 2, 1})

	next := silent_workers_create({1, 0, 0}, false)
	jobs_set_workers(&jobs, &next.tile_workers, &inbox.sender)
	testing.expect_value(t, next.connected, 1)
	testing.expect(t, jobs_is_idle(&jobs))
	expect_place(t, &jobs, key(1), false, 0, false)
	expect_place(t, &jobs, key(1), false, 0, false)
	testing.expect(t, !jobs_is_cached_on(&jobs, key(1), 0))
	testing.expect_value(t, len(jobs.hints), 0)
}

// Past `MAX_HINTS` keys, the jobs forget every lane.
@(test)
port__worker__tile_workers__hints_go_all_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	workers := silent_workers_create({1, 1, 1}, true)
	jobs := jobs_make(&workers.tile_workers, &inbox.sender)
	defer jobs_destroy(&jobs)
	for load in u64(0) ..< 4096 {
		expect_place(t, &jobs, key(load), false, 0, false)
	}
	expect_place(t, &jobs, key(0), false, 0, true)
	expect_place(t, &jobs, key(4096), false, 0, false)
	testing.expect_value(t, len(jobs.hints), 1)
	expect_place(t, &jobs, key(0), false, 0, false)
}

@(test)
port__worker__tile_workers__the_stats_are_one_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	workers := silent_workers_create({8, 0, 0}, true)
	jobs := jobs_make(&workers.tile_workers, &inbox.sender)
	defer jobs_destroy(&jobs)
	jobs_log_stats(&jobs)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)

	for generation in u64(0) ..< 4 {
		jobs_submit(&jobs, 0, broken_run(tile_job(generation)), &inbox.sender)
	}
	results := [3]Job_Result{dependencies_default(), Job_Result_Needs_Data{}, Decoded_Resource{}}
	for result, generation in results {
		id := tile_job(u64(generation))
		times := Job_Times {
			discover = 1500 * time.Microsecond,
			build    = 3 * time.Millisecond,
		}
		testing.expect(t, jobs_replied(&jobs, &id, times))
		decoded, ok := jobs_decode(&jobs, 0, reply_body_result(result))
		testing.expect(t, ok)
		job_result_destroy(&decoded)
	}
	jobs_log_stats(&jobs)
	line ::
		"Tile job timing summary=tile jobs: 4 submitted, 3 replied, 33.3% NeedsDeps, 33.3% NeedsData, " +
		"discovery 33.3% of 13.5 ms layout, 225 B sent and 133 B received per job"
	testing.expect_value(t, log_capture_count(&logs, .Info, LOG_TARGET_TIMING, line), 1)
}

// The failure that `event`, a job's reply, carries. Destroys the event.
expect_reply_failure :: proc(
	t: ^testing.T,
	workers: ^Tile_Workers,
	inbox: ^Inbox,
	id: Job_Id,
	message: string,
	loc := #caller_location,
) {
	event, ok := inbox_next(inbox)
	defer tile_event_destroy(&event)
	reply, is_reply := &event.(Tile_Event_Reply)
	if !testing.expect(t, ok && is_reply, "a reply", loc = loc) {
		return
	}
	testing.expect(t, reply.id == id, loc = loc)
	body := reply.body
	reply.body = {}
	result, decoded := tile_workers_decode(workers, reply.lane, body)
	defer job_result_destroy(&result)
	failed, is_failed := result.(Job_Result_Failed)
	if testing.expect(t, decoded && is_failed, "a failure", loc = loc) {
		testing.expect_value(t, failed.error.message, message, loc = loc)
	}
}

// A job on a pool replies once it runs, without running if it was superseded
// before; one that the pool discards releases what it holds and never replies.
@(test)
port__worker__tile_workers__pool_jobs_reply_or_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	pool := pool_local()
	defer pool_destroy(&pool)
	workers := pool_workers_create(pool_workers_make(task_group_make(&pool), 8))
	defer tile_workers_destroy(workers)
	testing.expect_value(t, tile_workers_lanes(workers), 1)
	testing.expect_value(t, tile_workers_capacity(workers, 0), 8)
	testing.expect(t, !tile_workers_caches_data(workers))

	tile_workers_submit(workers, 0, broken_run(tile_job(1)), &inbox.sender)
	tile_workers_submit(workers, 0, broken_run(tile_job(2), superseded = true), &inbox.sender)
	_, early := inbox_next(&inbox)
	testing.expect(t, !early, "a reply before the job ran")
	pool_run_all(&pool)
	expect_reply_failure(t, workers, &inbox, tile_job(1), UNSUPPORTED)
	expect_reply_failure(t, workers, &inbox, tile_job(2), "superseded")

	dropped := broken_run(tile_job(3))
	flag := support.arc_clone(dropped.superseded)
	defer support.arc_release(flag)
	tile_workers_submit(workers, 0, dropped, &inbox.sender)
	testing.expect_value(t, support.arc_strong_count(flag), 2)
	pool_shut_down(&pool)
	testing.expect_value(t, support.arc_strong_count(flag), 1)
	testing.expect(t, !sync.atomic_load_explicit(&flag.superseded, .Relaxed))
	_, late := inbox_next(&inbox)
	testing.expect(t, !late, "a reply of a dropped job")
}

// The inline workers reply before `submit` returns.
@(test)
port__worker__tile_workers__inline_jobs_reply_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := quiet_inbox()
	defer inbox_destroy(&inbox)
	workers := inline_workers_create()
	defer tile_workers_destroy(workers)
	testing.expect_value(t, tile_workers_capacity(workers, 0), max(int))
	tile_workers_submit(workers, 0, broken_run(u64(7)), &inbox.sender)
	expect_reply_failure(t, workers, &inbox, u64(7), UNSUPPORTED)
}

// Whether a job on `data` lays out with `cache`; false for one that needs its
// data. Takes ownership of `data`.
lays_out :: proc(t: ^testing.T, cache: ^Data_Cache, data: Data_Input, loc := #caller_location) -> bool {
	style_ := style({})
	images := support.arc_create(
		mln_style.Shared_Sorted_Set(string) {
			sorted_set = mln_style.sorted_set_make(string, proc(item: ^string) {delete(item^)}),
		},
		mln_style.shared_sorted_set_destroy,
	)
	job := Layout_Job {
		style = style_,
		available_images = images,
		data = data,
		aux_tiles = make([dynamic]Aux_Tile_Input),
		params = {
			mode = .Static,
			pixel_ratio = 1,
			subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
			first_load = true,
		},
		resolved = support.arc_create(resolved_default(), resolved_destroy),
	}
	reply: Job_Reply
	defer job_reply_destroy(&reply)
	run := Job_Run {
		id         = tile_job(1),
		job        = job,
		superseded = support.arc_create(In_Flight_Superseded{}),
	}
	run_job(run, cache, nil, support.task_make(&reply, proc(reply: ^^Job_Reply, done: Run_Job_Done) {
			reply^^ = done.reply
		}))
	laid: bool
	#partial switch _ in reply.result {
	case Layout_Output:
		laid = true
	case Job_Result_Needs_Data:
	case:
		testing.expect(t, false, "neither a layout nor a miss", loc = loc)
	}
	return laid
}

// The data of one point, as the load `load` carries it.
full :: proc(load: u64) -> Data_Input {
	features := slice.clone_to_dynamic(
		[]Geo_Json_Feature {
			{
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(100), i16(100))),
				properties = mln_style.shared_property_map_create({}),
				id = strings.clone("point"),
				destroy_p = mln_style.shared_property_map_release,
			},
		},
	)
	return Data_Input_Full{key = key(load), data = Tile_Tile_Data(shared_geo_json_features_create(features))}
}

// A worker's cache keeps the data that its jobs last used, up to its budget,
// and the last job's data whatever its size.
@(test)
port__worker__job__the_cache_keeps_the_last_used_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := data_cache_make(DEFAULT_DATA_CACHE_BYTES)
	defer data_cache_destroy(&cache)
	testing.expect(t, !lays_out(t, &cache, key(1)))
	testing.expect(t, lays_out(t, &cache, full(1)))
	one := cache.retained
	testing.expect_value(t, one, size_of(Geo_Json_Feature) + 4)
	// The same load again takes the place of its data.
	testing.expect(t, lays_out(t, &cache, full(1)))
	testing.expect_value(t, cache.retained, one)

	cache.budget = 2 * one
	testing.expect(t, lays_out(t, &cache, full(2)))
	testing.expect(t, lays_out(t, &cache, key(1)))
	testing.expect(t, lays_out(t, &cache, full(3)))
	testing.expect_value(t, cache.retained, 2 * one)
	testing.expect(t, !lays_out(t, &cache, key(2)))
	testing.expect(t, lays_out(t, &cache, key(1)))
	testing.expect(t, lays_out(t, &cache, key(3)))

	cache.budget = 0
	testing.expect(t, lays_out(t, &cache, full(4)))
	testing.expect_value(t, cache.retained, one)
	testing.expect(t, lays_out(t, &cache, key(4)))
	testing.expect(t, !lays_out(t, &cache, key(3)))
	// A tile without data has nothing to keep.
	testing.expect(t, lays_out(t, &cache, Data_Input_Full{key = key(5)}))
	testing.expect(t, !lays_out(t, &cache, key(5)))
}
