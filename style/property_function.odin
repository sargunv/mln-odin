package mln_style

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"

import "mln:support"

// Legacy functions and `{token}` strings, rewritten as the expressions the
// style specification defines them by. The parser then types and checks
// them as it does any other expression.
//
// The feature `Feature_Value` trees this file builds die in the call that
// builds them unless a proc returns one: a proc that returns a tree builds it
// from the `allocator` it takes, and takes ownership of the trees it is given,
// which must come from that allocator.

// The parser's errors for an expression a conversion wrote, without their
// positions: those are in that expression, not in the style. Returns memory
// from `allocator`.
@(private)
@(require_results)
conversion_errors :: proc(ctx: ^Parsing_Context, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for error, i in ctx.errors {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, error.message)
	}
	return strings.to_string(b)
}

// `[name, args...]`. Takes ownership of each of `args`. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
op :: proc(name: string, args: []Feature_Value, allocator := context.allocator) -> Feature_Value {
	array := make([dynamic]Feature_Value, 0, 1 + len(args), allocator)
	append(&array, feature_value_from_string(name, allocator))
	append(&array, ..args)
	return array
}

// `["get", key]`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
@(require_results)
function_get :: proc(key: string, allocator := context.allocator) -> Feature_Value {
	return op("get", {feature_value_from_string(key, allocator)}, allocator)
}

// An expression that evaluates to `value`. Takes ownership of `value`.
// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
function_literal :: proc(value: Feature_Value, allocator := context.allocator) -> Feature_Value {
	#partial switch _ in value {
	case [dynamic]Feature_Value, Value_Object:
		return op("literal", {value}, allocator)
	}
	return value
}

// `value` as a number; false when it isn't one.
@(private)
@(require_results)
function_number :: proc(value: ^Feature_Value) -> (number: f64, ok: bool) {
	#partial switch n in value {
	case u64:
		return f64(n), true
	case i64:
		return f64(n), true
	case f64:
		return n, true
	}
	return {}, false
}

// The largest integer that `match` takes as a label, 2^53 - 1.
@(private = "file")
MAX_SAFE_INTEGER :: 9_007_199_254_740_991.0

// Whether `match` takes `labels` as they are: all strings, or all integers.
@(private)
@(require_results)
matchable :: proc(labels: []Feature_Value) -> bool {
	all_strings := true
	for label in labels {
		if _, ok := label.(string); !ok {
			all_strings = false
			break
		}
	}
	if all_strings {
		return true
	}
	for &label in labels {
		n := function_number(&label) or_return
		if !(n - math.trunc(n) == 0.0 && abs(n) <= MAX_SAFE_INTEGER) {
			return false
		}
	}
	return true
}

// A piece of a string with `{token}`s; both borrow the source string.
@(private = "file")
Piece :: union #no_nil {
	Piece_Text,
	Piece_Token,
}
@(private = "file")
Piece_Text :: distinct string // Borrowed: valid while the source string lives.
@(private = "file")
Piece_Token :: distinct string // Borrowed: valid while the source string lives.

// `source` split into text and the names of its `{token}`s. The pieces
// borrow `source`. Returns memory from `allocator`; free it with `delete`.
@(private = "file")
@(require_results)
pieces :: proc(source: string, allocator := context.allocator) -> []Piece {
	end := len(source)
	result := make([dynamic]Piece, allocator)
	pos := 0
	for pos != end {
		open := pos
		for open < end && source[open] != '{' {
			open += 1
		}
		if pos != open {
			append(&result, Piece_Text(source[pos:open]))
		}
		if open == end {
			break
		}
		close := open + 1
		for close < end && source[close] != '{' && source[close] != '}' {
			close += 1
		}
		if close != end && source[close] == '}' {
			append(&result, Piece_Token(source[open + 1:close]))
			pos = close + 1
		} else {
			append(&result, Piece_Text(source[open:close]))
			pos = close
		}
	}
	return result[:]
}

// Whether `source` contains a `{token}`.
@(private)
@(require_results)
has_tokens :: proc(source: string) -> bool {
	for piece in pieces(source, context.temp_allocator) {
		if _, ok := piece.(Piece_Token); ok {
			return true
		}
	}
	return false
}

