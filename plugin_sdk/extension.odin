package mln_plugin_sdk

// Used only in the generic `Style_Member_Type`, which a library check does
// not type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"

import "mln:support"

// Where a style extension member appears in style JSON.
Member_Place :: enum {
	// The style's root object.
	Root,
	// Any layer object in the style.
	Layer,
}

@(private = "file")
Compiled_Expr_Form :: union($T: typeid) #no_nil {
	T, // A constant.
	^Compiled_Expr_Handle, // Evaluated by the host. Owned.
}

// A compiled constant or camera/zoom/global-state expression for a style
// extension member.
//
// Built via `Expr_Compile_Cx` during `Style_Member_Type.parse` (or inline via
// `compiled_expr_constant`) and evaluated in `Evaluate_Cx`.
Compiled_Expr :: struct($T: typeid) {
	form:      Compiled_Expr_Form(T),
	// Drops a constant `T`; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
}

// Destroys the constant or the host's handle.
compiled_expr_destroy :: proc(expr: ^Compiled_Expr($T)) {
	switch &form in expr.form {
	case T:
		if expr.destroy_t != nil {
			expr.destroy_t(&form)
		}
	case ^Compiled_Expr_Handle:
		if form != nil {
			form->destroy()
		}
	}
	expr^ = {}
}

// Creates an inline constant expression that requires no host evaluation.
// Takes ownership of `value`; `destroy_t` (nil when `T` owns nothing) drops it.
@(require_results)
compiled_expr_constant :: proc(value: $T, destroy_t: proc(value: ^T) = nil) -> Compiled_Expr(T) {
	return {form = value, destroy_t = destroy_t}
}

// For hosts. Takes ownership of `handle`.
@(require_results)
compiled_expr_from_handle :: proc(
	$T: typeid,
	handle: ^Compiled_Expr_Handle,
	destroy_t: proc(value: ^T) = nil,
) -> Compiled_Expr(T) {
	return {form = handle, destroy_t = destroy_t}
}

// For hosts. The constant, or nil for a host expression. The result borrows
// `expr`.
@(require_results)
compiled_expr_constant_value :: proc(expr: ^Compiled_Expr($T)) -> ^T {
	value, _ := &expr.form.(T)
	return value
}

// For hosts. The host's handle, or nil for a constant. The result borrows
// `expr`.
@(require_results)
compiled_expr_handle :: proc(expr: ^Compiled_Expr($T)) -> ^Compiled_Expr_Handle {
	return expr.form.(^Compiled_Expr_Handle) or_else nil
}

// Host context passed to `Style_Member_Type.parse` for compiling embedded
// camera/zoom/global-state expressions. Never stored: valid until the callback
// it is passed to returns.
Expr_Compile_Cx :: struct {
	using vtable: ^Expr_Compile_Cx_VTable,
}

// Compiles a JSON number constant, legacy stops object, or
// camera/zoom/global-state expression into a `Compiled_Expr(f32)`.
//
// Data expressions (`["get", ...]`, feature-state, etc.) are rejected.
expr_compile_cx_compile_f32 :: proc(cx: ^Expr_Compile_Cx, json_: string) -> (expr: Compiled_Expr(f32), err: Error) {
	return cx->compile_f32(json_)
}

// Compiles a JSON color string, legacy stops object, or
// camera/zoom/global-state expression into a `Compiled_Expr(Color)`.
//
// Data expressions (`["get", ...]`, feature-state, etc.) are rejected.
expr_compile_cx_compile_color :: proc(
	cx: ^Expr_Compile_Cx,
	json_: string,
) -> (
	expr: Compiled_Expr(Color),
	err: Error,
) {
	return cx->compile_color(json_)
}

// Compiles a JSON 2-element number array, legacy stops object, or
// camera/zoom/global-state expression into a `Compiled_Expr([2]f32)`.
//
// Data expressions (`["get", ...]`, feature-state, etc.) are rejected.
expr_compile_cx_compile_vec2 :: proc(
	cx: ^Expr_Compile_Cx,
	json_: string,
) -> (
	expr: Compiled_Expr([2]f32),
	err: Error,
) {
	return cx->compile_vec2(json_)
}

// A namespaced style extension member (`<namespace>:<name>`) on the style root
// or on every layer.
//
// Implemented by a plugin over its own type `M`. Register it with
// `plugin_registrar_add_member_plugin`. Crosses threads.
Style_Member_Type :: struct($M: typeid) {
	// Namespaced JSON key, e.g. `"org.example:weight"`.
	// Borrowed: valid as long as the table.
	name:    string,
	// Whether this member appears on the style root or on any layer.
	place:   proc(member: ^M) -> Member_Place,
	// Parses and validates `json_` once when the style is loaded or edited.
	// The value comes from `allocator`; the caller frees it with
	// `support.erased_destroy`. Crosses threads.
	parse:   proc(
		member: ^M,
		json_: string,
		cx: ^Expr_Compile_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: support.Erased,
		err: Error,
	),
	// nil when `M` owns nothing.
	destroy: proc(member: ^M),
}

