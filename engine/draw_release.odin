package mln_engine

import mln_gfx "mln:gfx"
import "mln:support"

// The renderer's release queue: what it let go of on its backend's `Gpu`,
// which the context destroys in a batch, each resource after what was made
// of it.

// Something the renderer let go of. A plain value that owns nothing.
@(private)
Draw_Release :: union #no_nil {
	// A store entry whose last handle dropped, which the context takes out
	// of its store.
	Store_Key,
	// A buffer, of a usage and the bytes it takes, which the rendering
	// stats count until the context destroys it.
	Draw_Release_Buffer,
	// A texture of the bytes it takes, which the rendering stats count
	// until the context destroys it.
	Draw_Release_Texture,
	// Any other resource of the backend's `Gpu`: bindings, geometry, an
	// attachment, or one of the context's samplers, pipelines and shaders.
	mln_gfx.Resource_Id,
}

@(private)
Draw_Release_Buffer :: struct {
	buffer: mln_gfx.Buffer_Id,
	usage:  mln_gfx.Buffer_Usage,
	size:   int,
}

@(private)
Draw_Release_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	size:    int,
}

// The queue that handles and owned resources go to when they are destroyed. The
// context's device owns it, and each handle and owned resource holds it to push
// itself.
//
// Make a shared one with `support.arc_create(release_queue_default(allocator),
// release_queue_destroy, allocator)`. Used by one thread.
@(private)
Release_Queue :: struct {
	using arc: support.Arc,
	releases:  [dynamic]Draw_Release, // Owned.
}

// An empty queue, which grows in memory from `allocator`. Free it with
// `release_queue_destroy`.
@(private, require_results)
release_queue_default :: proc(allocator := context.allocator) -> Release_Queue {
	return {releases = make([dynamic]Draw_Release, allocator)}
}

// Frees the queue's storage. What it still holds goes with the `Gpu`. Leaves
// the zero value but for `arc`.
@(private)
release_queue_destroy :: proc(self: ^Release_Queue) {
	delete(self.releases)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(private)
release_queue_push :: proc(self: ^Release_Queue, release: Draw_Release) {
	append(&self.releases, release)
}

// Moves what was released so far into `into`, which is empty, and keeps
// its storage for what comes next.
@(private)
release_queue_take_into :: proc(self: ^Release_Queue, into: ^[dynamic]Draw_Release) {
	assert(len(into) == 0, "a batch left undrained") // The caller drains each batch.
	self.releases, into^ = into^, self.releases
}

// When the context destroys `resource` in a batch: bindings and geometry
// before the buffers and textures they were made of, and the samplers,
// pipelines and shaders that last for the renderer's life after them.
//
// Takes `resource` by value, as the key proc of `support.sort_unstable_by_key`
// does.
@(private, require_results)
destroy_order :: proc(resource: mln_gfx.Resource_Id) -> u8 {
	switch _ in resource {
	case mln_gfx.Bindings_Id, mln_gfx.Geometry_Id, mln_gfx.Readback_Id:
		return 0
	case mln_gfx.Buffer_Id, mln_gfx.Texture_Id:
		return 1
	case mln_gfx.Pipeline_Id:
		return 2
	case mln_gfx.Sampler_Id:
		return 3
	case mln_gfx.Shader_Id:
		return 4
	}
	return 0
}
