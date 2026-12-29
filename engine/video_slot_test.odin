#+test
#+private file
package mln_engine

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

Dummy_Gpu_Image :: struct {}

dummy_gpu_image :: proc() -> ^mln_gfx.Gpu_Image {
	return mln_gfx.gpu_image_create(Dummy_Gpu_Image{})
}

frame :: proc() -> Video_Frame {
	return {size = {1, 1}, pixels = video_pixels_rgba({1, 1}, make([dynamic]u8, 4)), time = nil}
}

// Takes ownership of `image`.
gpu_frame :: proc(image: ^mln_gfx.Gpu_Image) -> Video_Frame {
	return {size = {1, 1}, pixels = image, time = nil}
}

// Takes ownership of `newest`.
is_some :: proc(newest: Maybe(Newest)) -> bool {
	newest_, ok := newest.?
	newest_destroy(&newest_)
	return ok
}

@(test)
video__slot__tests__readers_see_each_new_frame_once_and_frames_wake_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	wakes := 0
	slot := frame_slot_create()
	defer support.arc_release(slot)
	frame_slot_set_waker(slot, support.arc_closure_create(&wakes, proc(env: rawptr) {
			sync.atomic_add_explicit((^^int)(env)^, 1, .Relaxed)
		}))
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	testing.expect(t, !is_some(testkit.maybe(frame_slot_newest(slot))))
	testing.expect(t, !frame_slot_is_settled(slot))

	frame_sink_push(&sink, frame())
	frame_sink_push(&sink, frame())
	newest, ok := frame_slot_newest(slot)
	defer newest_destroy(&newest)
	testing.expect(t, ok)
	testing.expect_value(t, newest.generation, 2)
	testing.expect(t, !is_some(testkit.maybe(frame_slot_newer_than(slot, newest.generation))))
	testing.expect(t, frame_slot_is_settled(slot))
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Relaxed), 2)
}

@(test)
video__slot__tests__a_refused_gpu_frame_leaves_the_slot_unsettled :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	gpu := gpu_frame(dummy_gpu_image())
	frame_sink_push(&sink, gpu)
	testing.expect(t, frame_slot_is_settled(slot))
	frame_slot_refuse_gpu_frames(slot)
	testing.expect(t, !frame_slot_is_settled(slot))
	frame_sink_push(&sink, frame())
	testing.expect(t, frame_slot_is_settled(slot))
	// A late in-flight GPU frame after refusal must not overwrite the CPU frame.
	frame_sink_push(&sink, gpu_frame(dummy_gpu_image()))
	testing.expect(t, frame_slot_is_settled(slot))
	newest, ok := frame_slot_newest(slot)
	defer newest_destroy(&newest)
	if !testing.expect(t, ok) do return
	testing.expect(t, !video_pixels_on_gpu(&newest.frame.pixels))
}

@(test)
video__slot__tests__clear_gpu_frames_drops_gpu_frame_and_keeps_cpu_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	gpu_image := dummy_gpu_image()
	weak := support.arc_downgrade(gpu_image)
	defer support.weak_release(&weak)
	region := mln_gfx.Texture_Region {
		x    = 0,
		y    = 0,
		size = {1, 1},
	}
	frame_sink_push(
		&sink,
		{
			size = {1, 1},
			pixels = Video_Pixels_Image{Image_Frame_Texture{source = gpu_image, region = region}},
			time = nil,
		},
	)
	testing.expect(t, mln_gfx.weak_gpu_image_is_live(&weak))

	frame_slot_clear_gpu_frames(slot)
	testing.expect(t, !mln_gfx.weak_gpu_image_is_live(&weak))
	testing.expect(t, !is_some(testkit.maybe(frame_slot_newest(slot))))

	portable := dummy_gpu_image()
	portable_weak := support.arc_downgrade(portable)
	defer support.weak_release(&portable_weak)
	frame_sink_push(&sink, gpu_frame(portable))
	frame_slot_clear_gpu_frames(slot)
	testing.expect(t, mln_gfx.weak_gpu_image_is_live(&portable_weak))
	testing.expect(t, is_some(testkit.maybe(frame_slot_newest(slot))))

	frame_sink_push(&sink, frame())
	frame_slot_clear_gpu_frames(slot)
	testing.expect(t, is_some(testkit.maybe(frame_slot_newest(slot))))
}

