// Package earcut triangulates polygons with holes by ear clipping. It follows
// the earcut crate 0.4.13 (ISC, MIT or Apache-2.0), which comes from
// https://github.com/mapbox/earcut, and gives the same triangles in the same
// order (testdata/README.md).
//
//     e := earcut_make()
//     defer earcut_destroy(&e)
//     triangles := make([dynamic]u32)
//     defer delete(triangles)
//     earcut_earcut(&e, {{0, 0}, {10, 0}, {10, 10}, {0, 10}}, nil, &triangles)
//
// Nodes live in one `[dynamic]Node` and name each other by their index in it.
package mln_third_party_earcut

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:slice"
import "mln:support"

// The index of a node in `nodes`. Index 0 is the dummy node, so 0 stands for no
// node.
@(private = "file")
Node_Offset :: distinct u32

// The largest node index `earcut_run` allows.
@(private = "file")
NODE_INDEX_MAX :: int(max(u32)) / size_of(Node)

// The offset of the node at `index`, appended next. `earcut_run` refuses inputs
// that could need more than `NODE_INDEX_MAX` nodes before it makes any.
@(private = "file")
node_offset :: proc(index: int) -> Node_Offset {
	assert(index > 0 && index <= NODE_INDEX_MAX)
	return Node_Offset(index)
}

@(private = "file")
STEINER_BIT :: u32(1) << 31
@(private = "file")
INDEX_MASK :: ~STEINER_BIT

@(private = "file")
Node :: struct {
	// vertex index in coordinates array (lower 31 bits) + steiner flag (bit 31)
	i_steiner: u32,
	// hole block id during hole elimination; reflex index slot during ear clipping
	z:         i32,
	// vertex coordinates
	xy:        [2]f64,
	// previous vertex nodes in a polygon ring
	prev_i:    Node_Offset,
	// next vertex nodes in a polygon ring
	next_i:    Node_Offset,
}

// `NODE_INDEX_MAX` divides by it.
#assert(size_of(Node) == 32)

@(private = "file")
REFLEX_BLOCK_SHIFT :: 4
@(private = "file")
REFLEX_BLOCK_SIZE :: 1 << REFLEX_BLOCK_SHIFT
// The `z` of a node that the reflex index doesn't hold.
@(private = "file")
NOT_IN_REFLEX_INDEX :: i32(-1)
// The `z` of a node in the reflex index's `non_finite`.
@(private = "file")
IN_NON_FINITE :: min(i32)

// Bit k for each of the first `len_` of a block's coordinates that lies in the
// box. It compares the whole block, which the compiler can do several at a time.
@(private = "file")
bbox_mask :: #force_inline proc "contextless" (coords: ^[REFLEX_BLOCK_SIZE][2]f64, bbox: [4]f64, len_: u32) -> u32 {
	mask: u32
	for xy, k in coords {
		inside := u32(xy[0] >= bbox[0]) & u32(xy[0] <= bbox[2]) & u32(xy[1] >= bbox[1]) & u32(xy[1] <= bbox[3])
		mask |= inside << u32(k)
	}
	return mask & (1 << len_ - 1)
}

// The `z` of the node at `idx` of the overflow list.
@(private = "file")
overflow_tag :: #force_inline proc "contextless" (idx: int) -> i32 {
	return -i32(idx) - 2
}

@(private = "file")
overflow_idx :: #force_inline proc "contextless" (z: i32) -> int {
	return int(-z - 2)
}

@(private = "file")
Reflex_Block :: struct {
	min_z: i32,
	len:   u32,
	bbox:  [4]f64,
}

// Z-order sorted flat block index of reflex (and collinear) vertices.
//
// Only reflex/collinear vertices can block a convex ear. Packing them in
// contiguous 16-vertex blocks with per-block 2D bounding boxes avoids both
// pointer chasing through `Node` and scanning blocks whose 2D bbox does not
// intersect the candidate ear triangle (even when the triangle straddles a
// z-order quadtree boundary).
@(private = "file")
Reflex_Block_Index :: struct {
	// Per-block maximum z-order value (monotonically non-decreasing for binary search).
	block_max_z:     [dynamic]i32, // Owned.
	// Per-block metadata (min_z, live count, conservative 2D bbox).
	blocks:          [dynamic]Reflex_Block, // Owned.
	// Flat coordinates packed in `REFLEX_BLOCK_SIZE`-element strides per block.
	coords:          [dynamic][2]f64, // Owned.
	// Parallel node offsets (only read when a coordinate passes the triangle test).
	node_offs:       [dynamic]Node_Offset, // Owned.
	// Rare fallback list for convex vertices that become reflex after clipping
	// (e.g. near bridges or self-intersections), maintained with O(1) swap-remove.
	overflow_coords: [dynamic][2]f64, // Owned.
	overflow_offs:   [dynamic]Node_Offset, // Owned.
	overflow_bbox:   [4]f64,
	// Non-finite vertices (checked directly without bbox filtering).
	non_finite:      [dynamic]Node_Offset, // Owned.
	// Total live reflex vertices across blocks + overflow + non_finite.
	live_count:      int,
}

// Returns memory from `allocator`; free with `reflex_index_destroy`.
@(private = "file")
reflex_index_make :: proc(allocator: runtime.Allocator) -> Reflex_Block_Index {
	return {
		block_max_z = make([dynamic]i32, allocator),
		blocks = make([dynamic]Reflex_Block, allocator),
		coords = make([dynamic][2]f64, allocator),
		node_offs = make([dynamic]Node_Offset, allocator),
		overflow_coords = make([dynamic][2]f64, allocator),
		overflow_offs = make([dynamic]Node_Offset, allocator),
		overflow_bbox = EMPTY_BBOX,
		non_finite = make([dynamic]Node_Offset, allocator),
	}
}

@(private = "file")
reflex_index_destroy :: proc(r: ^Reflex_Block_Index) {
	delete(r.block_max_z)
	delete(r.blocks)
	delete(r.coords)
	delete(r.node_offs)
	delete(r.overflow_coords)
	delete(r.overflow_offs)
	delete(r.non_finite)
	r^ = {}
}

// Builds a flat (unsorted) reflex list for small/medium unhashed rings, and
// clears the witness of every node of the ring. Returns true if the ring has no
// reflex/collinear vertices (strictly convex).
@(private = "file")
reflex_index_build_flat :: proc(
	r: ^Reflex_Block_Index,
	nodes: []Node,
	start_i: Node_Offset,
	witnesses: ^[dynamic]Node_Offset,
) -> (
	convex: bool,
) {
	clear(&r.coords)
	clear(&r.node_offs)
	clear(&r.non_finite)
	r.live_count = 0

	if len(witnesses) < len(nodes) {
		resize(witnesses, len(nodes))
	}

	p_i := start_i
	for {
		witnesses[p_i] = 0
		p := &nodes[p_i]
		if area(&nodes[p.prev_i], p, &nodes[p.next_i]) < 0 {
			p.z = NOT_IN_REFLEX_INDEX
		} else {
			reflex_index_push_flat(r, nodes, p_i)
		}
		p_i = p.next_i
		if p_i == start_i {
			break
		}
	}

	return r.live_count == 0
}

@(private = "file")
reflex_index_remove_flat :: proc(r: ^Reflex_Block_Index, nodes: []Node, p_i: Node_Offset) {
	z := nodes[p_i].z
	if z < 0 {
		return
	}
	last := len(r.coords) - 1
	unordered_remove(&r.coords, int(z))
	unordered_remove(&r.node_offs, int(z))
	if int(z) != last {
		nodes[r.node_offs[z]].z = z
	}
	nodes[p_i].z = NOT_IN_REFLEX_INDEX
	r.live_count -= 1
}

@(private = "file")
reflex_index_push_flat :: proc(r: ^Reflex_Block_Index, nodes: []Node, p_i: Node_Offset) {
	p := &nodes[p_i]
	if is_finite(p.xy) {
		p.z = i32(len(r.coords))
		append(&r.coords, p.xy)
		append(&r.node_offs, p_i)
	} else {
		p.z = IN_NON_FINITE
		append(&r.non_finite, p_i)
	}
	r.live_count += 1
}

// Whether no vertex of the flat list blocks the ear `a`, `b`, `c_`: 0, or the
// first that does.
@(private = "file")
reflex_index_find_blocker_flat :: proc(r: ^Reflex_Block_Index, nodes: []Node, a, b, c_: ^Node) -> Node_Offset {
	a_xy, b_xy, c_xy := a.xy, b.xy, c_.xy
	bbox := triangle_bbox(a_xy, b_xy, c_xy)

	for xy, slot in r.coords {
		if u8(xy[0] >= bbox[0]) & u8(xy[0] <= bbox[2]) & u8(xy[1] >= bbox[1]) & u8(xy[1] <= bbox[3]) != 0 &&
		   point_in_triangle_except_first(a_xy, b_xy, c_xy, xy) {
			n_i := r.node_offs[slot]
			if blocks_ear(nodes, &nodes[n_i], c_) {
				return n_i
			}
		}
	}

	return reflex_index_find_non_finite_blocker(r, nodes, a_xy, b_xy, c_xy, c_)
}

// `reflex_index_find_blocker` among the vertices that aren't finite.
@(private = "file")
reflex_index_find_non_finite_blocker :: proc(
	r: ^Reflex_Block_Index,
	nodes: []Node,
	a_xy, b_xy, c_xy: [2]f64,
	c_: ^Node,
) -> Node_Offset {
	for n_i in r.non_finite {
		n := &nodes[n_i]
		if nodes[n.prev_i].next_i == n_i &&
		   point_in_triangle_except_first(a_xy, b_xy, c_xy, n.xy) &&
		   blocks_ear(nodes, n, c_) {
			return n_i
		}
	}
	return 0
}

// Whether the vertex `n` of an ear's triangle blocks it: it is reflex, and not
// the ear's third vertex `c_`.
@(private = "file")
blocks_ear :: #force_inline proc(nodes: []Node, n, c_: ^Node) -> bool {
	return n != c_ && area(&nodes[n.prev_i], n, &nodes[n.next_i]) >= 0
}

