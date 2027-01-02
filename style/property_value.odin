package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:reflect"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A style property's value: undefined (the default), a constant or an
// expression.
//
// Free one with `property_value_destroy`. What a constant owns, and the
// expression's legacy default, come from the allocator that it and
// `property_value_clone` take.
Property_Value :: union($T: typeid) #no_nil {
	Property_Value_Undefined,
	T,
	Property_Expression(T),
}

Property_Value_Undefined :: struct {}

// Writes the variant's tag (0 undefined, 1 constant, 2 expression), then its
// value.
// impl(Wire)
property_value_write :: proc(self: ^Property_Value($T), w: ^mln_wire.Writer) {
	switch &v in self {
	case Property_Value_Undefined:
		mln_wire.write_tag(w, 0)
	case T:
		mln_wire.write_tag(w, 1)
		converted_value_write(&v, w)
	case Property_Expression(T):
		mln_wire.write_tag(w, 2)
		property_expression_write(&v, w)
	}
}

// Reads what `property_value_write` wrote, into memory from
// `context.allocator`.
// impl(Wire)
property_value_read :: proc($V: typeid/Property_Value($T), r: ^mln_wire.Reader) -> (value: V, ok: bool) {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return Property_Value_Undefined{}, true
	case 1:
		return converted_value_read(T, r) or_return, true
	case 2:
		return property_expression_read(Property_Expression(T), r) or_return, true
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}

// Returns memory from `allocator`; free it with `property_value_destroy`.
@(require_results)
property_value_clone :: proc(self: ^Property_Value($T), allocator := context.allocator) -> Property_Value(T) {
	switch &v in self {
	case Property_Value_Undefined:
		return Property_Value_Undefined{}
	case T:
		return converted_value_clone(&v, allocator)
	case Property_Expression(T):
		return property_expression_clone(&v, allocator)
	}
	return {}
}

// Whether both are undefined, equal constants or equal expressions.
@(require_results)
property_value_equal :: proc(a, b: ^Property_Value($T)) -> bool {
	switch &x in a {
	case Property_Value_Undefined:
		_, same := b.(Property_Value_Undefined)
		return same
	case T:
		y, ok := &b.(T)
		return ok && converted_value_equal(&x, y)
	case Property_Expression(T):
		y, ok := &b.(Property_Expression(T))
		return ok && property_expression_equal(&x, y)
	}
	return false
}

// Writes `Undefined`, `Constant(..)` or `Expression(..)`.
@(private)
property_value_debug_format :: proc(b: ^strings.Builder, self: ^Property_Value($T)) {
	switch &v in self {
	case Property_Value_Undefined:
		strings.write_string(b, "Undefined")
	case T:
		strings.write_string(b, "Constant(")
		converted_value_debug_format(b, &v)
		strings.write_byte(b, ')')
	case Property_Expression(T):
		strings.write_string(b, "Expression(")
		property_expression_debug_format(b, &v)
		strings.write_byte(b, ')')
	}
}

// Frees what the constant or the expression owns, which came from `allocator`,
// and leaves the value undefined.
property_value_destroy :: proc(self: ^Property_Value($T), allocator := context.allocator) {
	switch &v in self {
	case Property_Value_Undefined:
	case T:
		converted_value_destroy(&v, allocator)
	case Property_Expression(T):
		property_expression_destroy(&v, allocator)
	}
	self^ = Property_Value_Undefined{}
}

@(require_results)
property_value_is_constant :: proc(self: ^Property_Value($T)) -> bool {
	_, ok := self.(T)
	return ok
}

@(require_results)
property_value_is_expression :: proc(self: ^Property_Value($T)) -> bool {
	_, ok := self.(Property_Expression(T))
	return ok
}

// The constant, or nil when the value isn't a constant. It borrows `self`.
@(require_results)
property_value_as_constant :: proc(self: ^Property_Value($T)) -> ^T {
	constant, _ := &self.(T)
	return constant
}

