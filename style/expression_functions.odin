package mln_style

// The expression functions: the operators that the parser resolves by name
// against a `Functions` value and that evaluate their already-parsed arguments.
//
// A function has one or more overloads, each with its parameter and result
// types, the inputs it reads (`Dependencies`) and an evaluator. Parsing tries
// a name's overloads in the order they were added. The expression syntax
// (`let`, `match`, `case`, `interpolate` and the other forms that parse their
// own arguments) isn't a function and can't be registered as one.
//
// A compound expression crosses the worker codec as its function's name and
// its overload's position, which the reading side resolves against the
// `Functions` in the reader's context (`mln_wire.Context`).

import "base:runtime"
import "core:strings"
import "core:sync"
import "mln:support"
import mln_wire "mln:wire"

// The parameter list of an overload: fixed types, or any number of
// arguments of one type.
//
// `[dynamic]Type` is the fixed types (Owned). A tree from one allocator; free
// it with `params_destroy`.
Params :: union #no_nil {
	[dynamic]Type,
	Params_Varargs,
}

// Any number of arguments of the type `item_type`.
Params_Varargs :: struct {
	item_type: Type, // Owned.
}

// Returns memory from `allocator`; free it with `params_destroy`.
@(require_results)
params_clone :: proc(p: ^Params, allocator := context.allocator) -> Params {
	switch &params in p^ {
	case [dynamic]Type:
		types := make([dynamic]Type, 0, len(params), allocator)
		for &t in params {
			append(&types, type_clone(&t, allocator))
		}
		return types
	case Params_Varargs:
		return Params_Varargs{type_clone(&params.item_type, allocator)}
	}
	return {}
}

params_destroy :: proc(p: ^Params, allocator := context.allocator) {
	switch &params in p^ {
	case [dynamic]Type:
		support.destroy_list(&params, type_destroy, allocator)
	case Params_Varargs:
		type_destroy(&params.item_type, allocator)
	}
	p^ = {}
}

@(require_results)
params_equal :: proc(a, b: ^Params) -> bool {
	switch &x in a^ {
	case [dynamic]Type:
		y, same := &b^.([dynamic]Type)
		if !same || len(x) != len(y) {
			return false
		}
		for &t, i in x {
			if !type_equal(&t, &y[i]) {
				return false
			}
		}
		return true
	case Params_Varargs:
		y, same := &b^.(Params_Varargs)
		return same && type_equal(&x.item_type, &y.item_type)
	}
	return false
}

// Whether some number of arguments fits both.
@(private = "file")
params_overlaps :: proc(self: ^Params, other: ^Params) -> bool {
	a, a_fixed := self^.([dynamic]Type)
	b, b_fixed := other^.([dynamic]Type)
	if a_fixed && b_fixed {
		return len(a) == len(b)
	}
	return true
}

// What the built-in static analyses may assume about a function. `Plain`
// for all but six built-ins. Only one function may claim `Zoom` and only
// one `Global_State` (`functions_add` rejects a second).
@(private)
Role :: enum {
	Plain,
	// Reads the feature property whose key is the literal first argument
	// (`get`, `has`).
	Feature_Property,
	// Reads the feature's id (`id`).
	Feature_Id,
	// Reads the feature's geometry type (`geometry-type`).
	Geometry_Type,
	// The zoom level that a top-level `step` or `interpolate` may take as
	// its input (`zoom`).
	Zoom,
	// Reads the feature's state property whose key is the literal first
	// argument (`feature-state`).
	Feature_State,
	// Reads the global-state property whose key is the literal first
	// argument (`global-state`).
	Global_State,
}

// Stateful evaluator for a dynamically registered expression function
// overload.
//
// Implementations are called synchronously from any thread (including parse
// threads during constant folding, render threads, and tile worker threads)
// and must be thread-safe.
//
// An implementation embeds this interface and a `support.Arc` header, which
// `owner` points at; a `^Dynamic_Evaluator` field or parameter is Strong unless
// it says otherwise. Retain with `dynamic_evaluator_retain`, release with
// `dynamic_evaluator_release`. Crosses threads.
Dynamic_Evaluator :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Dynamic_Evaluator_VTable,
}

