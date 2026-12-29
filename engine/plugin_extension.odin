package mln_engine

// In-process host adapter for `mln_plugin.Style_Member_Type`,
// `mln_plugin.Compiled_Expr`, and `mln_plugin.Feature_Transform_Type`.

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Compiled expressions

// A property value compiled for a plugin.
//
// Reach the variant with `switch &expr in compiled.variant`. Free it with
// `engine_compiled_expr_destroy`. Crosses threads.
Engine_Compiled_Expr :: struct {
	compiled_expr_handle: mln_plugin.Compiled_Expr_Handle,
	variant:              union #no_nil {
		Engine_Compiled_Expr_F32,
		Engine_Compiled_Expr_Color,
		Engine_Compiled_Expr_Vec2,
	}, // Owned.
	allocator:            runtime.Allocator, // that of what `variant` owns, and of the box
}

Engine_Compiled_Expr_F32 :: struct {
	property: mln_style.Property_Value(f32), // Owned.
}

Engine_Compiled_Expr_Color :: struct {
	property: mln_style.Property_Value(mln_style.Color), // Owned.
}

Engine_Compiled_Expr_Vec2 :: struct {
	property: mln_style.Property_Value([2]f32), // Owned.
}

// What the C Plugin ABI host shares: made by `support.arc_create` with a
// destroy proc that calls
// `engine_compiled_expr_destroy(&shared.engine_compiled_expr)`. Its
// `compiled_expr_handle` stays zero.
Shared_Engine_Compiled_Expr :: struct {
	using arc:            support.Arc,
	engine_compiled_expr: Engine_Compiled_Expr, // Owned.
}

engine_compiled_expr_destroy :: proc(self: ^Engine_Compiled_Expr) {
	switch &expr in self.variant {
	case Engine_Compiled_Expr_F32:
		mln_style.property_value_destroy(&expr.property, self.allocator)
	case Engine_Compiled_Expr_Color:
		mln_style.property_value_destroy(&expr.property, self.allocator)
	case Engine_Compiled_Expr_Vec2:
		mln_style.property_value_destroy(&expr.property, self.allocator)
	}
	self^ = {}
}

@(private = "file", rodata)
engine_compiled_expr_vtable := mln_plugin.Compiled_Expr_Handle_VTable {
	destroy = engine_compiled_expr_handle_destroy,
}

// `expr` boxed in `allocator`, the allocator of what its `variant` owns too,
// with its interface and allocator set. Takes ownership of `expr`. Free the
// result with its vtable's `destroy`.
@(private = "file", require_results)
engine_compiled_expr_create :: proc(
	expr: Engine_Compiled_Expr,
	allocator := context.allocator,
) -> ^mln_plugin.Compiled_Expr_Handle {
	self := new_clone(expr, allocator)
	self.compiled_expr_handle = {
		vtable = &engine_compiled_expr_vtable,
	}
	self.allocator = allocator
	return &self.compiled_expr_handle
}

// Destroys the expression and frees its box.
@(private = "file")
engine_compiled_expr_handle_destroy :: proc(handle: ^mln_plugin.Compiled_Expr_Handle) {
	self := container_of(handle, Engine_Compiled_Expr, "compiled_expr_handle")
	allocator := self.allocator
	engine_compiled_expr_destroy(self)
	free(self, allocator)
}

// The `Engine_Compiled_Expr` that `handle` is the interface of; `ok` is false
// for another implementation's. The result borrows `handle`.
@(private = "file", require_results)
as_engine_compiled_expr :: proc(handle: ^mln_plugin.Compiled_Expr_Handle) -> (expr: ^Engine_Compiled_Expr, ok: bool) {
	if handle.vtable != &engine_compiled_expr_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Compiled_Expr, "compiled_expr_handle"), true
}

// A compiled value and the inputs it reads.
Compile_Property_Value_Result :: struct($T: typeid) {
	property:     mln_style.Property_Value(T), // Owned.
	dependencies: mln_style.Dependencies,
}

