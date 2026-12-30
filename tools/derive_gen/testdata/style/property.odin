// A stand-in for mln_style's property model, derive_gen's fixture: the stages, values and
// table that `derive(PropertySet)` output names (derive_gen's API_NAMES), small but working.
package mln_style

import "base:intrinsics"
import "core:slice"
import "core:strings"
import mln_wire "../wire"

// Rust `property::stage::Stage`: a set is `Set :: struct($S: Stage = ..)`, and each field's
// type is `intrinsics.type_field_type(Of(T), STAGE[S])`, Rust's `S::Of<T>`.
Stage :: enum u8 {
	Transitionable,
	Transitioning,
	Possibly_Evaluated,
	Unevaluated,
}

// The field of each stage table that a stage picks.
STAGE :: [Stage]string {
	.Transitionable     = "transitionable",
	.Transitioning      = "transitioning",
	.Possibly_Evaluated = "possibly_evaluated",
	.Unevaluated        = "unevaluated",
}

Of :: struct($T: typeid) {
	transitionable:     Transitionable_Value(Property_Value(T)),
	transitioning:      Transitioning_Value(Property_Value(T)),
	possibly_evaluated: Evaluated(T),
	unevaluated:        Property_Value(T),
}

Unevaluated :: struct($T: typeid) {
	transitionable:     struct {},
	transitioning:      struct {},
	possibly_evaluated: struct {},
	unevaluated:        Property_Value(T),
}

Color_Ramp :: struct {
	transitionable:     Transitionable_Value(Color_Ramp_Property_Value),
	transitioning:      Transitioning_Value(Color_Ramp_Property_Value),
	possibly_evaluated: Evaluated(Color),
	unevaluated:        struct {},
}

Derived :: struct($T: typeid) {
	transitionable:     struct {},
	transitioning:      Transitioning_Value(Property_Value(T)),
	possibly_evaluated: Evaluated(T),
	unevaluated:        struct {},
}

#assert(size_of(intrinsics.type_field_type(Derived(f32), STAGE[.Transitionable])) == 0)
#assert(intrinsics.type_field_type(Of(f32), STAGE[.Possibly_Evaluated]) == Evaluated(f32))

Dependency :: enum {
	Zoom,
	Feature,
}

// The inputs an expression depends on.
Dependencies :: distinct bit_set[Dependency;u32]

// Rust `collections::VecSet`: distinct items in insertion order.
Sorted_Set :: struct($T: typeid) {
	items: [dynamic]T, // Owned.
}

sorted_set_extend :: proc(set: ^Sorted_Set($T), items: []T) {
	for item in items {
		if !slice.contains(set.items[:], item) {
			append(&set.items, item)
		}
	}
}

sorted_set_iter :: proc(set: ^Sorted_Set($T)) -> []T {
	return set.items[:]
}

// A stand-in for an expression: what a value depends on and reads.
Expression :: struct {
	dependencies: Dependencies,
	global_state: Sorted_Set(string), // Owned, with its strings.
}

expression_clone :: proc(e: ^Expression, allocator := context.allocator) -> ^Expression {
	out := new(Expression, allocator)
	out.dependencies = e.dependencies
	out.global_state.items.allocator = allocator
	for key in e.global_state.items {
		append(&out.global_state.items, strings.clone(key, allocator))
	}
	return out
}

// Whether two expressions (either may be nil) are the same.
expression_equal :: proc(a, b: ^Expression) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.dependencies == b.dependencies && slice.equal(a.global_state.items[:], b.global_state.items[:])
}

expression_destroy :: proc(e: ^Expression, allocator := context.allocator) {
	if e == nil {
		return
	}
	for key in e.global_state.items {
		delete(key, allocator)
	}
	delete(e.global_state.items)
	free(e, allocator)
}

expression_write :: proc(e: ^Expression, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(transmute(u32)e.dependencies))
	mln_wire.write_varint(w, u64(len(e.global_state.items)))
	for &key in e.global_state.items {
		mln_wire.string_write(&key, w)
	}
}

expression_read :: proc(r: ^mln_wire.Reader) -> (e: ^Expression, ok: bool) {
	e = new(Expression)
	defer if !ok {
		expression_destroy(e)
	}
	e.dependencies = transmute(Dependencies)u32(mln_wire.reader_varint(r) or_return)
	n := mln_wire.reader_length(r) or_return
	for _ in 0 ..< n {
		key := mln_wire.string_read(string, r) or_return
		append(&e.global_state.items, key)
	}
	return e, true
}