Dynamic_Evaluator_VTable :: struct {
	// The value of the overload's call with `args`, made in `allocator`.
	evaluate: proc(
		de: ^Dynamic_Evaluator,
		args: []Expr,
		cx: ^Evaluation_Context,
		allocator: runtime.Allocator,
	) -> (
		value: Expression_Value,
		err: Evaluation_Error,
	),
}

// The value of the overload's call with `args`. Returns memory from
// `allocator`; free it with `expression_value_destroy`. The error lives in
// temp memory.
@(require_results)
dynamic_evaluator_evaluate :: proc(
	de: ^Dynamic_Evaluator,
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	return de.vtable.evaluate(de, args, cx, allocator)
}

// Adds a strong reference to the implementation, and returns `de`. Nil is
// allowed.
dynamic_evaluator_retain :: proc(de: ^Dynamic_Evaluator) -> ^Dynamic_Evaluator {
	return support.arc_clone(de)
}

// Releases a strong reference; the last one frees the implementation. Nil is
// allowed.
dynamic_evaluator_release :: proc(de: ^Dynamic_Evaluator) {
	if de != nil {
		support.arc_release(de.owner)
	}
}

// An overload's evaluator, typed by its result so that a number, boolean,
// string or color evaluates without an `Expression_Value` in between.
// `Eval_Value` is for every other built-in result type, and
// `^Dynamic_Evaluator` (Strong) is for stateful external functions.
//
// Free it with `eval_destroy`.
Eval :: union #no_nil {
	Eval_Number,
	Eval_Boolean,
	Eval_String,
	Eval_Color,
	Eval_Value,
	^Dynamic_Evaluator,
}

Eval_Number :: distinct proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error)

Eval_Boolean :: distinct proc(args: []Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error)

// The string borrows from `args` or lives in temp memory.
Eval_String :: distinct proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error)

Eval_Color :: distinct proc(args: []Expr, cx: ^Evaluation_Context) -> (value: Color, err: Evaluation_Error)

// The value is made in `allocator`.
Eval_Value :: distinct
proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
)

// A copy, with its own reference to a `^Dynamic_Evaluator`.
@(require_results)
eval_clone :: proc(e: Eval) -> Eval {
	if evaluator, ok := e.(^Dynamic_Evaluator); ok {
		return dynamic_evaluator_retain(evaluator)
	}
	return e
}

// Releases a `^Dynamic_Evaluator`.
eval_destroy :: proc(e: ^Eval) {
	if evaluator, ok := e^.(^Dynamic_Evaluator); ok {
		dynamic_evaluator_release(evaluator)
	}
	e^ = {}
}

@(private = "file")
eval_matches :: proc(self: Eval, result: ^Type) -> bool {
	switch _ in self {
	case Eval_Number:
		return type_is(result, Type_Number)
	case Eval_Boolean:
		return type_is(result, Type_Boolean)
	case Eval_String:
		return type_is(result, Type_String)
	case Eval_Color:
		return type_is(result, Type_Color)
	case Eval_Value:
		#partial switch _ in result^ {
		case Type_Number, Type_Boolean, Type_String, Type_Color:
		case:
			return true
		}
	case ^Dynamic_Evaluator:
		#partial switch _ in result^ {
		case Type_Collator, Type_Error:
		case:
			return true
		}
	}
	return false
}

// An overload as internal built-in registration takes it.
//
// A tree from one allocator; free it with `overload_spec_destroy`.
@(private)
Overload_Spec :: struct {
	result:       Type, // Owned.
	params:       Params, // Owned.
	dependencies: Dependencies,
	role:         Role,
	eval:         Eval, // Owned.
}

