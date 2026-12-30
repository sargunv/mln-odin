package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A property's value for a frame: what is left of it once the zoom, the
// global state and the time are known.

// A value that fades from one image or dash array to the next while the
// zoom crosses an integer.
//
// Free one with `faded_destroy`.
// derive(Wire)
Faded :: struct($T: typeid) {
	from: T,
	to:   T,
}

// Returns memory from `allocator`; free it with `faded_destroy`.
@(require_results)
faded_clone :: proc(self: ^Faded($T), allocator := context.allocator) -> Faded(T) {
	return {from = converted_value_clone(&self.from, allocator), to = converted_value_clone(&self.to, allocator)}
}

// What the values own came from `allocator`.
faded_destroy :: proc(self: ^Faded($T), allocator := context.allocator) {
	converted_value_destroy(&self.from, allocator)
	converted_value_destroy(&self.to, allocator)
	self^ = {}
}

@(require_results)
faded_equal :: proc(a, b: ^Faded($T)) -> bool {
	return converted_value_equal(&a.from, &b.from) && converted_value_equal(&a.to, &b.to)
}

// Writes `Faded { from: .., to: .. }`.
@(private = "file")
faded_debug_format :: proc(b: ^strings.Builder, self: ^Faded($T)) {
	strings.write_string(b, "Faded { from: ")
	converted_value_debug_format(b, &self.from)
	strings.write_string(b, ", to: ")
	converted_value_debug_format(b, &self.to)
	strings.write_string(b, " }")
}

// How a property's value evaluates for a frame, with a default for an
// undefined value or an expression that gives no value: one of
// `evaluated_plain`, `evaluated_integer_zoom`, `evaluated_cross_faded`,
// `evaluated_cross_faded_per_feature` and
// `evaluated_cross_faded_or_per_feature`.
Evaluation :: enum u8 {
	Plain,
	Integer_Zoom,
	Cross_Faded,
	Cross_Faded_Per_Feature,
	Cross_Faded_Or_Per_Feature,
}

// A property's value for a frame.
//
// Free one with `evaluated_destroy`, and with the allocator that what it holds
// came from.
Evaluated :: union($T: typeid) #no_nil {
	// The same for every feature.
	T,
	// The same for every feature, fading between two values.
	Faded(T),
	// Different for each feature: the expression evaluates for each, with
	// `default` where it gives no value.
	Evaluated_Per_Feature(T),
}

Evaluated_Per_Feature :: struct($T: typeid) {
	expression: Property_Expression(T),
	default:    T,
}

// Copies the values and shares the expression. Returns memory from `allocator`;
// free it with `evaluated_destroy`.
@(require_results)
evaluated_clone :: proc(self: ^Evaluated($T), allocator := context.allocator) -> Evaluated(T) {
	switch &v in self {
	case T:
		return converted_value_clone(&v, allocator)
	case Faded(T):
		return faded_clone(&v, allocator)
	case Evaluated_Per_Feature(T):
		return Evaluated_Per_Feature(T) {
			expression = property_expression_clone(&v.expression, allocator),
			default = converted_value_clone(&v.default, allocator),
		}
	}
	return {}
}

// The same variant with equal values.
@(require_results)
evaluated_equal :: proc(a, b: ^Evaluated($T)) -> bool {
	switch &x in a {
	case T:
		y, ok := &b.(T)
		return ok && converted_value_equal(&x, y)
	case Faded(T):
		y, ok := &b.(Faded(T))
		return ok && faded_equal(&x, y)
	case Evaluated_Per_Feature(T):
		y, ok := &b.(Evaluated_Per_Feature(T))
		return(
			ok &&
			property_expression_equal(&x.expression, &y.expression) &&
			converted_value_equal(&x.default, &y.default) \
		)
	}
	return false
}

