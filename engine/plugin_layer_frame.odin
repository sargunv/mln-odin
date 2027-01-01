package mln_engine

// Plugin evaluate, view, frame, tile, update, and prepare context adapters.
//
// Each adapter embeds the SDK backend interface it implements, which its
// constructor sets, and is lent as a pointer to it, so it must not move while a
// plugin's hook runs. The vtables are private to this file, so other files make
// the adapters with the `engine_<x>_make` procs.
//
// The GPU handles that these adapters return to a plugin are boxes from
// `context.allocator`, which that of a loaded resource needs thread-safe. Every
// `mln_plugin.Error` lives in temp memory.

import "base:intrinsics"
import "base:runtime"
import "core:time"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// Evaluate, view, frame, tile and geometry backends

@(private)
Engine_Evaluate_Cx :: struct {
	evaluate_cx_backend: mln_plugin.Evaluate_Cx,
	evaluated:           Engine_Ref_Evaluated_Layer,
	parameters:          ^mln_style.Property_Evaluation_Parameters, // Borrowed: valid until the plugin's `evaluate` returns.
	time_point:          Maybe(time.Tick),
}

// Lend it as `&cx.evaluate_cx_backend`.
@(private, require_results)
engine_evaluate_cx_make :: proc(
	evaluated: Engine_Ref_Evaluated_Layer,
	parameters: ^mln_style.Property_Evaluation_Parameters,
	time_point: Maybe(time.Tick),
) -> Engine_Evaluate_Cx {
	return {
		evaluate_cx_backend = {vtable = &engine_evaluate_cx_vtable},
		evaluated = evaluated,
		parameters = parameters,
		time_point = time_point,
	}
}

@(private = "file", rodata)
engine_evaluate_cx_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated       = engine_evaluate_cx_evaluated,
	time_point_ns   = engine_evaluate_cx_time_point_ns,
	eval_expr_f32   = engine_evaluate_cx_eval_expr_f32,
	eval_expr_color = engine_evaluate_cx_eval_expr_color,
	eval_expr_vec2  = engine_evaluate_cx_eval_expr_vec2,
}

// The result borrows `backend`.
@(private = "file")
engine_evaluate_cx_evaluated :: proc(backend: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Engine_Evaluate_Cx, "evaluate_cx_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
engine_evaluate_cx_time_point_ns :: proc(backend: ^mln_plugin.Evaluate_Cx) -> (time_ns: i64, ok: bool) {
	self := container_of(backend, Engine_Evaluate_Cx, "evaluate_cx_backend")
	time_point := self.time_point.? or_return
	return mln_style.instant_to_ns(time_point), true
}

@(private = "file")
engine_evaluate_cx_eval_expr_f32 :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr(f32),
	fallback: f32,
) -> f32 {
	self := container_of(backend, Engine_Evaluate_Cx, "evaluate_cx_backend")
	return eval_compiled_f32(expr, self.parameters, fallback)
}

@(private = "file")
engine_evaluate_cx_eval_expr_color :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr(mln_plugin.Color),
	fallback: mln_plugin.Color,
) -> mln_plugin.Color {
	self := container_of(backend, Engine_Evaluate_Cx, "evaluate_cx_backend")
	return eval_compiled_color(expr, self.parameters, fallback)
}

@(private = "file")
engine_evaluate_cx_eval_expr_vec2 :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr([2]f32),
	fallback: [2]f32,
) -> [2]f32 {
	self := container_of(backend, Engine_Evaluate_Cx, "evaluate_cx_backend")
	return eval_compiled_vec2(expr, self.parameters, fallback)
}

// A `View` as a plugin sees it.
Engine_View :: struct {
	view_backend: mln_plugin.View,
	inner:        ^View, // Borrowed: valid until the plugin's hook returns.
}

// Borrows `inner`; lend it as `&view.view_backend`.
@(require_results)
engine_view_make :: proc(inner: ^View) -> Engine_View {
	return {view_backend = {vtable = &engine_view_vtable}, inner = inner}
}

@(private = "file", rodata)
engine_view_vtable := mln_plugin.View_VTable {
	info                            = engine_view_info,
	eye_world                       = engine_view_eye_world,
	world_from_lat_lng              = engine_view_world_from_lat_lng,
	lat_lng_near_center             = engine_view_lat_lng_near_center,
	ground_meters_per_world_unit_at = engine_view_ground_meters_per_world_unit_at,
	world_copies                    = engine_view_world_copies,
	project_tile_point              = engine_view_project_tile_point,
	map_aligned_scale_at            = engine_view_map_aligned_scale_at,
	globe_extrude_scale             = engine_view_globe_extrude_scale,
	tile_unit_translation           = engine_view_tile_unit_translation,
	tile_ground_frame               = engine_view_tile_ground_frame,
	height_meters_per_world_unit    = engine_view_height_meters_per_world_unit,
}

@(private = "file")
engine_view_info :: proc(backend: ^mln_plugin.View) -> mln_plugin.View_Info {
	v := container_of(backend, Engine_View, "view_backend").inner
	size := view_size(v)
	return {
		width = size.width,
		height = size.height,
		zoom = view_zoom(v),
		integer_zoom = view_integer_zoom(v),
		angle_rad = -view_bearing_rad(v),
		pitch_rad = view_pitch(v),
		camera_to_center_distance = view_camera_to_center_distance(v),
		is_globe = view_is_globe(v),
		world_wraps = mln_style.world_mapping_wraps(view_world(v)),
		center = from_lat_lng(view_center(v, .Unwrapped)),
		roll_rad = view_roll(v),
		fov_rad = view_fov(v),
	}
}

@(private = "file")
engine_view_eye_world :: proc(backend: ^mln_plugin.View) -> [3]f64 {
	return ([3]f64)(view_eye_position(container_of(backend, Engine_View, "view_backend").inner))
}

@(private = "file")
engine_view_world_from_lat_lng :: proc(
	backend: ^mln_plugin.View,
	lat_lng: mln_plugin.Lat_Lng,
) -> (
	x: f64,
	y: f64,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_View, "view_backend")
	ll := to_lat_lng(lat_lng) or_return
	p := mln_style.world_mapping_world_from_lat_lng(view_world(self.inner), &ll)
	return p.x, p.y, nil
}

@(private = "file")
engine_view_lat_lng_near_center :: proc(
	backend: ^mln_plugin.View,
	lat_lng: mln_plugin.Lat_Lng,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_View, "view_backend")
	ll := to_lat_lng(lat_lng) or_return
	return from_lat_lng(view_lat_lng_near_center(self.inner, &ll)), nil
}

// 0 for an invalid coordinate.
@(private = "file")
engine_view_ground_meters_per_world_unit_at :: proc(backend: ^mln_plugin.View, lat_lng: mln_plugin.Lat_Lng) -> f64 {
	self := container_of(backend, Engine_View, "view_backend")
	ll, err := to_lat_lng(lat_lng)
	if err != nil {
		return 0.0
	}
	return view_ground_meters_per_world_unit_at(self.inner, &ll)
}

// The copies the view shows: a plugin adds its own for what it draws past them.
// Returns memory from `allocator`.
@(private = "file")
engine_view_world_copies :: proc(
	backend: ^mln_plugin.View,
	allocator: runtime.Allocator,
) -> (
	copies: []i16,
	err: mln_plugin.Error,
) {
	return visible_world_copies(container_of(backend, Engine_View, "view_backend").inner, allocator)[:], nil
}