// `source` with each `{token}` replaced by the feature's property of that
// name. Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
token_string_expression :: proc(source: string, allocator := context.allocator) -> Feature_Value {
	inputs := make([dynamic]Feature_Value, context.temp_allocator)
	for piece in pieces(source, context.temp_allocator) {
		switch p in piece {
		case Piece_Text:
			append(&inputs, feature_value_from_string(string(p), allocator))
		case Piece_Token:
			append(&inputs, function_get(string(p), allocator))
		}
	}
	return op("to-string" if len(inputs) == 1 else "concat", inputs[:], allocator)
}

@(private = "file")
Kind :: enum {
	Interval,
	Exponential,
	Categorical,
}

// Sets `error`'s message to `message` (a copy from `context.allocator`,
// replacing the old one) and returns `ok` false.
@(private = "file")
fail :: proc($T: typeid, error: ^Convertible_Error, message: string) -> (value: T, ok: bool) {
	convertible_error_set(error, message)
	return
}

// A stop of a legacy function: its input and the expression of its output. Owns
// both, from one allocator.
@(private = "file")
Stop :: struct {
	input:  Feature_Value, // Owned. The input.
	output: Feature_Value, // Owned. The output's expression.
}

// A stop with a numeric input. Owns its output, from the allocator of the stops
// it came from.
@(private = "file")
Numeric_Stop :: struct {
	input:  f64, // The input.
	output: Feature_Value, // Owned. The output's expression.
}

// Frees the array, and each stop's values, which came from `allocator`.
@(private = "file")
stops_destroy :: proc(self: ^[dynamic]Stop, allocator: runtime.Allocator) {
	for &stop in self {
		feature_value_destroy(&stop.input, allocator)
		feature_value_destroy(&stop.output, allocator)
	}
	delete(self^)
	self^ = {}
}

// Frees the array, and each stop's output, which came from `allocator`.
@(private = "file")
numeric_stops_destroy :: proc(self: ^[dynamic]Numeric_Stop, allocator: runtime.Allocator) {
	for &stop in self {
		feature_value_destroy(&stop.output, allocator)
	}
	delete(self^)
	self^ = {}
}

// The expression of a stop's output; where `tokens`, its tokens (`{name}`) read
// properties. Takes ownership of `output`. Returns memory from `allocator`.
@(private = "file")
stop_expression :: proc(output: Feature_Value, tokens: bool, allocator: runtime.Allocator) -> Feature_Value {
	if s, ok := output.(string); ok && tokens && has_tokens(s) {
		output := output
		defer feature_value_destroy(&output, allocator)
		return token_string_expression(s, allocator)
	}
	return function_literal(output, allocator)
}

// The function's stops, each its input and the expression of its output.
// `tokens` says whether an output's tokens (`{name}`) read properties. `ok` is
// false once `error` says why. Returns memory from `allocator`: free each
// stop's values with `feature_value_destroy`, then the array.
@(private = "file")
stops :: proc(
	function: ^Convertible,
	error: ^Convertible_Error,
	tokens: bool,
	allocator := context.allocator,
) -> (
	result: [dynamic]Stop,
	ok: bool,
) {
	stops, has_stops := convertible_object_member(function, "stops")
	if !has_stops {
		return fail([dynamic]Stop, error, "function value must specify stops")
	}
	if !convertible_is_array(&stops) {
		return fail([dynamic]Stop, error, "function stops must be an array")
	}
	length := convertible_array_length(&stops)
	if length == 0 {
		return fail([dynamic]Stop, error, "function must have at least one stop")
	}
	items := make([dynamic]Stop, 0, length, allocator)
	defer if !ok {
		stops_destroy(&items, allocator)
	}
	for i in 0 ..< length {
		stop := convertible_array_member(&stops, i)
		if !convertible_is_array(&stop) {
			return fail([dynamic]Stop, error, "function stop must be an array")
		}
		if convertible_array_length(&stop) != 2 {
			return fail([dynamic]Stop, error, "function stop must have two elements")
		}
		stop_input := convertible_array_member(&stop, 0)
		stop_output := convertible_array_member(&stop, 1)
		append(
			&items,
			Stop {
				input = convertible_clone_value(&stop_input, allocator),
				output = stop_expression(convertible_clone_value(&stop_output, allocator), tokens, allocator),
			},
		)
	}
	return items, true
}