// Returns memory from `allocator`; free it with `overload_spec_destroy`.
@(private, require_results)
overload_spec_clone :: proc(s: ^Overload_Spec, allocator := context.allocator) -> Overload_Spec {
	return Overload_Spec {
		result = type_clone(&s.result, allocator),
		params = params_clone(&s.params, allocator),
		dependencies = s.dependencies,
		role = s.role,
		eval = eval_clone(s.eval),
	}
}

@(private)
overload_spec_destroy :: proc(s: ^Overload_Spec, allocator := context.allocator) {
	type_destroy(&s.result, allocator)
	params_destroy(&s.params, allocator)
	eval_destroy(&s.eval)
	s^ = {}
}

// One overload of a dynamically registered expression function.
//
// A tree from one allocator; free it with `dynamic_overload_destroy`.
Dynamic_Overload :: struct {
	result:       Type, // Owned.
	params:       Params, // Owned.
	dependencies: Dependencies,
	eval:         ^Dynamic_Evaluator, // Strong.
}

// A copy, with its own reference to the evaluator. Returns memory from
// `allocator`; free it with `dynamic_overload_destroy`.
@(require_results)
dynamic_overload_clone :: proc(o: ^Dynamic_Overload, allocator := context.allocator) -> Dynamic_Overload {
	return Dynamic_Overload {
		result = type_clone(&o.result, allocator),
		params = params_clone(&o.params, allocator),
		dependencies = o.dependencies,
		eval = dynamic_evaluator_retain(o.eval),
	}
}

dynamic_overload_destroy :: proc(o: ^Dynamic_Overload, allocator := context.allocator) {
	type_destroy(&o.result, allocator)
	params_destroy(&o.params, allocator)
	dynamic_evaluator_release(o.eval)
	o^ = {}
}

// One overload of a registered function, shared by its `Function_Def` and the
// compound expressions that call it: it lives only behind its refcount, from
// `support.arc_create`, and the last `support.arc_release` runs
// `overload_destroy`. Immutable once made; crosses threads.
Overload :: struct {
	using arc:    support.Arc,
	name:         ^support.Shared_String, // Strong.
	// The overload's position among its name's.
	index:        u8,
	result:       Type, // Owned.
	params:       Params, // Owned.
	dependencies: Dependencies,
	role:         Role,
	eval:         Eval, // Owned.
}

// Frees the fields, made in the header's allocator.
overload_destroy :: proc(o: ^Overload) {
	support.arc_release(o.name)
	type_destroy(&o.result, o.arc.allocator)
	params_destroy(&o.params, o.arc.allocator)
	eval_destroy(&o.eval)
}

// The function's name. Borrows the overload.
@(require_results)
overload_name :: proc(self: ^Overload) -> string {
	return support.shared_string_text(self.name)
}

// A function: its name and its overloads, in the order parsing tries them.
// Free it with `function_def_destroy`.
Function_Def :: struct {
	name:      ^support.Shared_String, // Strong.
	overloads: []^Overload, // Owned; each Strong.
}

// Releases the name and the overloads, whose slice came from `allocator`.
function_def_destroy :: proc(d: ^Function_Def, allocator := context.allocator) {
	support.arc_release(d.name)
	for overload in d.overloads {
		support.arc_release(overload)
	}
	delete(d.overloads, allocator)
	d^ = {}
}

// The function's name. Borrows the definition.
@(require_results)
function_def_name :: proc(self: ^Function_Def) -> string {
	return support.shared_string_text(self.name)
}

// Why a registration was refused: a function by `functions_add_dynamic`, or a
// layer type, a source type, an extension member or a projection by the
// runtime's registry. nil is success.
//
// An error's strings live in temp memory: a keeper copies it with
// `register_error_clone` and frees the copy with `register_error_destroy`.
Register_Error :: union {
	Register_Error_Duplicate,
	Register_Error_Special_Form,
	Register_Error_Overload_Count,
	Register_Error_Ambiguous_Arity,
	Register_Error_Eval_Mismatch,
	Register_Error_Role_Taken,
	Register_Error_Projection_Name,
	Register_Error_Invalid_Projection,
	Register_Error_Empty_Function_Name,
	Register_Error_Invalid_Dependencies,
}