// Read-only view of a style for feature transforms. Never stored: valid until
// the callback it is passed to returns.
Style_View :: struct {
	using vtable: ^Style_View_VTable,
}

// Returns the parsed value of root extension member `name`, if set and of
// type `T`; else nil. The result borrows the style.
@(require_results)
style_view_root_member :: proc(view: ^Style_View, $T: typeid, name: string) -> ^T {
	value, _ := &view->root_member_any(name).(T)
	return value
}

// Returns the number of layers in the style.
@(require_results)
style_view_layer_count :: proc(view: ^Style_View) -> int {
	return view->layer_count()
}

// Returns the ID of the layer at `index`, if in range. Borrowed: valid while
// `view` is.
@(require_results)
style_view_layer_id :: proc(view: ^Style_View, index: int) -> (id: string, ok: bool) {
	return view->layer_id(index)
}

// Returns the style layer type name of the layer at `index` (e.g.
// `"fill-extrusion"`, `"org.maplibre.mlnrs.plugin.clip"`), if in range. Borrowed:
// valid while `view` is.
@(require_results)
style_view_layer_type :: proc(view: ^Style_View, index: int) -> (layer_type: string, ok: bool) {
	return view->layer_type(index)
}

// Returns the source ID of the layer at `index`, if in range and set.
// Borrowed: valid while `view` is.
@(require_results)
style_view_layer_source :: proc(view: ^Style_View, index: int) -> (source: string, ok: bool) {
	return view->layer_source(index)
}

// Returns the source-layer name of the layer at `index`, if in range and set.
// Borrowed: valid while `view` is.
@(require_results)
style_view_layer_source_layer :: proc(view: ^Style_View, index: int) -> (source_layer: string, ok: bool) {
	return view->layer_source_layer(index)
}

// Returns whether the layer at `index` has `visibility != "none"`.
@(require_results)
style_view_layer_visible :: proc(view: ^Style_View, index: int) -> bool {
	return view->layer_visible(index)
}

// Returns `(minzoom, maxzoom)` of the layer at `index`, if in range.
@(require_results)
style_view_layer_zoom_range :: proc(view: ^Style_View, index: int) -> (min_zoom: f32, max_zoom: f32, ok: bool) {
	return view->layer_zoom_range(index)
}

// Returns the parsed value of layer extension member `name` on layer `index`,
// if in range, set, and of type `T`; else nil. The result borrows the style.
@(require_results)
style_view_layer_member :: proc(view: ^Style_View, $T: typeid, index: int, name: string) -> ^T {
	value, _ := &view->layer_member_any(index, name).(T)
	return value
}

// Where plugins are registered: `mln_engine`'s `Registry_Builder` in the same
// process, `mln_plugin_c`'s `Plugin_Registrar` over the C plugin ABI. A plugin
// calls the `plugin_registrar_add_<x>` procs, which erase its types and call the
// host's slot.
Plugin_Registrar :: struct {
	using vtable: ^Plugin_Registrar_VTable,
}

// Every slot takes the erased form that `plugin_registrar_add_<x>` makes:
// `plugin` is the plugin boxed as an owned `support.Erased`, and `table` its
// typed table as the erased twin whose `P` is `struct{}`, called with
// `plugin.ptr`. A proc that is nil in the plugin's table is nil in the twin.
// A layer plugin's twin also erases the instance and tile resources types:
// each crosses as an owned `support.Erased` box from the calling host's
// `context.allocator`, freed with `support.erased_destroy` (which the twin's
// `destroy` and `destroy_tile_resources` are) and lent to a `Prepare_Cx` as
// `{ptr = resources.ptr, type = resources.type}`. `table` is valid while
// `plugin` lives. A slot takes ownership of `plugin` on every path: it
// destroys it with `support.erased_destroy` once it no longer needs it, also on
// an error, and never calls `table.destroy`, which that runs.
Plugin_Registrar_VTable :: struct {
	// nil: the host has no sprite plugins. An instance crosses in a box, as a
	// layer's does.
	add_sprite_plugin:            proc(
		registrar: ^Plugin_Registrar,
		plugin: support.Erased,
		table: ^Sprite_Plugin_Type(struct {}, support.Erased),
	) -> (
		err: Error,
	),
	add_layer_plugin:             proc(
		registrar: ^Plugin_Registrar,
		plugin: support.Erased,
		table: ^Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	) -> (
		err: Error,
	),
	add_expression_plugin:        proc(
		registrar: ^Plugin_Registrar,
		plugin: support.Erased,
		table: ^Expression_Plugin_Type(struct {}),
	) -> (
		err: Error,
	),
	add_projection_plugin:        proc(
		registrar: ^Plugin_Registrar,
		plugin: support.Erased,
		table: ^Projection_Plugin_Type(struct {}),
	) -> (
		err: Error,
	),
	add_member_plugin:            proc(
		registrar: ^Plugin_Registrar,
		member: support.Erased,
		table: ^Style_Member_Type(struct {}),
	) -> (
		err: Error,
	),
	add_feature_transform_plugin: proc(
		registrar: ^Plugin_Registrar,
		transform: support.Erased,
		table: ^Feature_Transform_Type(struct {}),
	) -> (
		err: Error,
	),
}

