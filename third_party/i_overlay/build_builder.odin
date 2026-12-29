package mln_third_party_i_overlay

import "base:runtime"

// Stores each segment's fill at its index.
@(private)
Store_Fills_Handler :: struct {
	fills: ^[dynamic]Segment_Fill, // Borrowed: valid until the sweep returns.
}

// Stores `fill` at `index`; never stops the sweep.
// impl(FillHandler)
@(private)
store_fills_handler_handle :: proc(
	self: ^Store_Fills_Handler,
	index: int,
	_segment: ^Segment($C),
	fill: Segment_Fill,
) -> (
	stop: bool,
) {
	// fills is pre-allocated to segments.len() and index is guaranteed
	// to be in range by the sweep algorithm
	self.fills[index] = fill
	return false
}

// impl(FillHandler)
@(private)
store_fills_handler_finalize :: proc(self: ^Store_Fills_Handler) {}

// Builds a graph from split segments with counts `C`: their fills, the links a
// rule keeps and the nodes joining them. `N` is `Overlay_Node`, or a string
// graph's `[dynamic]int`. Its arrays come from `allocator`; free with
// `graph_builder_destroy`.
@(private)
Graph_Builder :: struct($C, $N: typeid) {
	sweep_runner: Sweep_Runner(C), // Owned.
	links:        [dynamic]Overlay_Link, // Owned.
	// Owned. A node that goes away is given to `destroy_node`.
	nodes:        [dynamic]N,
	fills:        [dynamic]Segment_Fill, // Owned.
	ends:         [dynamic]End, // Owned.
	indices:      [dynamic]int, // Owned. Scratch: the links of one node.
	// Frees what a node owns.
	destroy_node: proc(node: ^N),
	allocator:    runtime.Allocator,
}

// `destroy_node` frees what a node owns. Allocates from `allocator`; free with
// `graph_builder_destroy`.
@(private)
graph_builder_make :: proc(
	$C, $N: typeid,
	destroy_node: proc(node: ^N),
	allocator := context.allocator,
) -> Graph_Builder(C, N) {
	return {
		sweep_runner = sweep_runner_make(C, allocator),
		links = make([dynamic]Overlay_Link, allocator),
		nodes = make([dynamic]N, allocator),
		fills = make([dynamic]Segment_Fill, allocator),
		ends = make([dynamic]End, allocator),
		indices = make([dynamic]int, allocator),
		destroy_node = destroy_node,
		allocator = allocator,
	}
}

@(private)
graph_builder_destroy :: proc(self: ^Graph_Builder($C, $N)) {
	sweep_runner_destroy(&self.sweep_runner)
	delete(self.links)
	for &node in self.nodes {
		self.destroy_node(&node)
	}
	delete(self.nodes)
	delete(self.fills)
	delete(self.ends)
	delete(self.indices)
	self^ = {}
}

// Sweeps `segments` with the fill strategy `F`, storing every segment's fill.
@(private)
graph_builder_build_fills_with_strategy :: proc(
	self: ^Graph_Builder($C, $N),
	solver: ^Solver,
	segments: []Segment(C),
	$F: proc(this, bot: C) -> (C, Segment_Fill),
) {
	resize(&self.fills, len(segments))
	handler := Store_Fills_Handler{&self.fills}
	sweep_runner_run(&self.sweep_runner, solver, segments, &handler, F)
}

// Rebuilds the links from the segments whose fill `F` includes.
@(private)
graph_builder_build_links_by_filter :: proc(
	self: ^Graph_Builder($C, $N),
	segments: []Segment(C),
	$F: proc(fill: Segment_Fill) -> bool,
) {
	clear(&self.links)
	reserve(&self.links, len(segments))

	for segment, i in segments {
		fill := self.fills[i]
		if F(fill) {
			append(
				&self.links,
				Overlay_Link{a = {point = segment.x_segment.a}, b = {point = segment.x_segment.b}, fill = fill},
			)
		}
	}
}