// Writes `Constant(..)`, `CrossFaded(..)` or `PerFeature { expression: ..,
// default: .. }`.
@(private)
evaluated_debug_format :: proc(b: ^strings.Builder, self: ^Evaluated($T)) {
	switch &v in self {
	case T:
		strings.write_string(b, "Constant(")
		converted_value_debug_format(b, &v)
		strings.write_byte(b, ')')
	case Faded(T):
		strings.write_string(b, "CrossFaded(")
		faded_debug_format(b, &v)
		strings.write_byte(b, ')')
	case Evaluated_Per_Feature(T):
		strings.write_string(b, "PerFeature { expression: ")
		property_expression_debug_format(b, &v.expression)
		strings.write_string(b, ", default: ")
		converted_value_debug_format(b, &v.default)
		strings.write_string(b, " }")
	}
}

// What the values own came from `allocator`.
evaluated_destroy :: proc(self: ^Evaluated($T), allocator := context.allocator) {
	switch &v in self {
	case T:
		converted_value_destroy(&v, allocator)
	case Faded(T):
		faded_destroy(&v, allocator)
	case Evaluated_Per_Feature(T):
		property_expression_destroy(&v.expression, allocator)
		converted_value_destroy(&v.default, allocator)
	}
	self^ = {}
}

// Writes the variant's tag (0 constant, 1 cross-faded, 2 per
// feature), then its values.
// impl(Wire)
evaluated_write :: proc(self: ^Evaluated($T), w: ^mln_wire.Writer) {
	switch &v in self {
	case T:
		mln_wire.write_tag(w, 0)
		converted_value_write(&v, w)
	case Faded(T):
		mln_wire.write_tag(w, 1)
		converted_value_write(&v.from, w)
		converted_value_write(&v.to, w)
	case Evaluated_Per_Feature(T):
		mln_wire.write_tag(w, 2)
		property_expression_write(&v.expression, w)
		converted_value_write(&v.default, w)
	}
}

// Reads what `evaluated_write` wrote, into memory from `context.allocator`.
// impl(Wire)
evaluated_read :: proc($E: typeid/Evaluated($T), r: ^mln_wire.Reader) -> (value: E, ok: bool) {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return converted_value_read(T, r) or_return, true
	case 1:
		from := converted_value_read(T, r) or_return
		to, to_ok := converted_value_read(T, r)
		if !to_ok {
			converted_value_destroy(&from)
			return
		}
		return Faded(T){from = from, to = to}, true
	case 2:
		expression := property_expression_read(Property_Expression(T), r) or_return
		default, default_ok := converted_value_read(T, r)
		if !default_ok {
			property_expression_destroy(&expression)
			return
		}
		return Evaluated_Per_Feature(T){expression = expression, default = default}, true
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}

@(private = "file")
needs_per_feature :: proc(base: ^Property_Expression_Base, parameters: ^Property_Evaluation_Parameters) -> bool {
	deps := property_expression_base_dependencies(base)
	needs_tile := .Tile in deps && parameters.canonical == nil
	return deps & {.Feature, .Image, .Elevation} != {} || needs_tile
}

// The context borrows `parameters`.
@(private = "file")
uniform_context :: proc(parameters: ^Property_Evaluation_Parameters, integer_zoom: bool) -> Evaluation_Context {
	z := support.floor(parameters.z) if integer_zoom else parameters.z
	return context_at(parameters, z)
}

// The context of `parameters` at zoom `z`; it borrows `parameters`.
@(private = "file")
context_at :: proc(parameters: ^Property_Evaluation_Parameters, z: f64) -> Evaluation_Context {
	global_state: ^Global_State_Map
	if parameters.global_state != nil {
		global_state = &parameters.global_state.global_state_map
	}
	canonical, _ := &parameters.canonical.?
	return {zoom = z, global_state = global_state, camera = parameters.camera, canonical = canonical}
}

// The constant that is `T`'s default.
@(require_results)
evaluated_default :: proc($T: typeid) -> Evaluated(T) {
	return Evaluated(T)(converted_value_default(T))
}

