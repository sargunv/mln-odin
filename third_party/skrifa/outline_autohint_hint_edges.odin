package mln_third_party_skrifa

// Edge hinting.
//
// Let's actually do some grid fitting. Here we align edges to the pixel grid.
// This is the final step before applying the edge adjustments to the original
// outline points.
//
// A nil `recorder` records nothing.

import "mln:support"

// Main Latin grid-fitting routine.
//
// Note: this is one huge function in FreeType, broken up into several below.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2999>
@(private)
hint_edges :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	top_to_bottom_hinting: bool,
	recorder: ^Hints_Recorder,
) {
	top_to_bottom := top_to_bottom_hinting && axis.dim == .Vertical
	// First align horizontal edges to blue zones if needed
	blue_anchor_ix := align_edges_to_blues(axis, metrics, group, scale, recorder)
	// Now align the stem edges
	serif_count, anchor_ix := align_stem_edges(axis, metrics, group, scale, top_to_bottom, blue_anchor_ix, recorder)
	edges := axis.edges[:]
	// Special case for lowercase m
	if axis.dim == .Horizontal && (len(edges) == 6 || len(edges) == 12) {
		hint_lowercase_m(edges, group)
	}
	// Handle serifs and single segment edges
	if serif_count > 0 || anchor_ix == nil {
		align_remaining_edges(axis, group, top_to_bottom, serif_count, anchor_ix, recorder)
	}
}

// Align horizontal edges to blue zones.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3030>
@(private)
align_edges_to_blues :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	recorder: ^Hints_Recorder,
) -> Maybe(int) {
	// For default script group, only do vertical blues
	if group == .Default && axis.dim != .Vertical {
		return nil
	}
	anchor_ix: Maybe(int)
	for edge_ix in 0 ..< len(axis.edges) {
		edges := axis.edges[:]
		edge := &edges[edge_ix]
		if .Done in edge.flags {
			continue
		}
		edge2_ix := link_index(edge.link_ix)
		// If we have two neutral zones, skip one of them.
		if link_ix, ok := edge2_ix.?; ok && edge.blue_edge != nil {
			edge2 := &edges[link_ix]
			if edge2.blue_edge != nil {
				skipped: ^Edge
				if .Neutral in edge2.flags {
					skipped = edge2
				} else if .Neutral in edge.flags {
					skipped = edge
				}
				if skipped != nil {
					skipped.blue_edge = nil
					skipped.flags -= {.Neutral}
				}
			}
		}
		// Flip edges if the other is aligned to a blue zone
		blue: Scaled_Width
		edge1_ix: int
		if own, ok := edge.blue_edge.?; ok {
			blue, edge1_ix = own, edge_ix
		} else {
			link_ix := edge2_ix.? or_continue
			other := edges[link_ix].blue_edge.? or_continue
			blue, edge1_ix, edge2_ix = other, link_ix, edge_ix
		}
		// An edge whose linked edge is on a blue zone reaches it again
		// after the loop visited it directly. It is already on the zone,
		// so only its own linked edge remains to align, as FreeType
		// does, and the zone is not recorded twice.
		edge1 := &edges[edge1_ix]
		edge1_was_done := .Done in edge1.flags
		edge1.pos = blue.fitted
		edge1.flags |= {.Done}
		if recorder != nil && !edge1_was_done {
			hints_recorder_record_edge(
				recorder,
				axis.dim,
				.Blue_Anchor if anchor_ix == nil else .Blue,
				edge1_ix,
				edge_ix if anchor_ix == nil else nil,
				blue = edge1.blue_provenance,
			)
		}
		if stem_ix, ok := edge2_ix.?; ok && edges[stem_ix].blue_edge == nil {
			edges[stem_ix].flags |= {.Done}
			align_linked_edge(axis, metrics, group, scale, edge1_ix, stem_ix, recorder)
		}
		if anchor_ix == nil {
			anchor_ix = edge_ix
		}
	}
	return anchor_ix
}

