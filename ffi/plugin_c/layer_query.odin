package mln_ffi_plugin_c

// Rendered-feature query context backends (`mln_plugin.Hit_Cx`,
// `mln_plugin.Frame_Query_Cx`) over the memory-isolated Plugin ABI.
//
// As in layer_context.odin, a callback builds each context on its stack and
// lends its interface: a context must not move while a view of it lives.

import "base:runtime"
import "core:strings"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"

// Returns memory from `allocator`.
@(private = "file")
screen_points_from_wire :: proc(
	wire: []mln_plugin_abi.Wire_Screen_Point,
	allocator := context.allocator,
) -> [dynamic]mln_plugin.Screen_Point {
	points := make([dynamic]mln_plugin.Screen_Point, 0, len(wire), allocator)
	for pt in wire {
		append(&points, screen_point_from_wire(pt))
	}
	return points
}

// The tile points packed in a host's `payload`. Returns memory from `allocator`.
@(private = "file")
points_from_payload :: proc(
	payload: []u8,
	allocator := context.allocator,
) -> (
	points: [][2]i16,
	err: mln_plugin.Error,
) {
	pairs, abi_error := mln_plugin_abi.decode_i16_pairs(payload, allocator)
	abi_err(abi_error) or_return
	return pairs[:], nil
}

// Hit context

// Free it with `abi_hit_cx_destroy`.
@(private)
Abi_Hit_Cx :: struct {
	hit_cx_backend:       mln_plugin.Hit_Cx,
	host:                 Host_Client,
	handle:               u64, // Borrowed: valid until the host's call returns.
	evaluated:            Abi_Evaluated_Layer, // Owned.
	view:                 Abi_View,
	tile_id:              mln_plugin.Tile_Id,
	pixels_to_tile_units: f32,
	has_ground:           bool,
	query_geometry:       [dynamic][2]i16, // Owned.
	screen_geometry:      [dynamic]mln_plugin.Screen_Point, // Owned.
	feature_ring_count:   int,
}

@(private = "file", rodata)
abi_hit_cx_vtable := mln_plugin.Hit_Cx_VTable {
	info                         = abi_hit_cx_info,
	evaluated                    = abi_hit_cx_evaluated,
	view                         = abi_hit_cx_view,
	feature_ring                 = abi_hit_cx_feature_ring,
	eval_paint_f32               = abi_hit_cx_eval_paint_f32,
	eval_paint_bool              = abi_hit_cx_eval_paint_bool,
	eval_paint_color             = abi_hit_cx_eval_paint_color,
	eval_paint_vec2              = abi_hit_cx_eval_paint_vec2,
	eval_paint_rotation_degrees  = abi_hit_cx_eval_paint_rotation_degrees,
	eval_paint_enum              = abi_hit_cx_eval_paint_enum,
	eval_paint_string            = abi_hit_cx_eval_paint_string,
	eval_layout_f32              = abi_hit_cx_eval_layout_f32,
	eval_layout_bool             = abi_hit_cx_eval_layout_bool,
	eval_layout_color            = abi_hit_cx_eval_layout_color,
	eval_layout_vec2             = abi_hit_cx_eval_layout_vec2,
	eval_layout_rotation_degrees = abi_hit_cx_eval_layout_rotation_degrees,
	eval_layout_enum             = abi_hit_cx_eval_layout_enum,
	eval_layout_string           = abi_hit_cx_eval_layout_string,
	ground_height                = abi_hit_cx_ground_height,
	translated_query_geometry    = abi_hit_cx_translated_query_geometry,
	plane_geometry               = abi_hit_cx_plane_geometry,
	viewport_point               = abi_hit_cx_viewport_point,
	map_aligned_scale_at         = abi_hit_cx_map_aligned_scale_at,
	pitch_scaled_size            = abi_hit_cx_pitch_scaled_size,
	shows                        = abi_hit_cx_shows,
}