@(private = "file")
reflex_index_push_overflow :: proc(r: ^Reflex_Block_Index, nodes: []Node, p_i: Node_Offset, frame: Z_Frame) {
	p := &nodes[p_i]
	xy := p.xy
	r.live_count += 1
	if !is_finite(xy) {
		p.z = IN_NON_FINITE
		append(&r.non_finite, p_i)
		return
	}
	// Try inserting directly into the z-order block where this vertex
	// belongs if that block has a free slot. Both `min_z` and
	// `block_max_z` remain monotonically non-decreasing.
	if len(r.blocks) != 0 {
		z := z_order(xy, frame)
		blk := min(first_block_reaching(r.block_max_z[:], z), len(r.blocks) - 1)
		block := &r.blocks[blk]
		if block.len < REFLEX_BLOCK_SIZE {
			slot := blk << REFLEX_BLOCK_SHIFT | int(block.len)
			r.coords[slot] = xy
			r.node_offs[slot] = p_i
			block.len += 1
			block.min_z = min(block.min_z, z)
			r.block_max_z[blk] = max(r.block_max_z[blk], z)
			union_bbox(&block.bbox, xy.xyxy)
			p.z = i32(slot)
			return
		}
	}
	p.z = overflow_tag(len(r.overflow_offs))
	append(&r.overflow_coords, xy)
	append(&r.overflow_offs, p_i)
	union_bbox(&r.overflow_bbox, xy.xyxy)
}

// The first block whose maximum z is not less than `z`; their number for none.
@(private = "file")
first_block_reaching :: proc(block_max_z: []i32, z: i32) -> int {
	lo, hi := 0, len(block_max_z)
	for lo < hi {
		mid := (lo + hi) / 2
		if block_max_z[mid] < z {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// Builds the index from the ring starting at `start_i`, and clears the witness
// of every node of the ring. Returns true if the ring has no reflex/collinear
// vertices (i.e. is strictly convex).
@(private = "file")
reflex_index_build :: proc(
	r: ^Reflex_Block_Index,
	nodes: []Node,
	start_i: Node_Offset,
	frame: Z_Frame,
	order: ^[dynamic]Earcut_Sort_Queue,
	scratch: ^[dynamic]Earcut_Sort_Queue,
	witnesses: ^[dynamic]Node_Offset,
) -> (
	convex: bool,
) {
	clear(order)
	clear(&r.block_max_z)
	clear(&r.blocks)
	clear(&r.coords)
	clear(&r.node_offs)
	clear(&r.overflow_coords)
	clear(&r.overflow_offs)
	r.overflow_bbox = EMPTY_BBOX
	clear(&r.non_finite)
	r.live_count = 0

	if len(witnesses) < len(nodes) {
		resize(witnesses, len(nodes))
	}

	p_i := start_i
	for {
		witnesses[p_i] = 0
		p := &nodes[p_i]
		if area(&nodes[p.prev_i], p, &nodes[p.next_i]) < 0 {
			p.z = NOT_IN_REFLEX_INDEX
		} else if is_finite(p.xy) {
			append(order, Earcut_Sort_Queue{z_order(p.xy, frame), p_i})
		} else {
			p.z = IN_NON_FINITE
			append(&r.non_finite, p_i)
		}
		p_i = p.next_i
		if p_i == start_i {
			break
		}
	}

	r.live_count = len(order) + len(r.non_finite)
	if r.live_count == 0 {
		return true
	}
	if len(order) == 0 {
		return false
	}

	sort_by_z(order[:], scratch)

	n_blocks := div_ceil(len(order), REFLEX_BLOCK_SIZE)
	reserve(&r.block_max_z, n_blocks)
	reserve(&r.blocks, n_blocks)
	resize(&r.coords, n_blocks << REFLEX_BLOCK_SHIFT)
	resize(&r.node_offs, n_blocks << REFLEX_BLOCK_SHIFT)

	for blk in 0 ..< n_blocks {
		base := blk << REFLEX_BLOCK_SHIFT
		chunk := order[base:min(base + REFLEX_BLOCK_SIZE, len(order))]
		bbox := EMPTY_BBOX
		for entry, k in chunk {
			slot := base | k
			n := &nodes[entry.node]
			n.z = i32(slot)
			r.coords[slot] = n.xy
			r.node_offs[slot] = entry.node
			union_bbox(&bbox, n.xy.xyxy)
		}
		append(&r.block_max_z, chunk[len(chunk) - 1].z)
		append(&r.blocks, Reflex_Block{min_z = chunk[0].z, len = u32(len(chunk)), bbox = bbox})
	}

	return false
}

// Removes `p_i` from its reflex block or overflow list in O(1) via swap-remove.
@(private = "file")
reflex_index_remove :: proc(r: ^Reflex_Block_Index, nodes: []Node, p_i: Node_Offset) {
	z := nodes[p_i].z
	if z >= 0 {
		slot := int(z)
		blk := slot >> REFLEX_BLOCK_SHIFT
		block := &r.blocks[blk]
		block.len -= 1
		last_slot := blk << REFLEX_BLOCK_SHIFT | int(block.len)
		if slot != last_slot {
			r.coords[slot] = r.coords[last_slot]
			moved := r.node_offs[last_slot]
			r.node_offs[slot] = moved
			nodes[moved].z = z
		}
		if block.len == 0 {
			block.bbox = EMPTY_BBOX
		}
	} else if z != NOT_IN_REFLEX_INDEX && z != IN_NON_FINITE {
		idx := overflow_idx(z)
		last_idx := len(r.overflow_offs) - 1
		unordered_remove(&r.overflow_coords, idx)
		unordered_remove(&r.overflow_offs, idx)
		if idx != last_idx {
			nodes[r.overflow_offs[idx]].z = z
		}
		if len(r.overflow_offs) == 0 {
			r.overflow_bbox = EMPTY_BBOX
		}
	} else {
		return
	}
	nodes[p_i].z = NOT_IN_REFLEX_INDEX
	r.live_count -= 1
}

// Whether no reflex vertex blocks the ear `a`, `b`, `c_`: 0, or one that does.
@(private = "file")
reflex_index_find_blocker :: proc(
	r: ^Reflex_Block_Index,
	nodes: []Node,
	a, b, c_: ^Node,
	frame: Z_Frame,
) -> Node_Offset {
	a_xy, b_xy, c_xy := a.xy, b.xy, c_.xy
	bbox := triangle_bbox(a_xy, b_xy, c_xy)

	if len(r.blocks) != 0 {
		start_blk := 0
		max_z := max(i32)
		if len(r.blocks) > 1 {
			max_z = z_order(bbox.zw, frame)
			start_blk = first_block_reaching(r.block_max_z[:], z_order(bbox.xy, frame))
		}
		for &block, offset in r.blocks[start_blk:] {
			if block.min_z > max_z {
				break
			}
			if !bboxes_touch(block.bbox, bbox) {
				continue
			}
			base := (start_blk + offset) << REFLEX_BLOCK_SHIFT
			coords := (^[REFLEX_BLOCK_SIZE][2]f64)(raw_data(r.coords[base:][:REFLEX_BLOCK_SIZE]))
			mask := bbox_mask(coords, bbox, block.len)
			for mask != 0 {
				k := intrinsics.count_trailing_zeros(mask)
				mask &= mask - 1
				if point_in_triangle_except_first(a_xy, b_xy, c_xy, coords[k]) {
					n_i := r.node_offs[base + int(k)]
					if blocks_ear(nodes, &nodes[n_i], c_) {
						return n_i
					}
				}
			}
		}
	}

	if len(r.overflow_offs) != 0 && bboxes_touch(r.overflow_bbox, bbox) {
		for xy, idx in r.overflow_coords {
			if xy[0] >= bbox[0] &&
			   xy[0] <= bbox[2] &&
			   xy[1] >= bbox[1] &&
			   xy[1] <= bbox[3] &&
			   point_in_triangle_except_first(a_xy, b_xy, c_xy, xy) {
				n_i := r.overflow_offs[idx]
				if blocks_ear(nodes, &nodes[n_i], c_) {
					return n_i
				}
			}
		}
	}

	return reflex_index_find_non_finite_blocker(r, nodes, a_xy, b_xy, c_xy, c_)
}

// The part of the reflex index's use that the ring's length decides.
@(private = "file")
Reflex_Mode :: enum {
	// No index: `is_ear` walks the ring (tiny rings).
	None,
	// A flat list (medium rings).
	Flat,
	// The z-order blocks (large rings).
	Blocks,
}

// The reflex index of the ring that is cut, for the procedures that change the
// ring.
@(private = "file")
Reflex :: struct {
	index: ^Reflex_Block_Index, // Borrowed: valid until the ring is cut.
	mode:  Reflex_Mode,
	frame: Z_Frame,
}

// Takes a node out of the index before it leaves the ring.
@(private = "file")
reflex_remove :: #force_inline proc(r: ^Reflex, nodes: []Node, p_i: Node_Offset) {
	if r.mode == .Blocks {
		reflex_index_remove(r.index, nodes, p_i)
	} else {
		reflex_index_remove_flat(r.index, nodes, p_i)
	}
}

// Updates the reflex status of a node, whose area is now `p_area`, after a ring
// neighbor changed.
@(private = "file")
reflex_update_vertex :: #force_inline proc(r: ^Reflex, nodes: []Node, p_i: Node_Offset, p_area: f64) {
	if p_area < 0 {
		if nodes[p_i].z != NOT_IN_REFLEX_INDEX {
			reflex_remove(r, nodes, p_i)
		}
	} else if nodes[p_i].z == NOT_IN_REFLEX_INDEX {
		if r.mode == .Blocks {
			reflex_index_push_overflow(r.index, nodes, p_i, r.frame)
		} else {
			reflex_index_push_flat(r.index, nodes, p_i)
		}
	}
}

// Refreshes a live node's reflex status from its current ring neighbors.
@(private = "file")
reflex_refresh_vertex :: proc(r: ^Reflex, nodes: []Node, p_i: Node_Offset) {
	p := &nodes[p_i]
	reflex_update_vertex(r, nodes, p_i, area(&nodes[p.prev_i], p, &nodes[p.next_i]))
}

// The corners of the box around a triangle: minimum x and y, maximum x and y.
@(private = "file")
triangle_bbox :: #force_inline proc "contextless" (a, b, c_: [2]f64) -> [4]f64 {
	return {
		min(a[0], min(b[0], c_[0])),
		min(a[1], min(b[1], c_[1])),
		max(a[0], max(b[0], c_[0])),
		max(a[1], max(b[1], c_[1])),
	}
}

