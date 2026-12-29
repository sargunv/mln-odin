package mln_style

// Returns memory from `allocator`; free it with `sprite_destroy`.
// impl(Converter)
sprite_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: T,
	ok: bool,
) where T ==
	Sprite {
	id_value, has_id := convertible_object_member(value, "id")
	if !has_id {
		convertible_error_set(error, "id must be defined for sprite object")
		return {}, false
	}
	id, id_is_string := convertible_to_string(&id_value, context.temp_allocator)
	if !id_is_string {
		convertible_error_set(error, "sprite id must be a string")
		return {}, false
	}

	url_value, has_url := convertible_object_member(value, "url")
	if !has_url {
		convertible_error_set(error, "url must be defined for sprite object")
		return {}, false
	}
	sprite_url, url_is_string := convertible_to_string(&url_value, context.temp_allocator)
	if !url_is_string {
		convertible_error_set(error, "sprite url must be a string")
		return {}, false
	}

	return sprite_make(id, sprite_url, allocator), true
}
