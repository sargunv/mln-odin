package mln_backends_webgpu

// A browser's `GPUTexture` as the source of a dynamic image of the style.

import mln_gfx "mln:gfx"
import web "mln:sys/web"

// A 2D RGBA8 `GPUTexture` of one sample with `COPY_SRC` usage, on the map's
// device: the source of a `mln_gfx.Gpu_Image`. Submit what the producer writes
// to the device's queue before publishing the image, and leave the texture
// intact until no frame holds it.
//
// Make one with `web_gpu_image_make` or `web_gpu_image_allocate`; free it with
// `web_gpu_image_destroy`.
Web_Gpu_Image :: struct {
	device:  Device, // Owned.
	// The browser's `GPUTexture`.
	texture: web.Object, // Owned.
	// In pixels.
	size:    mln_gfx.Size,
	// Whether the `GPUTexture` is destroyed with the image.
	made:    bool,
}

// The host's `texture`, made on `device`, which it clones. Borrows `texture` for
// the call, and holds the `GPUTexture` itself.
//
// Fails with `Error_Kind.Invalid_Argument` for another value or an empty
// texture. Free the image with `web_gpu_image_destroy`.
@(require_results)
web_gpu_image_make :: proc(device: ^Device, texture: web.Object) -> (image: Web_Gpu_Image, err: mln_gfx.Error) {
	size: [2]u32
	if !image_info(texture, &size) {
		return {}, mln_gfx.error_invalid_argument("expected a single-sample 2D rgba8unorm GPUTexture with COPY_SRC usage")
	}
	image.size = {size.x, size.y}
	if mln_gfx.size_is_empty(image.size) {
		return {}, mln_gfx.error_invalid_argument("invalid WebGPU image size")
	}
	image.device = device_clone(device)
	image.texture = web.object_clone(texture)
	return image, nil
}

// A new texture on `device`, which it clones, for the producer to render or copy
// into, destroyed with the image.
//
// Fails with `Error_Kind.Invalid_Argument` for a size the device can't make.
// Free the image with `web_gpu_image_destroy`.
@(require_results)
web_gpu_image_allocate :: proc(device: ^Device, size: mln_gfx.Size) -> (image: Web_Gpu_Image, err: mln_gfx.Error) {
	if mln_gfx.size_is_empty(size) || max(size.width, size.height) > device.shared.info.max_texture_dimension_2d {
		return {}, mln_gfx.error_invalid_argument("invalid WebGPU image size")
	}
	usage := Texture_Usages{.Render_Attachment, .Storage_Binding, .Copy_Src, .Copy_Dst}
	return {
			device = device_clone(device),
			texture = texture_create(
				device_object(device),
				size.width,
				size.height,
				1,
				1,
				format_code(.Rgba8_Unorm),
				usage,
			),
			size = size,
			made = true,
		},
		nil
}

web_gpu_image_destroy :: proc(self: ^Web_Gpu_Image) {
	if self.made {
		object_destroy_resource(self.texture)
	} else {
		web.object_destroy(&self.texture)
	}
	device_destroy(&self.device)
	self^ = {}
}
