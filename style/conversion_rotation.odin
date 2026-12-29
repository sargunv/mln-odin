package mln_style

// impl(Converter)
rotation_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Rotation {
	angle, is_number := convertible_to_double(value)
	if !is_number {
		convertible_error_set(error, "value must be a number")
		return {}, false
	}
	return rotation_make(angle), true
}
