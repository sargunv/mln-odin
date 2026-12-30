package mln_style

import "base:runtime"
import "core:fmt"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Converts a GeoJSON source's options, whose `clusterProperties` expressions
// parse against `functions`. A number outside an option's integer range
// saturates. Returns memory from `allocator`; free it with
// `geo_json_options_destroy`.
convert_geojson_options :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	options: Geo_JSON_Options,
	ok: bool,
) {
	converted := geo_json_options_default(allocator)
	defer if !ok {
		geo_json_options_destroy(&converted)
	}

	if n, has_minzoom := (option_number(value, "minzoom", error) or_return).?; has_minzoom {
		converted.minzoom = support.saturating_cast(u8, n)
	}
	if n, has_maxzoom := (option_number(value, "maxzoom", error) or_return).?; has_maxzoom {
		converted.maxzoom = support.saturating_cast(u8, n)
	}
	if n, has_buffer := (option_number(value, "buffer", error) or_return).?; has_buffer {
		converted.buffer = support.saturating_cast(u16, n)
	}
	if n, has_tolerance := (option_number(value, "tolerance", error) or_return).?; has_tolerance {
		converted.tolerance = f64(n)
	}
	if b, has_cluster := (option_bool(value, "cluster", error) or_return).?; has_cluster {
		converted.cluster = b
	}
	if n, has_cluster_max_zoom := (option_number(value, "clusterMaxZoom", error) or_return).?; has_cluster_max_zoom {
		converted.cluster_max_zoom = support.saturating_cast(u8, n)
	}
	if n, has_cluster_radius := (option_number(value, "clusterRadius", error) or_return).?; has_cluster_radius {
		converted.cluster_radius = support.saturating_cast(u16, n)
	}
	if n, has_cluster_min_points := (option_number(value, "clusterMinPoints", error) or_return).?;
	   has_cluster_min_points {
		converted.cluster_min_points = max(support.saturating_cast(int, n), 0)
	}
	if b, has_line_metrics := (option_bool(value, "lineMetrics", error) or_return).?; has_line_metrics {
		converted.line_metrics = b
	}
	if height_mode, has_height_mode := convertible_object_member(value, "heightMode"); has_height_mode {
		name, _ := convertible_to_string(&height_mode, context.temp_allocator)
		switch name {
		case "none":
			converted.height_mode = nil
		case "absolute":
			converted.height_mode = .Absolute
		case "ground":
			converted.height_mode = .Ground
		case:
			convertible_error_set(error, "GeoJSON source heightMode must be none, absolute or ground")
			return {}, false
		}
	}
	if b, has_generate_id := (option_bool(value, "generateId", error) or_return).?; has_generate_id {
		converted.generate_id = b
	}

	if promote_id_value, has_promote_id := convertible_object_member(value, "promoteId"); has_promote_id {
		property, is_property := convert_promote_id(&promote_id_value, allocator)
		if !is_property {
			convertible_error_set(
				error,
				"GeoJSON source promoteId value must be a property name, or an object of one source layer's",
			)
			return {}, false
		}
		converted.promote_id = property
	}

	if filter_value, has_filter := convertible_object_member(value, "filter"); has_filter {
		filter, is_filter := convert_filter(&filter_value, functions, error, allocator)
		if !is_filter {
			convertible_error_set(
				error,
				fmt.tprintf("GeoJSON source filter value is not a valid filter: %s", error.message),
			)
			return {}, false
		}
		converted.filter = filter
	}

	if b, has_synchronous_update := (option_bool(value, "synchronousUpdate", error) or_return).?;
	   has_synchronous_update {
		converted.synchronous_update = b
	}

	if attribution_value, has_attribution := convertible_object_member(value, "attribution"); has_attribution {
		attribution, is_string := convertible_to_string(&attribution_value, allocator)
		if !is_string {
			convertible_error_set(error, "source attribution must be a string")
			return {}, false
		}
		converted.attribution = attribution
	}

	if cluster_properties, has_properties := convertible_object_member(value, "clusterProperties"); has_properties {
		if !convertible_is_object(&cluster_properties) {
			convertible_error_set(error, "GeoJSON source clusterProperties value must be an object")
			return {}, false
		}
		read := Cluster_Properties_Reader {
			result    = sorted_map_make(
				string,
				Cluster_Expression,
				destroy_cluster_key,
				destroy_cluster_expression,
				allocator = allocator,
			),
			functions = functions,
			error     = error,
			allocator = allocator,
		}
		// `error` holds no message yet, so one after the loop is a property's.
		assert(error.message == "")
		members := convertible_members(&cluster_properties)
		for k, v in convertible_members_next(&members) {
			read_cluster_property(&read, k, v)
		}
		if error.message != "" {
			sorted_map_destroy(&read.result)
			return {}, false
		}
		sorted_map_destroy(&converted.cluster_properties)
		converted.cluster_properties = read.result
	}

	return converted, true
}

