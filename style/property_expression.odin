package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// The global-state keys `expression` reads, shared; nil when it reads
// none. Returns a strong reference from `allocator`.
@(private)
collect_global_state_refs_shared :: proc(
	expression: ^Expr,
	allocator := context.allocator,
) -> ^Shared_Sorted_Set(string) {
	if !expr_has(expression, .Global_State) {
		return nil
	}
	refs := sorted_set_make(string, value_object_destroy_key, allocator = allocator)
	collect_global_state_refs(expression, &refs)
	return support.arc_create(Shared_Sorted_Set(string){sorted_set = refs}, shared_sorted_set_destroy, allocator)
}

// The host functions `expression` calls, shared; nil when it calls none.
// Returns a strong reference from `allocator`.
@(private)
collect_host_function_refs_shared :: proc(
	expression: ^Expr,
	allocator := context.allocator,
) -> ^Shared_Sorted_Set(string) {
	if !expr_has(expression, .Host) {
		return nil
	}
	refs := sorted_set_make(string, value_object_destroy_key, allocator = allocator)
	collect_host_function_refs(expression, &refs)
	return support.arc_create(Shared_Sorted_Set(string){sorted_set = refs}, shared_sorted_set_destroy, allocator)
}

// A shared expression plus its precomputed constness flags and zoom curve.
//
// Free one with `property_expression_base_destroy`.
Property_Expression_Base :: struct {
	expression:            ^Shared_Expr, // Strong.
	captured_global_state: ^Shared_Global_State_Map, // Strong. nil: none.
	global_state_refs:     ^Shared_Sorted_Set(string), // Strong. nil: none.
	host_function_refs:    ^Shared_Sorted_Set(string), // Strong. nil: none.
	// The expression's top-level zoom curve, kept so that an interpolation
	// between its stops doesn't walk the expression each frame. nil: none.
	zoom_curve:            Zoom_Curve, // Borrowed: valid while `expression` is held.
	// Whether the style accepts experimental values from this expression.
	experimental_style:    bool,
	use_integer_zoom:      bool,
	global_state_pinned:   bool,
	is_zoom_constant:      bool,
	is_feature_constant:   bool,
	is_runtime_constant:   bool,
}

// Shares the expression, the captured state and the reference sets.
@(require_results)
property_expression_base_clone :: proc(self: ^Property_Expression_Base) -> Property_Expression_Base {
	base := self^
	base.expression = support.arc_clone(self.expression)
	base.captured_global_state = support.arc_clone(self.captured_global_state)
	base.global_state_refs = support.arc_clone(self.global_state_refs)
	base.host_function_refs = support.arc_clone(self.host_function_refs)
	return base
}

property_expression_base_destroy :: proc(self: ^Property_Expression_Base) {
	support.arc_release(self.expression)
	support.arc_release(self.captured_global_state)
	support.arc_release(self.global_state_refs)
	support.arc_release(self.host_function_refs)
	self^ = {}
}

// Takes ownership of `expression` (a strong reference). The reference sets
// come from `allocator`.
@(private)
@(require_results)
property_expression_base_make :: proc(
	expression: ^Shared_Expr,
	allocator := context.allocator,
) -> Property_Expression_Base {
	expr := &expression.expr
	is_zoom_constant := !expr_has(expr, .Zoom)
	return {
		expression = expression,
		global_state_refs = collect_global_state_refs_shared(expr, allocator),
		host_function_refs = collect_host_function_refs_shared(expr, allocator),
		zoom_curve = nil if is_zoom_constant else find_zoom_curve_checked(expr),
		is_zoom_constant = is_zoom_constant,
		is_feature_constant = !expr_has(expr, .Feature),
		is_runtime_constant = expr.deps & {.Image, .Global_State, .Camera, .Host, .Tile} == {},
	}
}

@(require_results)
property_expression_base_interpolation_factor :: proc(
	self: ^Property_Expression_Base,
	input_levels: Range(f64),
	input_value: f64,
) -> f32 {
	switch curve in self.zoom_curve {
	case nil:
		assert(false, "an interpolation of an expression without a zoom curve")
		return 0.0
	case ^Interpolate:
		return f32(interpolate_interpolation_factor(curve, input_levels, input_value))
	case ^Step:
		return 0.0
	}
	return 0
}

@(require_results)
property_expression_base_covering_stops :: proc(self: ^Property_Expression_Base, lower, upper: f64) -> Range(f64) {
	switch curve in self.zoom_curve {
	case nil:
		assert(false, "the covering stops of an expression without a zoom curve")
	case ^Interpolate:
		return interpolate_covering_stops(curve, lower, upper)
	case ^Step:
		return step_covering_stops(curve, lower, upper)
	}
	return {}
}

