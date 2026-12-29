// Package i_tree has collections of values that expire, for sweep-line
// algorithms: the keys of `Key_Exp_List` (a sorted list) and `Key_Exp_Tree` (a
// red-black tree) are unique, and `Seg_Exp_Tree` is a segment tree of values
// over ranges. A query gives its time and never sees what expired before it.
//
// When a key or value expires, and how keys are ordered, are procs given to the
// collection's constructor.
//
// It follows the i_tree crate 0.20.0 (MIT).
package mln_third_party_i_tree

EMPTY_REF :: max(u32)

// The spans of the coordinate types that a `Seg_Exp_Tree` can have, exact over
// the whole range of the type.

// impl(LayoutNumber)
i32_offset_from :: proc(self, min_: i32) -> u32 {
	return u32(i64(self) - i64(min_))
}

// impl(LayoutNumber)
i64_offset_from :: proc(self, min_: i64) -> u64 {
	return u64(i128(self) - i128(min_))
}
