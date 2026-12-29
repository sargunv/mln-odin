package mln_style

import "base:runtime"
import "core:strings"
import "core:sync"

import "mln:support"

// A layer's filter: an expression, or a legacy filter kept as written beside
// the expression it stands for.
//
// The zero value has no expression and selects every feature. Holds a strong
// reference to its expression and owns its legacy filter and its caches; free
// it with `filter_destroy`. Crosses threads: tile workers read it, and each
// cache is filled once, by the first reader, under its `sync.Once`.
// derive(Wire)
Filter :: struct {
	expression:           ^Shared_Expr `wire:"with=optional_expression"`, // Strong. nil: no expression.
	legacy_filter:        Maybe(Feature_Value), // Owned.
	// `filter_property_keys`, found on first use.
	property_keys_once:   sync.Once `wire:"skip"`,
	// Owned: the slice and its strings. Set once, under `property_keys_once`;
	// nil for a filter that has no expression or reads anything else, and an
	// empty slice for one that reads only the geometry type.
	property_keys:        Maybe([]string) `wire:"skip"`,
	// `filter_expression_hash`, found on first use.
	expression_hash_once: sync.Once `wire:"skip"`,
	expression_hash:      u64 `wire:"skip"`, // Set once, under `expression_hash_once`.
	// The hash of `filter_equality`'s operand, found on first use.
	operand_hash_once:    sync.Once `wire:"skip"`,
	operand_hash:         Maybe(u64) `wire:"skip"`, // Set once, under `operand_hash_once`.
	// `filter_tile_filter` and `filter_camera_expression` of a filter that
	// reads the camera, found on first use.
	camera_split_once:    sync.Once `wire:"skip"`,
	camera_split:         ^Camera_Split `wire:"skip"`, // Owned. nil: it doesn't read the camera. Set once, under `camera_split_once`.
	// What the legacy filter and the caches are allocated from. A read from
	// the wire allocates from `context.allocator`, as every read does.
	allocator:            runtime.Allocator,
}

// A filter that several owners share. Make one with `shared_filter_create`; the
// last `support.arc_release` destroys the filter. Crosses threads.
Shared_Filter :: struct {
	using arc: support.Arc,
	filter:    Filter, // Owned.
}

// One strong reference to `filter`, which it takes ownership of. Returns memory
// from `allocator`; release it with `support.arc_release`.
@(require_results)
shared_filter_create :: proc(filter: Filter, allocator := context.allocator) -> ^Shared_Filter {
	return support.arc_create(
		Shared_Filter{filter = filter},
		proc(self: ^Shared_Filter) {filter_destroy(&self.filter)},
		allocator,
	)
}

// A filter that reads the camera, as tiles and placement evaluate it.
//
// Free it with `camera_split_destroy`.
@(private = "file")
Camera_Split :: struct {
	tile:   Filter, // Owned.
	camera: ^Shared_Expr, // Strong.
}

// A filter that holds where an operand equals a literal
// (`filter_equality`). Its pointers borrow from the filter it came from.
Equality :: struct {
	operand:      ^Expr, // Borrowed: valid while the filter lives.
	value:        ^Expression_Value, // Borrowed: valid while the filter lives.
	// A hash of the operand's structure, alike for equal operands.
	operand_hash: u64,
}

// What the filter's own memory comes from. A filter without an allocator (the
// zero value) owns none yet.
@(private = "file")
filter_allocator :: proc(f: ^Filter) -> runtime.Allocator {
	return f.allocator if f.allocator.procedure != nil else context.allocator
}

// Marks a clone's cache as filled, once its value is in place.
@(private = "file")
once_set :: proc(once: ^sync.Once) {
	sync.atomic_store_explicit(&once.done, true, .Release)
}

