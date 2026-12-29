#+build !js
package mln_backends_gl

// GL textures as the source of a dynamic image of the style: a host's, and those that the
// library allocates for a host to write.

import mln_gfx "mln:gfx"
import "mln:support"

// A renderable, single-sample RGBA8 2D texture, with the first row of the image at GL's
// row zero: the source of a `mln_gfx.Gpu_Image`. Finish the writes to it before it is
// published, or give it the fence that signals when they are done, and leave the texture
// and the fence as they are until no reference to the image is left.
//
// The texture is of the renderer's context or its share group. On another context, use a
// fresh texture for the next image, or wait until this one's owner is released: the GPU may
// still have reads of it queued.
Gl_Image :: struct {
	texture:     u32,
	size:        mln_gfx.Size,
	// What a copy from the texture waits for, on the GPU; nil for nothing. Borrowed: valid
	// until the `mln_gfx.Gpu_Image` is destroyed.
	ready_fence: Gl_Sync,
	// What is released once the copies of the image have finished; nil for nothing.
	owner:       ^support.Arc_Erased, // Strong.
}

// The image of a texture of `device`'s share group, which the device deletes once the last
// reference is gone: don't change or delete it after this call. Returns memory from
// `allocator`; free it with `gl_image_destroy`.
@(require_results)
gl_image_owned :: proc(device: ^Device, texture: u32, size: mln_gfx.Size, allocator := context.allocator) -> Gl_Image {
	return {texture = texture, size = size, owner = texture_storage_create(device, texture, allocator)}
}

gl_image_destroy :: proc(self: ^Gl_Image) {
	support.arc_release(self.owner)
	self^ = {}
}

// A texture that its device deletes with it.
@(private = "file")
Texture_Storage :: struct {
	device:  Device, // Owned.
	texture: u32, // Owned.
}

// A strong reference that has `device` delete `texture`, once the last one is gone.
@(private)
@(require_results)
texture_storage_create :: proc(device: ^Device, texture: u32, allocator := context.allocator) -> ^support.Arc_Erased {
	storage := Texture_Storage{device_clone(device), texture}
	return support.arc_erased_create(support.erased_make(storage, proc(self: ^Texture_Storage) {
				device_retire_texture(&self.device, self.texture)
				device_destroy(&self.device)
			}, allocator), allocator)
}

// A writable `RGBA8` `GL_TEXTURE_2D` that `device_allocate_texture` made in a share group,
// behind the C API's `mln_gpu_texture`.
Allocated_Texture :: struct {
	texture: u32,
	size:    mln_gfx.Size,
	// What has the device delete the texture.
	storage: ^support.Arc_Erased, // Strong.
}

// The texture is deleted once the images of its frames are gone too.
allocated_texture_destroy :: proc(self: ^Allocated_Texture) {
	support.arc_release(self.storage)
	self^ = {}
}

// An image of the texture to publish, whose copies wait for `ready_fence`, a fence of the
// device's share group that lives until the image is destroyed, or nil. Returns memory from
// `allocator`; release it with `support.arc_release`.
@(require_results)
allocated_texture_as_frame :: proc(
	self: ^Allocated_Texture,
	ready_fence: Gl_Sync,
	allocator := context.allocator,
) -> ^mln_gfx.Gpu_Image {
	image := Gl_Image {
		texture     = self.texture,
		size        = self.size,
		ready_fence = ready_fence,
		owner       = support.arc_clone(self.storage),
	}
	return mln_gfx.gpu_image_create(image, gl_image_destroy, allocator)
}
