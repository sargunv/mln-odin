package mln_third_party_skrifa

// Edge detection.
//
// Edges are sets of segments that all lie within a threshold based on
// stem widths.
//
// Here we compute edges from the segment list, assign properties (round,
// serif, links) and then associate them with blue zones.

// Links segments to edges, using feature analysis for selection.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2128>
@(private)
compute_edges :: proc(
	axis: ^Topo_Axis,
	metrics: ^Scaled_Axis_Metrics,
	top_to_bottom_hinting: bool,
	y_scale: i32,
	group: Script_Group,
) {
	clear(&axis.edges)
	scale := metrics.scale
	// This is always passed as 0 in functions that take hinting direction
	// in CJK
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1114>
	is_top_to_bottom := top_to_bottom_hinting && axis.dim != .Horizontal && group == .Default
	// Ignore horizontal segments less than 1 pixel in length
	segment_length_threshold := fixed_div(64, y_scale) if axis.dim == .Horizontal else 0
	// Also ignore segments with a width delta larger than 0.5 pixels
	segment_width_threshold := fixed_div(32, scale)
	// Ensure that edge distance threshold is less than or equal to
	// 0.25 pixels
	initial_threshold := metrics.width_metrics.edge_distance_threshold
	EDGE_DISTANCE_THRESHOLD_MAX :: i32(64 / 4)
	edge_distance_threshold: i32
	if group == .Default {
		edge_distance_threshold = fixed_div(
			min(fixed_mul(initial_threshold, scale), EDGE_DISTANCE_THRESHOLD_MAX),
			scale,
		)
	} else {
		// CJK uses a slightly different computation here
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1043>
		threshold := fixed_mul(initial_threshold, scale)
		if threshold > EDGE_DISTANCE_THRESHOLD_MAX {
			edge_distance_threshold = fixed_div(EDGE_DISTANCE_THRESHOLD_MAX, scale)
		} else {
			edge_distance_threshold = initial_threshold
		}
	}
	// Now build the sorted table of edges by looping over all segments
	// to find a matching edge, adding a new one if not found.
	for segment_ix in 0 ..< len(axis.segments) {
		segment := &axis.segments[segment_ix]
		if group == .Default {
			// Ignore segments that are too short, too wide or direction-less
			if i32(segment.height) < segment_length_threshold ||
			   i32(segment.delta) > segment_width_threshold ||
			   segment.dir == .None {
				continue
			}
			// Ignore serif edges that are smaller than 1.5 pixels
			if segment.serif_ix != nil && (2 * i32(segment.height)) < (3 * segment_length_threshold) {
				continue
			}
		}
		// Look for a corresponding edge for this segment
		best_dist := max(i32)
		best_edge_ix: Maybe(int)
		edge_loop: for edge_ix in 0 ..< len(axis.edges) {
			edge := &axis.edges[edge_ix]
			dist := abs(i32(segment.pos) - i32(edge.fpos))
			if dist < edge_distance_threshold && edge.dir == segment.dir && dist < best_dist {
				if group == .Default {
					best_edge_ix = edge_ix
					break
				}
				// For CJK, we add some additional checks
				// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1073>
				if link := segment_link(segment, axis.segments[:]); link != nil {
					// Check whether all linked segments of the candidate edge
					// can make a single edge
					first_ix := edge.first_ix
					seg1 := &axis.segments[first_ix]
					dist2 := i32(0)
					for {
						if link1 := segment_link(seg1, axis.segments[:]); link1 != nil {
							dist2 = abs(i32(link.pos) - i32(link1.pos))
							if dist2 >= edge_distance_threshold {
								break
							}
						}
						if seg1.edge_next_ix == first_ix {
							break
						}
						next := segment_next_in_edge(seg1, axis.segments[:])
						if next == nil {
							break
						}
						seg1 = next
					}
					if dist2 >= edge_distance_threshold {
						continue edge_loop
					}
				}
				best_dist = dist
				best_edge_ix = edge_ix
			}
		}
		if edge_ix, ok := best_edge_ix.?; ok {
			topo_axis_append_segment_to_edge(axis, segment_ix, edge_ix)
		} else {
			// We couldn't find an edge, so add a new one for this segment
			opos := fixed_mul(i32(segment.pos), scale)
			edge := Edge {
				fpos     = segment.pos,
				opos     = opos,
				pos      = opos,
				dir      = segment.dir,
				first_ix = u16(segment_ix),
				last_ix  = u16(segment_ix),
			}
			topo_axis_insert_edge(axis, edge, is_top_to_bottom)
			axis.segments[segment_ix].edge_next_ix = u16(segment_ix)
		}
	}
	if group == .Default {
		// Loop again to find single point segments without a direction and
		// associate them with an existing edge if possible
		for segment_ix in 0 ..< len(axis.segments) {
			segment := &axis.segments[segment_ix]
			if segment.dir != .None {
				continue
			}
			// Try to find an edge that coincides with this segment within the
			// threshold
			for edge, edge_ix in axis.edges {
				if abs(i32(segment.pos) - i32(edge.fpos)) < edge_distance_threshold {
					// We found an edge, link everything up
					topo_axis_append_segment_to_edge(axis, segment_ix, edge_ix)
					break
				}
			}
		}
	}
	link_segments_to_edges(axis)
	compute_edge_properties(axis)
}

