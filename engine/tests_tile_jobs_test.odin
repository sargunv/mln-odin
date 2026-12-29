#+test
package mln_engine

// The tile store drives each tile's jobs (worker_job.odin): one job in flight
// and a generation, results applied only when the generation matches, a
// geometry tile's dependencies resolved from the store's glyphs and images
// between jobs, and jobs lost with their lane run again. Raster and raster-dem
// tiles' decodes go the same way.

import "base:runtime"
import "core:container/queue"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Workers whose jobs run when the test says so, or get the replies the
// test makes up.
//
// A strong reference to the state, which its clones share. Its `Tile_Workers`
// is `&manual.tile_workers`; `manual_create` makes one that owns itself. Free
// one held by value with `manual_destroy`.
@(private)
Manual :: struct {
	tile_workers: Tile_Workers,
	state:        ^Manual_State, // Strong.
	allocator:    runtime.Allocator, // The box's of `manual_create`.
}

@(private)
Manual_State :: struct {
	using arc:   support.Arc,
	// Cell: single-thread.
	runs:        queue.Queue(Job_Run), // Owned.
	inbox:       Maybe(Inbox_Sender), // Owned.
	caches_data: bool,
	submitted:   int,
}

// For the last `support.arc_release`.
@(private = "file")
manual_state_destroy :: proc(self: ^Manual_State) {
	for queue.len(self.runs) > 0 {
		run := queue.pop_front(&self.runs)
		job_run_destroy(&run)
	}
	queue.destroy(&self.runs)
	if inbox, ok := &self.inbox.?; ok {
		inbox_sender_destroy(inbox)
	}
}

// Workers with no job yet. Returns memory from `allocator`; free it with
// `manual_destroy`.
@(private, require_results)
manual_default :: proc(allocator := context.allocator) -> Manual {
	state := support.arc_create(Manual_State{}, manual_state_destroy, allocator)
	queue.init(&state.runs, allocator = allocator)
	return {tile_workers = {vtable = &manual_vtable}, state = state, allocator = allocator}
}

// Another reference to the same state.
@(private, require_results)
manual_clone :: proc(self: ^Manual) -> Manual {
	return {tile_workers = self.tile_workers, state = support.arc_clone(self.state), allocator = self.allocator}
}

@(private)
manual_destroy :: proc(self: ^Manual) {
	support.arc_release(self.state)
	self^ = {}
}

// Moves `manual` into a box. Takes ownership of `manual`. Returns the box from
// its `allocator`; free it with `tile_workers_destroy`.
@(private, require_results)
manual_create :: proc(manual: Manual) -> ^Tile_Workers {
	return &new_clone(manual, manual.allocator).tile_workers
}

// The oldest job submitted and not yet answered. The caller owns it.
@(private)
manual_take :: proc(self: ^Manual) -> Job_Run {
	run, ok := queue.pop_front_safe(&self.state.runs)
	assert(ok, "a job in flight")
	return run
}

// Takes ownership of `reply`.
@(private)
manual_reply :: proc(self: ^Manual, reply: Job_Reply) {
	sender, submitted := &self.state.inbox.?
	assert(submitted, "a job submitted")
	inbox := inbox_sender_clone(sender)
	defer inbox_sender_destroy(&inbox)
	inbox_sender_send(
		&inbox,
		Tile_Event_Reply {
			lane = Tile_Workers_Lane(0),
			id = reply.id,
			body = reply_body_result(reply.result),
			times = Job_Times{},
		},
	)
}

// Runs the oldest job in flight; returns its id.
@(private)
manual_run :: proc(self: ^Manual) -> Job_Id {
	reply := inline_workers_run(manual_take(self))
	id := reply.id
	manual_reply(self, reply)
	return id
}

@(private)
manual_submitted :: proc(self: ^Manual) -> int {
	return self.state.submitted
}

@(private = "file", rodata)
manual_vtable := Tile_Workers_VTable {
	lanes       = manual_lanes,
	capacity    = manual_capacity,
	caches_data = manual_caches_data,
	submit      = manual_submit,
	destroy     = manual_free,
}

@(private = "file")
manual_lanes :: proc(self: ^Tile_Workers) -> int {
	return 1
}

@(private = "file")
manual_capacity :: proc(self: ^Tile_Workers, _: Tile_Workers_Lane) -> int {
	return 2
}

@(private = "file")
manual_caches_data :: proc(self: ^Tile_Workers) -> bool {
	return container_of(self, Manual, "tile_workers").state.caches_data
}

@(private = "file")
manual_submit :: proc(self: ^Tile_Workers, _: Tile_Workers_Lane, run: Job_Run, inbox: ^Inbox_Sender) {
	state := container_of(self, Manual, "tile_workers").state
	previous, ok := &state.inbox.?
	if ok {
		inbox_sender_destroy(previous)
	}
	state.inbox = inbox_sender_clone(inbox)
	state.submitted += 1
	queue.push_back(&state.runs, run)
}

// Destroys the workers and frees their box.
@(private = "file")
manual_free :: proc(self: ^Tile_Workers) {
	manual := container_of(self, Manual, "tile_workers")
	allocator := manual.allocator
	manual_destroy(manual)
	free(manual, allocator)
}

// A strong reference; release it with `support.arc_release`.
@(private, require_results)
image :: proc(id: string) -> ^mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	image_, err := mln_style.style_image_make(strings.clone(id), pixels, 1.0, false, {}, {}, nil, nil, nil)
	assert(err == nil, "image")
	return support.arc_create(image_, mln_style.style_image_destroy)
}

// Icons of `icon-image`, at size `size`. `icon_image` is JSON text. A strong
// reference; release it with `erased_evaluated_layer_release`.
@(private, require_results)
icons :: proc(icon_image: string, size: f32) -> ^Erased_Evaluated_Layer {
	text := strings.builder_make(context.temp_allocator)
	strings.write_string(&text, `{"id": "icons", "type": "symbol", "layout": {"icon-image": `)
	strings.write_string(&text, icon_image)
	strings.write_string(&text, `, "icon-size": `)
	support.write_rust_debug_f32(&text, size)
	strings.write_string(&text, `}}`)
	return tile_test_layer(strings.to_string(text))
}

// One point, at the middle of the tile. Free it with `tile_tile_data_destroy`.
@(private, require_results)
points :: proc() -> Tile_Tile_Data {
	point := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.point_make(i16(2048), i16(2048))),
		properties = mln_style.shared_property_map_create({}),
		id         = mln_style.Identifier_Null{},
		destroy_p  = mln_style.shared_property_map_release,
	}
	return shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{point}))
}

// The layer of the JSON `text`: a strong reference; release it with
// `erased_evaluated_layer_release`.
@(private, require_results)
tile_test_layer :: proc(text: string) -> ^Erased_Evaluated_Layer {
	json, err := serde_json.from_str(text)
	assert(err == nil, "a layer's JSON")
	return layer(json)
}

// The style of `layers`, made for the call: takes ownership of a strong
// reference to each of `layers`. A strong reference; release it with
// `support.arc_release`.
@(private, require_results)
tile_test_style :: proc(layers: ..^Erased_Evaluated_Layer) -> ^Source_Style {
	defer for layer_ in layers {
		erased_evaluated_layer_release(layer_)
	}
	return style(layers)
}

// Sets the tile's style to one of `layers`: takes ownership of a strong
// reference to each of `layers`.
@(private)
tile_test_set_layers :: proc(tile: ^One_Tile, layers: ..^Erased_Evaluated_Layer) {
	style_ := tile_test_style(..layers)
	defer support.arc_release(style_)
	one_tile_set_style(tile, style_)
}