@(private = "file")
bboxes_touch :: #force_inline proc "contextless" (a, b: [4]f64) -> bool {
	return u8(a[2] >= b[0]) & u8(a[0] <= b[2]) & u8(a[3] >= b[1]) & u8(a[1] <= b[3]) != 0
}

@(private = "file")
is_finite :: #force_inline proc "contextless" (xy: [2]f64) -> bool {
	return abs(xy[0]) < math.INF_F64 && abs(xy[1]) < math.INF_F64
}

@(private = "file")
HOLE_BLOCK_SIZE :: 16
// For a few short rings, index construction costs more than direct traversal.
// Limit both dimensions: even short inputs can have many holes to bridge.
@(private = "file")
DIRECT_BRIDGE_MAX_VERTICES :: 4 * HOLE_BLOCK_SIZE
@(private = "file")
DIRECT_BRIDGE_MAX_HOLES :: 4
// Member slots per chunk, and how many blocks a freshly filled chunk takes, which
// leaves room for merged holes to be inserted without splitting right away.
@(private = "file")
CHUNK_CAPACITY :: 32
@(private = "file")
CHUNK_FILL :: 16

// The bbox of nothing.
@(private = "file")
EMPTY_BBOX :: [4]f64{math.INF_F64, math.INF_F64, math.NEG_INF_F64, math.NEG_INF_F64}

// Bounding-box blocks used while holes are merged into the outer ring.
//
// Every indexed node records its owning block in `z`, and a block is the run
// of consecutive ring nodes carrying its id, starting at its head. Walking a
// block therefore stops as soon as the ring leaves it, so a hole spliced into
// the middle of an older block is never re-walked through that block.
//
// Blocks are grouped into chunks of consecutive blocks with a combined bbox, so
// a bridge search can skip a whole chunk at once. Chunks are listed in ring
// order (`chunk_order`) and keep their blocks in ring order, so scanning visits
// edges in the same order as walking the merged ring from the outer ring's
// head; this keeps tie-breaking in `find_hole_bridge` identical to an
// unindexed scan. All storage is flat and reused across triangulations.
@(private = "file")
Hole_Block_Index :: struct {
	// per block: bbox of its edges, first node, and the chunk holding it
	bboxes:        [dynamic][4]f64, // Owned.
	heads:         [dynamic]Node_Offset, // Owned.
	block_chunks:  [dynamic]u32, // Owned.
	// per chunk: combined bbox, member count, and `CHUNK_CAPACITY` member slots;
	// the slots are kept across triangulations and only read up to the member count
	chunk_bboxes:  [dynamic][4]f64, // Owned.
	chunk_lens:    [dynamic]u32, // Owned.
	chunk_members: [dynamic]u32, // Owned.
	// chunks in ring order
	chunk_order:   [dynamic]u32, // Owned.
	// blocks waiting to be placed by `insert_after`
	pending:       [dynamic]u32, // Owned.
}

@(private = "file")
union_bbox :: proc(bbox: ^[4]f64, other: [4]f64) {
	bbox[0] = min(bbox[0], other[0])
	bbox[1] = min(bbox[1], other[1])
	bbox[2] = max(bbox[2], other[2])
	bbox[3] = max(bbox[3], other[3])
}

// Returns memory from `allocator`; free with `hole_block_index_destroy`.
@(private = "file")
hole_block_index_make :: proc(allocator: runtime.Allocator) -> Hole_Block_Index {
	return {
		bboxes = make([dynamic][4]f64, allocator),
		heads = make([dynamic]Node_Offset, allocator),
		block_chunks = make([dynamic]u32, allocator),
		chunk_bboxes = make([dynamic][4]f64, allocator),
		chunk_lens = make([dynamic]u32, allocator),
		chunk_members = make([dynamic]u32, allocator),
		chunk_order = make([dynamic]u32, allocator),
		pending = make([dynamic]u32, allocator),
	}
}

@(private = "file")
hole_block_index_destroy :: proc(h: ^Hole_Block_Index) {
	delete(h.bboxes)
	delete(h.heads)
	delete(h.block_chunks)
	delete(h.chunk_bboxes)
	delete(h.chunk_lens)
	delete(h.chunk_members)
	delete(h.chunk_order)
	delete(h.pending)
	h^ = {}
}

@(private = "file")
hole_block_index_reset :: proc(h: ^Hole_Block_Index, max_nodes: int, num_holes: int) {
	clear(&h.bboxes)
	clear(&h.heads)
	clear(&h.block_chunks)
	clear(&h.chunk_bboxes)
	clear(&h.chunk_lens)
	clear(&h.chunk_order)

	indexed_nodes := intrinsics.saturating_add(max_nodes, intrinsics.saturating_add(num_holes, num_holes))
	// one partial block per indexed segment, plus one detached tail per merge
	max_blocks := intrinsics.saturating_add(
		intrinsics.saturating_add(
			div_ceil(indexed_nodes, HOLE_BLOCK_SIZE),
			intrinsics.saturating_add(num_holes, num_holes),
		),
		2,
	)
	reserve(&h.bboxes, len(h.bboxes) + max_blocks)
	reserve(&h.heads, len(h.heads) + max_blocks)
	reserve(&h.block_chunks, len(h.block_chunks) + max_blocks)
}

// Index the ring run `head..stop`; `head == stop` means the whole ring.
// Returns the last new block; the caller places the new blocks in chunks.
@(private = "file")
hole_block_index_segment :: proc(
	h: ^Hole_Block_Index,
	nodes: []Node,
	head_i: Node_Offset,
	stop_i: Node_Offset,
) -> int {
	p_i := head_i
	for {
		block := len(h.bboxes)
		append(&h.heads, p_i)
		append(&h.block_chunks, max(u32))

		bbox := EMPTY_BBOX
		count := 0

		for {
			p := &nodes[p_i]
			// Fits: the node bound `earcut_run` checks keeps the block count
			// far below max(i32).
			p.z = i32(block)
			union_bbox(&bbox, p.xy.xyxy)
			union_bbox(&bbox, nodes[p.next_i].xy.xyxy)

			p_i = p.next_i
			count += 1
			if count == HOLE_BLOCK_SIZE || p_i == stop_i {
				break
			}
		}

		append(&h.bboxes, bbox)
		if p_i == stop_i {
			return block
		}
	}
}

@(private = "file")
hole_block_index_outer :: proc(h: ^Hole_Block_Index, nodes: []Node, outer_i: Node_Offset) {
	last := hole_block_index_segment(h, nodes, outer_i, outer_i)
	for block in 0 ..= last {
		if block % CHUNK_FILL == 0 {
			chunk := hole_block_index_add_chunk(h)
			append(&h.chunk_order, u32(chunk))
		}
		hole_block_index_push_member(h, len(h.chunk_lens) - 1, u32(block))
	}
}

// Index a hole just merged at `bridge` (the ring run `bridge..stop`) and place its
// blocks right after the block that owned `bridge`, where the hole now sits in the ring.
@(private = "file")
hole_block_index_merged_hole :: proc(h: ^Hole_Block_Index, nodes: []Node, bridge_i: Node_Offset, stop_i: Node_Offset) {
	old_block := nodes[bridge_i].z
	first := u32(len(h.bboxes))
	last := u32(hole_block_index_segment(h, nodes, bridge_i, stop_i))
	tail: Maybe(u32)
	if b, ok := hole_block_index_detach_tail(h, nodes, old_block, stop_i); ok {
		tail = u32(b)
	}
	replace := hole_block_index_live_head(h.heads[:], nodes, int(old_block)) == 0
	hole_block_index_insert_after(h, int(old_block), first, last, tail, replace)
}

@(private = "file")
hole_block_index_add_chunk :: proc(h: ^Hole_Block_Index) -> int {
	chunk := len(h.chunk_lens)
	append(&h.chunk_lens, 0)
	append(&h.chunk_bboxes, EMPTY_BBOX)
	slots_end := (chunk + 1) * CHUNK_CAPACITY
	if len(h.chunk_members) < slots_end {
		resize(&h.chunk_members, slots_end)
	}
	return chunk
}

@(private = "file")
hole_block_index_push_member :: proc(h: ^Hole_Block_Index, chunk: int, block: u32) {
	len_ := int(h.chunk_lens[chunk])
	h.chunk_members[chunk * CHUNK_CAPACITY + len_] = block
	h.chunk_lens[chunk] += 1
	h.block_chunks[block] = u32(chunk)
	union_bbox(&h.chunk_bboxes[chunk], h.bboxes[block])
}

// The chunk's member slots in use, `start` to before `end`.
@(private = "file")
hole_block_index_chunk_range :: proc(h: ^Hole_Block_Index, chunk: int) -> (start: int, end: int) {
	start = chunk * CHUNK_CAPACITY
	return start, start + int(h.chunk_lens[chunk])
}