// Edges get reordered as they're built so we need to assign edge indices to
// segments in a second pass.
@(private = "file")
link_segments_to_edges :: proc(axis: ^Topo_Axis) {
	segments := axis.segments[:]
	for edge, edge_ix in axis.edges {
		ix := int(edge.first_ix)
		last_ix := int(edge.last_ix)
		for {
			segment := &segments[ix]
			segment.edge_ix = u16(edge_ix)
			if ix == last_ix {
				break
			}
			ix = int(segment.edge_next_ix.? or_else edge.last_ix)
		}
	}
}

// Compute the edge properties based on the series of segments that make
// up the edge.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2339>
@(private = "file")
compute_edge_properties :: proc(axis: ^Topo_Axis) {
	edges := axis.edges[:]
	segments := axis.segments[:]
	for edge_ix in 0 ..< len(edges) {
		roundness := 0
		straightness := 0
		segment_ix := int(edges[edge_ix].first_ix)
		last_segment_ix := int(edges[edge_ix].last_ix)
		for {
			// This loop can modify the current edge, so make sure we
			// reload it here
			edge := edges[edge_ix]
			segment := &segments[segment_ix]
			next_segment_ix := segment.edge_next_ix
			// Check roundness
			if .Round in segment.flags {
				roundness += 1
			} else {
				straightness += 1
			}
			// Check for serifs
			is_serif := false
			if serif_ix, ok := segment.serif_ix.?; ok {
				serif := &segments[serif_ix]
				is_serif = serif.edge_ix != nil && serif.edge_ix != u16(edge_ix)
			}
			// Check for links
			has_link := false
			if link_ix, ok := segment.link_ix.?; ok {
				has_link = segments[link_ix].edge_ix != nil
			}
			if is_serif || has_link {
				edge2_ix, segment2_ix := edge.link_ix, segment.link_ix
				if is_serif {
					edge2_ix, segment2_ix = edge.serif_ix, segment.serif_ix
				}
				if ix, ok := segment2_ix.?; ok {
					segment2 := &segments[ix]
					if linked_ix, has_edge2 := edge2_ix.?; has_edge2 {
						edge2 := &edges[linked_ix]
						edge_delta := abs(i32(edge.fpos) - i32(edge2.fpos))
						segment_delta := abs(i32(segment.pos) - i32(segment2.pos))
						if segment_delta < edge_delta {
							edge2_ix = segment2.edge_ix
						}
					} else {
						edge2_ix = segment2.edge_ix
					}
				}
				if is_serif {
					edges[edge_ix].serif_ix = edge2_ix
					// A serif segment has an edge, checked above.
					if ix, ok := edge2_ix.?; ok {
						edges[ix].flags |= {.Serif}
					}
				} else {
					edges[edge_ix].link_ix = edge2_ix
				}
			}
			if segment_ix == last_segment_ix {
				break
			}
			segment_ix = int(next_segment_ix.? or_else u16(last_segment_ix))
		}
		edge := &edges[edge_ix]
		edge.flags = {}
		if roundness > 0 && roundness >= straightness {
			edge.flags |= {.Round}
		}
		// Drop serifs for linked edges
		if edge.serif_ix != nil && edge.link_ix != nil {
			edge.serif_ix = nil
		}
	}
}

