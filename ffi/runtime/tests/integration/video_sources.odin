#+test
package mln_ffi_runtime_tests_integration

// Video sources: frames that a player hands the map, of each layout a player
// sends from memory, drawn in place over the whole view.
//
// Each frame's four quarters are four colors, which must keep their colors
// and their places on whichever backend the session renders.
//
// What video_sources_pixel_buffers_darwin.odin and video_sources_linux.odin use of
// this file is private to the package, the rest to the file.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
@(require) import "mln:support/testkit" // feature: video
import serde_json "mln:third_party/serde_json"

// Free it with `still_map_destroy`.
@(private)
Still_Map :: struct {
	map_:     mln_runtime.Map `debug:"map"`, // Owned.
	_runtime: Test_Runtime `debug:"runtime"`, // Owned: keeps the test runtime alive.
}

// Takes ownership of `players`, a strong reference, nil for none.
@(private)
still_map_make :: proc(players: ^mln_engine.Video_Players, loc := #caller_location) -> Still_Map {
	return still_map_on_target(players, offscreen({512, 512}), loc)
}

// Takes ownership of `players`, as `still_map_make` does, and of `target`.
@(private = "file")
still_map_on_target :: proc(
	players: ^mln_engine.Video_Players,
	target: mln_engine.Map_Target,
	loc := #caller_location,
) -> Still_Map {
	runtime_ := support_runtime_(loc)
	options := map_options()
	options.map_.video_players = players
	options.map_.size = {512, 512}
	options.map_.map_mode = .Static
	map_ := map_with(&runtime_, options, loc)
	wait(command(&map_, mln_runtime.map_attach_target, target, mln_runtime.Attach_Options{}), loc)
	return {map_, runtime_}
}

@(private)
still_map_load_json :: proc(self: ^Still_Map, style: string, loc := #caller_location) {
	wait(command(&self.map_, mln_runtime.map_set_style_json, style), loc)
}

// Free the image with `mln_style.bitmap_image_destroy`.
@(private)
still_map_try_render :: proc(
	self: ^Still_Map,
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	_, err = send(command(&self.map_, mln_runtime.map_request_still_image), loc)
	if err != nil {
		return
	}
	return send(command(&self.map_, mln_runtime.map_read_texture), loc)
}

// Free the image with `mln_style.bitmap_image_destroy`.
@(private)
still_map_render :: proc(self: ^Still_Map, loc := #caller_location) -> mln_style.Premultiplied_Image {
	image, err := still_map_try_render(self, loc)
	expect_ok(err, loc)
	return image
}

// Disposes the map, then frees the fields.
@(private)
still_map_destroy :: proc(self: ^Still_Map) {
	if self.map_.handle == nil {
		return
	}
	wait(command(&self.map_, mln_runtime.map_dispose))
	mln_runtime.map_destroy(&self.map_)
	test_runtime_destroy(&self._runtime)
	self^ = {}
}