// A copy that shares the expression and has every cache that is filled. Returns
// memory from `allocator`; free it with `filter_destroy`.
filter_clone :: proc(f: ^Filter, allocator := context.allocator) -> Filter {
	copy_ := Filter {
		expression = support.arc_clone(f.expression),
		allocator  = allocator,
	}
	if legacy_filter, ok := &f.legacy_filter.?; ok {
		copy_.legacy_filter = feature_value_clone(legacy_filter, allocator)
	}
	if sync.atomic_load_explicit(&f.property_keys_once.done, .Acquire) {
		if keys, ok := f.property_keys.?; ok {
			copied := make([]string, len(keys), allocator)
			for key, i in keys {
				copied[i] = strings.clone(key, allocator)
			}
			copy_.property_keys = copied
		}
		once_set(&copy_.property_keys_once)
	}
	if sync.atomic_load_explicit(&f.expression_hash_once.done, .Acquire) {
		copy_.expression_hash = f.expression_hash
		once_set(&copy_.expression_hash_once)
	}
	if sync.atomic_load_explicit(&f.operand_hash_once.done, .Acquire) {
		copy_.operand_hash = f.operand_hash
		once_set(&copy_.operand_hash_once)
	}
	if sync.atomic_load_explicit(&f.camera_split_once.done, .Acquire) {
		if f.camera_split != nil {
			copy_.camera_split = new_clone(camera_split_clone(f.camera_split, allocator), allocator)
		}
		once_set(&copy_.camera_split_once)
	}
	return copy_
}