// The layout job that `run` holds; a run of another job fails the test. Borrowed:
// valid while `run` holds it.
@(private)
tile_test_layout_job :: proc(t: ^testing.T, run: ^Job_Run, loc := #caller_location) -> (job: ^Layout_Job, ok: bool) {
	job, ok = &run.job.(Layout_Job)
	testing.expect(t, ok, "not a layout job", loc = loc)
	return
}

// Whether the job carries the data itself.
@(private = "file")
is_full :: proc(data: Data_Input) -> bool {
	_, full := data.(Data_Input_Full)
	return full
}

// Whether the job names data that its worker keeps.
@(private = "file")
is_cached :: proc(data: Data_Input) -> bool {
	_, cached := data.(Data_Key)
	return cached
}

@(private = "file")
Test :: struct {
	thread_pool:     Task_Group, // Owned.
	tile:            One_Tile, // Owned.
	// The images the store asked the app for.
	asked:           [dynamic]string, // Owned, with the strings.
	// What the glyph and image stores reported, in order.
	resource_events: [dynamic]Renderer_Event, // Owned, with the events.
}

// A tile whose jobs run on `workers`, with a loaded sprite of `images`. Takes
// ownership of `workers`. Free it with `test_destroy`.
@(private = "file", require_results)
test_make :: proc(workers: ^Tile_Workers, images: []string) -> Test {
	pool_ := pool()
	defer pool_destroy(&pool_)
	thread_pool := task_group_make(&pool_)
	store := tile_store(&thread_pool, workers)
	for id in images {
		image_store_add_image(&store.ctx.images, image(id))
	}
	image_store_set_loaded(&store.ctx.images, true)
	id := data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0))
	tile := one_tile_make(store, .Geometry, id, .Static)
	return {
		thread_pool = thread_pool,
		tile = tile,
		asked = make([dynamic]string),
		resource_events = make([dynamic]Renderer_Event),
	}
}

// The renderer's update.
@(private = "file")
test_update :: proc(self: ^Test) -> bool {
	updated := one_tile_update(&self.tile)
	events := tile_store_take_resource_events(&self.tile.store)
	defer delete(events)
	for event in events {
		if id, missing := event.(string); missing {
			append(&self.asked, strings.clone(id))
		}
		append(&self.resource_events, event)
	}
	return updated
}

// A tile with `layers`, whose data arrived. Takes ownership of a strong
// reference to each of `layers`, which every caller makes for the call.
@(private = "file")
test_load :: proc(self: ^Test, layers: ..^Erased_Evaluated_Layer) {
	tile_test_set_layers(&self.tile, ..layers)
	one_tile_set_data(&self.tile, points())
}

@(private = "file")
test_is_complete :: proc(self: ^Test) -> bool {
	return tile_is_complete(one_tile_tile(&self.tile))
}

@(private = "file")
test_shows_layout :: proc(self: ^Test) -> bool {
	return one_tile_shows_layout(&self.tile)
}

// Adds image `id` to the store, and tells the tiles.
@(private = "file")
test_add_image :: proc(self: ^Test, id: string) {
	image_store_add_image(&self.tile.store.ctx.images, image(id))
	test_images_changed(self, id)
}

// Tells the store that the image `id` changed.
@(private = "file")
test_images_changed :: proc(self: ^Test, id: string) {
	changed := make(map[string]struct{}, context.temp_allocator)
	changed[id] = {}
	tile_store_images_changed(&self.tile.store, &changed)
}

// The id of the bin the atlas packs `id` into now.
@(private = "file")
test_bin_of :: proc(self: ^Test, id: string) -> Dynamic_Texture_Bin_Id {
	image_ := image_store_image(&self.tile.store.ctx.images, id)
	assert(image_ != nil, "image")
	icons_ := image_map_make()
	defer mln_style.sorted_map_destroy(&icons_)
	mln_style.sorted_map_insert(&icons_, strings.clone(id), support.arc_clone(image_))
	patterns := image_map_make()
	defer mln_style.sorted_map_destroy(&patterns)
	page := dynamic_texture_atlas_pack_images(&self.tile.store.ctx.atlas, &icons_, &patterns)
	defer image_page_destroy(&page)
	return page.lease.texture_handles[0].id
}

// Waits for the pool's tasks; then destroys the fields.
@(private = "file")
test_destroy :: proc(self: ^Test) {
	task_group_wait(&self.thread_pool)
	task_group_destroy(&self.thread_pool)
	one_tile_destroy(&self.tile)
	for id in self.asked {
		delete(id)
	}
	delete(self.asked)
	support.destroy_list(&self.resource_events, renderer_event_destroy)
	self^ = {}
}

// A cold tile with icons takes two jobs: the first finds what it needs,
// the second lays out with it. A relayout carries what the layout used,
// so a style edit that changes no icons takes one.
@(test)
tests__tile_jobs_test__a_cold_labelled_tile_takes_two_jobs_and_a_relayout_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {"marker"})
	defer test_destroy(&test)
	tile_test_set_layers(&test.tile, icons(`"marker"`, 1.0))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	first := manual_run(&manual)
	test_update(&test)
	testing.expect(t, !test_shows_layout(&test))
	second := manual_run(&manual)
	testing.expectf(t, first == second, "the resume keeps the generation: %v != %v", first, second)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test) && test_is_complete(&test))
	testing.expect_value(t, manual_submitted(&manual), 2)

	tile_test_set_layers(&test.tile, icons(`"marker"`, 2.0))
	test_update(&test)
	{
		if !testing.expect(t, queue.len(manual.state.runs) > 0, "a job in flight") {
			return
		}
		job, ok := tile_test_layout_job(t, queue.get_ptr(&manual.state.runs, 0))
		if !ok {
			return
		}
		testing.expect(t, "marker" in job.resolved.icons, "the relayout carries the icon's position")
	}
	manual_run(&manual)
	test_update(&test)
	testing.expect(t, test_is_complete(&test))
	testing.expect_value(t, manual_submitted(&manual), 3)
}

// A reply to a job whose tile changed since is stale: the tile keeps
// showing what it showed, and lays its newest generation out.
@(test)
tests__tile_jobs_test__a_stale_reply_after_a_relayout_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	line := tile_test_layer(`{"id": "line", "type": "circle"}`)
	tile_test_set_layers(&test.tile, erased_evaluated_layer_retain(line))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	stale := manual_take(&manual)

	tile_test_set_layers(&test.tile, line)
	reply := inline_workers_run(stale)
	_, laid := reply.result.(Layout_Output)
	testing.expect(t, laid)
	manual_reply(&manual, reply)
	test_update(&test)
	testing.expect(t, !test_shows_layout(&test), "a stale layout isn't installed")
	testing.expectf(
		t,
		manual_submitted(&manual) == 2,
		"the newest generation went once the stale job came back: %v != 2",
		manual_submitted(&manual),
	)
	manual_run(&manual)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test) && test_is_complete(&test))
}

// A job whose data the worker evicted answers `Job_Result_Needs_Data`: the tile
// sends the same job again, with its data.
@(test)
tests__tile_jobs_test__a_tile_sends_its_data_again_after_an_eviction :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	manual.state.caches_data = true
	test := test_make(manual_create(manual_clone(&manual)), {"marker"})
	defer test_destroy(&test)
	tile_test_set_layers(&test.tile, icons(`"marker"`, 1.0))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	first := manual_take(&manual)
	if job, ok := tile_test_layout_job(t, &first); ok {
		testing.expect(t, is_full(job.data))
	}
	manual_reply(&manual, inline_workers_run(first))
	test_update(&test)
	resume := manual_take(&manual)
	defer job_run_destroy(&resume)
	job, ok := tile_test_layout_job(t, &resume)
	if !ok {
		return
	}
	testing.expect(t, is_cached(job.data), "the lane that had the data gets its key")
	manual_reply(&manual, Job_Reply{id = resume.id, result = Job_Result_Needs_Data{}})
	test_update(&test)
	again := manual_take(&manual)
	testing.expect_value(t, again.id, resume.id)
	job, ok = tile_test_layout_job(t, &again)
	if !ok {
		job_run_destroy(&again)
		return
	}
	testing.expect(t, is_full(job.data))
	testing.expect(t, "marker" in job.resolved.icons, "with the same answer")
	manual_reply(&manual, inline_workers_run(again))
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
}

