package mln_third_party_skrifa

// Captures adjusted horizontal scale and outer edge positions to be used
// for horizontal metrics adjustments.
@(private)
Edge_Metrics :: struct {
	left_opos:  i32,
	left_pos:   i32,
	right_opos: i32,
	right_pos:  i32,
}

// What a hinting pass gives for the glyph's horizontal metrics.
@(private)
Hinted_Metrics :: struct {
	x_scale:      i32,
	// This will be nil when we've identified fewer than two horizontal
	// edges in the outline. This will occur for empty outlines and outlines
	// that are degenerate (all x coordinates have the same value, within
	// a threshold). In these cases, horizontal metrics will not be adjusted.
	edge_metrics: Maybe(Edge_Metrics),
}

// Applies the complete hinting process to a latin outline.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L3554>
@(private)
hint_outline :: proc(
	outline: ^Outline,
	metrics: ^Unscaled_Style_Metrics,
	scale: ^Scale,
	glyph_style: Maybe(Glyph_Style),
) -> Hinted_Metrics {
	// Without a recorder the plan holds no axes, so there is nothing to free.
	return hint_outline_impl(outline, metrics, scale, glyph_style, nil).hinted_metrics
}

// What a hinting pass computed. Destroy with `hinted_plan_destroy`.
@(private)
Hinted_Plan :: struct {
	hinted_metrics: Hinted_Metrics,
	// Each dimension's edges and segments after hinting; nil for one that was
	// not hinted, and for both when the pass had no recorder.
	axes:           [2]Maybe(Topo_Axis), // Owned.
}

// Frees the axes.
@(private)
hinted_plan_destroy :: proc(self: ^Hinted_Plan) {
	for &slot in self.axes {
		if axis, ok := &slot.?; ok {
			topo_axis_destroy(axis)
		}
	}
	self^ = {}
}

// Only the tests of the recorder and of the plan's axes call it.
when ODIN_TEST {
	// Applies the complete hinting process as `hint_outline` does, with the
	// quirks of the ahead of time hinter, and records it into `recorder`.
	//
	// Returns memory from `allocator`; free with `hinted_plan_destroy`.
	@(private)
	hint_outline_with_recorder :: proc(
		outline: ^Outline,
		metrics: ^Unscaled_Style_Metrics,
		scale: ^Scale,
		glyph_style: Maybe(Glyph_Style),
		recorder: ^Hints_Recorder,
		allocator := context.allocator,
	) -> Hinted_Plan {
		return hint_outline_impl(outline, metrics, scale, glyph_style, recorder, allocator)
	}
}

// The whole pass. A nil `recorder` records nothing.
//
// Returns memory from `allocator` when it has a recorder; free with
// `hinted_plan_destroy`.
@(private = "file")
hint_outline_impl :: proc(
	outline: ^Outline,
	metrics: ^Unscaled_Style_Metrics,
	scale: ^Scale,
	glyph_style: Maybe(Glyph_Style),
	recorder: ^Hints_Recorder,
	allocator := context.allocator,
) -> Hinted_Plan {
	quirks := Quirks_Mode.Aot if recorder != nil else Quirks_Mode.Jit
	scaled_metrics := scale_style_metrics(metrics, scale^, quirks, context.temp_allocator)
	defer scaled_style_metrics_destroy(&scaled_metrics)
	new_scale := &scaled_metrics.scale
	axis := topo_axis_default(context.temp_allocator)
	defer topo_axis_destroy(&axis)
	hint_top_to_bottom := unscaled_style_metrics_style_class(metrics).script.hint_top_to_bottom
	outline_scale(outline, new_scale)
	plan := Hinted_Plan {
		hinted_metrics = {x_scale = new_scale.x_scale},
	}
	group := unscaled_style_metrics_style_class(metrics).script.group
	// For default script group, we don't proceed with hinting if we're
	// missing alignment zones. FreeType swaps in a "dummy" hinter here
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afglobal.c#L475>
	if group == .Default && len(scaled_metrics.axes[1].blues) == 0 {
		return plan
	}
	for dim in Dimension {
		if (dim == .Horizontal && .No_Horizontal in new_scale.flags) ||
		   (dim == .Vertical && .No_Vertical in new_scale.flags) {
			continue
		}
		unscaled_axis := &metrics.axes[int(dim)]
		scaled_axis := &scaled_metrics.axes[int(dim)]
		topo_axis_reset(&axis, dim, outline.orientation)
		compute_segments(outline, &axis, group)
		link_segments(outline, &axis, scaled_axis.scale, group, unscaled_axis_metrics_max_width(unscaled_axis))
		compute_edges(&axis, scaled_axis, hint_top_to_bottom, new_scale.y_scale, group)
		if dim == .Vertical {
			style, has_style := glyph_style.?
			if group != .Default || !has_style || !glyph_style_is_non_base(style) {
				compute_blue_edges(&axis, new_scale, unscaled_axis.blues[:], scaled_axis.blues[:], group)
			}
		} else {
			plan.hinted_metrics.x_scale = scaled_metrics.axes[0].scale
		}
		hint_edges(&axis, scaled_axis, group, new_scale, hint_top_to_bottom, recorder)
		align_edge_points(outline, &axis, group, new_scale)
		align_strong_points(outline, &axis, recorder)
		align_weak_points(outline, dim)
		if dim == .Horizontal && len(axis.edges) > 1 {
			left := &axis.edges[0]
			right := &axis.edges[len(axis.edges) - 1]
			plan.hinted_metrics.edge_metrics = Edge_Metrics {
				left_pos   = left.pos,
				left_opos  = left.opos,
				right_pos  = right.pos,
				right_opos = right.opos,
			}
		}
		if recorder != nil {
			plan.axes[int(dim)] = topo_axis_clone(&axis, allocator)
		}
	}
	return plan
}
