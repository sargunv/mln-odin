package mln_plugin_sdk

// Used only in the generic `Expression_Plugin_Type`, which a library check does
// not type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"
import "core:strings"
import "mln:support"

// A runtime input that an expression overload reads beyond its explicit
// arguments.
Expr_Capability :: enum {
	// Reads the live camera context (`Expr_Eval_Cx.camera`).
	Camera,
	// Reads mutable host or platform state invalidated via
	// `invalidate_expression_functions`.
	Host,
	// Reads the canonical tile ID (`Expr_Eval_Cx.tile`).
	Tile,
	// Depends on the evaluated feature (prevents constant folding and
	// feature-group sharing).
	Feature,
}

// What an expression overload reads. The style parser may fold a call of a
// pure function, whose set is empty, when all of its arguments are constant.
Expr_Capabilities :: distinct bit_set[Expr_Capability;u32]

EXPR_CAPABILITIES_ALL :: Expr_Capabilities{.Camera, .Host, .Tile, .Feature}

// The set with these bits, unless a bit names no capability.
@(require_results)
expr_capabilities_from_bits :: proc(bits_: u32) -> (capabilities: Expr_Capabilities, ok: bool) {
	return transmute(Expr_Capabilities)bits_, bits_ &~ transmute(u32)EXPR_CAPABILITIES_ALL == 0
}

// Static expression type for an overload parameter or return value. A value
// tree built from one allocator, which `expr_type_clone` and
// `expr_type_destroy` take.
Expr_Type :: union #no_nil {
	Expr_Type_Null,
	Expr_Type_Boolean,
	Expr_Type_Number,
	Expr_Type_String,
	Expr_Type_Color,
	Expr_Type_Object,
	Expr_Type_Value,
	Expr_Type_Array,
}
Expr_Type_Null :: struct {}
Expr_Type_Boolean :: struct {}
Expr_Type_Number :: struct {}
Expr_Type_String :: struct {}
Expr_Type_Color :: struct {}
Expr_Type_Object :: struct {}
Expr_Type_Value :: struct {}
Expr_Type_Array :: struct {
	item: ^Expr_Type, // Owned.
	len:  Maybe(int),
}

// Variable-length array of `item`. Takes ownership of `item`; the box comes
// from `allocator`.
@(require_results)
expr_type_array :: proc(item: Expr_Type, allocator := context.allocator) -> Expr_Type {
	return Expr_Type_Array{item = new_clone(item, allocator)}
}

// Fixed-length array of `len_` elements of `item`. Takes ownership of
// `item`; the box comes from `allocator`.
@(require_results)
expr_type_array_n :: proc(item: Expr_Type, len_: int, allocator := context.allocator) -> Expr_Type {
	return Expr_Type_Array{item = new_clone(item, allocator), len = len_}
}

// Returns memory from `allocator`; free with `expr_type_destroy`.
expr_type_clone :: proc(t: ^Expr_Type, allocator := context.allocator) -> Expr_Type {
	if array, ok := t.(Expr_Type_Array); ok {
		return Expr_Type_Array{item = new_clone(expr_type_clone(array.item, allocator), allocator), len = array.len}
	}
	return t^
}

// Frees `t`, which was built from `allocator`, and leaves it `Expr_Type_Null`.
expr_type_destroy :: proc(t: ^Expr_Type, allocator := context.allocator) {
	if array, ok := t.(Expr_Type_Array); ok && array.item != nil {
		expr_type_destroy(array.item, allocator)
		free(array.item, allocator)
	}
	t^ = Expr_Type_Null{}
}

expr_type_equal :: proc(a, b: ^Expr_Type) -> bool {
	if array_a, ok := a.(Expr_Type_Array); ok {
		array_b := b.(Expr_Type_Array) or_return
		return expr_type_equal(array_a.item, array_b.item) && array_a.len == array_b.len
	}
	return a^ == b^
}

// Parameter list signature for an expression overload. A value tree built
// from one allocator, which `expr_params_clone` and `expr_params_destroy`
// take.
Expr_Params :: union #no_nil {
	// Fixed arity with explicit parameter types.
	[dynamic]Expr_Type,
	// Zero or more arguments, each matching the given element type.
	Expr_Params_Varargs,
}
Expr_Params_Varargs :: distinct Expr_Type