// Compiles the JSON text of a constant, a legacy function or an expression that
// reads no feature data into a property value. Returns memory from `allocator`;
// free its `property` with `mln_style.property_value_destroy`. The error lives
// in temp memory.
compile_property_value :: proc(
	$T: typeid,
	json_: string,
	functions: ^mln_style.Functions,
	allocator := context.allocator,
) -> (
	compiled: Compile_Property_Value_Result(T),
	err: mln_plugin.Error,
) {
	value, json_err := serde_json.from_str(json_, context.temp_allocator)
	if json_err != nil {
		return {}, mln_plugin.error_invalid_argumentf("invalid JSON: %s", serde_json.error_text(json_err))
	}
	convertible := mln_style.convertible_from_t(&value)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	prop, ok := mln_style.convert_property_value(
		T,
		&convertible,
		&error,
		mln_style.Parse_Options{interpolated = mln_style.value_converter_interpolated(T)},
		functions,
		allocator,
	)
	if !ok {
		return {}, mln_plugin.error_invalid_argument(error.message)
	}
	return {prop, mln_style.property_value_dependencies(&prop)}, nil
}

// The value of `prop` for `parameters`, or `fallback`, of which it takes
// ownership, where there is none. Returns memory from `allocator`.
@(require_results)
eval_property_value :: proc(
	prop: ^mln_style.Property_Value($T),
	parameters: ^mln_style.Property_Evaluation_Parameters,
	fallback: T,
	allocator := context.allocator,
) -> T {
	// No copy, and `fallback` isn't freed: the values that plugins compile own
	// nothing.
	#assert(T == f32 || T == mln_style.Color || T == [2]f32)
	switch &p in prop {
	case mln_style.Property_Value_Undefined:
		return fallback
	case T:
		return p
	case mln_style.Property_Expression(T):
		canonical, _ := &parameters.canonical.?
		cx := mln_style.Evaluation_Context {
			zoom         = parameters.z,
			global_state = &parameters.global_state.global_state_map if parameters.global_state != nil else nil,
			camera       = parameters.camera,
			canonical    = canonical,
		}
		return mln_style.property_expression_evaluate(&p, &cx, fallback, allocator)
	}
	return {}
}

@(private, require_results)
eval_compiled_f32 :: proc(
	expr: ^mln_plugin.Compiled_Expr(f32),
	parameters: ^mln_style.Property_Evaluation_Parameters,
	fallback: f32,
) -> f32 {
	if value := mln_plugin.compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	handle := mln_plugin.compiled_expr_handle(expr)
	if handle == nil {
		return fallback
	}
	compiled, ok := as_engine_compiled_expr(handle)
	if !ok {
		return fallback
	}
	prop, matches := &compiled.variant.(Engine_Compiled_Expr_F32)
	if !matches {
		return fallback
	}
	return eval_property_value(&prop.property, parameters, fallback)
}

@(private, require_results)
eval_compiled_color :: proc(
	expr: ^mln_plugin.Compiled_Expr(mln_plugin.Color),
	parameters: ^mln_style.Property_Evaluation_Parameters,
	fallback: mln_plugin.Color,
) -> mln_plugin.Color {
	if value := mln_plugin.compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	handle := mln_plugin.compiled_expr_handle(expr)
	if handle == nil {
		return fallback
	}
	compiled, ok := as_engine_compiled_expr(handle)
	if !ok {
		return fallback
	}
	prop, matches := &compiled.variant.(Engine_Compiled_Expr_Color)
	if !matches {
		return fallback
	}
	alpha := support.clamp_nan(fallback.a, 0.0, 1.0)
	color_fallback := mln_style.color_rgba(fallback.r, fallback.g, fallback.b, 0.0 if math.is_nan(alpha) else alpha)
	if math.is_nan(alpha) {
		// `color_rgba` asserts that alpha is no NaN, which a plugin can give.
		color_fallback.a = alpha
	}
	c_ := eval_property_value(&prop.property, parameters, color_fallback)
	rgba := mln_style.color_straight_rgba(c_)
	return {rgba[0], rgba[1], rgba[2], rgba[3]}
}

