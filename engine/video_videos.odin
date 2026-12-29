package mln_engine

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The players that a map opened for its style's video sources: one for each
// source that a `Video` describes, destroyed with the source or its
// description.

// The players that the map opened, by source ID. Free it with
// `videos_destroy`.
@(private)
Videos :: struct {
	players:   ^Video_Players, // Strong; nil for none.
	open:      map[string]Open_Video, // Owned, as is each key.
	// That of `open`, its keys, and the players that `videos_sync` opens.
	allocator: runtime.Allocator,
}

@(private)
videos_destroy :: proc(self: ^Videos) {
	video_players_release(self.players)
	for id, &open in self.open {
		open_video_destroy(&open)
		delete(id, self.allocator)
	}
	delete(self.open)
	self^ = {}
}

@(private)
Open_Video :: struct {
	frames: ^Frame_Slot, // Strong.
	// nil when it failed to open.
	player: ^Video_Player, // Owned.
}

// Clears the slot's waker, then releases the slot and destroys the player.
@(private)
open_video_destroy :: proc(self: ^Open_Video) {
	if self.frames != nil {
		frame_slot_set_waker(self.frames, nil)
	}
	support.arc_release(self.frames)
	video_player_destroy(self.player)
	self^ = {}
}

// Takes ownership of `players`, a strong reference or nil. Returns memory from
// `allocator`; free it with `videos_destroy`.
@(private, require_results)
videos_make :: proc(players: ^Video_Players, allocator := context.allocator) -> Videos {
	return {players = players, open = make(map[string]Open_Video, allocator), allocator = allocator}
}

// Opens a player for each source of `style` that a `Video` describes and that
// has none, and destroys those of sources gone or described anew. A player's
// frames and failures push an invalidation to `events`, which brings the map
// back to its update.
//
// Borrows `file_source` and `context_`, which may be nil, and `events`: each
// player gets references of its own.
@(private)
videos_sync :: proc(
	self: ^Videos,
	style: ^mln_style.Style,
	file_source: ^File_Source,
	context_: ^Context,
	events: ^Renderer_Events,
) {
	// Borrowed: valid while `style` lives.
	Described :: struct {
		id:    string,
		video: ^Video,
	}
	videos := make([dynamic]Described, context.temp_allocator)
	it := mln_style.source_list_iter(style.sources)
	for source in mln_style.source_list_iter_next(&it) {
		description := mln_style.erased_source_description(source.data)
		if video, ok := support.arc_erased_get(description, Video); ok {
			append(&videos, Described{mln_style.source_id(source), video})
		}
	}
	closed := make([dynamic]string, context.temp_allocator)
	for id, &open in self.open {
		described := false
		for video in videos {
			if video.id == id && video.video.frames == open.frames {
				described = true
				break
			}
		}
		if !described {
			append(&closed, id)
		}
	}
	for id in closed {
		id_, open := delete_key(&self.open, id)
		open_video_destroy(&open)
		delete(id_, self.allocator)
	}
	for described in videos {
		if described.id in self.open {
			continue
		}
		video := described.video
		frames := support.arc_clone(video.frames)
		// The player's threads can hold the waker, and the request, for a
		// moment after the map let go of them.
		allocator := support.process_allocator()
		frame_slot_set_waker(frames, support.arc_closure_create(event_queue_clone(events), proc(env: rawptr) {
					event_queue_push((^Renderer_Events)(env), Renderer_Event_Invalidate{})
				}, event_queue_destroy, allocator))
		sink := Frame_Sink {
			slot = support.arc_clone(frames),
		}
		defer frame_sink_destroy(&sink)
		listed := support.shared_slice_items(video.urls)
		urls := make([dynamic]string, 0, len(listed), allocator)
		for url in listed {
			append(&urls, strings.clone(url, allocator))
		}
		request := Open_Request {
			urls          = urls,
			file_source   = file_source_retain(file_source),
			url_transform = context_resource_transform(context_) if context_ != nil else nil,
			frames        = frame_sink_clone(&sink),
		}
		players := self.players if self.players != nil else video.players
		player, err := video_players_open(players, request, self.allocator)
		if error, failed := err.?; failed {
			frame_sink_fail(&sink, error)
		}
		self.open[strings.clone(described.id, self.allocator)] = Open_Video {
			frames = frames,
			player = player,
		}
	}
}

// Releases the GPU-backed video frames across all open video sources so decoder
// leases and host textures release promptly on teardown or context loss.
@(private)
videos_clear_gpu_frames :: proc(self: ^Videos) {
	for _, open in self.open {
		frame_slot_clear_gpu_frames(open.frames)
	}
}

// The player of the video source `id`. Borrowed: valid until the next
// `videos_sync` or `videos_destroy`.
@(private)
videos_player :: proc(self: ^Videos, id: string) -> (player: ^Video_Player, err: mln_style.Error) {
	open, ok := self.open[id]
	if !ok {
		return nil, mln_style.error_invalid_argumentf("source \"%s\" is not a video source", id)
	}
	if reason, failed := frame_slot_failure(open.frames, context.temp_allocator).?; failed {
		return nil, playback_error(id, reason)
	}
	if open.player == nil {
		return nil, playback_error(id, "the video failed to open")
	}
	return open.player, nil
}

// The error of the video source `id` whose video doesn't play, as its
// player said: `failure`.
@(private = "file", require_results)
playback_error :: proc(id, failure: string) -> mln_style.Error {
	return mln_style.error_failedf("Video source \"%s\" doesn't play: %s", id, failure)
}