// A first try whose worker lacked the data runs again with the data, and
// with the images as they are then: an image added since is there.
@(test)
tests__tile_jobs_test__a_first_try_sent_again_gets_the_current_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	manual.state.caches_data = true
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	test_load(&test, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	manual_run(&manual)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))

	// The relayout's first try names the data its lane got.
	tile_test_set_layers(&test.tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	first := manual_take(&manual)
	defer job_run_destroy(&first)
	if job, ok := tile_test_layout_job(t, &first); ok {
		testing.expect(t, is_cached(job.data))
	}
	image_store_add_image(&test.tile.store.ctx.images, image("late"))
	test_images_changed(&test, "late")
	manual_reply(&manual, Job_Reply{id = first.id, result = Job_Result_Needs_Data{}})
	test_update(&test)
	again := manual_take(&manual)
	job, ok := tile_test_layout_job(t, &again)
	if !ok {
		job_run_destroy(&again)
		return
	}
	testing.expect(t, is_full(job.data), "with its data")
	testing.expect(
		t,
		mln_style.sorted_set_contains(&job.available_images.sorted_set, "late"),
		"with the images as they are",
	)
	manual_reply(&manual, inline_workers_run(again))
	test_update(&test)
	testing.expect(t, test_is_complete(&test))
}

// A relayout for a changed image starts without the answer the tile shows,
// and so does every first try until a layout shows: one superseded by a
// style edit before it replied too.
@(test)
tests__tile_jobs_test__a_relayout_for_an_image_never_starts_with_the_outdated_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {"a"})
	defer test_destroy(&test)
	test_load(&test, icons(`"a"`, 1.0))
	for _ in 0 ..< 2 {
		test_update(&test)
		manual_run(&manual)
	}
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))

	// Checks that `run` resolved no icons.
	resolved_no_icons :: proc(t: ^testing.T, run: ^Job_Run, message: string, loc := #caller_location) {
		if job, ok := tile_test_layout_job(t, run, loc); ok {
			testing.expect(t, len(job.resolved.icons) == 0, message, loc = loc)
		}
	}
	image_store_update_image(&test.tile.store.ctx.images, image("a"))
	test_images_changed(&test, "a")
	test_update(&test)
	first := manual_take(&manual)
	resolved_no_icons(t, &first, "the relayout starts without the icon's position")

	tile_test_set_layers(&test.tile, icons(`"a"`, 2.0))
	manual_reply(&manual, inline_workers_run(first))
	test_update(&test)
	again := manual_take(&manual)
	defer job_run_destroy(&again)
	resolved_no_icons(t, &again, "so does the first try after it")
}

// An image added while a tile's first job runs may change what that job
// discovers (`coalesce(image(a), image(b))`): its reply is stale, and the
// tile lays out again with the images as they are.
@(test)
tests__tile_jobs_test__an_image_added_while_a_first_job_runs_lays_out_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	tile_test_set_layers(&test.tile, icons(`["coalesce", ["image", "late"], ["image", "other"]]`, 1.0))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	first := manual_take(&manual)

	test_add_image(&test, "late")
	manual_reply(&manual, inline_workers_run(first))
	test_update(&test)
	again := manual_take(&manual)
	job, ok := tile_test_layout_job(t, &again)
	if !ok {
		job_run_destroy(&again)
		return
	}
	testing.expect(t, mln_style.sorted_set_contains(&job.available_images.sorted_set, "late"))
	manual_reply(&manual, inline_workers_run(again))
	test_update(&test)
	resume := manual_take(&manual)
	defer job_run_destroy(&resume)
	job, ok = tile_test_layout_job(t, &resume)
	if !ok {
		return
	}
	testing.expect(t, "late" in job.resolved.icons)
}

// An answer's bins stay leased while its job runs and while its layout
// shows: a bin a worker was told about can't go to another image before.
@(test)
tests__tile_jobs_test__an_answer_holds_its_bins_while_its_layout_runs_and_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {"a"})
	defer test_destroy(&test)
	tile_test_set_layers(&test.tile, icons(`"a"`, 1.0))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	manual_run(&manual)
	test_update(&test)
	bin := test_bin_of(&test, "a")
	dynamic_texture_atlas_free_released(&test.tile.store.ctx.atlas)
	bin_running := test_bin_of(&test, "a")
	testing.expectf(t, bin_running == bin, "the running job holds the bin: %v != %v", bin_running, bin)

	manual_run(&manual)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
	dynamic_texture_atlas_free_released(&test.tile.store.ctx.atlas)
	bin_shown := test_bin_of(&test, "a")
	testing.expectf(t, bin_shown == bin, "the layout holds the bin: %v != %v", bin_shown, bin)

	one_tile_drop_tile(&test.tile)
	dynamic_texture_atlas_free_released(&test.tile.store.ctx.atlas)
	pages := dynamic_texture_atlas_page_count(&test.tile.store.ctx.atlas)
	testing.expectf(t, pages == 0, "nothing holds the bin: %v != 0", pages)
}

// A tile that waits for both glyphs and a missing image reports the glyph
// range it requests, then the image it asks the app for: the order the
// stores were asked in.
@(test)
tests__tile_jobs_test__glyph_and_image_events_keep_their_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := &stub_file_source_on_queue(&run_loop, .Asynchronous).file_source
	tile_store_set_file_source(&test.tile.store, file_source)
	glyph_store_set_url(&test.tile.store.ctx.glyphs, "test://{fontstack}/{range}.pbf")
	test_load(
		&test,
		tile_test_layer(
			`{
			"id": "labels",
			"type": "symbol",
			"layout": {"text-field": "a", "icon-image": "missing"}
		}`,
		),
	)
	test_update(&test)
	manual_run(&manual)
	test_update(&test)

	kinds := make([dynamic]string, context.temp_allocator)
	for event in test.resource_events {
		#partial switch _ in event {
		case Renderer_Event_Glyphs_Requested:
			append(&kinds, "glyphs")
		case string:
			append(&kinds, "image")
		}
	}
	testing.expectf(t, slice.equal(kinds[:], []string{"glyphs", "image"}), "%q", kinds[:])
}

// The stores resolve only when they have something new: a tile that waits
// for a missing image asks the app for it once, and resumes knowing it
// missing in the next update.
@(test)
tests__tile_jobs_test__a_missing_image_resolves_as_missing_in_the_next_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	test_load(&test, icons(`"missing"`, 1.0))
	test_update(&test)
	manual_run(&manual)
	test_update(&test)
	testing.expectf(t, slice.equal(test.asked[:], []string{"missing"}), "%q", test.asked[:])
	testing.expectf(
		t,
		manual_submitted(&manual) == 1,
		"the app has an update to add it: %v != 1",
		manual_submitted(&manual),
	)

	test_update(&test)
	resume := manual_take(&manual)
	job, ok := tile_test_layout_job(t, &resume)
	if !ok {
		job_run_destroy(&resume)
		return
	}
	testing.expect(t, mln_style.sorted_set_contains(&job.resolved.missing_images, "missing"))
	testing.expect_value(t, len(test.asked), 1)
	manual_reply(&manual, inline_workers_run(resume))
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
}