// To one value for every feature, or for a data-driven property, to an
// expression for each feature when the value reads the feature or the
// elevation, which differs across each feature's extrusion.
//
// Takes ownership of `default`; `destroy_t` (nil when `T` owns nothing) drops
// it where it goes unused. Returns memory from `allocator`; free it with
// `evaluated_destroy`.
@(require_results)
evaluated_plain :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	return evaluated_uniform_or_per_feature(value, parameters, default, false, destroy_t, allocator)
}

// As `evaluated_plain`, at the integer zoom below.
@(require_results)
evaluated_integer_zoom :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	return evaluated_uniform_or_per_feature(value, parameters, default, true, destroy_t, allocator)
}

@(private = "file")
evaluated_uniform_or_per_feature :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	integer_zoom: bool,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	default := default
	switch &v in value {
	case Property_Value_Undefined:
		return default
	case T:
		if destroy_t != nil {
			destroy_t(&default, allocator)
		}
		return converted_value_clone(&v, allocator)
	case Property_Expression(T):
		if needs_per_feature(&v.base, parameters) {
			return evaluated_per_feature(&v, parameters, integer_zoom, default, destroy_t, allocator)
		}
		cx := uniform_context(parameters, integer_zoom)
		return property_expression_evaluate(&v, &cx, default, allocator)
	}
	return {}
}

// To the values at two zooms to fade between: `line-dasharray` and
// `background-pattern`. Takes ownership of `default` (`destroy_t` as in
// `evaluated_plain`).
@(require_results)
evaluated_cross_faded :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	default := default
	switch &v in value {
	case Property_Value_Undefined:
		return evaluated_cross_fade(
			parameters,
			converted_value_clone(&default, allocator),
			converted_value_clone(&default, allocator),
			default,
			destroy_t,
			allocator,
		)
	case T:
		if destroy_t != nil {
			destroy_t(&default, allocator)
		}
		return evaluated_cross_fade(
			parameters,
			converted_value_clone(&v, allocator),
			converted_value_clone(&v, allocator),
			converted_value_clone(&v, allocator),
			destroy_t,
			allocator,
		)
	case Property_Expression(T):
		if destroy_t != nil {
			destroy_t(&default, allocator)
		}
		at :: proc(
			expression: ^Property_Expression(T),
			parameters: ^Property_Evaluation_Parameters,
			z: f64,
			allocator: runtime.Allocator,
		) -> T {
			cx := context_at(parameters, z)
			return property_expression_evaluate(expression, &cx, converted_value_default(T), allocator)
		}
		z := parameters.z
		min_ := at(&v, parameters, z - 1.0, allocator)
		mid := at(&v, parameters, z, allocator)
		max_ := at(&v, parameters, z + 1.0, allocator)
		return evaluated_cross_fade(parameters, min_, mid, max_, destroy_t, allocator)
	}
	return {}
}

// As `evaluated_cross_faded`, or to an expression for each feature when the
// value reads the feature or the images: the patterns. Takes ownership of
// `default` (`destroy_t` as in `evaluated_plain`).
@(require_results)
evaluated_cross_faded_per_feature :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	default := default
	uniform: T
	switch &v in value {
	case Property_Value_Undefined:
		uniform = default
	case T:
		if destroy_t != nil {
			destroy_t(&default, allocator)
		}
		uniform = converted_value_clone(&v, allocator)
	case Property_Expression(T):
		if !v.base.is_feature_constant || !v.base.is_runtime_constant {
			return evaluated_per_feature(&v, parameters, false, default, destroy_t, allocator)
		}
		if destroy_t != nil {
			destroy_t(&default, allocator)
		}
		canonical, _ := &parameters.canonical.?
		cx := Evaluation_Context {
			zoom      = support.floor(parameters.z),
			camera    = parameters.camera,
			canonical = canonical,
		}
		uniform = property_expression_evaluate(&v, &cx, converted_value_default(T), allocator)
	}
	return evaluated_cross_fade(
		parameters,
		converted_value_clone(&uniform, allocator),
		converted_value_clone(&uniform, allocator),
		uniform,
		destroy_t,
		allocator,
	)
}