// Reads the context's metadata from the host; when the host does not answer, a
// context with no geometry.
@(private, require_results)
abi_hit_cx_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Hit_Cx {
	info, err := host_call_value_no_req(host, mln_plugin_abi.Hit_Cx_Info_Reply, .Hit_Cx_Info, handle)
	defer mln_plugin_abi.hit_cx_info_reply_destroy(&info)
	if err != nil {
		mln_plugin_abi.hit_cx_info_reply_destroy(&info)
		info.pixels_to_tile_units = 1
	}
	query_geometry := make([dynamic][2]i16, 0, len(info.query_geometry), allocator)
	for pt in info.query_geometry {
		append(&query_geometry, point_i16_from_wire(pt))
	}
	return {
		hit_cx_backend = {vtable = &abi_hit_cx_vtable},
		host = host,
		handle = handle,
		evaluated = abi_evaluated_layer_make(host, info.evaluated_handle, allocator),
		view = abi_view_make(host, info.view_handle),
		tile_id = tile_id_from_wire(info.tile_id),
		pixels_to_tile_units = info.pixels_to_tile_units,
		has_ground = info.has_ground,
		query_geometry = query_geometry,
		screen_geometry = screen_points_from_wire(info.screen_geometry[:], allocator),
		feature_ring_count = int(info.feature_ring_count),
	}
}

@(private)
abi_hit_cx_destroy :: proc(self: ^Abi_Hit_Cx) {
	abi_evaluated_layer_destroy(&self.evaluated)
	delete(self.query_geometry)
	delete(self.screen_geometry)
	self^ = {}
}

// Returns memory from `host_call_allocator(allocator)`; free the reply with
// `mln_plugin_abi.property_value_reply_destroy`.
@(private = "file")
abi_hit_cx_eval_prop :: proc(
	self: ^Abi_Hit_Cx,
	scope: mln_plugin_abi.Wire_Property_Scope,
	slot: u32,
	kind: mln_plugin_abi.Hit_Value_Kind,
	allocator := context.allocator,
) -> (
	reply: mln_plugin_abi.Property_Value_Reply,
	err: mln_plugin.Error,
) {
	req := mln_plugin_abi.Hit_Eval_Property_Req {
		scope = scope,
		slot  = slot,
		kind  = kind,
	}
	return host_call_property_value(self.host, .Hit_Cx_Eval_Property, self.handle, &req, nil, allocator)
}

// The result borrows `backend`.
@(private = "file")
abi_hit_cx_info :: proc(backend: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit_Info {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	return {
		tile_id = self.tile_id,
		pixels_to_tile_units = self.pixels_to_tile_units,
		has_ground = self.has_ground,
		query_geometry = self.query_geometry[:],
		screen_geometry = self.screen_geometry[:],
		feature_ring_count = self.feature_ring_count,
	}
}

// The result borrows `backend`.
@(private = "file")
abi_hit_cx_evaluated :: proc(backend: ^mln_plugin.Hit_Cx) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	return &self.evaluated.evaluated_layer_backend
}

// The result borrows `backend`.
@(private = "file")
abi_hit_cx_view :: proc(backend: ^mln_plugin.Hit_Cx) -> ^mln_plugin.View {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	return &self.view.view_backend
}

// The ring lives in temp memory; nil when there is none, not nil when it is
// empty.
@(private = "file")
abi_hit_cx_feature_ring :: proc(backend: ^mln_plugin.Hit_Cx, index: int) -> [][2]i16 {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	return host_call_feature_ring(self.host, .Hit_Cx_Feature_Ring, self.handle, index)
}

@(private = "file")
abi_hit_cx_eval_paint_f32 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .F32) or_return
	return property_value_reply_as(f32, reply, "eval_paint_f32")
}

@(private = "file")
abi_hit_cx_eval_paint_bool :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: bool, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .Bool) or_return
	return property_value_reply_as(bool, reply, "eval_paint_bool")
}

@(private = "file")
abi_hit_cx_eval_paint_color :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .Color) or_return
	color := property_value_reply_as(mln_plugin_abi.Wire_Color, reply, "eval_paint_color") or_return
	return color_from_wire(color), nil
}

@(private = "file")
abi_hit_cx_eval_paint_vec2 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: [2]f32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .Vec2) or_return
	v := property_value_reply_as(mln_plugin_abi.Wire_Vec2, reply, "eval_paint_vec2") or_return
	return vec2_from_wire(v), nil
}

