package mln_style

import mln_wire "mln:wire"

// The `background` layer type.
//
// A marker, never a value: `Layer_Style(Background)` reads the types of its
// fields.
Background :: struct {
	layout:        No_Properties,
	paint:         Background_Paint_Properties(.Transitionable),
	transitioning: Background_Paint_Properties(.Transitioning),
	evaluated:     Background_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

BACKGROUND_INFO :: Layer_Type_Info {
	name      = "background",
	source    = .None,
	from_json = true,
}

// The type of a `background` layer. Not written after start.
background_style_layer_type := Style_Layer_Type_Type(Background) {
	INFO = BACKGROUND_INFO,
	clone_paint = background_paint_properties_clone,
	destroy_paint = background_paint_properties_destroy,
	paint_set = {
		table = &background_paint_properties_table,
		field = background_paint_properties_field,
		untransitioned = background_paint_properties_untransitioned,
		transitioned = background_paint_properties_transitioned,
		evaluate_with_previous = background_paint_properties_evaluate_with_previous,
		has_transition = background_paint_properties_has_transition,
		dependencies = background_paint_properties_dependencies,
		evaluated_dependencies = background_paint_properties_dependencies,
		constants_mask = background_paint_properties_constants_mask,
		has_feature_transition = background_paint_properties_has_feature_transition,
		same_for_layout = background_paint_properties_same_for_layout,
		equal_evaluated = background_paint_properties_equal,
		collect_evaluated_global_state_refs = background_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = background_paint_properties_collect_host_function_refs,
		write = background_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Background_Paint_Properties(.Transitionable), ok: bool) {
			return background_paint_properties_read(Background_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = background_paint_properties_clone,
		destroy_transitioning = background_paint_properties_destroy,
		clone_evaluated = background_paint_properties_clone,
		destroy_evaluated = background_paint_properties_destroy,
		write_evaluated = background_paint_properties_write,
		read_evaluated = proc(
			r: ^mln_wire.Reader,
		) -> (
			value: Background_Paint_Properties(.Possibly_Evaluated),
			ok: bool,
		) {
			return background_paint_properties_read(Background_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}