// The quarters' colors: top left, top right, bottom left, bottom right. The
// last saturates no channel, so a wrong YUV range or matrix shows in it.
@(private, rodata)
quarters := [4][3]u8{{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {64, 128, 192}}

// Full-range BT.601, as JPEG encodes YUV.
@(private)
FULL_BT601 :: mln_gfx.Yuv_Color {
	matrix_ = .Bt601,
	range   = .Full,
}

// The color of the quarter that `(x, y)` of a `size` frame is in.
@(private)
quarter :: proc(size: mln_gfx.Size, x, y: u32) -> [3]u8 {
	index := int(x >= size.width / 2) + 2 * int(y >= size.height / 2)
	return quarters[index]
}

// Full-range BT.601 YUV of an RGB color.
@(private)
yuv :: proc(rgb: [3]u8) -> [3]u8 {
	r, g, b := f64(rgb[0]), f64(rgb[1]), f64(rgb[2])
	y := 0.299 * r + 0.587 * g + 0.114 * b
	u := 128.0 + (b - y) / (2.0 * (1.0 - 0.114))
	v := 128.0 + (r - y) / (2.0 * (1.0 - 0.299))
	channel :: proc(value: f64) -> u8 {
		return support.saturating_cast(u8, support.clamp_nan(math.round(value), 0.0, 255.0))
	}
	return {channel(y), channel(u), channel(v)}
}

// A frame's sink takes it over; free one that reaches none with
// `mln_engine.video_frame_destroy`, as the other frames of this file.
@(private = "file")
rgba_frame :: proc(size: mln_gfx.Size) -> mln_engine.Video_Frame {
	data := make([dynamic]u8, support.process_allocator())
	for y in 0 ..< size.height {
		for x in 0 ..< size.width {
			color := quarter(size, x, y)
			append(&data, color[0], color[1], color[2], 255)
		}
	}
	return {size = size, pixels = mln_engine.video_pixels_rgba(size, data)}
}

// The frame's planes: luma, then each chroma sample of the 2x2 block it
// covers, with each row `padding` bytes longer than its samples.
@(private = "file")
yuv_planes :: proc(size: mln_gfx.Size, padding: int) -> (y, u, v: mln_gfx.Cpu_Plane) {
	allocator := support.process_allocator()
	width, height := int(size.width), int(size.height)
	chroma_width, chroma_height := (width + 1) / 2, (height + 1) / 2
	luma_stride := width + padding
	chroma_stride := chroma_width + padding
	y = {make([dynamic]u8, luma_stride * height, allocator), luma_stride}
	u = {make([dynamic]u8, chroma_stride * chroma_height, allocator), chroma_stride}
	v = {make([dynamic]u8, chroma_stride * chroma_height, allocator), chroma_stride}
	for row in 0 ..< height {
		for column in 0 ..< width {
			y.data[row * luma_stride + column] = yuv(quarter(size, u32(column), u32(row)))[0]
		}
	}
	for row in 0 ..< chroma_height {
		for column in 0 ..< chroma_width {
			color := yuv(quarter(size, u32(column * 2), u32(row * 2)))
			u.data[row * chroma_stride + column] = color[1]
			v.data[row * chroma_stride + column] = color[2]
		}
	}
	return
}

@(private = "file")
i420_frame :: proc(size: mln_gfx.Size) -> mln_engine.Video_Frame {
	y, u, v := yuv_planes(size, 3)
	return {size = size, pixels = mln_engine.Video_Pixels_I420{y = y, u = u, v = v, color = FULL_BT601}}
}

@(private)
nv12_frame :: proc(size: mln_gfx.Size) -> mln_engine.Video_Frame {
	y, u, v := yuv_planes(size, 0)
	defer delete(u.data)
	defer delete(v.data)
	stride := u.stride * 2 + 2
	rows := len(u.data) / u.stride
	uv := make([dynamic]u8, stride * rows, support.process_allocator())
	for row in 0 ..< rows {
		for x in 0 ..< u.stride {
			uv[row * stride + x * 2] = u.data[row * u.stride + x]
			uv[row * stride + x * 2 + 1] = v.data[row * v.stride + x]
		}
	}
	return {
		size = size,
		pixels = mln_engine.Video_Pixels_Nv12{y = y, uv = {data = uv, stride = stride}, color = FULL_BT601},
	}
}

@(private = "file")
ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	expect_ok(err)
	return lat_lng
}

// What a test's player was told.
@(private)
Call :: union #no_nil {
	// A player opened: the URLs, from the process's allocator. Owned.
	[dynamic]string,
	Call_Played,
	Call_Paused,
	Call_Seeked,
	Call_Dropped,
}

@(private)
Call_Played :: struct {}
@(private)
Call_Paused :: struct {}
@(private)
Call_Seeked :: distinct time.Duration
@(private)
Call_Dropped :: struct {}

@(private = "file")
call_destroy :: proc(self: ^Call) {
	if urls, ok := self.([dynamic]string); ok {
		for url in urls {
			delete(url, support.process_allocator())
		}
		delete(urls)
	}
	self^ = {}
}