// Writes `Filter { expression: .., .., camera_split: OnceLock(<uninit>) }`. A
// cache that isn't filled yet prints `<uninit>`.
@(private)
filter_debug_format :: proc(b: ^strings.Builder, f: ^Filter) {
	// Whether the cache is filled, once its `OnceLock(` is written; `<uninit>`
	// is written for one that isn't.
	write_once :: proc(b: ^strings.Builder, name: string, once: ^sync.Once) -> (filled: bool) {
		strings.write_string(b, name)
		strings.write_string(b, "OnceLock(")
		filled = sync.atomic_load_explicit(&once.done, .Acquire)
		if !filled {
			strings.write_string(b, "<uninit>")
		}
		return filled
	}
	strings.write_string(b, "Filter { expression: ")
	if f.expression != nil {
		strings.write_string(b, "Some(")
		expr_debug_format(b, &f.expression.expr)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, ", legacy_filter: ")
	if legacy_filter, ok := &f.legacy_filter.?; ok {
		strings.write_string(b, "Some(")
		feature_value_debug_format(b, legacy_filter)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	if write_once(b, ", property_keys: ", &f.property_keys_once) {
		support.write_rust_debug_maybe(b, f.property_keys, proc(b: ^strings.Builder, keys: []string) {
			strings.write_byte(b, '[')
			for key, i in keys {
				if i > 0 {
					strings.write_string(b, ", ")
				}
				support.write_rust_debug_str(b, key)
			}
			strings.write_byte(b, ']')
		})
	}
	if write_once(b, "), expression_hash: ", &f.expression_hash_once) {
		strings.write_u64(b, f.expression_hash)
	}
	if write_once(b, "), operand_hash: ", &f.operand_hash_once) {
		support.write_rust_debug_maybe(b, f.operand_hash, proc(b: ^strings.Builder, hash_: u64) {
			strings.write_u64(b, hash_)
		})
	}
	if write_once(b, "), camera_split: ", &f.camera_split_once) {
		if f.camera_split != nil {
			strings.write_string(b, "Some(")
			camera_split_debug_format(b, f.camera_split)
			strings.write_byte(b, ')')
		} else {
			strings.write_string(b, "None")
		}
	}
	strings.write_string(b, ") }")
}

// Writes `CameraSplit { tile: .., camera: .. }`.
@(private = "file")
camera_split_debug_format :: proc(b: ^strings.Builder, s: ^Camera_Split) {
	strings.write_string(b, "CameraSplit { tile: ")
	filter_debug_format(b, &s.tile)
	strings.write_string(b, ", camera: ")
	expr_debug_format(b, &s.camera.expr)
	strings.write_string(b, " }")
}

// Releases the expression, and frees the legacy filter and the caches.
filter_destroy :: proc(f: ^Filter) {
	allocator := filter_allocator(f)
	support.arc_release(f.expression)
	if legacy_filter, ok := &f.legacy_filter.?; ok {
		feature_value_destroy(legacy_filter, allocator)
	}
	if keys, ok := f.property_keys.?; ok {
		for key in keys {
			delete(key, allocator)
		}
		delete(keys, allocator)
	}
	if f.camera_split != nil {
		camera_split_destroy(f.camera_split)
		free(f.camera_split, allocator)
	}
	f^ = {}
}

// A copy that shares the camera expression. Returns memory from `allocator`;
// free it with `camera_split_destroy`.
@(private = "file")
camera_split_clone :: proc(s: ^Camera_Split, allocator := context.allocator) -> Camera_Split {
	return Camera_Split{tile = filter_clone(&s.tile, allocator), camera = support.arc_clone(s.camera)}
}

@(private = "file")
camera_split_destroy :: proc(s: ^Camera_Split) {
	filter_destroy(&s.tile)
	support.arc_release(s.camera)
	s^ = {}
}

@(private)
filter_is_set :: proc(f: ^Filter) -> bool {
	return f.expression != nil || f.legacy_filter != nil
}

filter_evaluate :: proc(f: ^Filter, context_: ^Evaluation_Context) -> bool {
	if f.expression == nil {
		return true
	}

	value, err := expr_eval_bool(&f.expression.expr, context_)
	return err == nil && value
}

// Whether the filter reads the camera, as only a symbol layer's can:
// its tiles lay out with `filter_tile_filter`, and
// placement evaluates `filter_camera_expression`
// for each symbol.
@(require_results)
filter_reads_camera :: proc(f: ^Filter) -> bool {
	return f.expression != nil && expr_has(&f.expression.expr, .Camera)
}

// What a tile's layout evaluates of the filter: all of it, unless it
// reads the camera. Then it is the operands of a top-level `all` that
// don't, or nothing, which selects every feature. The result is `f` or
// borrows from it.
@(require_results)
filter_tile_filter :: proc(f: ^Filter) -> ^Filter {
	split := filter_camera_split(f)
	return f if split == nil else &split.tile
}

// What placement evaluates of a filter that reads the camera: the operands of a
// top-level `all` that do, or all of it. A feature passes the filter where it
// passes both this and `filter_tile_filter`. nil for a filter that doesn't read
// the camera. The result borrows from `f`.
@(require_results)
filter_camera_expression :: proc(f: ^Filter) -> ^Shared_Expr {
	split := filter_camera_split(f)
	return nil if split == nil else split.camera
}

// The camera split, filled on first use from `f.allocator`; nil for a filter
// that doesn't read the camera. The result borrows from `f`.
@(private = "file")
filter_camera_split :: proc(f: ^Filter) -> ^Camera_Split {
	// `operands` as the operands of an `all`, unless there is one.
	conjunction :: proc(operands: []Expr) -> Expr {
		return operands[0] if len(operands) == 1 else expr_all(operands)
	}
	split :: proc(expression: ^Shared_Expr, allocator: runtime.Allocator) -> ^Camera_Split {
		if expression == nil || !expr_has(&expression.expr, .Camera) {
			return nil
		}
		operands := expr_as_all(&expression.expr)
		if operands == nil {
			return new_clone(Camera_Split{camera = support.arc_clone(expression)}, allocator)
		}
		// `all` evaluates its operands in order, and fails, or is false,
		// where one is: in any order, as here, it is the same.
		camera := make([dynamic]Expr, 0, len(operands), context.temp_allocator)
		tile := make([dynamic]Expr, 0, len(operands), context.temp_allocator)
		for &operand_ in operands {
			append(&camera if expr_has(&operand_, .Camera) else &tile, operand_)
		}
		tile_expression: ^Shared_Expr
		if len(tile) != 0 {
			tile_expression = shared_expr_create(conjunction(tile[:]), allocator)
		}
		camera_expression := shared_expr_create(conjunction(camera[:]), allocator)
		return new_clone(
			Camera_Split{tile = {expression = tile_expression, allocator = allocator}, camera = camera_expression},
			allocator,
		)
	}
	sync.once_do(&f.camera_split_once, proc(data: rawptr) {
			f := (^Filter)(data)
			f.camera_split = split(f.expression, filter_allocator(f))
		}, f)
	return f.camera_split
}

// The property keys the filter reads, sorted, if they and the geometry type are
// all it reads of a feature (`feature_property_keys`). The filter then selects
// features with the same geometry type and the same values under those keys
// alike. `ok` is false without an expression too, and true with no keys for a
// filter that reads only the geometry type. The keys borrow from `f`, which
// fills them on first use from `f.allocator`.
filter_property_keys :: proc(f: ^Filter) -> (keys: []string, ok: bool) {
	sync.once_do(&f.property_keys_once, proc(data: rawptr) {
			f := (^Filter)(data)
			if f.expression == nil {
				return
			}
			if found, ok := feature_property_keys(&f.expression.expr, filter_allocator(f)); ok {
				f.property_keys = found
			}
		}, f)
	return f.property_keys.?
}

// A hash of the expression's structure
// (`expr_hash_structure`), so that filters whose expressions
// are equal hash alike, whether or not they share them.
filter_expression_hash :: proc(f: ^Filter) -> u64 {
	sync.once_do(&f.expression_hash_once, proc(data: rawptr) {
			f := (^Filter)(data)
			state := support.hasher_make()
			if f.expression != nil {
				expr_hash_structure(&f.expression.expr, &state)
			}
			f.expression_hash = support.hasher_finish(&state)
		}, f)
	return f.expression_hash
}

// The operand and literal of a filter `["==", operand,
// literal]`, which selects the features whose operand evaluates to a
// value equal to the literal. Filters over one source layer that
// compare the same operand can then share its value for each feature.
// The result borrows from `f`.
filter_equality :: proc(f: ^Filter) -> (equality: Equality, ok: bool) {
	if f.expression == nil {
		return {}, false
	}
	operand_, value := expr_as_equality(&f.expression.expr) or_return
	Capture :: struct {
		f:       ^Filter,
		operand: ^Expr,
	}
	capture := Capture{f, operand_}
	sync.once_do(&f.operand_hash_once, proc(data: rawptr) {
			c_ := (^Capture)(data)
			state := support.hasher_make()
			expr_hash_structure(c_.operand, &state)
			c_.f.operand_hash = support.hasher_finish(&state)
		}, &capture)
	operand_hash := f.operand_hash.? or_return
	return Equality{operand = operand_, value = value, operand_hash = operand_hash}, true
}

// The legacy filter as written, else the expression's serialization, else
// null. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private)
filter_serialize :: proc(f: ^Filter, allocator := context.allocator) -> Feature_Value {
	if legacy_filter, ok := &f.legacy_filter.?; ok {
		return feature_value_clone(legacy_filter, allocator)
	}
	if f.expression != nil {
		return expr_serialize(&f.expression.expr, allocator)
	}
	return Feature_Value_Null{}
}

// Two filters are equal when their expressions are, whether or not
// they share them.
filter_equal :: proc(a, b: ^Filter) -> bool {
	if a.expression != nil && b.expression != nil {
		return a.expression == b.expression || expr_equal(&a.expression.expr, &b.expression.expr)
	}
	return a.expression == nil && b.expression == nil
}

// Converts a filter: an expression, which parses against `functions`, or a
// legacy filter, which becomes the expression it stands for. It may not
// read the camera. On failure `ok` is false and `error` says why. Returns
// memory from `allocator`; free it with `filter_destroy`.
convert_filter :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	filter: Filter,
	ok: bool,
) {
	return convert_filter_reading_camera(value, functions, false, error, allocator)
}

