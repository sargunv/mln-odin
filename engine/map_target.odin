package mln_engine

import "core:sync"
import mln_style "mln:style"

// The ring state of a map's render target. The procs on `Map` that attach and
// draw to one are in map_target_2.odin.

@(private = "file")
ring_id_counter: u64 = 1 // atomic

@(private)
@(require_results)
next_ring_id :: proc() -> u64 {
	return sync.atomic_add_explicit(&ring_id_counter, 1, .Relaxed)
}

// Ring slot state owned by `Map` alongside its `Target_Session`.
@(private)
Attached_Target :: struct {
	session: Target_Session, // Owned.
	kind:    Target_Kind,
	id:      u64,
	ring:    Ring_State, // Owned.
}

// Whether `change` fits the attached target. nil is success; the error lives
// in temp memory. `change` is borrowed.
@(private)
@(require_results)
attached_target_check :: proc(self: ^Attached_Target, change: Target_Change) -> mln_style.Error {
	return target_kind_check(self.kind, change, ring_state_acquired_count(&self.ring) != 0)
}