// Stops with numeric inputs, in ascending order, keeping the first of equal
// inputs. Takes ownership of `stops`, which came from `allocator`. `ok` is
// false once `error` says why. Returns memory from `allocator`: free each
// stop's output with `feature_value_destroy`, then the array.
@(private = "file")
numeric :: proc(
	stops: [dynamic]Stop,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	result: [dynamic]Numeric_Stop,
	ok: bool,
) {
	stops := stops
	// Every value left in it: those that `numeric` does not move out.
	defer stops_destroy(&stops, allocator)
	items := make([dynamic]Numeric_Stop, 0, len(stops), allocator)
	defer if !ok {
		numeric_stops_destroy(&items, allocator)
	}
	for &stop in stops {
		input, is_number := function_number(&stop.input)
		if !is_number {
			return fail([dynamic]Numeric_Stop, error, "stop domain value must be a number")
		}
		append(&items, Numeric_Stop{input = input, output = stop.output})
		stop.output = Feature_Value_Null{}
	}
	sort_by(items[:], proc(a, b: ^Numeric_Stop) -> slice.Ordering {return support.total_cmp(a.input, b.input)})
	// Keep the first of equal inputs.
	kept := 0
	for &item, i in items {
		if i > 0 && items[kept - 1].input == item.input {
			feature_value_destroy(&item.output, allocator)
			continue
		}
		items[kept] = item
		kept += 1
	}
	resize(&items, kept)
	return items, true
}

// `["step", input, ...]` over `stops`. Takes ownership of `input` and
// `stops`, which came from `allocator`. Returns memory from `allocator`; free
// it with `feature_value_destroy`.
@(private = "file")
@(require_results)
step :: proc(input: Feature_Value, stops: [dynamic]Numeric_Stop, allocator := context.allocator) -> Feature_Value {
	stops := stops
	defer delete(stops)
	expression := make([dynamic]Feature_Value, 0, 2 + 2 * len(stops), allocator)
	append(&expression, feature_value_from_string("step", allocator), input)
	for stop, i in stops {
		if i > 0 {
			append(&expression, stop.input)
		}
		append(&expression, stop.output)
	}
	// "step" takes at least one stop besides its base.
	if len(expression) == 3 {
		base := feature_value_clone(&expression[2], allocator)
		append(&expression, f64(0.0), base)
	}
	return expression
}

// How an exponential function interpolates: the operator its color space
// picks, and its base.
@(private = "file")
Curve :: struct {
	operator: string, // A constant.
	base:     f64,
}

// The curve of `function`, whose output is `ty`. `ok` is false once `error`
// says why.
@(private = "file")
curve_make :: proc(function: ^Convertible, ty: ^Type, error: ^Convertible_Error) -> (curve: Curve, ok: bool) {
	base := 1.0
	if member, has_base := convertible_object_member(function, "base"); has_base {
		number, is_number := convertible_to_double(&member)
		if !is_number {
			return fail(Curve, error, "function base must be a number")
		}
		base = number
	}
	color_space: string
	if member, has_color_space := convertible_object_member(function, "colorSpace"); has_color_space {
		color_space, _ = convertible_to_string(&member, context.temp_allocator)
	}
	operator := "interpolate"
	if type_is(ty, Type_Color) || type_is(ty, Type_Color_Array) {
		switch color_space {
		case "lab":
			operator = "interpolate-lab"
		case "hcl":
			operator = "interpolate-hcl"
		case "oklch":
			operator = "interpolate-oklch"
		case "oklab":
			operator = "interpolate-oklab"
		}
	}
	return {operator, base}, true
}