// The expression, or nil when the value isn't an expression. It borrows
// `self`.
@(require_results)
property_value_as_expression :: proc(self: ^Property_Value($T)) -> ^Property_Expression(T) {
	expression, _ := &self.(Property_Expression(T))
	return expression
}

// A style value a property holds: a `Property_Value(T)`, or a
// `Color_Ramp_Property_Value`.
//
// derive_gen gathers each one's procs, which are marked `// impl(StyleValue)`,
// into the `style_value_*` groups. `T` is what the value evaluates to:
//
// - `convert($V, value, info, functions, allocator) -> (V, err)`: converts
//   a style JSON value for the property `info`, parsing expressions against
//   `functions`.
// - `style_property(self, allocator) -> Style_Property`.
// - `evaluate(self, evaluation, parameters, default) -> Evaluated(T)`: the
//   value for a frame, with `default` for an undefined value.
// - `is_undefined(self) -> bool`.
// - `is_data_driven(self) -> bool`: whether the value may differ by
//   feature, or across a feature's extrusion by elevation: the buckets lay
//   out its values.
// - `dependencies(self) -> Dependencies`.
// - `global_state_refs(self) -> ^Sorted_Set(string)` (nil for none).
// - `host_function_refs(self) -> ^Sorted_Set(string)` (nil for none).
// - `has_data_driven_property_difference(self, other) -> bool`: whether the
//   values differ and either may differ by feature.
// - `constant_differs(self, other) -> bool`: whether both values are
//   constants, and differ.
// - `transitions_on_global_state_change(self, changed_keys) -> bool`:
//   whether a change of the keys in `changed_keys` transitions the value
//   rather than snapping it.
// - `retain_prior_global_state(self, change)`: keeps the value reading the
//   global state from before `change`, if it transitions on it.

// The operations of the `T` of a `Property_Value(T)` or an `Evaluated(T)`,
// `converted_value_destroy` included: each picks the type's own. What a `T`
// owns is from the allocator they take.

// Returns memory from `allocator`; free it with `converted_value_destroy`.
@(require_results)
converted_value_clone :: proc(value: ^$T, allocator := context.allocator) -> T {
	when T == string {
		return strings.clone(value^, allocator)
	} else when T == Expression_Value {
		return expression_value_clone(value, allocator)
	} else when T == Number_Array {
		return number_array_clone(value, allocator)
	} else when T == Color_Array {
		return color_array_clone(value, allocator)
	} else when T == Projection_Definition {
		return projection_definition_clone(value)
	} else when T == Variable_Anchor_Offset_Collection {
		return variable_anchor_offset_collection_clone(value, allocator)
	} else when T == Formatted {
		return formatted_clone(value, allocator)
	} else when T == Expression_Image {
		return expression_image_clone(value, allocator)
	} else when intrinsics.type_is_dynamic_array(T) {
		out := make(T, 0, len(value), allocator)
		for &item in value {
			append(&out, converted_value_clone(&item, allocator))
		}
		return out
	} else {
		// Any other type of a property owns nothing.
		return value^
	}
}

@(private)
@(require_results)
converted_value_equal :: proc(a, b: ^$T) -> bool {
	when T == Expression_Value {
		return expression_value_equal(a, b)
	} else when T == Number_Array {
		return number_array_equal(a, b)
	} else when T == Color_Array {
		return color_array_equal(a, b)
	} else when T == Projection_Definition {
		return projection_definition_equal(a, b)
	} else when T == Variable_Anchor_Offset_Collection {
		return variable_anchor_offset_collection_equal(a, b)
	} else when T == Formatted {
		return formatted_equal(a, b)
	} else when T == Expression_Image {
		return expression_image_equal(a, b)
	} else when intrinsics.type_is_dynamic_array(T) {
		if len(a) != len(b) {
			return false
		}
		for &item, i in a {
			converted_value_equal(&item, &b[i]) or_return
		}
		return true
	} else {
		return a^ == b^
	}
}