// Converts a filter as `convert_filter` does, which may read the camera
// where `reads_camera`, as a symbol layer's may
// (`filter_reads_camera`). Returns memory from `allocator`; free it with
// `filter_destroy`.
convert_filter_reading_camera :: proc(
	value: ^Convertible,
	functions: ^Functions,
	reads_camera: bool,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	filter: Filter,
	ok: bool,
) {
	legacy: Maybe(Feature_Value)
	if !is_expression(value) {
		legacy = legacy_filter_expression(value, error, allocator) or_return
	}
	legacy_expression, is_legacy := &legacy.?
	defer if is_legacy {
		feature_value_destroy(legacy_expression, allocator)
	}
	parsing_context := parsing_context_with_expected(functions, Type_Boolean{}, allocator)
	defer parsing_context_destroy(&parsing_context)
	source := value
	converted: Convertible
	if is_legacy {
		converted = convertible_from_t(legacy_expression)
		source = &converted
	}
	parsed, parsed_ok := parsing_context_parse_expression(&parsing_context, source, nil)
	if !parsed_ok {
		if is_legacy {
			convertible_error_set(error, conversion_errors(&parsing_context, context.temp_allocator))
		} else {
			convertible_error_set(error, parsing_context_combined_errors(&parsing_context, context.temp_allocator))
		}
		return {}, false
	}
	if !reads_camera && expr_has(&parsed.expr, .Camera) {
		convertible_error_set(error, "camera expressions are only supported in symbol layer filters")
		support.arc_release(parsed)
		return {}, false
	}
	legacy_filter: Maybe(Feature_Value)
	if is_legacy && !convertible_is_undefined(value) {
		legacy_filter = convertible_clone_value(value, allocator)
	}
	return Filter{expression = parsed, legacy_filter = legacy_filter, allocator = allocator}, true
}

