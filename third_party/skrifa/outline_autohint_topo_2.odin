package mln_third_party_skrifa

// Topology analysis of segments and edges.
//
// `Dimension` is in `outline_autohint_topo.odin`.

// Source for an alignment zone.
Blue_Provenance :: struct {
	// Index of the blue in the associated metrics.
	index:    u16,
	// Was the blue an overshoot?
	is_shoot: bool,
}

// The number of segments and edges that `topo_axis_default` reserves room for.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L306>
@(private = "file")
MAX_INLINE_SEGMENTS :: 18
@(private = "file")
MAX_INLINE_EDGES :: 12

// Segments and edges for one dimension of an outline.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L309>
//
// The empty axis is `topo_axis_default()`, not the zero value. Destroy with
// `topo_axis_destroy`.
Topo_Axis :: struct {
	// Either horizontal or vertical.
	dim:       Dimension,
	// Depends on dimension and outline orientation.
	major_dir: Direction,
	// Collection of segments for the axis.
	segments:  [dynamic]Segment, // Owned.
	// Collection of edges for the axis.
	edges:     [dynamic]Edge, // Owned.
}

// An axis without segments and edges. Returns memory from `allocator`; free
// with `topo_axis_destroy`.
@(private)
topo_axis_default :: proc(allocator := context.allocator) -> Topo_Axis {
	return {
		dim = .Horizontal,
		major_dir = .None,
		segments = make([dynamic]Segment, 0, MAX_INLINE_SEGMENTS, allocator),
		edges = make([dynamic]Edge, 0, MAX_INLINE_EDGES, allocator),
	}
}

// Frees the segments and edges.
@(private)
topo_axis_destroy :: proc(self: ^Topo_Axis) {
	delete(self.segments)
	delete(self.edges)
	self^ = {}
}

// Returns memory from `allocator`; free with `topo_axis_destroy`.
@(private)
topo_axis_clone :: proc(self: ^Topo_Axis, allocator := context.allocator) -> Topo_Axis {
	segments := make([dynamic]Segment, len(self.segments), allocator)
	copy(segments[:], self.segments[:])
	edges := make([dynamic]Edge, len(self.edges), allocator)
	copy(edges[:], self.edges[:])
	return {dim = self.dim, major_dir = self.major_dir, segments = segments, edges = edges}
}

when ODIN_TEST {
	// An empty axis of `dim`, for the tests. Returns memory from `allocator`;
	// free with `topo_axis_destroy`.
	@(private)
	topo_axis_make :: proc(
		dim: Dimension,
		orientation: Maybe(Orientation),
		allocator := context.allocator,
	) -> Topo_Axis {
		axis := topo_axis_default(allocator)
		topo_axis_reset(&axis, dim, orientation)
		return axis
	}
}

@(private)
topo_axis_reset :: proc(self: ^Topo_Axis, dim: Dimension, orientation: Maybe(Orientation)) {
	self.dim = dim
	is_clockwise := orientation == .Clockwise
	switch dim {
	case .Horizontal:
		self.major_dir = .Down if is_clockwise else .Up
	case .Vertical:
		self.major_dir = .Right if is_clockwise else .Left
	}
	clear(&self.segments)
	clear(&self.edges)
}

// Inserts the given edge into the sorted edge list.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L197>
@(private)
topo_axis_insert_edge :: proc(self: ^Topo_Axis, edge: Edge, top_to_bottom_hinting: bool) {
	append(&self.edges, edge)
	edges := self.edges[:]
	// If this is the first edge, we're done.
	if len(edges) == 1 {
		return
	}
	// Now move it into place
	ix := len(edges) - 1
	for ix > 0 {
		prev_ix := ix - 1
		prev_fpos := edges[prev_ix].fpos
		if (top_to_bottom_hinting && prev_fpos > edge.fpos) || (!top_to_bottom_hinting && prev_fpos < edge.fpos) {
			break
		}
		// Edges with the same position and minor direction should appear
		// before those with the major direction
		if prev_fpos == edge.fpos && edge.dir == self.major_dir {
			break
		}
		prev_edge := edges[prev_ix]
		edges[ix] = prev_edge
		ix -= 1
	}
	edges[ix] = edge
}

// Links the given segment and edge.
@(private)
topo_axis_append_segment_to_edge :: proc(self: ^Topo_Axis, segment_ix: int, edge_ix: int) {
	edge := &self.edges[edge_ix]
	first_ix := edge.first_ix
	last_ix := edge.last_ix
	edge.last_ix = u16(segment_ix)
	segment := &self.segments[segment_ix]
	segment.edge_next_ix = first_ix
	self.segments[last_ix].edge_next_ix = u16(segment_ix)
}

// Flags that define the properties of segments and edges.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L227>
//
// The empty set is a regular segment or edge.
Topo_Flags :: distinct bit_set[Topo_Flag;u8]

