package mln_engine

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The video of a style's video sources.
//
// The map never decodes video. A source type whose sources play a video
// describes each with a `Video`: its URLs and the `Frame_Slot` its frames
// go to. For each source so described, the map opens a `Video_Player` of
// the source's `Video_Players` or the override in
// `Map_Options.video_players`. Native players read through the map's storage
// (`Byte_Source`). Players push decoded frames to the slot. Each frame asks
// the map for an update, and the renderer draws the slot's newest frame where
// the type supplies it (`supply_image`).
//
// A player plays at once, muted, from the start and in a loop; the map steers
// it (`map_video_player`) and destroys it with its source, or when the source's
// URLs change.

// A frame's pixels.
//
// Free one with `video_pixels_destroy`. Crosses threads.
Video_Pixels :: union #no_nil {
	Video_Pixels_Image,
	Video_Pixels_Nv12,
	Video_Pixels_I420,
	// A frame in GPU memory whose planes a backend imports through
	// `gpu_import_sampled_planes`. Attach decoder buffer leases with
	// `gpu_image_with_owner`.
	^mln_gfx.Gpu_Image, // Strong.
}

// Premultiplied RGBA8 pixels or a region of a host GPU texture.
Video_Pixels_Image :: struct {
	frame: Image_Frame, // Owned.
}

// 8-bit 4:2:0 YUV: a full-size luma plane, and a plane of interleaved
// Cb and Cr samples at half the width and height (rounded up).
Video_Pixels_Nv12 :: struct {
	y:     mln_gfx.Cpu_Plane, // Owned.
	uv:    mln_gfx.Cpu_Plane, // Owned.
	color: mln_gfx.Yuv_Color,
}

// 8-bit 4:2:0 YUV in three planes: luma, then Cb and Cr at half the
// width and height (rounded up).
Video_Pixels_I420 :: struct {
	y:     mln_gfx.Cpu_Plane, // Owned.
	u:     mln_gfx.Cpu_Plane, // Owned.
	v:     mln_gfx.Cpu_Plane, // Owned.
	color: mln_gfx.Yuv_Color,
}

video_pixels_destroy :: proc(self: ^Video_Pixels) {
	switch &pixels in self {
	case Video_Pixels_Image:
		image_frame_destroy(&pixels.frame)
	case Video_Pixels_Nv12:
		mln_gfx.cpu_plane_destroy(&pixels.y)
		mln_gfx.cpu_plane_destroy(&pixels.uv)
	case Video_Pixels_I420:
		mln_gfx.cpu_plane_destroy(&pixels.y)
		mln_gfx.cpu_plane_destroy(&pixels.u)
		mln_gfx.cpu_plane_destroy(&pixels.v)
	case ^mln_gfx.Gpu_Image:
		support.arc_release(pixels)
	}
	self^ = {}
}

// A decoded frame of a video.
//
// A slot's and its readers' newest frame is a strong `^Video_Frame`; `arc` is
// zero while a player holds the frame by value, until `frame_sink_push` takes
// it over. Free one held by value with `video_frame_destroy`. Crosses threads.
Video_Frame :: struct {
	using arc: support.Arc,
	// The frame's size in pixels.
	size:      mln_gfx.Size,
	pixels:    Video_Pixels, // Owned.
	// The frame's time in the video, in seconds from its start, if the
	// player knows it.
	time:      Maybe(f64),
}

// Leaves the zero value but for `arc`.
video_frame_destroy :: proc(self: ^Video_Frame) {
	video_pixels_destroy(&self.pixels)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Takes tightly packed premultiplied RGBA8 bytes, top row first. Takes
// ownership of `data`.
@(require_results)
video_pixels_rgba :: proc(size: mln_gfx.Size, data: [dynamic]u8) -> Video_Pixels {
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {size.width, size.height},
		data = data,
	}
	return Video_Pixels_Image{Image_Frame(image)}
}

@(private, require_results)
video_pixels_on_gpu :: proc(self: ^Video_Pixels) -> bool {
	switch &pixels in self {
	case Video_Pixels_Image:
		return image_frame_is_gpu(&pixels.frame)
	case ^mln_gfx.Gpu_Image:
		return true
	case Video_Pixels_Nv12, Video_Pixels_I420:
		return false
	}
	return false
}

// Whether this frame holds a texture bound to a specific host GPU device.
// Portable decoder buffers (`Gpu_Image`) and CPU frames survive target detach.
@(private, require_results)
video_pixels_is_device_bound :: proc(self: ^Video_Pixels) -> bool {
	image, is_image := &self.(Video_Pixels_Image)
	return is_image && image_frame_is_gpu(&image.frame)
}

// What a video source's description is: the video's URLs, which its player
// tries in order, and the slot its frames go to. A new description, as
// a change of the URLs loads, plays the video anew in a new slot.
//
// Free one with `video_destroy`. Crosses threads.
Video :: struct {
	players: ^Video_Players, // Strong.
	urls:    ^support.Shared_Slice(string), // Strong, with the strings.
	// Where the video's player pushes its frames.
	frames:  ^Frame_Slot, // Strong.
}

video_destroy :: proc(self: ^Video) {
	video_players_release(self.players)
	support.arc_release(self.urls)
	support.arc_release(self.frames)
	self^ = {}
}

// The video at the first of `urls` a player plays, which no frame has
// come of yet. Takes ownership of `urls` and `players`, a strong reference
// each. The slot is from `allocator`; free the result with `video_destroy`.
@(require_results)
video_make :: proc(
	urls: ^support.Shared_Slice(string),
	players: ^Video_Players,
	allocator := context.allocator,
) -> Video {
	return {players = players, urls = urls, frames = frame_slot_create(allocator)}
}
