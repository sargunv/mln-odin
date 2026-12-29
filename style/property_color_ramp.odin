package mln_style

import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// The value of a color ramp property: `heatmap-color`, `color-relief-color` or
// `line-gradient`.
//
// Evaluating the property gives its default, while the render layers evaluate
// the expression separately to build their color-ramp textures. Referenced
// global-state keys are retained so those textures are rebuilt only when one of
// those keys changes.
//
// Crosses as the expression; the global-state keys are collected from it
// again.
//
// The zero value is undefined. Free it with
// `color_ramp_property_value_destroy`.
Color_Ramp_Property_Value :: struct {
	value:              ^Shared_Expr, // Strong. nil: none.
	global_state_refs:  ^Shared_Sorted_Set(string), // Strong. nil: none.
	host_function_refs: ^Shared_Sorted_Set(string), // Strong. nil: none.
}

// A `Sorted_Set` behind a refcount.
Shared_Sorted_Set :: struct($T: typeid) {
	using arc:  support.Arc,
	sorted_set: Sorted_Set(T), // Owned.
}

// For `support.arc_create`.
shared_sorted_set_destroy :: proc(self: ^Shared_Sorted_Set($T)) {
	sorted_set_destroy(&self.sorted_set)
}

// Writes `refs` as `Some({..})`, or `None` for nil.
@(private)
shared_refs_debug_format :: proc(b: ^strings.Builder, refs: ^Shared_Sorted_Set(string)) {
	if refs == nil {
		strings.write_string(b, "None")
		return
	}
	strings.write_string(b, "Some(")
	sorted_set_debug_format(b, &refs.sorted_set)
	strings.write_byte(b, ')')
}

// Shares the expression and the key sets.
@(require_results)
color_ramp_property_value_clone :: proc(self: ^Color_Ramp_Property_Value) -> Color_Ramp_Property_Value {
	return {
		value = support.arc_clone(self.value),
		global_state_refs = support.arc_clone(self.global_state_refs),
		host_function_refs = support.arc_clone(self.host_function_refs),
	}
}

color_ramp_property_value_destroy :: proc(self: ^Color_Ramp_Property_Value) {
	support.arc_release(self.value)
	support.arc_release(self.global_state_refs)
	support.arc_release(self.host_function_refs)
	self^ = {}
}

// Writes `ColorRampPropertyValue { value: Some(..), global_state_refs:
// Some({..}), host_function_refs: None }`.
@(private)
color_ramp_property_value_debug_format :: proc(b: ^strings.Builder, self: ^Color_Ramp_Property_Value) {
	strings.write_string(b, "ColorRampPropertyValue { value: ")
	if self.value != nil {
		strings.write_string(b, "Some(")
		expr_debug_format(b, &self.value.expr)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, ", global_state_refs: ")
	shared_refs_debug_format(b, self.global_state_refs)
	strings.write_string(b, ", host_function_refs: ")
	shared_refs_debug_format(b, self.host_function_refs)
	strings.write_string(b, " }")
}

// Both undefined, or equal expressions.
@(require_results)
color_ramp_property_value_equal :: proc(self, other: ^Color_Ramp_Property_Value) -> bool {
	if self.value == nil || other.value == nil {
		return self.value == nil && other.value == nil
	}
	return expr_equal(&self.value.expr, &other.value.expr)
}

// Crosses as the expression (`optional_expression_write`).
// impl(Wire)
color_ramp_property_value_write :: proc(self: ^Color_Ramp_Property_Value, w: ^mln_wire.Writer) {
	optional_expression_write(&self.value, w)
}

// Reads the expression and collects its global-state keys again. What it
// owns is from `context.allocator`.
// impl(Wire)
color_ramp_property_value_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Color_Ramp_Property_Value {
	expression := optional_expression_read(^Shared_Expr, r) or_return
	return color_ramp_property_value_make(expression), true
}

// A ramp of `value` (nil: undefined), with the global-state keys and host
// functions it reads. Takes ownership of `value`, a strong reference. The
// key sets come from `allocator`.
@(private)
@(require_results)
color_ramp_property_value_make :: proc(
	value: ^Shared_Expr,
	allocator := context.allocator,
) -> Color_Ramp_Property_Value {
	if value == nil {
		return {}
	}
	return {
		value = value,
		global_state_refs = collect_global_state_refs_shared(&value.expr, allocator),
		host_function_refs = collect_host_function_refs_shared(&value.expr, allocator),
	}
}

// The ramp's color at `ramp_evaluation_parameter`, or the default color when
// the value is undefined or doesn't evaluate to a color. `global_state` is
// borrowed; nil: none.
@(require_results)
color_ramp_property_value_evaluate_ramp :: proc(
	self: ^Color_Ramp_Property_Value,
	ramp_evaluation_parameter: f64,
	global_state: ^Global_State_Map,
) -> Color {
	return color_ramp_property_value_evaluate_ramp_with_camera(self, ramp_evaluation_parameter, global_state, nil)
}

// Like `color_ramp_property_value_evaluate_ramp`, supplying optional camera
// state for expressions with `Dependency.Camera`.
@(require_results)
color_ramp_property_value_evaluate_ramp_with_camera :: proc(
	self: ^Color_Ramp_Property_Value,
	ramp_evaluation_parameter: f64,
	global_state: ^Global_State_Map,
	camera: Maybe(Camera_Context),
) -> Color {
	if self.value == nil {
		return {}
	}
	cx := Evaluation_Context {
		color_ramp_parameter = ramp_evaluation_parameter,
		global_state         = global_state,
		camera               = camera,
	}
	result, err := expr_evaluate(&self.value.expr, &cx)
	if err != nil {
		return {}
	}
	defer expression_value_destroy(&result)
	return from_expression_value(Color, &result) or_else {}
}