// The number that the option `name` of `value` is, or nil without one.
@(private = "file")
option_number :: proc(value: ^Convertible, name: string, error: ^Convertible_Error) -> (number: Maybe(f32), ok: bool) {
	option, has_option := convertible_object_member(value, name)
	if !has_option {
		return nil, true
	}
	n, is_number := convertible_to_number(&option)
	if !is_number {
		convertible_error_set(error, fmt.tprintf("GeoJSON source %s value must be a number", name))
		return
	}
	return n, true
}

// The boolean that the option `name` of `value` is, or nil without one.
@(private = "file")
option_bool :: proc(value: ^Convertible, name: string, error: ^Convertible_Error) -> (boolean: Maybe(bool), ok: bool) {
	option, has_option := convertible_object_member(value, name)
	if !has_option {
		return nil, true
	}
	b, is_bool := convertible_to_bool(&option)
	if !is_bool {
		convertible_error_set(error, fmt.tprintf("GeoJSON source %s value must be a boolean", name))
		return
	}
	return b, true
}

@(private = "file")
destroy_cluster_key :: proc(key: ^string) {
	delete(key^)
}

@(private = "file")
destroy_cluster_expression :: proc(value: ^Cluster_Expression) {
	support.arc_release(value.map_expression)
	support.arc_release(value.reduce_expression)
}

// What `read_cluster_property` reads into, and with what.
@(private = "file")
Cluster_Properties_Reader :: struct {
	result:    Cluster_Properties, // Owned.
	functions: ^Functions, // Borrowed: valid for the call.
	error:     ^Convertible_Error, // Borrowed: valid for the call.
	allocator: runtime.Allocator,
}

// Reads the member `k` of `clusterProperties`, which is `v`, into
// `result`, or says why not in `error`.
@(private = "file")
read_cluster_property :: proc(cx: ^Cluster_Properties_Reader, k: string, v: ^Convertible) {
	// Each property shall be formed as ["key" : [operator,
	// [mapExpression]]] or ["key" : [[operator, ['accumulated'],
	// ['get', key]], [mapExpression]]]
	if !convertible_is_array(v) || convertible_array_length(v) != 2 {
		convertible_error_set(cx.error, "GeoJSON source clusterProperties member must be an array with length of 2")
		return
	}
	map_value := convertible_array_member(v, 1)
	map_, has_map := create_expression(&map_value, cx.functions, cx.allocator)
	if !has_map {
		convertible_error_set(cx.error, "Failed to convert GeoJSON source clusterProperties map expression")
		return
	}
	reduce: ^Shared_Expr
	has_reduce: bool
	reduce_value := convertible_array_member(v, 0)
	if convertible_is_array(&reduce_value) {
		reduce, has_reduce = create_expression(&reduce_value, cx.functions, cx.allocator)
	} else {
		reduce_op, is_string := convertible_to_string(&reduce_value, context.temp_allocator)
		if !is_string {
			convertible_error_set(cx.error, "GeoJSON source clusterProperties member must contain a valid operator")
			support.arc_release(map_)
			return
		}
		// Reformulate reduce expression to [operator,
		// ['accumulated'], ['get', key]].
		temp := context.temp_allocator
		reduce_json := serde_json.json_array(
			reduce_op,
			serde_json.json_array("accumulated", allocator = temp),
			serde_json.json_array("get", k, allocator = temp),
			allocator = temp,
		)
		convertible := convertible_from_t(&reduce_json)
		reduce, has_reduce = create_expression(&convertible, cx.functions, cx.allocator)
	}
	if !has_reduce {
		convertible_error_set(cx.error, "Failed to convert GeoJSON source clusterProperties reduce expression")
		support.arc_release(map_)
		return
	}
	// Of members that repeat a key, the first stays.
	entry_or_insert(sorted_map_entry(&cx.result, strings.clone(k, cx.allocator)), Cluster_Expression{map_, reduce})
}

// A GeoJSON source's `promoteId`: a property name, or an object that names
// one source layer's property. The source's one layer has no name the style
// can give, so the object's key isn't read. Returns memory from `allocator`;
// free it with `delete`.
@(private = "file")
convert_promote_id :: proc(value: ^Convertible, allocator := context.allocator) -> (property: string, ok: bool) {
	if !convertible_is_object(value) {
		return convertible_to_string(value, allocator)
	}
	properties := make([dynamic]Maybe(string), context.temp_allocator)
	members := convertible_members(value)
	for _, property in convertible_members_next(&members) {
		text, is_string := convertible_to_string(property, context.temp_allocator)
		append(&properties, Maybe(string)(text) if is_string else nil)
	}
	if len(properties) != 1 {
		return {}, false
	}
	first := properties[0].? or_return
	return strings.clone(first, allocator), true
}