// Place the new blocks `first` to `last`, then `tail`, in ring order, right
// after `block`. If its chunk overflows, the chunk keeps the blocks before the
// insertion point and the rest spill into new chunks that follow it in ring
// order.
@(private = "file")
hole_block_index_insert_after :: proc(
	h: ^Hole_Block_Index,
	block: int,
	first: u32,
	last: u32,
	tail: Maybe(u32),
	replace: bool,
) {
	chunk := int(h.block_chunks[block])
	range_start, range_end := hole_block_index_chunk_range(h, chunk)
	position, is_member := slice.linear_search(h.chunk_members[range_start:range_end], u32(block))
	if !is_member {
		// Unreachable: a block belongs to its chunk.
		return
	}
	at := range_start + position + (0 if replace else 1)
	removed := 1 if replace else 0
	n := int(last - first + 1) + (1 if tail != nil else 0)

	if (range_end - range_start) + n - removed <= CHUNK_CAPACITY {
		copy(h.chunk_members[at + n:], h.chunk_members[at + removed:range_end])
		slot := at
		for b in first ..= last {
			hole_block_index_place(h, chunk, slot, b)
			slot += 1
		}
		if b, ok := tail.?; ok {
			hole_block_index_place(h, chunk, slot, b)
		}
		h.chunk_lens[chunk] += u32(n - removed)
		return
	}

	clear(&h.pending)
	for b in first ..= last {
		append(&h.pending, b)
	}
	if b, ok := tail.?; ok {
		append(&h.pending, b)
	}
	append(&h.pending, ..h.chunk_members[at + removed:range_end])
	kept := at - range_start
	h.chunk_lens[chunk] = 0
	h.chunk_bboxes[chunk] = EMPTY_BBOX
	for b in h.chunk_members[range_start:at] {
		hole_block_index_push_member(h, chunk, b)
	}

	first_new := len(h.chunk_lens)
	target := chunk
	room := max(CHUNK_FILL - kept, 0)
	for b in h.pending {
		if room == 0 {
			target = hole_block_index_add_chunk(h)
			room = CHUNK_FILL
		}
		hole_block_index_push_member(h, target, b)
		room -= 1
	}

	order_at, is_listed := slice.linear_search(h.chunk_order[:], u32(chunk))
	if !is_listed {
		// Unreachable: every chunk is listed in ring order.
		return
	}
	// Insert the new chunks after it.
	order_at += 1
	added := len(h.chunk_lens) - first_new
	old_len := len(h.chunk_order)
	resize(&h.chunk_order, old_len + added)
	copy(h.chunk_order[order_at + added:], h.chunk_order[order_at:old_len])
	for k in 0 ..< added {
		h.chunk_order[order_at + k] = u32(first_new + k)
	}
}

// Puts block `b` into member slot `slot` of `chunk`, in place.
@(private = "file")
hole_block_index_place :: proc(h: ^Hole_Block_Index, chunk: int, slot: int, b: u32) {
	h.chunk_members[slot] = b
	h.block_chunks[b] = u32(chunk)
	union_bbox(&h.chunk_bboxes[chunk], h.bboxes[b])
}

@(private = "file")
hole_block_index_grow :: proc(h: ^Hole_Block_Index, block: int, xy: [2]f64) {
	union_bbox(&h.bboxes[block], xy.xyxy)
	union_bbox(&h.chunk_bboxes[h.block_chunks[block]], xy.xyxy)
}

// First live node of the block, or 0 (none) once none of its nodes are left.
//
// Removed nodes keep their links, so skipping forward from a removed head
// reaches either the block's next survivor or a node owned elsewhere. Takes
// only `heads`, so a scan can keep iterating a chunk's members meanwhile.
@(private = "file")
hole_block_index_live_head :: proc(heads: []Node_Offset, nodes: []Node, block: int) -> Node_Offset {
	head_i := heads[block]
	prev_i := nodes[head_i].prev_i
	for nodes[prev_i].next_i != head_i {
		head_i = nodes[head_i].next_i
		prev_i = nodes[head_i].prev_i
	}
	heads[block] = head_i
	return head_i if nodes[head_i].z == i32(block) else 0
}

// Merging a hole at `bridge` re-owns the bridge node, which cuts its former
// block in two. Give the part after the bridge (starting at `tail`) a block
// of its own so it stays reachable; it inherits the old bbox, which still
// covers all of its edges.
@(private = "file")
hole_block_index_detach_tail :: proc(
	h: ^Hole_Block_Index,
	nodes: []Node,
	old_block: i32,
	tail_i: Node_Offset,
) -> (
	block: int,
	ok: bool,
) {
	if nodes[tail_i].z != old_block {
		return 0, false
	}
	block = len(h.bboxes)
	// Fits: see `hole_block_index_segment`.
	block_z := i32(block)
	append(&h.bboxes, h.bboxes[old_block])
	append(&h.heads, tail_i)
	append(&h.block_chunks, max(u32))
	p_i := tail_i
	for nodes[p_i].z == old_block {
		p := &nodes[p_i]
		p.z = block_z
		p_i = p.next_i
	}
	return block, true
}

// The first real node.
@(private = "file")
NODE_PLACEHOLDER_OFFSET :: Node_Offset(1)

@(private = "file")
node_make :: proc(i: u32, xy: [2]f64) -> Node {
	assert(i & STEINER_BIT == 0)
	return {i_steiner = i, xy = xy, prev_i = NODE_PLACEHOLDER_OFFSET, next_i = NODE_PLACEHOLDER_OFFSET}
}

@(private = "file")
node_index :: proc(n: ^Node) -> u32 {
	return n.i_steiner & INDEX_MASK
}

@(private = "file")
node_is_steiner :: proc(n: ^Node) -> bool {
	return n.i_steiner & STEINER_BIT != 0
}

@(private = "file")
node_set_steiner :: proc(n: ^Node) {
	n.i_steiner |= STEINER_BIT
}

// A hole's leftmost node and its x.
@(private = "file")
Earcut_Queue :: struct {
	leftmost: Node_Offset,
	x:        f64,
}

// A node's z-order value and the node.
@(private = "file")
Earcut_Sort_Queue :: struct {
	z:    i32,
	node: Node_Offset,
}

// The buffers of a triangulation, reused by the next one.
Earcut :: struct {
	data:         [dynamic][2]f64, // Owned.
	nodes:        [dynamic]Node, // Owned.
	queue:        [dynamic]Earcut_Queue, // Owned.
	sort_queue:   [dynamic]Earcut_Sort_Queue, // Owned.
	sort_scratch: [dynamic]Earcut_Sort_Queue, // Owned.
	// halves of split polygons waiting to be triangulated, so deeply nested
	// splits don't grow the call stack
	split_stack:  [dynamic]Node_Offset, // Owned.
	// per node, a reflex vertex that blocked its last failed ear test; 0: none
	witnesses:    [dynamic]Node_Offset, // Owned.
	reflex_index: Reflex_Block_Index, // Owned.
	hole_blocks:  Hole_Block_Index, // Owned.
	allocator:    runtime.Allocator,
}

// Returns memory from `allocator`; free with `earcut_destroy`. Reuse one
// instance for many triangulations to allocate less.
earcut_make :: proc(allocator := context.allocator) -> Earcut {
	return {
		data = make([dynamic][2]f64, allocator),
		nodes = make([dynamic]Node, allocator),
		queue = make([dynamic]Earcut_Queue, allocator),
		sort_queue = make([dynamic]Earcut_Sort_Queue, allocator),
		sort_scratch = make([dynamic]Earcut_Sort_Queue, allocator),
		split_stack = make([dynamic]Node_Offset, allocator),
		witnesses = make([dynamic]Node_Offset, allocator),
		reflex_index = reflex_index_make(allocator),
		hole_blocks = hole_block_index_make(allocator),
		allocator = allocator,
	}
}

earcut_destroy :: proc(e: ^Earcut) {
	delete(e.data)
	delete(e.nodes)
	delete(e.queue)
	delete(e.sort_queue)
	delete(e.sort_scratch)
	delete(e.split_stack)
	delete(e.witnesses)
	reflex_index_destroy(&e.reflex_index)
	hole_block_index_destroy(&e.hole_blocks)
	e^ = {}
}

@(private = "file")
earcut_reset :: proc(e: ^Earcut, capacity: int) {
	clear(&e.nodes)
	reserve(&e.nodes, len(e.nodes) + capacity)
	append(&e.nodes, node_make(0, {math.INF_F64, math.INF_F64})) // dummy node
}

// Triangulates a polygon. `data` holds the vertices of the outer ring followed
// by those of each hole, `hole_indices` the index in `data` where each hole
// starts, and `triangles_out`, cleared first, receives three indices into
// `data` per triangle, with its own allocator.
//
// The triangulation and index order may differ from mapbox/earcut's: ties
// between candidates for a hole bridge may be resolved differently.
//
// `triangles_out` stays empty for input that is refused:
// - a hole index greater than the number of vertices, or less than the one
//   before it.
// - more than 2^31 vertices, or so many that the node storage could pass
//   `NODE_INDEX_MAX`: more than about 44 million vertices, counting each hole
//   twice.
// - more than 20 holes with a leftmost x of NaN among them, where the hole sort
//   finds its comparisons inconsistent.
earcut_earcut :: proc(e: ^Earcut, data: [][2]f64, hole_indices: []u32, triangles_out: ^[dynamic]u32) {
	clear(&e.data)
	append(&e.data, ..data)
	clear(triangles_out)
	earcut_run(e, e.data[:], hole_indices, triangles_out)
}

