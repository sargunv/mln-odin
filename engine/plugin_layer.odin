package mln_engine

// Direct in-process `mln_plugin.Layer_Plugin_Type` host adapter built on
// `Dynamic_Layer_Type`.
//
// The SDK's registrar has erased the plugin, its instance and the instance's
// tile resources, so the adapters hold owned `support.Erased` boxes and the
// erased twins of the typed tables. Only `build_layer_type` is generic.

import "base:runtime"
import "core:strings"
import "core:time"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// The `Dynamic_Layer_Handler` and `Dynamic_Layer_Instance` adapters

// The instance of a layer whose plugin failed to make one: it draws nothing. A
// box, as every `Dynamic_Layer_Instance`.
@(private = "file")
Disabled_Layer_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	allocator:              runtime.Allocator, // the box's
}

@(private = "file", rodata)
disabled_layer_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate = disabled_layer_instance_evaluate,
	destroy  = disabled_layer_instance_destroy,
}

// A new box from `allocator`; free it with `dynamic_layer_instance_destroy`.
@(private = "file", require_results)
disabled_layer_instance_create :: proc(allocator := context.allocator) -> ^Dynamic_Layer_Instance {
	self := new(Disabled_Layer_Instance, allocator)
	self^ = {
		dynamic_layer_instance = {vtable = &disabled_layer_instance_vtable},
		allocator = allocator,
	}
	return &self.dynamic_layer_instance
}

// Frees the box.
@(private = "file")
disabled_layer_instance_destroy :: proc(self: ^Dynamic_Layer_Instance) {
	instance := container_of(self, Disabled_Layer_Instance, "dynamic_layer_instance")
	free(instance, instance.allocator)
}

@(private = "file")
disabled_layer_instance_evaluate :: proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	return EVALUATION_NONE
}

// A layer plugin, which the layer type holds through its
// `dynamic_layer_handler`. Crosses threads.
@(private = "file")
Plugin_Layer_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	name:                  string, // Owned, from the header's allocator.
	plugin:                support.Erased, // Owned.
	// `plugin`'s procs, called with `plugin.ptr`; for a nil one, this file
	// supplies what the plugin leaves out. Borrowed: valid while `plugin`
	// lives.
	table:                 ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
}

@(private = "file")
plugin_layer_handler_destroy :: proc(self: ^Plugin_Layer_Handler) {
	delete(self.name, self.arc.allocator)
	support.erased_destroy(&self.plugin)
}

// A plugin's instance for one layer, which the render layer holds through its
// `dynamic_layer_instance`. Render thread only.
@(private = "file")
Plugin_Layer_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	instance:               support.Erased, // Owned.
	// `instance`'s procs, called with `&self.instance`. Borrowed: valid while
	// `handler` lives.
	table:                  ^mln_plugin.Layer_Instance_Type(support.Erased, support.Erased),
	// Keeps `table`, which is in the plugin's box: a render layer gives up its
	// layer type before its instance.
	handler:                ^Dynamic_Layer_Handler, // Strong.
	allocator:              runtime.Allocator, // the box's
}

// A new box from `allocator`; free it with `dynamic_layer_instance_destroy`.
// Takes ownership of `instance`, and a reference of its own to `handler`.
@(private = "file", require_results)
plugin_layer_instance_create :: proc(
	instance: support.Erased,
	handler: ^Plugin_Layer_Handler,
	allocator := context.allocator,
) -> ^Dynamic_Layer_Instance {
	self := new(Plugin_Layer_Instance, allocator)
	self^ = {
		dynamic_layer_instance = {vtable = &plugin_layer_instance_vtable},
		instance = instance,
		table = handler.table.instance_type,
		handler = dynamic_layer_handler_retain(&handler.dynamic_layer_handler),
		allocator = allocator,
	}
	return &self.dynamic_layer_instance
}

@(private = "file", rodata)
plugin_layer_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = plugin_layer_handler_create_instance,
	tile_fade       = plugin_layer_handler_tile_fade,
	build_bucket    = plugin_layer_handler_build_bucket,
	decode_resource = plugin_layer_handler_decode_resource,
	query_radius    = plugin_layer_handler_query_radius,
}