@(private = "file")
engine_view_project_tile_point :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> (
	point: mln_plugin.Projected_Point,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_View, "view_backend")
	tile := unwrapped_tile_id(tile_id) or_return
	projector := tile_projector_make(self.inner, tile)
	projected := tile_projector_project_as_drawn(&projector, &{x, y}, elevation_m)
	return {
			clip_x = projected.point.x,
			clip_y = projected.point.y,
			signed_distance_from_camera = projected.signed_distance_from_camera,
			occluded = projected.occluded,
		},
		nil
}

// 1 for an invalid tile.
@(private = "file")
engine_view_map_aligned_scale_at :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
) -> f64 {
	self := container_of(backend, Engine_View, "view_backend")
	tile, err := unwrapped_tile_id(tile_id)
	if err != nil {
		return 1.0
	}
	projector := tile_projector_make(self.inner, tile)
	return tile_projector_map_aligned_scale_at(&projector, &{x, y})
}

// 0 for an invalid tile.
@(private = "file")
engine_view_globe_extrude_scale :: proc(backend: ^mln_plugin.View, tile_id: mln_plugin.Tile_Id) -> f32 {
	self := container_of(backend, Engine_View, "view_backend")
	tile, err := unwrapped_tile_id(tile_id)
	if err != nil {
		return 0.0
	}
	return globe_extrude_scale(self.inner, tile)
}

@(private = "file")
engine_view_tile_unit_translation :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
) -> (
	translation: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_View, "view_backend")
	tile := unwrapped_tile_id(tile_id) or_return
	return render_tile_tile_unit_translation(tile, translate, to_translate_anchor(anchor), self.inner), nil
}

@(private = "file")
engine_view_tile_ground_frame :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
) -> (
	frame: Maybe(mln_plugin.Ground_Frame),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_View, "view_backend")
	tile := unwrapped_tile_id(tile_id) or_return
	ground_frame, ok := mln_style.world_mapping_tile_ground_frame(view_world(self.inner), &tile.canonical, {x, y})
	if ok {
		return to_ground_frame(ground_frame), nil
	}
	return nil, nil
}

@(private = "file")
engine_view_height_meters_per_world_unit :: proc(backend: ^mln_plugin.View) -> f64 {
	self := container_of(backend, Engine_View, "view_backend")
	center := view_center(self.inner, .Unwrapped)
	return mln_style.world_mapping_height_meters_per_world_unit(view_world(self.inner), &center)
}

@(private)
Engine_Frame :: struct {
	frame_backend: mln_plugin.Frame,
	inner:         ^Layer_Frame, // Borrowed: valid until the plugin's hook returns.
	view:          Engine_View,
}

// Lend it as `&frame.frame_backend`.
@(private, require_results)
engine_frame_make :: proc(inner: ^Layer_Frame) -> Engine_Frame {
	return {frame_backend = {vtable = &engine_frame_vtable}, inner = inner, view = engine_view_make(inner.view)}
}

@(private = "file", rodata)
engine_frame_vtable := mln_plugin.Frame_VTable {
	info                       = engine_frame_info,
	view                       = engine_frame_view,
	light                      = engine_frame_light,
	tile_projection            = engine_frame_tile_projection,
	camera_relative_projection = engine_frame_camera_relative_projection,
	ground_height              = engine_frame_ground_height,
	ground_depth_texture       = engine_frame_ground_depth_texture,
	shadow_frame               = engine_frame_shadow_frame,
	shadow_map_texture         = engine_frame_shadow_map_texture,
	shadow_caster_projection   = engine_frame_shadow_caster_projection,
	shadow_tile_receiver       = engine_frame_shadow_tile_receiver,
	collision_shape_count      = engine_frame_collision_shape_count,
	collision_shape            = engine_frame_collision_shape,
	ground_token               = engine_frame_ground_token,
}

@(private = "file")
engine_frame_info :: proc(backend: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
	f := container_of(backend, Engine_Frame, "frame_backend").inner
	size := f.renderable_size
	time_point_ns: Maybe(i64)
	if time_point, ok := f.time_point.?; ok {
		time_point_ns = mln_style.instant_to_ns(time_point)
	}
	return {
		width = size.width,
		height = size.height,
		pixel_ratio = f.pixel_ratio,
		pixel_scale = f.transform_params.pixel_scale,
		pixels_to_gl_units = f.pixels_to_gl_units,
		camera_moving = f.camera_moving,
		terrain = f.terrain,
		composites_with_frame_depth = f.composites_with_frame_depth,
		drape_lit = layer_frame_drape_lit(f),
		has_ground = f.ground != nil,
		time_point_ns = time_point_ns,
		placement_fade = f.placement_fade,
	}
}

// The result borrows `backend`.
@(private = "file")
engine_frame_view :: proc(backend: ^mln_plugin.Frame) -> ^mln_plugin.View {
	self := container_of(backend, Engine_Frame, "frame_backend")
	return &self.view.view_backend
}

@(private = "file")
engine_frame_light :: proc(backend: ^mln_plugin.Frame) -> mln_plugin.Light_Info {
	frame := container_of(backend, Engine_Frame, "frame_backend")
	light := frame.inner.light
	anchor := mln_plugin.Light_Anchor.Map
	position := mln_style.position_cartesian(mln_style.evaluated_uniform(&light.position))
	switch mln_style.evaluated_uniform(&light.anchor) {
	case .Map:
	case .Viewport:
		anchor = .Viewport
	case .Planet:
		position = light_position(light, frame.view.inner)
	}
	ambient: Maybe(mln_plugin.Ambient_Light)
	if color, intensity, ok := mln_style.light_properties_ambient(light); ok {
		ambient = mln_plugin.Ambient_Light {
			color     = from_color(color),
			intensity = intensity,
		}
	}
	return {
		anchor = anchor,
		position = position,
		color = from_color(mln_style.evaluated_uniform(&light.color)),
		intensity = mln_style.evaluated_uniform(&light.intensity),
		ambient = ambient,
	}
}

@(private = "file")
engine_frame_tile_projection :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Frame, "frame_backend")
	tile := unwrapped_tile_id(tile_id) or_return
	tf := to_tile_transform(transform)
	ubo := tile_projection_ubo_with_depth(tile, self.inner, tf, transform.volume_depth, f64(transform.depth_setback))
	return from_projection_ubo(ubo), nil
}

@(private = "file")
engine_frame_camera_relative_projection :: proc(
	backend: ^mln_plugin.Frame,
	origin_world: [3]f64,
	volume_depth: bool,
) -> [16]f32 {
	self := container_of(backend, Engine_Frame, "frame_backend")
	return camera_relative_projection(self.inner, origin_world, volume_depth)
}

// 0 without a ground, or for an invalid tile.
@(private = "file")
engine_frame_ground_height :: proc(backend: ^mln_plugin.Frame, tile_id: mln_plugin.Tile_Id, x: f32, y: f32) -> f32 {
	self := container_of(backend, Engine_Frame, "frame_backend")
	ground := self.inner.ground
	if ground == nil {
		return 0.0
	}
	tile, err := unwrapped_tile_id(tile_id)
	if err != nil {
		return 0.0
	}
	tile_ground := frame_ground_tile(ground, tile)
	return tile_ground_height(&tile_ground, {x, y})
}

