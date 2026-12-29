// Port of crates/core/style/src/layers/circle_layer_properties.rs, as tools/style_codegen
// writes it (the P0 bootstrap's held layers_circle_layer_properties_generated.odin, every
// property's `interpolated` spelled out): derive_gen's fixture of `derive(PropertySet)` on a
// real set.
package mln_style

import "base:intrinsics"

// The layout properties of a circle layer.
// derive(PropertySet(layout))
Circle_Layout_Properties :: struct($S: Stage = .Unevaluated) {
	circle_sort_key: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=false" default:"0.0"`,
}

// The paint properties of a circle layer.
// derive(PropertySet(paint))
Circle_Paint_Properties :: struct($S: Stage = .Transitionable) {
	circle_blur:             intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=true" default:"0.0"`,
	circle_color:            intrinsics.type_field_type(Of(Color), STAGE[S]) `property:"data_driven,interpolated=true" default:"color_black()"`,
	circle_opacity:          intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=true" default:"1.0"`,
	circle_pitch_alignment:  intrinsics.type_field_type(Of(Alignment_Type), STAGE[S]) `property:"interpolated=false" default:".Viewport"`,
	circle_pitch_scale:      intrinsics.type_field_type(Of(Circle_Pitch_Scale_Type), STAGE[S]) `property:"interpolated=false" default:".Map"`,
	circle_radius:           intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=true" default:"5.0"`,
	circle_stroke_color:     intrinsics.type_field_type(Of(Color), STAGE[S]) `property:"data_driven,interpolated=true" default:"color_black()"`,
	circle_stroke_opacity:   intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=true" default:"1.0"`,
	circle_stroke_width:     intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven,interpolated=true" default:"0.0"`,
	circle_translate:        intrinsics.type_field_type(Of([2]f32), STAGE[S]) `property:"interpolated=true" default:"{0.0, 0.0}"`,
	circle_translate_anchor: intrinsics.type_field_type(Of(Translate_Anchor_Type), STAGE[S]) `property:"interpolated=false" default:".Map"`,
}