@(test)
tests__tile_jobs_test__an_icon_that_exceeds_the_device_limit_leaves_the_tile_renderable :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {"marker"})
	defer test_destroy(&test)
	atlas := &test.tile.store.ctx.atlas
	dynamic_texture_atlas_destroy(atlas)
	atlas^ = dynamic_texture_atlas_make(4)
	test_load(&test, icons(`"marker"`, 1.0))
	for _ in 0 ..< 2 {
		test_update(&test)
		manual_run(&manual)
	}
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
	testing.expect(t, test_is_complete(&test))
}

// Removing an image the shown layout used lays the tile out again.
@(test)
tests__tile_jobs_test__removing_a_used_image_lays_out_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {"a"})
	defer test_destroy(&test)
	test_load(&test, icons(`"a"`, 1.0))
	for _ in 0 ..< 2 {
		test_update(&test)
		manual_run(&manual)
	}
	test_update(&test)
	testing.expect(t, test_is_complete(&test))

	image_store_remove_image(&test.tile.store.ctx.images, "a")
	test_images_changed(&test, "b")
	testing.expect(t, test_is_complete(&test), "an image it didn't name changes nothing")
	test_images_changed(&test, "a")
	testing.expect(t, !test_is_complete(&test))
	test_update(&test)
	testing.expect_value(t, manual_submitted(&manual), 3)
}

// A relayout that no longer uses a missing image drops it from the answer
// it carries: the image, added while unused, is there when a later layout
// uses it again.
@(test)
tests__tile_jobs_test__a_missing_image_a_relayout_drops_resolves_when_used_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	test_load(&test, icons(`"a"`, 1.0))
	for _ in 0 ..< 2 {
		test_update(&test)
		test_update(&test)
		manual_run(&manual)
	}
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))

	test_load(&test, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	manual_run(&manual)
	test_update(&test)
	test_add_image(&test, "a")

	test_load(&test, icons(`"a"`, 1.0))
	test_update(&test)
	again := manual_take(&manual)
	defer job_run_destroy(&again)
	job, ok := tile_test_layout_job(t, &again)
	if !ok {
		return
	}
	testing.expect(
		t,
		!mln_style.sorted_set_contains(&job.resolved.missing_images, "a"),
		"the answer it carries forgets the missing image",
	)
}

// Evaluated values of no layer type: a bug that panics when the layout
// asks for their type.
@(private = "file")
Mistyped :: struct {
	using arc:              support.Arc,
	erased_evaluated_layer: Erased_Evaluated_Layer,
	style:                  ^mln_style.Erased_Layer_Style, // Strong.
}

// A strong reference. Takes ownership of `style_`, a strong reference.
@(private = "file", require_results)
mistyped_create :: proc(style_: ^mln_style.Erased_Layer_Style) -> ^Erased_Evaluated_Layer {
	self := support.arc_create(Mistyped{style = style_}, mistyped_destroy)
	self.erased_evaluated_layer = {
		owner  = &self.arc,
		vtable = &mistyped_vtable,
	}
	return &self.erased_evaluated_layer
}

// For the last reference.
@(private = "file")
mistyped_destroy :: proc(self: ^Mistyped) {
	mln_style.erased_layer_style_release(self.style)
}

@(private = "file", rodata)
mistyped_vtable := Erased_Evaluated_Layer_VTable {
	entry                               = mistyped_entry,
	style                               = mistyped_style,
	shared_style                        = mistyped_shared_style,
	constants_mask                      = mistyped_constants_mask,
	evaluated_dependencies              = mistyped_evaluated_dependencies,
	collect_evaluated_global_state_refs = mistyped_collect_evaluated_global_state_refs,
	write                               = mistyped_write,
}

@(private = "file")
mistyped_entry :: proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
	panic("evaluated values of no layer type")
}

@(private = "file")
mistyped_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return container_of(self, Mistyped, "erased_evaluated_layer").style
}

@(private = "file")
mistyped_shared_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return mln_style.erased_layer_style_retain(container_of(self, Mistyped, "erased_evaluated_layer").style)
}

@(private = "file")
mistyped_constants_mask :: proc(self: ^Erased_Evaluated_Layer) -> u64 {
	return 0
}

@(private = "file")
mistyped_evaluated_dependencies :: proc(self: ^Erased_Evaluated_Layer) -> mln_style.Dependencies {
	return {}
}

@(private = "file")
mistyped_collect_evaluated_global_state_refs :: proc(
	self: ^Erased_Evaluated_Layer,
	_: ^mln_style.Sorted_Set(string),
) {}

@(private = "file")
mistyped_write :: proc(self: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
	mln_wire.writer_fail(w, strings.clone("no wire form", w.allocator))
}

// A job that panics on the thread pool still replies, `Job_Result_Failed`, so it
// doesn't hold a place in flight for good.
//
// A panic ends the process: the test reruns itself in a child process, which
// must die with the panic's message.
@(test)
tests__tile_jobs_test__a_panicking_native_job_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		pool_ := pool()
		defer pool_destroy(&pool_)
		workers := pool_workers_make(task_group_make(&pool_), 1)
		defer pool_workers_destroy(&workers)
		wake, woken := support.channel_make(struct {})
		defer support.receiver_destroy(&woken)
		inbox := inbox_make(support.arc_closure_create(wake, proc(env: rawptr) {
					support.sender_send((^support.Sender(struct {}))(env)^)
				}, support.sender_destroy))
		defer inbox_destroy(&inbox)
		circles := tile_test_layer(`{"id": "dots", "type": "circle"}`)
		defer erased_evaluated_layer_release(circles)
		mistyped := mistyped_create(erased_evaluated_layer_shared_style(circles))
		tile := Job_Tile_Key {
			source = Source_Key(1),
			id     = data_tile_id_from_zxy(0, 0, 0),
		}
		id := Job_Id(Job_Id_Tile{tile = tile, generation = 1})
		id_tile, is_tile := job_id_tile(id)
		if !testing.expect(t, is_tile, "tile job") {
			return
		}
		testing.expect_value(t, id_tile, tile)
		key := Data_Key {
			source = id_tile.source,
			tile   = id_tile.id.canonical,
			load   = 1,
		}
		job := Layout_Job {
			style = tile_test_style(mistyped),
			available_images = support.arc_create(
				mln_style.Shared_Sorted_Set(string) {
					sorted_set = mln_style.sorted_set_make(string, proc(item: ^string) {delete(item^)}),
				},
				mln_style.shared_sorted_set_destroy,
			),
			data = Data_Input_Full{key = key, data = points()},
			aux_tiles = make([dynamic]Aux_Tile_Input),
			params = Layout_Params {
				mode = .Static,
				pixel_ratio = 1.0,
				subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
				first_load = true,
			},
			resolved = support.arc_create(resolved_default(), resolved_destroy),
		}
		run := Job_Run {
			id         = id,
			job        = job,
			superseded = support.arc_create(In_Flight_Superseded{}),
		}
		tile_workers_submit(&workers.tile_workers, Tile_Workers_Lane(0), run, &inbox.sender)
		_, received := support.receiver_recv(woken)
		testing.expect(t, received)
		event, ok := inbox_next(&inbox)
		defer tile_event_destroy(&event)
		if !testing.expect(t, ok, "a reply") {
			return
		}
		reply, is_reply := &event.(Tile_Event_Reply)
		if !testing.expect(t, is_reply, "expected a failure") {
			return
		}
		result, is_result := reply.body.(^Job_Result)
		if !testing.expect(t, is_result, "expected a failure") {
			return
		}
		failed, is_failed := &result.(Job_Result_Failed)
		if !testing.expect(t, is_failed, "expected a failure") {
			return
		}
		testing.expect_value(t, reply.id, id)
		error := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&error, failed.error)
		testing.expect_value(t, strings.to_string(error), "the tile's job panicked")
		return
	}
	// dropped: unwinding (partial): the job replies `Job_Result_Failed` with "the
	// tile's job panicked".
	run, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
	testing.expectf(
		t,
		strings.contains(run.output, "evaluated values of no layer type"),
		"the child printed:\n%s",
		run.output,
	)
}