@(private, require_results)
eval_compiled_vec2 :: proc(
	expr: ^mln_plugin.Compiled_Expr([2]f32),
	parameters: ^mln_style.Property_Evaluation_Parameters,
	fallback: [2]f32,
) -> [2]f32 {
	if value := mln_plugin.compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	handle := mln_plugin.compiled_expr_handle(expr)
	if handle == nil {
		return fallback
	}
	compiled, ok := as_engine_compiled_expr(handle)
	if !ok {
		return fallback
	}
	prop, matches := &compiled.variant.(Engine_Compiled_Expr_Vec2)
	if !matches {
		return fallback
	}
	return eval_property_value(&prop.property, parameters, fallback)
}

// The expressions it compiles are from `context.allocator`, which must be
// thread-safe.
@(private = "file")
Engine_Expr_Compile_Cx :: struct {
	expr_compile_cx_backend: mln_plugin.Expr_Compile_Cx,
	functions:               ^mln_style.Functions, // Borrowed: valid until the member's parse returns.
	dependencies:            mln_style.Dependencies,
}

@(private = "file", rodata)
engine_expr_compile_cx_vtable := mln_plugin.Expr_Compile_Cx_VTable {
	compile_f32   = engine_expr_compile_cx_compile_f32,
	compile_color = engine_expr_compile_cx_compile_color,
	compile_vec2  = engine_expr_compile_cx_compile_vec2,
}

@(private = "file")
engine_expr_compile_cx_compile_f32 :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr(f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Expr_Compile_Cx, "expr_compile_cx_backend")
	compiled := compile_property_value(f32, json_, self.functions) or_return
	self.dependencies |= compiled.dependencies
	if value, ok := compiled.property.(f32); ok {
		return mln_plugin.compiled_expr_constant(value), nil
	}
	handle := engine_compiled_expr_create({variant = Engine_Compiled_Expr_F32{compiled.property}})
	return mln_plugin.compiled_expr_from_handle(f32, handle), nil
}

@(private = "file")
engine_expr_compile_cx_compile_color :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr(mln_plugin.Color),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Expr_Compile_Cx, "expr_compile_cx_backend")
	compiled := compile_property_value(mln_style.Color, json_, self.functions) or_return
	self.dependencies |= compiled.dependencies
	if value, ok := compiled.property.(mln_style.Color); ok {
		rgba := mln_style.color_straight_rgba(value)
		return mln_plugin.compiled_expr_constant(mln_plugin.Color{rgba[0], rgba[1], rgba[2], rgba[3]}), nil
	}
	handle := engine_compiled_expr_create({variant = Engine_Compiled_Expr_Color{compiled.property}})
	return mln_plugin.compiled_expr_from_handle(mln_plugin.Color, handle), nil
}

@(private = "file")
engine_expr_compile_cx_compile_vec2 :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr([2]f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Expr_Compile_Cx, "expr_compile_cx_backend")
	compiled := compile_property_value([2]f32, json_, self.functions) or_return
	self.dependencies |= compiled.dependencies
	if value, ok := compiled.property.([2]f32); ok {
		return mln_plugin.compiled_expr_constant(value), nil
	}
	handle := engine_compiled_expr_create({variant = Engine_Compiled_Expr_Vec2{compiled.property}})
	return mln_plugin.compiled_expr_from_handle([2]f32, handle), nil
}

// Style extension member adapter