// Compute all edges which lie within blue zones.
//
// For Latin, this is only done for the vertical axis.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2503>
@(private)
compute_blue_edges :: proc(
	axis: ^Topo_Axis,
	scale: ^Scale,
	unscaled_blues: []Unscaled_Blue,
	blues: []Scaled_Blue,
	group: Script_Group,
) {
	// For the default script group, don't compute blues in the horizontal
	// direction
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3572>
	if axis.dim != .Vertical && group == .Default {
		return
	}
	axis_scale := scale.x_scale if axis.dim == .Horizontal else scale.y_scale
	// Initial threshold
	initial_best_dest := min(fixed_mul(scale.units_per_em / 40, axis_scale), 64 / 2)
	for &edge in axis.edges {
		best_blue: Maybe(Scaled_Width)
		best_is_neutral := false
		best_blue_idx := u16(0)
		best_blue_is_shoot := false
		// Initial threshold as a fraction of em size with a max distance
		// of 0.5 pixels
		best_dist := initial_best_dest
		for blue_ix in 0 ..< min(len(unscaled_blues), len(blues)) {
			unscaled_blue := &unscaled_blues[blue_ix]
			blue := &blues[blue_ix]
			// Ignore inactive blue zones
			if !blue.is_active {
				continue
			}
			is_top := blue_zones_is_top_like(blue.zones)
			is_neutral := blue_zones_is_neutral(blue.zones)
			is_major_dir := edge.dir == axis.major_dir
			// Both directions are handled for neutral blues
			if is_top != is_major_dir || is_neutral {
				// Compare to reference position
				ref_pos, matching_blue := unscaled_blue.position, blue.position
				if group != .Default {
					// For CJK, we take the blue with the smallest delta
					// from the edge
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1356>
					if abs(i32(edge.fpos) - unscaled_blue.position) > abs(i32(edge.fpos) - unscaled_blue.overshoot) {
						ref_pos, matching_blue = unscaled_blue.overshoot, blue.overshoot
					}
				}
				dist := fixed_mul(abs(i32(edge.fpos) - ref_pos), axis_scale)
				if dist < best_dist {
					best_dist = dist
					best_blue = matching_blue
					best_is_neutral = is_neutral
					best_blue_idx = u16(blue_ix)
					best_blue_is_shoot = false
				}
				if group == .Default {
					// Now compare to overshoot position for the default script
					// group
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2579>
					if .Round in edge.flags && dist != 0 && !is_neutral {
						is_under_ref := i32(edge.fpos) < unscaled_blue.position
						if is_top != is_under_ref {
							shoot_dist := fixed_mul(abs(i32(edge.fpos) - unscaled_blue.overshoot), axis_scale)
							if shoot_dist < best_dist {
								best_dist = shoot_dist
								best_blue = blue.overshoot
								best_is_neutral = is_neutral
								best_blue_idx = u16(blue_ix)
								best_blue_is_shoot = true
							}
						}
					}
				}
			}
		}
		if best_blue != nil {
			edge.blue_edge = best_blue
			edge.blue_provenance = Blue_Provenance {
				index    = best_blue_idx,
				is_shoot = best_blue_is_shoot,
			}
			if best_is_neutral {
				edge.flags |= {.Neutral}
			}
		}
	}
}
