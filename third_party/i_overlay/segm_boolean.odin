package mln_third_party_i_overlay

// The winding numbers of the subject and the clip shapes across a segment.
@(private)
Shape_Count_Boolean :: struct {
	subj: i32,
	clip: i32,
}

@(private)
SHAPE_COUNT_BOOLEAN_SUBJ_DIRECT :: Shape_Count_Boolean {
	subj = 1,
	clip = 0,
}
@(private)
SHAPE_COUNT_BOOLEAN_SUBJ_INVERT :: Shape_Count_Boolean {
	subj = -1,
	clip = 0,
}
@(private)
SHAPE_COUNT_BOOLEAN_CLIP_DIRECT :: Shape_Count_Boolean {
	subj = 0,
	clip = 1,
}
@(private)
SHAPE_COUNT_BOOLEAN_CLIP_INVERT :: Shape_Count_Boolean {
	subj = 0,
	clip = -1,
}

// impl(WindingCount)
@(private)
shape_count_boolean_is_not_empty :: proc(self: Shape_Count_Boolean) -> bool {
	return self.subj != 0 || self.clip != 0
}

// impl(WindingCount)
@(private)
shape_count_boolean_make :: proc($T: typeid, subj, clip: i32) -> T where T == Shape_Count_Boolean {
	return Shape_Count_Boolean{subj = subj, clip = clip}
}

// impl(WindingCount)
@(private)
shape_count_boolean_with_shape_type :: proc(
	$T: typeid,
	shape_type: Shape_Type,
) -> (
	direct: T,
	invert: T,
) where T ==
	Shape_Count_Boolean {
	switch shape_type {
	case .Subject:
		return SHAPE_COUNT_BOOLEAN_SUBJ_DIRECT, SHAPE_COUNT_BOOLEAN_SUBJ_INVERT
	case .Clip:
		return SHAPE_COUNT_BOOLEAN_CLIP_DIRECT, SHAPE_COUNT_BOOLEAN_CLIP_INVERT
	}
	return
}

// impl(WindingCount)
@(private)
shape_count_boolean_add :: proc(self, count: Shape_Count_Boolean) -> Shape_Count_Boolean {
	return {subj = self.subj + count.subj, clip = self.clip + count.clip}
}

// impl(WindingCount)
@(private)
shape_count_boolean_invert :: proc(self: Shape_Count_Boolean) -> Shape_Count_Boolean {
	return {subj = -self.subj, clip = -self.clip}
}