// `"{0}" is already registered`
Register_Error_Duplicate :: distinct string

// `"{0}" is an expression form, not a function`
Register_Error_Special_Form :: distinct string

// `"{0}" needs between 1 and 256 overloads`
Register_Error_Overload_Count :: distinct string

// `two overloads of "{0}" take the same number of arguments`
Register_Error_Ambiguous_Arity :: distinct string

// `an overload of "{0}" evaluates to another type than its result`
Register_Error_Eval_Mismatch :: distinct string

// `"{0}" claims a role that another function has`
Register_Error_Role_Taken :: distinct string

// `the projection name "{0}" must be non-empty, at most 127 bytes, free of
// NUL bytes, and contain a colon or dot (such as "EPSG:2193" or
// "org.maplibre.mlnrs.plugin.planar")`
Register_Error_Projection_Name :: distinct string

// `the projection "{0}" is invalid: {1}`
Register_Error_Invalid_Projection :: struct {
	name:    string,
	message: string,
}

// `expression function name must not be empty`
Register_Error_Empty_Function_Name :: struct {}

// `an overload of "{0}" declares unsupported dependencies ({1})`
Register_Error_Invalid_Dependencies :: struct {
	name:         string,
	dependencies: Dependencies,
}

// A copy of `err` whose strings are from `allocator`; free it with
// `register_error_destroy`.
@(require_results)
register_error_clone :: proc(err: Register_Error, allocator := context.allocator) -> Register_Error {
	switch e in err {
	case Register_Error_Duplicate:
		return Register_Error_Duplicate(strings.clone(string(e), allocator))
	case Register_Error_Special_Form:
		return Register_Error_Special_Form(strings.clone(string(e), allocator))
	case Register_Error_Overload_Count:
		return Register_Error_Overload_Count(strings.clone(string(e), allocator))
	case Register_Error_Ambiguous_Arity:
		return Register_Error_Ambiguous_Arity(strings.clone(string(e), allocator))
	case Register_Error_Eval_Mismatch:
		return Register_Error_Eval_Mismatch(strings.clone(string(e), allocator))
	case Register_Error_Role_Taken:
		return Register_Error_Role_Taken(strings.clone(string(e), allocator))
	case Register_Error_Projection_Name:
		return Register_Error_Projection_Name(strings.clone(string(e), allocator))
	case Register_Error_Invalid_Projection:
		return Register_Error_Invalid_Projection{strings.clone(e.name, allocator), strings.clone(e.message, allocator)}
	case Register_Error_Empty_Function_Name:
		return e
	case Register_Error_Invalid_Dependencies:
		return Register_Error_Invalid_Dependencies{strings.clone(e.name, allocator), e.dependencies}
	}
	return {}
}

// Frees the strings of a copy that `register_error_clone` made in `allocator`.
register_error_destroy :: proc(err: ^Register_Error, allocator := context.allocator) {
	switch e in err^ {
	case Register_Error_Duplicate:
		delete(string(e), allocator)
	case Register_Error_Special_Form:
		delete(string(e), allocator)
	case Register_Error_Overload_Count:
		delete(string(e), allocator)
	case Register_Error_Ambiguous_Arity:
		delete(string(e), allocator)
	case Register_Error_Eval_Mismatch:
		delete(string(e), allocator)
	case Register_Error_Role_Taken:
		delete(string(e), allocator)
	case Register_Error_Projection_Name:
		delete(string(e), allocator)
	case Register_Error_Invalid_Projection:
		delete(e.name, allocator)
		delete(e.message, allocator)
	case Register_Error_Empty_Function_Name:
	case Register_Error_Invalid_Dependencies:
		delete(e.name, allocator)
	}
	err^ = nil
}

