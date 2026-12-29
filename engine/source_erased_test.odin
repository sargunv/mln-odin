#+test
#+private file
package mln_engine

// The erasure of source types and origins, and what they hand over.

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A description that counts how often it is destroyed.
Counted :: struct {
	drops: ^int, // Borrowed: valid for the test.
	bytes: int,
}

counted_destroy :: proc(self: ^Counted) {
	if self.drops != nil {
		self.drops^ += 1
	}
	self^ = {}
}

// What a test's source type counts.
Counts :: struct {
	described: int,
	dropped:   int,
	// Where `keeps_describe` leaves its `respond`.
	respond:   support.Task(Described(Counted)),
}

// The counts of the test that runs on this thread.
@(thread_local)
counts_current: Counts

// Answers at once with how many bytes `data` has.
answers_describe :: proc(
	options: ^mln_style.Image_Source_Options,
	world: ^mln_style.World_Mapping,
	data: Data,
	respond: support.Task(Described(Counted)),
) {
	respond := respond
	counts_current.described += 1
	bytes := len(data.bytes) if data != nil else 0
	support.arc_release(data)
	support.task_run(&respond, Described(Counted){value = Counted{&counts_current.dropped, bytes}})
}

// Keeps `respond` for later.
keeps_describe :: proc(
	options: ^mln_style.Image_Source_Options,
	world: ^mln_style.World_Mapping,
	data: Data,
	respond: support.Task(Described(Counted)),
) {
	support.arc_release(data)
	counts_current.respond = respond
}

fails_describe :: proc(
	options: ^mln_style.Image_Source_Options,
	world: ^mln_style.World_Mapping,
	data: Data,
	respond: support.Task(Described(Counted)),
) {
	respond := respond
	support.arc_release(data)
	support.task_run(&respond, Described(Counted){err = mln_style.error_failed("no")})
}

answers_describe_image :: proc(
	options: ^mln_style.Image_Source_Options,
	image: mln_style.Premultiplied_Image,
	allocator: runtime.Allocator,
) -> Described(Counted) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	return {value = Counted{&counts_current.dropped, len(image.data)}}
}

ready_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> Source_Loading_Load(Counted) {
	return Counted{&counts_current.dropped, 7}
}

fetch_load :: proc(
	source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	allocator: runtime.Allocator,
) -> Source_Loading_Load(Counted) {
	return Fetch(Fetch_Source(strings.clone("u", allocator)))
}

ready_metadata_changed :: proc(old, new_: ^Counted) -> bool {
	return old == nil && new_ != nil
}

no_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
	return supply_image(proc(source: ^mln_style.Source) -> Maybe(Source_Image) {return nil})
}

Table :: Source_Type_Type(mln_style.Image_Source_Type, Counted)

@(rodata)
answers_type := Table {
	DESCRIBES_IN_WORLD  = true,
	load                = ready_load,
	describe            = answers_describe,
	describe_image      = answers_describe_image,
	metadata_changed    = ready_metadata_changed,
	supply              = no_supply,
	destroy_description = counted_destroy,
}

@(rodata)
keeps_type := Table {
	describe            = keeps_describe,
	load                = fetch_load,
	supply              = no_supply,
	destroy_description = counted_destroy,
}

@(rodata)
fails_type := Table {
	describe            = fails_describe,
	supply              = no_supply,
	destroy_description = counted_destroy,
}

// Every proc that may be nil is.
@(rodata)
defaults_type := Table {
	supply = no_supply,
}

// What a describe job answered.
Answer :: struct {
	answers:     int,
	dropped:     int, // Responds destroyed, run or not.
	description: mln_style.Erased_Description, // Strong.
	message:     string, // In temp memory.
}

answer_destroy :: proc(self: ^Answer) {
	support.arc_release(self.description)
	self^ = {}
}

answer_respond :: proc(answer: ^Answer) -> support.Task(Described(mln_style.Erased_Description)) {
	return support.task_make(answer, proc(captured: ^^Answer, described: Described(mln_style.Erased_Description)) {
		captured^.answers += 1
		captured^.description = described.value.? or_else nil
		captured^.message = described.err.message if described.err != nil else ""
	}, proc(captured: ^^Answer) {captured^.dropped += 1})
}

bytes_data :: proc(count: int) -> Data {
	return mln_wire.shared_bytes_create(make([dynamic]u8, count))
}

image_source :: proc() -> mln_style.Source {
	return mln_style.image_source("s", {})
}

