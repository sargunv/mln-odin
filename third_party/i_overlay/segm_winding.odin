package mln_third_party_i_overlay

// A segment's count `C` is a `Shape_Count_Boolean` or a `Shape_Count_String`.
// What they have in common is the proc groups `winding_count_*`, generated from
// the `impl(WindingCount)` marks in segm_boolean.odin and segm_string.odin:
//
//	winding_count_is_not_empty(self: C) -> bool
//	winding_count_make($T: typeid, subj, clip: i32) -> T
//	winding_count_with_shape_type($T: typeid, shape_type: Shape_Type) -> (direct, invert: T)
//	winding_count_add(self, count: C) -> C
//	winding_count_invert(self: C) -> C
