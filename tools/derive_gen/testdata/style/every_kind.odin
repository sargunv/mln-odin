// Port of crates/core/style/tests/property_set_derive/pass (every_kind_of_paint_property and
// a_layout_set_s_stages), with each table option: derive_gen's fixture of every field type,
// kind and flag. Patterns and dash arrays hold f32 here: the stand-in values copy.
package mln_style

import "base:intrinsics"

// derive(PropertySet(paint))
Every_Kind_Paint :: struct($S: Stage = .Transitionable) {
	opacity:      intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"constant,tokens" default:"1.0"`,
	width:        intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,overridable,elevation" default:"1.0"`,
	offset:       intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"integer_zoom,name=line-offset" default:"0.0"`,
	pattern:      intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"cross_faded,interpolated=false" default:"0.0"`,
	fill_pattern: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"cross_faded_data_driven" default:"0.0"`,
	dasharray:    intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"cross_faded_or_data_driven" default:"0.0"`,
	gradient:     intrinsics.type_field_type(Color_Ramp, STAGE[S]) `property:"color_ramp" default:"Color{}"`,
	floor_width:  intrinsics.type_field_type(Derived(f32), STAGE[S]) `property:"integer_zoom,derived_from=width" default:"1.0"`,
}

// derive(PropertySet(layout))
Every_Kind_Layout :: struct($S: Stage = .Unevaluated) {
	sort_key:  intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"0.0"`,
	placement: intrinsics.type_field_type(Unevaluated(Alignment_Type), STAGE[S]) `default:".Map"`,
}