// `[operator, interpolation, input, ...]` over `stops`. Takes ownership of
// `input` and `stops`, which came from `allocator`. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private = "file")
@(require_results)
curve_interpolate :: proc(
	curve: Curve,
	input: Feature_Value,
	stops: [dynamic]Numeric_Stop,
	allocator := context.allocator,
) -> Feature_Value {
	stops := stops
	defer delete(stops)
	interpolation := op("linear", {}, allocator) if curve.base == 1.0 else op("exponential", {curve.base}, allocator)
	expression := make([dynamic]Feature_Value, 0, 3 + 2 * len(stops), allocator)
	append(&expression, feature_value_from_string(curve.operator, allocator), interpolation, input)
	for stop in stops {
		append(&expression, stop.input, stop.output)
	}
	return expression
}

// `expression` where `property` is a number, else `default` (nil: `expression`
// alone). Takes ownership of `expression`, which came from `allocator`; copies
// `default`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private = "file")
@(require_results)
number_or :: proc(
	property: string,
	expression: Feature_Value,
	default: ^Feature_Value,
	allocator := context.allocator,
) -> Feature_Value {
	if default == nil {
		return expression
	}
	type_of_property := op("typeof", {function_get(property, allocator)}, allocator)
	is_number := op("==", {type_of_property, feature_value_from_string("number", allocator)}, allocator)
	return op("case", {is_number, expression, feature_value_clone(default, allocator)}, allocator)
}

// The output of the stop whose input `property` equals, else `default`, or an
// error for nil. Takes ownership of `stops`, which came from `allocator`;
// copies `default`. `ok` is false once `error` says why. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private = "file")
categorical :: proc(
	property: string,
	stops: [dynamic]Stop,
	default: ^Feature_Value,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	stops := stops
	// Every value left in it: those that a branch does not take.
	defer stops_destroy(&stops, allocator)
	branches := make([dynamic]Stop, 0, len(stops), allocator)
	// Every branch, until the expression below takes their values.
	defer stops_destroy(&branches, allocator)
	stops_loop: for &stop in stops {
		#partial switch _ in stop.input {
		case string, bool:
		case:
			n, is_number := function_number(&stop.input)
			if !is_number {
				return fail(Feature_Value, error, "stop domain value must be a number, string, or boolean")
			}
			stop.input = n
		}
		for &branch in branches {
			if feature_value_equal(&branch.input, &stop.input) {
				continue stops_loop
			}
		}
		append(&branches, stop)
		stop = {}
	}
	// Without a default, the property's default value replaces the error.
	fallback: Feature_Value
	if default != nil {
		fallback = feature_value_clone(default, allocator)
	} else {
		fallback = op("error", {feature_value_from_string("replaced with default", allocator)}, allocator)
	}
	// Borrowed from `branches`.
	labels := make([dynamic]Feature_Value, 0, len(branches), context.temp_allocator)
	for branch in branches {
		append(&labels, branch.input)
	}
	expression := make([dynamic]Feature_Value, 0, 2 * len(branches) + 3, allocator)
	if matchable(labels[:]) {
		append(&expression, feature_value_from_string("match", allocator), function_get(property, allocator))
		for branch in branches {
			append(&expression, branch.input, branch.output)
		}
	} else {
		append(&expression, feature_value_from_string("case", allocator))
		for branch in branches {
			append(&expression, op("==", {function_get(property, allocator), branch.input}, allocator), branch.output)
		}
	}
	clear(&branches) // `expression` owns their values now.
	append(&expression, fallback)
	return expression, true
}

// The feature's `property`, as `ty`. Takes ownership of `default`, which
// came from `allocator`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private = "file")
@(require_results)
identity :: proc(
	ty: ^Type,
	property: string,
	default: Maybe(Feature_Value),
	allocator := context.allocator,
) -> Feature_Value {
	get := function_get(property, allocator)
	default, ok := default.?
	if !ok {
		// The parser asserts or coerces a value to the property's type, but
		// it coerces to a string, which a function asserts.
		return op("string", {get}, allocator) if type_is(ty, Type_String) else get
	}
	#partial switch array in ty {
	case Type_Number:
		return op("number", {get, default}, allocator)
	case Type_String:
		return op("string", {get, default}, allocator)
	case Type_Boolean:
		return op("boolean", {get, default}, allocator)
	case Type_Color:
		return op("to-color", {get, default}, allocator)
	case Type_Padding:
		return op("to-padding", {get, default}, allocator)
	case ^Array:
		item := "value"
		#partial switch _ in array.item_type {
		case Type_Number:
			item = "number"
		case Type_String:
			item = "string"
		case Type_Boolean:
			item = "boolean"
		}
		length: Feature_Value
		if n, sized := array.n.?; sized {
			length = u64(n)
		}
		return op("array", {feature_value_from_string(item, allocator), length, get, default}, allocator)
	}
	return op("coalesce", {get, default}, allocator)
}