// Writes a constant as `property_value_debug_format` shows it.
@(private)
converted_value_debug_format :: proc(b: ^strings.Builder, value: ^$T) {
	when T == bool {
		strings.write_string(b, "true" if value^ else "false")
	} else when T == f32 {
		support.write_rust_debug_f32(b, value^)
	} else when T == f64 {
		support.write_rust_debug_f64(b, value^)
	} else when T == string {
		support.write_rust_debug_str(b, value^)
	} else when T == Lat_Lng {
		strings.write_string(b, "LatLng { lat: ")
		support.write_rust_debug_f64(b, value.lat)
		strings.write_string(b, ", lon: ")
		support.write_rust_debug_f64(b, value.lon)
		strings.write_string(b, " }")
	} else when T == Rotation {
		strings.write_string(b, "Rotation { angle: ")
		support.write_rust_debug_f64(b, value.angle)
		strings.write_string(b, " }")
	} else when T == Expression_Value {
		expression_value_debug_format(b, value)
	} else when intrinsics.type_is_variant_of(Expression_Value, T) {
		// An alternative of `Expression_Value`, whose own text is
		// `<Alternative>(<payload>)`. The copy borrows from `value`.
		alternative := Expression_Value(value^)
		text := strings.builder_make(context.temp_allocator)
		expression_value_debug_format(&text, &alternative)
		payload := strings.to_string(text)
		strings.write_string(b, payload[strings.index_byte(payload, '(') + 1:len(payload) - 1])
	} else when intrinsics.type_is_dynamic_array(T) || intrinsics.type_is_array(T) {
		strings.write_byte(b, '[')
		for &item, i in value {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			converted_value_debug_format(b, &item)
		}
		strings.write_byte(b, ']')
	} else {
		// A style enum, as no layer property holds another type. It prints as
		// its name without underscores.
		name, _ := reflect.enum_name_from_value(value^)
		for c_ in name {
			if c_ != '_' {
				strings.write_rune(b, c_)
			}
		}
	}
}

// What a property without a value or a default of its own has.
@(private)
@(require_results)
converted_value_default :: proc($T: typeid) -> T {
	when T == Projection_Definition {
		return projection_definition_default()
	} else {
		return {}
	}
}

// A list writes its items here, as `mln_wire`'s own procs for lists don't see
// the types of this package.
@(private)
converted_value_write :: proc(value: ^$T, w: ^mln_wire.Writer) {
	when intrinsics.type_is_dynamic_array(T) {
		len_ := len(value)
		mln_wire.int_write(&len_, w)
		for &item in value {
			converted_value_write(&item, w)
		}
	} else {
		wire_write(value, w)
	}
}

// Reads what `converted_value_write` wrote, into memory from
// `context.allocator`.
@(private)
converted_value_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	when intrinsics.type_is_dynamic_array(T) {
		E :: intrinsics.type_elem_type(T)
		len_ := mln_wire.reader_length_of(r, E) or_return
		items := make(T, 0, len_)
		defer if !ok {
			converted_value_destroy(&items)
		}
		for _ in 0 ..< len_ {
			append(&items, converted_value_read(E, r) or_return)
		}
		return items, true
	} else {
		return wire_read(T, r)
	}
}

// The operations of a style value `V`: each picks the type's own.

// Returns memory from `allocator`; free it with `style_value_destroy`.
@(private)
@(require_results)
style_value_clone :: proc(value: ^$V, allocator := context.allocator) -> V {
	when V == Color_Ramp_Property_Value {
		return color_ramp_property_value_clone(value)
	} else {
		return property_value_clone(value, allocator)
	}
}

@(private)
@(require_results)
style_value_equal :: proc(a, b: ^$V) -> bool {
	when V == Color_Ramp_Property_Value {
		return color_ramp_property_value_equal(a, b)
	} else {
		return property_value_equal(a, b)
	}
}

@(private)
style_value_debug_format :: proc(b: ^strings.Builder, value: ^$V) {
	when V == Color_Ramp_Property_Value {
		color_ramp_property_value_debug_format(b, value)
	} else {
		property_value_debug_format(b, value)
	}
}

