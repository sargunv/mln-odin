package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// Evaluating an expression: its inputs (`Evaluation_Context`), why it
// fails (`Evaluation_Error`), and evaluation against a GeoJSON feature.

// Camera and viewport state supplied to expressions that declare
// `Dependency.Camera`.
Camera_Context :: struct {
	zoom:             f64,
	// Rotation clockwise from north, or from a registered projection's y
	// axis, in degrees.
	bearing:          f64,
	// Tilt from straight down, in degrees.
	pitch:            f64,
	// Roll clockwise around the view axis, in degrees.
	roll:             f64,
	// Vertical field of view, in degrees.
	field_of_view:    f64,
	center:           Lat_Lng,
	// Center elevation above sea level, in meters.
	center_altitude:  f64,
	// Viewport width, in logical pixels.
	viewport_width:   f64,
	// Viewport height, in logical pixels.
	viewport_height:  f64,
	// Ground meters per logical pixel at `center`.
	meters_per_pixel: f64,
	is_globe:         bool,
}

Global_State_Map :: Value_Object

// Why an expression failed to evaluate. One pointer wide, so that a typed
// result such as `(f64, Evaluation_Error)` stays two registers. nil is
// success.
//
// An error and its message live in temp memory: who keeps it clones it with
// `evaluation_error_clone`.
Evaluation_Error :: distinct ^Error_Message

// What an `Evaluation_Error` points at.
@(private = "file")
Error_Message :: struct {
	message: string, // Owned.
}

// An error with a copy of `message`, both from `allocator`.
@(private = "file")
@(require_results)
evaluation_error_create :: proc(message: string, allocator: runtime.Allocator) -> Evaluation_Error {
	return Evaluation_Error(new_clone(Error_Message{strings.clone(message, allocator)}, allocator))
}

// A copy of `e` from `allocator` (nil for nil); free it with
// `evaluation_error_destroy`.
@(require_results)
evaluation_error_clone :: proc(e: Evaluation_Error, allocator := context.allocator) -> Evaluation_Error {
	if e == nil {
		return nil
	}
	return evaluation_error_create(e.message, allocator)
}

// Frees an error that `evaluation_error_clone` made from `allocator` and leaves
// `e` nil. An error in temp memory needs no destroy.
evaluation_error_destroy :: proc(e: ^Evaluation_Error, allocator := context.allocator) {
	if e^ == nil {
		return
	}
	delete(e^.message, allocator)
	free(e^, allocator)
	e^ = nil
}

// Whether both are nil, or their messages are equal.
@(require_results)
evaluation_error_equal :: proc(a, b: Evaluation_Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.message == b.message
}

// Writes the message.
evaluation_error_format :: proc(b: ^strings.Builder, e: Evaluation_Error) {
	strings.write_string(b, evaluation_error_message(e))
}

// An error with a copy of `message`, in temp memory.
@(require_results)
evaluation_error_make :: proc(message: string) -> Evaluation_Error {
	return evaluation_error_create(message, context.temp_allocator)
}

// The error for a value whose type isn't the one parsing checked for, in
// temp memory.
@(private)
@(require_results)
evaluation_error_type_mismatch :: proc(expected: ^Type, value: ^Expression_Value) -> Evaluation_Error {
	found := type_of_(value, context.temp_allocator)
	return evaluation_error_makef(
		"Expected value to be of type %s, but found %s instead.",
		type_to_string(expected, context.temp_allocator),
		type_to_string(&found, context.temp_allocator),
	)
}

// The message the style specification's expression tests expect. Borrows
// `e`.
@(require_results)
evaluation_error_message :: proc(e: Evaluation_Error) -> string {
	return e.message if e != nil else ""
}

// Writes `EvaluationError("<message>")`, the message quoted and escaped.
evaluation_error_debug_format :: proc(b: ^strings.Builder, e: Evaluation_Error) {
	strings.write_string(b, "EvaluationError(")
	support.write_rust_debug_str(b, evaluation_error_message(e))
	strings.write_byte(b, ')')
}

// The result of a typed evaluation, where one is stored or is a type argument;
// procs return `(value, err)`.
Eval_Result :: struct($T: typeid) {
	value: T,
	err:   Evaluation_Error,
}

// The result of an untyped evaluation, where one is stored or is a type
// argument.
Evaluation_Result :: Eval_Result(Expression_Value)

