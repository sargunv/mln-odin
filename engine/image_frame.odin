package mln_engine

import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Frames of a dynamic style image. A map and its renderers share the
// latest frame until the next publication or a change of registration.

// One immutable frame, in premultiplied RGBA8 with the top row first.
//
// Copy a frame with `image_frame_clone`; free it with `image_frame_destroy`.
// Crosses threads.
Image_Frame :: union #no_nil {
	// Pixels in the library's memory.
	mln_style.Premultiplied_Image, // Owned.
	Image_Frame_Texture,
}

// A region of a native texture on the rendering device, wrapped in a
// `mln_gfx.Gpu_Image` from the backend's image type (`Metal_Image` on
// Metal). Its synchronization and ownership rules apply until the last use,
// including while the image is paused.
//
// Several frames can share one allocation with different regions.
// Publication validates the size. The renderer checks compatibility
// with its device and the bounds of each copy when drawing; after a
// device change, a frame from the old device draws nothing until the host
// publishes again on the new device.
Image_Frame_Texture :: struct {
	source: ^mln_gfx.Gpu_Image, // Strong.
	region: mln_gfx.Texture_Region,
}

// A frame that a snapshot (`Image_Frames`) and its consumers share. Make one
// with `shared_image_frame_create`; the last `support.arc_release` destroys the
// frame. Crosses threads.
Shared_Image_Frame :: struct {
	using arc:   support.Arc,
	image_frame: Image_Frame, // Owned.
}

// One strong reference to `frame`, which it takes ownership of. Returns memory
// from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_image_frame_create :: proc(frame: Image_Frame, allocator := context.allocator) -> ^Shared_Image_Frame {
	return support.arc_create(Shared_Image_Frame{image_frame = frame}, proc(self: ^Shared_Image_Frame) {
			image_frame_destroy(&self.image_frame)
		}, allocator)
}

// Whether this frame references a GPU texture on a specific device.
@(require_results)
image_frame_is_gpu :: proc(self: ^Image_Frame) -> bool {
	_, ok := self.(Image_Frame_Texture)
	return ok
}

@(private, require_results)
image_frame_size :: proc(self: ^Image_Frame) -> mln_style.Size {
	switch &frame in self {
	case mln_style.Premultiplied_Image:
		return frame.size
	case Image_Frame_Texture:
		return {frame.region.size.width, frame.region.size.height}
	}
	return {}
}

// Copies the pixels, or shares the texture again. Returns memory from
// `allocator`; free it with `image_frame_destroy`.
@(require_results)
image_frame_clone :: proc(self: ^Image_Frame, allocator := context.allocator) -> Image_Frame {
	switch &frame in self {
	case mln_style.Premultiplied_Image:
		return mln_style.bitmap_image_clone(&frame, allocator)
	case Image_Frame_Texture:
		return Image_Frame_Texture{source = support.arc_clone(frame.source), region = frame.region}
	}
	return {}
}

// Frees the pixels or releases the texture.
image_frame_destroy :: proc(self: ^Image_Frame) {
	switch &frame in self {
	case mln_style.Premultiplied_Image:
		mln_style.bitmap_image_destroy(&frame)
	case Image_Frame_Texture:
		support.arc_release(frame.source)
	}
	self^ = {}
}

// What a published dynamic frame updates: a registered dynamic style image or
// an empty image source.
Dynamic_Image_Target :: union #no_nil {
	// A dynamic style image registered in the style.
	Dynamic_Image_Target_Style_Image, // Owned.
	// An empty image source (one with no `url` or static image) in the style.
	Dynamic_Image_Target_Image_Source, // Owned.
}

// The ID of a dynamic style image.
Dynamic_Image_Target_Style_Image :: distinct string

// The ID of an image source.
Dynamic_Image_Target_Image_Source :: distinct string

// Returns memory from `allocator`; free it with `dynamic_image_target_destroy`.
@(require_results)
dynamic_image_target_clone :: proc(
	self: ^Dynamic_Image_Target,
	allocator := context.allocator,
) -> Dynamic_Image_Target {
	switch id in self {
	case Dynamic_Image_Target_Style_Image:
		return Dynamic_Image_Target_Style_Image(strings.clone(string(id), allocator))
	case Dynamic_Image_Target_Image_Source:
		return Dynamic_Image_Target_Image_Source(strings.clone(string(id), allocator))
	}
	return {}
}

// Frees the ID, which came from `allocator`.
dynamic_image_target_destroy :: proc(self: ^Dynamic_Image_Target, allocator := context.allocator) {
	switch id in self {
	case Dynamic_Image_Target_Style_Image:
		delete(string(id), allocator)
	case Dynamic_Image_Target_Image_Source:
		delete(string(id), allocator)
	}
	self^ = {}
}

// Whether both are the same kind of target with the same ID.
@(require_results)
dynamic_image_target_equal :: proc(a, b: ^Dynamic_Image_Target) -> bool {
	return a^ == b^
}

// Writes the variant's index, then the ID, into `h`.
dynamic_image_target_hash :: proc(self: ^Dynamic_Image_Target, h: ^support.Hasher) {
	switch id in self {
	case Dynamic_Image_Target_Style_Image:
		support.hasher_write_u64(h, 0)
		support.hasher_write_string(h, string(id))
	case Dynamic_Image_Target_Image_Source:
		support.hasher_write_u64(h, 1)
		support.hasher_write_string(h, string(id))
	}
}

// One snapshot shared by every consumer in a render update: the latest frame
// of each dynamic image, by its ID. The keys and the map come from one
// allocator; each value is a strong reference. Free it with
// `image_frames_destroy`.
Image_Frames :: map[string]^Shared_Image_Frame

// Frees the IDs and releases the frames; `allocator` is the one the map and its
// keys came from.
image_frames_destroy :: proc(self: ^Image_Frames, allocator := context.allocator) {
	for id, frame in self^ {
		delete(id, allocator)
		support.arc_release(frame)
	}
	delete(self^)
	self^ = {}
}

// A snapshot that a map and its render updates share, copied on write
// (`support.arc_make_unique` with `shared_image_frames_clone`). Make one with
// `shared_image_frames_create`; the last `support.arc_release` destroys the
// snapshot. The map and its keys come from the block's allocator,
// `arc.allocator`. Crosses threads.
Shared_Image_Frames :: struct {
	using arc:    support.Arc,
	image_frames: Image_Frames, // Owned.
}

// One strong reference to `frames`, which it takes ownership of and which came
// from `allocator`. Returns memory from `allocator`; release it with
// `support.arc_release`.
@(require_results)
shared_image_frames_create :: proc(frames: Image_Frames, allocator := context.allocator) -> ^Shared_Image_Frames {
	return support.arc_create(Shared_Image_Frames{image_frames = frames}, proc(self: ^Shared_Image_Frames) {
			image_frames_destroy(&self.image_frames, self.allocator)
		}, allocator)
}

// The copy `support.arc_make_unique` makes of a snapshot that is shared: one
// strong reference to a map with the same IDs that shares each frame again,
// from the allocator of `src`'s block.
@(require_results)
shared_image_frames_clone :: proc(src: ^Shared_Image_Frames) -> ^Shared_Image_Frames {
	allocator := src.arc.allocator
	frames := make(Image_Frames, allocator)
	for id, frame in src.image_frames {
		frames[strings.clone(id, allocator)] = support.arc_clone(frame)
	}
	return shared_image_frames_create(frames, allocator)
}