// Frees what the value owns, which came from `allocator`, and leaves it
// undefined.
@(private)
style_value_destroy :: proc(value: ^$V, allocator := context.allocator) {
	when V == Color_Ramp_Property_Value {
		color_ramp_property_value_destroy(value)
	} else {
		property_value_destroy(value, allocator)
	}
}

// `err` with its message in temp memory, where the error that a value's
// conversion returns lives. Takes ownership of `err`.
@(private)
@(require_results)
convertible_error_into_temp :: proc(err: Convertible_Error) -> Convertible_Error {
	err := err
	moved := convertible_error_clone(err, context.temp_allocator)
	convertible_error_destroy(&err)
	return moved
}

@(private = "file")
evaluates_to_image :: proc($T: typeid) -> bool {
	type := value_converter_expression_type(T, context.temp_allocator)
	return type_is(&type, Type_Image)
}

@(private = "file")
expr_transitions_on_global_state_change :: proc(
	expr: ^Property_Expression_Base,
	changed_keys: ^Sorted_Set(string),
) -> bool {
	deps := property_expression_base_dependencies(expr)
	return(
		expr.is_feature_constant &&
		deps & {.Elevation, .Tile} == {} &&
		.Global_State in deps &&
		global_state_refs_intersect(property_expression_base_global_state_refs(expr), changed_keys) \
	)
}

@(private = "file")
expr_retain_prior_global_state :: proc(expr: ^Property_Expression_Base, change: ^Global_State_Change) {
	if expr_transitions_on_global_state_change(expr, &change.changed_keys.sorted_set) {
		property_expression_base_pin_global_state(expr, support.arc_clone(change.prior_state))
	}
}

// Converts to undefined, a constant, or an expression (a constant when the
// expression is a literal of a `T`), as styles without experimental features
// do. Returns memory from `allocator`; free it with `property_value_destroy`.
// The error's message lives in temp memory.
// impl(StyleValue)
property_value_convert :: proc(
	$V: typeid/Property_Value($T),
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	result: V,
	err: Maybe(Convertible_Error),
) {
	return property_value_parse(V, value, info, functions, false, allocator)
}