// Worker instances on the test's thread, whose frames wait until the test
// passes them on, and which the test can kill.
//
// A strong reference to the state, which its clones share. Its
// `Worker_Instances` is `&instances.worker_instances`; `instances_create` makes
// one that owns itself. Free one held by value with `instances_destroy`.
@(private = "file")
Instances :: struct {
	worker_instances: Worker_Instances,
	state:            ^Instances_State, // Strong.
	allocator:        runtime.Allocator, // The box's of `instances_create`, and the hosts'.
}

@(private = "file")
Instances_State :: struct {
	using arc: support.Arc,
	// Cell: single-thread.
	sink:      Maybe(Reply_Sink), // Owned.
	// One for each instance, nil for one the test killed. The array keeps its
	// length, so a host stays where it is once it handled a frame.
	hosts:     [dynamic]Maybe(Tile_Worker_Host), // Owned.
	queued:    [dynamic]queue.Queue(Encoded), // Owned, with the frames.
	replies:   ^Instances_State_Replies, // Strong.
	started:   int,
}

// The replies that the hosts sent, which their closures share with the state.
@(private = "file")
Instances_State_Replies :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	replies:   [dynamic]Instances_State_Reply, // guarded by mutex. Owned.
}

// An instance, and a reply its host sent.
@(private = "file")
Instances_State_Reply :: struct {
	instance: int,
	encoded:  Encoded, // Owned.
}

// Frees the frames that wait in `queued`, which stays usable.
@(private = "file")
clear_queued :: proc(queued: ^queue.Queue(Encoded)) {
	for queue.len(queued^) > 0 {
		frame := queue.pop_front(queued)
		encoded_destroy(&frame)
	}
}

// For the last `support.arc_release`.
@(private = "file")
instances_state_destroy :: proc(self: ^Instances_State) {
	if sink, ok := &self.sink.?; ok {
		reply_sink_destroy(sink)
	}
	for &host in self.hosts {
		if live, ok := &host.?; ok {
			tile_worker_host_destroy(live)
		}
	}
	delete(self.hosts)
	for &queued in self.queued {
		clear_queued(&queued)
		queue.destroy(&queued)
	}
	delete(self.queued)
	support.arc_release(self.replies)
}

// Returns memory from `allocator`; free it with `instances_destroy`.
@(private = "file", require_results)
instances_make :: proc(count: int, allocator := context.allocator) -> Instances {
	replies := support.arc_create(
		Instances_State_Replies{replies = make([dynamic]Instances_State_Reply, allocator)},
		proc(self: ^Instances_State_Replies) {
			for &reply in self.replies {
				encoded_destroy(&reply.encoded)
			}
			delete(self.replies)
		},
		allocator,
	)
	hosts := make([dynamic]Maybe(Tile_Worker_Host), count, allocator)
	for &host, instance in hosts {
		host = instances_host(instance, replies, allocator)
	}
	queued := make([dynamic]queue.Queue(Encoded), count, allocator)
	for &frames in queued {
		queue.init(&frames, allocator = allocator)
	}
	state := support.arc_create(
		Instances_State{sink = nil, hosts = hosts, queued = queued, replies = replies, started = count},
		instances_state_destroy,
		allocator,
	)
	return {worker_instances = {vtable = &instances_vtable}, state = state, allocator = allocator}
}

// Another reference to the same state.
@(private = "file", require_results)
instances_clone :: proc(self: ^Instances) -> Instances {
	return {
		worker_instances = self.worker_instances,
		state = support.arc_clone(self.state),
		allocator = self.allocator,
	}
}

@(private = "file")
instances_destroy :: proc(self: ^Instances) {
	support.arc_release(self.state)
	self^ = {}
}

// Moves `instances` into a box. Takes ownership of `instances`. Returns the box
// from its `allocator`; free it with `worker_instances_destroy`.
@(private = "file", require_results)
instances_create :: proc(instances: Instances) -> ^Worker_Instances {
	return &new_clone(instances, instances.allocator).worker_instances
}

// The host of `instance`, whose replies go to `replies`, which it takes a
// reference of its own to. Returns memory from `allocator`; free it with
// `tile_worker_host_destroy`.
@(private = "file", require_results)
instances_host :: proc(
	instance: int,
	replies: ^Instances_State_Replies,
	allocator := context.allocator,
) -> Tile_Worker_Host {
	Env :: struct {
		replies:  ^Instances_State_Replies, // Strong.
		instance: int,
	}
	send := support.arc_closure_create(Env{support.arc_clone(replies), instance}, proc(env: rawptr, reply: Encoded) {
			env := (^Env)(env)
			sync.mutex_guard(&env.replies.mutex)
			append(&env.replies.replies, Instances_State_Reply{env.instance, reply})
		}, proc(env: ^Env) {
			support.arc_release(env.replies)
		}, allocator)
	return tile_worker_host_make(registry(), send, allocator)
}

// `Remote_Workers` over these instances: a box the caller owns.
@(private = "file", require_results)
instances_workers :: proc(self: ^Instances) -> ^Tile_Workers {
	return remote_workers_create(
		remote_workers_make(
			registry(),
			support.task_make(instances_clone(self), proc(instances: ^Instances, call: ^Start_Call) {
					if sink, ok := &instances.state.sink.?; ok {
						reply_sink_destroy(sink)
					}
					instances.state.sink = call.replies
					call.replies = {}
					call.instances = instances_create(instances^)
					instances^ = {}
				}, instances_destroy, self.allocator),
			self.allocator,
		),
	)
}

// Runs the frames that wait for `instance`, and sends their replies.
@(private = "file")
instances_step :: proc(self: ^Instances, instance: int) {
	state := self.state
	frames := make([dynamic]Encoded)
	defer delete(frames)
	for queue.len(state.queued[instance]) > 0 {
		append(&frames, queue.pop_front(&state.queued[instance]))
	}
	for frame in frames {
		host, live := &state.hosts[instance].?
		assert(live, "a live instance")
		tile_worker_host_handle(host, frame)
	}
	sink, ok := &state.sink.?
	assert(ok, "a sink")
	replies: [dynamic]Instances_State_Reply
	if sync.mutex_guard(&state.replies.mutex) {
		replies = state.replies.replies
		state.replies.replies = make([dynamic]Instances_State_Reply, replies.allocator)
	}
	defer delete(replies)
	for reply in replies {
		reply_sink_send(sink, reply.instance, reply.encoded)
	}
}

// Ends `instance` with what waits for it, as a trap ends a Web
// Worker, which reports it.
@(private = "file")
instances_kill :: proc(self: ^Instances, instance: int) {
	state := self.state
	if host, live := &state.hosts[instance].?; live {
		tile_worker_host_destroy(host)
	}
	state.hosts[instance] = nil
	clear_queued(&state.queued[instance])
	sink, ok := &state.sink.?
	assert(ok, "a sink")
	reply_sink_lost(sink, instance)
}