// `function`, a legacy function, as the expression it stands for, whose
// output is `ty`. `interpolated` is whether the property's stops may
// interpolate. With `convert_tokens`, the `{token}`s of a zoom function's
// string outputs read the feature's properties. The expression parses against
// `functions`.
//
// `ok` is false once `error` says why. Returns a strong reference from
// `allocator`.
parse_function :: proc(
	function: ^Convertible,
	ty: ^Type,
	interpolated: bool,
	convert_tokens: bool,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	expr: ^Shared_Expr,
	ok: bool,
) {
	expression := function_expression(
		function,
		ty,
		interpolated,
		convert_tokens,
		error,
		context.temp_allocator,
	) or_return
	return parse_converted(&expression, ty, functions, error, allocator)
}

// Parses `expression`, which a conversion wrote, as a property's
// expression whose output is `ty`, against `functions`.
//
// `ok` is false once `error` says why. Returns a strong reference from
// `allocator`.
@(private)
parse_converted :: proc(
	expression: ^Feature_Value,
	ty: ^Type,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	expr: ^Shared_Expr,
	ok: bool,
) {
	ctx := parsing_context_with_expected(functions, type_clone(ty, allocator), allocator)
	defer parsing_context_destroy(&ctx)
	value := convertible_from_t(expression)
	expr, ok = parsing_context_parse_layer_property_expression(&ctx, &value)
	if !ok {
		convertible_error_set(error, conversion_errors(&ctx, context.temp_allocator))
	}
	return
}