Topo_Flag :: enum u8 {
	// Segment or edge has rounded geometry.
	Round,
	// Segment or edge represents a serif.
	Serif,
	// Segment or edge has been successfully processed.
	Done,
	// Segment or edge aligns to a neutral blue zone.
	Neutral,
}

// Sequence of points with a single dominant direction.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L262>
//
// The empty segment is `SEGMENT_DEFAULT`, not the zero value.
Segment :: struct {
	// Flags describing the properties of the segment.
	flags:        Topo_Flags,
	// Dominant direction of the segment.
	dir:          Direction,
	// Position of the segment.
	pos:          i16,
	// Deviation from segment position.
	delta:        i16,
	// Minimum coordinate of the segment.
	min_coord:    i16,
	// Maximum coordinate of the segment.
	max_coord:    i16,
	// Hinted segment height.
	height:       i16,
	// Used during stem matching.
	score:        i32,
	// Used during stem matching.
	len:          i32,
	// Index of best candidate for a stem link.
	link_ix:      Maybe(u16),
	// Index of best candidate for a serif link.
	serif_ix:     Maybe(u16),
	// Index of first point in the outline.
	first_ix:     u16,
	// Index of last point in the outline.
	last_ix:      u16,
	// Index of edge that is associated with the segment.
	edge_ix:      Maybe(u16),
	// Index of next segment in edge's segment list.
	edge_next_ix: Maybe(u16),
}

// A segment without a direction.
@(private)
SEGMENT_DEFAULT :: Segment {
	dir = .None,
}

// The result is borrowed from `points`.
@(private)
segment_first_point :: proc(self: ^Segment, points: []Point) -> ^Point {
	return &points[int(self.first_ix)]
}

// The result is borrowed from `points`.
@(private)
segment_last_point :: proc(self: ^Segment, points: []Point) -> ^Point {
	return &points[int(self.last_ix)]
}

// The result is borrowed from `edges`; nil for none.
@(private)
segment_edge :: proc(self: ^Segment, edges: []Edge) -> ^Edge {
	ix, ok := self.edge_ix.?
	if !ok || int(ix) >= len(edges) {
		return nil
	}
	return &edges[ix]
}

// Returns the next segment in this segment's parent edge.
//
// The result is borrowed from `segments`; nil for none.
@(private)
segment_next_in_edge :: proc(self: ^Segment, segments: []Segment) -> ^Segment {
	ix, ok := self.edge_next_ix.?
	if !ok || int(ix) >= len(segments) {
		return nil
	}
	return &segments[ix]
}

// The result is borrowed from `segments`; nil for none.
@(private)
segment_link :: proc(self: ^Segment, segments: []Segment) -> ^Segment {
	ix, ok := self.link_ix.?
	if !ok || int(ix) >= len(segments) {
		return nil
	}
	return &segments[ix]
}

// Adjust the height of the segment by half the distance between v1
// and v2 using wrapping arithmetic.
@(private)
segment_adjust_height :: proc(self: ^Segment, v1: i32, v2: i32) {
	self.height = i16(i32(self.height) + ((v1 - v2) >> 1))
}

// Sequence of segments used for grid-fitting.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L286>
//
// The empty edge is `EDGE_DEFAULT`, not the zero value.
Edge :: struct {
	// Original, unscaled position in font units.
	fpos:            i16,
	// Original, scaled position.
	opos:            i32,
	// Current position.
	pos:             i32,
	// Edge flags.
	flags:           Topo_Flags,
	// Edge direction.
	dir:             Direction,
	// Present if this is a blue edge.
	blue_edge:       Maybe(Scaled_Width),
	// Retains which blue zone was selected and whether the overshoot
	// position won so recorders can reproduce CVT references later.
	blue_provenance: Maybe(Blue_Provenance),
	// Index of linked edge.
	link_ix:         Maybe(u16),
	// Index of primary edge for serif.
	serif_ix:        Maybe(u16),
	// Used to speed up edge interpolation.
	scale:           i32,
	// Index of first segment in edge.
	first_ix:        u16,
	// Index of last segment in edge.
	last_ix:         u16,
}

// An edge without a direction.
@(private)
EDGE_DEFAULT :: Edge {
	dir = .None,
}

// The result is borrowed from `edges`; nil for none.
@(private)
edge_link :: proc(self: ^Edge, edges: []Edge) -> ^Edge {
	ix, ok := self.link_ix.?
	if !ok || int(ix) >= len(edges) {
		return nil
	}
	return &edges[ix]
}

// The result is borrowed from `edges`; nil for none.
@(private)
edge_serif :: proc(self: ^Edge, edges: []Edge) -> ^Edge {
	ix, ok := self.serif_ix.?
	if !ok || int(ix) >= len(edges) {
		return nil
	}
	return &edges[ix]
}