@(test)
video__slot__tests__the_first_failure_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	frame_sink_fail(&sink, "no codec")
	frame_sink_fail(&sink, "later")
	failure := frame_slot_failure(slot, context.temp_allocator)
	testing.expect_value(t, failure, Maybe(string)("no codec"))
	testing.expect(t, frame_slot_is_settled(slot))
}

// How often a refusal callback ran and was destroyed.
Refusals :: struct {
	runs:  int,
	drops: int,
}

// A refusal callback that counts in `refusals`, which outlives it, and
// destroys the sink it is given.
counting_refusal :: proc(refusals: ^Refusals) -> support.Task(Frame_Sink) {
	return support.task_make(refusals, proc(refusals: ^^Refusals, sink: Frame_Sink) {
		sink := sink
		defer frame_sink_destroy(&sink)
		refusals^.runs += 1
	}, proc(refusals: ^^Refusals) {
		refusals^.drops += 1
	})
}

// A refusal callback runs once, when a renderer first refuses the GPU frames,
// or at once if one did.
@(test)
port__video__slot__a_refusal_runs_the_players_callback_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	testing.expect_value(t, testkit.maybe(frame_slot_try_refuse_gpu_frames(slot)), nil)
	testing.expect(t, !frame_sink_gpu_frames_refused(&sink))
	refusals: Refusals
	frame_sink_on_gpu_frames_refused(&sink, counting_refusal(&refusals))
	testing.expect_value(t, refusals, Refusals{})
	testing.expect_value(t, testkit.maybe(frame_slot_try_refuse_gpu_frames(slot)), Maybe(bool)(true))
	testing.expect_value(t, refusals, Refusals{runs = 1, drops = 1})
	testing.expect(t, frame_sink_gpu_frames_refused(&sink))
	testing.expect_value(t, testkit.maybe(frame_slot_try_refuse_gpu_frames(slot)), Maybe(bool)(false))
	testing.expect_value(t, refusals, Refusals{runs = 1, drops = 1})
	frame_sink_on_gpu_frames_refused(&sink, counting_refusal(&refusals))
	testing.expect_value(t, refusals, Refusals{runs = 2, drops = 2})
}

// Clearing the waker, or the slot's last release, discards a callback that
// never ran; the slot's release also releases its waker.
@(test)
port__video__slot__teardown_discards_the_callbacks_and_the_waker :: proc(t: ^testing.T) {
	testkit.begin(t)
	refusals: Refusals
	wakers := 0
	waker :: proc(drops: ^int) -> ^Event_Queue_Waker {
		return support.arc_closure_create(drops, proc(env: rawptr) {}, proc(env: ^^int) {
			env^^ += 1
		})
	}
	slot := frame_slot_create()
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	frame_slot_set_waker(slot, waker(&wakers))
	frame_sink_on_gpu_frames_refused(&sink, counting_refusal(&refusals))
	frame_slot_set_waker(slot, nil)
	testing.expect_value(t, refusals, Refusals{runs = 0, drops = 1})
	testing.expect_value(t, wakers, 1)

	frame_slot_set_waker(slot, waker(&wakers))
	frame_sink_on_gpu_frames_refused(&sink, counting_refusal(&refusals))
	support.arc_release(slot)
	testing.expect_value(t, refusals, Refusals{runs = 0, drops = 1})
	frame_sink_destroy(&sink)
	testing.expect_value(t, refusals, Refusals{runs = 0, drops = 2})
	testing.expect_value(t, wakers, 2)
}

