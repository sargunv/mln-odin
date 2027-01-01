package mln_engine

import "core:strings"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Standalone textures for style images sampled directly by plugins.
// Plugins own the handles; neither this cache nor an outstanding handle keeps
// a producer's last frame alive.

// A style image's texture, while a plugin holds it, with the registration and
// the frame it was filled from. Free it with `sample_destroy`.
@(private)
Sample :: struct {
	texture:      Weak_Shared(Texture_Key), // Weak.
	registration: support.Weak(mln_style.Style_Image), // Weak.
	frame:        Maybe(support.Weak(Shared_Image_Frame)), // Weak.
}

@(private)
sample_destroy :: proc(self: ^Sample) {
	weak_shared_destroy(&self.texture)
	support.weak_release(&self.registration)
	if frame, ok := &self.frame.?; ok {
		support.weak_release(frame)
	}
	self^ = {}
}

@(private = "file")
sample_matches :: proc(self: ^Sample, image: ^mln_style.Style_Image) -> bool {
	// The weak reference keeps the registration's address from being given to
	// another image.
	return self.registration.ptr == image
}

@(private = "file")
sample_refresh :: proc(
	self: ^Sample,
	context_: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	frame: ^Shared_Image_Frame,
) -> (
	changed: bool,
	err: mln_gfx.Gpu_Error,
) {
	old, ok := &self.frame.?
	// The addresses tell frames apart, as in `sample_matches`.
	if ok && old.ptr == frame {
		return false, nil
	}
	draw_context_upload_image_frame(context_, gpu, texture, &frame.image_frame) or_return
	if ok {
		support.weak_release(old)
	}
	self.frame = support.arc_downgrade(frame)
	return true, nil
}

// Logs `message`, why the texture of the style image `name` failed with `err`.
@(private = "file")
warn :: proc(name: string, err: mln_gfx.Gpu_Error, message: string) {
	text := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&text, err)
	support.log_event(
		.Warn,
		LOG_TARGET_RENDER,
		message,
		{"name", support.Str(name)},
		{"error", strings.to_string(text)},
	)
}

// Writes an image frame to a standalone texture shared by its consumers.
@(private)
draw_context_upload_image_frame :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	frame: ^Image_Frame,
) -> mln_gfx.Gpu_Error {
	switch &source in frame {
	case mln_style.Premultiplied_Image:
		draw_context_upload_texture_data(self, gpu, texture, source.data[:], texture_size(source.size)) or_return
	case Image_Frame_Texture:
		draw_context_set_texture_size(self, texture, source.region.size)
		draw_context_set_texture_format(self, texture, .Rgba8_Unorm)
		dest := draw_context_create_texture(self, gpu, texture) or_return
		copies := [1]mln_gfx.Texture_Copy{{source = source.region, x = 0, y = 0}}
		mln_gfx.gpu_write_texture_from_gpu(gpu, dest, source.source, copies[:]) or_return
	}
	return nil
}

// Refreshes every live style-image texture whose dynamic frame changed.
// Returns whether any texture was updated.
@(private)
draw_context_refresh_style_textures :: proc(self: ^Draw_Context, gpu: ^mln_gfx.Gpu, images: ^Image_Store) -> bool {
	// Whether the sample of `name` stays, and whether its texture was updated.
	refresh :: proc(
		self: ^Draw_Context,
		gpu: ^mln_gfx.Gpu,
		images: ^Image_Store,
		name: string,
		sample: ^Sample,
	) -> (
		stays: bool,
		updated: bool,
	) {
		texture, held := weak_shared_upgrade(&sample.texture)
		if !held {
			return false, false
		}
		defer store_shared_destroy(&texture)
		if image := image_store_image(images, name); image == nil || !sample_matches(sample, image) {
			return false, false
		}
		if frame, ok := images.frames.image_frames[name]; ok {
			err: mln_gfx.Gpu_Error
			updated, err = sample_refresh(sample, self, gpu, &texture, frame)
			if err != nil {
				warn(name, err, "Failed to refresh style texture")
			}
		}
		return true, updated
	}
	updated := false
	samples := self.style_textures
	self.style_textures = {}
	gone := make([dynamic]string, context.temp_allocator)
	for name, &sample in samples {
		stays, changed := refresh(self, gpu, images, name, &sample)
		updated |= changed
		if !stays {
			append(&gone, name)
		}
	}
	for name in gone {
		key, sample := delete_key(&samples, name)
		sample_destroy(&sample)
		delete(key, self.allocator)
	}
	self.style_textures = samples
	return updated
}

