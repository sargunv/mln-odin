package mln_third_party_i_overlay

// Defines the types of overlay/boolean operations that can be applied to
// shapes. For a visual description, see [Overlay
// Rules](https://ishape-rust.github.io/iShape-js/overlay/overlay_rules/overlay_rules.html).
// - `Subject`: Processes the subject shape, useful for resolving
//   self-intersections and degenerate cases within the subject itself.
// - `Clip`: Similar to `Subject`, but for Clip shapes.
// - `Intersect`: Finds the common area between the subject and clip shapes,
//   effectively identifying where they overlap.
// - `Union`: Combines the area of both subject and clip shapes into a single
//   unified shape.
// - `Difference`: Subtracts the area of the clip shape from the subject
//   shape, removing the clip shape's area from the subject.
// - `Inverse_Difference`: Subtracts the area of the subject shape from the
//   clip shape, removing the subject shape's area from the clip.
// - `Xor`: Produces a shape consisting of areas unique to each shape,
//   excluding any parts where the subject and clip overlap.
Overlay_Rule :: enum u8 {
	Subject,
	Clip,
	Intersect,
	Union,
	Difference,
	Inverse_Difference,
	Xor,
}

// Whether a segment with `fill` bounds the rule's result from below, so the
// contour above it is a hole.
@(private)
overlay_rule_is_fill_top :: proc(self: Overlay_Rule, fill: Segment_Fill) -> bool {
	switch self {
	case .Subject:
		return fill & SUBJ_TOP == SUBJ_TOP
	case .Clip:
		return fill & CLIP_TOP == CLIP_TOP
	case .Intersect:
		return fill & BOTH_TOP == BOTH_TOP
	case .Union:
		return fill & BOTH_BOTTOM == NONE
	case .Difference:
		return fill & BOTH_TOP == SUBJ_TOP
	case .Inverse_Difference:
		return fill & BOTH_TOP == CLIP_TOP
	case .Xor:
		top := fill & BOTH_TOP
		return top == SUBJ_TOP || top == CLIP_TOP
	}
	return false
}