raster_source :: proc() -> mln_style.Source {
	return mln_style.raster_source(
		"r",
		nil,
		mln_style.Partial_Tileset{allocator = context.allocator},
		mln_style.TILE_SIZE_I,
	)
}

run_describe_job :: proc(table: ^Table, source: ^mln_style.Source, data: Data, answer: ^Answer) {
	type := erased_entry(table)
	world: mln_style.World_Mapping
	job := erased_source_type_describe_job(type, source, &world, data)
	erased_source_type_release(type) // The job outlives the type.
	support.task_run(&job, answer_respond(answer))
}

@(test)
port__source__erased__a_describe_job_erases_the_description :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	counts := &counts_current
	source := image_source()
	defer mln_style.source_destroy(&source)
	answer: Answer
	run_describe_job(&answers_type, &source, bytes_data(3), &answer)
	testing.expect_value(t, answer.answers, 1)
	testing.expect_value(t, answer.dropped, 1)
	testing.expect_value(t, answer.message, "")
	counted, ok := support.arc_erased_get(answer.description, Counted)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, counted.bytes, 3)
	}
	testing.expect_value(t, counts.dropped, 0)
	answer_destroy(&answer)
	testing.expect_value(t, counts.dropped, 1)
}

@(test)
port__source__erased__a_describe_job_passes_errors_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	counts := &counts_current
	source := image_source()
	defer mln_style.source_destroy(&source)
	raster := raster_source()
	defer mln_style.source_destroy(&raster)
	cases := []struct {
		table:   ^Table,
		source:  ^mln_style.Source,
		message: string,
	} {
		{&fails_type, &source, "no"},
		{&defaults_type, &source, "a image source fetches nothing"},
		{&answers_type, &raster, "a source of another type"},
	}
	for case_ in cases {
		answer: Answer
		run_describe_job(case_.table, case_.source, bytes_data(2), &answer)
		testing.expect_value(t, answer.answers, 1)
		testing.expect_value(t, answer.dropped, 1)
		testing.expect(t, answer.description == nil)
		testing.expect_value(t, answer.message, case_.message)
	}
	testing.expect_value(t, counts.described, 0)
}

// A job that never runs frees its data and its options, and a type that
// discards its `respond` discards the caller's.
@(test)
port__source__erased__a_dropped_describe_job_frees_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	counts := &counts_current
	source := image_source()
	defer mln_style.source_destroy(&source)
	type := erased_entry(&keeps_type)
	defer erased_source_type_release(type)
	world: mln_style.World_Mapping
	data := bytes_data(2)
	defer support.arc_release(data)

	job := erased_source_type_describe_job(type, &source, &world, support.arc_clone(data))
	testing.expect_value(t, support.arc_strong_count(data), 2)
	support.task_discard(&job)
	testing.expect_value(t, support.arc_strong_count(data), 1)

	answer: Answer
	job = erased_source_type_describe_job(type, &source, &world, support.arc_clone(data))
	support.task_run(&job, answer_respond(&answer))
	testing.expect_value(t, support.arc_strong_count(data), 1)
	testing.expect_value(t, answer.dropped, 0)
	support.task_discard(&counts.respond)
	testing.expect_value(t, answer.answers, 0)
	testing.expect_value(t, answer.dropped, 1)
}

@(test)
port__source__erased__a_describe_image_job_answers_or_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	counts := &counts_current
	source := image_source()
	defer mln_style.source_destroy(&source)
	raster := raster_source()
	defer mln_style.source_destroy(&raster)
	cases := []struct {
		table:   ^Table,
		source:  ^mln_style.Source,
		message: string,
	} {
		{&answers_type, &source, ""},
		{&defaults_type, &source, "a image source fetches no image"},
		{&answers_type, &raster, "a source of another type"},
	}
	for case_ in cases {
		type := erased_entry(case_.table)
		discarded := erased_source_type_describe_image_job(type, case_.source)
		support.task_discard(&discarded)
		job := erased_source_type_describe_image_job(type, case_.source)
		erased_source_type_release(type)
		call := Describe_Image_Job_Call {
			image = mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1}),
		}
		support.task_run(&job, &call)
		testing.expect(t, call.image.data == nil)
		description := call.described.value.? or_else nil
		if case_.message == "" {
			counted, ok := support.arc_erased_get(description, Counted)
			testing.expect(t, ok && counted.bytes == 8)
			testing.expect(t, call.described.err == nil)
		} else {
			testing.expect(t, description == nil)
			testing.expect_value(t, call.described.err.message, case_.message)
		}
		support.arc_release(description)
	}
	testing.expect_value(t, counts.dropped, 1)
}