// A new handle; free it with `mln_plugin.texture_destroy`.
@(private = "file")
engine_frame_ground_depth_texture :: proc(backend: ^mln_plugin.Frame) -> ^mln_plugin.Texture {
	self := container_of(backend, Engine_Frame, "frame_backend")
	ground := self.inner.ground
	depth := frame_ground_depth(ground) if ground != nil else nil
	if depth == nil {
		return nil
	}
	return engine_texture_create(store_shared_clone(depth))
}

@(private = "file")
engine_frame_shadow_frame :: proc(
	backend: ^mln_plugin.Frame,
) -> (
	params: mln_plugin.Shadow_Params,
	receiver: mln_plugin.Shadow_Frame_Receiver,
	ok: bool,
) {
	shadow := container_of(backend, Engine_Frame, "frame_backend").inner.shadow
	if shadow == nil {
		return {}, {}, false
	}
	p := shadow.fit.params
	frame_rx := shadow.fit.frame_receiver
	params = {
		intensity        = p.intensity,
		ground_darkening = p.ground_darkening,
		depth_bias       = p.depth_bias,
		penumbra         = p.penumbra,
		texel_size       = p.texel_size,
	}
	return params, {flat_z = frame_rx.flat_z, globe_rows = frame_rx.globe_rows}, true
}

// A new handle; free it with `mln_plugin.texture_destroy`. Fails, as the next two
// do, where shadows are not active.
@(private = "file")
engine_frame_shadow_map_texture :: proc(
	backend: ^mln_plugin.Frame,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	shadow := active_shadow(backend) or_return
	return engine_texture_create(store_shared_clone(&shadow.map_)), nil
}

@(private = "file")
engine_frame_shadow_caster_projection :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	shadow := active_shadow(backend) or_return
	tile := unwrapped_tile_id(tile_id) or_return
	return from_projection_ubo(frame_shadow_caster_projection(shadow, tile, to_tile_transform(transform))), nil
}

@(private = "file")
engine_frame_shadow_tile_receiver :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	receiver: mln_plugin.Shadow_Tile_Receiver,
	err: mln_plugin.Error,
) {
	shadow := active_shadow(backend) or_return
	tile := unwrapped_tile_id(tile_id) or_return
	rx := frame_shadow_tile_receiver(shadow, tile, to_tile_transform(transform))
	return {flat = rx.flat, globe = rx.globe}, nil
}

@(private = "file")
engine_frame_collision_shape_count :: proc(backend: ^mln_plugin.Frame) -> int {
	return len(container_of(backend, Engine_Frame, "frame_backend").inner.collision_shapes)
}

@(private = "file")
engine_frame_collision_shape :: proc(
	backend: ^mln_plugin.Frame,
	index: int,
) -> (
	shape: mln_plugin.Collision_Shape,
	ok: bool,
) {
	shapes := container_of(backend, Engine_Frame, "frame_backend").inner.collision_shapes
	if index < 0 || index >= len(shapes) {
		return {}, false
	}
	return from_tested_shape(shapes[index]), true
}

// A strong `^Frame_Ground`, which the erasure releases, in a box from
// `allocator`; zero without a ground.
@(private = "file")
engine_frame_ground_token :: proc(backend: ^mln_plugin.Frame, allocator: runtime.Allocator) -> support.Erased {
	ground := container_of(backend, Engine_Frame, "frame_backend").inner.ground
	if ground == nil {
		return {}
	}
	return support.erased_make(support.arc_clone(ground), proc(g: ^^Frame_Ground) {support.arc_release(g^)}, allocator)
}

@(private = "file", require_results)
to_tile_transform :: proc(transform: mln_plugin.Tile_Transform) -> Tile_Transform {
	matrix_: Tile_Matrix
	switch transform.matrix_ {
	case .Main:
		matrix_ = .Main
	case .Near_Clipped:
		matrix_ = .Near_Clipped
	case .Pixel_Aligned:
		matrix_ = .Pixel_Aligned
	}
	return {
		translate = transform.translate,
		anchor = to_translate_anchor(transform.translate_anchor),
		matrix_ = matrix_,
	}
}

// `tested` as a plugin reads it.
@(private, require_results)
from_tested_shape :: proc(tested: Tested_Shape) -> mln_plugin.Collision_Shape {
	kind: mln_plugin.Collision_Shape_Kind
	switch shape in tested.shape {
	case Grid_Aabb:
		kind = mln_plugin.Collision_Shape_Kind_Box {
			min = shape.min,
			max = shape.max,
		}
	case Shape_Circle:
		kind = mln_plugin.Collision_Shape_Kind_Circle {
			center = shape.center,
			radius = shape.radius,
		}
	}
	return {kind = kind, placed = tested.placed}
}

@(private)
Engine_Tile_Geometry :: struct {
	tile_geometry_backend: mln_plugin.Tile_Geometry,
	inner:                 ^Dynamic_Bucket, // Borrowed: valid until the plugin's hook returns.
}

// Lend it as `&geometry.tile_geometry_backend`.
@(private, require_results)
engine_tile_geometry_make :: proc(inner: ^Dynamic_Bucket) -> Engine_Tile_Geometry {
	return {tile_geometry_backend = {vtable = &engine_tile_geometry_vtable}, inner = inner}
}

@(private = "file", rodata)
engine_tile_geometry_vtable := mln_plugin.Tile_Geometry_VTable {
	vertex_stream_count             = engine_tile_geometry_vertex_stream_count,
	vertex_count                    = engine_tile_geometry_vertex_count,
	vertex_stride                   = engine_tile_geometry_vertex_stride,
	index_stream_count              = engine_tile_geometry_index_stream_count,
	index_count                     = engine_tile_geometry_index_count,
	draw_ranges                     = engine_tile_geometry_draw_ranges,
	metadata                        = engine_tile_geometry_metadata,
	max_elevation                   = engine_tile_geometry_max_elevation,
	binder_interpolation_factor     = engine_tile_geometry_binder_interpolation_factor,
	binder_map_interpolation_factor = engine_tile_geometry_binder_map_interpolation_factor,
	binder_statistics_max_f32       = engine_tile_geometry_binder_statistics_max_f32,
}

@(private = "file")
engine_tile_geometry_vertex_stream_count :: proc(backend: ^mln_plugin.Tile_Geometry) -> int {
	return len(container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner.vertices)
}

@(private = "file")
engine_tile_geometry_vertex_count :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	stream: mln_plugin.Vertex_Stream_Id,
) -> int {
	stream_ := vertex_stream(container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner, stream)
	return stream_.vertex_count if stream_ != nil else 0
}

@(private = "file")
engine_tile_geometry_vertex_stride :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	stream: mln_plugin.Vertex_Stream_Id,
) -> u32 {
	stream_ := vertex_stream(container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner, stream)
	return stream_.stride if stream_ != nil else 0
}

@(private = "file")
engine_tile_geometry_index_stream_count :: proc(backend: ^mln_plugin.Tile_Geometry) -> int {
	return len(container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner.indexes)
}