// Ends `instance` while it runs the oldest frame that waits for it, and reports
// that `error` ended it in that frame's job, whose id it returns.
@(private = "file")
instances_kill_on_first_job :: proc(self: ^Instances, instance: int, error: string) -> Job_Id {
	state := self.state
	frame, waits := queue.pop_front_safe(&state.queued[instance])
	assert(waits, "a queued job")
	defer encoded_destroy(&frame)
	id, header, ok := job_header(frame.bytes[:])
	assert(ok, "a job header")
	read, rest, is_header := read_job_id(header)
	assert(is_header && read == id && len(rest) == 0, "the header alone has the job's id")
	if host, live := &state.hosts[instance].?; live {
		tile_worker_host_destroy(host)
	}
	state.hosts[instance] = nil
	clear_queued(&state.queued[instance])
	sink, has_sink := &state.sink.?
	assert(has_sink, "a sink")
	reply_sink_lost_on_job(sink, instance, id, error)
	return id
}

@(private = "file")
instances_queued :: proc(self: ^Instances, instance: int) -> int {
	return queue.len(self.state.queued[instance])
}

@(private = "file", rodata)
instances_vtable := Worker_Instances_VTable {
	count   = instances_count,
	post    = instances_post,
	replace = instances_replace,
	destroy = instances_free,
}

@(private = "file")
instances_count :: proc(self: ^Worker_Instances) -> int {
	return len(container_of(self, Instances, "worker_instances").state.hosts)
}

@(private = "file")
instances_post :: proc(self: ^Worker_Instances, instance: int, request: Encoded) {
	queue.push_back(&container_of(self, Instances, "worker_instances").state.queued[instance], request)
}

@(private = "file")
instances_replace :: proc(self: ^Worker_Instances, instance: int) -> bool {
	instances := container_of(self, Instances, "worker_instances")
	state := instances.state
	host := instances_host(instance, state.replies, instances.allocator)
	if previous, live := &state.hosts[instance].?; live {
		tile_worker_host_destroy(previous)
	}
	state.hosts[instance] = host
	clear_queued(&state.queued[instance])
	state.started += 1
	return true
}

// Destroys the instances and frees their box.
@(private = "file")
instances_free :: proc(self: ^Worker_Instances) {
	instances := container_of(self, Instances, "worker_instances")
	allocator := instances.allocator
	instances_destroy(instances)
	free(instances, allocator)
}

// Checks how many frames wait for `instance`.
@(private = "file")
expect_queued :: proc(
	t: ^testing.T,
	instances: ^Instances,
	instance, expected: int,
	message := "",
	loc := #caller_location,
) {
	queued := instances_queued(instances, instance)
	testing.expectf(t, queued == expected, "%s: %v != %v", message, queued, expected, loc = loc)
}

// A Web Worker that dies while it discovers a tile's dependencies, and
// another while it lays the tile out with them: each time the tile's job
// runs again, on a new worker with new tables, and the tile lays out.
@(test)
tests__tile_jobs_test__a_job_whose_worker_is_lost_runs_again_on_a_new_worker :: proc(t: ^testing.T) {
	testkit.begin(t)
	instances := instances_make(1)
	defer instances_destroy(&instances)
	test := test_make(instances_workers(&instances), {"marker"})
	defer test_destroy(&test)
	test_load(&test, icons(`"marker"`, 1.0))
	test_update(&test)
	expect_queued(t, &instances, 0, 1)

	// During discovery.
	instances_kill(&instances, 0)
	test_update(&test)
	testing.expect_value(t, instances.state.started, 2)
	expect_queued(t, &instances, 0, 1, "the first try runs again, on the new worker")
	instances_step(&instances, 0)
	test_update(&test)
	expect_queued(t, &instances, 0, 1, "the resume")

	// During the resume.
	instances_kill(&instances, 0)
	test_update(&test)
	expect_queued(t, &instances, 0, 1, "the first try runs again")
	testing.expect(t, !test_shows_layout(&test))
	for _ in 0 ..< 2 {
		instances_step(&instances, 0)
		test_update(&test)
	}
	testing.expect(t, test_shows_layout(&test) && test_is_complete(&test))
}

// When a worker traps while it runs a tile's job, only that tile fails instead
// of its job crashing one worker after the other, while another tile's on the
// same lane runs again and completes on the worker that takes its place.
@(test)
tests__tile_jobs_test__a_worker_trap_fails_only_the_attributed_tile_and_retries_its_sibling :: proc(t: ^testing.T) {
	testkit.begin(t)
	instances := instances_make(1)
	defer instances_destroy(&instances)
	test := test_make(instances_workers(&instances), {})
	defer test_destroy(&test)
	other := data_tile_id_from_zxy(1, 1, 0)
	one_tile_add(&test.tile, other)
	dots := tile_test_style(tile_test_layer(`{"id": "dots", "type": "circle"}`))
	defer support.arc_release(dots)
	params := one_tile_tile_params(&test.tile)
	one_tile_set_style(&test.tile, dots)
	one_tile_set_data(&test.tile, points())
	{
		tile, source := one_tile_begin_at(&test.tile, other)
		defer source_tiles_end_update(source, &tile)
		tile_update_set_style(&tile, dots, params.pixel_ratio, params.subdivision_granularity)
		tile_update_take_data(&tile, points())
	}
	test_update(&test)
	expect_queued(t, &instances, 0, 2, "both tiles wait on lane 0")

	crashed, is_tile := job_id_tile(instances_kill_on_first_job(&instances, 0, "worker trapped"))
	if !testing.expect(t, is_tile, "expected a tile job") {
		return
	}
	survivor := other if crashed.id == test.tile.id else test.tile.id
	test_update(&test)
	testing.expect(t, instances.state.started == 2, "a worker took its place")
	expect_queued(t, &instances, 0, 1, "only the sibling tile's job runs again")
	testing.expect(t, !tile_has_work(one_tile_tile_at(&test.tile, crashed.id)), "the crashing tile gets no job")

	instances_step(&instances, 0)
	test_update(&test)
	testing.expect(t, tile_contents(one_tile_tile_at(&test.tile, survivor)) != nil, "the sibling tile completed")
	testing.expect(
		t,
		tile_contents(one_tile_tile_at(&test.tile, crashed.id)) == nil,
		"the crashing tile stayed failed",
	)
	expect_queued(t, &instances, 0, 0, "the crashing tile's job isn't sent again")
	errors := one_tile_errors(&test.tile, context.temp_allocator)
	testing.expect(t, slice.equal(errors, []string{"worker trapped"}), "the tile's error")
}

// If a worker traps in a job that a newer generation has replaced, the newer
// one still runs on the worker that takes its place.
@(test)
tests__tile_jobs_test__a_worker_trap_on_a_superseded_job_still_runs_the_newer_generation :: proc(t: ^testing.T) {
	testkit.begin(t)
	instances := instances_make(1)
	defer instances_destroy(&instances)
	test := test_make(instances_workers(&instances), {})
	defer test_destroy(&test)
	test_load(&test, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	expect_queued(t, &instances, 0, 1)

	// Fresh data replaces the job in flight before the worker traps.
	one_tile_set_data(&test.tile, points())
	instances_kill_on_first_job(&instances, 0, "stale trap")
	test_update(&test)
	expect_queued(t, &instances, 0, 1, "the newer generation runs on the new worker")
	instances_step(&instances, 0)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test) && test_is_complete(&test))
}