// Rust `PropertyValue<T>`: nil is undefined.
Property_Value :: union($T: typeid) {
	T,
	^Expression,
}

property_value_clone :: proc(v: ^Property_Value($T), allocator := context.allocator) -> Property_Value(T) {
	if e, is := v.(^Expression); is {
		return expression_clone(e, allocator)
	}
	return v^
}

property_value_equal :: proc(a, b: ^Property_Value($T)) -> bool {
	switch x in a {
	case T:
		y, is := b.(T)
		return is && x == y
	case ^Expression:
		y, is := b.(^Expression)
		return is && expression_equal(x, y)
	}
	return b^ == nil
}

property_value_destroy :: proc(v: ^Property_Value($T), allocator := context.allocator) {
	if e, is := v.(^Expression); is {
		expression_destroy(e, allocator)
	}
	v^ = nil
}

property_value_dependencies :: proc(v: ^Property_Value($T)) -> Dependencies {
	if e, is := v.(^Expression); is {
		return e.dependencies
	}
	return {}
}

property_value_global_state_refs :: proc(v: ^Property_Value($T)) -> ^Sorted_Set(string) {
	if e, is := v.(^Expression); is {
		return &e.global_state
	}
	return nil
}

property_value_host_function_refs :: proc(v: ^Property_Value($T)) -> ^Sorted_Set(string) {
	return nil
}

// Rust `StyleValue::evaluate`: a constant, the default, or the expression per feature.
property_value_evaluate :: proc(v: ^Property_Value($T), evaluation: Evaluation, parameters: ^Property_Evaluation_Parameters, default: T) -> Evaluated(T) {
	switch value in v {
	case T:
		return {constant = value}
	case ^Expression:
		return {constant = default, expression = expression_clone(value)}
	}
	return {constant = default}
}

property_value_write :: proc(v: ^Property_Value($T), w: ^mln_wire.Writer) {
	switch &value in v {
	case T:
		mln_wire.write_tag(w, 1)
		wire_write(&value, w)
	case ^Expression:
		mln_wire.write_tag(w, 2)
		expression_write(value, w)
	case:
		mln_wire.write_tag(w, 0)
	}
}

property_value_read :: proc($V: typeid/Property_Value($T), r: ^mln_wire.Reader) -> (value: V, ok: bool) {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return nil, true
	case 1:
		constant := wire_read(T, r) or_return
		return constant, true
	case 2:
		expression := expression_read(r) or_return
		return expression, true
	}
	mln_wire.reader_fail_tag(r)
	return
}

// Rust `ColorRampPropertyValue`: nil `expression` is undefined.
Color_Ramp_Property_Value :: struct {
	expression: ^Expression, // Owned.
}

color_ramp_property_value_clone :: proc(v: ^Color_Ramp_Property_Value, allocator := context.allocator) -> Color_Ramp_Property_Value {
	if v.expression == nil {
		return {}
	}
	return {expression_clone(v.expression, allocator)}
}

color_ramp_property_value_equal :: proc(a, b: ^Color_Ramp_Property_Value) -> bool {
	return expression_equal(a.expression, b.expression)
}

color_ramp_property_value_dependencies :: proc(v: ^Color_Ramp_Property_Value) -> Dependencies {
	return v.expression != nil ? v.expression.dependencies : {}
}

color_ramp_property_value_global_state_refs :: proc(v: ^Color_Ramp_Property_Value) -> ^Sorted_Set(string) {
	return v.expression != nil ? &v.expression.global_state : nil
}

color_ramp_property_value_host_function_refs :: proc(v: ^Color_Ramp_Property_Value) -> ^Sorted_Set(string) {
	return nil
}

@(private = "file")
value_clone :: proc {
	property_value_clone,
	color_ramp_property_value_clone,
}

@(private = "file")
value_equal :: proc {
	property_value_equal,
	color_ramp_property_value_equal,
}

@(private = "file")
value_destroy :: proc(v: ^$V, allocator := context.allocator) {
	when V == Color_Ramp_Property_Value {
		expression_destroy(v.expression, allocator)
		v^ = {}
	} else {
		property_value_destroy(v, allocator)
	}
}

Property_Transition :: struct {
	duration, delay: f64,
}

Transition_Parameters :: struct {
	now: f64,
}

Property_Evaluation_Parameters :: struct {
	z: f32,
}