@(private = "file")
engine_tile_geometry_index_count :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	stream: mln_plugin.Index_Stream_Id,
) -> int {
	indexes := index_stream(container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner, stream)
	return geometry_list_len(indexes) if indexes != nil else 0
}

// In temp memory.
@(private = "file")
engine_tile_geometry_draw_ranges :: proc(backend: ^mln_plugin.Tile_Geometry) -> []mln_plugin.Draw_Range {
	self := container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend")
	ranges := make([]mln_plugin.Draw_Range, len(self.inner.ranges), context.temp_allocator)
	for range, i in self.inner.ranges {
		ranges[i] = from_draw_range(range)
	}
	return ranges
}

// The result borrows `backend`.
@(private = "file")
engine_tile_geometry_metadata :: proc(backend: ^mln_plugin.Tile_Geometry) -> []u8 {
	return container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner.metadata[:]
}

@(private = "file")
engine_tile_geometry_max_elevation :: proc(backend: ^mln_plugin.Tile_Geometry) -> f32 {
	return container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend").inner.max_elevation
}

// 0, as the next, for a slot or layer the bucket has no binder of.
@(private = "file")
engine_tile_geometry_binder_interpolation_factor :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
) -> f32 {
	self := container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend")
	slot, ok := support.try_int_cast(u16, paint_slot)
	if !ok {
		return 0.0
	}
	b := layer_binders_get(&self.inner.binders, layer_id)
	return dynamic_paint_binders_interpolation_factor(b, slot, zoom) if b != nil else 0.0
}

@(private = "file")
engine_tile_geometry_binder_map_interpolation_factor :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	key: string,
	zoom: f32,
) -> f32 {
	self := container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend")
	slot, ok := support.try_int_cast(u16, paint_slot)
	if !ok {
		return 0.0
	}
	b := layer_binders_get(&self.inner.binders, layer_id)
	return dynamic_paint_binders_map_interpolation_factor(b, slot, key, zoom) if b != nil else 0.0
}

@(private = "file")
engine_tile_geometry_binder_statistics_max_f32 :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
) -> (
	value: f32,
	ok: bool,
) {
	self := container_of(backend, Engine_Tile_Geometry, "tile_geometry_backend")
	slot := support.try_int_cast(u16, paint_slot) or_return
	binder := layer_binders_get(&self.inner.binders, layer_id)
	if binder == nil {
		return {}, false
	}
	return dynamic_paint_binders_statistics_max_f32(binder, slot).?
}

// A frame's tile lent to a plugin. It must not move once lent, as it caches the
// vertices it uploads. Free it with `engine_tile_destroy`.
@(private)
Engine_Tile :: struct {
	tile_backend:   mln_plugin.Tile,
	inner:          Dynamic_Frame_Tile,
	bucket:         Maybe(Engine_Tile_Geometry),
	paint_vertices: Paint_Vertex_Cache, // Owned.
}

// Lend it, once in place, as `&tile.tile_backend`.
@(private, require_results)
engine_tile_make :: proc(inner: Dynamic_Frame_Tile) -> Engine_Tile {
	inner := inner
	bucket: Maybe(Engine_Tile_Geometry)
	if geometry, ok := inner.data.(Dynamic_Tile_Data_Geometry); ok {
		bucket = engine_tile_geometry_make(geometry.bucket)
	}
	return {tile_backend = {vtable = &engine_tile_vtable}, inner = inner, bucket = bucket}
}

@(private)
engine_tile_destroy :: proc(self: ^Engine_Tile) {
	paint_vertex_cache_destroy(&self.paint_vertices)
	self^ = {}
}

@(private = "file", rodata)
engine_tile_vtable := mln_plugin.Tile_VTable {
	id                         = engine_tile_id,
	draw_id                    = engine_tile_draw_id,
	shadow_only                = engine_tile_shadow_only,
	render_passes              = engine_tile_render_passes,
	has_data_for_pass          = engine_tile_has_data_for_pass,
	geometry                   = engine_tile_geometry,
	geometry_vertices          = engine_tile_geometry_vertices,
	geometry_indexes           = engine_tile_geometry_indexes,
	paint_attributes           = engine_tile_paint_attributes,
	paint_attributes_with_keys = engine_tile_paint_attributes_with_keys,
	raster_info                = engine_tile_raster_info,
	resource                   = engine_tile_resource,
	placement_version          = engine_tile_placement_version,
	placement_states           = engine_tile_placement_states,
}

@(private = "file")
engine_tile_id :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
	return from_overscaled_tile_id(dynamic_frame_tile_id(&container_of(backend, Engine_Tile, "tile_backend").inner))
}

@(private = "file")
engine_tile_draw_id :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
	self := container_of(backend, Engine_Tile, "tile_backend")
	return from_overscaled_tile_id(dynamic_frame_tile_draw_id(&self.inner))
}

@(private = "file")
engine_tile_shadow_only :: proc(backend: ^mln_plugin.Tile) -> bool {
	return container_of(backend, Engine_Tile, "tile_backend").inner.tile.shadow_only
}

@(private = "file")
engine_tile_render_passes :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Render_Passes {
	self := container_of(backend, Engine_Tile, "tile_backend")
	return from_passes(dynamic_frame_tile_render_passes(&self.inner))
}

@(private = "file")
engine_tile_has_data_for_pass :: proc(backend: ^mln_plugin.Tile, pass: mln_plugin.Render_Pass) -> bool {
	self := container_of(backend, Engine_Tile, "tile_backend")
	return dynamic_frame_tile_has_data_for_pass(&self.inner, to_pass(pass))
}

// The result borrows `backend`.
@(private = "file")
engine_tile_geometry :: proc(backend: ^mln_plugin.Tile) -> ^mln_plugin.Tile_Geometry {
	self := container_of(backend, Engine_Tile, "tile_backend")
	if b, ok := &self.bucket.?; ok {
		return &b.tile_geometry_backend
	}
	return nil
}

// A new handle; free it with `mln_plugin.vertex_buffer_destroy`.
@(private = "file")
engine_tile_geometry_vertices :: proc(
	backend: ^mln_plugin.Tile,
	stream: mln_plugin.Vertex_Stream_Id,
) -> ^mln_plugin.Vertex_Buffer {
	self := container_of(backend, Engine_Tile, "tile_backend")
	data, laid := &self.inner.data.(Dynamic_Tile_Data_Geometry)
	if !laid {
		return nil
	}
	stream_ := vertex_stream(data.bucket, stream)
	if stream_ == nil {
		return nil
	}
	buf, ok := bucket_vertices(data.geometry, &stream_.bytes)
	if !ok {
		return nil
	}
	return engine_vertex_buffer_create(buf)
}

// A new handle; free it with `mln_plugin.index_buffer_destroy`.
@(private = "file")
engine_tile_geometry_indexes :: proc(
	backend: ^mln_plugin.Tile,
	stream: mln_plugin.Index_Stream_Id,
) -> ^mln_plugin.Index_Buffer {
	self := container_of(backend, Engine_Tile, "tile_backend")
	data, laid := &self.inner.data.(Dynamic_Tile_Data_Geometry)
	if !laid {
		return nil
	}
	indexes := index_stream(data.bucket, stream)
	if indexes == nil {
		return nil
	}
	buf, ok := bucket_indexes(data.geometry, indexes)
	if !ok {
		return nil
	}
	return engine_index_buffer_create(buf)
}