// Align stem edges, trying to main relative order of stems in the glyph.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3123>
@(private = "file")
align_stem_edges :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	top_to_bottom_hinting: bool,
	anchor_ix: Maybe(int),
	recorder: ^Hints_Recorder,
) -> (
	serif_count: int,
	new_anchor_ix: Maybe(int),
) {
	new_anchor_ix = anchor_ix
	last_stem_pos: Maybe(i32)
	delta: i32
	// Now align all other stem edges
	// This code starts at: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3123>
	for edge_ix in 0 ..< len(axis.edges) {
		edges := axis.edges[:]
		edge := edges[edge_ix]
		if .Done in edge.flags {
			continue
		}
		// Skip all non-stem edges
		edge2_ix, linked := link_index(edge.link_ix).?
		if !linked {
			serif_count += 1
			continue
		}
		edge2 := edges[edge2_ix]
		// For CJK, skip stems that are too close. We'll deal with them later
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1912>
		if group != .Default {
			if last_pos, ok := last_stem_pos.?; ok && (edge.pos < last_pos + 64 || edge2.pos < last_pos + 64) {
				serif_count += 1
				continue
			}
		}
		// This should not happen, but match the C fallback.
		if edge2.blue_edge != nil {
			align_linked_edge(axis, metrics, group, scale, edge2_ix, edge_ix, recorder)
			edges[edge_ix].flags |= {.Done}
			continue
		}
		if group == .Default {
			// Now align the stem
			// Note: the branches here are reversed from the FreeType code
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3155>
			if anchor_edge_ix, ok := new_anchor_ix.?; ok {
				anchor := &edges[anchor_edge_ix]
				original_pos := anchor.pos + (edge.opos - anchor.opos)
				original_len := edge2.opos - edge.opos
				original_center := original_pos + (original_len >> 1)
				cur_len := stem_width(metrics, group, scale, original_len, 0, edge.flags, edge2.flags)
				if .Done in edge2.flags {
					edges[edge_ix].pos = edge2.pos - cur_len
				} else if cur_len < 96 {
					cur_pos1 := pix_round(original_center)
					u_off, d_off: i32 = 38, 26
					if cur_len <= 64 {
						u_off, d_off = 32, 32
					}
					delta1 := abs(original_center - (cur_pos1 - u_off))
					delta2 := abs(original_center - (cur_pos1 + d_off))
					if delta1 < delta2 {
						cur_pos1 -= u_off
					} else {
						cur_pos1 += d_off
					}
					edges[edge_ix].pos = cur_pos1 - cur_len / 2
					edges[edge2_ix].pos = cur_pos1 + cur_len / 2
				} else {
					cur_pos1 := pix_round(original_pos)
					delta1 := abs(cur_pos1 + (cur_len >> 1) - original_center)
					cur_pos2 := pix_round(original_pos + original_len) - cur_len
					delta2 := abs(cur_pos2 + (cur_len >> 1) - original_center)
					new_pos := cur_pos1 if delta1 < delta2 else cur_pos2
					edges[edge_ix].pos = new_pos
					edges[edge2_ix].pos = new_pos + cur_len
				}
				if recorder != nil {
					hints_recorder_record_edge(
						recorder,
						axis.dim,
						.Adjust if .Done in edge2.flags else .Stem,
						edge_ix,
						edge2_ix,
						lower_bound_ix = previous_index(edge_ix),
					)
				}
				edges[edge_ix].flags |= {.Done}
				edges[edge2_ix].flags |= {.Done}
				if edge_ix > 0 {
					adjust_link(edges, axis.dim, edge_ix, .Prev, top_to_bottom_hinting, recorder)
				}
			} else {
				// No stem has been aligned yet
				original_len := edge2.opos - edge.opos
				cur_len := stem_width(metrics, group, scale, original_len, 0, edge.flags, edge2.flags)
				// Some "voodoo" to specially round edges for small stem widths
				// 1px < width < 1.5px
				u_off, d_off: i32 = 38, 26
				if cur_len <= 64 {
					// width <= 1px
					u_off, d_off = 32, 32
				}
				if cur_len < 96 {
					original_center := edge.opos + (original_len >> 1)
					cur_pos1 := pix_round(original_center)
					error1 := abs(original_center - (cur_pos1 - u_off))
					error2 := abs(original_center - (cur_pos1 + d_off))
					if error1 < error2 {
						cur_pos1 -= u_off
					} else {
						cur_pos1 += d_off
					}
					edge_pos := cur_pos1 - cur_len / 2
					edges[edge_ix].pos = edge_pos
					edges[edge2_ix].pos = edge_pos + cur_len
				} else {
					edges[edge_ix].pos = pix_round(edge.opos)
				}
				edges[edge_ix].flags |= {.Done}
				if recorder != nil {
					hints_recorder_record_edge(recorder, axis.dim, .Anchor, edge_ix, edge2_ix)
				}
				align_linked_edge(axis, metrics, group, scale, edge_ix, edge2_ix, recorder)
				new_anchor_ix = edge_ix
			}
		} else {
			// More CJK divergence
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1937>
			if edge2_ix < edge_ix {
				last_stem_pos = edge.pos
				edges[edge_ix].flags |= {.Done}
				align_linked_edge(axis, metrics, group, scale, edge2_ix, edge_ix, recorder)
				continue
			}
			stem_delta := hint_normal_stem_cjk(axis, metrics, group, scale, edge_ix, edge2_ix, delta)
			if axis.dim != .Vertical && new_anchor_ix == nil {
				delta = stem_delta
			}
			new_anchor_ix = edge_ix
			edges[edge_ix].flags |= {.Done}
			edges[edge2_ix].flags |= {.Done}
			last_stem_pos = edges[edge2_ix].pos
		}
	}
	return serif_count, new_anchor_ix
}

