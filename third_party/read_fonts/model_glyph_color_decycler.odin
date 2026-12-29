package mln_third_party_read_fonts

// Cycle detection for depth first traversals of a graph.

// `.None` is success.
@(private)
Decycler_Error :: enum u8 {
	None,
	Depth_Limit_Exceeded,
	Cycle_Detected,
}

// Cycle detector for a depth first traversal of a graph.
//
// The graph is expected to have unique node identifiers, and the traversal is
// limited to a depth of `MAX_RECURSION_DEPTH`.
//
// Based on `hb_decycler_t` in HarfBuzz
// (<https://github.com/harfbuzz/harfbuzz/blob/a2ea5d28cb5387f4de2049802474b817be15ad5b/src/hb-decycler.hh>),
// an extension of Floyd's tortoise and hare algorithm
// (<https://en.wikipedia.org/wiki/Cycle_detection#Floyd's_tortoise_and_hare>)
// to depth first traversals.
//
// Unlike HarfBuzz, which supports traversals of any depth with a linked
// list on the stack, this stores the chain in a fixed array indexed by
// depth. This imposes the depth limit, which is also needed to prevent
// stack overflow.
//
// The zero value is a decycler at depth zero.
@(private)
Decycler :: struct {
	node_ids: [MAX_RECURSION_DEPTH]int,
	depth:    int,
}

// Enters the node uniquely identified by `node_id`.
//
// Returns an error if a cycle is detected or the depth limit is reached.
// Otherwise, increases the depth and returns a guard; the depth decreases again
// when the scope of the call ends.
//
// The guard uses the decycler, so a recursive traversal can
// pass `guard.decycler` down to check child nodes.
@(private, deferred_in_out = decycler_leave)
decycler_enter :: proc(self: ^Decycler, node_id: int) -> (guard: Decycler_Guard, err: Decycler_Error) {
	if self.depth >= MAX_RECURSION_DEPTH {
		return {}, .Depth_Limit_Exceeded
	}
	if self.depth != 0 && self.node_ids[self.depth / 2] == node_id {
		return {}, .Cycle_Detected
	}
	self.node_ids[self.depth] = node_id
	self.depth += 1
	return {decycler = self}, .None
}

@(private)
Decycler_Guard :: struct {
	using decycler: ^Decycler, // Borrowed: valid until the scope that entered the node ends.
}

// Leaves the node that `decycler_enter` entered, as its caller's scope ends.
// Does nothing when entering failed.
@(private)
decycler_leave :: proc(_: ^Decycler, _: int, guard: Decycler_Guard, err: Decycler_Error) {
	if err == .None {
		guard.decycler.depth -= 1
	}
}
