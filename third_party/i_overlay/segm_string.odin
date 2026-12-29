package mln_third_party_i_overlay

// The winding number of the shape across a segment and the directions in which
// strings run along it: `clip` holds `STRING_FORWARD_CLIP` and
// `STRING_BACK_CLIP` bits.
@(private)
Shape_Count_String :: struct {
	subj: i32,
	clip: u8,
}

@(private)
STRING_FORWARD_CLIP: u8 : 0b10
@(private)
STRING_BACK_CLIP: u8 : 0b1

// impl(WindingCount)
@(private)
shape_count_string_is_not_empty :: proc(self: Shape_Count_String) -> bool {
	return self.subj != 0 || self.clip != 0
}

// impl(WindingCount)
@(private)
shape_count_string_make :: proc($T: typeid, subj, clip: i32) -> T where T == Shape_Count_String {
	switch {
	case clip > 0:
		return Shape_Count_String{subj = subj, clip = STRING_FORWARD_CLIP}
	case clip < 0:
		return Shape_Count_String{subj = subj, clip = STRING_BACK_CLIP}
	}
	return Shape_Count_String{subj = subj}
}

// impl(WindingCount)
@(private)
shape_count_string_with_shape_type :: proc(
	$T: typeid,
	shape_type: Shape_Type,
) -> (
	direct: T,
	invert: T,
) where T ==
	Shape_Count_String {
	switch shape_type {
	case .Subject:
		return Shape_Count_String{subj = 1}, Shape_Count_String{subj = -1}
	case .Clip:
		return Shape_Count_String{clip = STRING_FORWARD_CLIP}, Shape_Count_String{clip = STRING_BACK_CLIP}
	}
	return
}

// impl(WindingCount)
@(private)
shape_count_string_add :: proc(self, count: Shape_Count_String) -> Shape_Count_String {
	return {subj = self.subj + count.subj, clip = self.clip | count.clip}
}

// impl(WindingCount)
@(private)
shape_count_string_invert :: proc(self: Shape_Count_String) -> Shape_Count_String {
	back := self.clip & STRING_BACK_CLIP
	forward := self.clip & STRING_FORWARD_CLIP
	return {subj = -self.subj, clip = (back << 1) | (forward >> 1)}
}
