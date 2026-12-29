package mln_style

import "core:slice"
import "core:strings"

// The `// impl(ValueFactory)` procs, here and in types_enums.odin, make a
// `Feature_Value` from a style value; derive_gen gathers them into the proc
// group `value_factory_make_value`. Each takes the value by pointer and the
// `allocator` that the result's strings, arrays and objects come from, so that
// the ones for arrays can call any of them; free a result with
// `feature_value_destroy`.

// impl(ValueFactory)
@(private)
color_make_value :: proc(self: ^Color, allocator := context.allocator) -> Feature_Value {
	return color_serialize_string(self^, allocator)
}

// impl(ValueFactory)
@(private)
padding_make_value :: proc(self: ^Padding, allocator := context.allocator) -> Feature_Value {
	return padding_serialize(self^, allocator)
}

// impl(ValueFactory)
@(private)
projection_definition_make_value :: proc(
	self: ^Projection_Definition,
	allocator := context.allocator,
) -> Feature_Value {
	return projection_definition_serialize(self, allocator)
}

// impl(ValueFactory)
@(private)
variable_anchor_offset_collection_make_value :: proc(
	self: ^Variable_Anchor_Offset_Collection,
	allocator := context.allocator,
) -> Feature_Value {
	return variable_anchor_offset_collection_serialize(self, allocator)
}

// impl(ValueFactory)
@(private)
number_array_make_value :: proc(self: ^Number_Array, allocator := context.allocator) -> Feature_Value {
	return number_array_serialize(self, allocator)
}

// impl(ValueFactory)
@(private)
color_array_make_value :: proc(self: ^Color_Array, allocator := context.allocator) -> Feature_Value {
	return color_array_serialize(self, allocator)
}

// Widened to a double.
// impl(ValueFactory)
@(private)
f32_make_value :: proc(self: ^f32, allocator := context.allocator) -> Feature_Value {
	return f64(self^)
}

// impl(ValueFactory)
@(private)
f64_make_value :: proc(self: ^f64, allocator := context.allocator) -> Feature_Value {
	return self^
}

// impl(ValueFactory)
@(private)
bool_make_value :: proc(self: ^bool, allocator := context.allocator) -> Feature_Value {
	return self^
}

// impl(ValueFactory)
@(private)
string_make_value :: proc(self: ^string, allocator := context.allocator) -> Feature_Value {
	return strings.clone(self^, allocator)
}

// The spherical coordinates as an array.
// impl(ValueFactory)
@(private)
position_make_value :: proc(self: ^Position, allocator := context.allocator) -> Feature_Value {
	spherical := position_spherical(self^)
	return value_factory_make_value(&spherical, allocator)
}

// impl(ValueFactory)
@(private)
rotation_make_value :: proc(self: ^Rotation, allocator := context.allocator) -> Feature_Value {
	return self.angle
}

// `[longitude, latitude]`, as the style spec writes a coordinate.
// impl(ValueFactory)
@(private)
lat_lng_make_value :: proc(self: ^Lat_Lng, allocator := context.allocator) -> Feature_Value {
	return slice.clone_to_dynamic([]Feature_Value{self.lon, self.lat}, allocator)
}

// The image's ID.
// impl(ValueFactory)
@(private)
expression_image_make_value :: proc(self: ^Expression_Image, allocator := context.allocator) -> Feature_Value {
	return strings.clone(self.image_id, allocator)
}

// The constant `format` expression that makes the text. A plain string could
// parse back as a `{token}` expression.
// impl(ValueFactory)
@(private)
formatted_make_value :: proc(self: ^Formatted, allocator := context.allocator) -> Feature_Value {
	// A view of `self`, which `to_feature_value` only reads: no copy.
	value := Expression_Value(self^)
	return to_feature_value(&value, allocator)
}

// An array of the elements' values.
// impl(ValueFactory)
@(private)
array_make_value :: proc(self: ^[$N]$T, allocator := context.allocator) -> Feature_Value {
	values := make([dynamic]Feature_Value, 0, len(self), allocator)
	for &element in self {
		append(&values, value_factory_make_value(&element, allocator))
	}
	return values
}

// An array of the elements' values.
// impl(ValueFactory)
@(private)
dynamic_make_value :: proc(self: ^[dynamic]$T, allocator := context.allocator) -> Feature_Value {
	values := make([dynamic]Feature_Value, 0, len(self), allocator)
	for &element in self {
		append(&values, value_factory_make_value(&element, allocator))
	}
	return values
}

// The part of `make_style_property` that is the same for every `T`. Returns
// memory from `allocator`; free it with `style_property_destroy`.
@(private = "file")
make_expression_style_property :: proc(
	expr: ^Property_Expression_Base,
	allocator := context.allocator,
) -> Style_Property {
	return {value = expr_serialize(&expr.expression.expr, allocator), kind = .Expression, allocator = allocator}
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(private)
make_style_property :: proc(value: ^Property_Value($T), allocator := context.allocator) -> Style_Property {
	switch &v in value {
	case Property_Value_Undefined:
	case T:
		return {value = value_factory_make_value(&v, allocator), kind = .Constant, allocator = allocator}
	case Property_Expression(T):
		return make_expression_style_property(&v.base, allocator)
	}
	return {}
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(private, require_results)
make_transition_style_property :: proc(value: ^Property_Transition, allocator := context.allocator) -> Style_Property {
	if !property_transition_is_defined(value) {
		return {}
	}
	return {value = property_transition_serialize(value, allocator), kind = .Transition, allocator = allocator}
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(private, require_results)
make_color_ramp_style_property :: proc(
	value: ^Color_Ramp_Property_Value,
	allocator := context.allocator,
) -> Style_Property {
	expression := color_ramp_property_value_expression(value)
	if expression == nil {
		return {}
	}
	return {value = expr_serialize(expression, allocator), kind = .Expression, allocator = allocator}
}
