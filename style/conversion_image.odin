package mln_style

// Converts with `convert_image`. Returns memory from `allocator`; free it
// with `expression_image_destroy`.
// impl(Converter)
expression_image_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Expression_Image {
	return convert_image(value, error, allocator)
}