// Make sure that lowercase m's maintain symmetry.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3365>
@(private = "file")
hint_lowercase_m :: proc(edges: []Edge, group: Script_Group) {
	edge1_ix, edge2_ix, edge3_ix := 1, 5, 9
	if len(edges) == 6 {
		edge1_ix, edge2_ix, edge3_ix = 0, 2, 4
	}
	edge1 := &edges[edge1_ix]
	edge2 := &edges[edge2_ix]
	edge3 := &edges[edge3_ix]
	dist1 := edge2.opos - edge1.opos
	dist2 := edge3.opos - edge2.opos
	span := abs(dist1 - dist2)
	if group != .Default {
		// CJK has additional conditions on the following...
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L2090>
		for ix in ([3]int{edge1_ix, edge2_ix, edge3_ix}) {
			if edges[ix].link_ix != u16(ix + 1) {
				return
			}
		}
	}
	if span < 8 {
		delta := edge3.pos - (2 * edge2.pos - edge1.pos)
		edge3.pos -= delta
		edge3.flags |= {.Done}
		if ix, ok := edge3.link_ix.?; ok {
			link := &edges[ix]
			link.pos -= delta
			link.flags |= {.Done}
		}
		// Move serifs along with the stem
		if len(edges) == 12 {
			edges[8].pos -= delta
			edges[11].pos -= delta
		}
	}
}

