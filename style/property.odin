package mln_style

// How the style's properties work.
//
// `property_value.odin`, `property_expression.odin` and
// `property_color_ramp.odin` hold a value as the style sets it, and
// `property_convert.odin` reads it from style JSON, with legacy functions in
// `property_function.odin`. `property_transition.odin` moves a value from its
// old setting to its new one, and `property_evaluation.odin` and
// `property_evaluated.odin` evaluate it for a frame. `property_set.odin` and
// `property_stage.odin` group the properties of a layer type, the light or
// the sky into sets, and `property_table.odin` finds them by their style-spec
// name.
