package mln_third_party_mlt_core

// Triangle trees: a tessellation stored as two-bit symbols and the outline cycle of each tree.
//
// ```text
// symbols   one per triangle (from, to, apex) entered across from->to, in preorder:
//           bit 0 a child across to->apex, bit 1 a child across apex->from
// cycles    per tree of n triangles: the root's from and to, then n apexes in in-order
// ```

// Rebuild three vertex indices per symbol from the trees.
//
// Branch-free over the symbols: a node's flags move the stack pointer instead of choosing a path.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
decode_trees :: proc(
	symbols: []u32,
	cycles: []u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	out: [dynamic]u32,
	err: Mlt_Error,
) {
	for symbol in symbols {
		if symbol > 3 {
			return nil, Mlt_Error_Malformed_Triangles("symbol above 3")
		}
	}
	triangles := len(symbols)
	maybe_or_overflow(u32(triangles), triangles <= int(max(u32))) or_return
	decoder_consume_items(u32, dec, triangles * 3) or_return
	sizes := subtree_sizes(symbols, allocator) or_return
	defer delete(sizes, allocator)
	out = make([dynamic]u32, 0, triangles * 3, allocator)
	defer if err != nil {
		delete(out)
	}
	// The stack grows only as deep as a tree goes, so it is not sized by the triangle count.
	frames := make([dynamic]Tree_Frame, 64, allocator)
	defer delete(frames)
	cycles := cycles
	for root := 0; root < triangles; {
		size := int(sizes[root])
		if len(cycles) < 2 + size {
			return out, Mlt_Error_Malformed_Triangles("cycles end inside a tree")
		}
		unfold(symbols, sizes, root, {cycles[0], cycles[1]}, cycles[2:2 + size], &frames, &out)
		root += size
		cycles = cycles[2 + size:]
	}
	if len(cycles) != 0 {
		return out, Mlt_Error_Malformed_Triangles("cycles hold more entries than the trees take")
	}
	return out, nil
}

// The triangle count of each node's subtree, and a zero past the last node.
//
// A node's left subtree starts right after it and its right subtree right after that.
// No stack is needed: walking backwards, both are sized already.
//
// Returns memory from `allocator`; free with `delete` and it.
@(private = "file")
subtree_sizes :: proc(symbols: []u32, allocator := context.allocator) -> (sizes: []u32, err: Mlt_Error) {
	end := len(symbols)
	sizes = make([]u32, end + 1, allocator)
	unfinished := false
	#reverse for symbol, node in symbols {
		has_left, has_right := symbol & 1, symbol >> 1
		// Every size spans no further than the end, so the right child is at most one past it.
		left_size := sizes[node + 1] * has_left
		right_root := node + 1 + int(left_size)
		right_size := sizes[right_root] * has_right
		unfinished |= has_left != 0 && node + 1 == end
		unfinished |= has_right != 0 && right_root == end
		sizes[node] = 1 + left_size + right_size
	}
	if unfinished {
		delete(sizes, allocator)
		return nil, Mlt_Error_Malformed_Triangles("symbols end inside a tree")
	}
	return sizes, nil
}

// A subtree still to unfold: the edge it is entered across, and where its apexes start.
@(private = "file")
Tree_Frame :: struct {
	entry:      [2]u32,
	first_apex: u32,
}

// Append the tree at `root`, entered across `entry`, taking each apex by the left subtree's size.
//
// The frames pop in preorder, so the node a frame enters is the next one.
@(private = "file")
unfold :: proc(
	symbols: []u32,
	sizes: []u32,
	root: int,
	entry: [2]u32,
	apexes: []u32,
	frames: ^[dynamic]Tree_Frame,
	out: ^[dynamic]u32,
) {
	frames[0] = Tree_Frame {
		entry = entry,
	}
	pending := 1
	for node in root ..< root + len(apexes) {
		pending -= 1
		frame := frames[pending]
		from, to := frame.entry[0], frame.entry[1]
		symbol := symbols[node]
		has_left, has_right := symbol & 1, symbol >> 1
		left_size := sizes[node + 1] * has_left
		apex := apexes[frame.first_apex + left_size]
		append(out, from, to, apex)
		if pending + 2 > len(frames) {
			resize(frames, len(frames) * 2)
		}
		// The right child goes under the left one, so the left one pops first.
		frames[pending] = Tree_Frame {
			entry      = {from, apex},
			first_apex = frame.first_apex + left_size + 1,
		}
		pending += int(has_right)
		frames[pending] = Tree_Frame {
			entry      = {apex, to},
			first_apex = frame.first_apex,
		}
		pending += int(has_left)
	}
}
