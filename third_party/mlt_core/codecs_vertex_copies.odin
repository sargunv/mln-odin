package mln_third_party_mlt_core

// Vertex copies: runs of vertices written as a walk over earlier decoded vertices, forwards or backwards.
//
// Each op is the varints `gap`, `dist << 1 | backward` and `len - 1`.

// One copy: `len` vertices from `dst` on, read from `dst - dist` on.
@(private = "file")
Copy_Op :: struct {
	dst:      int,
	len:      int,
	dist:     int,
	// Whether the source steps backwards.
	backward: bool,
}

// The source vertex after `s`, stepping within `ring` with wrap-around, or flat without.
@(private = "file")
step :: #force_inline proc(s: int, backward: bool, ring: Maybe([2]int)) -> (next: int, ok: bool) {
	if bounds, in_ring := ring.?; in_ring {
		start, end := bounds[0], bounds[1]
		if backward {
			return end - 1 if s == start else s - 1, true
		}
		return start if s + 1 == end else s + 1, true
	}
	if backward {
		return s - 1, s > 0
	}
	return s + 1, true
}

@(private = "file")
parse_op :: proc(ops: []u8, end: int, vertex_count: int) -> (rest: []u8, op: Copy_Op, err: Mlt_Error) {
	gap, source, last: u32
	rest, gap = parse_varint(u32, ops) or_return
	rest, source = parse_varint(u32, rest) or_return
	rest, last = parse_varint(u32, rest) or_return
	dst := end + int(gap)
	length := int(last) + 1
	if dst + length > vertex_count {
		return nil, {}, Mlt_Error_Malformed_Predicted_Vertices("copy past the last vertex")
	}
	distance := int(source >> 1)
	backward := source & 1 == 1
	if distance == 0 || distance > dst {
		return nil, {}, Mlt_Error_Malformed_Predicted_Vertices("copy source out of range")
	}
	if length == 1 && backward {
		return nil, {}, Mlt_Error_Malformed_Predicted_Vertices("a one-vertex copy has a direction")
	}
	return rest, Copy_Op{dst = dst, len = length, dist = distance, backward = backward}, nil
}

// How many of `pairs`, sorted by their first element, start at or before `at`.
@(private)
pairs_starting_by :: proc(pairs: [][2]int, at: int) -> int {
	low, high := 0, len(pairs)
	for low < high {
		mid := low + (high - low) / 2
		if pairs[mid][0] <= at {
			low = mid + 1
		} else {
			high = mid
		}
	}
	return low
}

// Replays copy ops while the vertices are decoded in order.
//
// Free with `copier_destroy`.
@(private)
Copier :: struct {
	// Borrowed: valid until the tile bytes are freed.
	ops:          []u8,
	vertex_count: int,
	// The start and end of every non-empty ring, in order. Owned.
	rings:        [dynamic][2]int,
	// The first vertex of the pending op, or `max(int)` when none is left.
	next:         int,
	pending:      Copy_Op,
	remaining:    int,
	src:          int,
	backward:     bool,
	ring:         Maybe([2]int),
}

// A copier over `ops` for `vertex_count` vertices in `runs`.
//
// Free with `copier_destroy`.
@(private)
copier_make :: proc(
	ops: []u8,
	runs: []Vertex_Run,
	vertex_count: int,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	copier: Copier,
	err: Mlt_Error,
) {
	copier = Copier {
		ops          = ops,
		vertex_count = vertex_count,
		next         = max(int),
	}
	defer if err != nil {
		copier_destroy(&copier)
	}
	if len(ops) != 0 {
		count := 0
		for run in runs {
			count += int(run.kind == .Ring && run.len > 0)
		}
		copier.rings = decoder_alloc([2]int, dec, count, allocator) or_return
		for run in runs {
			if run.kind == .Ring && run.len > 0 {
				append(&copier.rings, [2]int{int(run.start), int(run.start) + int(run.len)})
			}
		}
	}
	copier_read_next(&copier, 0) or_return
	return copier, nil
}

@(private)
copier_destroy :: proc(self: ^Copier) {
	delete(self.rings)
	self^ = {}
}

@(private = "file")
copier_read_next :: proc(self: ^Copier, end: int) -> Mlt_Error {
	if len(self.ops) == 0 {
		self.next = max(int)
		return nil
	}
	rest, op := parse_op(self.ops, end, self.vertex_count) or_return
	self.ops = rest
	self.next = op.dst
	self.pending = op
	return nil
}

// Whether an op writes a vertex before `end` from the next vertex on.
@(private)
copier_copies_before :: #force_inline proc(self: ^Copier, end: int) -> bool {
	return self.remaining > 0 || self.next < end
}

// Writes the vertices of `vertices` from `i` on that one op covers and returns how many.
@(private)
copier_copies :: proc(self: ^Copier, i: int, vertices: []$T) -> (count: int, err: Mlt_Error) {
	if self.remaining == 0 {
		if i != self.next {
			return 0, nil
		}
		copier_start(self, i) or_return
	}
	count = min(self.remaining, len(vertices) - i)
	for at in i ..< i + count {
		s := self.src
		if s >= at {
			return 0, Mlt_Error_Malformed_Predicted_Vertices("copy reads a vertex not yet decoded")
		}
		vertices[at] = vertices[s]
		self.remaining -= 1
		if self.remaining > 0 {
			next, ok := step(s, self.backward, self.ring)
			if !ok {
				return 0, Mlt_Error_Malformed_Predicted_Vertices("copy source out of range")
			}
			self.src = next
		}
	}
	return count, nil
}

// Begin the pending op, whose first vertex is `i`.
@(private = "file")
copier_start :: proc(self: ^Copier, i: int) -> Mlt_Error {
	op := self.pending
	src := i - op.dist
	self.ring = nil
	if at := pairs_starting_by(self.rings[:], src); at > 0 && src < self.rings[at - 1][1] {
		self.ring = self.rings[at - 1]
	}
	self.src = src
	self.backward = op.backward
	self.remaining = op.len
	return copier_read_next(self, op.dst + op.len)
}