// The zooms of the stops of the expression's zoom curve, in order:
// between them, it moves only one way from one stop's value to the
// next's. Empty if it has no zoom curve. Returns memory from `allocator`.
@(require_results)
property_expression_base_zoom_stops :: proc(self: ^Property_Expression_Base, allocator := context.allocator) -> []f64 {
	switch curve in self.zoom_curve {
	case nil:
	case ^Interpolate:
		return slice.clone(curve.stops.keys[:], allocator)
	case ^Step:
		return slice.clone(curve.stops.keys[:], allocator)
	}
	return nil
}

// Capture a snapshot of the style's global state so that later evaluations
// (e.g. per-feature evaluation during tile layout or in paint property binders)
// can resolve `global-state` expressions without explicit plumbing. Only
// retained if the expression actually depends on it. Takes ownership of
// `global_state` (a strong reference; nil: none).
property_expression_base_capture_global_state :: proc(
	self: ^Property_Expression_Base,
	global_state: ^Shared_Global_State_Map,
) {
	if !expr_has(&self.expression.expr, .Global_State) || self.global_state_pinned {
		support.arc_release(global_state)
		return
	}
	support.arc_release(self.captured_global_state)
	self.captured_global_state = global_state
}

// Evaluate `global-state` with this snapshot even when the evaluation
// context carries a state of its own, so a value shown before a global
// state change keeps its look while it transitions out. The first pin
// wins: a value already showing an older state keeps showing it. Takes
// ownership of `global_state` (a strong reference).
@(private)
property_expression_base_pin_global_state :: proc(
	self: ^Property_Expression_Base,
	global_state: ^Shared_Global_State_Map,
) {
	if self.global_state_pinned {
		support.arc_release(global_state)
		return
	}
	support.arc_release(self.captured_global_state)
	self.captured_global_state = global_state
	self.global_state_pinned = true
}

// nil if the expression does not reference the global state. The set
// borrows `self`.
@(private)
@(require_results)
property_expression_base_global_state_refs :: proc(self: ^Property_Expression_Base) -> ^Sorted_Set(string) {
	return &self.global_state_refs.sorted_set if self.global_state_refs != nil else nil
}

// nil if the expression does not call any host-dependent function. The set
// borrows `self`.
@(private)
@(require_results)
property_expression_base_host_function_refs :: proc(self: ^Property_Expression_Base) -> ^Sorted_Set(string) {
	return &self.host_function_refs.sorted_set if self.host_function_refs != nil else nil
}

@(require_results)
property_expression_base_dependencies :: proc(self: ^Property_Expression_Base) -> Dependencies {
	return self.expression.expr.deps
}

// `context_` with the captured global state where the expression pins it or
// `context_` carries none. The result borrows `self` and what `context_`
// borrows.
@(private)
@(require_results)
property_expression_base_effective_context :: proc(
	self: ^Property_Expression_Base,
	context_: ^Evaluation_Context,
) -> Evaluation_Context {
	cx := context_^
	if self.captured_global_state != nil && (self.global_state_pinned || cx.global_state == nil) {
		cx.global_state = &self.captured_global_state.global_state_map
	}
	return cx
}

