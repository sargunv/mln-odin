package mln_engine

import "base:runtime"
import "core:strings"
import "core:time"
import "mln:support"

// The players of video sources, which the map opens and steers.

// What a map asks of a player when a style adds a video source.
//
// A player keeps what it needs of one and frees the rest: whoever moves a
// field out zeroes it before `open_request_destroy`. Crosses threads.
Open_Request :: struct {
	// The video's URLs, in the order the style lists them: the player plays
	// the first one it can, as the style spec says. The strings are from the
	// list's allocator.
	urls:          [dynamic]string, // Owned, as is each URL.
	// Where the player reads the video's bytes (through a `Byte_Source`), so
	// that the map's resource options, transforms and cache apply to them.
	// nil for a map without one.
	file_source:   ^File_Source, // Strong; nil for none.
	// The resource transform, for a player that loads the URLs itself
	// instead of through `file_source`, such as the browser's `<video>`,
	// which rewrites each one as a `Kind.Source` resource first. nil without
	// one.
	url_transform: Resource_Transform, // Strong; nil for none.
	// Where the player sends the frames, and any failure.
	frames:        Frame_Sink, // Owned.
}

open_request_destroy :: proc(self: ^Open_Request) {
	for url in self.urls {
		delete(url, self.urls.allocator)
	}
	delete(self.urls)
	file_source_release(self.file_source)
	support.arc_release(self.url_transform)
	frame_sink_destroy(&self.frames)
	self^ = {}
}

// Writes `OpenRequest { urls: [".."], .. }`.
open_request_debug_format :: proc(b: ^strings.Builder, self: ^Open_Request) {
	strings.write_string(b, "OpenRequest { urls: [")
	for url, i in self.urls {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, url)
	}
	strings.write_string(b, "], .. }")
}

// Opens players: the platform's, or an app's or a test's own.
//
// Embedded in its implementation; share it with `video_players_retain` and
// `video_players_release`. Crosses threads.
Video_Players :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Video_Players_VTable,
}

// The methods of `Video_Players`.
Video_Players_VTable :: struct {
	// Takes ownership of `request`. The player is from `allocator`; `err`
	// lives in temp memory.
	open: proc(
		self: ^Video_Players,
		request: Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^Video_Player,
		err: Maybe(string),
	),
}

// Adds a strong reference. Nil is allowed.
video_players_retain :: proc(self: ^Video_Players) -> ^Video_Players {
	return support.arc_clone(self)
}

// Releases a strong reference. Nil is allowed.
video_players_release :: proc(self: ^Video_Players) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// A player of `request`'s video that starts playing at once, from the
// start, muted, and loops. It sends frames to `request.frames` from any
// thread until it is destroyed. When none of the URLs plays, it reports that
// through `request.frames`, or fails here.
//
// Fails with why the player couldn't start, such as a platform without one, in
// temp memory.
//
// Takes ownership of `request` on every path. The player is from `allocator`;
// free it with `video_player_destroy`.
video_players_open :: proc(
	self: ^Video_Players,
	request: Open_Request,
	allocator := context.allocator,
) -> (
	player: ^Video_Player,
	err: Maybe(string),
) {
	return self.vtable.open(self, request, allocator)
}

// A playing video. Destroying it stops the video and lets go of it.
//
// Embedded in its implementation, which its `destroy` slot frees. Used on one
// thread.
Video_Player :: struct {
	vtable: ^Video_Player_VTable,
}

// The methods of `Video_Player`.
Video_Player_VTable :: struct {
	play:    proc(self: ^Video_Player),
	pause:   proc(self: ^Video_Player),
	seek:    proc(self: ^Video_Player, position: time.Duration),
	// Stops the video, and frees the implementation.
	destroy: proc(self: ^Video_Player),
}

video_player_play :: proc(self: ^Video_Player) {
	self.vtable.play(self)
}

video_player_pause :: proc(self: ^Video_Player) {
	self.vtable.pause(self)
}

// Moves to `position` from the video's start, and sends the frame
// there, even while paused.
video_player_seek :: proc(self: ^Video_Player, position: time.Duration) {
	self.vtable.seek(self, position)
}

// Nil is allowed.
video_player_destroy :: proc(self: ^Video_Player) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// The players of a platform without any: each video fails to open. Make one
// with `no_players_create`.
No_Players :: struct {
	using arc:     support.Arc,
	video_players: Video_Players,
}

@(private = "file", rodata)
no_players_vtable := Video_Players_VTable {
	open = no_players_open,
}

// Returns a strong reference to memory from `allocator`; release it with
// `video_players_release`.
@(require_results)
no_players_create :: proc(allocator := context.allocator) -> ^Video_Players {
	self := support.arc_create(No_Players{}, allocator)
	self.video_players = {
		owner  = &self.arc,
		vtable = &no_players_vtable,
	}
	return &self.video_players
}

@(private = "file")
no_players_open :: proc(
	self: ^Video_Players,
	request: Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^Video_Player,
	err: Maybe(string),
) {
	request := request
	open_request_destroy(&request)
	return nil, "this platform has no video player"
}