// Returns memory from `allocator`; free with `expr_params_destroy`.
expr_params_clone :: proc(p: ^Expr_Params, allocator := context.allocator) -> Expr_Params {
	switch &params in p {
	case [dynamic]Expr_Type:
		fixed := make([dynamic]Expr_Type, 0, len(params), allocator)
		for &param in params {
			append(&fixed, expr_type_clone(&param, allocator))
		}
		return fixed
	case Expr_Params_Varargs:
		return Expr_Params_Varargs(expr_type_clone((^Expr_Type)(&params), allocator))
	}
	return {}
}

// Frees `p`, which was built from `allocator`.
expr_params_destroy :: proc(p: ^Expr_Params, allocator := context.allocator) {
	switch &params in p {
	case [dynamic]Expr_Type:
		support.destroy_list(&params, expr_type_destroy, allocator)
	case Expr_Params_Varargs:
		expr_type_destroy((^Expr_Type)(&params), allocator)
	}
	p^ = {}
}

expr_params_equal :: proc(a, b: ^Expr_Params) -> bool {
	switch &params_a in a {
	case [dynamic]Expr_Type:
		params_b := b.([dynamic]Expr_Type) or_return
		if len(params_a) != len(params_b) {
			return false
		}
		for &param, i in params_a {
			if !expr_type_equal(&param, &params_b[i]) {
				return false
			}
		}
		return true
	case Expr_Params_Varargs:
		params_b := b.(Expr_Params_Varargs) or_return
		return expr_type_equal((^Expr_Type)(&params_a), (^Expr_Type)(&params_b))
	}
	return false
}

// Static signature and declared capabilities of one expression overload.
Expr_Overload_Desc :: struct {
	params:       Expr_Params, // Owned.
	result:       Expr_Type, // Owned.
	capabilities: Expr_Capabilities,
}

// Returns memory from `allocator`; free with `expr_overload_desc_destroy`.
expr_overload_desc_clone :: proc(desc: ^Expr_Overload_Desc, allocator := context.allocator) -> Expr_Overload_Desc {
	return {
		params = expr_params_clone(&desc.params, allocator),
		result = expr_type_clone(&desc.result, allocator),
		capabilities = desc.capabilities,
	}
}

// Frees `desc`'s params and result, which were built from `allocator`.
expr_overload_desc_destroy :: proc(desc: ^Expr_Overload_Desc, allocator := context.allocator) {
	expr_params_destroy(&desc.params, allocator)
	expr_type_destroy(&desc.result, allocator)
	desc^ = {}
}

expr_overload_desc_equal :: proc(a, b: ^Expr_Overload_Desc) -> bool {
	return(
		expr_params_equal(&a.params, &b.params) &&
		expr_type_equal(&a.result, &b.result) &&
		a.capabilities == b.capabilities \
	)
}

// Read-only camera state supplied to overloads with `Expr_Capability.Camera`.
Expr_Camera :: struct {
	zoom:             f64,
	// Bearing in degrees clockwise from north, or from a registered
	// projection's y axis.
	bearing:          f64,
	// Pitch in degrees from nadir.
	pitch:            f64,
	// Roll in degrees.
	roll:             f64,
	// Vertical field of view in degrees.
	field_of_view:    f64,
	// Camera center in WGS84 degrees.
	center:           Lat_Lng,
	// Center altitude in meters above sea level.
	center_altitude:  f64,
	// Viewport width in logical pixels.
	viewport_width:   f64,
	// Viewport height in logical pixels.
	viewport_height:  f64,
	// Ground resolution at the camera center in meters per logical pixel.
	meters_per_pixel: f64,
	// Whether the map is currently rendering in globe projection.
	is_globe:         bool,
}

// Read-only context passed to `Expression_Plugin_Type.evaluate`.
Expr_Eval_Cx :: struct {
	// Live camera state when available; nil otherwise. Borrowed: valid until
	// the evaluation returns.
	camera: ^Expr_Camera,
	// Canonical tile ID when evaluating in a tiled context.
	tile:   Maybe(Canonical_Tile_Id),
}