// Writes the state in full, or for nil that there is none.
@(private = "file")
captured_global_state_write :: proc(state: ^Shared_Global_State_Map, w: ^mln_wire.Writer) {
	if state != nil {
		mln_wire.writer_push(w, 1)
		sorted_map_write(&state.global_state_map, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

// Reads what `captured_global_state_write` wrote: a new strong reference, or
// nil when there was no state, from `context.allocator`.
@(private = "file")
captured_global_state_read :: proc(r: ^mln_wire.Reader) -> (state: ^Shared_Global_State_Map, ok: bool) {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		global_state_map := sorted_map_read(Global_State_Map, r) or_return
		// A map that the wire reads frees no entries; one of
		// `value_object_make` does.
		global_state_map.destroy_k = value_object_destroy_key
		global_state_map.destroy_v = value_object_destroy_value
		state = support.arc_create(
			Shared_Global_State_Map{global_state_map = global_state_map},
			shared_global_state_map_destroy,
		)
		return state, true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return
}

// Crosses as the expression (shared, see wire.odin) and what was set on it;
// the flags and the zoom curve are derived from the expression again.
// impl(Wire)
property_expression_base_write :: proc(self: ^Property_Expression_Base, w: ^mln_wire.Writer) {
	mln_wire.write(&shared_expression_type, self.expression, w)
	captured_global_state_write(self.captured_global_state, w)
	mln_wire.writer_push(
		w,
		u8(self.use_integer_zoom) | u8(self.global_state_pinned) << 1 | u8(self.experimental_style) << 2,
	)
}

// Reads what `property_expression_base_write` wrote, into memory from
// `context.allocator`.
// impl(Wire)
property_expression_base_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Property_Expression_Base {
	expression := mln_wire.read(&shared_expression_type, r) or_return
	base := property_expression_base_make(expression)
	read: {
		base.captured_global_state = captured_global_state_read(r) or_break read
		flags := mln_wire.reader_byte(r) or_break read
		if flags > 0b111 {
			mln_wire.reader_fail(r, "invalid property expression flags")
			break read
		}
		base.use_integer_zoom = flags & 1 != 0
		base.global_state_pinned = flags & 2 != 0
		base.experimental_style = flags & 4 != 0
		return base, true
	}
	property_expression_base_destroy(&base)
	return {}, false
}

// The payload of `Property_Expression(T)`, not generic so that copying,
// comparing, printing and writing it and its setup per feature compile once
// rather than per value type `T`.
//
// Free one with `property_expression_inner_destroy`.
@(private)
Property_Expression_Inner :: struct {
	using base:    Property_Expression_Base,
	// A legacy function's `default`, for values its expression can't
	// convert to `T`, such as a string that names no enum value. In a block of
	// its own, as few expressions have one and every property of a style that
	// can be an expression has the size of one.
	default_value: ^Expression_Value, // Owned. nil: none.
}

// The default value came from `allocator`.
@(private)
property_expression_inner_destroy :: proc(self: ^Property_Expression_Inner, allocator := context.allocator) {
	property_expression_base_destroy(&self.base)
	if self.default_value != nil {
		expression_value_destroy(self.default_value, allocator)
		free(self.default_value, allocator)
	}
	self^ = {}
}

// Returns memory from `allocator`; free it with
// `property_expression_inner_destroy`.
@(private = "file")
property_expression_inner_clone :: proc(
	self: ^Property_Expression_Inner,
	allocator := context.allocator,
) -> Property_Expression_Inner {
	inner := Property_Expression_Inner {
		base = property_expression_base_clone(&self.base),
	}
	if self.default_value != nil {
		inner.default_value = new_clone(expression_value_clone(self.default_value, allocator), allocator)
	}
	return inner
}

// Returns memory from `allocator`; free it with
// `property_expression_inner_destroy`.
@(private = "file")
property_expression_inner_prepare_per_feature :: proc(
	self: ^Property_Expression_Inner,
	parameters: ^Property_Evaluation_Parameters,
	integer_zoom: bool,
	allocator := context.allocator,
) -> Property_Expression_Inner {
	cloned := property_expression_inner_clone(self, allocator)
	cloned.use_integer_zoom = integer_zoom
	property_expression_base_capture_global_state(&cloned.base, support.arc_clone(parameters.global_state))
	return cloned
}

// Writes `PropertyExpressionInner { base: PropertyExpressionBase { .. },
// default_value: .. }`.
@(private = "file")
property_expression_inner_debug_format :: proc(b: ^strings.Builder, self: ^Property_Expression_Inner) {
	write_flag :: proc(b: ^strings.Builder, name: string, flag: bool) {
		strings.write_string(b, name)
		strings.write_string(b, "true" if flag else "false")
	}
	strings.write_string(b, "PropertyExpressionInner { base: PropertyExpressionBase { expression: ")
	expr_debug_format(b, &self.expression.expr)
	strings.write_string(b, ", captured_global_state: ")
	if state := self.captured_global_state; state != nil {
		strings.write_string(b, "Some({")
		it := sorted_map_iter(&state.global_state_map)
		for key, value in sorted_map_iter_next(&it) {
			if it.index > 1 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, key)
			strings.write_string(b, ": ")
			feature_value_debug_format(b, value)
		}
		strings.write_string(b, "})")
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, ", global_state_refs: ")
	shared_refs_debug_format(b, self.global_state_refs)
	strings.write_string(b, ", host_function_refs: ")
	shared_refs_debug_format(b, self.host_function_refs)
	write_flag(b, ", experimental_style: ", self.experimental_style)
	write_flag(b, ", use_integer_zoom: ", self.use_integer_zoom)
	write_flag(b, ", global_state_pinned: ", self.global_state_pinned)
	write_flag(b, ", is_zoom_constant: ", self.is_zoom_constant)
	write_flag(b, ", is_feature_constant: ", self.is_feature_constant)
	write_flag(b, ", is_runtime_constant: ", self.is_runtime_constant)
	strings.write_string(b, " }, default_value: ")
	if self.default_value != nil {
		strings.write_string(b, "Some(")
		expression_value_debug_format(b, self.default_value)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, " }")
}

// impl(Wire)
@(private)
property_expression_inner_write :: proc(self: ^Property_Expression_Inner, w: ^mln_wire.Writer) {
	property_expression_base_write(&self.base, w)
	if self.default_value != nil {
		mln_wire.writer_push(w, 1)
		expression_value_write(self.default_value, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

// Reads what `property_expression_inner_write` wrote, into memory from
// `context.allocator`.
// impl(Wire)
@(private)
property_expression_inner_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Property_Expression_Inner {
	base := property_expression_base_read(Property_Expression_Base, r) or_return
	read: {
		default_value: ^Expression_Value
		switch mln_wire.reader_byte(r) or_break read {
		case 0:
		case 1:
			default_value = new_clone(expression_value_read(Expression_Value, r) or_break read)
		case:
			mln_wire.reader_fail(r, "invalid option")
			break read
		}
		return {base = base, default_value = default_value}, true
	}
	property_expression_base_destroy(&base)
	return {}, false
}

// An expression evaluated as a `T`.
//
// Free one with `property_expression_destroy`.
Property_Expression :: struct($T: typeid) {
	using inner: Property_Expression_Inner,
}

// The default value came from `allocator`.
property_expression_destroy :: proc(self: ^Property_Expression($T), allocator := context.allocator) {
	property_expression_inner_destroy(&self.inner, allocator)
}

// Shares the expression and what was set on it. Returns memory from
// `allocator`; free it with `property_expression_destroy`.
@(require_results)
property_expression_clone :: proc(
	self: ^Property_Expression($T),
	allocator := context.allocator,
) -> Property_Expression(T) {
	return {inner = property_expression_inner_clone(&self.inner, allocator)}
}

property_expression_debug_format :: proc(b: ^strings.Builder, self: ^Property_Expression($T)) {
	property_expression_inner_debug_format(b, &self.inner)
}

// impl(Wire)
property_expression_write :: proc(self: ^Property_Expression($T), w: ^mln_wire.Writer) {
	property_expression_inner_write(&self.inner, w)
}

// Reads what `property_expression_write` wrote, into memory from
// `context.allocator`.
// impl(Wire)
property_expression_read :: proc($E: typeid/Property_Expression($T), r: ^mln_wire.Reader) -> (value: E, ok: bool) {
	inner := property_expression_inner_read(Property_Expression_Inner, r) or_return
	return {inner = inner}, true
}

// Takes ownership of `expression` (a strong reference). Returns memory from
// `allocator`; free it with `property_expression_destroy`.
@(require_results)
property_expression_make :: proc(
	$T: typeid,
	expression: ^Shared_Expr,
	allocator := context.allocator,
) -> Property_Expression(T) {
	return property_expression_from_parts(T, property_expression_base_make(expression, allocator), nil)
}

// Keeps a copy of `expression`. Returns memory from `allocator`; free it with
// `property_expression_destroy`.
@(require_results)
property_expression_from_expr :: proc(
	$T: typeid,
	expression: Expr,
	allocator := context.allocator,
) -> Property_Expression(T) {
	return property_expression_make(T, shared_expr_create(expression, allocator), allocator)
}

// `base` evaluated as a `T`, with a `default_value` as in
// `property_expression_with_default`. Takes ownership of `base` and
// `default_value`, which came from `allocator`, as the block that holds it does.
@(private)
@(require_results)
property_expression_from_parts :: proc(
	$T: typeid,
	base: Property_Expression_Base,
	default_value: Maybe(Expression_Value),
	allocator := context.allocator,
) -> Property_Expression(T) {
	expression := Property_Expression(T) {
		inner = {base = base},
	}
	if value, ok := default_value.?; ok {
		expression.default_value = new_clone(value, allocator)
	}
	return expression
}

// Evaluates to `default_value` where the expression fails or its value
// doesn't convert to `T`, rather than to the property's default. Takes
// ownership of `self` and `default_value`; the new default comes from
// `allocator`.
@(require_results)
property_expression_with_default :: proc(
	self: Property_Expression($T),
	default_value: Maybe(T),
	allocator := context.allocator,
) -> Property_Expression(T) {
	expression := self
	if expression.default_value != nil {
		expression_value_destroy(expression.default_value, allocator)
		free(expression.default_value, allocator)
		expression.default_value = nil
	}
	if d, ok := default_value.?; ok {
		d := d
		expression.default_value = new_clone(value_converter_to_expression_value(&d, allocator), allocator)
		converted_value_destroy(&d, allocator)
	}
	return expression
}

// Returns memory from `allocator`; free it with
// `property_expression_destroy`.
@(private)
@(require_results)
property_expression_prepare_per_feature :: proc(
	self: ^Property_Expression($T),
	parameters: ^Property_Evaluation_Parameters,
	integer_zoom: bool,
	allocator := context.allocator,
) -> Property_Expression(T) {
	return {inner = property_expression_inner_prepare_per_feature(&self.inner, parameters, integer_zoom, allocator)}
}

// Evaluates the expression at `context_`, falling back to its legacy
// function default if it has one, or `ok = false` when evaluation fails or
// produces a value that cannot convert to `T`. Returns memory from
// `allocator`.
@(require_results)
property_expression_try_evaluate :: proc(
	self: ^Property_Expression($T),
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: T,
	ok: bool,
) {
	cx := property_expression_base_effective_context(&self.base, context_)
	// Drops a value that only experimental styles have.
	allowed :: proc(self: ^Property_Expression(T), value: ^T, allocator: runtime.Allocator) -> bool {
		if self.experimental_style || value_converter_experimental_fallback(value) == nil {
			return true
		}
		converted_value_destroy(value, allocator)
		return false
	}
	value, ok = value_converter_evaluate(T, &self.base.expression.expr, &cx, allocator)
	if ok && allowed(self, &value, allocator) {
		return value, true
	}
	if self.default_value != nil {
		value, ok = value_converter_from_expression_value(T, self.default_value, allocator)
		if ok && allowed(self, &value, allocator) {
			return value, true
		}
	}
	return {}, false
}

// The value at `context_`, or `final_default_value` where there is none.
// Takes ownership of `final_default_value`. Returns memory from `allocator`.
property_expression_evaluate :: proc(
	self: ^Property_Expression($T),
	context_: ^Evaluation_Context,
	final_default_value: T,
	allocator := context.allocator,
) -> T {
	final_default_value := final_default_value
	value, ok := property_expression_try_evaluate(self, context_, allocator)
	if !ok {
		return final_default_value
	}
	converted_value_destroy(&final_default_value, allocator)
	return value
}

// Each value the expression can give, as a `T`; nil where one doesn't
// convert. Returns memory from `allocator`.
@(private)
@(require_results)
property_expression_possible_outputs :: proc(
	self: ^Property_Expression($T),
	allocator := context.allocator,
) -> []Maybe(T) {
	outputs := expr_possible_outputs(&self.expression.expr, allocator)
	defer {
		for &output in outputs {
			if value, ok := &output.?; ok {
				expression_value_destroy(value, allocator)
			}
		}
		delete(outputs, allocator)
	}
	return from_expression_values(T, outputs, allocator)
}

// The same expression (by value), read with the same state and default.
@(require_results)
property_expression_equal :: proc(a, b: ^Property_Expression($T)) -> bool {
	return property_expression_inner_equal(&a.inner, &b.inner)
}

@(private = "file", require_results)
property_expression_inner_equal :: proc(a, b: ^Property_Expression_Inner) -> bool {
	if !property_expression_inner_read_equal(a, b) {
		return false
	}
	state_a, state_b := a.captured_global_state, b.captured_global_state
	if state_a != state_b {
		if state_a == nil || state_b == nil {
			return false
		}
		if !sorted_map_equal(&state_a.global_state_map, &state_b.global_state_map, feature_value_equal) {
			return false
		}
	}
	return a.expression == b.expression || expr_equal(&a.expression.expr, &b.expression.expr)
}

// Whether both read their expressions alike, but for the global state.
@(private = "file", require_results)
property_expression_inner_read_equal :: proc(a, b: ^Property_Expression_Inner) -> bool {
	if a.use_integer_zoom != b.use_integer_zoom ||
	   a.global_state_pinned != b.global_state_pinned ||
	   a.experimental_style != b.experimental_style {
		return false
	}
	if a.default_value == nil || b.default_value == nil {
		return a.default_value == b.default_value
	}
	return expression_value_equal(a.default_value, b.default_value)
}

// Whether both are of the same shared expression, read with the same state, so
// that a tile laid out with one matches the other.
@(require_results)
property_expression_same_for_layout :: proc(a, b: ^Property_Expression($T)) -> bool {
	return property_expression_inner_same_for_layout(&a.inner, &b.inner)
}

@(private = "file", require_results)
property_expression_inner_same_for_layout :: proc(a, b: ^Property_Expression_Inner) -> bool {
	return(
		a.expression == b.expression &&
		a.captured_global_state == b.captured_global_state &&
		property_expression_inner_read_equal(a, b) \
	)
}
