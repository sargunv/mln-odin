package mln_third_party_i_overlay

import i_shape "mln:third_party/i_shape"

// Combines the subject `self` with the clip `resource` by `overlay_rule`, each
// filled by `fill_rule`.
//
//	subj := [][2]f64{{0, 0}, {0, 5}, {5, 5}, {5, 0}}
//	clip := [][2]f64{{2, 2}, {2, 4}, {4, 4}, {4, 2}}
//
//	result := single_float_overlay_overlay(subj, clip, .Difference, .Even_Odd)
//	defer i_shape.shapes_destroy(&result)
//	assert(len(result) == 1)
//
// The result is empty when a coordinate is not finite or is past
// `i_float.F64_MAX_COORDINATE`. Returns memory from `allocator`; free with
// `i_shape.shapes_destroy`.
single_float_overlay_overlay :: proc(
	self: Shape_Resource,
	resource: Shape_Resource,
	overlay_rule: Overlay_Rule,
	fill_rule: Fill_Rule,
	allocator := context.allocator,
) -> i_shape.Shapes {
	overlay := float_overlay_with_subj_and_clip(self, resource, allocator)
	defer float_overlay_destroy(&overlay)
	return float_overlay(&overlay, overlay_rule, fill_rule, allocator)
}