// The plugin's instance, from `allocator`, or, with an error in the log, a
// `Disabled_Layer_Instance` where the plugin fails to make one.
@(private = "file")
plugin_layer_handler_create_instance :: proc(
	self: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	context.allocator = allocator // the plugin's box of the instance comes from it
	handler := container_of(self, Plugin_Layer_Handler, "dynamic_layer_handler")
	evaluated := engine_arc_evaluated_layer_make(support.arc_clone(values.evaluated))
	defer engine_evaluated_layer_destroy(&evaluated)
	instance, err := handler.table.create_instance((^struct{})(handler.plugin.ptr), &evaluated.evaluated_layer_backend)
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"plugin layer create_instance failed; disabling layer instance",
			{"layer_type", handler.name},
			{"error", plugin_error_text(err)},
		)
		return disabled_layer_instance_create(allocator)
	}
	return plugin_layer_instance_create(instance, handler, allocator)
}

@(private = "file")
plugin_layer_handler_tile_fade :: proc(
	self: ^Dynamic_Layer_Handler,
	layer: ^Dynamic_Evaluated_Layer,
) -> time.Duration {
	handler := container_of(self, Plugin_Layer_Handler, "dynamic_layer_handler")
	if handler.table.tile_fade_ns == nil {
		return 0
	}
	evaluated := engine_ref_evaluated_layer_make(layer)
	fade_ns := handler.table.tile_fade_ns((^struct{})(handler.plugin.ptr), &evaluated.evaluated_layer_backend)
	// A `time.Duration` holds 292 years, so a longer fade is cut to that.
	return time.Duration(min(fade_ns, u64(max(i64))))
}

// The bucket is the caller's, from `context.allocator`; the error lives in temp
// memory.
@(private = "file")
plugin_layer_handler_build_bucket :: proc(
	self: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	handler := container_of(self, Plugin_Layer_Handler, "dynamic_layer_handler")
	source_layer := dynamic_build_cx_source_layer(cx) or_return
	defer tile_layer_destroy(&source_layer)
	builder := engine_tile_geometry_builder_make()
	defer engine_tile_geometry_builder_destroy(&builder)
	build_err: mln_plugin.Error
	{
		build_cx := engine_tile_build_cx_make(cx, &source_layer)
		defer engine_tile_build_cx_destroy(&build_cx)
		if handler.table.build_tile_geometry != nil {
			build_err = handler.table.build_tile_geometry(
				(^struct{})(handler.plugin.ptr),
				&build_cx.tile_build_cx_backend,
				&builder.tile_geometry_builder_backend,
			)
		}
		delete(builder.bucket.draw_resources)
		builder.bucket.draw_resources = engine_tile_build_cx_take_draw_resources(&build_cx)
	}
	if build_err != nil {
		err = mln_style.error_failedf(
			"plugin layer '%s' build_tile_geometry failed: %s",
			handler.name,
			plugin_error_text(build_err),
		)
		return {}, false, err
	}
	if dynamic_bucket_is_empty(&builder.bucket) {
		return {}, false, nil
	}
	layer_binders_destroy(&builder.bucket.binders)
	builder.bucket.binders = dynamic_build_cx_take_binders(cx)
	bucket = builder.bucket
	builder.bucket = {}
	return bucket, true, nil
}

// The error lives in temp memory.
@(private = "file")
plugin_layer_handler_decode_resource :: proc(
	self: ^Dynamic_Layer_Handler,
	kind: u32,
	url: string,
	bytes_: []u8,
	out: ^Resource_Decode_Builder,
) -> mln_style.Error {
	handler := container_of(self, Plugin_Layer_Handler, "dynamic_layer_handler")
	cx_backend := engine_resource_decode_cx_make(kind, url, bytes_)
	out_backend := engine_resource_builder_make(out)
	err: mln_plugin.Error
	if handler.table.decode_resource != nil {
		err = handler.table.decode_resource(
			(^struct{})(handler.plugin.ptr),
			&cx_backend.resource_decode_cx_backend,
			&out_backend.resource_builder_backend,
		)
	} else {
		err = mln_plugin.error_unsupported("the layer type decodes no resources")
	}
	if err != nil {
		return mln_style.error_failedf(
			"plugin layer '%s' decode_resource failed: %s",
			handler.name,
			plugin_error_text(err),
		)
	}
	return nil
}