// The expression `function` stands for, whose output is `ty`. `ok` is false
// once `error` says why. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
function_expression :: proc(
	function: ^Convertible,
	ty: ^Type,
	interpolated: bool,
	convert_tokens: bool,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	if !convertible_is_object(function) {
		return fail(Feature_Value, error, "function must be an object")
	}

	// Nil for an identity function.
	kind: Maybe(Kind)
	if type_, has_type := convertible_object_member(function, "type"); has_type {
		name, _ := convertible_to_string(&type_, context.temp_allocator)
		switch {
		case name == "interval":
			kind = .Interval
		case name == "exponential" && interpolated:
			kind = .Exponential
		case name == "categorical":
			kind = .Categorical
		case name == "identity":
			kind = nil
		case:
			return fail(Feature_Value, error, "unsupported function type")
		}
	} else {
		kind = .Exponential if interpolated else .Interval
	}
	default: Maybe(Feature_Value)
	if member, has_default := convertible_object_member(function, "default"); has_default {
		default = function_literal(convertible_clone_value(&member, allocator), allocator)
	}
	// Frees the default unless `identity` takes it.
	defer if d, has_default := &default.?; has_default {
		feature_value_destroy(d, allocator)
	}

	property_member, has_property := convertible_object_member(function, "property")
	if !has_property {
		zoom_function_stops := stops(function, error, convert_tokens, allocator) or_return
		numeric_stops := numeric(zoom_function_stops, error, allocator) or_return
		defer if !ok {
			numeric_stops_destroy(&numeric_stops, allocator)
		}
		if kind == .Interval {
			return step(op("zoom", {}, allocator), numeric_stops, allocator), true
		}
		if kind == .Exponential {
			curve := curve_make(function, ty, error) or_return
			return curve_interpolate(curve, op("zoom", {}, allocator), numeric_stops, allocator), true
		}
		return fail(Feature_Value, error, "unsupported function type")
	}
	property, property_is_string := convertible_to_string(&property_member, context.temp_allocator)
	if !property_is_string {
		return fail(Feature_Value, error, "function property must be a string")
	}

	if kind == nil {
		moved := default
		default = nil
		return identity(ty, property, moved, allocator), true
	}

	function_stops := stops(function, error, false, allocator) or_return
	// Every value left in it: those not taken below.
	defer stops_destroy(&function_stops, allocator)
	curve := curve_make(function, ty, error) or_return
	stop_default, _ := &default.?
	by_property := Property_Function {
		kind     = kind.? or_else .Interval,
		property = property,
		curve    = curve,
		default  = stop_default,
	}

	if _, is_object := function_stops[0].input.(Value_Object); !is_object {
		moved := function_stops
		function_stops = {}
		return property_function_expression(&by_property, moved, error, allocator)
	}

	// A zoom-and-property function: a property function at each zoom.
	zooms := make([dynamic]Zoom_Stops, allocator)
	defer {
		for &zoom in zooms {
			stops_destroy(&zoom.stops, allocator)
		}
		delete(zooms)
	}
	for &stop in function_stops {
		input, is_object := &stop.input.(Value_Object)
		if !is_object {
			return fail(Feature_Value, error, "stop input must be an object")
		}
		zoom_member, has_zoom := sorted_map_get(input, "zoom")
		if !has_zoom {
			return fail(Feature_Value, error, "stop input must specify zoom")
		}
		zoom, zoom_is_number := function_number(zoom_member)
		if !zoom_is_number {
			return fail(Feature_Value, error, "stop domain value must be a number")
		}
		stop_value, has_value := sorted_map_get(input, "value")
		if !has_value {
			return fail(Feature_Value, error, "stop input must specify value")
		}
		// The first zoom that isn't below `zoom`.
		i, _ := support.binary_search_by(zooms[:], zoom, proc(item: Zoom_Stops, zoom: f64) -> slice.Ordering {
			return .Less if item.zoom < zoom else .Greater
		})
		if i >= len(zooms) || zooms[i].zoom != zoom {
			inject_at(&zooms, i, Zoom_Stops{zoom = zoom, stops = make([dynamic]Stop, allocator)})
		}
		append(&zooms[i].stops, Stop{input = feature_value_clone(stop_value, allocator), output = stop.output})
		stop.output = Feature_Value_Null{}
	}
	zoom_stops := make([dynamic]Numeric_Stop, 0, len(zooms), allocator)
	defer if !ok {
		numeric_stops_destroy(&zoom_stops, allocator)
	}
	for &zoom in zooms {
		moved := zoom.stops
		zoom.stops = {}
		expression := property_function_expression(&by_property, moved, error, allocator) or_return
		append(&zoom_stops, Numeric_Stop{input = zoom.zoom, output = expression})
	}
	zoom := op("zoom", {}, allocator)
	if interpolated {
		return curve_interpolate({operator = curve.operator, base = 1.0}, zoom, zoom_stops, allocator), true
	}
	return step(zoom, zoom_stops, allocator), true
}

// The stops of a zoom-and-property function at one zoom.
@(private = "file")
Zoom_Stops :: struct {
	zoom:  f64, // The zoom.
	stops: [dynamic]Stop, // Owned.
}

// What the stops of a property function share. Borrowed: valid for
// `function_expression`'s call.
@(private = "file")
Property_Function :: struct {
	kind:     Kind,
	property: string,
	curve:    Curve,
	default:  ^Feature_Value, // Nil for none.
}

// The expression of a property function, over `stops`. Takes ownership of
// `stops`, which came from `allocator`. `ok` is false once `error` says why.
// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private = "file")
property_function_expression :: proc(
	self: ^Property_Function,
	stops: [dynamic]Stop,
	error: ^Convertible_Error,
	allocator: runtime.Allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	if self.kind == .Categorical {
		return categorical(self.property, stops, self.default, error, allocator)
	}
	numeric_stops := numeric(stops, error, allocator) or_return
	input := op("number", {function_get(self.property, allocator)}, allocator)
	expression: Feature_Value
	if self.kind == .Interval {
		expression = step(input, numeric_stops, allocator)
	} else {
		expression = curve_interpolate(self.curve, input, numeric_stops, allocator)
	}
	return number_or(self.property, expression, self.default, allocator), true
}