@(private = "file")
call_equal :: proc(a, b: ^Call) -> bool {
	switch call in a {
	case [dynamic]string:
		urls := b.([dynamic]string) or_return
		return slice.equal(call[:], urls[:])
	case Call_Played:
		_, ok := b.(Call_Played)
		return ok
	case Call_Paused:
		_, ok := b.(Call_Paused)
		return ok
	case Call_Seeked:
		position := b.(Call_Seeked) or_return
		return position == call
	case Call_Dropped:
		_, ok := b.(Call_Dropped)
		return ok
	}
	return false
}

// Crosses threads.
@(private)
Shared_Calls :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	calls:     [dynamic]Call, // guarded by mutex. Owned.
}

// A strong reference.
@(private)
shared_calls_create :: proc() -> ^Shared_Calls {
	allocator := support.process_allocator()
	return support.arc_create(Shared_Calls{calls = make([dynamic]Call, allocator)}, proc(self: ^Shared_Calls) {
			support.destroy_list(&self.calls, call_destroy)
		}, allocator)
}

// Takes ownership of `call`.
@(private)
shared_calls_push :: proc(self: ^Shared_Calls, call: Call) {
	sync.guard(&self.mutex)
	append(&self.calls, call)
}

// Opens players that hand each video the next of `frames`, at once, and
// record what the map tells them in `calls`.
//
// Shared as an `Arc`: a strong `^mln_engine.Video_Players` to its embedded
// interface.
@(private)
Players :: struct {
	using arc:     support.Arc,
	video_players: mln_engine.Video_Players,
	frames_mutex:  sync.Mutex,
	frames:        [dynamic]mln_engine.Video_Frame, // guarded by frames_mutex. Owned.
	sink_mutex:    sync.Mutex,
	sink:          Maybe(mln_engine.Frame_Sink), // guarded by sink_mutex. Owned.
	calls:         ^Shared_Calls, // Strong.
}

@(private = "file", rodata)
players_vtable := mln_engine.Video_Players_VTable {
	open = players_open,
}

@(private = "file")
players_destroy :: proc(self: ^Players) {
	support.destroy_list(&self.frames, mln_engine.video_frame_destroy)
	if sink, ok := &self.sink.?; ok {
		mln_engine.frame_sink_destroy(sink)
	}
	support.arc_release(self.calls)
}

// Takes ownership of `frames`. A strong reference; release it with
// `support.arc_release`.
@(private)
players_of :: proc(frames: ..mln_engine.Video_Frame) -> ^Players {
	allocator := support.process_allocator()
	players := support.arc_create(
		Players{frames = slice.clone_to_dynamic(frames, allocator), calls = shared_calls_create()},
		players_destroy,
		allocator,
	)
	players.video_players = {
		owner  = &players.arc,
		vtable = &players_vtable,
	}
	return players
}

// The calls so far, which this takes out. The caller frees each with
// `call_destroy`, then the list, both from `support.process_allocator()`.
@(private = "file")
players_calls :: proc(self: ^Players) -> []Call {
	sync.guard(&self.calls.mutex)
	calls := self.calls.calls
	self.calls.calls = make([dynamic]Call, support.process_allocator())
	return calls[:]
}

// Takes ownership of the expected calls.
@(private = "file")
expect_calls :: proc(t: ^testing.T, players: ^Players, expected: ..Call, loc := #caller_location) {
	calls := players_calls(players)
	defer {
		support.destroy_all(calls[:], call_destroy)
		delete(calls, support.process_allocator())
		support.destroy_all(expected[:], call_destroy)
	}
	same := len(calls) == len(expected)
	if same {
		for &call, i in calls {
			same &&= call_equal(&call, &expected[i])
		}
	}
	testing.expectf(t, same, "%v, expected %v", calls, expected, loc = loc)
}