// A plugin's style member, which the style's registry holds through its
// `erased_member`. Crosses threads.
@(private = "file")
Engine_Style_Member :: struct {
	using arc:     support.Arc,
	erased_member: mln_style.Erased_Member,
	name:          string, // Owned, from the header's allocator.
	place:         mln_style.Place,
	member:        support.Erased, // Owned.
	// `member`'s procs, called with `member.ptr`. Borrowed: valid while
	// `member` lives.
	table:         ^mln_plugin.Style_Member_Type(struct {}),
}

@(private = "file", rodata)
engine_style_member_vtable := mln_style.Erased_Member_VTable {
	name                    = engine_style_member_name,
	place                   = engine_style_member_place,
	parse                   = engine_style_member_parse,
	parse_with_dependencies = engine_style_member_parse_with_dependencies,
}

@(private = "file")
engine_style_member_destroy :: proc(self: ^Engine_Style_Member) {
	delete(self.name, self.arc.allocator)
	support.erased_destroy(&self.member)
}

// Borrowed: valid while `m` lives.
@(private = "file")
engine_style_member_name :: proc(m: ^mln_style.Erased_Member) -> string {
	return container_of(m, Engine_Style_Member, "erased_member").name
}

@(private = "file")
engine_style_member_place :: proc(m: ^mln_style.Erased_Member) -> mln_style.Place {
	return container_of(m, Engine_Style_Member, "erased_member").place
}

// A strong reference from `context.allocator`; the error lives in temp memory.
@(private = "file")
engine_style_member_parse :: proc(
	m: ^mln_style.Erased_Member,
	value: ^mln_style.Convertible,
	functions: ^mln_style.Functions,
) -> (
	parsed: ^support.Arc_Erased,
	err: Maybe(mln_style.Convertible_Error),
) {
	parsed, _, err = engine_style_member_parse_with_dependencies(m, value, functions)
	return parsed, err
}

// As `engine_style_member_parse`, with the inputs that the expressions the
// member compiled read.
@(private = "file")
engine_style_member_parse_with_dependencies :: proc(
	m: ^mln_style.Erased_Member,
	value: ^mln_style.Convertible,
	functions: ^mln_style.Functions,
) -> (
	parsed: ^support.Arc_Erased,
	dependencies: mln_style.Dependencies,
	err: Maybe(mln_style.Convertible_Error),
) {
	self := container_of(m, Engine_Style_Member, "erased_member")
	owned := mln_style.convertible_clone_value(value, context.temp_allocator)
	json_ := serde_json.to_string(mln_style.value_to_json(&owned, context.temp_allocator), context.temp_allocator)
	backend := Engine_Expr_Compile_Cx {
		expr_compile_cx_backend = {vtable = &engine_expr_compile_cx_vtable},
		functions = functions,
	}
	boxed, parse_err := self.table.parse(
		(^struct{})(self.member.ptr),
		json_,
		&backend.expr_compile_cx_backend,
		context.allocator,
	)
	if parse_err != nil {
		return nil, {}, mln_style.convertible_error_make(parse_err.message, context.temp_allocator)
	}
	return support.arc_erased_create(boxed), backend.dependencies, nil
}

// Adapts the style member `table` describes into an extension member: a strong
// reference from `allocator`; release it with
// `mln_style.erased_member_release`. Takes ownership of `member` on every path.
// Fails for a name that isn't an extension member's; the error lives in temp
// memory.
@(private)
build_member_plugin :: proc(
	member: support.Erased,
	table: ^mln_plugin.Style_Member_Type(struct {}),
	allocator := context.allocator,
) -> (
	erased: ^mln_style.Erased_Member,
	err: mln_plugin.Error,
) {
	member := member
	name := table.name
	if !mln_style.is_extension_member(name) {
		defer support.erased_destroy(&member)
		return nil, mln_plugin.error_invalid_argumentf(
			"extension member name '%s' must have the form `<namespace>:<name>`",
			name,
		)
	}
	place: mln_style.Place
	switch table.place((^struct{})(member.ptr)) {
	case .Root:
		place = .Root
	case .Layer:
		place = .Layer
	}
	self := support.arc_create(
		Engine_Style_Member{name = strings.clone(name, allocator), place = place, member = member, table = table},
		engine_style_member_destroy,
		allocator,
	)
	self.erased_member = {
		owner  = &self.arc,
		vtable = &engine_style_member_vtable,
	}
	return &self.erased_member, nil
}

