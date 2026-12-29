package mln_engine

import "core:fmt"
import "core:strings"
import "core:sync"

// The next identity's number.
@(private = "file")
next_id: u64 = 1 // atomic

// A simple unique identifier.
//
// `simple_identity_make` takes the next value of a process-wide counter
// starting at 1, so an identity made later is greater. Never 0. Use
// `Maybe(Simple_Identity)` for an identity that may be absent.
Simple_Identity :: distinct u64

// Returns a new unique identity.
@(private, require_results)
simple_identity_make :: proc() -> Simple_Identity {
	id := sync.atomic_add_explicit(&next_id, 1, .Relaxed)
	return Simple_Identity(id if id != 0 else 1)
}

// Formats the identity as `{<id>}`.
simple_identity_format :: proc(b: ^strings.Builder, self: Simple_Identity) {
	fmt.sbprintf(b, "{{%d}}", self)
}
