package mln_style

// impl(Converter)
position_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Position {
	spherical := conversion_convert([3]f32, value, error) or_return
	return position_make(spherical), true
}
