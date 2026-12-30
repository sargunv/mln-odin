package mln_style

import mln_wire "mln:wire"

// The `circle` layer type.
//
// A marker, never a value: `Layer_Style(Circle)` reads the types of its fields.
Circle :: struct {
	layout:        Circle_Layout_Properties(.Unevaluated),
	paint:         Circle_Paint_Properties(.Transitionable),
	transitioning: Circle_Paint_Properties(.Transitioning),
	evaluated:     Circle_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

CIRCLE_INFO :: Layer_Type_Info {
	name      = "circle",
	source    = .Geometry,
	from_json = true,
}

// The type of a `circle` layer. Not written after start.
circle_style_layer_type := Style_Layer_Type_Type(Circle) {
	INFO = CIRCLE_INFO,
	REPAINT_ROWS = true,
	clone_layout = circle_layout_properties_clone,
	destroy_layout = circle_layout_properties_destroy,
	clone_paint = circle_paint_properties_clone,
	destroy_paint = circle_paint_properties_destroy,
	layout_set = {
		table = &circle_layout_properties_table,
		field = circle_layout_properties_field,
		dependencies = circle_layout_properties_dependencies,
		collect_global_state_refs = circle_layout_properties_collect_global_state_refs,
		collect_host_function_refs = circle_layout_properties_collect_host_function_refs,
		write = circle_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Circle_Layout_Properties(.Unevaluated), ok: bool) {
			return circle_layout_properties_read(Circle_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &circle_paint_properties_table,
		field = circle_paint_properties_field,
		untransitioned = circle_paint_properties_untransitioned,
		transitioned = circle_paint_properties_transitioned,
		evaluate_with_previous = circle_paint_properties_evaluate_with_previous,
		has_transition = circle_paint_properties_has_transition,
		dependencies = circle_paint_properties_dependencies,
		evaluated_dependencies = circle_paint_properties_dependencies,
		constants_mask = circle_paint_properties_constants_mask,
		has_feature_transition = circle_paint_properties_has_feature_transition,
		same_for_layout = circle_paint_properties_same_for_layout,
		equal_evaluated = circle_paint_properties_equal,
		collect_evaluated_global_state_refs = circle_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = circle_paint_properties_collect_host_function_refs,
		write = circle_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Circle_Paint_Properties(.Transitionable), ok: bool) {
			return circle_paint_properties_read(Circle_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = circle_paint_properties_clone,
		destroy_transitioning = circle_paint_properties_destroy,
		clone_evaluated = circle_paint_properties_clone,
		destroy_evaluated = circle_paint_properties_destroy,
		write_evaluated = circle_paint_properties_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Circle_Paint_Properties(.Possibly_Evaluated), ok: bool) {
			return circle_paint_properties_read(Circle_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}
