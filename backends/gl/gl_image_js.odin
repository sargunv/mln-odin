package mln_backends_gl

// A host's WebGL textures as the source of a dynamic image of the style, and those that the
// library allocates for a host to write.

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// A renderable, single-sample RGBA8 2D `WebGLTexture`, with the first row of the image at
// GL's row zero: the source of a `mln_gfx.Gpu_Image`. It is of the renderer's context, whose
// commands run in order, so finish the writes to it before it is published, and leave it as
// it is until no reference to the image is left.
Gl_Image :: struct {
	texture: web.Object, // Owned.
	size:    mln_gfx.Size,
	// What is released with the image; nil for nothing.
	owner:   ^support.Arc_Erased, // Strong.
}

gl_image_destroy :: proc(self: ^Gl_Image) {
	web.object_destroy(&self.texture)
	support.arc_release(self.owner)
	self^ = {}
}

// A texture that is deleted from its context with it.
@(private = "file")
Texture_Storage :: struct {
	device:  Device, // Owned.
	texture: web.Object, // Owned.
}

// A strong reference that deletes `texture` of `device`'s context, once the last one is
// gone. Takes ownership of `texture`.
@(private)
@(require_results)
texture_storage_create :: proc(
	device: ^Device,
	texture: web.Object,
	allocator := context.allocator,
) -> ^support.Arc_Erased {
	storage := Texture_Storage{device_clone(device), texture}
	return support.arc_erased_create(support.erased_make(storage, proc(self: ^Texture_Storage) {
				webgl2_texture_delete(self.device.wrapped, self.texture)
				device_destroy(&self.device)
			}, allocator), allocator)
}

// A writable `RGBA8` `WebGLTexture` that `device_allocate_texture` made in a host's context,
// behind the C API's `mln_gpu_texture`.
Allocated_Texture :: struct {
	texture: web.Object, // Borrowed: valid while `storage` is.
	size:    mln_gfx.Size,
	// What deletes the texture.
	storage: ^support.Arc_Erased, // Strong.
}

// The texture is deleted once the images of its frames are gone too.
allocated_texture_destroy :: proc(self: ^Allocated_Texture) {
	support.arc_release(self.storage)
	self^ = {}
}

// An image of the texture to publish. Returns memory from `allocator`; release it with
// `support.arc_release`.
@(require_results)
allocated_texture_as_frame :: proc(self: ^Allocated_Texture, allocator := context.allocator) -> ^mln_gfx.Gpu_Image {
	image := Gl_Image {
		texture = web.object_clone(self.texture),
		size    = self.size,
		owner   = support.arc_clone(self.storage),
	}
	return mln_gfx.gpu_image_create(image, gl_image_destroy, allocator)
}
