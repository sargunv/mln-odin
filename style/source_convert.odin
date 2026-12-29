package mln_style

// Converts the source `id` through its type in `registry`, with the
// `volatile` member that every source takes. A GeoJSON source's
// `clusterProperties` expressions parse against the registry's functions.
//
// On failure `ok` is false and `error`'s message, which `error` owns, says
// why. Copies `id`; returns memory from `allocator`, free it with
// `source_destroy`.
convert_source :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	id: string,
	registry: ^Style_Registry,
	allocator := context.allocator,
) -> (
	source: Source,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "source must be an object")
		return {}, false
	}

	type_value, has_type := convertible_object_member(value, "type")
	if !has_type {
		convertible_error_set(error, "source must have a type")
		return {}, false
	}

	kind, is_string := convertible_to_string(&type_value, context.temp_allocator)
	if !is_string {
		convertible_error_set(error, "source type must be a string")
		return {}, false
	}
	source_type := style_registry_source_type(registry, kind)
	if source_type == nil || !erased_style_source_type_info(source_type).from_json {
		convertible_error_set(error, "invalid source type")
		return {}, false
	}
	volatile := false
	if volatile_value, has_volatile := convertible_object_member(value, "volatile"); has_volatile {
		flag, is_bool := convertible_to_bool(&volatile_value)
		if !is_bool {
			convertible_error_set(error, "source volatile must be a boolean")
			return {}, false
		}
		volatile = flag
	}
	created := erased_style_source_type_create_from_json(
		source_type,
		id,
		value,
		registry.parser.functions,
		error,
		allocator,
	) or_return
	if !volatile {
		return created, true
	}
	defer source_destroy(&created)
	common := created.common
	common.volatile = volatile
	return source_with_common(&created, common), true
}