@(private = "file")
abi_hit_cx_eval_paint_rotation_degrees :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .Rotation_Degrees) or_return
	return property_value_reply_as(f32, reply, "eval_paint_rotation_degrees")
}

@(private = "file")
abi_hit_cx_eval_paint_enum :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: u32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .Enum) or_return
	return property_value_reply_as(u32, reply, "eval_paint_enum")
}

// Returns the text in memory from `allocator`.
@(private = "file")
abi_hit_cx_eval_paint_string :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Paint, slot, .String) or_return
	text := property_value_reply_as(string, reply, "eval_paint_string") or_return
	defer delete(text, host_call_allocator())
	return strings.clone(text, allocator), nil
}

@(private = "file")
abi_hit_cx_eval_layout_f32 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .F32) or_return
	return property_value_reply_as(f32, reply, "eval_layout_f32")
}

@(private = "file")
abi_hit_cx_eval_layout_bool :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: bool, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .Bool) or_return
	return property_value_reply_as(bool, reply, "eval_layout_bool")
}

@(private = "file")
abi_hit_cx_eval_layout_color :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .Color) or_return
	color := property_value_reply_as(mln_plugin_abi.Wire_Color, reply, "eval_layout_color") or_return
	return color_from_wire(color), nil
}

@(private = "file")
abi_hit_cx_eval_layout_vec2 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: [2]f32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .Vec2) or_return
	v := property_value_reply_as(mln_plugin_abi.Wire_Vec2, reply, "eval_layout_vec2") or_return
	return vec2_from_wire(v), nil
}

@(private = "file")
abi_hit_cx_eval_layout_rotation_degrees :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .Rotation_Degrees) or_return
	return property_value_reply_as(f32, reply, "eval_layout_rotation_degrees")
}

@(private = "file")
abi_hit_cx_eval_layout_enum :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: u32, err: mln_plugin.Error) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .Enum) or_return
	return property_value_reply_as(u32, reply, "eval_layout_enum")
}

// Returns the text in memory from `allocator`.
@(private = "file")
abi_hit_cx_eval_layout_string :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	reply := abi_hit_cx_eval_prop(self, .Layout, slot, .String) or_return
	text := property_value_reply_as(string, reply, "eval_layout_string") or_return
	defer delete(text, host_call_allocator())
	return strings.clone(text, allocator), nil
}

// 0 when the host does not answer.
@(private = "file")
abi_hit_cx_ground_height :: proc(backend: ^mln_plugin.Hit_Cx, point: [2]i16) -> f64 {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := point_i16_to_wire(point)
	v, err := host_call_value(self.host, f64, .Hit_Cx_Ground_Height, self.handle, &req, nil)
	return v if err == nil else 0
}

// Returns memory from `allocator`.
@(private = "file")
abi_hit_cx_translated_query_geometry :: proc(
	backend: ^mln_plugin.Hit_Cx,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
	allocator: runtime.Allocator,
) -> (
	geometry: [][2]i16,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := mln_plugin_abi.Hit_Translated_Geometry_Req {
		translate = vec2_to_wire(translate),
		anchor    = alignment_to_wire(anchor),
	}
	payload := host_client_call_wire_no_reply(
		self.host,
		.Hit_Cx_Translated_Query_Geometry,
		self.handle,
		&req,
		nil,
	) or_return
	defer delete(payload)
	return points_from_payload(payload[:], allocator)
}

// Returns memory from `allocator`.
@(private = "file")
abi_hit_cx_plane_geometry :: proc(
	backend: ^mln_plugin.Hit_Cx,
	elevation_m: f64,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
	allocator: runtime.Allocator,
) -> (
	geometry: [][2]i16,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := mln_plugin_abi.Hit_Plane_Geometry_Req {
		elevation_m = elevation_m,
		translate   = vec2_to_wire(translate),
		anchor      = alignment_to_wire(anchor),
	}
	payload := host_client_call_wire_no_reply(self.host, .Hit_Cx_Plane_Geometry, self.handle, &req, nil) or_return
	defer delete(payload)
	return points_from_payload(payload[:], allocator)
}

