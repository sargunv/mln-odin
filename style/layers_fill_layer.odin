package mln_style

import mln_wire "mln:wire"

// The `fill` layer type.
//
// A marker, never a value: `Layer_Style(Fill)` reads the types of its fields.
Fill :: struct {
	layout:        Fill_Layout_Properties(.Unevaluated),
	paint:         Fill_Paint_Properties(.Transitionable),
	transitioning: Fill_Paint_Properties(.Transitioning),
	evaluated:     Fill_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

FILL_INFO :: Layer_Type_Info {
	name      = "fill",
	source    = .Geometry,
	from_json = true,
}

// The type of a `fill` layer. Not written after start.
fill_style_layer_type := Style_Layer_Type_Type(Fill) {
	INFO = FILL_INFO,
	REPAINT_ROWS = true,
	paint_lays_out = fill_paint_lays_out,
	layer_blend = fill_layer_blend,
	clone_layout = fill_layout_properties_clone,
	destroy_layout = fill_layout_properties_destroy,
	clone_paint = fill_paint_properties_clone,
	destroy_paint = fill_paint_properties_destroy,
	layout_set = {
		table = &fill_layout_properties_table,
		field = fill_layout_properties_field,
		dependencies = fill_layout_properties_dependencies,
		collect_global_state_refs = fill_layout_properties_collect_global_state_refs,
		collect_host_function_refs = fill_layout_properties_collect_host_function_refs,
		write = fill_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Fill_Layout_Properties(.Unevaluated), ok: bool) {
			return fill_layout_properties_read(Fill_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &fill_paint_properties_table,
		field = fill_paint_properties_field,
		untransitioned = fill_paint_properties_untransitioned,
		transitioned = fill_paint_properties_transitioned,
		evaluate_with_previous = fill_paint_properties_evaluate_with_previous,
		has_transition = fill_paint_properties_has_transition,
		dependencies = fill_paint_properties_dependencies,
		evaluated_dependencies = fill_paint_properties_dependencies,
		constants_mask = fill_paint_properties_constants_mask,
		has_feature_transition = fill_paint_properties_has_feature_transition,
		same_for_layout = fill_paint_properties_same_for_layout,
		equal_evaluated = fill_paint_properties_equal,
		collect_evaluated_global_state_refs = fill_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = fill_paint_properties_collect_host_function_refs,
		write = fill_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Fill_Paint_Properties(.Transitionable), ok: bool) {
			return fill_paint_properties_read(Fill_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = fill_paint_properties_clone,
		destroy_transitioning = fill_paint_properties_destroy,
		clone_evaluated = fill_paint_properties_clone,
		destroy_evaluated = fill_paint_properties_destroy,
		write_evaluated = fill_paint_properties_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Fill_Paint_Properties(.Possibly_Evaluated), ok: bool) {
			return fill_paint_properties_read(Fill_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}

// Fills round their corners and build outline geometry only in tiles laid
// out to, so turning either on lays them out again. Turning either off
// doesn't: rounded tiles draw sharp corners at 0 (and a transition down
// to 0 moves along their arcs), and outlined tiles can skip drawing
// outlines.
@(private = "file")
fill_paint_lays_out :: proc(before, after: ^Layer_Style(Fill)) -> bool {
	return (!rounds_corners(before) && rounds_corners(after)) || (!needs_outlines(before) && needs_outlines(after))
}

@(private = "file")
fill_layer_blend :: proc(paint: ^Fill_Paint_Properties(.Possibly_Evaluated)) -> Layer_Blend_Type {
	return evaluated_uniform(&paint.fill_layer_blend)
}

// Whether a fill layer may round its polygons' corners: whether its
// `fill-rounded-corner-distance` is anything but undefined or 0.
@(require_results)
rounds_corners :: proc(style: ^Layer_Style(Fill)) -> bool {
	switch distance in style.paint.fill_rounded_corner_distance.value {
	case Property_Value_Undefined:
		return false
	case f32:
		return distance > 0.0
	case Property_Expression(f32):
		return true
	}
	return false
}

// Whether a fill layer may draw outlines: whether `fill-antialias` is not
// constant `false`, and it doesn't suppress outlines by setting both
// `fill-pattern` and `fill-outline-color`.
@(require_results)
needs_outlines :: proc(style: ^Layer_Style(Fill)) -> bool {
	if antialias, ok := style.paint.fill_antialias.value.(bool); ok && !antialias {
		return false
	}
	return(
		property_value_is_undefined(&style.paint.fill_pattern.value) ||
		property_value_is_undefined(&style.paint.fill_outline_color.value) \
	)
}