// Rust `Evaluated::<constructor>`: how a property of a kind evaluates.
Evaluation :: enum u8 {
	Plain,
	Integer_Zoom,
	Cross_Faded,
	Cross_Faded_Per_Feature,
	Cross_Faded_Or_Per_Feature,
}

// Rust `TransitionableValue<V>`.
Transitionable_Value :: struct($V: typeid) {
	value:      V,
	transition: Property_Transition,
}

transitionable_value_transition :: proc(self: ^Transitionable_Value($V), parameters: ^Transition_Parameters, prior: Transitioning_Value(V)) -> Transitioning_Value(V) {
	prior := prior
	transitioning_value_destroy(&prior)
	return {value = value_clone(&self.value), in_transition = self.transition.duration > 0}
}

transitionable_value_as_property_field :: proc(self: ^Transitionable_Value($V)) -> (Style_Value_Field, ^Property_Transition) {
	return as_style_value_field(&self.value), &self.transition
}

transitionable_value_clone :: proc(self: ^Transitionable_Value($V), allocator := context.allocator) -> Transitionable_Value(V) {
	return {value = value_clone(&self.value, allocator), transition = self.transition}
}

transitionable_value_equal :: proc(a, b: ^Transitionable_Value($V)) -> bool {
	return value_equal(&a.value, &b.value) && a.transition == b.transition
}

transitionable_value_destroy :: proc(self: ^Transitionable_Value($V), allocator := context.allocator) {
	value_destroy(&self.value, allocator)
}

transitionable_value_write :: proc(self: ^Transitionable_Value($V), w: ^mln_wire.Writer) {
	when V == Color_Ramp_Property_Value {
		mln_wire.writer_push(w, u8(self.value.expression != nil))
		if self.value.expression != nil {
			expression_write(self.value.expression, w)
		}
	} else {
		property_value_write(&self.value, w)
	}
	f64_write(&self.transition.duration, w)
	f64_write(&self.transition.delay, w)
}

transitionable_value_read :: proc($T: typeid/Transitionable_Value($V), r: ^mln_wire.Reader) -> (value: T, ok: bool) {
	defer if !ok {
		transitionable_value_destroy(&value)
	}
	when V == Color_Ramp_Property_Value {
		if (mln_wire.reader_byte(r) or_return) == 1 {
			value.value.expression = expression_read(r) or_return
		}
	} else {
		value.value = property_value_read(V, r) or_return
	}
	value.transition.duration = f64_read(r) or_return
	value.transition.delay = f64_read(r) or_return
	return value, true
}

@(private = "file")
f64_write :: proc(v: ^f64, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, transmute(u64)v^)
}

@(private = "file")
f64_read :: proc(r: ^mln_wire.Reader) -> (f64, bool) {
	bits, ok := mln_wire.reader_varint(r)
	return transmute(f64)bits, ok
}

// Rust `TransitioningValue<V>`.
Transitioning_Value :: struct($V: typeid) {
	value:         V,
	in_transition: bool,
}

transitioning_value_make :: proc(value: $V) -> Transitioning_Value(V) {
	return {value = value}
}

transitioning_value_value :: proc(self: ^Transitioning_Value($V)) -> ^V {
	return &self.value
}

transitioning_value_has_transition :: proc(self: ^Transitioning_Value($V)) -> bool {
	return self.in_transition
}

transitioning_value_clone :: proc(self: ^Transitioning_Value($V), allocator := context.allocator) -> Transitioning_Value(V) {
	return {value = value_clone(&self.value, allocator), in_transition = self.in_transition}
}

transitioning_value_destroy :: proc(self: ^Transitioning_Value($V), allocator := context.allocator) {
	value_destroy(&self.value, allocator)
}

transitioning_value_evaluate :: proc {
	transitioning_value_evaluate_value,
	transitioning_value_evaluate_color_ramp,
}

transitioning_value_evaluate_value :: proc(self: ^Transitioning_Value(Property_Value($T)), evaluation: Evaluation, parameters: ^Property_Evaluation_Parameters, default: T) -> Evaluated(T) {
	return property_value_evaluate(&self.value, evaluation, parameters, default)
}

transitioning_value_evaluate_color_ramp :: proc(self: ^Transitioning_Value(Color_Ramp_Property_Value), evaluation: Evaluation, parameters: ^Property_Evaluation_Parameters, default: Color) -> Evaluated(Color) {
	if self.value.expression == nil {
		return {constant = default}
	}
	return {constant = default, expression = expression_clone(self.value.expression)}
}