@(private = "file")
plugin_layer_handler_query_radius :: proc(
	self: ^Dynamic_Layer_Handler,
	bucket: ^Dynamic_Bucket,
	layer: ^Dynamic_Evaluated_Layer,
) -> f32 {
	handler := container_of(self, Plugin_Layer_Handler, "dynamic_layer_handler")
	if handler.table.query_radius == nil {
		return 0.0
	}
	geom := engine_tile_geometry_make(bucket)
	eval := engine_ref_evaluated_layer_make(layer)
	return handler.table.query_radius(
		(^struct{})(handler.plugin.ptr),
		&geom.tile_geometry_backend,
		&eval.evaluated_layer_backend,
	)
}

@(private = "file", rodata)
plugin_layer_instance_vtable := Dynamic_Layer_Instance_VTable {
	evaluate  = plugin_layer_instance_evaluate,
	update    = plugin_layer_instance_update,
	tile      = plugin_layer_instance_tile,
	prepare   = plugin_layer_instance_prepare,
	hit       = plugin_layer_instance_hit,
	hit_frame = plugin_layer_instance_hit_frame,
	destroy   = plugin_layer_instance_destroy,
}

// Destroys the plugin's instance, then gives up the handler and frees the box.
@(private = "file")
plugin_layer_instance_destroy :: proc(self: ^Dynamic_Layer_Instance) {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	support.erased_destroy(&instance.instance)
	dynamic_layer_handler_release(instance.handler)
	free(instance, instance.allocator)
}

@(private = "file")
plugin_layer_instance_evaluate :: proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	time_point := cx.parameters.now
	backend := engine_evaluate_cx_make(engine_ref_evaluated_layer_make(cx.evaluated), cx.parameters, time_point)
	res := instance.table.evaluate(&instance.instance, &backend.evaluate_cx_backend)
	return to_evaluation(res, time_point)
}

@(private = "file")
plugin_layer_instance_update :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Update_Cx,
	tiles: []Dynamic_Frame_Tile,
) {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	if instance.table.update == nil {
		return
	}
	ro := engine_update_cx_ro_make(
		engine_arc_evaluated_layer_make(support.arc_clone(cx.values.evaluated)),
		dynamic_update_cx_source_max_zoom(cx),
		engine_tiles_make(tiles),
	)
	defer engine_update_cx_ro_destroy(&ro)
	rw := engine_update_cx_rw_make(cx)
	api_cx := mln_plugin.Update_Cx {
		ro = &ro.update_cx_read_backend,
		rw = &rw.update_cx_backend,
	}
	instance.table.update(&instance.instance, &api_cx)
}

// The plugin's resources of the tile, or zero, with an error in the log where
// the plugin fails to make them. Takes ownership of `previous`, which the
// plugin may take from.
@(private = "file")
plugin_layer_instance_tile :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Tile_Cx,
	tile: ^Dynamic_Frame_Tile,
	previous: support.Erased,
) -> support.Erased {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	previous := previous
	defer support.erased_destroy(&previous)
	if instance.table.create_tile_resources == nil {
		return {}
	}
	evaluated := engine_arc_evaluated_layer_make(support.arc_clone(cx.values.evaluated))
	defer engine_evaluated_layer_destroy(&evaluated)
	frame := engine_frame_make(cx.frame)
	tile_backend := engine_tile_make(tile^)
	defer engine_tile_destroy(&tile_backend)
	projection_variant := from_projection_variant(cx.base.projection_variant)
	paint_resources := engine_paint_resources_make(cx.paint_resources)
	res := engine_resources_make(&cx.res)
	api_cx := mln_plugin.Tile_Cx {
		evaluated          = &evaluated.evaluated_layer_backend,
		projection_variant = projection_variant,
		frame              = &frame.frame_backend,
		tile               = &tile_backend.tile_backend,
		resources          = &res.resources_backend,
		paint_resources    = &paint_resources.paint_resources_backend,
	}
	// The instance's table casts `previous` back to the plugin's type.
	state, err := instance.table.create_tile_resources(
		&instance.instance,
		&api_cx,
		&previous if previous.ptr != nil else nil,
	)
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"plugin layer create_tile_resources failed",
			{"error", plugin_error_text(err)},
		)
		return {}
	}
	return state.? or_else {}
}

