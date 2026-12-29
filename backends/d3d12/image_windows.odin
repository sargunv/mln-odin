package mln_backends_d3d12

import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"

// D3D12 textures that the host allocated, published as the frames of dynamic style images
// and image sources.

// A fence and the value that a copy waits for it to reach.
D3d12_Ready :: struct {
	fence: ^d3d12.IFence, // Owned: one reference.
	value: u64,
}

// A 2D RGBA8 D3D12 texture held through the last submission that copies it: the source of
// a `Gpu_Image`.
//
// `d3d12_image_make` makes one of a host's texture; the host may then set `state` and wait
// for a fence with `d3d12_image_wait_for`, and hands it to `d3d12_image_publish`, or frees
// it with `d3d12_image_destroy`.
D3d12_Image :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	// The state that the host left the texture in; the copy transitions it to `COPY_SOURCE`
	// and back when it is another.
	state:    d3d12.RESOURCE_STATES,
	ready:    Maybe(D3d12_Ready), // Owned.
}

// A host's texture in `COPY_SOURCE`, which the image takes a reference to.
//
// `resource` is a single-sample 2D `R8G8B8A8_UNORM` texture. The producer's writes have
// finished when it is published, or by the fence of `d3d12_image_wait_for`, and it and its
// contents stay intact until the `Gpu_Image` is released.
@(require_results)
d3d12_image_make :: proc(resource: ^d3d12.IResource) -> D3d12_Image {
	return {resource = com_clone(resource), state = {.COPY_SOURCE}}
}

d3d12_image_destroy :: proc(self: ^D3d12_Image) {
	com_release(&self.resource)
	if ready, waits := &self.ready.?; waits {
		com_release(&ready.fence)
	}
	self^ = {}
}

// Has the copies wait on the direct queue for `fence`, which the image takes a reference
// to, to reach `value`.
d3d12_image_wait_for :: proc(self: ^D3d12_Image, fence: ^d3d12.IFence, value: u64) {
	if ready, waits := &self.ready.?; waits {
		com_release(&ready.fence)
	}
	self.ready = D3d12_Ready{com_clone(fence), value}
}

// The image as a `Gpu_Image`. Takes ownership of `image`. Returns memory from `allocator`;
// free it with `support.arc_release`.
@(require_results)
d3d12_image_publish :: proc(image: D3d12_Image, allocator := context.allocator) -> ^mln_gfx.Gpu_Image {
	return mln_gfx.gpu_image_create(image, d3d12_image_destroy, allocator)
}
