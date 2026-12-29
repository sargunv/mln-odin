package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// An edge of the overlay graph between the nodes `a.id` and `b.id`, with the
// fill on its sides.
@(private)
Overlay_Link :: struct {
	a:    Id_Point,
	b:    Id_Point,
	fill: Segment_Fill,
}

// The end of the link that is not the node `node_id`.
@(private)
overlay_link_other :: proc(self: ^Overlay_Link, node_id: int) -> Id_Point {
	return self.b if self.a.id == node_id else self.a
}

// Whether `a` comes before `b` in point order.
@(private)
overlay_link_is_direct :: proc(self: ^Overlay_Link) -> bool {
	return i_float.int_point_cmp(self.a.point, self.b.point) == .Less
}