// Which of the two filter syntaxes a filter belongs to, as the style
// specification classifies them.
@(private = "file")
Syntax :: enum {
	// Valid only as an expression, such as `["==", ["get", "x"], 1]`.
	Expression,
	// Valid only as a legacy filter, such as `["!in", "x", 1]`.
	Legacy,
	// Valid as both with the same meaning, such as `true` or
	// `["has", "x"]`, so no evidence of either.
	Neutral,
}

@(private = "file")
is_expression :: proc(filter: ^Convertible) -> bool {
	return classify(filter) != .Legacy
}

@(private = "file")
classify :: proc(filter: ^Convertible) -> Syntax {
	if _, ok := convertible_to_bool(filter); ok {
		return .Neutral
	}
	if !convertible_is_array(filter) || convertible_array_length(filter) == 0 {
		return .Legacy
	}
	first := convertible_array_member(filter, 0)
	name, is_string := convertible_to_string(&first, context.temp_allocator)
	if !is_string {
		return .Expression
	}
	expression_if :: proc(is_expression: bool) -> Syntax {
		return .Expression if is_expression else .Legacy
	}
	switch name {
	case "has":
		member := convertible_array_member(filter, 1)
		key, _ := convertible_to_string(&member, context.temp_allocator)
		switch {
		case convertible_array_length(filter) < 2:
			return .Legacy
		case key == "$id" || key == "$type":
			return .Legacy
		case convertible_array_length(filter) == 2:
			return .Neutral
		case:
			return .Expression
		}
	// Legacy `in` tests a property against a set of values, the `in`
	// expression for a substring, so the scalar form stays legacy.
	case "in":
		if convertible_array_length(filter) < 3 {
			return .Legacy
		}
		needle := convertible_array_member(filter, 1)
		haystack := convertible_array_member(filter, 2)
		_, is_property := convertible_to_string(&needle, context.temp_allocator)
		return expression_if(!is_property || convertible_is_array(&haystack))
	case "!in", "!has", "none":
		return .Legacy
	case "==", "!=", ">", ">=", "<", "<=":
		left := convertible_array_member(filter, 1)
		right := convertible_array_member(filter, 2)
		return expression_if(
			convertible_array_length(filter) != 3 || convertible_is_array(&left) || convertible_is_array(&right),
		)
	// One expression child makes the whole tree an expression.
	case "any", "all":
		syntax := Syntax.Neutral
		for i in 1 ..< convertible_array_length(filter) {
			child := convertible_array_member(filter, i)
			switch classify(&child) {
			case .Expression:
				return .Expression
			case .Legacy:
				syntax = .Legacy
			case .Neutral:
			}
		}
		return syntax
	case:
		return .Expression
	}
}

// Sets `error`'s message to `message`, and returns not ok.
@(private = "file")
fail :: proc(error: ^Convertible_Error, message: string) -> (value: Feature_Value, ok: bool) {
	convertible_error_set(error, message)
	return Feature_Value_Null{}, false
}

// What a legacy filter compares: the feature's geometry type, its id or
// one of its properties. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private = "file")
operand :: proc(property: string, allocator := context.allocator) -> Feature_Value {
	switch property {
	case "$type":
		return op("geometry-type", nil, allocator)
	case "$id":
		return op("id", nil, allocator)
	case:
		return function_get(property, allocator)
	}
}

// Whether the feature's `property` equals `value`. A property equals null
// only where the feature has it. Takes ownership of `value`, which comes
// from `allocator`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(private = "file")
equals :: proc(property: string, value: Feature_Value, allocator := context.allocator) -> Feature_Value {
	if _, ok := value.(Feature_Value_Null); ok && property != "$id" && property != "$type" {
		return op(
			"all",
			{
				op("has", {feature_value_from_string(property, allocator)}, allocator),
				op("==", {function_get(property, allocator), Feature_Value_Null{}}, allocator),
			},
			allocator,
		)
	}
	return op("==", {operand(property, allocator), function_literal(value, allocator)}, allocator)
}

