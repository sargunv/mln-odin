package mln_style

import mln_wire "mln:wire"

// The `raster` layer type.
//
// A marker, never a value: `Layer_Style(Raster)` reads the types of its fields.
Raster :: struct {
	layout:        No_Properties,
	paint:         Raster_Paint_Properties(.Transitionable),
	transitioning: Raster_Paint_Properties(.Transitioning),
	evaluated:     Raster_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

RASTER_INFO :: Layer_Type_Info {
	name      = "raster",
	source    = .Raster,
	from_json = true,
}

// The type of a `raster` layer. Not written after start.
raster_style_layer_type := Style_Layer_Type_Type(Raster) {
	INFO = RASTER_INFO,
	layer_blend = raster_layer_blend,
	clone_paint = raster_paint_properties_clone,
	destroy_paint = raster_paint_properties_destroy,
	paint_set = {
		table = &raster_paint_properties_table,
		field = raster_paint_properties_field,
		untransitioned = raster_paint_properties_untransitioned,
		transitioned = raster_paint_properties_transitioned,
		evaluate_with_previous = raster_paint_properties_evaluate_with_previous,
		has_transition = raster_paint_properties_has_transition,
		dependencies = raster_paint_properties_dependencies,
		evaluated_dependencies = raster_paint_properties_dependencies,
		constants_mask = raster_paint_properties_constants_mask,
		has_feature_transition = raster_paint_properties_has_feature_transition,
		same_for_layout = raster_paint_properties_same_for_layout,
		equal_evaluated = raster_paint_properties_equal,
		collect_evaluated_global_state_refs = raster_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = raster_paint_properties_collect_host_function_refs,
		write = raster_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Raster_Paint_Properties(.Transitionable), ok: bool) {
			return raster_paint_properties_read(Raster_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = raster_paint_properties_clone,
		destroy_transitioning = raster_paint_properties_destroy,
		clone_evaluated = raster_paint_properties_clone,
		destroy_evaluated = raster_paint_properties_destroy,
		write_evaluated = raster_paint_properties_write,
		read_evaluated = proc(r: ^mln_wire.Reader) -> (value: Raster_Paint_Properties(.Possibly_Evaluated), ok: bool) {
			return raster_paint_properties_read(Raster_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}

@(private = "file")
raster_layer_blend :: proc(paint: ^Raster_Paint_Properties(.Possibly_Evaluated)) -> Layer_Blend_Type {
	return evaluated_uniform(&paint.raster_layer_blend)
}