// Borrowed: valid until the map opens another player. The map's thread no
// longer sets it.
@(private = "file")
players_sink :: proc(self: ^Players, loc := #caller_location) -> ^mln_engine.Frame_Sink {
	sync.guard(&self.sink_mutex)
	sink, ok := &self.sink.?
	fmt.assertf(ok, "unwrap: no player opened", loc = loc)
	return sink
}

@(private = "file")
Player :: struct {
	video_player: mln_engine.Video_Player,
	calls:        ^Shared_Calls, // Strong.
	allocator:    runtime.Allocator, // Of this box.
}

@(private = "file", rodata)
player_vtable := mln_engine.Video_Player_VTable {
	play    = player_play,
	pause   = player_pause,
	seek    = player_seek,
	destroy = player_destroy,
}

// Takes ownership of `calls`.
@(private)
player_create :: proc(calls: ^Shared_Calls, allocator: runtime.Allocator) -> ^mln_engine.Video_Player {
	player := new_clone(Player{calls = calls, allocator = allocator}, allocator)
	player.video_player.vtable = &player_vtable
	return &player.video_player
}

@(private = "file")
player_play :: proc(self: ^mln_engine.Video_Player) {
	shared_calls_push(container_of(self, Player, "video_player").calls, Call_Played{})
}

@(private = "file")
player_pause :: proc(self: ^mln_engine.Video_Player) {
	shared_calls_push(container_of(self, Player, "video_player").calls, Call_Paused{})
}

@(private = "file")
player_seek :: proc(self: ^mln_engine.Video_Player, position: time.Duration) {
	shared_calls_push(container_of(self, Player, "video_player").calls, Call_Seeked(position))
}

@(private = "file")
player_destroy :: proc(self: ^mln_engine.Video_Player) {
	player := container_of(self, Player, "video_player")
	shared_calls_push(player.calls, Call_Dropped{})
	support.arc_release(player.calls)
	free(player, player.allocator)
}

@(private = "file")
players_open :: proc(
	video_players: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	self := container_of(video_players, Players, "video_players")
	request := request
	defer mln_engine.open_request_destroy(&request)
	urls := make([dynamic]string, support.process_allocator())
	for url in request.urls {
		append(&urls, strings.clone(url, support.process_allocator()))
	}
	shared_calls_push(self.calls, urls)
	sync.guard(&self.frames_mutex)
	if len(self.frames) == 0 {
		return nil, "no frames left"
	}
	frame := self.frames[0]
	ordered_remove(&self.frames, 0)
	mln_engine.frame_sink_push(&request.frames, frame)
	previous: Maybe(mln_engine.Frame_Sink)
	if sync.guard(&self.sink_mutex) {
		previous = self.sink
		self.sink = request.frames
		request.frames = {}
	}
	if sink, ok := &previous.?; ok {
		mln_engine.frame_sink_destroy(sink)
	}
	return player_create(support.arc_clone(self.calls), allocator), nil
}

// A style whose video, of `urls`, covers the whole view at zoom 0. In temp
// memory.
@(private = "file")
video_style :: proc(urls: string) -> string {
	return strings.concatenate(
		{
			`{
          "version": 8,
          "center": [0, 0],
          "zoom": 0,
          "sources": {
            "video": {
              "type": "video",
              "urls": `,
			urls,
			`,
              "coordinates": [[-180, 85], [180, 85], [180, -85], [-180, -85]]
            }
          },
          "layers": [{"id": "video", "type": "raster", "source": "video", "paint": {"raster-fade-duration": 0}}]
        }`,
		},
		context.temp_allocator,
	)
}

// A still map whose video `players` play, at zoom 0, where the world and
// the video fill the view. Takes ownership of `players`, a strong reference.
// Free the map with `still_map_destroy`.
@(private)
video_map :: proc(players: ^mln_engine.Video_Players, loc := #caller_location) -> Still_Map {
	return video_map_on_target(players, offscreen({512, 512}), loc)
}