// Align serif and single segment edges.
@(private = "file")
align_remaining_edges :: proc(
	axis: ^Topo_Axis,
	group: Script_Group,
	top_to_bottom_hinting: bool,
	serif_count: int,
	anchor_ix: Maybe(int),
	recorder: ^Hints_Recorder,
) {
	serif_count := serif_count
	anchor_ix := anchor_ix
	edges := axis.edges[:]
	if group == .Default {
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3418>
		for &edge, edge_ix in edges {
			delta := i32(1000)
			if serif := edge_serif(&edge, edges); serif != nil {
				delta = abs(serif.opos - edge.opos)
			}
			if .Done in edge.flags {
				continue
			}
			action: Edge_Action
			edge2_ix, edge3_ix: Maybe(int)
			if delta < 64 + 16 {
				// delta is only < 1000 if edge.serif_ix is Some(_)
				serif_ix := int(edge.serif_ix.? or_else 0)
				align_serif_edge(axis, serif_ix, edge_ix)
				action, edge2_ix = .Serif, serif_ix
			} else if anchor_edge_ix, ok := anchor_ix.?; ok {
				completed := find_bounding_completed_edges(edges, edge_ix)
				before_ix, has_before := completed[0].?
				after_ix, has_after := completed[1].?
				if has_before && has_after {
					before := &edges[before_ix]
					after := &edges[after_ix]
					if after.opos == before.opos {
						edge.pos = before.pos
					} else {
						edge.pos =
							before.pos +
							fixed_mul_div(edge.opos - before.opos, after.pos - before.pos, after.opos - before.opos)
					}
					action, edge2_ix, edge3_ix = .Serif_Link1, before_ix, after_ix
				} else {
					anchor := &edges[anchor_edge_ix]
					edge.pos = anchor.pos + ((edge.opos - anchor.opos + 16) &~ 31)
					action = .Serif_Link2
				}
			} else {
				anchor_ix = edge_ix
				edge.pos = pix_round(edge.opos)
				action = .Serif_Anchor
			}
			if recorder != nil {
				upper_bound_ix: Maybe(int)
				if edge_ix + 1 < len(edges) && .Done in edges[edge_ix + 1].flags {
					upper_bound_ix = edge_ix + 1
				}
				hints_recorder_record_edge(
					recorder,
					axis.dim,
					action,
					edge_ix,
					edge2_ix,
					edge3_ix,
					previous_index(edge_ix),
					upper_bound_ix,
				)
			}
			edge.flags |= {.Done}
			adjust_link(edges, axis.dim, edge_ix, .Prev, top_to_bottom_hinting, recorder)
			adjust_link(edges, axis.dim, edge_ix, .Next, top_to_bottom_hinting, recorder)
		}
	} else {
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L2119>
		for &edge, edge_ix in edges {
			if .Done in edge.flags {
				continue
			}
			if serif_ix, ok := edge.serif_ix.?; ok {
				edge.flags |= {.Done}
				align_serif_edge(axis, int(serif_ix), edge_ix)
				serif_count = max(serif_count - 1, 0)
			}
		}
		if serif_count == 0 {
			return
		}
		for &edge, edge_ix in edges {
			if .Done in edge.flags {
				continue
			}
			completed := find_bounding_completed_edges(edges, edge_ix)
			before_ix, has_before := completed[0].?
			after_ix, has_after := completed[1].?
			if has_before && !has_after {
				align_serif_edge(axis, before_ix, edge_ix)
			} else if !has_before && has_after {
				align_serif_edge(axis, after_ix, edge_ix)
			} else if has_before && has_after {
				before := edges[before_ix]
				after := edges[after_ix]
				if after.fpos == before.fpos {
					edge.pos = before.pos
				} else {
					edge.pos =
						before.pos +
						fixed_mul_div(
							i32(edge.fpos) - i32(before.fpos),
							after.pos - before.pos,
							i32(after.fpos) - i32(before.fpos),
						)
				}
			}
		}
	}
}

@(private = "file")
Link_Dir :: enum u8 {
	Prev,
	Next,
}

// Helper to adjust links based on hinting direction.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3499>
@(private = "file")
adjust_link :: proc(
	edges: []Edge,
	dim: Dimension,
	edge_ix: int,
	link_dir: Link_Dir,
	top_to_bottom_hinting: bool,
	recorder: ^Hints_Recorder,
) {
	if edge_ix == 0 {
		return
	}
	edge := &edges[edge_ix]
	prev_edge := &edges[edge_ix - 1]
	edge2 := prev_edge
	if link_dir == .Next {
		// Don't adjust next edge if it's not done yet
		if edge_ix + 1 >= len(edges) || .Done not_in edges[edge_ix + 1].flags {
			return
		}
		edge2 = &edges[edge_ix + 1]
	}
	pos1 := edge.pos
	pos2 := edge2.pos
	order_check := pos1 > pos2 if (link_dir == .Prev) == top_to_bottom_hinting else pos1 < pos2
	if !order_check {
		return
	}
	if link := edge_link(edge, edges); link != nil && abs(link.pos - prev_edge.pos) > 16 {
		edge.pos = edge2.pos
		if recorder != nil {
			hints_recorder_record_edge(recorder, dim, .Bound, edge_ix)
		}
	}
}

// Returns the indices of the "completed" edges before and after the given
// edge index.
@(private = "file")
find_bounding_completed_edges :: proc(edges: []Edge, ix: int) -> [2]Maybe(int) {
	before_ix, after_ix: Maybe(int)
	#reverse for edge, before in edges[:ix] {
		if .Done in edge.flags {
			before_ix = before
			break
		}
	}
	for after in ix + 1 ..< len(edges) {
		if .Done in edges[after].flags {
			after_ix = after
			break
		}
	}
	return {before_ix, after_ix}
}

// Snap a scaled width to one of the standard widths.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2697>
@(private = "file")
snap_width :: proc(widths: []Scaled_Width, width: i32) -> i32 {
	best_dist := i32(64 + 32 + 2)
	ref_width := width
	for candidate in widths {
		dist := abs(width - candidate.scaled)
		if dist < best_dist {
			best_dist, ref_width = dist, candidate.scaled
		}
	}
	scaled := pix_round(ref_width)
	if width >= ref_width {
		return ref_width if width < scaled + 48 else width
	}
	return ref_width if width > scaled - 48 else width
}