// A player that counts the times it is destroyed.
Counted_Player :: struct {
	video_player: Video_Player,
	drops:        ^int, // Borrowed: valid until the test ends.
}

@(rodata)
counted_player_vtable := Video_Player_VTable {
	play = proc(self: ^Video_Player) {},
	pause = proc(self: ^Video_Player) {},
	destroy = proc(self: ^Video_Player) {
		player := container_of(self, Counted_Player, "video_player")
		player.drops^ += 1
		free(player)
	},
}

// Destroying an open video clears its slot's waker, though the slot lives on,
// and destroys the player.
@(test)
port__video__videos__dropping_an_open_video_clears_its_waker :: proc(t: ^testing.T) {
	testkit.begin(t)
	wakes, drops := 0, 0
	slot := frame_slot_create()
	defer support.arc_release(slot)
	frame_slot_set_waker(slot, support.arc_closure_create(&wakes, proc(env: rawptr) {
			(^^int)(env)^^ += 1
		}))
	player := new_clone(Counted_Player{{&counted_player_vtable}, &drops})
	open := Open_Video{support.arc_clone(slot), &player.video_player}
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	defer frame_sink_destroy(&sink)
	frame_sink_push(&sink, frame())
	testing.expect_value(t, wakes, 1)
	open_video_destroy(&open)
	open_video_destroy(&open)
	testing.expect_value(t, drops, 1)
	testing.expect_value(t, support.arc_strong_count(slot), 2)
	frame_sink_push(&sink, frame())
	testing.expect_value(t, wakes, 1)
}

// `No_Players` fails with a message, and destroys the request it is given.
@(test)
port__video__player__no_players_open_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	players := no_players_create()
	defer video_players_release(players)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	player, err := video_players_open(players, Open_Request{frames = Frame_Sink{slot = support.arc_clone(slot)}})
	testing.expect(t, player == nil)
	testing.expect_value(t, err, Maybe(string)("this platform has no video player"))
	testing.expect_value(t, support.arc_strong_count(slot), 1)
}

// Players that count what they open, and open nothing while `refuses`.
Counting_Players :: struct {
	using arc:     support.Arc,
	video_players: Video_Players,
	opened:        [dynamic]Opened, // Owned.
	drops:         int,
	refuses:       bool,
}

// A request that `Counting_Players` was given, which it keeps.
Opened :: struct {
	request: Open_Request, // Owned.
}

@(rodata)
counting_players_vtable := Video_Players_VTable {
	open = proc(
		self: ^Video_Players,
		request: Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^Video_Player,
		err: Maybe(string),
	) {
		players := container_of(self, Counting_Players, "video_players")
		append(&players.opened, Opened{request})
		if players.refuses {
			return nil, "no codec"
		}
		return &new_clone(Counted_Player{{&counted_player_vtable}, &players.drops}, allocator).video_player, nil
	},
}

counting_players_create :: proc() -> ^Counting_Players {
	self := support.arc_create(Counting_Players{opened = make([dynamic]Opened)}, proc(players: ^Counting_Players) {
		for &opened in players.opened {
			open_request_destroy(&opened.request)
		}
		delete(players.opened)
	})
	self.video_players = {
		owner  = &self.arc,
		vtable = &counting_players_vtable,
	}
	return self
}

// An empty style over a registry of no types, which no source here needs.
empty_style :: proc() -> mln_style.Style {
	functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
	registry_ := mln_style.style_registry_make(functions, nil, nil, nil, nil)
	return mln_style.style_make(support.arc_create(registry_, mln_style.style_registry_destroy))
}

// An image source `id` that a video at `url` describes.
video_source :: proc(id: string, url: string, players: ^Video_Players) -> mln_style.Source {
	urls := make([dynamic]string)
	append(&urls, strings.clone(url))
	video := video_make(
		support.shared_slice_from_dynamic(urls, proc(url: ^string) {delete(url^)}),
		video_players_retain(players),
	)
	description := support.arc_erased_create(support.erased_make(video, video_destroy))
	return mln_style.source_make(
		id,
		mln_style.Source_Data(mln_style.Image_Source_Type) {
			options = mln_style.Image_Source_Options{},
			description = description,
		},
	)
}

