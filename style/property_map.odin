package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// Keyed map property values (`{ "<key>": <value-or-expression>, ... }`)
// across the style property stages.

// Adds a copy, from `refs`'s allocator, of each of `names` that `refs` lacks. A
// zero set's allocator is `context.allocator`, as its items' array's is.
@(private = "file")
extend_cloned :: proc(refs: ^Sorted_Set(string), names: []string) {
	allocator := refs.allocator if refs.allocator.procedure != nil else context.allocator
	for name in names {
		if !sorted_set_contains(refs, name) {
			sorted_set_insert(refs, strings.clone(name, allocator))
		}
	}
}

// No entries yet. Returns memory from `allocator`.
@(private)
@(require_results)
property_entries_make :: proc($T: typeid, allocator := context.allocator) -> Sorted_Map(string, Property_Value(T)) {
	entries := sorted_map_make(string, Property_Value(T), nil, nil, allocator = allocator)
	property_entries_own(&entries)
	return entries
}

// Makes `entries` drop its keys and values, which a map read from the wire
// doesn't.
@(private = "file")
property_entries_own :: proc(entries: ^Sorted_Map(string, Property_Value($T))) {
	entries.destroy_k = value_object_destroy_key
	entries.destroy_v = proc(value: ^Property_Value(T)) {
		property_value_destroy(value)
	}
}

// A keyed map property's style value: undefined (empty), or an explicit
// object mapping string keys to per-key `Property_Value`s.
//
// The zero value is undefined. Free it with `property_map_value_destroy`.
// derive(Wire)
Property_Map_Value :: union($T: typeid) #no_nil {
	Property_Map_Value_Undefined,
	// Owned.
	Sorted_Map(string, Property_Value(T)),
}

Property_Map_Value_Undefined :: struct {}

@(require_results)
property_map_value_is_undefined :: proc(self: ^Property_Map_Value($T)) -> bool {
	_, ok := self.(Property_Map_Value_Undefined)
	return ok
}

// The entries, borrowed from `self`; nil when undefined.
@(require_results)
property_map_value_entries :: proc(self: ^Property_Map_Value($T)) -> ^Sorted_Map(string, Property_Value(T)) {
	entries, _ := &self.(Sorted_Map(string, Property_Value(T)))
	return entries
}

// The value of `key`, borrowed from `self`; nil when there is none.
@(require_results)
property_map_value_get :: proc(self: ^Property_Map_Value($T), key: string) -> ^Property_Value(T) {
	entries := property_map_value_entries(self)
	if entries == nil {
		return nil
	}
	value, _ := sorted_map_get(entries, key)
	return value
}

