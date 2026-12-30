package mln_style

import mln_wire "mln:wire"

// The `line` layer type.
//
// A marker, never a value: `Layer_Style(Line)` reads the types of its fields.
Line :: struct {
	layout:        Line_Layout_Properties(.Unevaluated),
	paint:         Line_Paint_Properties(.Transitionable),
	transitioning: Line_Paint_Properties(.Transitioning),
	evaluated:     Line_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

LINE_INFO :: Layer_Type_Info {
	name      = "line",
	source    = .Geometry,
	from_json = true,
}

// The type of a `line` layer. Not written after start.
line_style_layer_type := Style_Layer_Type_Type(Line) {
	INFO = LINE_INFO,
	REPAINT_ROWS = true,
	layer_blend = line_layer_blend,
	clone_layout = line_layout_properties_clone,
	destroy_layout = line_layout_properties_destroy,
	clone_paint = line_paint_properties_clone,
	destroy_paint = line_paint_properties_destroy,
	layout_set = {
		table = &line_layout_properties_table,
		field = line_layout_properties_field,
		dependencies = line_layout_properties_dependencies,
		collect_global_state_refs = line_layout_properties_collect_global_state_refs,
		collect_host_function_refs = line_layout_properties_collect_host_function_refs,
		write = line_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Line_Layout_Properties(.Unevaluated), ok: bool) {
			return line_layout_properties_read(Line_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &line_paint_properties_table,
		field = line_paint_properties_field,
		untransitioned = line_paint_properties_untransitioned,
		transitioned = line_paint_properties_transitioned,
		evaluate_with_previous = line_paint_properties_evaluate_with_previous,
		has_transition = line_paint_properties_has_transition,
		dependencies = line_paint_properties_dependencies,
		evaluated_dependencies = line_paint_properties_dependencies,
		constants_mask = line_paint_properties_constants_mask,
		has_feature_transition = line_paint_properties_has_feature_transition,
		same_for_layout = line_paint_properties_same_for_layout,
		equal_evaluated = line_paint_properties_equal,
		collect_evaluated_global_state_refs = line_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = line_paint_properties_collect_host_function_refs,
		write = line_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Line_Paint_Properties(.Transitionable), ok: bool) {
			return line_paint_properties_read(Line_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = line_paint_properties_clone,
		destroy_transitioning = line_paint_properties_destroy,
		clone_evaluated = line_paint_properties_clone,
		destroy_evaluated = line_paint_properties_destroy,
		write_evaluated = line_paint_properties_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Line_Paint_Properties(.Possibly_Evaluated), ok: bool) {
			return line_paint_properties_read(Line_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}

@(private = "file")
line_layer_blend :: proc(paint: ^Line_Paint_Properties(.Possibly_Evaluated)) -> Layer_Blend_Type {
	return evaluated_uniform(&paint.line_layer_blend)
}
