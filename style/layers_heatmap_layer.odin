package mln_style

import mln_wire "mln:wire"

// The `heatmap` layer type.
//
// A marker, never a value: `Layer_Style(Heatmap)` reads the types of its
// fields.
Heatmap :: struct {
	layout:        Heatmap_Layout_Properties(.Unevaluated),
	paint:         Heatmap_Paint_Properties(.Transitionable),
	transitioning: Heatmap_Paint_Properties(.Transitioning),
	evaluated:     Heatmap_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

HEATMAP_INFO :: Layer_Type_Info {
	name      = "heatmap",
	source    = .Geometry,
	from_json = true,
}

// The type of a `heatmap` layer. Not written after start.
heatmap_style_layer_type := Style_Layer_Type_Type(Heatmap) {
	INFO = HEATMAP_INFO,
	REPAINT_ROWS = true,
	clone_layout = heatmap_layout_properties_clone,
	destroy_layout = heatmap_layout_properties_destroy,
	clone_paint = heatmap_paint_properties_clone,
	destroy_paint = heatmap_paint_properties_destroy,
	layout_set = {
		table = &heatmap_layout_properties_table,
		field = heatmap_layout_properties_field,
		dependencies = heatmap_layout_properties_dependencies,
		collect_global_state_refs = heatmap_layout_properties_collect_global_state_refs,
		collect_host_function_refs = heatmap_layout_properties_collect_host_function_refs,
		write = heatmap_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Heatmap_Layout_Properties(.Unevaluated), ok: bool) {
			return heatmap_layout_properties_read(Heatmap_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &heatmap_paint_properties_table,
		field = heatmap_paint_properties_field,
		untransitioned = heatmap_paint_properties_untransitioned,
		transitioned = heatmap_paint_properties_transitioned,
		evaluate_with_previous = heatmap_paint_properties_evaluate_with_previous,
		has_transition = heatmap_paint_properties_has_transition,
		dependencies = heatmap_paint_properties_dependencies,
		evaluated_dependencies = heatmap_paint_properties_dependencies,
		constants_mask = heatmap_paint_properties_constants_mask,
		has_feature_transition = heatmap_paint_properties_has_feature_transition,
		same_for_layout = heatmap_paint_properties_same_for_layout,
		equal_evaluated = heatmap_paint_properties_equal,
		collect_evaluated_global_state_refs = heatmap_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = heatmap_paint_properties_collect_host_function_refs,
		write = heatmap_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Heatmap_Paint_Properties(.Transitionable), ok: bool) {
			return heatmap_paint_properties_read(Heatmap_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = heatmap_paint_properties_clone,
		destroy_transitioning = heatmap_paint_properties_destroy,
		clone_evaluated = heatmap_paint_properties_clone,
		destroy_evaluated = heatmap_paint_properties_destroy,
		write_evaluated = heatmap_paint_properties_write,
		read_evaluated = proc(
			r: ^mln_wire.Reader,
		) -> (
			value: Heatmap_Paint_Properties(.Possibly_Evaluated),
			ok: bool,
		) {
			return heatmap_paint_properties_read(Heatmap_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}