// Converts a style JSON object mapping string keys to values of `T` (or
// expressions evaluating to `T`). `null`/undefined resets the map to
// `Property_Map_Value_Undefined`; `null` entries inside the object are
// omitted.
//
// Returns memory from `allocator`; free it with
// `property_map_value_destroy`. The error's message lives in temp memory.
@(require_results)
property_map_value_convert :: proc(
	$T: typeid,
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	result: Property_Map_Value(T),
	err: Maybe(Convertible_Error),
) {
	if convertible_is_undefined(value) {
		return Property_Map_Value_Undefined{}, nil
	}
	if !convertible_is_object(value) {
		return {}, convertible_error_make("value must be an object", context.temp_allocator)
	}
	entries := property_entries_make(T, allocator)
	members := convertible_members(value)
	for key, member in convertible_members_next(&members) {
		converted, convert_err := property_value_convert(Property_Value(T), member, info, functions, allocator)
		if error, failed := &convert_err.?; failed {
			defer convertible_error_destroy(error)
			sorted_map_destroy(&entries)
			return {}, convertible_error_makef("%s: %s", key, error.message)
		}
		if property_value_is_undefined(&converted) {
			continue
		}
		if old, replaced := sorted_map_insert(&entries, strings.clone(key, allocator), converted); replaced {
			property_value_destroy(&old, allocator)
		}
	}
	return entries, nil
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
property_map_value_style_property :: proc(
	self: ^Property_Map_Value($T),
	allocator := context.allocator,
) -> Style_Property {
	entries := property_map_value_entries(self)
	if entries == nil {
		return {}
	}
	obj := value_object_make(allocator)
	has_expression := false
	it := sorted_map_iter(entries)
	for key, value in sorted_map_iter_next(&it) {
		prop := property_value_style_property(value, allocator)
		defer style_property_destroy(&prop)
		if prop.kind == .Undefined {
			continue
		}
		if prop.kind == .Expression {
			has_expression = true
		}
		sorted_map_insert(&obj, strings.clone(key, allocator), feature_value_clone(&prop.value, allocator))
	}
	return Style_Property {
		value = feature_value_from_object(obj, allocator),
		kind = .Expression if has_expression else .Constant,
		allocator = allocator,
	}
}

@(require_results)
property_map_value_is_data_driven :: proc(self: ^Property_Map_Value($T)) -> bool {
	entries := property_map_value_entries(self)
	if entries == nil {
		return false
	}
	for &value in sorted_map_values(entries) {
		if property_value_is_data_driven(&value) {
			return true
		}
	}
	return false
}

// Whether the set of data-driven `(key, expression)` entries differs
// between `self` and `other`. Edits to constant entries return `false` so
// they don't trigger tile relayout.
@(require_results)
property_map_value_has_data_driven_property_difference :: proc(self, other: ^Property_Map_Value($T)) -> bool {
	// The next data-driven entry of `it`.
	next_data_driven :: proc(
		it: ^Sorted_Map_Iter(string, Property_Value(T)),
	) -> (
		key: string,
		value: ^Property_Value(T),
		ok: bool,
	) {
		for {
			key, value = sorted_map_iter_next(it) or_return
			if property_value_is_data_driven(value) {
				return key, value, true
			}
		}
	}
	undefined: Sorted_Map(string, Property_Value(T))
	self_entries := property_map_value_entries(self)
	other_entries := property_map_value_entries(other)
	a := sorted_map_iter(self_entries if self_entries != nil else &undefined)
	b := sorted_map_iter(other_entries if other_entries != nil else &undefined)
	for {
		a_key, a_value, a_ok := next_data_driven(&a)
		b_key, b_value, b_ok := next_data_driven(&b)
		if !a_ok || !b_ok {
			return a_ok != b_ok
		}
		if a_key != b_key || !property_value_equal(a_value, b_value) {
			return true
		}
	}
}

@(require_results)
property_map_value_dependencies :: proc(self: ^Property_Map_Value($T)) -> Dependencies {
	entries := property_map_value_entries(self)
	if entries == nil {
		return {}
	}
	deps: Dependencies
	for &value in sorted_map_values(entries) {
		deps |= property_value_dependencies(&value)
	}
	return deps
}

// Adds the global-state keys the entries read to `refs`.
property_map_value_collect_global_state_refs :: proc(self: ^Property_Map_Value($T), refs: ^Sorted_Set(string)) {
	entries := property_map_value_entries(self)
	if entries == nil {
		return
	}
	for &value in sorted_map_values(entries) {
		if prop_refs := property_value_global_state_refs(&value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
}

// Adds the host functions the entries call to `refs`.
property_map_value_collect_host_function_refs :: proc(self: ^Property_Map_Value($T), refs: ^Sorted_Set(string)) {
	entries := property_map_value_entries(self)
	if entries == nil {
		return
	}
	for &value in sorted_map_values(entries) {
		if prop_refs := property_value_host_function_refs(&value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
}

// Returns memory from `allocator`; free it with `property_map_value_destroy`.
@(require_results)
property_map_value_clone :: proc(
	self: ^Property_Map_Value($T),
	allocator := context.allocator,
) -> Property_Map_Value(T) {
	entries := property_map_value_entries(self)
	if entries == nil {
		return Property_Map_Value_Undefined{}
	}
	clone := sorted_map_clone(
		entries,
		value_object_clone_key,
		proc(value: ^Property_Value(T), allocator: runtime.Allocator) -> Property_Value(T) {
			return property_value_clone(value, allocator)
		},
		allocator,
	)
	property_entries_own(&clone)
	return clone
}

// Frees the entries, with each key and value: those of a map read from the wire
// too, which has no `destroy_k` and `destroy_v`.
property_map_value_destroy :: proc(self: ^Property_Map_Value($T), allocator := context.allocator) {
	if entries := property_map_value_entries(self); entries != nil {
		property_entries_own(entries)
		sorted_map_destroy(entries, allocator)
	}
	self^ = Property_Map_Value_Undefined{}
}

// Whether both are undefined, or have the same keys with equal values.
@(require_results)
property_map_value_equal :: proc(a, b: ^Property_Map_Value($T)) -> bool {
	a_entries := property_map_value_entries(a)
	b_entries := property_map_value_entries(b)
	if a_entries == nil || b_entries == nil {
		return a_entries == nil && b_entries == nil
	}
	return sorted_map_equal(a_entries, b_entries, proc(a, b: ^Property_Value(T)) -> bool {
		return property_value_equal(a, b)
	})
}

// The field `value`, for `transitionable_map_as_property_field`. Borrows
// `value`.
@(private = "file", require_results)
property_map_value_as_style_value_field :: proc(value: ^Property_Map_Value($T)) -> Style_Value_Field {
	@(static, rodata)
	vtable := Style_Value_Field_VTable {
		style_property = proc(self: Style_Value_Field, allocator: runtime.Allocator) -> Style_Property {
			return property_map_value_style_property((^Property_Map_Value(T))(self.value), allocator)
		},
		differs = proc(self: Style_Value_Field, other: Style_Value_Field, checks: Value_Checks) -> bool {
			if other.vtable != self.vtable {
				return false
			}
			value, other_value := (^Property_Map_Value(T))(self.value), (^Property_Map_Value(T))(other.value)
			if (checks.any || (checks.data_driven && checks.constant)) &&
			   !property_map_value_equal(value, other_value) {
				return true
			}
			return checks.data_driven && property_map_value_has_data_driven_property_difference(value, other_value)
		},
		parse_if_changed = proc(
			self: Style_Value_Field,
			value: ^Convertible,
			info: ^Property_Info,
			functions: ^Functions,
			error: ^Maybe(Convertible_Error),
			allocator: runtime.Allocator,
		) -> support.Erased {
			parsed, err := property_map_value_convert(T, value, info, functions, allocator)
			if e, failed := err.?; failed {
				if old, replaced := &error^.?; replaced {
					convertible_error_destroy(old)
				}
				error^ = e
				return {}
			}
			if property_map_value_equal((^Property_Map_Value(T))(self.value), &parsed) {
				property_map_value_destroy(&parsed, allocator)
				return {}
			}
			return support.erased_make(
				parsed,
				proc(parsed: ^Property_Map_Value(T)) {property_map_value_destroy(parsed)},
				allocator,
			)
		},
		apply = proc(self: Style_Value_Field, value: support.Erased) {
			value := value
			if change, ok := support.erased_get(value, Property_Map_Value(T)); ok {
				field := (^Property_Map_Value(T))(self.value)
				property_map_value_destroy(field)
				field^ = change^
				change^ = {}
			}
			support.erased_destroy(&value)
		},
	}
	return Style_Value_Field{value = value, vtable = &vtable}
}

// Writes `Undefined` or `Defined({"<key>": .., ..})`.
@(private)
property_map_value_debug_format :: proc(b: ^strings.Builder, self: ^Property_Map_Value($T)) {
	entries := property_map_value_entries(self)
	if entries == nil {
		strings.write_string(b, "Undefined")
		return
	}
	strings.write_string(b, "Defined(")
	write_entries_debug(b, entries, proc(b: ^strings.Builder, value: ^Property_Value(T)) {
		property_value_debug_format(b, value)
	})
	strings.write_byte(b, ')')
}

// Writes `{"<key>": .., ..}`: the entries in key order, each value through
// `write`.
@(private = "file")
write_entries_debug :: proc(
	b: ^strings.Builder,
	entries: ^Sorted_Map(string, $V),
	write: proc(b: ^strings.Builder, value: ^V),
) {
	strings.write_byte(b, '{')
	it := sorted_map_iter(entries)
	for key, value in sorted_map_iter_next(&it) {
		if it.index > 1 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, key)
		strings.write_string(b, ": ")
		write(b, value)
	}
	strings.write_byte(b, '}')
}

// A keyed map paint property's value and transition options.
//
// Free it with `transitionable_map_destroy`.
// derive(Wire)
Transitionable_Map :: struct($T: typeid) {
	value:   Property_Map_Value(T), // Owned.
	options: Property_Transition,
}

// Each entry, with nothing to transition from. Returns memory from
// `allocator`; free it with `transitioning_map_destroy`.
@(require_results)
transitionable_map_untransitioned :: proc(
	self: ^Transitionable_Map($T),
	allocator := context.allocator,
) -> Transitioning_Map(T) {
	untransitioned := transitioning_map_default(T, allocator)
	if entries := property_map_value_entries(&self.value); entries != nil {
		it := sorted_map_iter(entries)
		for key, value in sorted_map_iter_next(&it) {
			sorted_map_insert(
				&untransitioned.entries,
				strings.clone(key, allocator),
				Transitioning_Value(Property_Value(T)){value = property_value_clone(value, allocator)},
			)
		}
	}
	return untransitioned
}

// Type-erased access to the value and its transition options, for the code that
// `derive(PropertySet)` generates. Both borrow `self`.
@(require_results)
transitionable_map_as_property_field :: proc(
	self: ^Transitionable_Map($T),
) -> (
	Style_Value_Field,
	^Property_Transition,
) {
	return property_map_value_as_style_value_field(&self.value), &self.options
}

// How the entries of a keyed map transition.
@(private = "file")
Map_Kind :: enum u8 {
	// Each entry has paint rows and keeps both ends of a transition between
	// values per feature, but a missing one has no default.
	Paint_Rows,
	// A plugin's entries can fade to the default. Values per feature settle at
	// once.
	Plugin,
}

// Whether a layer leaves `value` to the sections of its text: an entry that
// they reserve while the layer inherits the color baked into the font.
@(private = "file")
section_only :: proc(value: ^Property_Value($T)) -> bool {
	expression := property_value_as_expression(value)
	if expression == nil {
		return false
	}
	override := expr_as_format_section_override(&expression.base.expression.expr)
	if override == nil {
		return false
	}
	_, undefined := override.default_value.(Override_Default_Undefined)
	return undefined
}

// Each entry of `self`, in transition from `prior`'s as `parameters` and the
// map's options say. An entry that only one of them has has no value to
// interpolate from or to, so it changes at once.
//
// Takes ownership of `prior`, which came from `allocator`. Returns memory from
// `allocator`; free it with `transitioning_map_destroy`.
@(require_results)
transitionable_map_transition_rows :: proc(
	self: ^Transitionable_Map($T),
	parameters: ^Transition_Parameters,
	prior: Transitioning_Map(T),
	allocator := context.allocator,
) -> Transitioning_Map(T) {
	return transition_entries(self, parameters, prior, .Paint_Rows, allocator)
}

// Each key of `self` or `prior`, in transition from `prior`'s entry as
// `parameters` and the map's options say; keys left with neither a value nor
// a transition are dropped.
//
// Takes ownership of `prior`, which came from `allocator`. Returns memory
// from `allocator`; free it with `transitioning_map_destroy`.
@(require_results)
transitionable_map_transition :: proc(
	self: ^Transitionable_Map($T),
	parameters: ^Transition_Parameters,
	prior: Transitioning_Map(T),
	allocator := context.allocator,
) -> Transitioning_Map(T) {
	return transition_entries(self, parameters, prior, .Plugin, allocator)
}

// Takes ownership of `prior`, which came from `allocator`.
@(private = "file")
transition_entries :: proc(
	self: ^Transitionable_Map($T),
	parameters: ^Transition_Parameters,
	prior: Transitioning_Map(T),
	kind: Map_Kind,
	allocator: runtime.Allocator,
) -> Transitioning_Map(T) {
	prior := prior
	defer transitioning_map_destroy(&prior, allocator)
	transitioning := transitioning_map_default(T, allocator)
	if entries := property_map_value_entries(&self.value); entries != nil {
		it := sorted_map_iter(entries)
		for key, value in sorted_map_iter_next(&it) {
			// The zero value, which is undefined, where `prior` has no entry.
			from, found := sorted_map_remove(&prior.entries, key)
			next: Transitioning_Value(Property_Value(T))
			if kind == .Plugin || (found && !section_only(value) && !section_only(&from.value)) {
				transitionable := Transitionable_Value(Property_Value(T)) {
					value   = value^, // Borrowed from `self`.
					options = self.options,
				}
				next = transitionable_value_transition(&transitionable, parameters, from, allocator)
			} else {
				transitioning_value_destroy(&from, allocator)
				next = {
					value = property_value_clone(value, allocator),
				}
			}
			sorted_map_insert(&transitioning.entries, strings.clone(key, allocator), next)
		}
	}
	if kind == .Plugin {
		removed := Transitionable_Value(Property_Value(T)) {
			options = self.options,
		}
		for sorted_map_len(&prior.entries) > 0 {
			key := strings.clone(sorted_map_keys(&prior.entries)[0], allocator)
			from, _ := sorted_map_remove(&prior.entries, key)
			next := transitionable_value_transition(&removed, parameters, from, allocator)
			if transitioning_value_has_transition(&next) || !transitioning_value_is_undefined(&next) {
				sorted_map_insert(&transitioning.entries, key, next)
			} else {
				transitioning_value_destroy(&next, allocator)
				delete(key, allocator)
			}
		}
	}
	return transitioning
}

// Returns memory from `allocator`; free it with `transitionable_map_destroy`.
@(require_results)
transitionable_map_clone :: proc(
	self: ^Transitionable_Map($T),
	allocator := context.allocator,
) -> Transitionable_Map(T) {
	return Transitionable_Map(T){value = property_map_value_clone(&self.value, allocator), options = self.options}
}

transitionable_map_destroy :: proc(self: ^Transitionable_Map($T), allocator := context.allocator) {
	property_map_value_destroy(&self.value, allocator)
	self^ = {}
}

@(require_results)
transitionable_map_equal :: proc(a, b: ^Transitionable_Map($T)) -> bool {
	return property_map_value_equal(&a.value, &b.value) && a.options == b.options
}

// Writes `TransitionableMap { value: .., options: .. }`.
@(private)
transitionable_map_debug_format :: proc(b: ^strings.Builder, self: ^Transitionable_Map($T)) {
	strings.write_string(b, "TransitionableMap { value: ")
	property_map_value_debug_format(b, &self.value)
	strings.write_string(b, ", options: ")
	property_transition_debug_format(b, &self.options)
	strings.write_string(b, " }")
}

// A keyed map paint property in transition, tracking each key
// independently.
//
// Make one with `transitioning_map_default`, whose entries own their keys and
// values, and free it with `transitioning_map_destroy`.
Transitioning_Map :: struct($T: typeid) {
	entries: Sorted_Map(string, Transitioning_Value(Property_Value(T))), // Owned.
}

// A map without entries. Returns memory from `allocator`; free it with
// `transitioning_map_destroy`.
@(require_results)
transitioning_map_default :: proc($T: typeid, allocator := context.allocator) -> Transitioning_Map(T) {
	destroy :: proc(value: ^Transitioning_Value(Property_Value(T))) {
		transitioning_value_destroy(value)
	}
	return Transitioning_Map(T) {
		entries = sorted_map_make(
			string,
			Transitioning_Value(Property_Value(T)),
			value_object_destroy_key,
			destroy,
			allocator = allocator,
		),
	}
}

@(require_results)
transitioning_map_has_transition :: proc(self: ^Transitioning_Map($T)) -> bool {
	for &value in sorted_map_values(&self.entries) {
		if transitioning_value_has_transition(&value) {
			return true
		}
	}
	return false
}

@(require_results)
transitioning_map_dependencies :: proc(self: ^Transitioning_Map($T)) -> Dependencies {
	deps: Dependencies
	for &value in sorted_map_values(&self.entries) {
		deps |= property_value_dependencies(&value.value)
	}
	return deps
}

// Adds the global-state keys the entries read to `refs`.
transitioning_map_collect_global_state_refs :: proc(self: ^Transitioning_Map($T), refs: ^Sorted_Set(string)) {
	for &value in sorted_map_values(&self.entries) {
		if prop_refs := property_value_global_state_refs(&value.value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
}

// Adds the host functions the entries call to `refs`.
transitioning_map_collect_host_function_refs :: proc(self: ^Transitioning_Map($T), refs: ^Sorted_Set(string)) {
	for &value in sorted_map_values(&self.entries) {
		if prop_refs := property_value_host_function_refs(&value.value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
}

// Evaluates every entry, or copies its value from `previous` (nil: none) where
// it can't have changed. An entry with paint rows keeps both ends of a
// transition between values per feature.
//
// Takes ownership of `default`. Returns memory from `allocator`; free it with
// `evaluated_map_destroy`.
@(require_results)
transitioning_map_evaluate_rows :: proc(
	self: ^Transitioning_Map($T),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: T,
	previous: ^Evaluated_Map(T),
	allocator := context.allocator,
) -> Evaluated_Map(T) {
	default_eval := Evaluated(T)(default)
	defer evaluated_destroy(&default_eval, allocator)
	return evaluate_entries(self, evaluation, parameters, &default_eval, previous, .Paint_Rows, false, allocator)
}

// Evaluates every active key. When `omit_default` is true (used for absent
// sentinels such as `COLOR_NONE`), keys that evaluate to the constant
// `default` are omitted from the result.
//
// Returns memory from `allocator`; free it with `evaluated_map_destroy`.
@(require_results)
transitioning_map_evaluate_with_previous :: proc(
	self: ^Transitioning_Map($T),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: ^T,
	omit_default: bool,
	previous: ^Evaluated_Map(T),
	allocator := context.allocator,
) -> Evaluated_Map(T) {
	default_eval := Evaluated(T)(default^) // Borrows `default`: never destroyed.
	return evaluate_entries(self, evaluation, parameters, &default_eval, previous, .Plugin, omit_default, allocator)
}

// Returns memory from `allocator`; free it with `evaluated_map_destroy`.
@(private = "file")
evaluate_entries :: proc(
	self: ^Transitioning_Map($T),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: ^Evaluated(T),
	previous: ^Evaluated_Map(T),
	kind: Map_Kind,
	omit_default: bool,
	allocator: runtime.Allocator,
) -> Evaluated_Map(T) {
	evaluated := evaluated_map_default(T, allocator)
	it := sorted_map_iter(&self.entries)
	for key, entry in sorted_map_iter_next(&it) {
		prev := evaluated_map_get(previous, key) if previous != nil else nil
		if prev == nil && kind == .Plugin {
			prev = default
		}
		cloned_default, _ := evaluated_constant(default, allocator)
		value: Evaluated(T)
		if prev != nil {
			value = transitioning_value_evaluate_with_previous(
				entry,
				evaluation,
				parameters,
				cloned_default,
				prev,
				allocator,
			)
		} else {
			value = transitioning_value_evaluate(entry, evaluation, parameters, cloned_default, allocator)
		}
		if kind == .Plugin {
			// The keyed properties of plugins don't use indexed paint rows.
			value = evaluated_settled(value, allocator)
		}
		active := transitioning_value_has_transition(entry) || !transitioning_value_is_undefined(entry)
		if active && (!omit_default || !evaluated_equal(&value, default)) {
			sorted_map_insert(&evaluated.entries, strings.clone(key, allocator), value)
		} else {
			evaluated_destroy(&value, allocator)
		}
	}
	sorted_map_retain(&self.entries, proc(key: string, entry: ^Transitioning_Value(Property_Value(T))) -> bool {
		return transitioning_value_has_transition(entry) || !transitioning_value_is_undefined(entry)
	})
	return evaluated
}

// Returns memory from `allocator`; free it with `transitioning_map_destroy`.
@(require_results)
transitioning_map_clone :: proc(self: ^Transitioning_Map($T), allocator := context.allocator) -> Transitioning_Map(T) {
	clone := transitioning_map_default(T, allocator)
	it := sorted_map_iter(&self.entries)
	for key, value in sorted_map_iter_next(&it) {
		sorted_map_insert(&clone.entries, strings.clone(key, allocator), transitioning_value_clone(value, allocator))
	}
	return clone
}

transitioning_map_destroy :: proc(self: ^Transitioning_Map($T), allocator := context.allocator) {
	sorted_map_destroy(&self.entries, allocator)
}

// Writes `TransitioningMap { entries: {"<key>": .., ..} }`.
@(private)
transitioning_map_debug_format :: proc(b: ^strings.Builder, self: ^Transitioning_Map($T)) {
	strings.write_string(b, "TransitioningMap { entries: ")
	write_entries_debug(b, &self.entries, proc(b: ^strings.Builder, value: ^Transitioning_Value(Property_Value(T))) {
		transitioning_value_debug_format(b, value)
	})
	strings.write_string(b, " }")
}

// A keyed map property evaluated for a frame.
//
// Make one with `evaluated_map_default`, whose entries own their keys and
// values, as those of one read from the wire do, and free it with
// `evaluated_map_destroy`.
// derive(Wire)
Evaluated_Map :: struct($T: typeid) {
	entries: Sorted_Map(string, Evaluated(T)), // Owned.
}

// A map without entries. Returns memory from `allocator`; free it with
// `evaluated_map_destroy`.
@(require_results)
evaluated_map_default :: proc($T: typeid, allocator := context.allocator) -> Evaluated_Map(T) {
	return Evaluated_Map(T) {
		entries = sorted_map_make(string, Evaluated(T), value_object_destroy_key, proc(value: ^Evaluated(T)) {
				evaluated_destroy(value)
			}, allocator = allocator),
	}
}

// Whether a tile laid out with `self` matches `other`: the same keys, whose
// values are the same for layout.
@(require_results)
evaluated_map_same_for_layout :: proc(self, other: ^Evaluated_Map($T)) -> bool {
	return sorted_map_equal(&self.entries, &other.entries, proc(a, b: ^Evaluated(T)) -> bool {
		return evaluated_same_for_layout(a, b)
	})
}

// Whether any entry blends the features' values on its way to another.
@(require_results)
evaluated_map_has_feature_transition :: proc(self: ^Evaluated_Map($T)) -> bool {
	for &value in sorted_map_values(&self.entries) {
		if _, ok := evaluated_transition_progress(&value); ok {
			return true
		}
	}
	return false
}

// The keys in order, copied. Returns memory from `allocator`: the array and
// each string.
@(require_results)
evaluated_map_keys :: proc(self: ^Evaluated_Map($T), allocator := context.allocator) -> [dynamic]string {
	keys := make([dynamic]string, 0, sorted_map_len(&self.entries), allocator)
	for key in sorted_map_keys(&self.entries) {
		append(&keys, strings.clone(key, allocator))
	}
	return keys
}

@(require_results)
evaluated_map_is_constant :: proc(self: ^Evaluated_Map($T)) -> bool {
	for &value in sorted_map_values(&self.entries) {
		if !evaluated_is_constant(&value) {
			return false
		}
	}
	return true
}

@(require_results)
evaluated_map_is_key_constant :: proc(self: ^Evaluated_Map($T), key: string) -> bool {
	value, found := sorted_map_get(&self.entries, key)
	return !found || evaluated_is_constant(value)
}

// Whether `self` and `other` have the exact same set of non-constant
// (per-feature) keys.
@(require_results)
evaluated_map_non_constant_keys_eq :: proc(self, other: ^Evaluated_Map($T)) -> bool {
	// The next key of `it` whose value isn't constant.
	next_non_constant :: proc(it: ^Sorted_Map_Iter(string, Evaluated(T))) -> (key: string, ok: bool) {
		for {
			value: ^Evaluated(T)
			key, value = sorted_map_iter_next(it) or_return
			if !evaluated_is_constant(value) {
				return key, true
			}
		}
	}
	a := sorted_map_iter(&self.entries)
	b := sorted_map_iter(&other.entries)
	for {
		a_key, a_ok := next_non_constant(&a)
		b_key, b_ok := next_non_constant(&b)
		if !a_ok || !b_ok {
			return a_ok == b_ok
		}
		if a_key != b_key {
			return false
		}
	}
}

// The value of `key`, borrowed from `self`; nil when there is none.
@(require_results)
evaluated_map_get :: proc(self: ^Evaluated_Map($T), key: string) -> ^Evaluated(T) {
	value, _ := sorted_map_get(&self.entries, key)
	return value
}

// The constant value of `key`, cloned from `allocator`; false when there is
// none or it isn't constant.
@(require_results)
evaluated_map_constant :: proc(
	self: ^Evaluated_Map($T),
	key: string,
	allocator := context.allocator,
) -> (
	value: T,
	ok: bool,
) {
	evaluated := sorted_map_get(&self.entries, key) or_return
	return evaluated_constant(evaluated, allocator)
}

@(require_results)
evaluated_map_dependencies :: proc(self: ^Evaluated_Map($T)) -> Dependencies {
	deps: Dependencies
	for &value in sorted_map_values(&self.entries) {
		deps |= evaluated_dependencies(&value)
	}
	return deps
}

// Adds the global-state keys the entries read to `refs`: of a transition, both
// ends'.
evaluated_map_collect_global_state_refs :: proc(self: ^Evaluated_Map($T), refs: ^Sorted_Set(string)) {
	collect :: proc(value: ^Evaluated(T), refs: ^Sorted_Set(string)) {
		if transition, ok := value.(^Evaluated_Transition(T)); ok {
			collect(&transition.from, refs)
			collect(&transition.to, refs)
		} else if prop_refs := evaluated_global_state_refs(value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
	for &value in sorted_map_values(&self.entries) {
		collect(&value, refs)
	}
}

// Adds the host functions the entries call to `refs`: of a transition, both
// ends'.
evaluated_map_collect_host_function_refs :: proc(self: ^Evaluated_Map($T), refs: ^Sorted_Set(string)) {
	collect :: proc(value: ^Evaluated(T), refs: ^Sorted_Set(string)) {
		if transition, ok := value.(^Evaluated_Transition(T)); ok {
			collect(&transition.from, refs)
			collect(&transition.to, refs)
		} else if prop_refs := evaluated_host_function_refs(value); prop_refs != nil {
			extend_cloned(refs, sorted_set_iter(prop_refs))
		}
	}
	for &value in sorted_map_values(&self.entries) {
		collect(&value, refs)
	}
}

// Returns memory from `allocator`; free it with `evaluated_map_destroy`.
@(require_results)
evaluated_map_clone :: proc(self: ^Evaluated_Map($T), allocator := context.allocator) -> Evaluated_Map(T) {
	clone := evaluated_map_default(T, allocator)
	it := sorted_map_iter(&self.entries)
	for key, value in sorted_map_iter_next(&it) {
		sorted_map_insert(&clone.entries, strings.clone(key, allocator), evaluated_clone(value, allocator))
	}
	return clone
}

evaluated_map_destroy :: proc(self: ^Evaluated_Map($T), allocator := context.allocator) {
	sorted_map_destroy(&self.entries, allocator)
}

// Whether both have the same keys with equal values.
@(require_results)
evaluated_map_equal :: proc(a, b: ^Evaluated_Map($T)) -> bool {
	return sorted_map_equal(&a.entries, &b.entries, proc(a, b: ^Evaluated(T)) -> bool {
		return evaluated_equal(a, b)
	})
}

// Writes `EvaluatedMap { entries: {"<key>": .., ..} }`.
@(private)
evaluated_map_debug_format :: proc(b: ^strings.Builder, self: ^Evaluated_Map($T)) {
	strings.write_string(b, "EvaluatedMap { entries: ")
	write_entries_debug(b, &self.entries, proc(b: ^strings.Builder, value: ^Evaluated(T)) {
		evaluated_debug_format(b, value)
	})
	strings.write_string(b, " }")
}