// Free the result with `mln_plugin.paint_attributes_destroy`.
@(private = "file")
engine_tile_paint_attributes :: proc(
	backend: ^mln_plugin.Tile,
	res: ^mln_plugin.Resources,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> ^mln_plugin.Paint_Attributes {
	return engine_tile_paint_attributes_with_keys(backend, res, evaluated, nil)
}

// nil where `evaluated` is another host's, or doesn't own its layer. Free the
// result with `mln_plugin.paint_attributes_destroy`.
@(private = "file")
engine_tile_paint_attributes_with_keys :: proc(
	backend: ^mln_plugin.Tile,
	res: ^mln_plugin.Resources,
	evaluated: ^mln_plugin.Evaluated_Layer,
	keys: []mln_plugin.Tile_Paint_Attributes_With_Keys_Key,
) -> ^mln_plugin.Paint_Attributes {
	self := container_of(backend, Engine_Tile, "tile_backend")
	data, laid := &self.inner.data.(Dynamic_Tile_Data_Geometry)
	if !laid {
		return nil
	}
	host_layer := mln_plugin.evaluated_layer_as_any(evaluated)
	eval, ok := &host_layer.(Engine_Arc_Evaluated_Layer)
	if !ok {
		return nil
	}
	binders := layer_binders_get(&data.bucket.binders, eval.inner.style.id)
	if binders == nil {
		return nil
	}
	Resolve_Env :: struct {
		paint_vertices: ^Paint_Vertex_Cache,
		geometry:       ^Bucket_Geometry,
		res:            ^mln_plugin.Resources,
	}
	resolve :: proc(
		buffer: ^Interleaved_Vertex_Buffer,
		depends_on_feature_state: bool,
		env: ^Resolve_Env,
	) -> (
		vertices: Vertex_Buffer,
		ok: bool,
	) {
		return paint_vertex_cache_resolve(
			env.paint_vertices,
			env.geometry,
			buffer,
			depends_on_feature_state,
			upload_paint_vertices,
			env.res,
		)
	}
	env := Resolve_Env{&self.paint_vertices, data.geometry, res}
	binder_keys := make([]Dynamic_Paint_Binders_Paint_With_Keys_Key, len(keys), context.temp_allocator)
	for key, i in keys {
		binder_keys[i] = {key.paint_slot, key.key}
	}
	paint := dynamic_paint_binders_paint_with_keys(
		binders,
		eval.inner.style.layer_type,
		&eval.inner.paint,
		binder_keys,
		resolve,
		&env,
	)
	return engine_paint_attributes_create(paint)
}

// Its pixels are borrowed: valid until the frame ends. A plugin layer's source
// decodes its tiles to texels (`Source_Info.raster_pixels`).
@(private = "file")
engine_tile_raster_info :: proc(backend: ^mln_plugin.Tile) -> (info: mln_plugin.Raster_Tile_Info, ok: bool) {
	self := container_of(backend, Engine_Tile, "tile_backend")
	raster := self.inner.data.(Raster_Tile) or_return
	img := raster_tile_pixels(raster)
	if img == nil {
		return {}, false
	}
	h := support.hasher_make()
	support.hasher_write_u64(&h, u64(raster_tile_id(raster)))
	return mln_plugin.Raster_Tile_Info {
			image_id = support.hasher_finish(&h),
			width = img.size.width,
			height = img.size.height,
			pixels = img.data[:],
		},
		true
}

// Free the result with `mln_plugin.loaded_resource_destroy`.
@(private = "file")
engine_tile_resource :: proc(backend: ^mln_plugin.Tile, index: int) -> ^mln_plugin.Loaded_Resource {
	self := container_of(backend, Engine_Tile, "tile_backend")
	data, ok := &self.inner.data.(Dynamic_Tile_Data_Geometry)
	return loaded_resource_of(held_resources_get(&data.bucket.held, index)) if ok else nil
}

@(private = "file")
engine_tile_placement_version :: proc(backend: ^mln_plugin.Tile) -> u64 {
	return container_of(backend, Engine_Tile, "tile_backend").inner.placement_version
}

// In temp memory.
@(private = "file")
engine_tile_placement_states :: proc(backend: ^mln_plugin.Tile) -> []mln_plugin.Placement_Item_State {
	states := container_of(backend, Engine_Tile, "tile_backend").inner.placement_states
	if len(states) == 0 {
		return nil
	}
	items := make([]mln_plugin.Placement_Item_State, len(states), context.temp_allocator)
	for s, i in states {
		items[i] = {
			opacity = s.opacity,
			placed  = s.placed,
		}
	}
	return items
}

// Update, prepare and draws backends

// Free it with `engine_update_cx_ro_destroy`.
@(private)
Engine_Update_Cx_Ro :: struct {
	update_cx_read_backend: mln_plugin.Update_Cx_Read_Backend,
	evaluated:              Engine_Arc_Evaluated_Layer, // Owned.
	source_max_zoom:        Maybe(u8),
	tiles:                  [dynamic]Engine_Tile, // Owned.
}

// The `ro` of an `mln_plugin.Update_Cx`, as `&ro.update_cx_read_backend`. Takes
// ownership of `evaluated` and `tiles`.
@(private, require_results)
engine_update_cx_ro_make :: proc(
	evaluated: Engine_Arc_Evaluated_Layer,
	source_max_zoom: Maybe(u8),
	tiles: [dynamic]Engine_Tile,
) -> Engine_Update_Cx_Ro {
	return {
		update_cx_read_backend = {vtable = &engine_update_cx_ro_vtable},
		evaluated = evaluated,
		source_max_zoom = source_max_zoom,
		tiles = tiles,
	}
}

@(private)
engine_update_cx_ro_destroy :: proc(self: ^Engine_Update_Cx_Ro) {
	engine_evaluated_layer_destroy(&self.evaluated)
	engine_tiles_destroy(&self.tiles)
	self^ = {}
}

@(private = "file", rodata)
engine_update_cx_ro_vtable := mln_plugin.Update_Cx_Read_Backend_VTable {
	evaluated       = engine_update_cx_ro_evaluated,
	source_max_zoom = engine_update_cx_ro_source_max_zoom,
	tile_count      = engine_update_cx_ro_tile_count,
	tile            = engine_update_cx_ro_tile,
}

// The result borrows `backend`.
@(private = "file")
engine_update_cx_ro_evaluated :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Engine_Update_Cx_Ro, "update_cx_read_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
engine_update_cx_ro_source_max_zoom :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> (zoom: u8, ok: bool) {
	return container_of(backend, Engine_Update_Cx_Ro, "update_cx_read_backend").source_max_zoom.?
}

@(private = "file")
engine_update_cx_ro_tile_count :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> int {
	return len(container_of(backend, Engine_Update_Cx_Ro, "update_cx_read_backend").tiles)
}

// The result borrows `backend`.
@(private = "file")
engine_update_cx_ro_tile :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
	return tile_at(container_of(backend, Engine_Update_Cx_Ro, "update_cx_read_backend").tiles[:], index)
}