// The map's players follow the style: each described source opens once, its
// frames wake the map, a new description opens anew, and a source that goes
// destroys its player.
@(test)
port__video__videos__sync_follows_the_described_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := empty_style()
	defer mln_style.style_destroy(&style)
	sources := style.sources
	own := counting_players_create()
	defer support.arc_release(own)
	append(&sources.sources, video_source("a", "a.mp4", &own.video_players))
	append(&sources.sources, video_source("b", "b.mp4", &own.video_players))
	events := event_queue_make(Renderer_Event, renderer_event_destroy)
	defer event_queue_destroy(&events)
	// Whether an invalidation came since the last call.
	invalidated :: proc(events: ^Renderer_Events) -> bool {
		taken := event_queue_take(events)
		defer delete(taken)
		return len(taken) != 0
	}
	videos := videos_make(nil)
	defer videos_destroy(&videos)

	videos_sync(&videos, &style, nil, nil, &events)
	videos_sync(&videos, &style, nil, nil, &events)
	if !testing.expect_value(t, len(own.opened), 2) do return
	testing.expect_value(t, own.opened[0].request.urls[0], "a.mp4")
	testing.expect_value(t, own.opened[1].request.urls[0], "b.mp4")
	player, err := videos_player(&videos, "a")
	testing.expect(t, player != nil && err == nil)
	_, err = videos_player(&videos, "c")
	testing.expect(t, err != nil)
	testing.expect_value(t, err.message, `source "c" is not a video source`)
	testing.expect(t, !invalidated(&events))
	frame_sink_push(&own.opened[0].request.frames, frame())
	testing.expect(t, invalidated(&events))
	frame_sink_fail(&own.opened[0].request.frames, "broken")
	testing.expect(t, invalidated(&events))
	_, err = videos_player(&videos, "a")
	testing.expect(t, err != nil)
	testing.expect_value(t, err.message, `Video source "a" doesn't play: broken`)

	mln_style.source_destroy(&sources.sources[0])
	sources.sources[0] = video_source("a", "c.mp4", &own.video_players)
	videos_sync(&videos, &style, nil, nil, &events)
	testing.expect_value(t, own.drops, 1)
	if !testing.expect_value(t, len(own.opened), 3) do return
	testing.expect_value(t, own.opened[2].request.urls[0], "c.mp4")
	frame_sink_push(&own.opened[0].request.frames, frame())
	testing.expect(t, !invalidated(&events))

	mln_style.source_destroy(&sources.sources[1])
	ordered_remove(&sources.sources, 1)
	videos_sync(&videos, &style, nil, nil, &events)
	testing.expect_value(t, own.drops, 2)
	videos_destroy(&videos)
	testing.expect_value(t, own.drops, 3)
}

// A map's own players override the source's, and one that fails to open says
// why.
@(test)
port__video__videos__a_player_that_fails_to_open_reports_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := empty_style()
	defer mln_style.style_destroy(&style)
	described := counting_players_create()
	defer support.arc_release(described)
	source := video_source("a", "a.mp4", &described.video_players)
	append(&style.sources.sources, source)
	events := event_queue_make(Renderer_Event, renderer_event_destroy)
	defer event_queue_destroy(&events)
	overriding := counting_players_create()
	overriding.refuses = true
	videos := videos_make(&overriding.video_players)
	defer videos_destroy(&videos)
	videos_sync(&videos, &style, nil, nil, &events)
	testing.expect_value(t, len(overriding.opened), 1)
	testing.expect_value(t, len(described.opened), 0)
	_, err := videos_player(&videos, "a")
	testing.expect(t, err != nil)
	testing.expect_value(t, err.message, `Video source "a" doesn't play: no codec`)
}

