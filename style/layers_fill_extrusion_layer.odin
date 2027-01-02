package mln_style

import "mln:support"
import mln_wire "mln:wire"

// The `fill-extrusion` layer type.
//
// A marker, never a value: `Layer_Style(Fill_Extrusion)` reads the types of its
// fields.
Fill_Extrusion :: struct {
	layout:        Fill_Extrusion_Layout_Properties(.Unevaluated),
	paint:         Fill_Extrusion_Paint_Properties(.Transitionable),
	transitioning: Fill_Extrusion_Paint_Properties(.Transitioning),
	evaluated:     Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
	extra:         struct{},
}

FILL_EXTRUSION_INFO :: Layer_Type_Info {
	name      = "fill-extrusion",
	source    = .Geometry,
	from_json = true,
}

// The type of a `fill-extrusion` layer. Not written after start.
fill_extrusion_style_layer_type := Style_Layer_Type_Type(Fill_Extrusion) {
	INFO = FILL_EXTRUSION_INFO,
	REPAINT_ROWS = true,
	paint_lays_out = fill_extrusion_paint_lays_out,
	paint_layout_global_state_refs = fill_extrusion_paint_layout_global_state_refs,
	paint_layout_host_function_refs = fill_extrusion_paint_layout_host_function_refs,
	content_elevation = fill_extrusion_content_elevation,
	evaluated_content_elevation = fill_extrusion_evaluated_content_elevation,
	clone_layout = fill_extrusion_layout_properties_clone,
	destroy_layout = fill_extrusion_layout_properties_destroy,
	clone_paint = fill_extrusion_paint_properties_clone,
	destroy_paint = fill_extrusion_paint_properties_destroy,
	layout_set = {
		table = &fill_extrusion_layout_properties_table,
		field = fill_extrusion_layout_properties_field,
		dependencies = fill_extrusion_layout_properties_dependencies,
		collect_global_state_refs = fill_extrusion_layout_properties_collect_global_state_refs,
		collect_host_function_refs = fill_extrusion_layout_properties_collect_host_function_refs,
		write = fill_extrusion_layout_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Fill_Extrusion_Layout_Properties(.Unevaluated), ok: bool) {
			return fill_extrusion_layout_properties_read(Fill_Extrusion_Layout_Properties(.Unevaluated), r)
		},
	},
	paint_set = {
		table = &fill_extrusion_paint_properties_table,
		field = fill_extrusion_paint_properties_field,
		untransitioned = fill_extrusion_paint_properties_untransitioned,
		transitioned = fill_extrusion_paint_properties_transitioned,
		evaluate_with_previous = fill_extrusion_paint_properties_evaluate_with_previous,
		has_transition = fill_extrusion_paint_properties_has_transition,
		dependencies = fill_extrusion_paint_properties_dependencies,
		evaluated_dependencies = fill_extrusion_paint_properties_dependencies,
		constants_mask = fill_extrusion_paint_properties_constants_mask,
		has_feature_transition = fill_extrusion_paint_properties_has_feature_transition,
		same_for_layout = fill_extrusion_paint_properties_same_for_layout,
		equal_evaluated = fill_extrusion_paint_properties_equal,
		collect_evaluated_global_state_refs = fill_extrusion_paint_properties_collect_global_state_refs,
		collect_evaluated_host_function_refs = fill_extrusion_paint_properties_collect_host_function_refs,
		write = fill_extrusion_paint_properties_write,
		read = proc(r: ^mln_wire.Reader) -> (value: Fill_Extrusion_Paint_Properties(.Transitionable), ok: bool) {
			return fill_extrusion_paint_properties_read(Fill_Extrusion_Paint_Properties(.Transitionable), r)
		},
		clone_transitioning = fill_extrusion_paint_properties_clone,
		destroy_transitioning = fill_extrusion_paint_properties_destroy,
		clone_evaluated = fill_extrusion_paint_properties_clone,
		destroy_evaluated = fill_extrusion_paint_properties_destroy,
		write_evaluated = fill_extrusion_paint_properties_write,
		read_evaluated = proc(
			r: ^mln_wire.Reader,
		) -> (
			value: Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
			ok: bool,
		) {
			return fill_extrusion_paint_properties_read(Fill_Extrusion_Paint_Properties(.Possibly_Evaluated), r)
		},
	},
}