@(private = "file")
plugin_layer_instance_prepare :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	out: ^Draws,
) {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	if instance.table.prepare == nil {
		return
	}
	evaluated := engine_arc_evaluated_layer_make(support.arc_clone(cx.values.evaluated))
	defer engine_evaluated_layer_destroy(&evaluated)
	frame := engine_frame_make(cx.frame)
	projection_variant := from_projection_variant(cx.base.projection_variant)
	layer_id := mln_style.erased_layer_style_base(cx.base.style).id
	size, kind := dynamic_prepare_cx_destination_info(cx)
	ro := engine_prepare_cx_ro_make(
		engine_tiles_make(tiles),
		cx.picked,
		{width = size.width, height = size.height, channel_type = from_channel_type(kind)},
		cx.paint_resources,
		cx.images,
	)
	defer engine_prepare_cx_ro_destroy(&ro)
	rw := engine_prepare_cx_rw_make(
		cx.images,
		layer_id,
		cx.tiles,
		engine_resources_make(&cx.res),
		cx.targets,
		&cx.base.evaluation,
		cx.frame.time_point,
	)
	api_cx := mln_plugin.Prepare_Cx(support.Erased) {
		evaluated          = &evaluated.evaluated_layer_backend,
		frame              = &frame.frame_backend,
		projection_variant = projection_variant,
		ro                 = &ro.prepare_cx_read_backend,
		rw                 = &rw.prepare_cx_backend,
	}
	draws_backend := engine_draws_make(out)
	instance.table.prepare(&instance.instance, &api_cx, &draws_backend.draws_backend)
}