@(private = "file")
earcut_run :: proc(e: ^Earcut, data: [][2]f64, hole_indices: []u32, triangles_out: ^[dynamic]u32) {
	if len(data) < 3 {
		return
	}
	if len(data) > int(INDEX_MASK) + 1 {
		return
	}
	// The hole indices must not descend and must stay within `data`.
	previous := 0
	for hole in hole_indices {
		if int(hole) < previous || int(hole) > len(data) {
			return
		}
		previous = int(hole)
	}
	// The nodes are the dummy, one per vertex, two per merged hole, and two per
	// split polygon; each split leaves one less vertex past three in the rings
	// left to cut, so there are fewer splits than vertices and merged holes.
	ring_nodes := len(data) + 2 * len(hole_indices)
	if 3 * ring_nodes > NODE_INDEX_MAX {
		return
	}

	reserve(triangles_out, len(triangles_out) + support.saturating_mul(len(data), 3))
	earcut_reset(e, len(data) / 2 * 3)

	has_holes := len(hole_indices) != 0
	outer_len := int(hole_indices[0]) if has_holes else len(data)

	// create nodes
	outer_node_i := earcut_linked_list(e, data, 0, outer_len, true)
	if outer_node_i == 0 {
		return
	}
	outer_node := &e.nodes[outer_node_i]
	if outer_node.next_i == outer_node.prev_i {
		return
	}
	if has_holes {
		ok: bool
		outer_node_i, ok = earcut_eliminate_holes(e, data, hole_indices, outer_node_i)
		if !ok {
			return
		}
	}

	frame: Z_Frame

	// if the shape is large enough, we'll use z-order blocked reflex indexing later; calculate polygon bbox
	if len(data) > 160 {
		x0, y0 := data[0][0], data[0][1]
		mnx, mny, mxx, mxy := x0, y0, x0, y0
		for p in data[1:outer_len] {
			x, y := p[0], p[1]
			mnx = min(mnx, x)
			mny = min(mny, y)
			mxx = max(mxx, x)
			mxy = max(mxy, y)
		}
		frame.min = {mnx, mny}
		frame.inv_size = max(mxx - mnx, mxy - mny)
		if frame.inv_size != 0 {
			frame.inv_size = 32767.0 / frame.inv_size
		}
	}

	clear(&e.split_stack)
	ear_i := outer_node_i
	for {
		if frame.inv_size != 0 {
			earcut_linked(.Blocks, e, ear_i, triangles_out, frame)
		} else if len(e.nodes) > 20 {
			earcut_linked(.Flat, e, ear_i, triangles_out, frame)
		} else {
			earcut_linked(.None, e, ear_i, triangles_out, frame)
		}
		ear_i = pop_safe(&e.split_stack) or_break
	}
}

// create a circular doubly linked list from polygon points in the specified winding order;
// 0 for an empty run
@(private = "file")
earcut_linked_list :: proc(
	e: ^Earcut,
	data: [][2]f64,
	start: int,
	end: int,
	clockwise: bool,
) -> (
	last_i: Node_Offset,
) {
	ring := data[start:end]
	if len(ring) == 0 {
		return 0
	}

	if clockwise == (signed_area(ring) > 0) {
		for xy, i in ring {
			last_i = insert_node(&e.nodes, u32(start + i), xy, last_i)
		}
	} else {
		#reverse for xy, i in ring {
			last_i = insert_node(&e.nodes, u32(start + i), xy, last_i)
		}
	}

	last := &e.nodes[last_i]
	if equals(last, &e.nodes[last.next_i]) {
		last_i = last.next_i
		remove_node(e.nodes[:], last.prev_i, last_i)
	}
	return last_i
}

// link every hole into the outer loop, producing a single-ring polygon without
// holes (`ok` false when the hole sort finds its comparisons inconsistent)
@(private = "file")
earcut_eliminate_holes :: proc(
	e: ^Earcut,
	data: [][2]f64,
	hole_indices: []u32,
	outer_node_i: Node_Offset,
) -> (
	filtered_i: Node_Offset,
	ok: bool,
) {
	outer_node_i := outer_node_i
	clear(&e.queue)
	for hi, i in hole_indices {
		start := int(hi)
		end := int(hole_indices[i + 1]) if i < len(hole_indices) - 1 else len(data)
		list_i := earcut_linked_list(e, data, start, end, false)
		if list_i != 0 {
			list := &e.nodes[list_i]
			if list_i == list.next_i {
				node_set_steiner(list)
			}
			leftmost_i, leftmost := get_leftmost(e.nodes[:], list_i)
			append(&e.queue, Earcut_Queue{leftmost_i, leftmost.xy[0]})
		}
	}

	// A stable sort, which refuses inconsistent comparisons.
	nodes_ := e.nodes[:]
	support.sort_by_with_data(e.queue[:], proc(a, b: Earcut_Queue, data: rawptr) -> bool {
			return compare_x_y_slope(a, b, (^[]Node)(data)^) == .Less
		}, &nodes_) or_return

	// Keep the initial ring anchor on the direct path so candidate ties
	// use the same traversal order as the indexed path.
	if len(data) <= DIRECT_BRIDGE_MAX_VERTICES && len(hole_indices) <= DIRECT_BRIDGE_MAX_HOLES {
		clear(&e.hole_blocks.chunk_order)
		clear(&e.hole_blocks.heads)
		append(&e.hole_blocks.heads, outer_node_i)
	} else {
		hole_block_index_reset(&e.hole_blocks, len(data), len(hole_indices))
		hole_block_index_outer(&e.hole_blocks, e.nodes[:], outer_node_i)
	}

	// Process holes from left to right. Each merged hole extends the
	// append-only block index used by subsequent bridge searches.
	for hole in e.queue {
		outer_node_i = eliminate_hole(&e.nodes, hole.leftmost, outer_node_i, &e.hole_blocks)
	}

	// Collapse collinear/coincident points across the whole merged ring
	// once before clipping.
	filtered_i, _ = filter_points(e.nodes[:], outer_node_i, 0, nil, nil)
	return filtered_i, true
}

// The order of the holes to merge: by x, then y, then slope. A NaN compares
// equal.
@(private = "file")
compare_x_y_slope :: proc(a_entry, b_entry: Earcut_Queue, nodes: []Node) -> slice.Ordering {
	if ordering, ok := partial_cmp(a_entry.x, b_entry.x); !ok {
		return .Equal
	} else if ordering != .Equal {
		return ordering
	}
	// when the left-most point of 2 holes meet at a vertex, sort the holes counterclockwise so that when we find
	// the bridge to the outer shell is always the point that they meet at.
	a := &nodes[a_entry.leftmost]
	b := &nodes[b_entry.leftmost]
	if ordering, ok := partial_cmp(a.xy[1], b.xy[1]); !ok {
		return .Equal
	} else if ordering != .Equal {
		return ordering
	}
	a_next := &nodes[a.next_i]
	b_next := &nodes[b.next_i]
	a_slope := (a_next.xy[1] - a.xy[1]) / (a_next.xy[0] - a.xy[0])
	b_slope := (b_next.xy[1] - b.xy[1]) / (b_next.xy[0] - b.xy[0])
	ordering, ok := partial_cmp(a_slope, b_slope)
	return ordering if ok else .Equal
}

// Whether the vertex `w_i`, which blocked the ear `a`, `b`, `c_` before, still
// does.
@(private = "file")
witness_still_blocks :: #force_inline proc(nodes: []Node, a, b, c_: ^Node, w_i: Node_Offset) -> bool {
	w := &nodes[w_i]
	return(
		nodes[w.prev_i].next_i == w_i &&
		point_in_triangle_except_first(a.xy, b.xy, c_.xy, w.xy) &&
		blocks_ear(nodes, w, c_) \
	)
}

// main ear slicing loop which triangulates a polygon (given as a linked list)
@(private = "file")
earcut_linked :: proc($MODE: Reflex_Mode, e: ^Earcut, ear_i: Node_Offset, triangles: ^[dynamic]u32, frame: Z_Frame) {
	build_index :: proc(e: ^Earcut, start_i: Node_Offset, frame: Z_Frame) -> (convex: bool) {
		when MODE == .Blocks {
			return reflex_index_build(
				&e.reflex_index,
				e.nodes[:],
				start_i,
				frame,
				&e.sort_queue,
				&e.sort_scratch,
				&e.witnesses,
			)
		} else {
			return reflex_index_build_flat(&e.reflex_index, e.nodes[:], start_i, &e.witnesses)
		}
	}

	ear_i := ear_i
	nodes := e.nodes[:]
	reflex := Reflex{&e.reflex_index, MODE, frame}

	// A strictly convex ring has no vertex that could block an ear.
	convex := false
	when MODE != .None {
		convex = build_index(e, ear_i, frame)
	}

	stop_i := ear_i
	cured := false
	just_clipped := false

	// iterate through ears, slicing them one by one
	for {
		ear := &nodes[ear_i]
		if ear.prev_i == ear.next_i {
			break
		}
		prev_i := ear.prev_i
		next_i := ear.next_i
		prev := &nodes[prev_i]
		next := &nodes[next_i]
		ear_area := area(prev, ear, next)
		if MODE != .None && just_clipped && !convex {
			reflex_update_vertex(&reflex, nodes, ear_i, ear_area)
			convex = e.reflex_index.live_count == 0
		}
		just_clipped = false

		is_valid_ear := ear_area < 0
		if is_valid_ear && !convex {
			when MODE == .None {
				is_valid_ear = is_ear(nodes, prev, ear, next)
			} else {
				witness := &e.witnesses[ear_i]
				if witness^ != 0 && witness_still_blocks(nodes, prev, ear, next, witness^) {
					is_valid_ear = false
				} else {
					when MODE == .Blocks {
						blocker_i := reflex_index_find_blocker(&e.reflex_index, nodes, prev, ear, next, frame)
					} else {
						blocker_i := reflex_index_find_blocker_flat(&e.reflex_index, nodes, prev, ear, next)
					}
					if blocker_i != 0 {
						witness^ = blocker_i
						is_valid_ear = false
					}
				}
			}
		}
		if is_valid_ear {
			// cut off the triangle
			append(triangles, node_index(prev), node_index(ear), node_index(next))

			remove_node(nodes, prev_i, next_i)
			when MODE != .None {
				if !convex {
					reflex_update_vertex(&reflex, nodes, prev_i, area(&nodes[prev.prev_i], prev, next))
					convex = e.reflex_index.live_count == 0
					just_clipped = !convex
				}
			}

			ear_i, stop_i = next_i, next_i
			continue
		}

		when MODE != .None {
			if convex {
				// Only possible on self-intersecting rings where every initial vertex had negative area.
				convex = build_index(e, ear_i, frame)
			}
		}
		ear_i = next_i

		// if we looped through the whole remaining polygon and can't find any more ears
		if ear_i == stop_i {
			reflex_or_nil := &reflex if MODE != .None && !convex else nil

			// Filtering a point can expose another removable point or a new
			// ear, so keep clipping while filtering makes progress.
			filtered_out: bool
			ear_i, filtered_out = filter_points(nodes, ear_i, 0, nil, reflex_or_nil)
			if filtered_out {
				stop_i = ear_i
				continue
			}

			// Cure local self-intersections once before falling back to a
			// polygon split.
			if !cured {
				ear_i = cure_local_intersections(nodes, ear_i, triangles, reflex_or_nil)
				stop_i = ear_i
				cured = true
				continue
			}

			split_earcut(&e.nodes, ear_i, &e.split_stack)
			break
		}
	}
}