// The box `layer_plugin_erase` makes: a layer plugin and the erased twin of its
// table. A cast of the table would not do, as an instance and its tile
// resources cross in boxes.
@(private = "file")
Layer_Plugin_Box :: struct($P, $I, $R: typeid) {
	plugin:          P, // Owned. First: `support.Erased.ptr` points at it.
	table:           ^Layer_Plugin_Type(P, I, R), // Borrowed: valid while the plugin is registered.
	erased:          Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	erased_instance: Layer_Instance_Type(support.Erased, support.Erased),
}

// The box that `Layer_Plugin_Box.erased` hands an instance out in.
@(private = "file")
Layer_Instance_Box :: struct($I, $R: typeid) {
	instance: I, // Owned. First: `support.Erased.ptr` points at it.
	table:    ^Layer_Instance_Type(I, R), // Borrowed: valid while the plugin is registered.
}

// Boxes `plugin` in memory from `allocator`, with the erased twin of `table`,
// whose nil procs stay nil, as the host supplies their defaults. Takes
// ownership of `plugin`; free the result with `support.erased_destroy`.
@(private = "file")
@(require_results)
layer_plugin_erase :: proc(
	plugin: $P,
	table: ^Layer_Plugin_Type(P, $I, $R),
	allocator: runtime.Allocator,
) -> support.Erased {
	Erased_Type :: Layer_Plugin_Type(struct {}, support.Erased, support.Erased)
	Plugin_Box :: Layer_Plugin_Box(P, I, R)
	Instance_Box :: Layer_Instance_Box(I, R)
	#assert(offset_of(Plugin_Box, plugin) == 0)
	#assert(offset_of(Instance_Box, instance) == 0)
	#assert(size_of(Layer_Plugin_Type(P, I, R)) == size_of(Erased_Type))
	#assert(size_of(Prepare_Cx(R)) == size_of(Prepare_Cx(support.Erased)))

	destroy_plugin :: proc(box: ^Plugin_Box) {
		if box.table.destroy != nil {
			box.table.destroy(&box.plugin)
		}
	}
	destroy_instance :: proc(box: ^Instance_Box) {
		if box.table.destroy != nil {
			box.table.destroy(&box.instance)
		}
	}

	erased := support.erased_make(Plugin_Box{plugin = plugin, table = table}, destroy_plugin, allocator)
	erased.type = P // The plugin is the box's first field.
	box := (^Plugin_Box)(erased.ptr)

	// The procs that aren't replaced differ only in what `plugin` points at.
	box.erased = (^Erased_Type)(table)^
	box.erased.instance_type = &box.erased_instance
	// The instance's box comes from the calling host's `context.allocator`.
	box.erased.create_instance = proc(
		plugin: ^struct{},
		evaluated: ^Evaluated_Layer,
	) -> (
		instance: support.Erased,
		err: Error,
	) {
		self := (^Plugin_Box)(plugin)
		value := self.table.create_instance(&self.plugin, evaluated) or_return
		instance = support.erased_make(
			Instance_Box{instance = value, table = self.table.instance_type},
			destroy_instance,
		)
		instance.type = I // The instance is the box's first field.
		return instance, nil
	}

	from := table.instance_type
	to := &box.erased_instance
	to.evaluate = proc(instance: ^support.Erased, cx: ^Evaluate_Cx) -> Evaluation {
		self := (^Instance_Box)(instance.ptr)
		return self.table.evaluate(&self.instance, cx)
	}
	if from.update != nil {
		to.update = proc(instance: ^support.Erased, cx: ^Update_Cx) {
			self := (^Instance_Box)(instance.ptr)
			self.table.update(&self.instance, cx)
		}
	}
	if from.create_tile_resources != nil {
		// The resources' box comes from the calling host's `context.allocator`.
		to.create_tile_resources = proc(
			instance: ^support.Erased,
			cx: ^Tile_Cx,
			previous: ^support.Erased,
		) -> (
			resources: Maybe(support.Erased),
			err: Error,
		) {
			self := (^Instance_Box)(instance.ptr)
			previous_resources: ^R
			if previous != nil {
				previous_resources, _ = support.erased_get(previous^, R)
			}
			made := self.table.create_tile_resources(&self.instance, cx, previous_resources) or_return
			if value, ok := made.?; ok {
				return support.erased_make(value, self.table.destroy_tile_resources), nil
			}
			return nil, nil
		}
	}
	if from.prepare != nil {
		to.prepare = proc(instance: ^support.Erased, cx: ^Prepare_Cx(support.Erased), draws: ^Draws) {
			self := (^Instance_Box)(instance.ptr)
			// No field of a `Prepare_Cx(T)` depends on `T`: its procs downcast
			// the resources that the host lends.
			self.table.prepare(&self.instance, (^Prepare_Cx(R))(cx), draws)
		}
	}
	if from.hit != nil {
		to.hit = proc(instance: ^support.Erased, cx: ^Hit_Cx) -> Hit {
			self := (^Instance_Box)(instance.ptr)
			return self.table.hit(&self.instance, cx)
		}
	}
	if from.hit_frame != nil {
		to.hit_frame = proc(instance: ^support.Erased, cx: ^Frame_Query_Cx) {
			self := (^Instance_Box)(instance.ptr)
			self.table.hit_frame(&self.instance, cx)
		}
	}
	if from.lend != nil {
		to.lend = proc(instance: ^support.Erased, params: ^Lend_Parameters) {
			self := (^Instance_Box)(instance.ptr)
			self.table.lend(&self.instance, params)
		}
	}
	to.destroy = support.erased_destroy
	to.destroy_tile_resources = support.erased_destroy
	return erased
}