@(test)
port__video__slot__debug_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := frame_slot_create()
	defer support.arc_release(slot)
	b := strings.builder_make(context.temp_allocator)
	frame_slot_debug_format(&b, slot)
	testing.expect_value(t, strings.to_string(b), "FrameSlot { generation: 0, failure: None, .. }")
	sink := Frame_Sink {
		slot = support.arc_clone(slot),
	}
	frame_sink_push(&sink, frame())
	frame_sink_fail(&sink, "no codec")
	strings.builder_reset(&b)
	frame_slot_debug_format(&b, slot)
	testing.expect_value(t, strings.to_string(b), `FrameSlot { generation: 1, failure: Some("no codec"), .. }`)
	request := Open_Request {
		urls   = make([dynamic]string),
		frames = sink,
	}
	defer open_request_destroy(&request)
	append(&request.urls, strings.clone("a"), strings.clone("b"))
	strings.builder_reset(&b)
	open_request_debug_format(&b, &request)
	testing.expect_value(t, strings.to_string(b), `OpenRequest { urls: ["a", "b"], .. }`)
	_, _, err := frame_slot_current(slot)
	testing.expect_value(t, err, Maybe(string)("no codec"))
}

// A refusal asks the map for an update, once: the frame in memory that the
// player sends is still to come.
@(test)
port__video__slot__a_refusal_wakes_the_map_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	wakes := 0
	slot := frame_slot_create()
	defer support.arc_release(slot)
	frame_slot_set_waker(slot, support.arc_closure_create(&wakes, proc(env: rawptr) {
			(^^int)(env)^^ += 1
		}))
	frame_slot_refuse_gpu_frames(slot)
	testing.expect_value(t, wakes, 1)
	frame_slot_refuse_gpu_frames(slot)
	testing.expect_value(t, wakes, 1)
}

// A player is given the map's file source and its resource transform; a target
// that goes takes the textures of every slot with it. (Here, as
// video_videos.odin has no test file.)
@(test)
port__video__videos__a_player_reads_as_the_map_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The pool of the context frees on its own threads.
	context.allocator = support.process_allocator()
	style := empty_style()
	defer mln_style.style_destroy(&style)
	own := counting_players_create()
	defer support.arc_release(own)
	append(&style.sources.sources, video_source("a", "a.mp4", &own.video_players))
	events := event_queue_make(Renderer_Event, renderer_event_destroy)
	defer event_queue_destroy(&events)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	status := support.arc_create(network_status_make(), network_status_destroy)
	defer support.arc_release(status)
	registry_ := registry()
	options := Context_Options {
		network_status = status,
	}
	context_, err := context_with_registry(&options, registry_)
	defer context_destroy(&context_)
	if !testing.expect(t, err == nil, "a context") do return
	context_set_resource_transform(&context_, {
		call = proc(_: rawptr, _: Kind, _: string, finished: Finished_Callback) {
			finished := finished
			support.task_discard(&finished)
		},
	})
	transform := context_resource_transform(&context_)
	defer support.arc_release(transform)

	videos := videos_make(nil)
	defer videos_destroy(&videos)
	videos_sync(&videos, &style, &file_source.file_source, &context_, &events)
	if !testing.expect_value(t, len(own.opened), 1) do return
	request := &own.opened[0].request
	testing.expect(t, request.file_source == &file_source.file_source)
	testing.expect(t, transform != nil && request.url_transform == transform)

	region := mln_gfx.Texture_Region {
		x    = 0,
		y    = 0,
		size = {1, 1},
	}
	frame_sink_push(
		&request.frames,
		{
			size = {1, 1},
			pixels = Video_Pixels_Image{Image_Frame_Texture{source = dummy_gpu_image(), region = region}},
			time = nil,
		},
	)
	testing.expect(t, is_some(testkit.maybe(frame_slot_newest(request.frames.slot))))
	videos_clear_gpu_frames(&videos)
	testing.expect(t, !is_some(testkit.maybe(frame_slot_newest(request.frames.slot))))
}