@(require_results)
register_error_equal :: proc(a, b: Register_Error) -> bool {
	return a == b
}

// Writes why the registration was refused, in the text above each variant's
// type.
register_error_format :: proc(b: ^strings.Builder, err: Register_Error) {
	quoted :: proc(b: ^strings.Builder, before, name, after: string) {
		strings.write_string(b, before)
		strings.write_byte(b, '"')
		strings.write_string(b, name)
		strings.write_byte(b, '"')
		strings.write_string(b, after)
	}
	switch e in err {
	case Register_Error_Duplicate:
		quoted(b, "", string(e), " is already registered")
	case Register_Error_Special_Form:
		quoted(b, "", string(e), " is an expression form, not a function")
	case Register_Error_Overload_Count:
		quoted(b, "", string(e), " needs between 1 and 256 overloads")
	case Register_Error_Ambiguous_Arity:
		quoted(b, "two overloads of ", string(e), " take the same number of arguments")
	case Register_Error_Eval_Mismatch:
		quoted(b, "an overload of ", string(e), " evaluates to another type than its result")
	case Register_Error_Role_Taken:
		quoted(b, "", string(e), " claims a role that another function has")
	case Register_Error_Projection_Name:
		quoted(
			b,
			"the projection name ",
			string(e),
			` must be non-empty, at most 127 bytes, free of NUL bytes, and contain a colon or dot (such as "EPSG:2193" or "org.maplibre.mlnrs.plugin.planar")`,
		)
	case Register_Error_Invalid_Projection:
		quoted(b, "the projection ", e.name, " is invalid: ")
		strings.write_string(b, e.message)
	case Register_Error_Empty_Function_Name:
		strings.write_string(b, "expression function name must not be empty")
	case Register_Error_Invalid_Dependencies:
		quoted(b, "an overload of ", e.name, " declares unsupported dependencies (")
		dependencies_format(b, e.dependencies)
		strings.write_byte(b, ')')
	}
}

// The expression functions that parsing resolves names against.
//
// Make it with `functions_make` and free it with `functions_destroy`. A shared
// one is from `support.arc_create(f, functions_destroy, allocator)`, whose
// header is the `arc` field (unused, zero, in a value that isn't shared); it is
// immutable and crosses threads. Reading an `Expr` with a `Functions` in the
// reader's context resolves compound expressions against it.
Functions :: struct {
	using arc:          support.Arc,
	defs:               [dynamic]Function_Def, // Owned.
	// The position in `defs` of each name; the keys borrow the names of
	// `defs`.
	by_name:            map[string]int, // Owned.
	// The allocator of `defs`, `by_name` and what they own. Named apart
	// from the header's `allocator`, which is the shared block's.
	contents_allocator: runtime.Allocator,
}

// No functions. Returns memory from `allocator`; free it with
// `functions_destroy`.
@(require_results)
functions_make :: proc(allocator := context.allocator) -> Functions {
	return Functions {
		defs = make([dynamic]Function_Def, allocator),
		by_name = make(map[string]int, allocator),
		contents_allocator = allocator,
	}
}

// Frees the definitions and the index. Leaves the zero value but for `arc`.
functions_destroy :: proc(f: ^Functions) {
	support.destroy_list(&f.defs, function_def_destroy, f.contents_allocator)
	delete(f.by_name)
	arc := f.arc
	f^ = {}
	f.arc = arc
}

@(private = "file")
builtins_once: sync.Once
@(private = "file")
builtins_static: ^Functions // Strong; written once, under builtins_once

