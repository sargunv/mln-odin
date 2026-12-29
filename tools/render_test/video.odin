package mln_tools_render_test

// The runner's video player, which shows a video source's first URL as a
// still image: the suite's video tests compare a frame of the video, which
// the suite has beside it as a PNG of the same name.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Opens each video as its still, which never changes. Made by `players`; a
// strong reference to `&videos.video_players` is one to this.
@(private = "file")
Still_Videos :: struct {
	using arc:     support.Arc,
	video_players: mln_engine.Video_Players,
}

// A still video, whose request goes with it. A box from `allocator`, which its
// `Video_Player`'s `destroy` slot frees.
@(private = "file")
Still :: struct {
	video_player: mln_engine.Video_Player,
	_request:     mln_engine.Request, // Owned.
	allocator:    runtime.Allocator,
}

@(private = "file", rodata)
still_vtable := mln_engine.Video_Player_VTable {
	play    = still_play,
	pause   = still_pause,
	seek    = still_seek,
	destroy = still_destroy,
}

// Cancels the request and frees the box.
@(private = "file")
still_destroy :: proc(video_player: ^mln_engine.Video_Player) {
	self := container_of(video_player, Still, "video_player")
	mln_engine.request_destroy(&self._request)
	free(self, self.allocator)
}

@(private = "file")
still_play :: proc(video_player: ^mln_engine.Video_Player) {}

@(private = "file")
still_pause :: proc(video_player: ^mln_engine.Video_Player) {}

@(private = "file")
still_seek :: proc(video_player: ^mln_engine.Video_Player, position: time.Duration) {}

// The URL of the still of the video at `url`: the URL with its extension
// replaced by `png`. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
still_url :: proc(url: string, allocator := context.allocator) -> string {
	stem := url
	if before, extension, found := support.rsplit_once(url, "."); found && !strings.contains(extension, "/") {
		stem = before
	}
	return fmt.aprintf("%s.png", stem, allocator = allocator)
}

@(private = "file", rodata)
still_videos_vtable := mln_engine.Video_Players_VTable {
	open = still_videos_open,
}

// What the callback of a still's request captures.
@(private = "file")
Still_Videos_Open_Env :: struct {
	frames:    mln_engine.Frame_Sink, // Owned; the zero value once a response came.
	allocator: runtime.Allocator, // Of the frame's pixels.
}

// The callback of a still's request: sends the frame that the first response
// has, or why there is none. Takes ownership of `response`.
@(private = "file")
still_videos_answer :: proc(env: rawptr, response: mln_engine.Response) {
	env := (^Still_Videos_Open_Env)(env)
	response := response
	defer mln_engine.response_destroy(&response)
	frames := env.frames
	env.frames = {}
	if frames.slot == nil {
		return
	}
	defer mln_engine.frame_sink_destroy(&frames)
	image: mln_style.Premultiplied_Image
	message: Maybe(string)
	if error := mln_engine.response_error_ref(&response); error != nil {
		message = error.message
	} else if data := mln_engine.response_data(&response); data != nil {
		err: mln_style.Error
		image, err = mln_engine.decode_image(data.bytes[:], env.allocator)
		if err != nil {
			message = err.message
		}
	} else {
		message = "an empty response"
	}
	if reason, failed := message.?; failed {
		mln_engine.frame_sink_fail(&frames, reason)
		return
	}
	size := mln_gfx.Size{image.size.width, image.size.height}
	mln_engine.frame_sink_push(
		&frames,
		mln_engine.Video_Frame{size = size, pixels = mln_engine.Video_Pixels_Image{image}, time = 0.0},
	)
}

@(private = "file")
still_videos_open_env_destroy :: proc(self: ^Still_Videos_Open_Env) {
	mln_engine.frame_sink_destroy(&self.frames)
}

// `Video_Players_VTable.open` of a `Still_Videos`: requests the still of the
// video's first URL, the one frame that it sends. Takes ownership of `request`.
// The player is from `allocator`; the error text lives in temp memory.
@(private = "file")
still_videos_open :: proc(
	video_players: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	request := request
	defer mln_engine.open_request_destroy(&request)
	if request.file_source == nil {
		return nil, "the map has no file source"
	}
	if len(request.urls) == 0 {
		return nil, "the video has no URLs"
	}
	env := Still_Videos_Open_Env {
		frames    = request.frames,
		allocator = allocator,
	}
	request.frames = {}
	resource := mln_engine.resource_image(still_url(request.urls[0], context.temp_allocator), allocator)
	defer mln_engine.resource_destroy(&resource)
	pending := mln_engine.file_source_ext_request(
		request.file_source,
		&resource,
		support.closure_create(env, still_videos_answer, still_videos_open_env_destroy, allocator),
		allocator,
	)
	still := new_clone(
		Still{video_player = {vtable = &still_vtable}, _request = pending, allocator = allocator},
		allocator,
	)
	return &still.video_player, nil
}

// The players of the runner's maps: a strong reference to memory from
// `allocator`; release it with `mln_engine.video_players_release`.
@(private, require_results)
players :: proc(allocator := context.allocator) -> ^mln_engine.Video_Players {
	self := support.arc_create(Still_Videos{}, allocator)
	self.video_players = {
		owner  = &self.arc,
		vtable = &still_videos_vtable,
	}
	return &self.video_players
}