// As `evaluated_cross_faded`, or to an expression for each feature when the
// value reads the feature: `line-dasharray`. Takes ownership of `default`
// (`destroy_t` as in `evaluated_plain`).
@(require_results)
evaluated_cross_faded_or_per_feature :: proc(
	value: ^Property_Value($T),
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	if expression, ok := &value.(Property_Expression(T));
	   ok &&
	   (!expression.base.is_feature_constant ||
			   (.Tile in property_expression_base_dependencies(&expression.base) && parameters.canonical == nil)) {
		return evaluated_per_feature(expression, parameters, false, default, destroy_t, allocator)
	}
	return evaluated_cross_faded(value, parameters, default, destroy_t, allocator)
}

// Fades to `mid` from `min_` when zooming in, or from `max_` when zooming
// out. Takes ownership of `min_`, `mid` and `max_`; `destroy_t` drops the one
// it doesn't use.
@(private = "file")
evaluated_cross_fade :: proc(
	parameters: ^Property_Evaluation_Parameters,
	min_: $T,
	mid: T,
	max_: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
) -> Evaluated(T) {
	from, unused := min_, max_
	if !(parameters.z > parameters.zoom_history.last_integer_zoom) {
		from, unused = max_, min_
	}
	if destroy_t != nil {
		destroy_t(&unused, allocator)
	}
	return Faded(T){from = from, to = mid}
}