@(test)
port__source__erased__an_entry_answers_for_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	counts := &counts_current
	source := image_source()
	defer mln_style.source_destroy(&source)
	raster := raster_source()
	defer mln_style.source_destroy(&raster)
	type := erased_entry(&answers_type)
	defer erased_source_type_release(type)
	defaults := erased_entry(&defaults_type)
	defer erased_source_type_release(defaults)
	keeps := erased_entry(&keeps_type)
	defer erased_source_type_release(keeps)

	style := erased_source_type_style(type)
	testing.expect_value(t, mln_style.erased_style_source_type_info(style).name, "image")
	mln_style.erased_style_source_type_release(style)
	testing.expect(t, erased_source_type_describes_in_world(type))
	testing.expect(t, !erased_source_type_describes_in_background(type))
	supplied := erased_source_type_supply(type, &source)
	defer supply_destroy(&supplied)
	_, is_image := supplied.(Image_Of)
	testing.expect(t, is_image)

	destroy :: proc(description: ^mln_style.Erased_Description) {
		support.arc_release(description^)
		description^ = nil
	}
	load := erased_source_type_plan_load(type, &source)
	description, is_ready := load.(mln_style.Erased_Description)
	testing.expect(t, is_ready)
	described := mln_style.source_with_description(&source, support.arc_clone(description))
	defer mln_style.source_destroy(&described)
	source_loading_load_destroy(&load, destroy)
	testing.expect(t, load == Source_Loading_Load_Done{})
	testing.expect_value(t, counts.dropped, 0)
	load = erased_source_type_plan_load(type, &raster)
	testing.expect(t, load == Source_Loading_Load_Done{})
	load = erased_source_type_plan_load(defaults, &source)
	testing.expect(t, load == Source_Loading_Load_Done{})
	load = erased_source_type_plan_load(keeps, &source)
	fetch, is_fetch := &load.(Fetch)
	expected := Fetch(Fetch_Source("u"))
	testing.expect(t, is_fetch && fetch_equal(fetch, &expected))
	source_loading_load_destroy(&load, destroy)

	testing.expect(t, erased_source_type_metadata_changed(type, &source, &described))
	testing.expect(t, !erased_source_type_metadata_changed(type, &described, &described))
	testing.expect(t, !erased_source_type_metadata_changed(type, &raster, &described))
	testing.expect(t, !erased_source_type_metadata_changed(type, &source, &raster))
	testing.expect(t, !erased_source_type_metadata_changed(defaults, &source, &described))
	_, has_attribution := erased_source_type_attribution(type, &source)
	testing.expect(t, !has_attribution)
	none := Offline_Resources(Offline_Resources_None{})
	offline := erased_source_type_offline(type, &source)
	testing.expect(t, offline_resources_equal(&offline, &none))
	_, err := erased_source_type_offline_tileset(type, &source, nil)
	testing.expect_value(t, err.? or_else "", "a image source has no TileJSON")
	_, err = erased_source_type_offline_tileset(type, &raster, nil)
	testing.expect_value(t, err.? or_else "", "a source of another type")
	value, query_err := erased_source_type_query_feature_extension(type, &source, nil, "", "", nil)
	defer feature_extension_value_destroy(&value)
	testing.expect(t, query_err == nil)
	_, is_value := value.(Feature_Extension_Value_Value)
	testing.expect(t, is_value)
}

// A type that leaves every defaulted slot of the erased vtable nil, as an
// application's does.
@(test)
port__source__erased__a_type_without_methods_has_the_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	@(static, rodata)
	vtable := Erased_Source_Type_VTable{}
	type := Erased_Source_Type {
		vtable = &vtable,
	}
	source := image_source()
	defer mln_style.source_destroy(&source)
	world: mln_style.World_Mapping
	answer: Answer
	job := erased_source_type_describe_job(&type, &source, &world, bytes_data(1))
	support.task_run(&job, answer_respond(&answer))
	testing.expect_value(t, answer.message, "a image source fetches nothing")
	call := Describe_Image_Job_Call {
		image = mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}),
	}
	image_job := erased_source_type_describe_image_job(&type, &source)
	support.task_run(&image_job, &call)
	testing.expect_value(t, call.described.err.message, "a image source fetches no image")
	testing.expect(t, erased_source_type_plan_load(&type, &source) == Source_Loading_Load_Done{})
	testing.expect(t, !erased_source_type_describes_in_background(&type))
	testing.expect(t, !erased_source_type_describes_in_world(&type))
	testing.expect(t, !erased_source_type_metadata_changed(&type, &source, &source))
	_, has_attribution := erased_source_type_attribution(&type, &source)
	testing.expect(t, !has_attribution)
	offline := erased_source_type_offline(&type, &source)
	_, is_none := offline.(Offline_Resources_None)
	testing.expect(t, is_none)
	_, err := erased_source_type_offline_tileset(&type, &source, nil)
	testing.expect_value(t, err.? or_else "", "a image source has no TileJSON")
}