// The style specification's functions. Every call returns the same
// value, built on the first: it never changes, so sharing it is a cache.
//
// A strong reference (release it with `support.arc_release`) to one value
// built from `support.process_allocator()`, which the process keeps.
@(require_results)
functions_with_builtins :: proc() -> ^Functions {
	sync.once_do(
		&builtins_once,
		proc() {
			allocator := support.process_allocator()
			functions := functions_make(allocator)
			// Into no functions, the built-ins register: no two share a name
			// or a role, and none is an expression form.
			registered := register_builtin_functions(&functions)
			assert(registered == nil)
			builtins_static = support.arc_create(functions, functions_destroy, allocator)
		},
	)
	return support.arc_clone(builtins_static)
}

// Checks whether a dynamically registered function `name` with `overloads`
// would be accepted by `functions_add_dynamic` without mutating this
// registry.
@(require_results)
functions_validate_dynamic :: proc(
	self: ^Functions,
	name: string,
	overloads: []Dynamic_Overload,
) -> (
	err: Register_Error,
) {
	if name == "" {
		return Register_Error_Empty_Function_Name{}
	}
	if is_special_form(name) {
		return Register_Error_Special_Form(strings.clone(name, context.temp_allocator))
	}
	if name in self.by_name {
		return Register_Error_Duplicate(strings.clone(name, context.temp_allocator))
	}
	if len(overloads) == 0 || len(overloads) > int(max(u8)) + 1 {
		return Register_Error_Overload_Count(strings.clone(name, context.temp_allocator))
	}
	for &a, i in overloads {
		if !(a.dependencies <= DEPENDENCIES_DYNAMIC_CAPABILITIES) {
			return Register_Error_Invalid_Dependencies{strings.clone(name, context.temp_allocator), a.dependencies}
		}
		for &b in overloads[:i] {
			if params_overlaps(&a.params, &b.params) {
				return Register_Error_Ambiguous_Arity(strings.clone(name, context.temp_allocator))
			}
		}
		#partial switch _ in a.result {
		case Type_Collator, Type_Error:
			return Register_Error_Eval_Mismatch(strings.clone(name, context.temp_allocator))
		}
	}
	return nil
}

// Adds a dynamically registered function `name` with its overloads, in
// the order parsing tries them.
//
// Fails for an empty name, a name that is taken or is an expression form,
// an invalid overload count (not in 1..=256), overlapping arities, an
// unsupported result type (`Type_Collator` or `Type_Error`), or dependencies
// outside `DEPENDENCIES_DYNAMIC_CAPABILITIES`.
//
// Takes ownership of `overloads` (made in `self.contents_allocator`), which it frees
// when it fails.
functions_add_dynamic :: proc(
	self: ^Functions,
	name: string,
	overloads: [dynamic]Dynamic_Overload,
) -> (
	err: Register_Error,
) {
	overloads := overloads
	err = functions_validate_dynamic(self, name, overloads[:])
	if err != nil {
		support.destroy_list(&overloads, dynamic_overload_destroy, self.contents_allocator)
		return err
	}
	specs := make([dynamic]Overload_Spec, 0, len(overloads), self.contents_allocator)
	for o in overloads {
		append(
			&specs,
			Overload_Spec {
				result = o.result,
				params = o.params,
				dependencies = o.dependencies,
				role = .Plain,
				eval = o.eval,
			},
		)
	}
	delete(overloads)
	return functions_add(self, name, specs)
}