@(private)
Engine_Update_Cx_Rw :: struct {
	update_cx_backend: mln_plugin.Update_Cx_Backend,
	cx:                ^Dynamic_Update_Cx, // Borrowed: valid until the plugin's `update` returns.
}

// The `rw` of an `mln_plugin.Update_Cx`, as `&rw.update_cx_backend`.
@(private, require_results)
engine_update_cx_rw_make :: proc(cx: ^Dynamic_Update_Cx) -> Engine_Update_Cx_Rw {
	return {update_cx_backend = {vtable = &engine_update_cx_rw_vtable}, cx = cx}
}

@(private = "file", rodata)
engine_update_cx_rw_vtable := mln_plugin.Update_Cx_Backend_VTable {
	pick_tiles           = engine_update_cx_rw_pick_tiles,
	set_elevation_bounds = engine_update_cx_rw_set_elevation_bounds,
}

// Fails, picking none, for an invalid tile.
@(private = "file")
engine_update_cx_rw_pick_tiles :: proc(
	backend: ^mln_plugin.Update_Cx_Backend,
	tiles: []mln_plugin.Tile_Id,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Update_Cx_Rw, "update_cx_backend")
	parsed := make([]Overscaled_Tile_ID, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		parsed[i] = overscaled_tile_id(tile) or_return
	}
	dynamic_update_cx_pick_tiles(self.cx, parsed)
	return nil
}

@(private = "file")
engine_update_cx_rw_set_elevation_bounds :: proc(
	backend: ^mln_plugin.Update_Cx_Backend,
	min_elevation: f32,
	max_elevation: f32,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Update_Cx_Rw, "update_cx_backend")
	dynamic_update_cx_set_elevation_bounds(self.cx, min_elevation, max_elevation)
	return nil
}

// Free it with `engine_prepare_cx_ro_destroy`.
@(private)
Engine_Prepare_Cx_Ro :: struct {
	prepare_cx_read_backend: mln_plugin.Prepare_Cx_Read_Backend,
	tiles:                   [dynamic]Engine_Tile, // Owned.
	picked:                  []Overscaled_Tile_ID, // Borrowed: valid until the plugin's `prepare` returns.
	destination:             mln_plugin.Shared_Target_Info,
	paint_resources:         ^Paint_Resources, // Borrowed: valid until the plugin's `prepare` returns.
	cx:                      ^Dynamic_Prepare_Cx, // Borrowed: valid until the plugin's `prepare` returns.
}

// The `ro` of an `mln_plugin.Prepare_Cx`, as `&ro.prepare_cx_read_backend`.
// Takes ownership of `tiles`.
@(private, require_results)
engine_prepare_cx_ro_make :: proc(
	tiles: [dynamic]Engine_Tile,
	picked: []Overscaled_Tile_ID,
	destination: mln_plugin.Shared_Target_Info,
	paint_resources: ^Paint_Resources,
	cx: ^Dynamic_Prepare_Cx,
) -> Engine_Prepare_Cx_Ro {
	return {
		prepare_cx_read_backend = {vtable = &engine_prepare_cx_ro_vtable},
		tiles = tiles,
		picked = picked,
		destination = destination,
		paint_resources = paint_resources,
		cx = cx,
	}
}

@(private)
engine_prepare_cx_ro_destroy :: proc(self: ^Engine_Prepare_Cx_Ro) {
	engine_tiles_destroy(&self.tiles)
	self^ = {}
}

@(private = "file", rodata)
engine_prepare_cx_ro_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	paint_resources_backend = {paint_resource = engine_prepare_cx_ro_paint_resource},
	tile_count = engine_prepare_cx_ro_tile_count,
	tile = engine_prepare_cx_ro_tile,
	picked_tiles = engine_prepare_cx_ro_picked_tiles,
	destination_info = engine_prepare_cx_ro_destination_info,
	style_image_version = engine_prepare_cx_ro_style_image_version,
	style_image_info = engine_prepare_cx_ro_style_image_info,
	style_image_pixels = engine_prepare_cx_ro_style_image_pixels,
}

// `backend` is what the context's `mln_plugin.Prepare_Cx_Read_Backend` starts
// with. Free the result with `mln_plugin.loaded_resource_destroy`.
@(private = "file")
engine_prepare_cx_ro_paint_resource :: proc(
	backend: ^mln_plugin.Paint_Resources_Backend,
	paint_slot: u32,
) -> ^mln_plugin.Loaded_Resource {
	self := container_of(
		(^mln_plugin.Prepare_Cx_Read_Backend)(backend),
		Engine_Prepare_Cx_Ro,
		"prepare_cx_read_backend",
	)
	resources := engine_paint_resources_make(self.paint_resources)
	return mln_plugin.paint_resources_backend_paint_resource(&resources.paint_resources_backend, paint_slot)
}

@(private = "file")
engine_prepare_cx_ro_tile_count :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
	return len(container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend").tiles)
}

// The result borrows `backend`.
@(private = "file")
engine_prepare_cx_ro_tile :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
	return tile_at(container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend").tiles[:], index)
}

// Returns memory from `allocator`.
@(private = "file")
engine_prepare_cx_ro_picked_tiles :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
	allocator: runtime.Allocator,
) -> []mln_plugin.Tile_Id {
	self := container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend")
	picked := make([]mln_plugin.Tile_Id, len(self.picked), allocator)
	for id, i in self.picked {
		picked[i] = from_overscaled_tile_id(id)
	}
	return picked
}

@(private = "file")
engine_prepare_cx_ro_destination_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
) -> mln_plugin.Shared_Target_Info {
	return container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend").destination
}

@(private = "file")
engine_prepare_cx_ro_style_image_version :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend) -> u64 {
	return container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend").cx.style_image_version
}

@(private = "file")
engine_prepare_cx_ro_style_image_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
	name: string,
) -> (
	info: mln_plugin.Style_Image_Info,
	ok: bool,
) {
	self := container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend")
	dynamic_prepare_cx_record_image(self.cx, name)
	img := image_store_image(self.cx.images, name)
	if img == nil {
		return {}, false
	}
	size := mln_style.style_image_size(img)
	return mln_plugin.Style_Image_Info {
			width = size.width,
			height = size.height,
			pixel_ratio = img.pixel_ratio,
			sdf = img.sdf,
		},
		true
}