// Style view

@(private = "file")
Engine_Style_View :: struct {
	style_view_backend: mln_plugin.Style_View,
	style:              ^mln_style.Style, // Borrowed: valid until the transform's plan returns.
}

@(private = "file", rodata)
engine_style_view_vtable := mln_plugin.Style_View_VTable {
	root_member_any    = engine_style_view_root_member_any,
	layer_count        = engine_style_view_layer_count,
	layer_id           = engine_style_view_layer_id,
	layer_type         = engine_style_view_layer_type,
	layer_source       = engine_style_view_layer_source,
	layer_source_layer = engine_style_view_layer_source_layer,
	layer_visible      = engine_style_view_layer_visible,
	layer_zoom_range   = engine_style_view_layer_zoom_range,
	layer_member_any   = engine_style_view_layer_member_any,
}

// The layer at `index`; nil out of range. Borrows the style.
@(private = "file", require_results)
engine_style_view_layer :: proc(backend: ^mln_plugin.Style_View, index: int) -> ^mln_style.Layer {
	self := container_of(backend, Engine_Style_View, "style_view_backend")
	layers := self.style.layers.layers[:]
	if index < 0 || index >= len(layers) {
		return nil
	}
	return &layers[index]
}

// A member's parsed value; `any{}` for nil. The result borrows `parsed`.
@(private, require_results)
borrow_parsed :: proc(parsed: ^support.Arc_Erased) -> any {
	if parsed == nil {
		return {}
	}
	return support.erased_lend(parsed.erased)
}

// The result borrows the style.
@(private = "file")
engine_style_view_root_member_any :: proc(backend: ^mln_plugin.Style_View, name: string) -> any {
	self := container_of(backend, Engine_Style_View, "style_view_backend")
	return borrow_parsed(mln_style.members_parsed(self.style.members, name))
}

@(private = "file")
engine_style_view_layer_count :: proc(backend: ^mln_plugin.Style_View) -> int {
	self := container_of(backend, Engine_Style_View, "style_view_backend")
	return mln_style.layer_list_len(self.style.layers)
}

// The result borrows the style.
@(private = "file")
engine_style_view_layer_id :: proc(backend: ^mln_plugin.Style_View, index: int) -> (id: string, ok: bool) {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return {}, false
	}
	return mln_style.layer_id(layer), true
}

// The result borrows the style.
@(private = "file")
engine_style_view_layer_type :: proc(backend: ^mln_plugin.Style_View, index: int) -> (layer_type: string, ok: bool) {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return {}, false
	}
	return mln_style.erased_layer_style_type_name(layer.style), true
}

// The result borrows the style.
@(private = "file")
engine_style_view_layer_source :: proc(backend: ^mln_plugin.Style_View, index: int) -> (source: string, ok: bool) {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return {}, false
	}
	source = mln_style.erased_layer_style_base(layer.style).source
	return source, source != ""
}

// The result borrows the style.
@(private = "file")
engine_style_view_layer_source_layer :: proc(
	backend: ^mln_plugin.Style_View,
	index: int,
) -> (
	source_layer: string,
	ok: bool,
) {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return {}, false
	}
	source_layer = mln_style.erased_layer_style_base(layer.style).source_layer
	return source_layer, source_layer != ""
}

@(private = "file")
engine_style_view_layer_visible :: proc(backend: ^mln_plugin.Style_View, index: int) -> bool {
	layer := engine_style_view_layer(backend, index)
	return layer != nil && mln_style.erased_layer_style_base(layer.style).visibility != .None
}