// Compute the snapped width of a given stem.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2746>
@(private)
stem_width :: proc(
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	width: i32,
	base_delta: i32,
	base_flags: Topo_Flags,
	stem_flags: Topo_Flags,
) -> i32 {
	if .Stem_Adjust not_in scale.flags || (group == .Default && metrics.width_metrics.is_extra_light) {
		return width
	}
	is_vertical := metrics.dim == .Vertical
	sign := i32(-1) if width < 0 else i32(1)
	dist := abs(width)
	if (is_vertical && .Vertical_Snap not_in scale.flags) || (!is_vertical && .Horizontal_Snap not_in scale.flags) {
		// Do smooth hinting
		if group == .Default {
			if .Serif in stem_flags && is_vertical && (dist < 3 * 64) {
				// Don't touch widths of serifs
				return dist * sign
			}
			if .Round in base_flags {
				if dist < 80 {
					dist = 64
				}
			} else if dist < 56 {
				dist = 56
			}
		}
		if len(metrics.widths) != 0 {
			// Compare to standard width
			min_width := metrics.widths[0].scaled
			if abs(dist - min_width) < 40 {
				return max(min_width, 48) * sign
			}
			if group == .Default {
				// Default/Latin behavior
				// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2809>
				if dist < 3 * 64 {
					delta := dist & 63
					dist &= -64
					if delta < 10 {
						dist += delta
					} else if delta < 32 {
						dist += 10
					} else if delta < 54 {
						dist += 54
					} else {
						dist += delta
					}
				} else {
					new_base_delta: i32
					if (width > 0 && base_delta > 0) || (width < 0 && base_delta < 0) {
						if scale.size < 10 {
							new_base_delta = base_delta
						} else if scale.size < 30 {
							new_base_delta = (base_delta * support.saturating_cast(i32, 30 - scale.size)) / 20
						}
					}
					dist = pix_round(dist - abs(new_base_delta))
				}
			}
		}
		if group != .Default {
			// Divergent CJK behavior
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1544>
			if dist < 54 {
				dist += (54 - dist) / 2
			} else if dist < 3 * 64 {
				delta := dist & 63
				dist &= -64
				if delta < 10 {
					dist += delta
				} else if delta < 22 {
					dist += 10
				} else if delta < 42 {
					dist += delta
				} else if delta < 54 {
					dist += 54
				} else {
					dist += delta
				}
			}
		}
	} else {
		// Do strong hinting: snap to integer pixels
		original_dist := dist
		dist = snap_width(metrics.widths[:], dist)
		if is_vertical {
			// Always round to integers in the vertical case
			dist = pix_floor(dist + 16) if dist >= 64 else 64
		} else if .Mono in scale.flags {
			// Mono horizontal hinting: snap to integer with different
			// threshold
			dist = 64 if dist < 64 else pix_round(dist)
		} else {
			// Smooth horizontal hinting: strengthen small stems, round
			// stems whose size is between 1 and 2 pixels
			if dist < 48 {
				dist = (dist + 64) >> 1
			} else if dist < 128 {
				// Only round to integer if distortion is less than
				// 1/4 pixel
				dist = pix_floor(dist + 22)
				if group == .Default {
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2914>
					if abs(dist - original_dist) >= 16 {
						dist = original_dist
						if dist < 48 {
							dist = (dist + 64) >> 1
						}
					}
				}
			} else {
				// Round otherwise to prevent color fringes in LCD mode
				dist = pix_round(dist)
			}
		}
	}
	return dist * sign
}

// Align one stem edge relative to previous stem edge.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2943>
@(private = "file")
align_linked_edge :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	base_edge_ix: int,
	stem_edge_ix: int,
	recorder: ^Hints_Recorder,
) {
	edges := axis.edges[:]
	base_edge := &edges[base_edge_ix]
	stem_edge := &edges[stem_edge_ix]
	width := stem_edge.opos - base_edge.opos
	base_delta := base_edge.pos - base_edge.opos
	fitted_width := stem_width(metrics, group, scale, width, base_delta, base_edge.flags, stem_edge.flags)
	stem_edge.pos = base_edge.pos + fitted_width
	if recorder != nil {
		hints_recorder_record_edge(recorder, axis.dim, .Link, base_edge_ix, stem_edge_ix)
	}
}