// An origin that counts its hooks; its tiles and replies own a string each.
Origin :: struct {
	name:     string, // Owned.
	received: ^int, // Borrowed: valid for the test.
	hooks:    ^int, // Borrowed: valid for the test.
}

string_destroy :: proc(s: ^string) {
	delete(s^)
	s^ = ""
}

@(rodata)
origin_type := Tile_Origin_Type(Origin, string, string) {
	kind = proc(self: ^Origin) -> Tile_Kind {return .Dem},
	source_version = proc(self: ^Origin) -> u64 {return 5},
	update = proc(self: ^Origin, update: ^Origin_Update) -> Maybe(Cover) {
		return Cover{tile_size = 256} if origin_update_needs_relayout(update) else nil
	},
	start = proc(self: ^Origin, cx: ^Load_Context) -> string {return strings.clone(self.name)},
	receive = proc(self: ^Origin, tile: ^string, reply: string, cx: ^Load_Context) {
		self.received^ += 1
		delete(tile^)
		tile^ = reply
	},
	set_necessity = proc(self: ^Origin, tile: ^string, previous: Maybe(Tile_Necessity), cx: ^Load_Context) {
		self.hooks^ += 1 if previous == nil else 1000
	},
	refresh = proc(self: ^Origin, tile: ^string, cx: ^Load_Context) -> bool {return false},
	retry = proc(self: ^Origin, tile: ^string, cx: ^Load_Context) {self.hooks^ += 10},
	failed = proc(self: ^Origin, tile: ^string, cx: ^Load_Context) {self.hooks^ += 100},
	destroy = proc(self: ^Origin) {delete(self.name)},
	destroy_tile = string_destroy,
	destroy_reply = string_destroy,
}

// An origin with only the hooks that have no default.
Plain :: struct {}

@(rodata)
plain_type := Tile_Origin_Type(Plain, struct {}, struct {}) {
	kind = proc(self: ^Plain) -> Tile_Kind {return .Raster},
	update = proc(self: ^Plain, update: ^Origin_Update) -> Maybe(Cover) {return nil},
	start = proc(self: ^Plain, cx: ^Load_Context) -> struct{} {return {}},
	receive = proc(self: ^Plain, tile: ^struct{}, reply: struct{}, cx: ^Load_Context) {},
}

@(test)
port__source__erased__an_origin_box_calls_its_hooks_and_drops_its_replies :: proc(t: ^testing.T) {
	testkit.begin(t)
	received, hooks: int
	supply := supply_tiles(Origin{strings.clone("start"), &received, &hooks}, &origin_type)
	defer supply_destroy(&supply)
	origin, _ := supply.(^Erased_Origin)
	testing.expect_value(t, erased_origin_kind(origin), Tile_Kind.Dem)
	testing.expect_value(t, erased_origin_source_version(origin), 5)
	testing.expect(t, erased_origin_update(origin, {}) == nil)
	cover, ok := erased_origin_update(origin, {needs_relayout = true}).?
	testing.expect(t, ok && cover.tile_size == 256)

	state := erased_origin_start(origin, nil)
	defer support.erased_destroy(&state)
	lent := support.erased_lend(state)
	testing.expect_value(t, typed(string, lent)^, "start")
	erased_origin_receive(origin, lent, support.erased_make(strings.clone("reply"), string_destroy), nil)
	testing.expect_value(t, typed(string, lent)^, "reply")
	// One of another type is destroyed.
	erased_origin_receive(origin, lent, support.erased_make(new(int), proc(p: ^^int) {free(p^)}), nil)
	testing.expect_value(t, received, 1)
	erased_origin_set_necessity(origin, lent, nil, nil)
	erased_origin_retry(origin, lent, nil)
	erased_origin_failed(origin, lent, nil)
	testing.expect_value(t, hooks, 111)
	erased_origin_set_necessity(origin, lent, Tile_Necessity.Required, nil)
	testing.expect_value(t, hooks, 1111)
	testing.expect(t, !erased_origin_refresh(origin, lent, nil))
}