@(private = "file")
engine_style_view_layer_zoom_range :: proc(
	backend: ^mln_plugin.Style_View,
	index: int,
) -> (
	min_zoom: f32,
	max_zoom: f32,
	ok: bool,
) {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return 0, 0, false
	}
	base := mln_style.erased_layer_style_base(layer.style)
	return f32(base.min_zoom), f32(base.max_zoom), true
}

// The result borrows the style.
@(private = "file")
engine_style_view_layer_member_any :: proc(backend: ^mln_plugin.Style_View, index: int, name: string) -> any {
	layer := engine_style_view_layer(backend, index)
	if layer == nil {
		return {}
	}
	return borrow_parsed(mln_style.members_parsed(mln_style.layer_members(layer), name))
}

// Feature transform adapter

@(private = "file", require_results)
to_empty_aux_behavior :: proc(empty_aux: mln_plugin.Empty_Aux) -> Empty_Aux_Behavior {
	switch empty_aux {
	case .Pass_Through:
		return .Pass_Through
	case .Run:
		return .Run
	}
	return {}
}

@(private = "file", require_results)
to_feature_type :: proc(ft: mln_plugin.Feature_Type) -> mln_style.Feature_Type {
	switch ft {
	case .Unknown:
		return .Unknown
	case .Point:
		return .Point
	case .Line_String:
		return .Line_String
	case .Polygon:
		return .Polygon
	}
	return {}
}

@(private = "file")
Engine_Transform_Plan :: struct {
	transform_plan_backend: mln_plugin.Transform_Plan,
	plan:                   ^Transform_Planner, // Borrowed: valid until the transform's plan returns.
}

@(private = "file", rodata)
engine_transform_plan_vtable := mln_plugin.Transform_Plan_VTable {
	attach = engine_transform_plan_attach,
}

@(private = "file")
engine_transform_plan_attach :: proc(
	backend: ^mln_plugin.Transform_Plan,
	target_layer: string,
	aux: mln_plugin.Transform_Aux,
	config: []u8,
	empty_aux: mln_plugin.Empty_Aux,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Transform_Plan, "transform_plan_backend")
	aux_ref: Aux_Ref
	switch a in aux {
	case mln_plugin.Transform_Aux_None:
		aux_ref = Aux_Ref_None{}
	case string:
		aux_ref = a
	case mln_plugin.Transform_Aux_Source:
		aux_ref = Aux_Ref_Source {
			source       = a.source,
			source_layer = a.source_layer,
		}
	}
	transform_planner_attach(self.plan, target_layer, aux_ref, config, to_empty_aux_behavior(empty_aux))
	return nil
}

// `err` as an invalid argument, with its text; nil for nil. The error lives in
// temp memory.
@(private, require_results)
invalid_argument_from_style :: proc(err: mln_style.Error) -> mln_plugin.Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return mln_plugin.error_invalid_argument(strings.to_string(b))
}

@(private = "file")
Engine_Transform_Cx :: struct {
	feature_transform_cx_backend: mln_plugin.Feature_Transform_Cx,
	cx:                           ^Transform_Context, // Borrowed: valid until the transform returns.
}

@(private = "file", rodata)
engine_transform_cx_vtable := mln_plugin.Feature_Transform_Cx_VTable {
	tile_id           = engine_transform_cx_tile_id,
	zoom              = engine_transform_cx_zoom,
	config            = engine_transform_cx_config,
	feature_count     = engine_transform_cx_feature_count,
	load_feature      = engine_transform_cx_load_feature,
	feature_ring      = engine_transform_cx_feature_ring,
	aux_feature_count = engine_transform_cx_aux_feature_count,
	load_aux_feature  = engine_transform_cx_load_aux_feature,
	aux_feature_ring  = engine_transform_cx_aux_feature_ring,
}