// A color by `["elevation"]` is laid out up to each extrusion's height,
// so a change of the height lays it out again. Ambient occlusion and patterns
// say which geometry a tile keeps, so turning occlusion of the walls or the
// ground on, or a pattern on or off, lays it out again; turning occlusion off
// doesn't.
@(private = "file")
fill_extrusion_paint_lays_out :: proc(a, b: ^Layer_Style(Fill_Extrusion)) -> bool {
	if !occludes_walls(a) && occludes_walls(b) ||
	   !occludes_ground(a) && occludes_ground(b) ||
	   has_pattern(a) != has_pattern(b) {
		return true
	}
	return(
		(colors_by_elevation(a) || colors_by_elevation(b)) &&
		!property_value_equal(&a.paint.fill_extrusion_height.value, &b.paint.fill_extrusion_height.value) \
	)
}

// Whether the color reads `["elevation"]`.
@(private = "file")
colors_by_elevation :: proc(style: ^Layer_Style(Fill_Extrusion)) -> bool {
	return .Elevation in property_value_dependencies(&style.paint.fill_extrusion_color.value)
}

// The height, which the roofs stand at, or the base where it may exceed
// the height (shaders clamp `height >= base`). Borrows `style`.
@(private = "file")
fill_extrusion_content_elevation :: proc(style: ^Layer_Style(Fill_Extrusion)) -> ^Property_Value(f32) {
	height := &style.paint.fill_extrusion_height.value
	base := &style.paint.fill_extrusion_base.value
	switch h in height {
	case Property_Expression(f32):
	case Property_Value_Undefined:
		return height if property_value_is_undefined(base) else base
	case f32:
		switch b in base {
		case Property_Expression(f32):
			return base
		case f32:
			return base if b > h else height
		case Property_Value_Undefined:
		}
	}
	return height
}

@(private = "file", require_results)
fill_extrusion_evaluated_content_elevation :: proc(
	paint: ^Fill_Extrusion_Paint_Properties(.Possibly_Evaluated),
) -> f32 {
	height := evaluated_constant_or(&paint.fill_extrusion_height, 0.0)
	base := evaluated_constant_or(&paint.fill_extrusion_base, 0.0)
	return support.max_num(support.max_num(0.0, height), base)
}

// The height's, which a color by `["elevation"]` is laid out up to. Borrows
// `style`; nil: none.
@(private = "file")
fill_extrusion_paint_layout_global_state_refs :: proc(style: ^Layer_Style(Fill_Extrusion)) -> ^Sorted_Set(string) {
	if !colors_by_elevation(style) {
		return nil
	}
	return property_value_global_state_refs(&style.paint.fill_extrusion_height.value)
}

// The height's host-dependent functions, when color reads `["elevation"]`.
// Borrows `style`; nil: none.
@(private = "file")
fill_extrusion_paint_layout_host_function_refs :: proc(style: ^Layer_Style(Fill_Extrusion)) -> ^Sorted_Set(string) {
	if !colors_by_elevation(style) {
		return nil
	}
	return property_value_host_function_refs(&style.paint.fill_extrusion_height.value)
}

// Whether a fill-extrusion layer may darken its walls near the ground:
// whether `fill-extrusion-ambient-occlusion-wall-intensity` may be positive
// and `fill-extrusion-ambient-occlusion-wall-radius` is not constant `<= 0`.
@(require_results)
occludes_walls :: proc(style: ^Layer_Style(Fill_Extrusion)) -> bool {
	switch intensity in style.paint.fill_extrusion_ambient_occlusion_wall_intensity.value {
	case Property_Value_Undefined:
		return false
	case f32:
		if !(intensity > 0.0) {
			return false
		}
	case Property_Expression(f32):
	}
	radius, is_constant := style.paint.fill_extrusion_ambient_occlusion_wall_radius.value.(f32)
	return !is_constant || radius > 0.0
}

// Whether a fill-extrusion layer may darken the ground near its walls:
// whether `fill-extrusion-ambient-occlusion-ground-intensity` may be positive
// and `fill-extrusion-ambient-occlusion-ground-radius` is not constant `<= 0`.
@(require_results)
occludes_ground :: proc(style: ^Layer_Style(Fill_Extrusion)) -> bool {
	switch intensity in style.paint.fill_extrusion_ambient_occlusion_ground_intensity.value {
	case Property_Value_Undefined:
		return false
	case f32:
		if !(intensity > 0.0) {
			return false
		}
	case Property_Expression(f32):
	}
	radius, is_constant := style.paint.fill_extrusion_ambient_occlusion_ground_radius.value.(f32)
	return !is_constant || radius > 0.0
}

// Whether a fill-extrusion layer draws a pattern, for which its roofs and walls
// are drawn apart.
@(require_results)
has_pattern :: proc(style: ^Layer_Style(Fill_Extrusion)) -> bool {
	return !property_value_is_undefined(&style.paint.fill_extrusion_pattern.value)
}