// Borrowed: valid until the plugin's `prepare` returns. nil for an unknown
// image, never for one without pixels.
@(private = "file")
engine_prepare_cx_ro_style_image_pixels :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend, name: string) -> []u8 {
	self := container_of(backend, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend")
	dynamic_prepare_cx_record_image(self.cx, name)
	img := image_store_image(self.cx.images, name)
	if img == nil {
		return nil
	}
	pixels := mln_style.style_image_pixels(img)
	if pixels == nil {
		return nil
	}
	return some_bytes(pixels.data[:])
}

// Stack-built; its pointers are borrowed: valid until the plugin's `prepare`
// returns.
@(private)
Engine_Prepare_Cx_Rw :: struct {
	prepare_cx_backend: mln_plugin.Prepare_Cx_Backend,
	cx:                 ^Dynamic_Prepare_Cx,
	layer_id:           string,
	// The layer's values of its tiles.
	tiles:              ^Tile_Map(support.Erased),
	res:                Engine_Resources,
	targets:            ^Shared_Targets, // Nil for none.
	evaluation:         ^Evaluation,
	time_point:         Maybe(time.Tick),
}

// The `rw` of an `mln_plugin.Prepare_Cx`, as `&rw.prepare_cx_backend`.
@(private, require_results)
engine_prepare_cx_rw_make :: proc(
	cx: ^Dynamic_Prepare_Cx,
	layer_id: string,
	tiles: ^Tile_Map(support.Erased),
	res: Engine_Resources,
	targets: ^Shared_Targets,
	evaluation: ^Evaluation,
	time_point: Maybe(time.Tick),
) -> Engine_Prepare_Cx_Rw {
	return {
		prepare_cx_backend = {vtable = &engine_prepare_cx_rw_vtable},
		cx = cx,
		layer_id = layer_id,
		tiles = tiles,
		res = res,
		targets = targets,
		evaluation = evaluation,
		time_point = time_point,
	}
}

@(private = "file", rodata)
engine_prepare_cx_rw_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources                    = engine_prepare_cx_rw_resources,
	tile_resources               = engine_prepare_cx_rw_tile_resources,
	tile_resources_and_allocator = engine_prepare_cx_rw_tile_resources_and_allocator,
	take_tile_changes            = engine_prepare_cx_rw_take_tile_changes,
	style_image_texture          = engine_prepare_cx_rw_style_image_texture,
	read_shared_target           = engine_prepare_cx_rw_read_shared_target,
	shared_target_info           = engine_prepare_cx_rw_shared_target_info,
	request_repaint              = engine_prepare_cx_rw_request_repaint,
	request_repaint_after_ns     = engine_prepare_cx_rw_request_repaint_after_ns,
}

// The result borrows `backend`.
@(private = "file")
engine_prepare_cx_rw_resources :: proc(backend: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	return &self.res.resources_backend
}

// The tile's value; `any{}` for an invalid tile or one without a value.
@(private = "file")
engine_prepare_cx_rw_tile_resources :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> (
	tile_resources: any,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	id, id_err := overscaled_tile_id(tile_id)
	if id_err != nil {
		return {}, nil
	}
	held := tile_map_find(self.tiles, id)
	if held == nil {
		return {}, nil
	}
	return support.erased_lend(held^), nil
}

// As `engine_prepare_cx_rw_tile_resources`, with the resources, which borrow
// `backend`.
@(private = "file")
engine_prepare_cx_rw_tile_resources_and_allocator :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> (
	tile_resources: any,
	resources: ^mln_plugin.Resources,
	err: mln_plugin.Error,
) {
	tile := engine_prepare_cx_rw_tile_resources(backend, tile_id) or_return
	return tile, engine_prepare_cx_rw_resources(backend), nil
}

// No changes for an invalid tile, or one the layer has no entry of.
@(private = "file")
engine_prepare_cx_rw_take_tile_changes :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> mln_plugin.Tile_Changes {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	changes: mln_plugin.Tile_Changes
	id, err := overscaled_tile_id(tile_id)
	if err != nil {
		return changes
	}
	entry, ok := tile_map_entry(self.tiles, id)
	if !ok {
		return changes
	}
	c_ := tile_entry_take_changes(&entry)
	if c_.paint {
		changes += {.Paint}
	}
	if c_.opacity {
		changes += {.Opacity}
	}
	if c_.dynamic_ {
		changes += {.Dynamic}
	}
	if c_.sort {
		changes += {.Sort}
	}
	return changes
}

// A new handle; free it with `mln_plugin.texture_destroy`.
@(private = "file")
engine_prepare_cx_rw_style_image_texture :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> ^mln_plugin.Texture {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	inner, ok := dynamic_prepare_cx_style_image_texture(self.cx, name)
	if !ok {
		return nil
	}
	return engine_texture_create(inner)
}

// A new handle; free it with `mln_plugin.texture_destroy`.
@(private = "file")
engine_prepare_cx_rw_read_shared_target :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> ^mln_plugin.Texture {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	if self.targets == nil {
		return nil
	}
	tex, ok := shared_targets_read(self.targets, self.layer_id, name)
	if !ok {
		return nil
	}
	return engine_texture_create(tex)
}

@(private = "file")
engine_prepare_cx_rw_shared_target_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> (
	info: mln_plugin.Shared_Target_Info,
	ok: bool,
) {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	if self.targets == nil {
		return {}, false
	}
	size, kind := shared_targets_info(self.targets, name) or_return
	return mln_plugin.Shared_Target_Info {
			width = size.width,
			height = size.height,
			channel_type = from_channel_type(kind),
		},
		true
}

@(private = "file")
engine_prepare_cx_rw_request_repaint :: proc(backend: ^mln_plugin.Prepare_Cx_Backend) {
	container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend").evaluation.repaint = Repaint_Now{}
}

@(private = "file")
engine_prepare_cx_rw_request_repaint_after_ns :: proc(backend: ^mln_plugin.Prepare_Cx_Backend, delay_ns: u64) {
	self := container_of(backend, Engine_Prepare_Cx_Rw, "prepare_cx_backend")
	if delay_ns == 0 {
		self.evaluation.repaint = Repaint_Now{}
		return
	}
	now, ok := self.time_point.?
	if !ok {
		return
	}
	// A delay that the tick can't count is as good as the last tick: a deadline
	// that never comes.
	at := Repaint_At{intrinsics.saturating_add(now._nsec, i64(min(delay_ns, u64(max(i64)))))}
	self.evaluation.repaint = repaint_merge(self.evaluation.repaint, at)
}

// The group of a target that another host made, which takes no draws.
@(private)
Invalid_Target_Group :: struct {
	draw_group_backend: mln_plugin.Draw_Group,
}

@(private = "file", rodata)
invalid_target_group_vtable := mln_plugin.Draw_Group_VTable {
	push          = invalid_target_group_push,
	push_at       = invalid_target_group_push_at,
	set_block     = invalid_target_group_set_block,
	set_composite = invalid_target_group_set_composite,
}

@(private = "file")
invalid_target_group_push :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argument(INVALID_TARGET)
}

@(private = "file")
invalid_target_group_push_at :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	tile_id: mln_plugin.Tile_Id,
	projection: ^mln_plugin.Projection_Ubo,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argument(INVALID_TARGET)
}

@(private = "file")
invalid_target_group_set_block :: proc(
	backend: ^mln_plugin.Draw_Group,
	program: ^mln_plugin.Program,
	buffer_name: string,
	bytes_: []u8,
) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argument(INVALID_TARGET)
}

@(private = "file")
invalid_target_group_set_composite :: proc(
	backend: ^mln_plugin.Draw_Group,
	composite: mln_plugin.Composite,
) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argument(INVALID_TARGET)
}

// Stack-built; it must not move while a plugin draws with it.
@(private)
Engine_Draws :: struct {
	draws_backend: mln_plugin.Draws,
	inner:         ^Draws, // Borrowed: valid until the plugin's `prepare` returns.
	invalid:       Invalid_Target_Group,
	// The groups last lent.
	main:          Group_Draw_Group_Backend,
	shadow:        Group_Draw_Group_Backend,
	target:        Group_Draw_Group_Backend,
}