@(private = "file")
engine_transform_cx_tile_id :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> mln_plugin.Tile_Id {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	id := self.cx.tile_id
	return mln_plugin.Tile_Id {
		overscaled_z = u32(id.overscaled_z),
		canonical_z = u32(id.canonical.z),
		canonical_x = id.canonical.x,
		canonical_y = id.canonical.y,
		wrap = i32(id.wrap),
	}
}

@(private = "file")
engine_transform_cx_zoom :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> f64 {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	return transform_context_zoom(self.cx)
}

// Borrowed: valid until the transform returns.
@(private = "file")
engine_transform_cx_config :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> []u8 {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	return self.cx.config
}

@(private = "file")
engine_transform_cx_feature_count :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	return transform_context_feature_count(self.cx)
}

// The id comes from `allocator`; the error lives in temp memory.
@(private = "file")
engine_transform_cx_load_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	meta, meta_err := transform_context_load_feature(self.cx, index, allocator)
	if meta_err != nil {
		return {}, invalid_argument_from_style(meta_err)
	}
	return mln_plugin.Transform_Feature_Info {
			feature_index = meta.feature_index,
			feature_type = from_feature_type(meta.feature_type),
			ring_count = meta.ring_count,
			id = from_identifier(meta.id, allocator),
			bounds = meta.bounds,
		},
		nil
}

// The ring lives in temp memory.
@(private = "file")
engine_transform_cx_feature_ring :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	points := transform_context_feature_ring(self.cx, ring_index) or_return
	return slice.clone(points, context.temp_allocator), true
}

@(private = "file")
engine_transform_cx_aux_feature_count :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	return transform_context_aux_feature_count(self.cx)
}

// The id comes from `allocator`; the error lives in temp memory.
@(private = "file")
engine_transform_cx_load_aux_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	meta, meta_err := transform_context_load_aux_feature(self.cx, index, allocator)
	if meta_err != nil {
		return {}, invalid_argument_from_style(meta_err)
	}
	return mln_plugin.Transform_Feature_Info {
			feature_index = meta.feature_index,
			feature_type = from_feature_type(meta.feature_type),
			ring_count = meta.ring_count,
			id = from_identifier(meta.id, allocator),
			bounds = meta.bounds,
		},
		nil
}

// The ring lives in temp memory.
@(private = "file")
engine_transform_cx_aux_feature_ring :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	self := container_of(backend, Engine_Transform_Cx, "feature_transform_cx_backend")
	points := transform_context_aux_feature_ring(self.cx, ring_index) or_return
	return slice.clone(points, context.temp_allocator), true
}

@(private = "file")
Engine_Transform_Builder :: struct {
	feature_transform_builder_backend: mln_plugin.Feature_Transform_Builder,
	out:                               ^Transform_Edits, // Borrowed: valid until the transform returns.
}

@(private = "file", rodata)
engine_transform_builder_vtable := mln_plugin.Feature_Transform_Builder_VTable {
	drop_feature     = engine_transform_builder_drop_feature,
	replace_geometry = engine_transform_builder_replace_geometry,
}

// The error lives in temp memory.
@(private = "file")
engine_transform_builder_drop_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Builder,
	index: int,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Transform_Builder, "feature_transform_builder_backend")
	return invalid_argument_from_style(transform_edits_drop_feature(self.out, index))
}

// Copies `rings`. The error lives in temp memory.
@(private = "file")
engine_transform_builder_replace_geometry :: proc(
	backend: ^mln_plugin.Feature_Transform_Builder,
	index: int,
	feature_type: mln_plugin.Feature_Type,
	rings: [][][2]i16,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Transform_Builder, "feature_transform_builder_backend")
	allocator := self.out.edits.allocator
	geom := make([dynamic]mln_style.Geometry_Coordinates, 0, len(rings), allocator)
	for ring in rings {
		append(&geom, slice.clone_to_dynamic(ring, allocator))
	}
	return invalid_argument_from_style(
		transform_edits_replace_geometry(
			self.out,
			index,
			to_feature_type(feature_type),
			mln_style.Tile_Feature_Geometry_Collection{rings = geom},
		),
	)
}

