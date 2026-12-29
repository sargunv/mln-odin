package mln_third_party_skrifa

import "core:strings"

// What `compute_widths` returns for one dimension.
@(private)
Compute_Widths_Result :: struct {
	metrics: Width_Metrics,
	widths:  Unscaled_Widths, // Owned.
}

// Compute all stem widths and initialize standard width and height for the
// given script.
//
// Returns width metrics and unscaled widths for each dimension.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L54>
//
// The widths are memory from `allocator`; free each array with `delete`.
@(private)
compute_widths :: proc(
	shaper: ^Shaper,
	style: ^Style_Class,
	quirks: Quirks_Mode,
	allocator := context.allocator,
) -> [2]Compute_Widths_Result {
	result: [2]Compute_Widths_Result
	for &dimension in result {
		dimension.widths = make(Unscaled_Widths, allocator)
	}
	context_ := shaper.context_
	units_per_em := autohint_context_units_per_em(context_)
	outline := outline_default(allocator)
	defer outline_destroy(&outline)
	axis := topo_axis_default(allocator)
	defer topo_axis_destroy(&axis)
	cluster_shaper := shaper_cluster_shaper(shaper, style, allocator)
	defer cluster_shaper_destroy(&cluster_shaper)
	shaped_cluster := make(Shaped_Cluster, allocator)
	defer delete(shaped_cluster)
	// We take the first available glyph from the standard character set.
	filled := false
	for cluster in strings.split(style.script.std_chars, " ", context.temp_allocator) {
		cluster_shaper_shape(&cluster_shaper, cluster, &shaped_cluster)
		// Reject input that maps to more than a single glyph
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L128>
		if len(shaped_cluster) != 1 || u32(shaped_cluster[0].id) == 0 {
			continue
		}
		_, ok, err := autohint_context_fill_outline(context_, shaped_cluster[0].id, &outline, quirks)
		if ok {
			filled = err == nil
			break
		}
	}
	if filled && len(outline.points) != 0 {
		// Now process each dimension
		for dim in Dimension {
			widths := &result[int(dim)].widths
			topo_axis_reset(&axis, dim, outline.orientation)
			// Segment computation for widths always uses the default
			// script group
			compute_segments(&outline, &axis, .Default)
			link_segments(&outline, &axis, 0, .Default, nil)
			segments := axis.segments[:]
			for segment, ix in segments {
				segment_ix := u16(ix)
				link_ix := segment.link_ix.? or_continue
				link := &segments[link_ix]
				if link_ix > segment_ix && link.link_ix == segment_ix {
					if len(widths) >= MAX_WIDTHS {
						break
					}
					append(widths, abs(i32(segment.pos) - i32(link.pos)))
				}
			}
			// FreeTypes `af_sort_and_quantize_widths()` has the side effect
			// of always updating the width count to 1 when we don't find
			// any...
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L121>
			if len(widths) == 0 {
				append(widths, 0)
			}
			// The value 100 is heuristic
			sort_and_quantize_widths(widths, units_per_em / 100)
		}
	}
	for &dimension in result {
		metrics, widths := &dimension.metrics, dimension.widths[:]
		// Now set derived values
		stdw := widths[0] if len(widths) != 0 else derived_constant(units_per_em, 50)
		// Heuristic value of 20% of the smallest width
		metrics.edge_distance_threshold = stdw / 5
		metrics.standard_width = stdw
		metrics.is_extra_light = false
	}
	return result
}