@(test)
port__source__erased__an_origin_without_hooks_has_the_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	origin := erased_origin_create(Plain{}, &plain_type)
	defer erased_origin_destroy(origin)
	testing.expect_value(t, erased_origin_source_version(origin), 0)
	state := erased_origin_start(origin, nil)
	defer support.erased_destroy(&state)
	lent := support.erased_lend(state)
	testing.expect(t, state.ptr != nil)
	erased_origin_set_necessity(origin, lent, nil, nil)
	erased_origin_retry(origin, lent, nil)
	erased_origin_failed(origin, lent, nil)
	testing.expect(t, erased_origin_refresh(origin, lent, nil))
}

@(test)
port__source__loading__offline_resources_clone_and_compare :: proc(t: ^testing.T) {
	testkit.begin(t)
	tileset := mln_style.tileset_default()
	defer mln_style.tileset_destroy(&tileset)
	cases := []Offline_Resources {
		Offline_Resources_None{},
		Offline_Resources_Tiles{tileset, 256, true},
		Offline_Resources_Tiles{tileset, 512, true},
		Offline_Resources_Tile_Json{"u", 256, true},
		Offline_Resources_Tile_Json{"u", 256, false},
		Offline_Resources_Source{"u"},
		Offline_Resources_Source{""},
		Offline_Resources_Image{"u"},
	}
	for &a, i in cases {
		clone := offline_resources_clone(&a)
		for &b, j in cases {
			testing.expect_value(t, offline_resources_equal(&clone, &b), i == j)
		}
		offline_resources_destroy(&clone)
		offline_resources_destroy(&clone)
	}
	fetches := []Fetch{Fetch_Source("a"), Fetch_Source("b"), Fetch_Image("a")}
	for &a, i in fetches {
		clone := fetch_clone(&a)
		for &b, j in fetches {
			testing.expect_value(t, fetch_equal(&clone, &b), i == j)
		}
		fetch_destroy(&clone)
	}
}

@(test)
port__source__payloads_and_images_share_what_they_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := bytes_data(1)
	defer support.arc_release(data)
	payload := Tile_Payload(Tile_Payload_Image(support.arc_clone(data)))
	copied := tile_payload_clone(&payload)
	testing.expect_value(t, support.arc_strong_count(data), 3)
	tile_payload_destroy(&payload)
	tile_payload_destroy(&payload)
	tile_payload_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(data), 1)

	image := Source_Image {
		image = Source_Pixels(
			mln_style.shared_premultiplied_image_create(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})),
		),
	}
	shared := source_image_clone(&image)
	testing.expect(t, shared == image)
	source_image_destroy(&image)
	source_image_destroy(&shared)
	testing.expect(t, shared.image == nil)
}

// The text of the settings, without and with a file source.
@(test)
port__source__map_settings_debug_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	settings := Source_Map_Settings {
		mode        = .Static,
		pixel_ratio = 2,
		max_zoom    = 25.5,
	}
	defer source_map_settings_destroy(&settings)
	copied := source_map_settings_clone(&settings)
	defer source_map_settings_destroy(&copied)
	b := strings.builder_make(context.temp_allocator)
	source_map_settings_debug_format(&b, &copied)
	testing.expect_value(
		t,
		strings.to_string(b),
		"MapSettings { mode: Static, pixel_ratio: 2.0, world: WorldMapping(Mercator), max_zoom: 25.5, file_source: None }",
	)
	file_source: File_Source
	given := Source_Map_Settings {
		file_source = &file_source,
	}
	strings.builder_reset(&b)
	source_map_settings_debug_format(&b, &given)
	testing.expect(t, strings.has_suffix(strings.to_string(b), ", file_source: Some(..) }"))
}

