package mln_third_party_mlt_core

@(private = "file")
DEFAULT_SIZE :: 1

// The payload of a set: its size. The smaller of two sets joins the larger.
Union_By_Size :: struct {
	size: int,
}

@(require_results)
union_by_size_union :: proc(left: Union_By_Size, right: Union_By_Size) -> Union_Result {
	result := Union_By_Size {
		size = left.size + right.size,
	}
	if left.size >= right.size {
		return Union_Result_Left(result)
	}
	return Union_Result_Right(result)
}

// A set of one key.
UNION_BY_SIZE_DEFAULT :: Union_By_Size {
	size = DEFAULT_SIZE,
}