// Whether no other vertex blocks the convex ear `a`, `b`, `c_`.
@(private = "file")
is_ear :: proc(nodes: []Node, a, b, c_: ^Node) -> bool {
	bbox := triangle_bbox(a.xy, b.xy, c_.xy)

	p := &nodes[c_.next_i]
	p_prev := c_
	for p != a {
		p_next := &nodes[p.next_i]
		if (p.xy[0] >= bbox[0] && p.xy[0] <= bbox[2] && p.xy[1] >= bbox[1] && p.xy[1] <= bbox[3]) &&
		   point_in_triangle_except_first(a.xy, b.xy, c_.xy, p.xy) &&
		   area(p_prev, p, p_next) >= 0 {
			return false
		}
		p_prev, p = p, p_next
	}
	return true
}

// go through all polygon nodes and cure small local self-intersections; `reflex` nil for none
@(private = "file")
cure_local_intersections :: proc(
	nodes: []Node,
	start_i: Node_Offset,
	triangles: ^[dynamic]u32,
	reflex: ^Reflex,
) -> Node_Offset {
	start_i := start_i
	p_i := start_i
	cured := false
	for {
		p := &nodes[p_i]
		p_next_i := p.next_i
		p_next := &nodes[p_next_i]
		b_i := p_next.next_i
		a_i := p.prev_i
		a := &nodes[a_i]
		b := &nodes[b_i]

		if !equals(a, b) &&
		   intersects(a, p, p_next, b, false) &&
		   locally_inside(nodes, a, b) &&
		   locally_inside(nodes, b, a) {
			append(triangles, node_index(a), node_index(p), node_index(b))

			b_next_i := b.next_i
			if reflex != nil {
				reflex_remove(reflex, nodes, p_i)
				reflex_remove(reflex, nodes, p_next_i)
			}
			remove_node(nodes, p.prev_i, p.next_i)
			remove_node(nodes, p_next.prev_i, p_next.next_i)
			if reflex != nil {
				reflex_refresh_vertex(reflex, nodes, a_i)
				reflex_refresh_vertex(reflex, nodes, b_i)
			}

			p_i, start_i = b_next_i, b_i
			cured = true
		} else {
			p_i = p.next_i
		}

		if p_i == start_i {
			if cured {
				filtered_i, _ := filter_points(nodes, p_i, 0, nil, reflex)
				return filtered_i
			}
			return p_i
		}
	}
}

// try splitting polygon into two; both halves are queued on `split_stack` to be
// triangulated independently, `a` on top so it is triangulated first
@(private = "file")
split_earcut :: proc(nodes: ^[dynamic]Node, start_i: Node_Offset, split_stack: ^[dynamic]Node_Offset) {
	// look for a valid diagonal that divides the polygon into two
	ai := start_i
	a := &nodes[ai]
	for {
		a_next := &nodes[a.next_i]
		a_prev := &nodes[a.prev_i]
		bi := a_next.next_i

		for bi != a.prev_i {
			b := &nodes[bi]
			if node_index(a) != node_index(b) && is_valid_diagonal(nodes[:], a, b, a_next, a_prev) {
				// split the polygon in two by the diagonal
				ci := split_polygon(nodes, ai, bi)

				// filter colinear points around the cuts
				end_i := nodes[ai].next_i
				ai, _ = filter_points(nodes[:], ai, end_i, nil, nil)
				end_i = nodes[ci].next_i
				ci, _ = filter_points(nodes[:], ci, end_i, nil, nil)

				// queue both halves for earcut, a on top so it's triangulated first
				append(split_stack, ci, ai)
				return
			}
			bi = b.next_i
		}

		ai = a.next_i
		if ai == start_i {
			return
		}
		a = a_next
	}
}

// Sort a large z-order queue with four stable byte-wise radix passes.
@(private = "file")
sort_by_z :: proc(order: []Earcut_Sort_Queue, scratch: ^[dynamic]Earcut_Sort_Queue) {
	RADIX_MIN_LEN :: 512
	n := len(order)
	if n < RADIX_MIN_LEN {
		// Which of the nodes of one z comes first never changes a triangle:
		// `reflex_index_find_blocker` looks at every node between two z values
		// whatever their order, and only whether one blocks matters.
		support.sort_unstable_by_key(order, proc(entry: Earcut_Sort_Queue) -> i32 {return entry.z})
		return
	}

	counts: [4][256]u32
	for entry in order {
		key := u32(entry.z)
		counts[0][key & 0xff] += 1
		counts[1][key >> 8 & 0xff] += 1
		counts[2][key >> 16 & 0xff] += 1
		counts[3][key >> 24 & 0xff] += 1
	}

	resize(scratch, n)
	in_order := true
	for &pass_counts, pass in counts {
		if slice.contains(pass_counts[:], u32(n)) {
			continue // every key has the same byte here
		}
		offsets: [256]u32
		sum: u32
		for count, k in pass_counts {
			offsets[k] = sum
			sum += count
		}
		shift := u32(pass) * 8
		if in_order {
			scatter(order, scratch[:], shift, &offsets)
		} else {
			scatter(scratch[:], order, shift, &offsets)
		}
		in_order = !in_order
	}
	if !in_order {
		copy(order, scratch[:])
	}
}

// One radix pass: moves `src` to `dst` by the byte of the key at `shift`.
@(private = "file")
scatter :: proc(src: []Earcut_Sort_Queue, dst: []Earcut_Sort_Queue, shift: u32, offsets: ^[256]u32) {
	for item in src {
		bucket := u32(item.z) >> shift & 0xff
		dst[offsets[bucket]] = item
		offsets[bucket] += 1
	}
}

// find the leftmost node of a polygon ring
@(private = "file")
get_leftmost :: proc(nodes: []Node, start_i: Node_Offset) -> (Node_Offset, ^Node) {
	p_i := start_i
	p := &nodes[p_i]
	leftmost_i := start_i
	leftmost := p

	for {
		if p.xy[0] < leftmost.xy[0] || (p.xy[0] == leftmost.xy[0] && p.xy[1] < leftmost.xy[1]) {
			leftmost_i, leftmost = p_i, p
		}
		p_i = p.next_i
		if p_i == start_i {
			return leftmost_i, leftmost
		}
		p = &nodes[p_i]
	}
}

// check if a diagonal between two polygon nodes is valid (lies in polygon interior)
@(private = "file")
is_valid_diagonal :: proc(nodes: []Node, a: ^Node, b: ^Node, a_next: ^Node, a_prev: ^Node) -> bool {
	if node_index(a_next) == node_index(b) || node_index(a_prev) == node_index(b) {
		return false
	}

	b_next := &nodes[b.next_i]
	b_prev := &nodes[b.prev_i]

	zero_length_valid := equals(a, b) && area(a_prev, a, a_next) > 0 && area(b_prev, b, b_next) > 0

	return (zero_length_valid || (locally_inside(nodes, a, b) &&
					locally_inside(nodes, b, a) &&
					// does not create opposite-facing sectors
					(area(a_prev, a, b_prev) != 0 ||
							area(a, b_prev, b) !=
								0))) && !intersects_polygon(nodes, a, b) && (zero_length_valid || middle_inside(nodes, a, b))
}

// check if two segments intersect; optionally include collinear boundary touches
@(private = "file")
intersects :: proc(p1: ^Node, q1: ^Node, p2: ^Node, q2: ^Node, include_boundary: bool) -> bool {
	o1 := area(p1, q1, p2)
	o2 := area(p1, q1, q2)
	o3 := area(p2, q2, p1)
	o4 := area(p2, q2, q1)
	proper := ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0))
	return(
		proper ||
		(include_boundary &&
				((o3 == 0 && on_segment(p2, p1, q2)) ||
						(o4 == 0 && on_segment(p2, q1, q2)) ||
						(o2 == 0 && on_segment(p1, q2, q1)) ||
						(o1 == 0 && on_segment(p1, p2, q1)))) \
	)
}

// check if a polygon diagonal intersects any polygon segments
@(private = "file")
intersects_polygon :: proc(nodes: []Node, a: ^Node, b: ^Node) -> bool {
	ai := node_index(a)
	bi := node_index(b)
	x0 := min(a.xy[0], b.xy[0])
	y0 := min(a.xy[1], b.xy[1])
	x1 := max(a.xy[0], b.xy[0])
	y1 := max(a.xy[1], b.xy[1])
	p := a
	for {
		p_next := &nodes[p.next_i]
		pi := node_index(p)
		pni := node_index(p_next)
		px0 := min(p.xy[0], p_next.xy[0])
		py0 := min(p.xy[1], p_next.xy[1])
		px1 := max(p.xy[0], p_next.xy[0])
		py1 := max(p.xy[1], p_next.xy[1])
		if (((pi != ai) && (pi != bi)) && ((pni != ai) && (pni != bi))) &&
		   px0 <= x1 &&
		   px1 >= x0 &&
		   py0 <= y1 &&
		   py1 >= y0 &&
		   intersects(p, p_next, a, b, true) {
			return true
		}
		p = p_next
		if p == a {
			return false
		}
	}
}