@(test)
port__source__a_replier_sends_or_drops_its_reply :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := inbox_make(support.arc_closure_from_proc(proc(env: rawptr) {}))
	replier := Replier {
		inbox = inbox_sender_clone(&inbox.sender),
		load  = 4,
	}
	copied := replier_clone(&replier)
	replier_destroy(&replier)
	replier_destroy(&replier)
	defer replier_destroy(&copied)

	drops := 0
	replier_send(&copied, Counted{&drops, 1}, counted_destroy)
	event, ok := inbox_next(&inbox)
	testing.expect(t, ok)
	load, is_load := &event.(Tile_Event_Load)
	testing.expect(t, is_load && load.load == 4)
	if is_load {
		counted, is_counted := support.erased_get(load.reply, Counted)
		testing.expect(t, is_counted && counted.bytes == 1)
	}
	testing.expect_value(t, drops, 0)
	tile_event_destroy(&event)
	testing.expect_value(t, drops, 1)

	// One that the tile store never takes is destroyed with the inbox, and one
	// sent after that at once.
	replier_send(&copied, Counted{&drops, 2}, counted_destroy)
	inbox_destroy(&inbox)
	testing.expect_value(t, drops, 2)
	replier_send(&copied, Counted{&drops, 3}, counted_destroy)
	testing.expect_value(t, drops, 3)
}

// A type with every method, whose answers tell what it was given.
told_type := Table {
	DESCRIBES_IN_BACKGROUND = true,
	describe = proc(
		options: ^mln_style.Image_Source_Options,
		world: ^mln_style.World_Mapping,
		data: Data,
		respond: support.Task(Described(Counted)),
	) {
		respond := respond
		support.arc_release(data)
		wraps := mln_style.world_mapping_wraps(world)
		support.task_run(&respond, Described(Counted){value = Counted{&counts_current.dropped, int(wraps)}})
	},
	supply = no_supply,
	attribution = proc(
		source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
		allocator: runtime.Allocator,
	) -> (
		text: string,
		ok: bool,
	) {
		return strings.clone("whose", allocator), true
	},
	offline = proc(
		source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
		allocator: runtime.Allocator,
	) -> Offline_Resources {
		return Offline_Resources_Image{strings.clone("u", allocator)}
	},
	offline_tileset = proc(
		source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
		tilejson: []u8,
		allocator: runtime.Allocator,
	) -> (
		tileset: mln_style.Tileset,
		err: Maybe(string),
	) {
		return {}, string(tilejson)
	},
	query_feature_extension = proc(
		source: ^mln_style.Source,
		feature: ^Tile_Feature,
		extension: string,
		field: string,
		args: ^mln_style.Property_Map,
		allocator: runtime.Allocator,
	) -> (
		value: Feature_Extension_Value,
		err: mln_style.Error,
	) {
		return {}, mln_style.error_failed(strings.concatenate({extension, ".", field}, context.temp_allocator))
	},
	destroy_description = counted_destroy,
}

@(test)
port__source__erased__an_entry_calls_its_types_methods :: proc(t: ^testing.T) {
	testkit.begin(t)
	counts_current = {}
	source := image_source()
	defer mln_style.source_destroy(&source)
	raster := raster_source()
	defer mln_style.source_destroy(&raster)
	type := erased_entry(&told_type)
	defer erased_source_type_release(type)
	testing.expect(t, erased_source_type_describes_in_background(type) && !erased_source_type_describes_in_world(type))
	attribution, has_attribution := erased_source_type_attribution(type, &source)
	defer delete(attribution)
	testing.expect(t, has_attribution && attribution == "whose")
	_, has_attribution = erased_source_type_attribution(type, &raster)
	testing.expect(t, !has_attribution)
	expected := Offline_Resources(Offline_Resources_Image{"u"})
	offline := erased_source_type_offline(type, &source)
	defer offline_resources_destroy(&offline)
	testing.expect(t, offline_resources_equal(&offline, &expected))
	other := erased_source_type_offline(type, &raster)
	_, is_none := other.(Offline_Resources_None)
	testing.expect(t, is_none)
	_, tileset_err := erased_source_type_offline_tileset(type, &source, transmute([]u8)string("{}"))
	testing.expect_value(t, tileset_err, Maybe(string)("{}"))
	_, err := erased_source_type_query_feature_extension(type, &source, nil, "supercluster", "leaves", nil)
	testing.expect(t, err != nil && err.message == "supercluster.leaves")

	// The job keeps the world that it was made for.
	identity := support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy)
	for wraps in ([2]bool{true, false}) {
		world := mln_style.world_mapping_make(support.arc_clone(identity)) if !wraps else mln_style.World_Mapping{}
		job := erased_source_type_describe_job(type, &source, &world, nil)
		mln_style.world_mapping_destroy(&world)
		answer: Answer
		support.task_run(&job, answer_respond(&answer))
		described, ok := support.arc_erased_get(answer.description, Counted)
		testing.expect(t, ok && described.bytes == int(wraps))
		answer_destroy(&answer)
	}
	support.arc_release(identity)
}