// Lend it as `&draws.draws_backend`.
@(private, require_results)
engine_draws_make :: proc(inner: ^Draws) -> Engine_Draws {
	return {
		draws_backend = {vtable = &engine_draws_vtable},
		inner = inner,
		invalid = {draw_group_backend = {vtable = &invalid_target_group_vtable}},
	}
}

@(private = "file", rodata)
engine_draws_vtable := mln_plugin.Draws_VTable {
	main   = engine_draws_main,
	shadow = engine_draws_shadow,
	target = engine_draws_target,
	lend   = engine_draws_lend,
}

// The result borrows `backend`.
@(private = "file")
engine_draws_main :: proc(backend: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Engine_Draws, "draws_backend")
	return lend_group(&self.main, &self.inner.main)
}

// The result borrows `backend`.
@(private = "file")
engine_draws_shadow :: proc(backend: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Engine_Draws, "draws_backend")
	return lend_group(&self.shadow, draws_shadow(self.inner))
}

// The group of the draws into `target`, or one that refuses every draw for a target
// that another host made. Borrows `backend`: valid until the next call.
@(private = "file")
engine_draws_target :: proc(backend: ^mln_plugin.Draws, target: ^mln_plugin.Target) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Engine_Draws, "draws_backend")
	inner, err := downcast_target(target)
	if err != nil {
		return &self.invalid.draw_group_backend
	}
	return lend_group(&self.target, draws_target(self.inner, inner))
}

// Unsupported: raw GPU lending requires the C Plugin ABI host.
@(private = "file")
engine_draws_lend :: proc(backend: ^mln_plugin.Draws, at: mln_plugin.Lend_At) -> mln_plugin.Error {
	return mln_plugin.error_unsupported("raw GPU lending requires the C Plugin ABI host")
}

// The interface beside the group it draws into, as a `Group` doesn't embed the
// SDK's interface.
@(private)
Group_Draw_Group_Backend :: struct {
	draw_group_backend: mln_plugin.Draw_Group,
	group:              ^Group, // Borrowed: valid until the draws change.
}

@(private = "file", rodata)
group_draw_group_backend_vtable := mln_plugin.Draw_Group_VTable {
	push          = group_draw_group_backend_push,
	push_at       = group_draw_group_backend_push_at,
	set_block     = group_set_block,
	set_composite = group_set_composite,
}

@(private = "file")
group_draw_group_backend_push :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	self := container_of(backend, Group_Draw_Group_Backend, "draw_group_backend")
	inner := downcast_mesh(mesh) or_return
	return invalid_argument_from_style(group_push_raw(self.group, inner, to_draw_options(options), blocks))
}

@(private = "file")
group_draw_group_backend_push_at :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	tile_id: mln_plugin.Tile_Id,
	projection: ^mln_plugin.Projection_Ubo,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	self := container_of(backend, Group_Draw_Group_Backend, "draw_group_backend")
	inner := downcast_mesh(mesh) or_return
	tile := overscaled_tile_id(tile_id) or_return
	ubo := to_projection_ubo(projection)
	return invalid_argument_from_style(
		group_push_at_raw(self.group, inner, tile, &ubo, to_draw_options(options), blocks),
	)
}

@(private = "file")
group_set_block :: proc(
	backend: ^mln_plugin.Draw_Group,
	program: ^mln_plugin.Program,
	buffer_name: string,
	bytes_: []u8,
) -> mln_plugin.Error {
	self := container_of(backend, Group_Draw_Group_Backend, "draw_group_backend")
	inner := downcast_program(program) or_return
	block := resolve_uniform_block(inner, buffer_name) or_return
	return invalid_argument_from_style(group_block_raw(self.group, block, bytes_))
}

@(private = "file")
group_set_composite :: proc(backend: ^mln_plugin.Draw_Group, composite: mln_plugin.Composite) -> mln_plugin.Error {
	self := container_of(backend, Group_Draw_Group_Backend, "draw_group_backend")
	blend := to_layer_blend(composite.blend)
	group_composite(
		self.group,
		Composite{opacity = composite.opacity, blend = blend, frame_depth = composite.frame_depth},
	)
	return nil
}

// The frame's shadow; fails where shadows are not active.
@(private = "file")
active_shadow :: proc(backend: ^mln_plugin.Frame) -> (shadow: ^Frame_Shadow, err: mln_plugin.Error) {
	shadow = container_of(backend, Engine_Frame, "frame_backend").inner.shadow
	if shadow == nil {
		return nil, mln_plugin.error_invalid_state("shadows are not active for this frame")
	}
	return shadow, nil
}

// Borrowed from `bucket`; nil out of range.
@(private = "file", require_results)
vertex_stream :: proc(bucket: ^Dynamic_Bucket, stream: mln_plugin.Vertex_Stream_Id) -> ^Dynamic_Vertex_Stream {
	index := int(stream)
	return &bucket.vertices[index] if index < len(bucket.vertices) else nil
}

// Borrowed from `bucket`; nil out of range.
@(private = "file", require_results)
index_stream :: proc(bucket: ^Dynamic_Bucket, stream: mln_plugin.Index_Stream_Id) -> ^Geometry_List(u16) {
	index := int(stream)
	return &bucket.indexes[index] if index < len(bucket.indexes) else nil
}

// Uploads a layer's paint vertices through `res`: the `upload` of
// `paint_vertex_cache_resolve`.
@(private = "file")
upload_paint_vertices :: proc(
	data: []u8,
	vertex_count: int,
	stride: u32,
	res: ^mln_plugin.Resources,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	vb, create_err := mln_plugin.resources_create_vertices(res, data, vertex_count, stride)
	if create_err != nil {
		return {}, false
	}
	defer mln_plugin.vertex_buffer_destroy(vb)
	inner, err := downcast_vertex_buffer(vb)
	if err != nil {
		return {}, false
	}
	return vertex_buffer_clone(inner), true
}

// `tiles` as a plugin sees them. Free them with `engine_tiles_destroy`.
@(private, require_results)
engine_tiles_make :: proc(tiles: []Dynamic_Frame_Tile, allocator := context.allocator) -> [dynamic]Engine_Tile {
	made := make([dynamic]Engine_Tile, 0, len(tiles), allocator)
	for tile in tiles {
		append(&made, engine_tile_make(tile))
	}
	return made
}

@(private = "file")
engine_tiles_destroy :: proc(tiles: ^[dynamic]Engine_Tile) {
	support.destroy_all(tiles[:], engine_tile_destroy)
	delete(tiles^)
	tiles^ = nil
}

// The tile at `index`, borrowed from `tiles`; nil out of range.
@(private = "file", require_results)
tile_at :: proc(tiles: []Engine_Tile, index: int) -> ^mln_plugin.Tile {
	if index < 0 || index >= len(tiles) {
		return nil
	}
	return &tiles[index].tile_backend
}

@(private = "file")
INVALID_TARGET :: "target was not created by the mln_engine host"

// Lends `group` through `lent`, which the caller keeps for it.
@(private, require_results)
lend_group :: proc(lent: ^Group_Draw_Group_Backend, group: ^Group) -> ^mln_plugin.Draw_Group {
	lent^ = {
		draw_group_backend = {vtable = &group_draw_group_backend_vtable},
		group = group,
	}
	return &lent.draw_group_backend
}