// Registers a custom layer plugin `P` described by `table`. Takes ownership of
// `plugin`, boxing it in `support.process_allocator()` memory for the host, and
// borrows `table` for as long as the host keeps the plugin.
plugin_registrar_add_layer_plugin :: proc(
	registrar: ^Plugin_Registrar,
	plugin: $P,
	table: ^Layer_Plugin_Type(P, $I, $R),
) -> (
	err: Error,
) {
	erased := layer_plugin_erase(plugin, table, support.process_allocator())
	box := (^Layer_Plugin_Box(P, I, R))(erased.ptr)
	return registrar->add_layer_plugin(erased, &box.erased)
}

// Registers a custom expression plugin `P` described by `table`. Takes
// ownership of `plugin`, boxing it in `support.process_allocator()` memory for
// the host, and borrows `table` for as long as the host keeps the plugin.
plugin_registrar_add_expression_plugin :: proc(
	registrar: ^Plugin_Registrar,
	plugin: $P,
	table: ^Expression_Plugin_Type(P),
) -> (
	err: Error,
) {
	erased := support.erased_make(plugin, table.destroy, support.process_allocator())
	return registrar->add_expression_plugin(erased, (^Expression_Plugin_Type(struct {}))(table))
}

// Registers a custom projection plugin `P` described by `table`. Takes
// ownership of `plugin`, boxing it in `support.process_allocator()` memory for
// the host, and borrows `table` for as long as the host keeps the plugin.
plugin_registrar_add_projection_plugin :: proc(
	registrar: ^Plugin_Registrar,
	plugin: $P,
	table: ^Projection_Plugin_Type(P),
) -> (
	err: Error,
) {
	erased := support.erased_make(plugin, table.destroy, support.process_allocator())
	return registrar->add_projection_plugin(erased, (^Projection_Plugin_Type(struct {}))(table))
}

// Registers a style extension member `M` described by `table`. Takes ownership
// of `member`, boxing it in `support.process_allocator()` memory for the host,
// and borrows `table` for as long as the host keeps the member.
plugin_registrar_add_member_plugin :: proc(
	registrar: ^Plugin_Registrar,
	member: $M,
	table: ^Style_Member_Type(M),
) -> (
	err: Error,
) {
	erased := support.erased_make(member, table.destroy, support.process_allocator())
	return registrar->add_member_plugin(erased, (^Style_Member_Type(struct {}))(table))
}

// Registers a tile-layout feature transform `T` described by `table`. Takes
// ownership of `transform`, boxing it in `support.process_allocator()` memory
// for the host, and borrows `table` for as long as the host keeps the transform.
plugin_registrar_add_feature_transform_plugin :: proc(
	registrar: ^Plugin_Registrar,
	transform: $T,
	table: ^Feature_Transform_Type(T),
) -> (
	err: Error,
) {
	erased := support.erased_make(transform, table.destroy, support.process_allocator())
	return registrar->add_feature_transform_plugin(erased, (^Feature_Transform_Type(struct {}))(table))
}