// `property_value_convert`, which with `experimental_style` also reads values
// that only styles with experimental features have.
@(private)
property_value_parse :: proc(
	$V: typeid/Property_Value($T),
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	experimental_style: bool,
	allocator := context.allocator,
) -> (
	result: V,
	err: Maybe(Convertible_Error),
) {
	// What a `T` that `conversion_convert` reads owns comes from there.
	context.allocator = allocator
	expected :: proc(allocator: runtime.Allocator) -> Type {
		return value_converter_expression_type(T, allocator)
	}
	convert_default :: proc(
		value: ^Convertible,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> Maybe(Expression_Value) {
		context.allocator = allocator
		d, ok := conversion_convert(T, value, error)
		if !ok {
			return nil
		}
		defer converted_value_destroy(&d, allocator)
		return value_converter_to_expression_value(&d, allocator)
	}
	parsed, parse_err := parse_property_for_info(
		value,
		expected,
		convert_default,
		info,
		functions,
		experimental_style,
		allocator,
	)
	if e, failed := parse_err.?; failed {
		return {}, convertible_error_into_temp(e)
	}
	error: Convertible_Error
	ok: bool
	if result, ok = parsed_into_property(T, parsed, value, experimental_style, &error, allocator); !ok {
		return {}, convertible_error_into_temp(error)
	}
	convertible_error_destroy(&error)
	return result, nil
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
// impl(StyleValue)
@(require_results)
property_value_style_property :: proc(self: ^Property_Value($T), allocator := context.allocator) -> Style_Property {
	return make_style_property(self, allocator)
}

// The value for a frame, as `evaluation` says, with `default` for an undefined
// value. Takes ownership of `default`. Returns memory from `allocator`; free it
// with `evaluated_destroy`.
// impl(StyleValue)
@(require_results)
property_value_evaluate :: proc(
	self: ^Property_Value($T),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	allocator := context.allocator,
) -> Evaluated(T) {
	destroy_t :: proc(item: ^T, allocator: runtime.Allocator) {
		converted_value_destroy(item, allocator)
	}
	switch evaluation {
	case .Plain:
		return evaluated_plain(self, parameters, default, destroy_t, allocator)
	case .Integer_Zoom:
		return evaluated_integer_zoom(self, parameters, default, destroy_t, allocator)
	case .Cross_Faded:
		return evaluated_cross_faded(self, parameters, default, destroy_t, allocator)
	case .Cross_Faded_Per_Feature:
		return evaluated_cross_faded_per_feature(self, parameters, default, destroy_t, allocator)
	case .Cross_Faded_Or_Per_Feature:
		return evaluated_cross_faded_or_per_feature(self, parameters, default, destroy_t, allocator)
	}
	return {}
}

// impl(StyleValue)
@(require_results)
property_value_is_undefined :: proc(self: ^Property_Value($T)) -> bool {
	_, ok := self.(Property_Value_Undefined)
	return ok
}

// impl(StyleValue)
@(require_results)
property_value_is_data_driven :: proc(self: ^Property_Value($T)) -> bool {
	expression := property_value_as_expression(self)
	if expression == nil {
		return false
	}
	return(
		!expression.base.is_feature_constant ||
		property_expression_base_dependencies(&expression.base) & {.Elevation, .Tile} != {} \
	)
}

// impl(StyleValue)
@(require_results)
property_value_dependencies :: proc(self: ^Property_Value($T)) -> Dependencies {
	expression := property_value_as_expression(self)
	return property_expression_base_dependencies(&expression.base) if expression != nil else {}
}

// Nil for none. The set borrows `self`.
// impl(StyleValue)
@(require_results)
property_value_global_state_refs :: proc(self: ^Property_Value($T)) -> ^Sorted_Set(string) {
	expression := property_value_as_expression(self)
	return property_expression_base_global_state_refs(&expression.base) if expression != nil else nil
}

// Nil for none. The set borrows `self`.
// impl(StyleValue)
@(require_results)
property_value_host_function_refs :: proc(self: ^Property_Value($T)) -> ^Sorted_Set(string) {
	expression := property_value_as_expression(self)
	return property_expression_base_host_function_refs(&expression.base) if expression != nil else nil
}

// Whether the values differ and either may differ by feature.
@(private)
@(require_results)
property_value_has_data_driven_property_difference :: proc(self, other: ^Property_Value($T)) -> bool {
	return(
		(property_value_is_data_driven(self) || property_value_is_data_driven(other)) &&
		!property_value_equal(self, other) \
	)
}

// impl(StyleValue)
@(require_results)
property_value_constant_differs :: proc(self, other: ^Property_Value($T)) -> bool {
	a, b := property_value_as_constant(self), property_value_as_constant(other)
	return a != nil && b != nil && !converted_value_equal(a, b)
}

// A value that reads a changed key transitions unless it differs by
// feature or is a pattern image: images are never interpolated, so a
// transition would only delay the image the tiles are laid out with.
// `changed_keys` nil: unknown.
// impl(StyleValue)
@(require_results)
property_value_transitions_on_global_state_change :: proc(
	self: ^Property_Value($T),
	changed_keys: ^Sorted_Set(string),
) -> bool {
	expression := property_value_as_expression(self)
	if expression == nil || evaluates_to_image(T) {
		return false
	}
	return expr_transitions_on_global_state_change(&expression.base, changed_keys)
}

// impl(StyleValue)
property_value_retain_prior_global_state :: proc(self: ^Property_Value($T), change: ^Global_State_Change) {
	if evaluates_to_image(T) {
		return
	}
	if expression := property_value_as_expression(self); expression != nil {
		expr_retain_prior_global_state(&expression.base, change)
	}
}