// Takes ownership of `default`.
@(private = "file")
evaluated_per_feature :: proc(
	expression: ^Property_Expression($T),
	parameters: ^Property_Evaluation_Parameters,
	integer_zoom: bool,
	default: T,
	destroy_t: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> Evaluated(T) {
	return Evaluated_Per_Feature(T) {
		expression = property_expression_prepare_per_feature(expression, parameters, integer_zoom, allocator),
		default = default,
	}
}

@(require_results)
evaluated_is_constant :: proc(self: ^Evaluated($T)) -> bool {
	_, per_feature := self.(Evaluated_Per_Feature(T))
	return !per_feature
}

// The value for every feature: the constant, the faded-to value, or for
// a value that differs by feature, the default. Borrowed: `self` owns what it
// holds.
@(require_results)
evaluated_uniform :: proc(self: ^Evaluated($T)) -> T {
	switch &v in self {
	case T:
		return v
	case Faded(T):
		return v.to
	case Evaluated_Per_Feature(T):
		return v.default
	}
	return {}
}

// The value, if it is the same for every feature and doesn't fade. Returns
// memory from `allocator`.
@(require_results)
evaluated_constant :: proc(self: ^Evaluated($T), allocator := context.allocator) -> (value: T, ok: bool) {
	if constant, is_constant := &self.(T); is_constant {
		return converted_value_clone(constant, allocator), true
	}
	return {}, false
}

// The value if it is the same for every feature and doesn't fade, or
// a copy of `default`, which it borrows. Returns memory from `allocator`.
@(require_results)
evaluated_constant_or :: proc(self: ^Evaluated($T), default: T, allocator := context.allocator) -> T {
	if value, ok := evaluated_constant(self, allocator); ok {
		return value
	}
	default := default
	return converted_value_clone(&default, allocator)
}

// The values to fade between for every feature: the same value twice
// for a constant, or for a value that differs by feature, the default
// twice. They borrow `self`.
@(require_results)
evaluated_faded :: proc(self: ^Evaluated($T)) -> Faded(^T) {
	switch &v in self {
	case T:
		return {&v, &v}
	case Evaluated_Per_Feature(T):
		return {&v.default, &v.default}
	case Faded(T):
		return {&v.from, &v.to}
	}
	return {}
}

// The expression of a value that differs by feature; nil for any other. It
// borrows `self`.
@(require_results)
evaluated_expression :: proc(self: ^Evaluated($T)) -> ^Property_Expression(T) {
	per_feature, ok := &self.(Evaluated_Per_Feature(T))
	return &per_feature.expression if ok else nil
}

// Whether the value doesn't change with the zoom: it is the same for every
// feature, or its expression doesn't read the zoom.
@(require_results)
evaluated_is_zoom_constant :: proc(self: ^Evaluated($T)) -> bool {
	expression := evaluated_expression(self)
	return expression == nil || expression.base.is_zoom_constant
}

@(require_results)
evaluated_dependencies :: proc(self: ^Evaluated($T)) -> Dependencies {
	expression := evaluated_expression(self)
	return property_expression_base_dependencies(&expression.base) if expression != nil else {}
}

// nil: none. The set borrows `self`.
@(require_results)
evaluated_global_state_refs :: proc(self: ^Evaluated($T)) -> ^Sorted_Set(string) {
	expression := evaluated_expression(self)
	return property_expression_base_global_state_refs(&expression.base) if expression != nil else nil
}

// nil: none. The set borrows `self`.
@(require_results)
evaluated_host_function_refs :: proc(self: ^Evaluated($T)) -> ^Sorted_Set(string) {
	expression := evaluated_expression(self)
	return property_expression_base_host_function_refs(&expression.base) if expression != nil else nil
}

// The value for the feature in `context_`. Returns memory from `allocator`.
@(require_results)
evaluated_evaluate :: proc(self: ^Evaluated($T), context_: ^Evaluation_Context, allocator := context.allocator) -> T {
	switch &v in self {
	case T:
		return converted_value_clone(&v, allocator)
	case Faded(T):
		return converted_value_clone(&v.to, allocator)
	case Evaluated_Per_Feature(T):
		return property_expression_evaluate(
			&v.expression,
			context_,
			converted_value_clone(&v.default, allocator),
			allocator,
		)
	}
	return {}
}

// The values to fade between for the feature in `context_`: for an
// expression that reads the zoom, its values at the integer zooms around
// the context's. Returns memory from `allocator`.
@(require_results)
evaluated_evaluate_faded :: proc(
	self: ^Evaluated($T),
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> Faded(T) {
	switch &v in self {
	case T:
		return {converted_value_clone(&v, allocator), converted_value_clone(&v, allocator)}
	case Faded(T):
		return faded_clone(&v, allocator)
	case Evaluated_Per_Feature(T):
		expression, default := &v.expression, &v.default
		if expression.base.is_zoom_constant {
			value := property_expression_evaluate(
				expression,
				context_,
				converted_value_clone(default, allocator),
				allocator,
			)
			return {converted_value_clone(&value, allocator), value}
		}
		zoom := support.floor(context_.zoom.? or_else 0)
		cx := context_^
		cx.zoom = zoom
		from := property_expression_evaluate(expression, &cx, converted_value_clone(default, allocator), allocator)
		cx.zoom = zoom + 1.0
		to := property_expression_evaluate(expression, &cx, converted_value_clone(default, allocator), allocator)
		return {from, to}
	}
	return {}
}

// Interpolates two constants. Anything else, including a cross-fade, keeps
// the value transitioned from until the transition ends. Returns memory from
// `allocator`; free it with `evaluated_destroy`.
// impl(Interpolate)
@(require_results)
evaluated_interpolate :: proc(self, to: Evaluated($T), t: f64, allocator := context.allocator) -> Evaluated(T) {
	context.allocator = allocator // `interpolate`'s
	self, to := self, to
	from_constant, from_ok := &self.(T)
	to_constant, to_ok := &to.(T)
	if from_ok && to_ok {
		return interpolate(from_constant^, to_constant^, t)
	}
	return evaluated_clone(&self, allocator)
}
