package mln_style

import mln_wire "mln:wire"

// The `color-relief` layer type.
//
// A marker, never a value: `Layer_Style(Color_Relief)` reads the types of its
// fields.
Color_Relief :: struct {
	layout:        No_Properties,
	paint:         Color_Relief_Paint_Properties(.Transitionable),
	transitioning: Color_Relief_Paint_Properties(.Transitioning),
	evaluated:     Color_Relief_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

COLOR_RELIEF_INFO :: Layer_Type_Info {
	name      = "color-relief",
	source    = .Raster_Dem,
	from_json = true,
}

// The type of a `color-relief` layer. Not written after start.
color_relief_style_layer_type := Style_Layer_Type_Type(Color_Relief) {
	INFO = COLOR_RELIEF_INFO,
	clone_paint = color_relief_paint_properties_clone,
	destroy_paint = color_relief_paint_properties_destroy,
	paint_set = {
		table = &color_relief_paint_properties_table,
		field = color_relief_paint_properties_field,
		untransitioned = color_relief_paint_properties_untransitioned,
		transitioned = color_relief_paint_properties_transitioned,
		evaluate_with_previous = color_relief_paint_properties_evaluate_with_previous,
		has_transition = color_relief_paint_properties_has_transition,
		dependencies = color_relief_paint_properties_dependencies,
		evaluated_dependencies = color_relief_paint_properties_dependencies,
		constants_mask = color_relief_paint_properties_constants_mask,
		has_feature_transition = color_relief_paint_properties_has_feature_transition,
		same_for_layout = color_relief_paint_properties_same_for_layout,
		equal_evaluated = color_relief_paint_properties_equal,
		collect_evaluated_global_state_refs = color_relief_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = color_relief_paint_properties_collect_host_function_refs,
		write = color_relief_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Color_Relief_Paint_Properties(.Transitionable), ok: bool) {
			return color_relief_paint_properties_read(Color_Relief_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = color_relief_paint_properties_clone,
		destroy_transitioning = color_relief_paint_properties_destroy,
		clone_evaluated = color_relief_paint_properties_clone,
		destroy_evaluated = color_relief_paint_properties_destroy,
		write_evaluated = color_relief_paint_properties_write,
		read_evaluated = proc(
			r: ^mln_wire.Reader,
		) -> (
			value: Color_Relief_Paint_Properties(.Possibly_Evaluated),
			ok: bool,
		) {
			return color_relief_paint_properties_read(Color_Relief_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}
