package mln_style

import "base:intrinsics"

// The stages a property set goes through, from the values the style sets
// to the values evaluated at a zoom.
//
// A set is a single struct with a parameter for the stage, and derives
// `PropertySet` (`// derive(PropertySet(paint))` or `(layout)`, which
// tools/derive_gen reads):
//	// derive(PropertySet(paint))
//	Dot_Paint_Properties :: struct($S: Stage = .Transitionable) {
//		dot_radius: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"data_driven" default:"5.0"`,
//	}
//
// A paint set goes from `.Transitionable` through `.Transitioning` to
// `.Possibly_Evaluated`. A layout set goes from `.Unevaluated` to
// `.Possibly_Evaluated`.

// What a field of a property set holds at one stage.
//
// `Of`, `Unevaluated`, `Map_Of`, `Color_Ramp` and `Derived` are tables of types
// with one field per stage, which a set's field reads as
// `intrinsics.type_field_type(Of(T), STAGE[S])`.
Stage :: enum u8 {
	// Paint as the style sets it, each value with its transition options.
	Transitionable,
	// Paint, in transition from earlier values.
	Transitioning,
	// Paint or layout evaluated at a zoom. A value can still differ by
	// feature.
	Possibly_Evaluated,
	// Layout, as the style sets it.
	Unevaluated,
}

// The field of each stage table that a stage picks.
STAGE :: [Stage]string {
	.Transitionable     = "transitionable",
	.Transitioning      = "transitioning",
	.Possibly_Evaluated = "possibly_evaluated",
	.Unevaluated        = "unevaluated",
}

// A property whose values evaluate to `T`.
Of :: struct($T: typeid) {
	transitionable:     Transitionable_Value(Property_Value(T)),
	transitioning:      Transitioning_Value(Property_Value(T)),
	possibly_evaluated: Evaluated(T),
	unevaluated:        Property_Value(T),
}

// A layout property read only from the unevaluated style, not evaluated into
// buckets. It takes no space at the other stages.
Unevaluated :: struct($T: typeid) {
	transitionable:     struct{},
	transitioning:      struct{},
	possibly_evaluated: struct{},
	unevaluated:        Property_Value(T),
}

// A keyed map property whose per-key values evaluate to `T`.
Map_Of :: struct($T: typeid) {
	transitionable:     Transitionable_Map(T),
	transitioning:      Transitioning_Map(T),
	possibly_evaluated: Evaluated_Map(T),
	unevaluated:        Property_Map_Value(T),
}

// A `color_ramp` property.
Color_Ramp :: struct {
	transitionable:     Transitionable_Value(Color_Ramp_Property_Value),
	transitioning:      Transitioning_Value(Color_Ramp_Property_Value),
	possibly_evaluated: Evaluated(Color),
	unevaluated:        struct{},
}

// A value derived from another property, not set by the style. It takes no
// space as the style sets it.
Derived :: struct($T: typeid) {
	transitionable:     struct{},
	transitioning:      Transitioning_Value(Property_Value(T)),
	possibly_evaluated: Evaluated(T),
	unevaluated:        struct{},
}

// A property takes no space at a stage that doesn't hold it.
#assert(size_of(intrinsics.type_field_type(Unevaluated(f32), STAGE[.Possibly_Evaluated])) == 0)
#assert(size_of(intrinsics.type_field_type(Derived(f32), STAGE[.Transitionable])) == 0)
#assert(size_of(intrinsics.type_field_type(Color_Ramp, STAGE[.Unevaluated])) == 0)