// The names of the style images whose textures a plugin holds. In temp memory; they
// borrow the context: valid until its style textures change.
@(private, require_results)
draw_context_live_style_textures :: proc(self: ^Draw_Context) -> []string {
	names := make([dynamic]string, 0, len(self.style_textures), context.temp_allocator)
	for name, &sample in self.style_textures {
		if weak_shared_is_held(&sample.texture) {
			append(&names, name)
		}
	}
	return names[:]
}

// The texture of the registration `image` that a plugin holds, if any: a new
// handle, which the caller owns.
@(private, require_results)
draw_context_sprite_sample :: proc(
	self: ^Draw_Context,
	image: ^mln_style.Style_Image,
) -> (
	texture: Texture,
	ok: bool,
) {
	sample := (&self.style_textures[image.id]) or_return
	if !sample_matches(sample, image) {
		return
	}
	return weak_shared_upgrade(&sample.texture)
}

// Returns a read-only texture backed by the style image `name`, creating
// and populating it on first request: a new handle, which the caller owns.
@(private)
draw_context_style_image_texture :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	images: ^Image_Store,
	name: string,
) -> (
	texture: Texture,
	ok: bool,
) {
	image := image_store_image(images, name)
	if image == nil {
		return {}, false
	}
	if sample := &self.style_textures[name]; sample != nil && sample_matches(sample, image) {
		if handle, held := weak_shared_upgrade(&sample.texture); held {
			return handle, true
		}
	}
	size := texture_size(mln_style.style_image_size(image))
	if max(size.width, size.height) > self.caps.max_texture_size {
		return {}, false
	}
	style_texture := TEXTURE2_D_DEFAULT
	style_texture.size = size
	style_texture.read_only = true
	style_texture.sampler.filter = .Linear
	handle := draw_context_add_texture(self, style_texture)
	sample := Sample {
		texture      = store_shared_downgrade(&handle),
		registration = support.arc_downgrade(image),
	}
	err: mln_gfx.Gpu_Error
	switch &source in image.source {
	case mln_style.Size:
		if frame, has_frame := images.frames.image_frames[name]; has_frame {
			_, err = sample_refresh(&sample, self, gpu, &handle, frame)
		} else {
			err = draw_context_clear_rgba_texture(self, gpu, &handle, size)
		}
	case mln_style.Premultiplied_Image:
		err = draw_context_upload_texture_data(self, gpu, &handle, source.data[:], size)
	}
	if err != nil {
		warn(name, err, "Failed to populate style texture")
		sample_destroy(&sample)
		store_shared_destroy(&handle)
		return {}, false
	}
	if old := &self.style_textures[name]; old != nil {
		sample_destroy(old)
		old^ = sample
	} else {
		self.style_textures[strings.clone(name, self.allocator)] = sample
	}
	return handle, true
}

// Zeroes an RGBA8 texture in bounded horizontal strips.
@(private = "file")
draw_context_clear_rgba_texture :: proc(
	self: ^Draw_Context,
	gpu: ^mln_gfx.Gpu,
	texture: ^Texture,
	size: mln_gfx.Size,
) -> mln_gfx.Gpu_Error {
	rows := min(size.height, 64)
	if rows == 0 {
		// No validated image is empty.
		return nil
	}
	zeros := make([]u8, int(size.width) * int(rows) * 4, self.allocator)
	defer delete(zeros, self.allocator)
	for y := u32(0); y < size.height; y += rows {
		band := mln_gfx.Size{size.width, min(rows, size.height - y)}
		bytes_ := zeros[:int(band.width) * int(band.height) * 4]
		draw_context_upload_texture_region(self, gpu, texture, bytes_, band, 0, y) or_return
	}
	return nil
}