// Evaluated argument passed to `Expression_Plugin_Type.evaluate`. Its
// strings are borrowed: valid until the evaluation returns.
Expr_Arg :: union #no_nil {
	Expr_Arg_Null,
	bool,
	f64,
	Expr_Arg_String,
	Color,
	Expr_Arg_Array_Json,
	Expr_Arg_Object_Json,
}
Expr_Arg_Null :: struct {}
Expr_Arg_String :: distinct string
// Compact UTF-8 JSON array.
Expr_Arg_Array_Json :: distinct string
// Compact UTF-8 JSON object.
Expr_Arg_Object_Json :: distinct string

// Value returned by `Expression_Plugin_Type.evaluate`. A value tree built from
// one allocator, which `expr_value_clone` and `expr_value_destroy` take.
Expr_Value :: union #no_nil {
	Expr_Value_Null,
	bool,
	f64,
	Expr_Value_String,
	Color,
	Expr_Value_Json,
}
Expr_Value_Null :: struct {}
Expr_Value_String :: distinct string
// Arbitrary JSON value (commonly an array or object).
Expr_Value_Json :: distinct string

// Returns a copy of `value` in memory from `allocator`; free with
// `expr_value_destroy`.
@(require_results)
expr_value_from_string :: proc(value: string, allocator := context.allocator) -> Expr_Value {
	return Expr_Value_String(strings.clone(value, allocator))
}

// Returns memory from `allocator`; free with `expr_value_destroy`.
expr_value_clone :: proc(v: ^Expr_Value, allocator := context.allocator) -> Expr_Value {
	#partial switch value in v {
	case Expr_Value_String:
		return Expr_Value_String(strings.clone(string(value), allocator))
	case Expr_Value_Json:
		return Expr_Value_Json(strings.clone(string(value), allocator))
	}
	return v^
}

// Frees `v`, which was built from `allocator`, and leaves it `Expr_Value_Null`.
expr_value_destroy :: proc(v: ^Expr_Value, allocator := context.allocator) {
	#partial switch value in v {
	case Expr_Value_String:
		delete(string(value), allocator)
	case Expr_Value_Json:
		delete(string(value), allocator)
	}
	v^ = Expr_Value_Null{}
}

// A NaN, also in a color, is not equal to itself.
expr_value_equal :: proc(a, b: ^Expr_Value) -> bool {
	switch value_a in a {
	case Expr_Value_Null:
		_, ok := b.(Expr_Value_Null)
		return ok
	case bool:
		value_b := b.(bool) or_return
		return value_a == value_b
	case f64:
		value_b := b.(f64) or_return
		return value_a == value_b
	case Expr_Value_String:
		value_b := b.(Expr_Value_String) or_return
		return value_a == value_b
	case Color:
		value_b := b.(Color) or_return
		// By field: `==` on structs calls one with a NaN equal to itself.
		return value_a.r == value_b.r && value_a.g == value_b.g && value_a.b == value_b.b && value_a.a == value_b.a
	case Expr_Value_Json:
		value_b := b.(Expr_Value_Json) or_return
		return value_a == value_b
	}
	return false
}

// A custom MapLibre style expression function, implemented by a plugin over its
// own type `P`. Register it with `plugin_registrar_add_expression_plugin`.
//
// Implementations must be thread-safe because evaluation may run on the render
// thread, tile layout worker threads, or standalone expression evaluation
// threads concurrently. Crosses threads.
Expression_Plugin_Type :: struct($P: typeid) {
	// Operator name as written in style JSON (for example `"acme:scale"`).
	// Borrowed: valid as long as the table.
	name:      string,
	// One or more overload signatures accepted by this function. Returns
	// memory from `allocator`; the caller frees each with
	// `expr_overload_desc_destroy`, then the slice, both with `allocator`.
	overloads: proc(plugin: ^P, allocator: runtime.Allocator) -> []Expr_Overload_Desc,
	// Evaluates the overload at `overload_index` against already-evaluated
	// `args` and optional runtime context `cx`. The value comes from
	// `allocator`; the error text lives in temp memory.
	evaluate:  proc(
		plugin: ^P,
		overload_index: int,
		args: []Expr_Arg,
		cx: ^Expr_Eval_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: Expr_Value,
		err: Maybe(string),
	),
	// nil when `P` owns nothing.
	destroy:   proc(plugin: ^P),
}