// `video_map`, drawn on `device`, which it takes over.
@(private)
video_map_on_device :: proc(
	players: ^mln_engine.Video_Players,
	device: mln_engine.Target_Device,
	loc := #caller_location,
) -> Still_Map {
	return video_map_on_target(players, mln_engine.Map_Target_Offscreen{size = {512, 512}, device = device}, loc)
}

@(private = "file")
video_map_on_target :: proc(
	players: ^mln_engine.Video_Players,
	target: mln_engine.Map_Target,
	loc := #caller_location,
) -> Still_Map {
	map_ := still_map_on_target(players, target, loc)
	still_map_load_json(&map_, video_style(`["fixture://video.mp4", "fixture://video.webm"]`), loc)
	return map_
}

// A strong reference to the players' interface.
@(private = "file")
shared_players :: proc(players: ^Players) -> ^mln_engine.Video_Players {
	return mln_engine.video_players_retain(&players.video_players)
}

// The colors at the center of each quarter of `image`, in the order of
// `quarters`.
@(private)
quarter_colors :: proc(image: ^mln_style.Premultiplied_Image) -> [4][4]u8 {
	size := image.size
	colors: [4][4]u8
	for at, i in ([4][2]u32{{1, 1}, {3, 1}, {1, 3}, {3, 3}}) {
		colors[i] = pixel(image, size.width * at.x / 4, size.height * at.y / 4)
	}
	return colors
}

// Asserts that each quarter of `image` is opaque and, in each channel, within 3
// of its color. Takes ownership of `image`.
@(private)
assert_quarters :: proc(t: ^testing.T, image: mln_style.Premultiplied_Image, what: string, loc := #caller_location) {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	colors := quarter_colors(&image)
	shows := true
	for actual, i in colors {
		expected := quarters[i]
		shows &&= actual[3] == 255
		for channel, k in expected {
			shows &&= abs(int(actual[k]) - int(channel)) <= 3
		}
	}
	testing.expectf(t, shows, "%s: %v, expected %v", what, colors, quarters, loc = loc)
}

@(private = "file")
render_and_destroy :: proc(map_: ^Still_Map, loc := #caller_location) {
	image := still_map_render(map_, loc)
	mln_style.bitmap_image_destroy(&image)
}

// Expects the first corner in the video source's JSON.
@(private = "file")
expect_first_corner :: proc(t: ^testing.T, map_: ^Still_Map, lon, lat: f64, loc := #caller_location) {
	text, ok := wait(command(&map_.map_, mln_runtime.map_style_source_json, "video"), loc).?
	fmt.assertf(ok, "video source JSON", loc = loc)
	defer delete(text)
	source, err := serde_json.from_str(text, context.temp_allocator)
	fmt.assertf(err == nil, "valid source JSON: %v", err, loc = loc)
	corner := serde_json.value_index_array(serde_json.value_index(source, "coordinates"), 0)
	expected := make(serde_json.Array, context.temp_allocator)
	append(&expected, serde_json.Value(lon), serde_json.Value(lat))
	testing.expectf(t, serde_json.value_equal(corner, expected), "%v, expected %v", corner, expected, loc = loc)
}

// The command that updates the video source `source`.
@(private = "file")
update_video :: proc(
	map_: ^Still_Map,
	update: mln_runtime.Video_Source_Update,
	source := "video",
) -> support.Closure(proc(env: rawptr, reply: mln_runtime.Reply(mln_runtime.Applied)) -> mln_style.Error) {
	return command(&map_.map_, mln_runtime.map_update_video_source, source, update)
}

// The corners that the tests move the video to.
@(private = "file")
moved_corners :: proc() -> [4]mln_style.Lat_Lng {
	return {ll(85.0, -90.0), ll(85.0, 90.0), ll(-85.0, 90.0), ll(-85.0, -90.0)}
}

// Hands each video a first GPU frame that no backend imports, and the
// quarters in memory once the renderer refuses it, which may be before the
// frame that refused it ends.
@(private = "file")
Refused_First :: struct {
	using arc:       support.Arc,
	video_players:   mln_engine.Video_Players,
	imported_planes: bool,
	mutex:           sync.Mutex,
	// The thread that answered the refusal: joined as this goes.
	answer:          ^Spawned(struct {}), // guarded by mutex
}