@(private = "file")
abi_hit_cx_viewport_point :: proc(
	backend: ^mln_plugin.Hit_Cx,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> (
	point: [2]f32,
	ok: bool,
) {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := mln_plugin_abi.Hit_Point3_Req {
		x           = x,
		y           = y,
		elevation_m = elevation_m,
	}
	pt_opt, err := host_call_value(
		self.host,
		Maybe(mln_plugin_abi.Wire_Vec2),
		.Hit_Cx_Viewport_Point,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}, false
	}
	wire := pt_opt.? or_return
	return vec2_from_wire(wire), true
}

// 1 when the host does not answer.
@(private = "file")
abi_hit_cx_map_aligned_scale_at :: proc(backend: ^mln_plugin.Hit_Cx, x: f64, y: f64) -> f64 {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := [2]f64{x, y}
	v, err := host_call_value(self.host, f64, .Hit_Cx_Map_Aligned_Scale_At, self.handle, &req, nil)
	return v if err == nil else 1
}

// `size` when the host does not answer.
@(private = "file")
abi_hit_cx_pitch_scaled_size :: proc(
	backend: ^mln_plugin.Hit_Cx,
	size: f32,
	point: [2]i16,
	elevation_m: f64,
	pitch_scale: mln_plugin.Alignment,
	pitch_alignment: mln_plugin.Alignment,
) -> f32 {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := mln_plugin_abi.Hit_Pitch_Scaled_Size_Req {
		size            = size,
		point           = point_i16_to_wire(point),
		elevation_m     = elevation_m,
		pitch_scale     = alignment_to_wire(pitch_scale),
		pitch_alignment = alignment_to_wire(pitch_alignment),
	}
	v, err := host_call_value(self.host, f32, .Hit_Cx_Pitch_Scaled_Size, self.handle, &req, nil)
	return v if err == nil else size
}

// False when the host does not answer.
@(private = "file")
abi_hit_cx_shows :: proc(backend: ^mln_plugin.Hit_Cx, x: f64, y: f64, elevation_m: f64) -> bool {
	self := container_of(backend, Abi_Hit_Cx, "hit_cx_backend")
	req := mln_plugin_abi.Hit_Point3_Req {
		x           = x,
		y           = y,
		elevation_m = elevation_m,
	}
	r, err := host_call_value(self.host, mln_plugin_abi.Bool_Reply, .Hit_Cx_Shows, self.handle, &req, nil)
	return err == nil && r.value
}

// Frame query context

// Free it with `abi_frame_query_cx_read_destroy`.
@(private)
Abi_Frame_Query_Cx_Read :: struct {
	frame_query_cx_read_backend: mln_plugin.Frame_Query_Cx_Read_Backend,
	host:                        Host_Client,
	handle:                      u64, // Borrowed: valid until the host's call returns.
	evaluated:                   Abi_Evaluated_Layer, // Owned.
	view:                        Abi_View,
	has_ground:                  bool,
	geometry:                    [dynamic]mln_plugin.Screen_Point, // Owned.
}

@(private = "file", rodata)
abi_frame_query_cx_read_vtable := mln_plugin.Frame_Query_Cx_Read_Backend_VTable {
	evaluated         = abi_frame_query_cx_read_evaluated,
	view              = abi_frame_query_cx_read_view,
	geometry          = abi_frame_query_cx_read_geometry,
	has_ground        = abi_frame_query_cx_read_has_ground,
	ground_height     = abi_frame_query_cx_read_ground_height,
	ground_visibility = abi_frame_query_cx_read_ground_visibility,
}

