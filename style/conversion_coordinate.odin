package mln_style

// impl(Converter)
lat_lng_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
) -> (
	result: T,
	ok: bool,
) where T ==
	Lat_Lng {
	if !convertible_is_array(value) || convertible_array_length(value) < 2 {
		convertible_error_set(error, "coordinate array must contain numeric longitude and latitude values")
		return {}, false
	}
	// The style spec writes a coordinate as GeoJSON does, longitude first.
	latitude_value := convertible_array_member(value, 1)
	longitude_value := convertible_array_member(value, 0)
	latitude, has_latitude := convertible_to_double(&latitude_value)
	longitude, has_longitude := convertible_to_double(&longitude_value)

	if !has_latitude || !has_longitude {
		convertible_error_set(error, "coordinate array must contain numeric longitude and latitude values")
		return {}, false
	}
	if latitude < -90.0 || latitude > 90.0 {
		convertible_error_set(error, "coordinate latitude must be between -90 and 90")
		return {}, false
	}
	// `lat_lng_make` rejects a NaN or infinite value, which JSON numbers
	// cannot be.
	lat_lng, message := lat_lng_make(latitude, longitude)
	if message != nil {
		convertible_error_set(error, message.message)
		return {}, false
	}
	return lat_lng, true
}