// Rust `TransitioningValue::evaluate_with_previous`: `previous`'s value where it can't have
// changed (a constant), else a new evaluation.
transitioning_value_evaluate_with_previous :: proc(self: ^Transitioning_Value($V), evaluation: Evaluation, parameters: ^Property_Evaluation_Parameters, default: $T, previous: ^Evaluated(T)) -> Evaluated(T) {
	if previous.expression == nil && !self.in_transition {
		when V == Color_Ramp_Property_Value {
			if self.value.expression == nil {
				return previous^
			}
		} else {
			if _, is := self.value.(T); is {
				return previous^
			}
		}
	}
	return transitioning_value_evaluate(self, evaluation, parameters, default)
}

// Rust `Evaluated<T>`: a constant, or an expression per feature.
Evaluated :: struct($T: typeid) {
	constant:   T,
	expression: ^Expression, // Owned; nil when constant.
}

evaluated_is_constant :: proc(self: ^Evaluated($T)) -> bool {
	return self.expression == nil
}

evaluated_is_zoom_constant :: proc(self: ^Evaluated($T)) -> bool {
	return self.expression == nil
}

evaluated_dependencies :: proc(self: ^Evaluated($T)) -> Dependencies {
	return self.expression != nil ? self.expression.dependencies : {}
}

evaluated_collect_global_state_refs :: proc(self: ^Evaluated($T), refs: ^Sorted_Set(string)) {
	if self.expression != nil {
		sorted_set_extend(refs, sorted_set_iter(&self.expression.global_state))
	}
}

evaluated_collect_host_function_refs :: proc(self: ^Evaluated($T), refs: ^Sorted_Set(string)) {}

// No fixture's value is in transition.
evaluated_transition_progress :: proc(self: ^Evaluated($T)) -> (progress: f32, ok: bool) {
	return
}

evaluated_same_for_layout :: proc(a, b: ^Evaluated($T)) -> bool {
	return a.expression == b.expression
}

evaluated_same_for_pattern_layout :: proc(a, b: ^Evaluated($T)) -> bool {
	return a.constant == b.constant && a.expression == b.expression
}

evaluated_clone :: proc(self: ^Evaluated($T), allocator := context.allocator) -> Evaluated(T) {
	return {constant = self.constant, expression = self.expression != nil ? expression_clone(self.expression, allocator) : nil}
}

evaluated_equal :: proc(a, b: ^Evaluated($T)) -> bool {
	return a.constant == b.constant && expression_equal(a.expression, b.expression)
}

evaluated_destroy :: proc(self: ^Evaluated($T), allocator := context.allocator) {
	expression_destroy(self.expression, allocator)
	self.expression = nil
}

evaluated_write :: proc(self: ^Evaluated($T), w: ^mln_wire.Writer) {
	wire_write(&self.constant, w)
	mln_wire.writer_push(w, u8(self.expression != nil))
	if self.expression != nil {
		expression_write(self.expression, w)
	}
}

evaluated_read :: proc($E: typeid/Evaluated($T), r: ^mln_wire.Reader) -> (value: E, ok: bool) {
	value.constant = wire_read(T, r) or_return
	if (mln_wire.reader_byte(r) or_return) == 1 {
		value.expression = expression_read(r) or_return
	}
	return value, true
}

// Rust `&dyn table::StyleValueField`: a field reached through its slot.
Style_Value_Field :: struct {
	data: rawptr,
	type: typeid,
}

as_style_value_field :: proc(value: ^$V) -> Style_Value_Field {
	return {value, V}
}

Property_Scope :: enum u8 {
	Paint,
	Layout,
}

// Rust `table::PropertyInfo`.
Property_Info :: struct {
	name:         string,
	scope:        Property_Scope,
	data_driven:  bool,
	tokens:       bool,
	overridable:  bool,
	cross_faded:  bool,
	interpolated: bool,
	elevation:    bool,
}

// Rust `table::SetTable`: the properties of one set, and their slots in name order.
Set_Table :: struct {
	properties: []Property_Info,
	by_name:    []u8,
}

// The slot of the property `name`.
set_table_find :: proc(t: ^Set_Table, name: string) -> (slot: int, ok: bool) {
	lo, hi := 0, len(t.by_name)
	for lo < hi {
		mid := (lo + hi) / 2
		s := int(t.by_name[mid])
		switch strings.compare(t.properties[s].name, name) {
		case 0:
			return s, true
		case -1:
			lo = mid + 1
		case:
			hi = mid
		}
	}
	return
}