@(private = "file", rodata)
refused_first_vtable := mln_engine.Video_Players_VTable {
	open = refused_first_open,
}

@(private = "file")
refused_first_create :: proc(imported_planes: bool) -> ^mln_engine.Video_Players {
	players := support.arc_create(Refused_First{imported_planes = imported_planes}, proc(self: ^Refused_First) {
			if self.answer != nil {
				spawned_join(self.answer)
			}
		}, support.process_allocator())
	players.video_players = {
		owner  = &players.arc,
		vtable = &refused_first_vtable,
	}
	return &players.video_players
}

@(private = "file")
refused_first_open :: proc(
	video_players: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	// No renderer recognizes this producer's texture type.
	Other_Device :: struct {}
	self := container_of(video_players, Refused_First, "video_players")
	request := request
	defer mln_engine.open_request_destroy(&request)
	size := mln_gfx.Size{16, 16}
	other_device := mln_gfx.gpu_image_create(Other_Device{}, nil, support.process_allocator())
	pixels: mln_engine.Video_Pixels
	if self.imported_planes {
		pixels = other_device
	} else {
		region := mln_gfx.Texture_Region{0, 0, size}
		pixels = mln_engine.Video_Pixels_Image{mln_engine.Image_Frame_Texture{source = other_device, region = region}}
	}
	mln_engine.frame_sink_push(&request.frames, {size = size, pixels = pixels})
	refused := support.task_make(support.arc_clone(self), proc(self: ^^Refused_First, sink: mln_engine.Frame_Sink) {
			answer := spawn(sink, proc(sink: ^mln_engine.Frame_Sink) {
				defer mln_engine.frame_sink_destroy(sink)
				mln_engine.frame_sink_push(sink, rgba_frame({16, 16}))
			})
			sync.guard(&self^.mutex)
			self^.answer = answer
		}, proc(self: ^^Refused_First) {support.arc_release(self^)}, support.process_allocator())
	mln_engine.frame_sink_on_gpu_frames_refused(&request.frames, refused)
	return player_create(shared_calls_create(), allocator), nil
}

// Opens players that fail as they seek.
@(private = "file")
Fail_On_Seek :: struct {
	using arc:     support.Arc,
	video_players: mln_engine.Video_Players,
}

@(private = "file", rodata)
fail_on_seek_vtable := mln_engine.Video_Players_VTable {
	open = fail_on_seek_open,
}

@(private = "file")
fail_on_seek_open :: proc(
	_: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	request := request
	defer mln_engine.open_request_destroy(&request)
	decoder := new_clone(Decoder{frames = request.frames, allocator = allocator}, allocator)
	request.frames = {}
	decoder.video_player.vtable = &decoder_vtable
	return &decoder.video_player, nil
}

@(private = "file")
Decoder :: struct {
	video_player: mln_engine.Video_Player,
	frames:       mln_engine.Frame_Sink, // Owned.
	allocator:    runtime.Allocator, // Of this box.
}

@(private = "file", rodata)
decoder_vtable := mln_engine.Video_Player_VTable {
	pause = proc(_: ^mln_engine.Video_Player) {},
	play = proc(_: ^mln_engine.Video_Player) {},
	seek = proc(self: ^mln_engine.Video_Player, _: time.Duration) {
		mln_engine.frame_sink_fail(&container_of(self, Decoder, "video_player").frames, "decode failed")
	},
	destroy = proc(self: ^mln_engine.Video_Player) {
		decoder := container_of(self, Decoder, "video_player")
		mln_engine.frame_sink_destroy(&decoder.frames)
		free(decoder, decoder.allocator)
	},
}