@(test)
port__source__a_tile_kind_is_its_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_present(t, tile_kind_from_source_kind(.Geometry), Tile_Kind.Geometry)
	expect_present(t, tile_kind_from_source_kind(.Raster), Tile_Kind.Raster)
	expect_present(t, tile_kind_from_source_kind(.Raster_Dem), Tile_Kind.Dem)
	expect_absent(t, tile_kind_from_source_kind(.None))
	expect_absent(t, tile_kind_from_source_kind(.Any))
}

// Tile 0/0/0 of `kind`, whose jobs run at once, or in `group`.
hooked_tile :: proc(group: ^Task_Group, kind: mln_style.Source_Kind) -> One_Tile {
	return one_tile_make(tile_store(group, inline_workers_create()), kind, data_tile_id_from_zxy(0, 0, 0), .Static)
}

// Runs `f` with the tile, as an origin's hook sees it.
in_hook :: proc(tile: ^One_Tile, f: proc(cx: ^Load_Context), loc := #caller_location) {
	tile_mut, source := one_tile_begin(tile)
	cx := Load_Context {
		tile = &tile_mut,
	}
	f(&cx)
	source_tiles_end_update(source, &tile_mut)
}

expect_told :: proc(t: ^testing.T, tile: ^One_Tile, expected: string, loc := #caller_location) {
	errors := one_tile_errors(tile)
	defer {
		for error in errors {
			delete(error)
		}
		delete(errors, context.allocator)
	}
	joined := strings.join(errors, "; ", context.temp_allocator)
	testing.expect_value(t, joined, expected, loc = loc)
}

// What a hook tells of a tile through its `Load_Context` reaches the tile and the
// store.
@(test)
port__source__a_load_context_tells_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pool_ := pool()
	group := task_group_make(&pool_)
	pool_destroy(&pool_)
	defer task_group_destroy(&group)
	defer task_group_wait(&group)

	tile := hooked_tile(&group, .Raster_Dem)
	defer one_tile_destroy(&tile)
	load := &one_tile_tile(&tile).load
	in_hook(&tile, proc(cx: ^Load_Context) {
		load_context_set_times(cx, {expires = Timestamp(5)})
		load_context_tried_optional(cx)
		load_context_missing_down_to(cx, 3)
	})
	testing.expect_value(t, load.times, Tile_Times{expires = Timestamp(5)})
	testing.expect(t, load.tried_optional && load.status == Load_Status_Ready{})
	testing.expect_value(t, load.stand_in, Stand_In(Stand_In_Missing{lowest_zoom = 3}))
	in_hook(&tile, load_context_missing)
	testing.expect_value(t, load.stand_in, Stand_In(Stand_In_Missing{}))
	in_hook(&tile, load_context_reload)
	testing.expect(t, load.status == Load_Status_Loading{})
	in_hook(&tile, load_context_keep_data)
	testing.expect(t, load.status == Load_Status_Ready{})
	in_hook(&tile, load_context_reset)
	testing.expect(t, load.status == Load_Status_Loading{} && load.stand_in == Stand_In_Normal{})
	expect_told(t, &tile, "")
	in_hook(&tile, proc(cx: ^Load_Context) {load_context_fail(cx, mln_style.error_failed("gone"))})
	testing.expect(t, load.status == Load_Status_Failed{retrying = false})
	in_hook(&tile, proc(cx: ^Load_Context) {load_context_fail_retrying(cx, mln_style.error_failed("later"))})
	testing.expect(t, load.status == Load_Status_Failed{retrying = true})
	expect_told(t, &tile, "gone; later")

	in_hook(&tile, proc(cx: ^Load_Context) {
		load_context_report(cx, .Requested_From_Network)
		load_context_report(cx, .Load_From_Cache)
	})
	actions := one_tile_actions(&tile)
	defer delete(actions, context.allocator)
	testing.expectf(
		t,
		slice.equal(actions, []Tile_Operation{.Requested_From_Network, .Load_From_Cache}),
		"%v",
		actions,
	)
	in_hook(&tile, load_context_changed)
	events := tile_store_take_events(&tile.store)
	defer delete(events)
	testing.expect(t, len(events) == 1 && events[0] == Store_Event_Changed{})
}