// `["==", key, value]` and the other comparisons. An ordering holds only
// between two numbers or two strings, where an expression would fail.
// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private = "file")
comparison :: proc(
	name: string,
	filter: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	first := convertible_array_member(filter, 1)
	property, is_string := convertible_to_string(&first, context.temp_allocator)
	if !is_string {
		return fail(error, "filter property must be a string")
	}
	if convertible_array_length(filter) != 3 {
		return fail(error, "filter must compare a property with one value")
	}
	second := convertible_array_member(filter, 2)
	compared := convertible_clone_value(&second, allocator)
	switch {
	case name == "==":
		return equals(property, compared, allocator), true
	case name == "!=":
		return op("!", {equals(property, compared, allocator)}, allocator), true
	case property == "$type":
		feature_value_destroy(&compared, allocator)
		return fail(error, "a geometry type can only be compared for equality")
	case:
		ty: string
		if _, is_text := compared.(string); is_text {
			ty = "string"
		} else if _, is_number := function_number(&compared); is_number {
			ty = "number"
		} else {
			feature_value_destroy(&compared, allocator)
			return false, true
		}
		subject := operand(property, allocator)
		type_of_subject := op("typeof", {feature_value_clone(&subject, allocator)}, allocator)
		is_type := op("==", {type_of_subject, feature_value_from_string(ty, allocator)}, allocator)
		return op("case", {is_type, op(name, {subject, compared}, allocator), false}, allocator), true
	}
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private = "file")
has :: proc(
	filter: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	first := convertible_array_member(filter, 1)
	key, is_string := convertible_to_string(&first, context.temp_allocator)
	switch {
	case !is_string:
		return fail(error, "filter property must be a string")
	case key == "$type":
		return true, true
	case key == "$id":
		return op("!=", {op("id", nil, allocator), Feature_Value_Null{}}, allocator), true
	case:
		return op("has", {feature_value_from_string(key, allocator)}, allocator), true
	}
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private = "file")
in_ :: proc(
	filter: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	first := convertible_array_member(filter, 1)
	property, is_string := convertible_to_string(&first, context.temp_allocator)
	if !is_string {
		return fail(error, "filter property must be a string")
	}
	values := make([dynamic]Feature_Value, allocator)
	next: for i in 2 ..< convertible_array_length(filter) {
		member := convertible_array_member(filter, i)
		item := convertible_clone_value(&member, allocator)
		if n, is_number := function_number(&item); is_number {
			item = n
		}
		for &known in values {
			if feature_value_equal(&known, &item) {
				feature_value_destroy(&item, allocator)
				continue next
			}
		}
		append(&values, item)
	}
	if len(values) == 0 {
		delete(values)
		return false, true
	}
	if matchable(values[:]) {
		return op("match", {operand(property, allocator), values, true, false}, allocator), true
	}
	defer delete(values)
	for &item in values {
		item = equals(property, item, allocator)
	}
	return op("any", values[:], allocator), true
}

// A legacy filter, as the expression the style specification defines it
// by. Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private = "file")
legacy_filter_expression :: proc(
	filter: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	value: Feature_Value,
	ok: bool,
) {
	if convertible_is_undefined(filter) {
		return true, true
	}
	// A boolean means itself in either syntax.
	if b, is_bool := convertible_to_bool(filter); is_bool {
		return b, true
	}
	if !convertible_is_array(filter) || convertible_array_length(filter) == 0 {
		return fail(error, "filter value must be a non empty array")
	}
	first := convertible_array_member(filter, 0)
	name, is_string := convertible_to_string(&first, context.temp_allocator)
	if !is_string {
		return fail(error, "filter operator must be a string")
	}
	if convertible_array_length(filter) <= 1 {
		return name != "any", true
	}
	// `[name, children...]`, each child converted; not ok once one fails.
	op_children :: proc(
		name: string,
		filter: ^Convertible,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> (
		value: Feature_Value,
		ok: bool,
	) {
		children := make([dynamic]Feature_Value, 0, convertible_array_length(filter) - 1, allocator)
		defer delete(children)
		for i in 1 ..< convertible_array_length(filter) {
			member := convertible_array_member(filter, i)
			child, child_ok := legacy_filter_expression(&member, error, allocator)
			if !child_ok {
				support.destroy_all(children[:], feature_value_destroy, allocator)
				return Feature_Value_Null{}, false
			}
			append(&children, child)
		}
		return op(name, children[:], allocator), true
	}
	switch name {
	case "within":
		return convertible_clone_value(filter, allocator), true
	case "==", "!=", "<", ">", "<=", ">=":
		return comparison(name, filter, error, allocator)
	case "any", "all":
		return op_children(name, filter, error, allocator)
	case "none":
		return op("!", {op_children("any", filter, error, allocator) or_return}, allocator), true
	case "in":
		return in_(filter, error, allocator)
	case "!in":
		return op("!", {in_(filter, error, allocator) or_return}, allocator), true
	case "has":
		return has(filter, error, allocator)
	case "!has":
		return op("!", {has(filter, error, allocator) or_return}, allocator), true
	case:
		return true, true
	}
}