@(private = "file")
plugin_layer_instance_hit :: proc(
	self: ^Dynamic_Layer_Instance,
	values: ^Dynamic_Layer_Values,
	region: ^Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> Hit {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	if instance.table.hit == nil {
		return Hit_Miss{}
	}
	backend := engine_hit_cx_make(values, region, feature, geometry, feature_state)
	defer engine_hit_cx_destroy(&backend)
	switch h in instance.table.hit(&instance.instance, &backend.hit_cx_backend) {
	case mln_plugin.Hit_Miss:
		return Hit_Miss{}
	case mln_plugin.Hit_In_Place:
		return Hit_In_Place{}
	case f64:
		return h
	}
	return {}
}

@(private = "file")
plugin_layer_instance_hit_frame :: proc(
	self: ^Dynamic_Layer_Instance,
	query: ^Dynamic_Frame_Query,
	hits: ^[dynamic]Tile_Feature,
) {
	instance := container_of(self, Plugin_Layer_Instance, "dynamic_layer_instance")
	if instance.table.hit_frame == nil {
		return
	}
	ro := engine_frame_query_cx_ro_make(query)
	defer engine_frame_query_cx_ro_destroy(&ro)
	rw := engine_frame_query_cx_rw_make(hits)
	api_cx := mln_plugin.Frame_Query_Cx {
		ro = &ro.frame_query_cx_read_backend,
		rw = &rw.frame_query_cx_backend,
	}
	instance.table.hit_frame(&instance.instance, &api_cx)
}

// Validates and initializes the layer plugin that `table` describes into a
// reusable `Dynamic_Layer_Type`.
//
// Hosts that register the same plugin into multiple `Registry_Builder`s
// can build it once and pass clones of the returned type to
// `registry_builder_add_dynamic_layer_type`.
//
// Takes ownership of `plugin` on every path, and borrows `table` for as long as
// the type lives. The type is from `allocator`, which must be thread-safe; free
// it with `support.arc_release`. The error lives in temp memory.
//
// This erases the plugin as a registrar's
// `mln_plugin.plugin_registrar_add_layer_plugin` does, through a
// `Layer_Type_Registrar`, and builds it with `build_layer_plugin`.
build_layer_type :: proc(
	plugin: $P,
	table: ^mln_plugin.Layer_Plugin_Type(P, $I, $R),
	allocator := context.allocator,
) -> (
	layer_type: ^Dynamic_Layer_Type,
	err: mln_plugin.Error,
) {
	registrar := Layer_Type_Registrar {
		plugin_registrar = {vtable = &layer_type_registrar_vtable},
		allocator = allocator,
	}
	err = mln_plugin.plugin_registrar_add_layer_plugin(&registrar.plugin_registrar, plugin, table)
	return registrar.layer_type, err
}

// `build_layer_type` of a plugin that the SDK's registrar has erased, as
// `registry_builder_plugin_registrar_add_layer_plugin` gets it. Takes ownership
// of `plugin` on every path. The type is from `allocator`, which must be
// thread-safe; free it with `support.arc_release`. The error lives in temp
// memory.
@(private)
build_layer_plugin :: proc(
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	allocator := context.allocator,
) -> (
	layer_type: ^Dynamic_Layer_Type,
	err: mln_plugin.Error,
) {
	// What moves into the handler, which the type's build makes last.
	Handler_Env :: struct {
		plugin:    support.Erased, // Owned, until the handler has it.
		table:     ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
		allocator: runtime.Allocator,
	}
	env := Handler_Env{plugin, table, allocator}
	defer support.erased_destroy(&env.plugin)
	desc := table.desc((^struct{})(env.plugin.ptr))
	validated := validate_layer_desc(&desc, allocator) or_return
	if table.init != nil {
		if init_err := init_layer_plugin(env.plugin, table, allocator); init_err != nil {
			validated_layer_desc_destroy(&validated)
			return {}, init_err
		}
	}
	return validated_layer_desc_build(validated, proc(name: string, env: ^Handler_Env) -> ^Dynamic_Layer_Handler {
			handler := support.arc_create(
				Plugin_Layer_Handler {
					name = strings.clone(name, env.allocator),
					plugin = env.plugin,
					table = env.table,
				},
				plugin_layer_handler_destroy,
				env.allocator,
			)
			env.plugin = {}
			handler.dynamic_layer_handler = {
				owner  = &handler.arc,
				vtable = &plugin_layer_handler_vtable,
			}
			return &handler.dynamic_layer_handler
		}, &env, allocator)
}

// Runs the plugin's `init`, which `table` has. The programs that the plugin
// makes come from `allocator`.
@(private, require_results)
init_layer_plugin :: proc(
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	allocator: runtime.Allocator,
) -> mln_plugin.Error {
	context.allocator = allocator
	host_backend := Engine_Host {
		host_backend = {vtable = &engine_host_vtable},
	}
	return table.init((^struct{})(plugin.ptr), &host_backend.host_backend)
}

// The registrar that `build_layer_type` hands its plugin to: it builds the
// erased layer plugin that it gets and keeps the type. It takes no other plugin.
@(private = "file")
Layer_Type_Registrar :: struct {
	plugin_registrar: mln_plugin.Plugin_Registrar,
	layer_type:       ^Dynamic_Layer_Type, // Strong; `build_layer_type` moves it out.
	allocator:        runtime.Allocator, // the type's
}

@(private = "file", rodata)
layer_type_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_layer_plugin = layer_type_registrar_add_layer_plugin,
}

// Takes ownership of `plugin` on every path.
@(private = "file")
layer_type_registrar_add_layer_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Layer_Type_Registrar, "plugin_registrar")
	self.layer_type, err = build_layer_plugin(plugin, table, self.allocator)
	return err
}

// The text of a plugin's error, in temp memory.
@(private = "file", require_results)
plugin_error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}
