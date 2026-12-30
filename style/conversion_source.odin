package mln_style

import "core:fmt"
import "core:strings"
import "mln:support"
import geojson "mln:third_party/geojson"

// Frees the GeoJSON, or the message in its place, which came from the block's
// allocator.
@(private = "file")
inline_geo_json_destroy :: proc(inline: ^Inline_Geo_Json) {
	if message, ok := inline.err.?; ok {
		delete(message, inline.allocator)
	} else {
		geojson.geo_json_destroy(&inline.value, inline.allocator)
	}
}

// A GeoJSON source's data from its style JSON: its options, and its GeoJSON
// or the URL it loads it from, if the JSON gives either. Returns memory from
// `allocator`; free it with `source_data_destroy`.
@(private)
convert_geojson_source :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	source: Source_Data(Geo_Json_Source_Type),
	ok: bool,
) {
	options := geo_json_options_default_options()
	if converted, is_valid := convert_geojson_options(value, functions, error, allocator); is_valid {
		support.arc_release(options)
		options = support.arc_create(converted, geo_json_options_destroy, allocator)
	}

	source_options := geo_json_source_options_make(options, allocator)
	defer if !ok {
		geo_json_source_options_destroy(&source_options)
	}

	// A source without data starts empty, until it gets data or a URL.
	data_value, has_data := convertible_object_member(value, "data")
	if !has_data {
		return {options = source_options}, true
	}

	if convertible_is_object(&data_value) {
		// GeoJSON that doesn't convert fails the source as it loads, not
		// the style.
		geojson_error: Convertible_Error
		defer convertible_error_destroy(&geojson_error)
		inline: Inline_Geo_Json
		is_geo_json: bool
		inline.value, is_geo_json = geo_json_convert(geojson.Geo_Json, &data_value, &geojson_error, allocator)
		if !is_geo_json {
			inline.err = strings.clone(geojson_error.message, allocator)
		}
		source_options.input = support.arc_create(inline, inline_geo_json_destroy, allocator)
		return {options = source_options}, true
	}

	url, is_string := convertible_to_string(&data_value, allocator)
	if !is_string {
		convertible_error_set(error, "GeoJSON data must be a URL or an object")
		return {}, false
	}
	source_options.input = url
	return {options = source_options}, true
}

// An image source's data from its style JSON. Returns memory from
// `allocator`; free it with `source_data_destroy`.
@(private)
convert_image_source :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	source: Source_Data(Image_Source_Type),
	ok: bool,
) {
	options := Image_Source_Options {
		allocator = allocator,
	}
	defer if !ok {
		image_source_options_destroy(&options)
	}
	// A source without a url starts empty, until it gets an image or a url.
	if url_value, has_url := convertible_object_member(value, "url"); has_url {
		url_string, is_string := convertible_to_string(&url_value, allocator)
		if !is_string {
			convertible_error_set(error, "Image url must be a URL string")
			return {}, false
		}
		options.url = url_string
	}

	options.coordinates = convert_corners(value, "Image", error) or_return
	return {options = options}, true
}

// A video source's data from its style JSON: its URLs, in the order a
// player tries them, and its corners. Returns memory from `allocator`; free
// it with `source_data_destroy`.
@(private)
convert_video_source :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	source: Source_Data(Video_Source_Type),
	ok: bool,
) {
	urls_value, has_urls := convertible_object_member(value, "urls")
	if !has_urls {
		convertible_error_set(error, "Video source must have urls")
		return {}, false
	}
	urls := make([dynamic]string, allocator)
	defer if !ok {
		converted_value_destroy(&urls, allocator)
	}
	are_strings := convertible_is_array(&urls_value)
	if are_strings {
		for i in 0 ..< convertible_array_length(&urls_value) {
			url_value := convertible_array_member(&urls_value, i)
			url: string
			url, are_strings = convertible_to_string(&url_value, allocator)
			if !are_strings {
				break
			}
			append(&urls, url)
		}
	}
	if !are_strings || len(urls) == 0 {
		convertible_error_set(error, "Video urls must be an array of URL strings")
		return {}, false
	}
	coordinates := convert_corners(value, "Video", error) or_return
	options := Video_Source_Options {
		urls        = support.shared_slice_from_dynamic(urls, proc(url: ^string) {delete(url^)}, allocator),
		coordinates = coordinates,
	}
	return {options = options}, true
}

// The four corners of an image or video source, its `coordinates`: top
// left, top right, bottom right, bottom left. `kind` names the source in the
// errors.
@(private = "file")
convert_corners :: proc(
	value: ^Convertible,
	kind: string,
	error: ^Convertible_Error,
) -> (
	coordinates: [4]Lat_Lng,
	ok: bool,
) {
	coordinates_value, has_coordinates := convertible_object_member(value, "coordinates")
	if !has_coordinates {
		convertible_error_set(error, fmt.tprintf("%s source must have a coordinates values", kind))
		return {}, false
	}

	if !convertible_is_array(&coordinates_value) || convertible_array_length(&coordinates_value) != 4 {
		convertible_error_set(
			error,
			fmt.tprintf("%s coordinates must be an array of four longitude latitude pairs", kind),
		)
		return {}, false
	}

	corners: [4]Lat_Lng
	for &coordinate, i in corners {
		member := convertible_array_member(&coordinates_value, i)
		coordinate = conversion_convert(Lat_Lng, &member, error) or_return
	}
	return corners, true
}