// feature: video
when mln_runtime.FEATURE_VIDEO {
	@(test)
	video_sources__a_frame_of_each_layout_draws_in_place :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		Case :: struct {
			what:  string,
			frame: mln_engine.Video_Frame,
		}
		cases := [?]Case {
			{"RGBA", rgba_frame({16, 16})},
			{"I420", i420_frame({16, 16})},
			{"NV12", nv12_frame({16, 16})},
			{"NV12 of odd size", nv12_frame({17, 15})},
		}
		for case_ in cases {
			map_ := video_map(&players_of(case_.frame).video_players)
			defer still_map_destroy(&map_)
			assert_quarters(t, still_map_render(&map_), case_.what)
		}
	}

	@(test)
	video_sources__a_change_in_video_resolution_replaces_the_displayed_frame :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		size := mln_gfx.Size{1, 1}
		data := make([dynamic]u8)
		append(&data, 0, 0, 0, 255)
		black := mln_engine.Video_Frame {
			size   = size,
			pixels = mln_engine.video_pixels_rgba(size, data),
		}
		players := players_of(black)
		defer support.arc_release(players)
		map_ := video_map(shared_players(players))
		defer still_map_destroy(&map_)
		image := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&image)
		for color in quarter_colors(&image) {
			testing.expect_value(t, color, [4]u8{0, 0, 0, 255})
		}
		mln_engine.frame_sink_push(players_sink(players), nv12_frame({32, 16}))
		assert_quarters(t, still_map_render(&map_), "resized NV12 frame")
		// A second frame of the same size reuses cached bindings cleanly.
		mln_engine.frame_sink_push(players_sink(players), nv12_frame({32, 16}))
		assert_quarters(t, still_map_render(&map_), "second NV12 frame of same size")
	}

	@(test)
	video_sources__a_player_plays_the_urls_until_its_source_goes :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		players := players_of(rgba_frame({16, 16}))
		defer support.arc_release(players)
		map_ := video_map(shared_players(players))
		defer still_map_destroy(&map_)
		render_and_destroy(&map_)
		urls := make([dynamic]string)
		append(&urls, strings.clone("fixture://video.mp4"), strings.clone("fixture://video.webm"))
		expect_calls(t, players, urls)

		// Pause + seek in one update pauses first so the sought frame stays paused.
		wait(update_video(&map_, {playback = .Paused, position = 1500 * time.Millisecond}))
		wait(update_video(&map_, {playback = .Playing}))
		expect_calls(t, players, Call_Paused{}, Call_Seeked(1500 * time.Millisecond), Call_Played{})

		// Moving the video keeps its player.
		wait(update_video(&map_, {coordinates = moved_corners()}))
		expect_first_corner(t, &map_, -90.0, 85.0)
		render_and_destroy(&map_)
		expect_calls(t, players)

		wait(command(&map_.map_, mln_runtime.map_remove_style_layer, "video"))
		wait(command(&map_.map_, mln_runtime.map_remove_style_source, "video"))
		expect_calls(t, players, Call_Dropped{})
	}

	@(test)
	video_sources__steering_a_source_that_isnt_a_video_fails :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		map_ := video_map(&players_of(rgba_frame({16, 16})).video_players)
		defer still_map_destroy(&map_)
		corners := [4]mln_style.Lat_Lng{ll(1.0, 0.0), ll(1.0, 1.0), ll(0.0, 1.0), ll(0.0, 0.0)}
		wait(
			command(
				&map_.map_,
				mln_runtime.map_add_style_source_json,
				"image",
				`{"type":"image","coordinates":[[0,1],[1,1],[1,0],[0,0]]}`,
			),
		)
		Case :: struct {
			source: string,
			kind:   mln_style.Error_Kind,
		}
		for case_ in ([?]Case{{"missing", .Not_Found}, {"image", .Invalid_Argument}}) {
			update := mln_runtime.Video_Source_Update {
				coordinates = corners,
				playback    = .Paused,
			}
			expect_kind(t, wait_err(update_video(&map_, update, case_.source)), case_.kind, case_.source)
		}
	}

	@(test)
	video_sources__a_video_that_doesnt_play_fails_a_still_image :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		map_ := video_map(&players_of().video_players)
		defer still_map_destroy(&map_)
		moved := moved_corners()
		err := wait_err(update_video(&map_, {coordinates = moved, playback = .Paused}))
		expect_kind(t, err, .Failed)
		expect_first_corner(t, &map_, -180.0, 85.0)
		wait(update_video(&map_, {coordinates = moved}))
		image, render_err := still_map_try_render(&map_)
		mln_style.bitmap_image_destroy(&image)
		testing.expect(t, render_err != nil, "a still image of a video that doesn't play")
		expect_message(t, render_err, "no frames left")

		wait(command(&map_.map_, mln_runtime.map_set_style_layer_property, "video", "visibility", `"none"`))
		render_and_destroy(&map_)
	}

	@(test)
	video_sources__a_failed_player_rejects_the_entire_update :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		players := players_of(rgba_frame({16, 16}))
		defer support.arc_release(players)
		map_ := video_map(shared_players(players))
		defer still_map_destroy(&map_)
		mln_engine.frame_sink_fail(players_sink(players), "async decode error")
		update := mln_runtime.Video_Source_Update {
			coordinates = moved_corners(),
			playback    = .Paused,
			position    = time.Second,
		}
		expect_kind(t, wait_err(update_video(&map_, update)), .Failed)
		expect_first_corner(t, &map_, -180.0, 85.0)
	}

	@(test)
	video_sources__a_failure_during_seek_does_not_split_an_accepted_update :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		players := support.arc_create(Fail_On_Seek{})
		players.video_players = {
			owner  = &players.arc,
			vtable = &fail_on_seek_vtable,
		}
		map_ := video_map(&players.video_players)
		defer still_map_destroy(&map_)
		update := mln_runtime.Video_Source_Update {
			coordinates = moved_corners(),
			playback    = .Playing,
			position    = 2 * time.Second,
		}
		wait(update_video(&map_, update))
		expect_first_corner(t, &map_, -90.0, 85.0)
		expect_kind(t, wait_err(update_video(&map_, update)), .Failed)
		image, render_err := still_map_try_render(&map_)
		mln_style.bitmap_image_destroy(&image)
		expect_message(t, render_err, "decode failed")
	}

	@(test)
	video_sources__a_rejected_frame_fails_each_still_until_a_valid_frame_arrives :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		frame := rgba_frame({16, 16})
		frame.size = {32, 16}
		players := players_of(frame)
		defer support.arc_release(players)
		map_ := video_map(shared_players(players))
		defer still_map_destroy(&map_)
		for _ in 0 ..< 2 {
			image, err := still_map_try_render(&map_)
			mln_style.bitmap_image_destroy(&image)
			expect_kind(t, err, .Failed)
		}
		mln_engine.frame_sink_push(players_sink(players), rgba_frame({16, 16}))
		assert_quarters(t, still_map_render(&map_), "valid frame after a rejection")
	}

	@(test)
	video_sources__a_hidden_video_lets_a_still_finish :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		map_ := video_map(&players_of(rgba_frame({16, 16})).video_players)
		defer still_map_destroy(&map_)
		set_property := mln_runtime.map_set_style_layer_property
		wait(command(&map_.map_, set_property, "video", "visibility", `"none"`))
		render_and_destroy(&map_)
		wait(command(&map_.map_, set_property, "video", "visibility", `"visible"`))
		assert_quarters(t, still_map_render(&map_), "shown after it was hidden")
	}

	@(test)
	video_sources__a_still_image_waits_for_the_frame_that_replaces_a_refused_one :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		Case :: struct {
			what:            string,
			imported_planes: bool,
		}
		for case_ in ([?]Case{{"host texture", false}, {"imported planes", true}}) {
			map_ := video_map(refused_first_create(case_.imported_planes))
			defer still_map_destroy(&map_)
			assert_quarters(t, still_map_render(&map_), case_.what)
		}
	}
}