// The expression, borrowed from `self`, or nil when the value is
// undefined.
@(require_results)
color_ramp_property_value_expression :: proc(self: ^Color_Ramp_Property_Value) -> ^Expr {
	return &self.value.expr if self.value != nil else nil
}

// A color ramp is always an expression, so of `info`'s flags only whether
// it may read `["elevation"]` applies.
//
// Returns memory from `allocator`; free it with
// `color_ramp_property_value_destroy`. The error's message lives in temp
// memory.
// impl(StyleValue)
@(require_results)
color_ramp_property_value_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	result: T,
	err: Maybe(Convertible_Error),
) where T ==
	Color_Ramp_Property_Value {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	ramp, ok := convert_color_ramp_property_value(value, &error, functions, allocator)
	if !ok {
		return {}, convertible_error_clone(error, context.temp_allocator)
	}
	dependencies := color_ramp_property_value_dependencies(&ramp)
	if failure := check_elevation(dependencies, info.elevation, context.temp_allocator); failure != nil {
		color_ramp_property_value_destroy(&ramp)
		return {}, failure
	}
	if failure := check_tile(dependencies, false, context.temp_allocator); failure != nil {
		color_ramp_property_value_destroy(&ramp)
		return {}, failure
	}
	return ramp, nil
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
// impl(StyleValue)
@(require_results)
color_ramp_property_value_style_property :: proc(
	self: ^Color_Ramp_Property_Value,
	allocator := context.allocator,
) -> Style_Property {
	return make_color_ramp_style_property(self, allocator)
}

// The default: a layer builds its ramp from the expression itself.
// impl(StyleValue)
@(require_results)
color_ramp_property_value_evaluate :: proc(
	self: ^Color_Ramp_Property_Value,
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: Color,
	allocator := context.allocator,
) -> Evaluated(Color) {
	return default
}

// impl(StyleValue)
@(require_results)
color_ramp_property_value_is_undefined :: proc(self: ^Color_Ramp_Property_Value) -> bool {
	return self.value == nil
}

// impl(StyleValue)
@(require_results)
color_ramp_property_value_is_data_driven :: proc(self: ^Color_Ramp_Property_Value) -> bool {
	return false
}

// impl(StyleValue)
@(require_results)
color_ramp_property_value_dependencies :: proc(self: ^Color_Ramp_Property_Value) -> Dependencies {
	return self.value.expr.deps if self.value != nil else {}
}

// The global-state keys the expression reads, borrowed from `self`; nil: none.
// impl(StyleValue)
@(require_results)
color_ramp_property_value_global_state_refs :: proc(self: ^Color_Ramp_Property_Value) -> ^Sorted_Set(string) {
	return &self.global_state_refs.sorted_set if self.global_state_refs != nil else nil
}

// The host functions the expression calls, borrowed from `self`; nil: none.
// impl(StyleValue)
@(require_results)
color_ramp_property_value_host_function_refs :: proc(self: ^Color_Ramp_Property_Value) -> ^Sorted_Set(string) {
	return &self.host_function_refs.sorted_set if self.host_function_refs != nil else nil
}

// False: a ramp is an expression, never a constant.
// impl(StyleValue)
@(private)
@(require_results)
color_ramp_property_value_constant_differs :: proc(self, other: ^Color_Ramp_Property_Value) -> bool {
	return false
}

// False: a layer builds its ramp from the expression itself, so no value
// transitions.
// impl(StyleValue)
@(private)
@(require_results)
color_ramp_property_value_transitions_on_global_state_change :: proc(
	self: ^Color_Ramp_Property_Value,
	changed_keys: ^Sorted_Set(string),
) -> bool {
	return false
}

// Does nothing: no value of a ramp transitions.
// impl(StyleValue)
@(private)
color_ramp_property_value_retain_prior_global_state :: proc(
	self: ^Color_Ramp_Property_Value,
	change: ^Global_State_Change,
) {
}

// Converts a color ramp property value, an expression that parses against
// `functions`. `ok` is false once `error` says why the value doesn't convert;
// `error`'s message comes from `allocator`.
//
// Returns memory from `allocator`; free it with
// `color_ramp_property_value_destroy`.
@(private)
@(require_results)
convert_color_ramp_property_value :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	ramp: Color_Ramp_Property_Value,
	ok: bool,
) {
	if convertible_is_undefined(value) {
		return {}, true
	}
	if !is_expression(value, functions) {
		convertible_error_set(error, "color ramp must be an expression", allocator)
		return {}, false
	}
	ctx := parsing_context_with_expected(functions, Type_Color{}, allocator)
	defer parsing_context_destroy(&ctx)
	expression, parsed := parsing_context_parse_layer_property_expression(&ctx, value)
	if !parsed {
		convertible_error_set(error, parsing_context_combined_errors(&ctx, context.temp_allocator), allocator)
		return {}, false
	}

	deps := expression.expr.deps
	if .Feature in deps && .Elevation not_in deps {
		convertible_error_set(error, "data expressions not supported", allocator)
		support.arc_release(expression)
		return {}, false
	}
	if .Zoom in deps {
		convertible_error_set(error, "zoom expressions not supported", allocator)
		support.arc_release(expression)
		return {}, false
	}

	return color_ramp_property_value_make(expression, allocator), true
}