// The inputs an expression is evaluated with, nil for those there are none of.
// Every pointer borrows what it points at for as long as the context is used.
Evaluation_Context :: struct {
	zoom:                 Maybe(f64),
	accumulated:          ^Feature_Value, // Borrowed: valid while the context is used.
	feature:              ^Geometry_Tile_Feature, // Borrowed: valid while the context is used.
	color_ramp_parameter: Maybe(f64),
	elevation:            Maybe(f32),
	// The section of a `formatted` value that a `format-section-override`
	// reads, as an object.
	formatted_section:    ^Expression_Value, // Borrowed: valid while the context is used.
	feature_state:        ^Feature_State, // Borrowed: valid while the context is used.
	available_images:     ^Sorted_Set(string), // Borrowed: valid while the context is used.
	// Where `image` expressions evaluated against `available_images` record
	// the images they don't find.
	unavailable_images:   ^Unavailable_Images, // Borrowed: valid while the context is used.
	canonical:            ^Canonical_Tile_ID, // Borrowed: valid while the context is used.
	// The mapping of the world square that `canonical` divides, through
	// which `within` and `distance` take a feature's tile coordinates to
	// lng/lat: Web Mercator's where nil.
	world:                ^World_Mapping, // Borrowed: valid while the context is used.
	global_state:         ^Global_State_Map, // Borrowed: valid while the context is used.
	// The fonts the map draws text with, which let "is-supported-script"
	// accept the scripts that they cover. The zero value (a nil vtable) is none.
	font_faces:           Font_Coverage, // Borrowed: valid while the context is used.
	// Camera and viewport state, for expressions with `Dependency.Camera`.
	camera:               Maybe(Camera_Context),
	// How far the symbol whose placement a symbol layer's filter decides
	// is from the camera, along the view, over the map center's distance
	// ("distance-from-camera"). `1` where nil, as on a map without pitch.
	distance_from_camera: Maybe(f64),
}

// The mapping of the world square that the canonical tile divides:
// Web Mercator's where the context names none. Borrowed: valid while the
// context's world is.
@(private)
@(require_results)
evaluation_context_world :: proc(cx: ^Evaluation_Context) -> ^World_Mapping {
	return cx.world if cx.world != nil else &mercator
}

when ODIN_TEST {
	// `e` evaluated against `feature` as a GeoJSON feature, at `zoom` and the
	// color ramp's `color_ramp_parameter`. The value is from `allocator`; an
	// error lives in temp memory.
	@(private)
	evaluate_feature :: proc(
		e: ^Expr,
		zoom: Maybe(f64),
		feature: ^Feature(f64, Property_Map),
		color_ramp_parameter: Maybe(f64),
		allocator := context.allocator,
	) -> (
		value: Expression_Value,
		err: Evaluation_Error,
	) {
		f := geo_json_feature_make(feature)
		defer geo_json_feature_destroy(&f)
		cx := Evaluation_Context {
			zoom                 = zoom,
			feature              = &f.geometry_tile_feature,
			color_ramp_parameter = color_ramp_parameter,
		}
		return expr_evaluate(e, &cx, allocator)
	}
}

// `e` evaluated against `feature` as a GeoJSON feature, with `accumulated`.
// The value is from `allocator` (free it with `expression_value_destroy`);
// an error lives in temp memory.
evaluate_accumulated :: proc(
	e: ^Expr,
	accumulated: ^Feature_Value,
	feature: ^Feature(f64, Property_Map),
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	f := geo_json_feature_make(feature)
	defer geo_json_feature_destroy(&f)
	cx := Evaluation_Context {
		accumulated = accumulated,
		feature     = &f.geometry_tile_feature,
	}
	return expr_evaluate(e, &cx, allocator)
}

// Evaluates `e` against a GeoJSON feature and every other input of `params`,
// whose own feature is ignored.
// When `params` names a canonical tile, the feature's geometry is placed in
// that tile of Web Mercator's world square, as the within and distance
// expressions need. The value is from `allocator` (free it with
// `expression_value_destroy`); an error lives in temp memory.
evaluate_feature_with_context :: proc(
	e: ^Expr,
	feature: ^Feature(f64, Property_Map),
	params: Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	view := geo_json_feature_placed(feature, params)
	defer geo_json_feature_destroy(&view)
	cx := evaluation_context_with_geo_json_feature(params, &view)
	return expr_evaluate(e, &cx, allocator)
}

// `params` with `view` as its feature, which `geo_json_feature_placed` made
// for it. `view` is borrowed: valid while the context is used.
@(require_results)
evaluation_context_with_geo_json_feature :: proc(
	params: Evaluation_Context,
	view: ^Geo_JSON_Feature,
) -> Evaluation_Context {
	cx := params
	cx.feature = &view.geometry_tile_feature
	cx.world = nil
	return cx
}
