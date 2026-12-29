package mln_third_party_harfrust

import font_types "mln:third_party/font_types"

// An OpenType feature and the text range where it applies.
Feature :: struct {
	// OpenType feature tag.
	tag:   font_types.Tag,
	// Value assigned to the feature, usually `0` to disable or `1` to enable it.
	value: u32,
	// First cluster index to which the feature applies.
	start: u32,
	// Upper cluster index of the feature's range.
	end:   u32,
}

#assert(size_of(Feature) == 16)
#assert(offset_of(Feature, value) == 4)

// Start index for a feature that applies to the whole buffer.
FEATURE_GLOBAL_START :: u32(0)
// End index for a feature that applies to the whole buffer.
FEATURE_GLOBAL_END :: max(u32)

// One end of a cluster range; nil is unbounded.
Range_Bound :: union {
	Range_Bound_Included,
	Range_Bound_Excluded,
}
Range_Bound_Included :: distinct int
Range_Bound_Excluded :: distinct int

// Creates a feature for the given tag, value, and cluster range. The bounds
// `nil, nil` are the whole buffer, and `Range_Bound_Included(3),
// Range_Bound_Included(5)` the clusters 3 to 5.
feature_make :: proc "contextless" (tag: font_types.Tag, value: u32, start_bound, end_bound: Range_Bound) -> Feature {
	max_ := int(FEATURE_GLOBAL_END)
	start: u32
	switch b in start_bound {
	case Range_Bound_Included:
		start = u32(min(int(b), max_))
	case Range_Bound_Excluded:
		start = u32(min(int(b), max_ - 1)) + 1
	case nil:
		start = FEATURE_GLOBAL_START
	}
	end: u32
	switch b in end_bound {
	case Range_Bound_Included:
		end = u32(min(int(b), max_))
	case Range_Bound_Excluded:
		end = u32(min(max(int(b) - 1, 0), max_))
	case nil:
		end = FEATURE_GLOBAL_END
	}

	return Feature{tag = tag, value = value, start = start, end = end}
}

@(private)
feature_is_global :: #force_inline proc "contextless" (self: ^Feature) -> bool {
	return self.start == FEATURE_GLOBAL_START && self.end == FEATURE_GLOBAL_END
}
