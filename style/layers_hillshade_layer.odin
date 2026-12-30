package mln_style

import mln_wire "mln:wire"

// The `hillshade` layer type.
//
// A marker, never a value: `Layer_Style(Hillshade)` reads the types of its
// fields.
Hillshade :: struct {
	layout:        No_Properties,
	paint:         Hillshade_Paint_Properties(.Transitionable),
	transitioning: Hillshade_Paint_Properties(.Transitioning),
	evaluated:     Hillshade_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

HILLSHADE_INFO :: Layer_Type_Info {
	name      = "hillshade",
	source    = .Raster_Dem,
	from_json = true,
}

// The type of a `hillshade` layer. Not written after start.
hillshade_style_layer_type := Style_Layer_Type_Type(Hillshade) {
	INFO = HILLSHADE_INFO,
	clone_paint = hillshade_paint_properties_clone,
	destroy_paint = hillshade_paint_properties_destroy,
	paint_set = {
		table = &hillshade_paint_properties_table,
		field = hillshade_paint_properties_field,
		untransitioned = hillshade_paint_properties_untransitioned,
		transitioned = hillshade_paint_properties_transitioned,
		evaluate_with_previous = hillshade_paint_properties_evaluate_with_previous,
		has_transition = hillshade_paint_properties_has_transition,
		dependencies = hillshade_paint_properties_dependencies,
		evaluated_dependencies = hillshade_paint_properties_dependencies,
		constants_mask = hillshade_paint_properties_constants_mask,
		has_feature_transition = hillshade_paint_properties_has_feature_transition,
		same_for_layout = hillshade_paint_properties_same_for_layout,
		equal_evaluated = hillshade_paint_properties_equal,
		collect_evaluated_global_state_refs = hillshade_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = hillshade_paint_properties_collect_host_function_refs,
		write = hillshade_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Hillshade_Paint_Properties(.Transitionable), ok: bool) {
			return hillshade_paint_properties_read(Hillshade_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = hillshade_paint_properties_clone,
		destroy_transitioning = hillshade_paint_properties_destroy,
		clone_evaluated = hillshade_paint_properties_clone,
		destroy_evaluated = hillshade_paint_properties_destroy,
		write_evaluated = hillshade_paint_properties_write,
		read_evaluated = proc(
			r: ^mln_wire.Reader,
		) -> (
			value: Hillshade_Paint_Properties(.Possibly_Evaluated),
			ok: bool,
		) {
			return hillshade_paint_properties_read(Hillshade_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}