// check if the middle point of a polygon diagonal is inside the polygon
@(private = "file")
middle_inside :: proc(nodes: []Node, a: ^Node, b: ^Node) -> bool {
	p := a
	inside := false
	px, py := (a.xy[0] + b.xy[0]) / 2, (a.xy[1] + b.xy[1]) / 2
	for {
		p_next := &nodes[p.next_i]
		crosses :=
			(p.xy[1] > py) != (p_next.xy[1] > py) &&
			p_next.xy[1] != p.xy[1] &&
			(px < (p_next.xy[0] - p.xy[0]) * (py - p.xy[1]) / (p_next.xy[1] - p.xy[1]) + p.xy[0])
		inside = inside != crosses
		p = p_next
		if p == a {
			return inside
		}
	}
}

// find a bridge between vertices that connects hole with an outer ring and link
// it
@(private = "file")
eliminate_hole :: proc(
	nodes: ^[dynamic]Node,
	hole_i: Node_Offset,
	outer_node_i: Node_Offset,
	blocks: ^Hole_Block_Index,
) -> Node_Offset {
	bridge_i := find_hole_bridge(nodes[:], &nodes[hole_i], outer_node_i, blocks)
	if bridge_i == 0 {
		return outer_node_i
	}
	bridge_reverse_i := split_polygon(nodes, bridge_i, hole_i)

	// Index the merged hole and its two slit edges before filtering. Removed
	// collinear nodes leave conservative bboxes behind, so they cannot cause
	// a false skip in later searches.
	if len(blocks.chunk_order) == 0 {
		return heal_bridge(nodes[:], bridge_i, bridge_reverse_i, hole_i, nil)
	}

	bridge2_i := nodes[bridge_reverse_i].next_i
	stop_i := nodes[bridge2_i].next_i
	hole_block_index_merged_hole(blocks, nodes[:], bridge_i, stop_i)

	return heal_bridge(nodes[:], bridge_i, bridge_reverse_i, hole_i, blocks)
}

// heal collinear/coincident points around the two new slit edges of a merged hole
@(private = "file")
heal_bridge :: proc(
	nodes: []Node,
	bridge_i: Node_Offset,
	bridge_reverse_i: Node_Offset,
	hole_i: Node_Offset,
	blocks: ^Hole_Block_Index,
) -> Node_Offset {
	// leave bridge2 alone: dropping it as collinear would leave bridge lying on the
	// healed edge, where a later hole could bridge into it from outside its sector
	start_i := nodes[bridge_reverse_i].prev_i
	filter_points(nodes, start_i, bridge_reverse_i, blocks, nil)

	// likewise, if bridge lies strictly between its prev and hole, healing would drop it
	// and leave bridge2 on the healed edge; skip the heal then (a spike at bridge, e.g.
	// a hole touching an outer edge, still needs it)
	bridge := &nodes[bridge_i]
	a := &nodes[bridge.prev_i]
	hole := &nodes[hole_i]
	if area(a, bridge, hole) == 0 &&
	   (a.xy[0] - bridge.xy[0]) * (hole.xy[0] - bridge.xy[0]) +
			   (a.xy[1] - bridge.xy[1]) * (hole.xy[1] - bridge.xy[1]) <
		   0 {
		return bridge_i
	}

	end_i := bridge.next_i
	filtered_i, _ := filter_points(nodes, bridge_i, end_i, blocks, nil)
	return filtered_i
}

// check if a polygon diagonal is locally inside the polygon
@(private = "file")
locally_inside :: proc(nodes: []Node, a: ^Node, b: ^Node) -> bool {
	a_prev := &nodes[a.prev_i]
	a_next := &nodes[a.next_i]
	if area(a_prev, a, a_next) < 0 {
		return area(a, b, a_next) >= 0 && area(a, a_prev, b) >= 0
	}
	return area(a, b, a_prev) < 0 || area(a, a_next, b) < 0
}

// David Eberly's algorithm for finding a bridge between hole and outer polygon;
// 0 for none
@(private = "file")
find_hole_bridge :: proc(
	nodes: []Node,
	hole: ^Node,
	outer_node_i: Node_Offset,
	blocks: ^Hole_Block_Index,
) -> Node_Offset {
	if len(blocks.chunk_order) == 0 {
		head_i := blocks.heads[0]
		for {
			prev_i := nodes[head_i].prev_i
			if nodes[prev_i].next_i == head_i {
				break
			}
			head_i = nodes[head_i].next_i
		}
		blocks.heads[0] = head_i
		return find_hole_bridge_linear(nodes, hole, outer_node_i, head_i)
	}

	qx := math.NEG_INF_F64
	m_i: Node_Offset
	hx, hy := hole.xy[0], hole.xy[1]

	// find a segment intersected by a ray from the hole's leftmost point to the left;
	// segment's endpoint with lesser x will be potential connection point
	// unless they intersect at a vertex, then choose the vertex
	if equals(hole, &nodes[outer_node_i]) {
		return outer_node_i
	}

	single_chunk := len(blocks.chunk_order) == 1
	for chunk_id in blocks.chunk_order {
		chunk := int(chunk_id)
		chunk_bbox := blocks.chunk_bboxes[chunk]
		chunk_min_x, chunk_min_y, chunk_max_x, chunk_max_y :=
			chunk_bbox[0], chunk_bbox[1], chunk_bbox[2], chunk_bbox[3]
		if !single_chunk && (hy < chunk_min_y || hy > chunk_max_y || chunk_min_x > hx || chunk_max_x <= qx) {
			continue
		}
		members_start, members_end := hole_block_index_chunk_range(blocks, chunk)
		for member in blocks.chunk_members[members_start:members_end] {
			block := int(member)
			bbox := blocks.bboxes[block]
			min_x, min_y, max_x, max_y := bbox[0], bbox[1], bbox[2], bbox[3]
			if hy < min_y || hy > max_y || min_x > hx || max_x <= qx {
				continue
			}

			head_i := hole_block_index_live_head(blocks.heads[:], nodes, block)
			if head_i == 0 {
				continue
			}
			// walking `next` from a live node only visits live nodes
			p_i := head_i
			for {
				p := &nodes[p_i]
				next_i := p.next_i
				p_next := &nodes[next_i]
				if equals(hole, p_next) {
					return next_i
				}
				if hy <= p.xy[1] && hy >= p_next.xy[1] && p_next.xy[1] != p.xy[1] {
					x := p.xy[0] + (hy - p.xy[1]) * (p_next.xy[0] - p.xy[0]) / (p_next.xy[1] - p.xy[1])
					if x <= hx && x > qx {
						qx = x
						m_i = p_i if p.xy[0] < p_next.xy[0] else next_i
						if x == hx {
							return m_i
						}
					}
				}
				p_i = next_i
				if p_i == head_i || p_next.z != p.z {
					break
				}
			}
		}
	}

	if m_i == 0 {
		return 0
	}

	// look for points inside the triangle of hole point, segment intersection and endpoint;
	// if there are no points found, we have a valid connection;
	// otherwise choose the point of the minimum angle with the ray as connection point

	m := &nodes[m_i]
	mxmy := m.xy
	tan_min := math.INF_F64
	triangle_min_y := min(hy, mxmy[1])
	triangle_max_y := max(hy, mxmy[1])

	tri_a, tri_c: [2]f64
	if hy < mxmy[1] {
		tri_a, tri_c = {hx, hy}, {qx, hy}
	} else {
		tri_a, tri_c = {qx, hy}, {hx, hy}
	}

	for chunk_id in blocks.chunk_order {
		chunk := int(chunk_id)
		chunk_bbox := blocks.chunk_bboxes[chunk]
		chunk_min_x, chunk_min_y, chunk_max_x, chunk_max_y :=
			chunk_bbox[0], chunk_bbox[1], chunk_bbox[2], chunk_bbox[3]
		if !single_chunk &&
		   (chunk_max_x < mxmy[0] ||
				   chunk_min_x > hx ||
				   chunk_max_y < triangle_min_y ||
				   chunk_min_y > triangle_max_y) {
			continue
		}
		members_start, members_end := hole_block_index_chunk_range(blocks, chunk)
		for member in blocks.chunk_members[members_start:members_end] {
			block := int(member)
			bbox := blocks.bboxes[block]
			min_x, min_y, max_x, max_y := bbox[0], bbox[1], bbox[2], bbox[3]
			if max_x < mxmy[0] || min_x > hx || max_y < triangle_min_y || min_y > triangle_max_y {
				continue
			}

			head_i := hole_block_index_live_head(blocks.heads[:], nodes, block)
			if head_i == 0 {
				continue
			}
			p_i := head_i
			for {
				p := &nodes[p_i]
				if int(p.z) != block {
					break
				}
				next_i := p.next_i
				if hx >= p.xy[0] &&
				   p.xy[0] >= mxmy[0] &&
				   hx != p.xy[0] &&
				   point_in_triangle(tri_a, mxmy, tri_c, p.xy) {
					tan := abs(hy - p.xy[1]) / (hx - p.xy[0])
					p_next := &nodes[next_i]
					if (locally_inside(nodes, p, hole) ||
						   (p.xy[1] == hy && p_next.xy[1] == hy && p_next.xy[0] > hx)) &&
					   (tan < tan_min ||
							   (tan == tan_min &&
									   (p.xy[0] > m.xy[0] ||
											   (p.xy[0] == m.xy[0] && sector_contains_sector(nodes, m, p))))) {
						m_i, m = p_i, p
						tan_min = tan
					}
				}
				p_i = next_i
				if p_i == head_i {
					break
				}
			}
		}
	}

	return m_i
}