// Shift the serif edge by the adjustment made to base edge.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2975>
@(private = "file")
align_serif_edge :: proc(axis: ^Topo_Axis, base_edge_ix: int, serif_edge_ix: int) {
	edges := axis.edges[:]
	base_edge := &edges[base_edge_ix]
	serif_edge := &edges[serif_edge_ix]
	serif_edge.pos = base_edge.pos + (serif_edge.opos - base_edge.opos)
}

// Adjusts both edges of a stem and returns the delta.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1678>
@(private)
hint_normal_stem_cjk :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	group: Script_Group,
	scale: ^Scale,
	edge_ix: int,
	edge2_ix: int,
	anchor: i32,
) -> i32 {
	edge := &axis.edges[edge_ix]
	edge2 := &axis.edges[edge2_ix]
	do_stem_adjust := .Stem_Adjust in scale.flags
	threshold_delta: i32
	if !do_stem_adjust {
		threshold_delta = MAX_HORIZONTAL_GAP if axis.dim == .Vertical else MAX_VERTICAL_GAP
		if !(.Round in edge.flags && .Round in edge2.flags) {
			threshold_delta /= 3
		}
	}
	threshold := 64 - threshold_delta
	original_len := edge2.opos - edge.opos
	cur_len := stem_width(metrics, group, scale, original_len, 0, edge.flags, edge2.flags)
	original_center := (edge.opos + edge2.opos) / 2 + anchor
	cur_pos := original_center - cur_len / 2
	delta := cjk_stem_delta(cur_pos, cur_len, threshold)
	if !do_stem_adjust {
		delta = clamp(delta, -MAX_DELTA_ABS, MAX_DELTA_ABS)
	}
	adjustment := cur_pos + delta
	if edge.opos < edge2.opos {
		edge.pos = adjustment
		edge2.pos = adjustment + cur_len
	} else {
		edge2.pos = adjustment
		edge.pos = adjustment + cur_len
	}
	return delta
}

// How far to move a stem of length `cur_len`, whose first edge is at
// `cur_pos1`, to fit one of its edges to the pixel grid. Zero leaves it.
@(private = "file")
cjk_stem_delta :: proc(cur_pos1: i32, cur_len: i32, threshold: i32) -> i32 {
	cur_pos2 := cur_pos1 + cur_len
	d_off1 := cur_pos1 - pix_floor(cur_pos1)
	d_off2 := cur_pos2 - pix_floor(cur_pos2)
	if d_off1 == 0 || d_off2 == 0 {
		return 0
	}
	u_off1 := 64 - d_off1
	u_off2 := 64 - d_off2
	if cur_len <= threshold {
		if d_off2 >= cur_len {
			return 0
		}
		return u_off1 if u_off1 <= d_off2 else -d_off2
	}
	if threshold < 64 && (d_off1 >= threshold || u_off1 >= threshold || d_off2 >= threshold || u_off2 >= threshold) {
		return 0
	}
	offset := cur_len & 63
	if offset < 32 {
		if u_off1 <= offset || d_off2 <= offset {
			return 0
		}
	} else {
		offset = 64 - threshold
	}
	d_off1 = threshold - u_off1
	u_off1 -= offset
	u_off2 = threshold - d_off2
	d_off2 -= offset
	if d_off1 <= u_off1 {
		u_off1 = -d_off1
	}
	if d_off2 <= u_off2 {
		u_off2 = -d_off2
	}
	return u_off1 if abs(u_off1) <= abs(u_off2) else u_off2
}

// Limits of `hint_normal_stem_cjk`, in 1/64 pixels.
@(private = "file")
MAX_HORIZONTAL_GAP :: i32(9)
@(private = "file")
MAX_VERTICAL_GAP :: i32(15)
@(private = "file")
MAX_DELTA_ABS :: i32(14)

@(private = "file")
link_index :: proc(ix: Maybe(u16)) -> Maybe(int) {
	if ix, ok := ix.?; ok {
		return int(ix)
	}
	return nil
}

// The index before `ix`, nil for the first.
@(private = "file")
previous_index :: proc(ix: int) -> Maybe(int) {
	return ix - 1 if ix > 0 else nil
}
