package mln_style

// The JSON type of `value`: "null", "array", "object", "string", "boolean" or
// "number". The result is a constant.
@(require_results)
json_type :: proc(value: ^Convertible) -> string {
	if convertible_is_undefined(value) {
		return "null"
	}
	if convertible_is_array(value) {
		return "array"
	}
	if convertible_is_object(value) {
		return "object"
	}
	v, ok := convertible_to_value(value, context.temp_allocator)
	if !ok {
		return "null"
	}
	#partial switch _ in v {
	case Feature_Value_Null:
		return "null"
	case string:
		return "string"
	case bool:
		return "boolean"
	case:
		return "number"
	}
}
