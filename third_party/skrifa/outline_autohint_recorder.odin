package mln_third_party_skrifa

// Records what the hinting pass does to each edge and point.
//
// The hinter takes a `^Hints_Recorder` that is nil when nothing is to be
// recorded. Only tests record.

// Hinting action for a point.
Point_Action :: enum u8 {
	Ip_Before,
	Ip_After,
	Ip_On,
	Ip_Between,
}

// Hinting action for an edge.
Edge_Action :: enum u8 {
	Blue,
	Blue_Anchor,
	Anchor,
	Adjust,
	Link,
	Stem,
	Serif,
	Serif_Anchor,
	Serif_Link1,
	Serif_Link2,
	Bound,
}

// Hinting information for a point.
Point_Hint :: struct {
	action:      Point_Action,
	dimension:   Dimension,
	point_index: u16,
	edge_index:  Maybe(u16),
	edge2_index: Maybe(u16),
}

// Hinting information for an edge.
Edge_Hint :: struct {
	action:            Edge_Action,
	dimension:         Dimension,
	edge_index:        u16,
	edge2_index:       Maybe(u16),
	edge3_index:       Maybe(u16),
	lower_bound_index: Maybe(u16),
	upper_bound_index: Maybe(u16),
	blue:              Maybe(Blue_Provenance),
}

// Hinting action for a point or an edge.
Hint_Action :: union #no_nil {
	Point_Hint,
	Edge_Hint,
}

// The actions of a hinting pass, in the order it takes them.
//
// Make one with `hints_recorder_default`, destroy it with
// `hints_recorder_destroy`.
@(private)
Hints_Recorder :: struct {
	actions: [dynamic]Hint_Action, // Owned.
}

// Returns memory from `allocator`; free with `hints_recorder_destroy`.
@(private)
hints_recorder_default :: proc(allocator := context.allocator) -> Hints_Recorder {
	return {actions = make([dynamic]Hint_Action, allocator)}
}

// Frees the actions.
@(private)
hints_recorder_destroy :: proc(self: ^Hints_Recorder) {
	delete(self.actions)
	self^ = {}
}

@(private)
hints_recorder_record_ip_before :: proc(self: ^Hints_Recorder, dim: Dimension, point_ix: int) {
	append(&self.actions, Point_Hint{action = .Ip_Before, dimension = dim, point_index = narrow(point_ix)})
}

@(private)
hints_recorder_record_ip_after :: proc(self: ^Hints_Recorder, dim: Dimension, point_ix: int) {
	append(&self.actions, Point_Hint{action = .Ip_After, dimension = dim, point_index = narrow(point_ix)})
}

@(private)
hints_recorder_record_ip_on :: proc(self: ^Hints_Recorder, dim: Dimension, point_ix: int, edge_ix: int) {
	append(
		&self.actions,
		Point_Hint{action = .Ip_On, dimension = dim, point_index = narrow(point_ix), edge_index = narrow(edge_ix)},
	)
}

@(private)
hints_recorder_record_ip_between :: proc(
	self: ^Hints_Recorder,
	dim: Dimension,
	point_ix: int,
	before_edge_ix: int,
	after_edge_ix: int,
) {
	append(
		&self.actions,
		Point_Hint {
			action = .Ip_Between,
			dimension = dim,
			point_index = narrow(point_ix),
			edge_index = narrow(before_edge_ix),
			edge2_index = narrow(after_edge_ix),
		},
	)
}

@(private)
hints_recorder_record_edge :: proc(
	self: ^Hints_Recorder,
	dim: Dimension,
	action: Edge_Action,
	edge_ix: int,
	edge2_ix: Maybe(int) = nil,
	edge3_ix: Maybe(int) = nil,
	lower_bound_ix: Maybe(int) = nil,
	upper_bound_ix: Maybe(int) = nil,
	blue: Maybe(Blue_Provenance) = nil,
) {
	narrow_some :: proc(ix: Maybe(int)) -> Maybe(u16) {
		if ix, ok := ix.?; ok {
			return narrow(ix)
		}
		return nil
	}
	append(
		&self.actions,
		Edge_Hint {
			action = action,
			dimension = dim,
			edge_index = narrow(edge_ix),
			edge2_index = narrow_some(edge2_ix),
			edge3_index = narrow_some(edge3_ix),
			lower_bound_index = narrow_some(lower_bound_ix),
			upper_bound_index = narrow_some(upper_bound_ix),
			blue = blue,
		},
	)
}

@(private = "file")
narrow :: proc(ix: int) -> u16 {
	assert(ix <= int(max(u16))) // a glyph has at most 65535 points
	return u16(ix)
}