// `find_hole_bridge` by walking the ring, without the block index.
@(private = "file")
find_hole_bridge_linear :: proc(
	nodes: []Node,
	hole: ^Node,
	outer_node_i: Node_Offset,
	head_i: Node_Offset,
) -> Node_Offset {
	qx := math.NEG_INF_F64
	m_i: Node_Offset
	hx, hy := hole.xy[0], hole.xy[1]

	// find a segment intersected by a ray from the hole's leftmost point to the left;
	// segment's endpoint with lesser x will be potential connection point
	// unless they intersect at a vertex, then choose the vertex
	if equals(hole, &nodes[outer_node_i]) {
		return outer_node_i
	}

	p_i := head_i
	for {
		p := &nodes[p_i]
		next_i := p.next_i
		p_next := &nodes[next_i]
		if equals(hole, p_next) {
			return next_i
		}
		if hy <= p.xy[1] && hy >= p_next.xy[1] && p_next.xy[1] != p.xy[1] {
			x := p.xy[0] + (hy - p.xy[1]) * (p_next.xy[0] - p.xy[0]) / (p_next.xy[1] - p.xy[1])
			if x <= hx && x > qx {
				qx = x
				m_i = p_i if p.xy[0] < p_next.xy[0] else next_i
				if x == hx {
					return m_i
				}
			}
		}
		p_i = next_i
		if p_i == head_i {
			break
		}
	}

	if m_i == 0 {
		return 0
	}

	// look for points inside the triangle of hole point, segment intersection and endpoint;
	// if there are no points found, we have a valid connection;
	// otherwise choose the point of the minimum angle with the ray as connection point

	m := &nodes[m_i]
	mxmy := m.xy
	tan_min := math.INF_F64

	tri_a, tri_c: [2]f64
	if hy < mxmy[1] {
		tri_a, tri_c = {hx, hy}, {qx, hy}
	} else {
		tri_a, tri_c = {qx, hy}, {hx, hy}
	}

	p_i = head_i
	for {
		p := &nodes[p_i]
		next_i := p.next_i
		if hx >= p.xy[0] && p.xy[0] >= mxmy[0] && hx != p.xy[0] && point_in_triangle(tri_a, mxmy, tri_c, p.xy) {
			tan := abs(hy - p.xy[1]) / (hx - p.xy[0])
			p_next := &nodes[next_i]
			if (locally_inside(nodes, p, hole) || (p.xy[1] == hy && p_next.xy[1] == hy && p_next.xy[0] > hx)) &&
			   (tan < tan_min ||
					   (tan == tan_min &&
							   (p.xy[0] > m.xy[0] || (p.xy[0] == m.xy[0] && sector_contains_sector(nodes, m, p))))) {
				m_i, m = p_i, p
				tan_min = tan
			}
		}
		p_i = next_i
		if p_i == head_i {
			break
		}
	}

	return m_i
}

// whether sector in vertex m contains sector in vertex p in the same coordinates
@(private = "file")
sector_contains_sector :: proc(nodes: []Node, m: ^Node, p: ^Node) -> bool {
	return area(&nodes[m.prev_i], m, &nodes[p.prev_i]) < 0 && area(&nodes[p.next_i], m, &nodes[m.next_i]) < 0
}

// eliminate colinear or duplicate points; `end_i` 0 for the whole ring, `blocks` and `reflex` nil for none
@(private = "file")
filter_points :: proc(
	nodes: []Node,
	start_i: Node_Offset,
	end_i: Node_Offset,
	blocks: ^Hole_Block_Index,
	reflex: ^Reflex,
) -> (
	Node_Offset,
	bool,
) {
	full := end_i == 0
	end_i := end_i if end_i != 0 else start_i
	filtered_out := false

	p_i := start_i
	for {
		p := &nodes[p_i]
		p_next := &nodes[p.next_i]
		again := false
		if p_i != p.next_i && !node_is_steiner(p) && (equals(p, p_next) || area(&nodes[p.prev_i], p, p_next) == 0) {
			if full || p_i == end_i {
				end_i = p.prev_i
			}
			filtered_out = true
			if blocks != nil {
				prev := &nodes[p.prev_i]
				hole_block_index_grow(blocks, int(prev.z), p_next.xy)
			}
			prev_i, next_i := p.prev_i, p.next_i
			if reflex != nil {
				reflex_remove(reflex, nodes, p_i)
			}
			remove_node(nodes, prev_i, next_i)
			if reflex != nil {
				reflex_refresh_vertex(reflex, nodes, prev_i)
				reflex_refresh_vertex(reflex, nodes, next_i)
			}
			p_i = prev_i
			again = true
		} else if full || p_i != end_i {
			p_i = p.next_i
			again = !full
		}

		if !again && p_i == end_i {
			return end_i, filtered_out
		}
	}
}

// link two polygon vertices with a bridge; if the vertices belong to the same ring, it splits polygon into two;
// if one belongs to the outer ring and another to a hole, it merges it into a single ring
@(private = "file")
split_polygon :: proc(nodes: ^[dynamic]Node, a_i: Node_Offset, b_i: Node_Offset) -> Node_Offset {
	assert(len(nodes) != 0)
	a2_i := node_offset(len(nodes))
	b2_i := node_offset(len(nodes) + 1)

	a := &nodes[a_i]
	a2 := node_make(node_index(a), a.xy)
	an_i := a.next_i
	a.next_i = b_i
	a2.prev_i = b2_i
	a2.next_i = an_i

	b := &nodes[b_i]
	b2 := node_make(node_index(b), b.xy)
	bp_i := b.prev_i
	b.prev_i = a_i
	b2.next_i = a2_i
	b2.prev_i = bp_i

	nodes[an_i].prev_i = a2_i
	nodes[bp_i].next_i = b2_i

	append(nodes, a2, b2)

	return b2_i
}

// create a node and optionally link it with previous one (in a circular doubly linked list);
// `last` 0 for none
@(private = "file")
insert_node :: proc(nodes: ^[dynamic]Node, i: u32, xy: [2]f64, last: Node_Offset) -> Node_Offset {
	p := node_make(i, xy)
	p_i := node_offset(len(nodes))
	if last != 0 {
		last_i := last
		last := &nodes[last_i]
		last_next_i := last.next_i
		p.next_i, last.next_i = last_next_i, p_i
		p.prev_i = last_i
		nodes[last_next_i].prev_i = p_i
	} else {
		p.prev_i, p.next_i = p_i, p_i
	}
	append(nodes, p)
	return p_i
}

// Unlinks the nodes between two of a ring.
@(private = "file")
remove_node :: #force_inline proc(nodes: []Node, prev_i, next_i: Node_Offset) {
	nodes[prev_i].next_i = next_i
	nodes[next_i].prev_i = prev_i
}

// signed area of a polygon ring (twice the geometric area)
@(private = "file")
signed_area :: proc(data: [][2]f64) -> f64 {
	assert(len(data) != 0)
	// Measure Y relative to the ring to avoid cancellation far from the origin.
	y0 := data[0][1]
	bx, by := data[len(data) - 1][0], data[len(data) - 1][1] - y0
	sum := 0.0
	for d in data {
		ax, ay := d[0], d[1] - y0
		sum += (bx - ax) * (ay + by)
		bx, by = ax, ay
	}
	return sum
}

// What transforms coordinates into integers for the z-order.
@(private = "file")
Z_Frame :: struct {
	// The outer ring's smallest x and y.
	min:      [2]f64,
	// The inverse of the longer side of the outer ring's box, times 32767; 0 for
	// a ring that takes no z-order.
	inv_size: f64,
}

// z-order of a point
@(private = "file")
z_order :: proc(xy: [2]f64, frame: Z_Frame) -> i32 {
	// coords are transformed into non-negative 15-bit integer range
	scaled := (xy - frame.min) * frame.inv_size
	x := min(support.saturating_cast(u32, scaled[0]), 32767)
	y := min(support.saturating_cast(u32, scaled[1]), 32767)

	x = (x | (x << 8)) & 0x00FF00FF
	x = (x | (x << 4)) & 0x0F0F0F0F
	x = (x | (x << 2)) & 0x33333333
	x = (x | (x << 1)) & 0x55555555

	y = (y | (y << 8)) & 0x00FF00FF
	y = (y | (y << 4)) & 0x0F0F0F0F
	y = (y | (y << 2)) & 0x33333333
	y = (y | (y << 1)) & 0x55555555

	return i32(x | (y << 1))
}

@(private = "file")
point_in_triangle :: proc(a: [2]f64, b: [2]f64, c_: [2]f64, p: [2]f64) -> bool {
	return(
		((c_[0] - p[0]) * (a[1] - p[1]) >= (a[0] - p[0]) * (c_[1] - p[1])) &&
		((a[0] - p[0]) * (b[1] - p[1]) >= (b[0] - p[0]) * (a[1] - p[1])) &&
		((b[0] - p[0]) * (c_[1] - p[1]) >= (c_[0] - p[0]) * (b[1] - p[1])) \
	)
}

@(private = "file")
point_in_triangle_except_first :: proc(a: [2]f64, b: [2]f64, c_: [2]f64, p: [2]f64) -> bool {
	return a != p && point_in_triangle(a, b, c_, p)
}

// signed area of a triangle
@(private = "file")
area :: proc(p: ^Node, q: ^Node, r: ^Node) -> f64 {
	return (q.xy[1] - p.xy[1]) * (r.xy[0] - q.xy[0]) - (q.xy[0] - p.xy[0]) * (r.xy[1] - q.xy[1])
}

// check if two points are equal
@(private = "file")
equals :: proc(p1: ^Node, p2: ^Node) -> bool {
	return p1.xy == p2.xy
}

// for collinear points p, q, r, check if point q lies on segment pr
@(private = "file")
on_segment :: proc(p: ^Node, q: ^Node, r: ^Node) -> bool {
	return(
		((q.xy[0] <= max(p.xy[0], r.xy[0])) && (q.xy[1] <= max(p.xy[1], r.xy[1]))) &&
		((q.xy[0] >= min(p.xy[0], r.xy[0])) && (q.xy[1] >= min(p.xy[1], r.xy[1]))) \
	)
}

// `ok` is false when either operand is NaN.
@(private = "file")
partial_cmp :: proc(a, b: f64) -> (ordering: slice.Ordering, ok: bool) {
	switch {
	case a < b:
		return .Less, true
	case a > b:
		return .Greater, true
	case a == b:
		return .Equal, true
	}
	return .Equal, false
}

// The quotient, rounded up.
@(private = "file")
div_ceil :: proc(a, b: int) -> int {
	return a / b + (1 if a % b != 0 else 0)
}