// A reply whose header the map side can't read loses its worker too.
@(test)
tests__tile_jobs_test__an_unreadable_reply_loses_its_worker :: proc(t: ^testing.T) {
	testkit.begin(t)
	instances := instances_make(2)
	defer instances_destroy(&instances)
	test := test_make(instances_workers(&instances), {})
	defer test_destroy(&test)
	test_load(&test, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	lane := -1
	for candidate in 0 ..< 2 {
		if instances_queued(&instances, candidate) == 1 {
			lane = candidate
			break
		}
	}
	if !testing.expect(t, lane >= 0, "a lane with the job") {
		return
	}
	sink, ok := &instances.state.sink.?
	if !testing.expect(t, ok) {
		return
	}
	reply_sink_send(sink, lane, encoded_from_dynamic(slice.clone_to_dynamic([]u8{0, 1, 2})))
	test_update(&test)
	testing.expect_value(t, instances.state.started, 3)
	queued := 0
	for lane_ in 0 ..< 2 {
		queued += instances_queued(&instances, lane_)
	}
	testing.expectf(t, queued == 1, "the job runs again: %v != 1", queued)
	for lane_ in 0 ..< 2 {
		instances_step(&instances, lane_)
	}
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
}

// What the instances of replaced workers send, a reply or their loss,
// reaches only those workers, not the ones in their place.
@(test)
tests__tile_jobs_test__replaced_workers_reach_no_other_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	old, new_ := instances_make(1), instances_make(1)
	defer instances_destroy(&old)
	defer instances_destroy(&new_)
	test := test_make(instances_workers(&old), {})
	defer test_destroy(&test)
	test_load(&test, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	expect_queued(t, &old, 0, 1)

	tile_store_set_workers(&test.tile.store, instances_workers(&new_))
	test_update(&test)
	expect_queued(t, &new_, 0, 1, "the job runs again on the new workers")
	instances_step(&old, 0)
	instances_kill(&old, 0)
	test_update(&test)
	testing.expectf(
		t,
		new_.state.started == 1,
		"the old instance's loss isn't the new one's: %v != 1",
		new_.state.started,
	)
	testing.expect(t, !test_shows_layout(&test), "nor is its reply")

	instances_step(&new_, 0)
	test_update(&test)
	testing.expect(t, test_shows_layout(&test))
}

// An image added while a tile's first try runs, which the try names but
// didn't branch on, resolves as it is when the try replies: the tile
// resumes without discovering again.
@(test)
tests__tile_jobs_test__an_image_a_first_try_only_names_resolves_without_a_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	test_load(&test, icons(`"late"`, 1.0))
	test_update(&test)
	first := manual_take(&manual)

	test_add_image(&test, "late")
	manual_reply(&manual, inline_workers_run(first))
	test_update(&test)
	testing.expect_value(t, manual_submitted(&manual), 2)
	resume := manual_take(&manual)
	defer job_run_destroy(&resume)
	job, ok := tile_test_layout_job(t, &resume)
	if !ok {
		return
	}
	testing.expect(t, "late" in job.resolved.icons)
}

// A tile's job starts in the update that has its data, and a newer
// generation supersedes the job in flight, which a worker that hasn't
// started it may skip.
@(test)
tests__tile_jobs_test__a_newer_generation_supersedes_the_job_in_flight :: proc(t: ^testing.T) {
	testkit.begin(t)
	manual := manual_default()
	defer manual_destroy(&manual)
	test := test_make(manual_create(manual_clone(&manual)), {})
	defer test_destroy(&test)
	tile_test_set_layers(&test.tile, tile_test_layer(`{"id": "dots", "type": "circle"}`))
	test_update(&test)
	testing.expectf(t, manual_submitted(&manual) == 0, "no data yet: %v != 0", manual_submitted(&manual))
	one_tile_set_data(&test.tile, points())
	test_update(&test)
	testing.expect_value(t, manual_submitted(&manual), 1)

	first := manual_take(&manual)
	defer job_run_destroy(&first)
	one_tile_set_data(&test.tile, points())
	testing.expect(t, sync.atomic_load_explicit(&first.superseded.superseded, .Relaxed))
}

// A raster tile of `kind`, `x`/0 of zoom 1, and a second one at `x + 1`,
// whose jobs run on `workers`, which it takes ownership of. Free it with
// `one_tile_destroy`.
@(private = "file", require_results)
raster_tiles :: proc(pool_: ^Task_Group, workers: ^Tile_Workers, kind: mln_style.Source_Kind) -> One_Tile {
	store := tile_store(pool_, workers)
	tiles := one_tile_make(store, kind, data_tile_id_from_zxy(1, 0, 0), .Static)
	one_tile_add(&tiles, data_tile_id_from_zxy(1, 1, 0))
	return tiles
}

// The size of the image a raster tile shows.
@(private = "file")
raster_size :: proc(tiles: ^One_Tile, x: u32) -> Maybe(mln_style.Size) {
	contents := tile_contents(one_tile_tile_at(tiles, data_tile_id_from_zxy(1, x, 0)))
	if contents == nil {
		return nil
	}
	raster, ok := &contents.(Raster_Contents)
	if !ok {
		return nil
	}
	return raster_image_size(&raster.image)
}

// While the map moves, a frame takes in at least one of the replies that came and
// no more than its budget has room for, four images, and the frames after it take the
// rest. Without a budget every reply applies at once.
@(test)
port__tile_jobs_test__a_frame_takes_in_the_replies_of_its_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	pool_ := task_group_make(&threads)
	defer task_group_destroy(&pool_)
	ids: [6]Data_Tile_ID
	for &id, i in ids {
		id = data_tile_id_from_zxy(3, u32(i), 0)
	}
	store := tile_store(&pool_, inline_workers_create())
	tiles := one_tile_make(store, .Raster, ids[0], .Continuous)
	defer one_tile_destroy(&tiles)
	for id in ids[1:] {
		one_tile_add(&tiles, id)
	}
	// Starts the decodes of new images, whose replies come at once.
	decode :: proc(tiles: ^One_Tile, ids: []Data_Tile_ID, size: u32) {
		for id in ids {
			one_tile_set_image(tiles, id, png_(size, size))
		}
		tile_store_drive(&tiles.store)
	}
	shown :: proc(tiles: ^One_Tile, ids: []Data_Tile_ID, size: u32) -> (count: int) {
		for id in ids {
			contents := tile_contents(one_tile_tile_at(tiles, id))
			if contents == nil {
				continue
			}
			raster := (&contents.(Raster_Contents)) or_continue
			count += int(raster_image_size(&raster.image) == mln_style.Size{size, size})
		}
		return count
	}

	decode(&tiles, ids[:], 8)
	tile_store_begin_update_ingest(&tiles.store, true)
	tile_store_receive(&tiles.store)
	first := shown(&tiles, ids[:], 8)
	testing.expectf(t, 1 <= first && first <= 4, "%d images in the first frame", first)
	testing.expect(t, tile_store_has_pending_replies(&tiles.store))
	tile_store_receive(&tiles.store)
	testing.expect_value(t, shown(&tiles, ids[:], 8), first)
	for frames := 1; tile_store_has_pending_replies(&tiles.store); frames += 1 {
		if !testing.expect(t, frames < len(ids), "each frame takes one at least") {
			return
		}
		ingest_budget_reset(&tiles.store.ingest_budget)
		tile_store_receive(&tiles.store)
	}
	testing.expect_value(t, shown(&tiles, ids[:], 8), len(ids))

	decode(&tiles, ids[:], 16)
	tile_store_begin_update_ingest(&tiles.store, false)
	tile_store_receive(&tiles.store)
	testing.expect_value(t, shown(&tiles, ids[:], 16), len(ids))

	// The store frees the replies that are left when it ends.
	decode(&tiles, ids[:], 8)
	tile_store_begin_update_ingest(&tiles.store, true)
	tile_store_receive(&tiles.store)
	testing.expect(t, tile_store_has_pending_replies(&tiles.store))
}