// Adds the function `name` with its overloads, in the order parsing
// tries them. Fails for a name that is taken or is an expression form,
// two overloads that take the same number of arguments, an evaluator of
// another type than its overload's result, or a role that only one
// function may have and another has.
//
// Takes ownership of `overloads` (made in `self.contents_allocator`), which it frees
// when it fails.
@(private)
functions_add :: proc(self: ^Functions, name: string, overloads: [dynamic]Overload_Spec) -> (err: Register_Error) {
	// Apart, so that each refusal frees `overloads`.
	validate :: proc(self: ^Functions, name: string, overloads: []Overload_Spec) -> Register_Error {
		if name == "" {
			return Register_Error_Empty_Function_Name{}
		}
		if is_special_form(name) {
			return Register_Error_Special_Form(strings.clone(name, context.temp_allocator))
		}
		if name in self.by_name {
			return Register_Error_Duplicate(strings.clone(name, context.temp_allocator))
		}
		if len(overloads) == 0 || len(overloads) > int(max(u8)) + 1 {
			return Register_Error_Overload_Count(strings.clone(name, context.temp_allocator))
		}
		// Parsing parses the arguments for the one overload that takes as many
		// as it finds, so two of one arity would leave the second unreachable.
		for &a, i in overloads {
			for &b in overloads[:i] {
				if params_overlaps(&a.params, &b.params) {
					return Register_Error_Ambiguous_Arity(strings.clone(name, context.temp_allocator))
				}
			}
		}
		for &overload in overloads {
			if !eval_matches(overload.eval, &overload.result) {
				return Register_Error_Eval_Mismatch(strings.clone(name, context.temp_allocator))
			}
		}
		for role in ([]Role{.Zoom, .Global_State}) {
			claimed := false
			for overload in overloads {
				claimed |= overload.role == role
			}
			if !claimed {
				continue
			}
			for def in self.defs {
				for overload in def.overloads {
					if overload.role == role {
						return Register_Error_Role_Taken(strings.clone(name, context.temp_allocator))
					}
				}
			}
		}
		return nil
	}

	specs := overloads
	err = validate(self, name, specs[:])
	if err != nil {
		support.destroy_list(&specs, overload_spec_destroy, self.contents_allocator)
		return err
	}
	allocator := self.contents_allocator
	shared_name := support.shared_string_create(name, allocator)
	shared := make([]^Overload, len(specs), allocator)
	for spec, index in specs {
		shared[index] = support.arc_create(
			Overload {
				name = support.arc_clone(shared_name),
				index = u8(index),
				result = spec.result,
				params = spec.params,
				dependencies = spec.dependencies,
				role = spec.role,
				eval = spec.eval,
			},
			overload_destroy,
			allocator,
		)
	}
	delete(specs)
	self.by_name[support.shared_string_text(shared_name)] = len(self.defs)
	append(&self.defs, Function_Def{name = shared_name, overloads = shared})
	return nil
}

// The function `name`, borrowed from `self`; nil: none.
@(require_results)
functions_get :: proc(self: ^Functions, name: string) -> ^Function_Def {
	index, found := self.by_name[name]
	return &self.defs[index] if found else nil
}

@(require_results)
functions_contains :: proc(self: ^Functions, name: string) -> bool {
	return name in self.by_name
}

// The names of the functions, in registration order: iterate with
// `functions_names_next`.
Functions_Names_Iter :: struct {
	functions: ^Functions, // Borrowed: valid while the iterator is used.
	index:     int,
}

// The next name, borrowed from the functions; `ok` false after the last.
functions_names_next :: proc(it: ^Functions_Names_Iter) -> (name: string, ok: bool) {
	if it.index >= len(it.functions.defs) {
		return "", false
	}
	name = function_def_name(&it.functions.defs[it.index])
	it.index += 1
	return name, true
}

// Names of all registered functions, in registration order.
@(require_results)
functions_names :: proc(self: ^Functions) -> Functions_Names_Iter {
	return Functions_Names_Iter{functions = self}
}

// The overload `index` of `name`, borrowed from the functions in `r`'s context,
// or why there is none (a static message).
@(private, require_results)
decoding_overload :: proc(r: ^mln_wire.Reader, name: string, index: u8) -> (overload: ^Overload, err: Maybe(string)) {
	functions, found := mln_wire.context_part(r.context_, Functions)
	if !found {
		return nil, "an expression function without functions to resolve it against"
	}
	def := functions_get(functions, name)
	if def == nil {
		return nil, "unknown expression function"
	}
	if int(index) >= len(def.overloads) {
		return nil, "no such overload of a function"
	}
	return def.overloads[index], nil
}