// A tile takes what its kind delivers, nothing as empty, and fails for the other
// kind's, which it frees.
@(test)
port__source__a_delivery_of_another_kind_fails_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pool_ := pool()
	group := task_group_make(&pool_)
	pool_destroy(&pool_)
	defer task_group_destroy(&group)
	defer task_group_wait(&group)
	deliver_nothing :: proc(cx: ^Load_Context) {load_context_deliver(cx, nil)}
	deliver_image :: proc(cx: ^Load_Context) {load_context_deliver(
			cx,
			Tile_Payload(Tile_Payload_Image(bytes_data(3))),
		)}
	deliver_geometry :: proc(cx: ^Load_Context) {
		features := shared_geo_json_features_create(make([dynamic]Geo_Json_Feature))
		load_context_deliver(cx, Tile_Payload(Tile_Payload_Geometry{Tile_Tile_Data(features)}))
	}
	cases := [3]struct {
		kind:  mln_style.Source_Kind,
		other: proc(cx: ^Load_Context),
		error: string,
	} {
		{.Geometry, deliver_image, "tile payload (Image) does not match tile kind (Geometry)"},
		{.Raster, deliver_geometry, "tile payload (Geometry) does not match tile kind (Raster)"},
		{.Raster_Dem, deliver_geometry, "tile payload (Geometry) does not match tile kind (Dem)"},
	}
	for case_ in cases {
		tile := hooked_tile(&group, case_.kind)
		defer one_tile_destroy(&tile)
		in_hook(&tile, case_.other)
		expect_told(t, &tile, case_.error)
		testing.expect(t, tile_contents(one_tile_tile(&tile)) == nil)
		in_hook(&tile, deliver_nothing)
		expect_told(t, &tile, "")
		contents := tile_contents(one_tile_tile(&tile))
		if testing.expect(t, contents != nil) {
			_, empty := contents.(Contents_Empty)
			testing.expect(t, empty)
		}
	}
}

// What an origin changes of its source's tiles in its update.
@(test)
port__source__an_origins_update_changes_its_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pool_ := pool()
	group := task_group_make(&pool_)
	pool_destroy(&pool_)
	defer task_group_destroy(&group)
	defer task_group_wait(&group)
	tile := hooked_tile(&group, .Raster_Dem)
	defer one_tile_destroy(&tile)
	id :: data_tile_id_from_zxy
	one_tile_add(&tile, id(1, 0, 0))
	one_tile_add(&tile, id(1, 1, 0))
	source, ok := &tile.store.sources[tile.key]
	ctx := &tile.store.ctx
	testing.expect(t, ok)
	update := Origin_Update {
		parts = {tiles = source, ctx = ctx},
	}
	origin_update_set_encoding(&update, mln_style.Raster_Encoding_Terrarium{})
	testing.expect(t, source.info.dem_encoding == mln_style.Raster_Encoding_Terrarium{})
	testing.expect(t, source.info.sparse)
	origin_update_set_sparse(&update, false)
	testing.expect(t, !source.info.sparse)

	// The cover's tiles that the filter picks.
	source.cache_size = 4
	cached, _ := mln_style.sorted_map_get(&source.tiles, id(1, 1, 0))
	source_tiles_slot_set_place(cached, Place_Cached{since = 1})
	source.cached_count = 1
	picked := make([dynamic]Data_Tile_ID, context.temp_allocator)
	pick :: proc(update: ^Origin_Update, picked: ^[dynamic]Data_Tile_ID, zoom: u8) {
		Env :: struct {
			zoom:   u8,
			picked: ^[dynamic]Data_Tile_ID,
		}
		clear(picked)
		env := Env{zoom, picked}
		origin_update_update_tiles(
			update,
			proc(id: Data_Tile_ID, env: ^Env) -> bool {return id.canonical.z == env.zoom},
			proc(tile: ^struct{}, cx: ^Load_Context, env: ^Env) {append(env.picked, load_context_id(cx))},
			&env,
		)
	}
	pick(&update, &picked, 0)
	testing.expectf(t, slice.equal(picked[:], []Data_Tile_ID{id(0, 0, 0)}), "%v", picked)
	pick(&update, &picked, 1)
	testing.expectf(t, slice.equal(picked[:], []Data_Tile_ID{id(1, 0, 0)}), "%v", picked)

	origin_update_clear_cache(&update)
	testing.expect(t, source_tiles_tile(source, id(1, 1, 0)) == nil)
	testing.expect_value(t, mln_style.sorted_map_len(&source.tiles), 2)
	origin_update_clear_tiles(&update)
	testing.expect_value(t, mln_style.sorted_map_len(&source.tiles), 0)
	testing.expect(t, origin_update_pool(&update) == &ctx.pool.pool)
}
