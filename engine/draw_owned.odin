package mln_engine

import mln_gfx "mln:gfx"
import "mln:support"

// A counted handle of what other owners share, which bindings or geometry
// made of it hold: held for what it keeps, not read.
//
// Free it with `held_destroy`.
@(private)
Held :: union #no_nil {
	Store_Shared(Vertices_Key),
	Index_Buffer,
	// A buffer of default attribute values, which the context shares.
	^Buffer, // Strong.
	Shared_Gpu_Texture, // Strong.
}

// Another handle of what `self` holds.
@(private, require_results)
held_clone :: proc(self: ^Held) -> Held {
	switch &held in self {
	case Store_Shared(Vertices_Key):
		return store_shared_clone(&held)
	case Index_Buffer:
		return store_shared_clone(&held)
	case ^Buffer:
		return support.arc_clone(held)
	case Shared_Gpu_Texture:
		return support.arc_clone(held)
	}
	return {}
}

@(private)
held_destroy :: proc(self: ^Held) {
	switch &held in self {
	case Store_Shared(Vertices_Key):
		store_shared_destroy(&held)
	case Index_Buffer:
		store_shared_destroy(&held)
	case ^Buffer:
		support.arc_release(held)
	case Shared_Gpu_Texture:
		support.arc_release(held)
	}
	self^ = {}
}

// Bindings or geometry of the context's `Gpu`, which go to the context's
// release queue when this is destroyed. It holds what it was made of that
// others share, which goes after it; its owner destroys it no later than what
// it was made of that the owner owns.
//
// `T` is an id, one of `mln_gfx.Resource_Id`'s variants. Free it with
// `owned_destroy`; the zero value owns nothing.
@(private)
Owned :: struct($T: typeid) {
	id:    T,
	queue: ^Release_Queue, // Strong.
	_held: [dynamic]Held, // Owned.
}

// `id`, made of `held`, which goes to `queue_` when the result is destroyed.
// Takes ownership of `held`, and a reference of its own to `queue_`.
@(private, require_results)
owned_make :: proc(id: $T, held: [dynamic]Held, queue_: ^Release_Queue) -> Owned(T) {
	return {id = id, queue = support.arc_clone(queue_), _held = held}
}

// Pushes the id to the queue, then gives up the queue and what the id was made
// of, in that order.
@(private)
owned_destroy :: proc(self: ^Owned($T)) {
	if self.queue != nil {
		release_queue_push(self.queue, mln_gfx.Resource_Id(self.id))
		support.arc_release(self.queue)
	}
	support.destroy_list(&self._held, held_destroy)
	self^ = {}
}