// Decodes come back in any order: each tile takes only the reply of its
// current generation, and one whose data changed while it decoded decodes
// its newest data next and never shows the stale image.
@(test)
tests__tile_jobs_test__raster_decodes_apply_in_any_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	pool_ := task_group_make(&threads)
	defer task_group_destroy(&pool_)
	manual := manual_default()
	defer manual_destroy(&manual)
	tiles := raster_tiles(&pool_, manual_create(manual_clone(&manual)), .Raster)
	defer one_tile_destroy(&tiles)
	ids := [?]Data_Tile_ID{data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)}
	sizes := [?]u32{16, 32}
	for id, i in ids {
		one_tile_set_image(&tiles, id, png_(sizes[i], sizes[i]))
	}
	one_tile_update(&tiles)
	first := manual_take(&manual)
	second := manual_take(&manual)
	manual_reply(&manual, inline_workers_run(second))
	manual_reply(&manual, inline_workers_run(first))
	one_tile_update(&tiles)
	testing.expect_value(t, raster_size(&tiles, 0), {16, 16})
	testing.expect_value(t, raster_size(&tiles, 1), {32, 32})

	// New data while the decode of the last runs: the last's reply is stale.
	one_tile_set_image(&tiles, ids[0], png_(8, 8))
	one_tile_update(&tiles)
	stale := manual_take(&manual)
	one_tile_set_image(&tiles, ids[0], png_(4, 4))
	testing.expect(t, sync.atomic_load_explicit(&stale.superseded.superseded, .Relaxed))
	one_tile_update(&tiles)
	testing.expectf(
		t,
		manual_submitted(&manual) == 3,
		"one decode in flight per tile: %v != 3",
		manual_submitted(&manual),
	)
	manual_reply(&manual, inline_workers_run(stale))
	one_tile_update(&tiles)
	stale_size := raster_size(&tiles, 0)
	testing.expectf(t, stale_size == {16, 16}, "the stale image isn't shown: %v", stale_size)
	testing.expect(t, !tile_is_complete(one_tile_tile(&tiles)))
	manual_run(&manual)
	one_tile_update(&tiles)
	testing.expect_value(t, raster_size(&tiles, 0), {4, 4})
	testing.expect(t, tile_is_complete(one_tile_tile(&tiles)))
	one_tile_destroy(&tiles)
	testing.expect(t, task_group_wait(&pool_))
}

// A Web Worker that dies while it decodes a raster-dem tile: the tile kept
// its data, which it sends again to the worker in its place.
@(test)
tests__tile_jobs_test__a_decode_whose_worker_is_lost_runs_again_with_the_kept_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	pool_ := task_group_make(&threads)
	defer task_group_destroy(&pool_)
	instances := instances_make(1)
	defer instances_destroy(&instances)
	kind := mln_style.Source_Kind.Raster_Dem
	tiles := raster_tiles(&pool_, instances_workers(&instances), kind)
	defer one_tile_destroy(&tiles)
	id := tiles.id
	one_tile_set_image(&tiles, id, png_(16, 16))
	one_tile_update(&tiles)
	expect_queued(t, &instances, 0, 1)

	instances_kill(&instances, 0)
	one_tile_update(&tiles)
	testing.expect_value(t, instances.state.started, 2)
	expect_queued(t, &instances, 0, 1, "the decode runs again, on the new worker")
	testing.expect(t, !tile_is_complete(one_tile_tile(&tiles)))
	instances_step(&instances, 0)
	one_tile_update(&tiles)
	testing.expect(t, tile_is_complete(one_tile_tile(&tiles)) && tile_is_renderable(one_tile_tile(&tiles)))
	contents := tile_contents(one_tile_tile(&tiles))
	if !testing.expect(t, contents != nil, "a DEM") {
		return
	}
	dem, is_dem := &contents.(Dem_Contents)
	if !testing.expect(t, is_dem, "a DEM") {
		return
	}
	testing.expect_value(t, dem.dem.dim, 16)
	one_tile_destroy(&tiles)
	testing.expect(t, task_group_wait(&pool_))
}

// A canonical tile's upload moves its bucket vertices into the context's
// stores once and frees the CPU vector; a second upload reuses the same
// stored buffer.
@(test)
tests__tile_jobs_test__a_tiles_upload_moves_its_vertices_into_the_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool()
	defer pool_destroy(&threads)
	thread_pool := task_group_make(&threads)
	defer task_group_destroy(&thread_pool)
	id := data_tile_id_make(0, mln_style.canonical_tile_id_make(0, 0, 0))
	tiles := one_tile_make(tile_store(&thread_pool, inline_workers_create()), .Geometry, id, .Continuous)
	defer one_tile_destroy(&tiles)
	tile_test_set_layers(&tiles, tile_test_layer(`{"id": "circles", "type": "circle"}`))
	one_tile_set_data(&tiles, points())
	one_tile_settle(&tiles, {id})
	source, has_source := &tiles.store.sources[tiles.key]
	ctx := &tiles.store.ctx
	if !testing.expect(t, has_source, "the source") {
		return
	}

	Circles :: struct {
		moved:  bool,
		empty:  bool,
		stored: Maybe(Vertex_Buffer), // Owned.
	}
	circles_destroy :: proc(self: ^Circles) {
		if stored, ok := &self.stored.?; ok {
			vertex_buffer_destroy(stored)
		}
		self^ = {}
	}
	// Whether the circles' vertices of tile `id` moved out of its bucket and
	// its data is gone, and the stored vertices they moved into.
	circles :: proc(source: ^Source_Tiles, id: Data_Tile_ID) -> (circles: Circles, ok: bool) {
		tile := source_tiles_tile(source, id)
		if tile == nil {
			return
		}
		contents := tile_contents(tile)
		if contents == nil {
			return
		}
		geometry := contents_geometry(contents)
		if geometry == nil {
			return
		}
		bucket: ^Test_Bucket(Test_Circle_Binders)
		for erased in geometry.result.layer_render_data.buckets {
			bucket = erased_bucket_downcast_ref(Test_Bucket(Test_Circle_Binders), erased)
			if bucket != nil {
				break
			}
		}
		if bucket == nil {
			return
		}
		vertices := &bucket.vertices
		circles = {
			moved = geometry_list_is_moved(vertices),
			empty = len(geometry_list_data(vertices)) == 0,
		}
		if circles.moved {
			if stored, has_stored := bucket_vertices(&geometry.bucket_geometry, vertices); has_stored {
				circles.stored = stored
			}
		}
		return circles, true
	}
	before, has_before := circles(source, id)
	defer circles_destroy(&before)
	testing.expect(
		t,
		has_before && !before.moved && !before.empty && before.stored == nil,
		"the tile holds CPU vertices before upload",
	)

	Env :: struct {
		source: ^Source_Tiles, // Borrowed: valid during the call.
		ctx:    ^Store_Context, // Borrowed: valid during the call.
		id:     Data_Tile_ID,
	}
	env := Env{source, ctx, id}
	with_context(t, proc(t: ^testing.T, _: ^mln_gfx.Gpu, context_: ^Draw_Context, env: ^Env) {
			source_tiles_upload_at(env.source, env.id, nil, &env.ctx.atlas, context_)
			first, has_first := circles(env.source, env.id)
			defer circles_destroy(&first)
			first_stored, has_first_stored := &first.stored.?
			testing.expect(t, has_first && first.moved && first.empty && has_first_stored, "the tile's data moved")
			source_tiles_upload_at(env.source, env.id, nil, &env.ctx.atlas, context_)
			second, has_second := circles(env.source, env.id)
			defer circles_destroy(&second)
			second_stored, has_second_stored := &second.stored.?
			testing.expect(
				t,
				has_first == has_second &&
				first.moved == second.moved &&
				first.empty == second.empty &&
				has_first_stored == has_second_stored &&
				(!has_first_stored || vertex_buffer_equal(first_stored, second_stored)),
				"a second upload keeps the same stored vertices",
			)
		}, &env)
}
