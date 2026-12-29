package mln_style

import geojson "mln:third_party/geojson"

// Converts with the front end's `to_geojson`. Returns memory from
// `allocator`; free it with `geojson.geo_json_destroy`.
// impl(Converter)
geo_json_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: geojson.Geo_Json,
	ok: bool,
) where T ==
	geojson.Geo_Json {
	return convertible_to_geojson(value, error, allocator)
}