// Reads the context's metadata from the host; when the host does not answer, a
// context with no geometry.
@(private, require_results)
abi_frame_query_cx_read_make :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> Abi_Frame_Query_Cx_Read {
	info, err := host_call_value_no_req(host, mln_plugin_abi.Frame_Query_Cx_Info_Reply, .Frame_Query_Cx_Info, handle)
	defer mln_plugin_abi.frame_query_cx_info_reply_destroy(&info)
	if err != nil {
		mln_plugin_abi.frame_query_cx_info_reply_destroy(&info)
	}
	return {
		frame_query_cx_read_backend = {vtable = &abi_frame_query_cx_read_vtable},
		host = host,
		handle = handle,
		evaluated = abi_evaluated_layer_make(host, info.evaluated_handle, allocator),
		view = abi_view_make(host, info.view_handle),
		has_ground = info.has_ground,
		geometry = screen_points_from_wire(info.geometry[:], allocator),
	}
}

@(private)
abi_frame_query_cx_read_destroy :: proc(self: ^Abi_Frame_Query_Cx_Read) {
	abi_evaluated_layer_destroy(&self.evaluated)
	delete(self.geometry)
	self^ = {}
}

// The result borrows `backend`.
@(private = "file")
abi_frame_query_cx_read_evaluated :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend")
	return &self.evaluated.evaluated_layer_backend
}

// The result borrows `backend`.
@(private = "file")
abi_frame_query_cx_read_view :: proc(backend: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> ^mln_plugin.View {
	self := container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend")
	return &self.view.view_backend
}

// The result borrows `backend`.
@(private = "file")
abi_frame_query_cx_read_geometry :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
) -> []mln_plugin.Screen_Point {
	return container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend").geometry[:]
}

@(private = "file")
abi_frame_query_cx_read_has_ground :: proc(backend: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> bool {
	return container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend").has_ground
}

// 0 when the host does not answer.
@(private = "file")
abi_frame_query_cx_read_ground_height :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
	tile_id: mln_plugin.Tile_Id,
	x: f32,
	y: f32,
) -> f32 {
	self := container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend")
	req := mln_plugin_abi.Ground_Height_F32_Req {
		tile_id = tile_id_to_wire(tile_id),
		x       = x,
		y       = y,
	}
	v, err := host_call_value(self.host, f32, .Frame_Query_Cx_Ground_Height, self.handle, &req, nil)
	return v if err == nil else 0
}

// 1 when the host does not answer.
@(private = "file")
abi_frame_query_cx_read_ground_visibility :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> f64 {
	self := container_of(backend, Abi_Frame_Query_Cx_Read, "frame_query_cx_read_backend")
	req := mln_plugin_abi.Ground_Visibility_Req {
		tile_id     = tile_id_to_wire(tile_id),
		x           = x,
		y           = y,
		elevation_m = elevation_m,
	}
	v, err := host_call_value(self.host, f64, .Frame_Query_Cx_Ground_Visibility, self.handle, &req, nil)
	return v if err == nil else 1
}

@(private)
Abi_Frame_Query_Cx :: struct {
	frame_query_cx_backend: mln_plugin.Frame_Query_Cx_Backend,
	host:                   Host_Client,
	handle:                 u64, // Borrowed: valid until the host's call returns.
}

@(private = "file", rodata)
abi_frame_query_cx_vtable := mln_plugin.Frame_Query_Cx_Backend_VTable {
	push_feature_json  = abi_frame_query_cx_push_feature_json,
	push_point_feature = abi_frame_query_cx_push_point_feature,
}

@(private, require_results)
abi_frame_query_cx_make :: proc(host: Host_Client, handle: u64) -> Abi_Frame_Query_Cx {
	return {frame_query_cx_backend = {vtable = &abi_frame_query_cx_vtable}, host = host, handle = handle}
}

@(private = "file")
abi_frame_query_cx_push_feature_json :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Backend,
	geojson_feature: string,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Frame_Query_Cx, "frame_query_cx_backend")
	return host_client_call_ignoring_reply(
		self.host,
		.Frame_Query_Cx_Push_Feature_Json,
		self.handle,
		nil,
		transmute([]u8)geojson_feature,
	)
}

@(private = "file")
abi_frame_query_cx_push_point_feature :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Backend,
	position: mln_plugin.Lat_Lng,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Frame_Query_Cx, "frame_query_cx_backend")
	req := lat_lng_to_wire(position)
	return host_call_wire(self.host, .Frame_Query_Cx_Push_Point_Feature, self.handle, &req, nil)
}