// A plugin's feature transform, which the registry holds through its
// `feature_transformer`. Crosses threads.
@(private = "file")
Engine_Feature_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	name:                string, // Owned, from the header's allocator.
	transform:           support.Erased, // Owned.
	// `transform`'s procs, called with `transform.ptr`. Borrowed: valid while
	// `transform` lives.
	table:               ^mln_plugin.Feature_Transform_Type(struct {}),
}

@(private = "file", rodata)
engine_feature_transform_vtable := Feature_Transformer_VTable {
	name      = engine_feature_transform_name,
	plan      = engine_feature_transform_plan,
	transform = engine_feature_transform_transform,
}

@(private = "file")
engine_feature_transform_destroy :: proc(self: ^Engine_Feature_Transform) {
	delete(self.name, self.arc.allocator)
	support.erased_destroy(&self.transform)
}

// Borrowed: valid while `transformer` lives.
@(private = "file")
engine_feature_transform_name :: proc(transformer: ^Feature_Transformer) -> string {
	return container_of(transformer, Engine_Feature_Transform, "feature_transformer").name
}

@(private = "file")
engine_feature_transform_plan :: proc(
	transformer: ^Feature_Transformer,
	style: ^mln_style.Style,
	plan: ^Transform_Planner,
) {
	self := container_of(transformer, Engine_Feature_Transform, "feature_transformer")
	style_backend := Engine_Style_View {
		style_view_backend = {vtable = &engine_style_view_vtable},
		style = style,
	}
	plan_backend := Engine_Transform_Plan {
		transform_plan_backend = {vtable = &engine_transform_plan_vtable},
		plan = plan,
	}
	self.table.plan(
		(^struct{})(self.transform.ptr),
		&style_backend.style_view_backend,
		&plan_backend.transform_plan_backend,
	)
}

// The error lives in temp memory.
@(private = "file")
engine_feature_transform_transform :: proc(
	transformer: ^Feature_Transformer,
	cx: ^Transform_Context,
	out: ^Transform_Edits,
) -> mln_style.Error {
	self := container_of(transformer, Engine_Feature_Transform, "feature_transformer")
	cx_backend := Engine_Transform_Cx {
		feature_transform_cx_backend = {vtable = &engine_transform_cx_vtable},
		cx = cx,
	}
	out_backend := Engine_Transform_Builder {
		feature_transform_builder_backend = {vtable = &engine_transform_builder_vtable},
		out = out,
	}
	err := self.table.transform(
		(^struct{})(self.transform.ptr),
		&cx_backend.feature_transform_cx_backend,
		&out_backend.feature_transform_builder_backend,
	)
	return mln_style.error_failed(err.message) if err != nil else nil
}

// Adapts the feature transform `table` describes into a `Feature_Transformer`:
// a strong reference from `allocator`; release it with
// `feature_transformer_release`. Takes ownership of `transform` on every path.
// Fails for an empty name; the error lives in temp memory.
@(private)
build_feature_transform_plugin :: proc(
	transform: support.Erased,
	table: ^mln_plugin.Feature_Transform_Type(struct {}),
	allocator := context.allocator,
) -> (
	transformer: ^Feature_Transformer,
	err: mln_plugin.Error,
) {
	transform := transform
	if table.name == "" {
		support.erased_destroy(&transform)
		return nil, mln_plugin.error_invalid_argument("feature transform name must not be empty")
	}
	self := support.arc_create(
		Engine_Feature_Transform{name = strings.clone(table.name, allocator), transform = transform, table = table},
		engine_feature_transform_destroy,
		allocator,
	)
	self.feature_transformer = {
		owner  = &self.arc,
		vtable = &engine_feature_transform_vtable,
	}
	return &self.feature_transformer, nil
}
