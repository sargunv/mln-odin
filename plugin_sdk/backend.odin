package mln_plugin_sdk

// What a host gives a plugin, implemented by the in-process host (`mln_engine`)
// and the C ABI's (`mln_plugin_c`).
//
// A plugin gets each as a pointer to its interface struct (`^Mesh`) and calls
// the package's public procs, not the slots of its vtable. The public proc for an
// operation calls the slot, `res->create_mesh(desc)`, and says what the slot
// takes, returns and borrows. Where a slot may be nil, a proc beside the vtable
// supplies the default (`frame_ground_token`).

import "base:runtime"

import "mln:support"

// Host & owned resource handles

Host_VTable :: struct {
	create_program: proc(host: ^Host, desc: ^Program_Desc) -> (program: ^Program, err: Error),
}

Program_VTable :: struct {
	buffer_id:    proc(program: ^Program, name: string) -> (id: u32, err: Error),
	texture_slot: proc(program: ^Program, name: string) -> (slot: u32, err: Error),
}

Vertex_Buffer_VTable :: struct {
	// Destroys the implementation and frees it.
	destroy: proc(b: ^Vertex_Buffer),
}

Index_Buffer_VTable :: struct {
	// Destroys the implementation and frees it.
	destroy: proc(b: ^Index_Buffer),
}

Texture_VTable :: struct {
	id: proc(t: ^Texture) -> u64,
}

Target_VTable :: struct {
	texture: proc(t: ^Target) -> ^Texture,
	// Destroys the implementation and frees it.
	destroy: proc(t: ^Target),
}

Paint_Attributes_VTable :: struct {
	// Destroys the implementation and frees it.
	destroy: proc(p: ^Paint_Attributes),
}

Mesh_VTable :: struct {
	seq:     proc(mesh: ^Mesh) -> i64,
	// Destroys the implementation and frees it.
	destroy: proc(mesh: ^Mesh),
}

Ground_Heights_VTable :: struct {
	// Destroys the implementation and frees it.
	destroy: proc(g: ^Ground_Heights),
}

After_Gpu_VTable :: struct {
	push: proc(a: ^After_Gpu, callback: support.Task(Gpu_End)) -> Error,
}

Loaded_Resource_VTable :: struct {
	id:           proc(r: ^Loaded_Resource) -> Resource_Id,
	buffer_count: proc(r: ^Loaded_Resource) -> int,
	// nil means that there is no such buffer: an implementation returns a non-nil
	// slice for an empty one.
	buffer:       proc(r: ^Loaded_Resource, index: int) -> []u8,
	image_count:  proc(r: ^Loaded_Resource) -> int,
	image:        proc(r: ^Loaded_Resource, index: int) -> (image: Decoded_Image, ok: bool),
	downgrade:    proc(r: ^Loaded_Resource) -> (weak: Weak_Resource, err: Error),
	// Destroys the implementation and frees it.
	destroy:      proc(r: ^Loaded_Resource),
}

// The host's side of a `Weak_Resource`. Crosses threads.
Weak_Resource_Handle :: struct {
	owner:        ^support.Arc, // the implementation's header
	using vtable: ^Weak_Resource_Handle_VTable,
}

Weak_Resource_Handle_VTable :: struct {
	is_alive: proc(handle: ^Weak_Resource_Handle) -> bool,
}

// Adds a strong reference to the implementation and returns `handle`. Nil is
// allowed.
weak_resource_handle_retain :: proc(handle: ^Weak_Resource_Handle) -> ^Weak_Resource_Handle {
	return support.arc_clone(handle)
}

// Releases a strong reference; the last one destroys the implementation. Nil is
// allowed.
weak_resource_handle_release :: proc(handle: ^Weak_Resource_Handle) {
	if handle != nil {
		support.arc_release(handle.owner)
	}
}

Resource_Decode_Cx_VTable :: struct {
	kind:  proc(cx: ^Resource_Decode_Cx) -> u32,
	url:   proc(cx: ^Resource_Decode_Cx) -> string,
	bytes: proc(cx: ^Resource_Decode_Cx) -> []u8,
}

Resource_Builder_VTable :: struct {
	set_layout:        proc(b: ^Resource_Builder, bytes_: []u8) -> Error,
	add_buffer:        proc(b: ^Resource_Builder, bytes_: []u8) -> (index: int, err: Error),
	add_encoded_image: proc(b: ^Resource_Builder, bytes_: []u8, alpha: Image_Alpha) -> (index: int, err: Error),
}

// The host's side of a `Compiled_Expr` that isn't a constant. Crosses threads.
Compiled_Expr_Handle :: struct {
	using vtable: ^Compiled_Expr_Handle_VTable,
}

Compiled_Expr_Handle_VTable :: struct {
	// Destroys the implementation and frees it.
	destroy: proc(handle: ^Compiled_Expr_Handle),
}

Expr_Compile_Cx_VTable :: struct {
	compile_f32:   proc(cx: ^Expr_Compile_Cx, json_: string) -> (expr: Compiled_Expr(f32), err: Error),
	compile_color: proc(cx: ^Expr_Compile_Cx, json_: string) -> (expr: Compiled_Expr(Color), err: Error),
	compile_vec2:  proc(cx: ^Expr_Compile_Cx, json_: string) -> (expr: Compiled_Expr([2]f32), err: Error),
}

Style_View_VTable :: struct {
	root_member_any:    proc(view: ^Style_View, name: string) -> any,
	layer_count:        proc(view: ^Style_View) -> int,
	layer_id:           proc(view: ^Style_View, index: int) -> (id: string, ok: bool),
	layer_type:         proc(view: ^Style_View, index: int) -> (layer_type: string, ok: bool),
	layer_source:       proc(view: ^Style_View, index: int) -> (source: string, ok: bool),
	layer_source_layer: proc(view: ^Style_View, index: int) -> (source_layer: string, ok: bool),
	layer_visible:      proc(view: ^Style_View, index: int) -> bool,
	layer_zoom_range:   proc(view: ^Style_View, index: int) -> (min_zoom: f32, max_zoom: f32, ok: bool),
	layer_member_any:   proc(view: ^Style_View, index: int, name: string) -> any,
}

Transform_Plan_VTable :: struct {
	attach: proc(
		plan: ^Transform_Plan,
		target_layer: string,
		aux: Transform_Aux,
		config: []u8,
		empty_aux: Empty_Aux,
	) -> Error,
}

Feature_Transform_Cx_VTable :: struct {
	tile_id:           proc(cx: ^Feature_Transform_Cx) -> Tile_Id,
	zoom:              proc(cx: ^Feature_Transform_Cx) -> f64,
	config:            proc(cx: ^Feature_Transform_Cx) -> []u8,
	feature_count:     proc(cx: ^Feature_Transform_Cx) -> int,
	load_feature:      proc(
		cx: ^Feature_Transform_Cx,
		index: int,
		allocator: runtime.Allocator,
	) -> (
		info: Transform_Feature_Info,
		err: Error,
	),
	feature_ring:      proc(cx: ^Feature_Transform_Cx, ring_index: int) -> (ring: [][2]i16, ok: bool),
	aux_feature_count: proc(cx: ^Feature_Transform_Cx) -> int,
	load_aux_feature:  proc(
		cx: ^Feature_Transform_Cx,
		index: int,
		allocator: runtime.Allocator,
	) -> (
		info: Transform_Feature_Info,
		err: Error,
	),
	aux_feature_ring:  proc(cx: ^Feature_Transform_Cx, ring_index: int) -> (ring: [][2]i16, ok: bool),
}

Feature_Transform_Builder_VTable :: struct {
	drop_feature:     proc(builder: ^Feature_Transform_Builder, index: int) -> Error,
	replace_geometry: proc(
		builder: ^Feature_Transform_Builder,
		index: int,
		feature_type: Feature_Type,
		rings: [][][2]i16,
	) -> Error,
}

// Read-only context backends

Evaluated_Layer_VTable :: struct {
	id:                         proc(layer: ^Evaluated_Layer) -> string,
	paint_is_constant:          proc(layer: ^Evaluated_Layer, slot: u32) -> bool,
	paint_f32:                  proc(layer: ^Evaluated_Layer, slot: u32) -> (value: f32, err: Error),
	paint_f32_constant_or:      proc(layer: ^Evaluated_Layer, slot: u32, fallback: f32) -> (value: f32, err: Error),
	paint_bool:                 proc(layer: ^Evaluated_Layer, slot: u32) -> (value: bool, err: Error),
	paint_color:                proc(layer: ^Evaluated_Layer, slot: u32) -> (value: Color, err: Error),
	paint_color_constant_or:    proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		fallback: Color,
	) -> (
		value: Color,
		err: Error,
	),
	paint_vec2:                 proc(layer: ^Evaluated_Layer, slot: u32) -> (value: [2]f32, err: Error),
	paint_lat_lng:              proc(layer: ^Evaluated_Layer, slot: u32) -> (value: Lat_Lng, err: Error),
	paint_rotation_degrees:     proc(layer: ^Evaluated_Layer, slot: u32) -> (value: f32, err: Error),
	paint_str:                  proc(layer: ^Evaluated_Layer, slot: u32) -> (value: string, err: Error),
	paint_enum:                 proc(layer: ^Evaluated_Layer, slot: u32) -> (value: u32, err: Error),
	paint_map_keys:             proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		allocator: runtime.Allocator,
	) -> (
		keys: []string,
		err: Error,
	),
	paint_map_is_constant:      proc(layer: ^Evaluated_Layer, slot: u32, key: string) -> bool,
	paint_map_f32:              proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(f32),
		err: Error,
	),
	paint_map_bool:             proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(bool),
		err: Error,
	),
	paint_map_color:            proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(Color),
		err: Error,
	),
	paint_map_vec2:             proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe([2]f32),
		err: Error,
	),
	paint_map_lat_lng:          proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(Lat_Lng),
		err: Error,
	),
	paint_map_rotation_degrees: proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(f32),
		err: Error,
	),
	paint_map_string:           proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
		allocator: runtime.Allocator,
	) -> (
		value: Maybe(string),
		err: Error,
	),
	paint_map_enum:             proc(
		layer: ^Evaluated_Layer,
		slot: u32,
		key: string,
	) -> (
		value: Maybe(u32),
		err: Error,
	),
	member_any:                 proc(layer: ^Evaluated_Layer, name: string) -> any,
	// nil: gives none.
	as_any:                     proc(layer: ^Evaluated_Layer) -> any,
}

// The host's own layer, or `any{}`. The result borrows `layer`.
evaluated_layer_as_any :: proc(layer: ^Evaluated_Layer) -> any {
	if layer.as_any == nil {
		return {}
	}
	return layer->as_any()
}

Evaluate_Cx_VTable :: struct {
	evaluated:       proc(cx: ^Evaluate_Cx) -> ^Evaluated_Layer,
	time_point_ns:   proc(cx: ^Evaluate_Cx) -> (time_ns: i64, ok: bool),
	eval_expr_f32:   proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr(f32), fallback: f32) -> f32,
	eval_expr_color: proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr(Color), fallback: Color) -> Color,
	eval_expr_vec2:  proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr([2]f32), fallback: [2]f32) -> [2]f32,
}

View_VTable :: struct {
	info:                            proc(view: ^View) -> View_Info,
	eye_world:                       proc(view: ^View) -> [3]f64,
	world_from_lat_lng:              proc(view: ^View, lat_lng: Lat_Lng) -> (x: f64, y: f64, err: Error),
	lat_lng_near_center:             proc(view: ^View, lat_lng: Lat_Lng) -> (value: Lat_Lng, err: Error),
	ground_meters_per_world_unit_at: proc(view: ^View, lat_lng: Lat_Lng) -> f64,
	world_copies:                    proc(view: ^View, allocator: runtime.Allocator) -> (copies: []i16, err: Error),
	project_tile_point:              proc(
		view: ^View,
		tile_id: Tile_Id,
		x: f64,
		y: f64,
		elevation_m: f64,
	) -> (
		point: Projected_Point,
		err: Error,
	),
	map_aligned_scale_at:            proc(view: ^View, tile_id: Tile_Id, x: f64, y: f64) -> f64,
	globe_extrude_scale:             proc(view: ^View, tile_id: Tile_Id) -> f32,
	tile_unit_translation:           proc(
		view: ^View,
		tile_id: Tile_Id,
		translate: [2]f32,
		anchor: Alignment,
	) -> (
		translation: [2]f32,
		err: Error,
	),
	tile_ground_frame:               proc(
		view: ^View,
		tile_id: Tile_Id,
		x: f64,
		y: f64,
	) -> (
		frame: Maybe(Ground_Frame),
		err: Error,
	),
	height_meters_per_world_unit:    proc(view: ^View) -> f64,
}

Frame_VTable :: struct {
	info:                       proc(frame: ^Frame) -> Frame_Info,
	view:                       proc(frame: ^Frame) -> ^View,
	light:                      proc(frame: ^Frame) -> Light_Info,
	tile_projection:            proc(
		frame: ^Frame,
		tile_id: Tile_Id,
		transform: Tile_Transform,
	) -> (
		projection: Projection_Ubo,
		err: Error,
	),
	camera_relative_projection: proc(frame: ^Frame, origin_world: [3]f64, volume_depth: bool) -> [16]f32,
	ground_height:              proc(frame: ^Frame, tile_id: Tile_Id, x: f32, y: f32) -> f32,
	ground_depth_texture:       proc(frame: ^Frame) -> ^Texture,
	shadow_frame:               proc(
		frame: ^Frame,
	) -> (
		params: Shadow_Params,
		receiver: Shadow_Frame_Receiver,
		ok: bool,
	),
	shadow_map_texture:         proc(frame: ^Frame) -> (texture: ^Texture, err: Error),
	shadow_caster_projection:   proc(
		frame: ^Frame,
		tile_id: Tile_Id,
		transform: Tile_Transform,
	) -> (
		projection: Projection_Ubo,
		err: Error,
	),
	shadow_tile_receiver:       proc(
		frame: ^Frame,
		tile_id: Tile_Id,
		transform: Tile_Transform,
	) -> (
		receiver: Shadow_Tile_Receiver,
		err: Error,
	),
	collision_shape_count:      proc(frame: ^Frame) -> int,
	collision_shape:            proc(frame: ^Frame, index: int) -> (shape: Collision_Shape, ok: bool),
	// nil: gives none.
	ground_token:               proc(frame: ^Frame, allocator: runtime.Allocator) -> support.Erased,
}

// The host's own value for the frame's ground, in memory from `allocator`; zero
// for none. Free with `support.erased_destroy`.
frame_ground_token :: proc(frame: ^Frame, allocator := context.allocator) -> support.Erased {
	if frame.ground_token == nil {
		return {}
	}
	return frame->ground_token(allocator)
}

Tile_Geometry_VTable :: struct {
	vertex_stream_count:             proc(g: ^Tile_Geometry) -> int,
	vertex_count:                    proc(g: ^Tile_Geometry, stream: Vertex_Stream_Id) -> int,
	vertex_stride:                   proc(g: ^Tile_Geometry, stream: Vertex_Stream_Id) -> u32,
	index_stream_count:              proc(g: ^Tile_Geometry) -> int,
	index_count:                     proc(g: ^Tile_Geometry, stream: Index_Stream_Id) -> int,
	draw_ranges:                     proc(g: ^Tile_Geometry) -> []Draw_Range,
	metadata:                        proc(g: ^Tile_Geometry) -> []u8,
	max_elevation:                   proc(g: ^Tile_Geometry) -> f32,
	binder_interpolation_factor:     proc(g: ^Tile_Geometry, layer_id: string, paint_slot: u32, zoom: f32) -> f32,
	binder_map_interpolation_factor: proc(
		g: ^Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
		key: string,
		zoom: f32,
	) -> f32,
	binder_statistics_max_f32:       proc(
		g: ^Tile_Geometry,
		layer_id: string,
		paint_slot: u32,
	) -> (
		value: f32,
		ok: bool,
	),
}

Tile_VTable :: struct {
	id:                         proc(tile: ^Tile) -> Tile_Id,
	draw_id:                    proc(tile: ^Tile) -> Tile_Id,
	shadow_only:                proc(tile: ^Tile) -> bool,
	render_passes:              proc(tile: ^Tile) -> Render_Passes,
	has_data_for_pass:          proc(tile: ^Tile, pass: Render_Pass) -> bool,
	geometry:                   proc(tile: ^Tile) -> ^Tile_Geometry,
	geometry_vertices:          proc(tile: ^Tile, stream: Vertex_Stream_Id) -> ^Vertex_Buffer,
	geometry_indexes:           proc(tile: ^Tile, stream: Index_Stream_Id) -> ^Index_Buffer,
	paint_attributes:           proc(tile: ^Tile, res: ^Resources, evaluated: ^Evaluated_Layer) -> ^Paint_Attributes,
	paint_attributes_with_keys: proc(
		tile: ^Tile,
		res: ^Resources,
		evaluated: ^Evaluated_Layer,
		keys: []Tile_Paint_Attributes_With_Keys_Key,
	) -> ^Paint_Attributes,
	raster_info:                proc(tile: ^Tile) -> (info: Raster_Tile_Info, ok: bool),
	// The tile's draw resource at `index`, once it has loaded and decoded.
	resource:                   proc(tile: ^Tile, index: int) -> ^Loaded_Resource,
	placement_version:          proc(tile: ^Tile) -> u64,
	placement_states:           proc(tile: ^Tile) -> []Placement_Item_State,
}

// An element of `tile_paint_attributes_with_keys`'s `keys`: a paint slot and a
// key of its map.
Tile_Paint_Attributes_With_Keys_Key :: struct {
	paint_slot: u32,
	key:        string, // Borrowed: valid until the call returns.
}

// Split read/write context backends

// What an `Update_Cx` reads.
Update_Cx_Read_Backend :: struct {
	using vtable: ^Update_Cx_Read_Backend_VTable,
}

Update_Cx_Read_Backend_VTable :: struct {
	evaluated:       proc(backend: ^Update_Cx_Read_Backend) -> ^Evaluated_Layer,
	source_max_zoom: proc(backend: ^Update_Cx_Read_Backend) -> (zoom: u8, ok: bool),
	tile_count:      proc(backend: ^Update_Cx_Read_Backend) -> int,
	tile:            proc(backend: ^Update_Cx_Read_Backend, index: int) -> ^Tile,
}

// What an `Update_Cx` changes.
Update_Cx_Backend :: struct {
	using vtable: ^Update_Cx_Backend_VTable,
}

Update_Cx_Backend_VTable :: struct {
	pick_tiles:           proc(backend: ^Update_Cx_Backend, tiles: []Tile_Id) -> Error,
	set_elevation_bounds: proc(backend: ^Update_Cx_Backend, min_elevation: f32, max_elevation: f32) -> Error,
}

// Paint resources held by a layer for its declarative paint resource
// properties (by paint slot).
Paint_Resources_Backend :: struct {
	using vtable: ^Paint_Resources_Backend_VTable,
}

Paint_Resources_Backend_VTable :: struct {
	paint_resource: proc(backend: ^Paint_Resources_Backend, paint_slot: u32) -> ^Loaded_Resource,
}

paint_resources_backend_paint_resource :: proc(
	backend: ^Paint_Resources_Backend,
	paint_slot: u32,
) -> ^Loaded_Resource {
	return backend->paint_resource(paint_slot)
}

// What a `Prepare_Cx` reads. Its vtable begins with that of
// `Paint_Resources_Backend`, so a `^Prepare_Cx_Read_Backend` passes as a
// `^Paint_Resources_Backend`.
Prepare_Cx_Read_Backend :: struct {
	using vtable: ^Prepare_Cx_Read_Backend_VTable,
}

Prepare_Cx_Read_Backend_VTable :: struct {
	using paint_resources_backend: Paint_Resources_Backend_VTable,
	tile_count:                    proc(backend: ^Prepare_Cx_Read_Backend) -> int,
	tile:                          proc(backend: ^Prepare_Cx_Read_Backend, index: int) -> ^Tile,
	picked_tiles:                  proc(backend: ^Prepare_Cx_Read_Backend, allocator: runtime.Allocator) -> []Tile_Id,
	destination_info:              proc(backend: ^Prepare_Cx_Read_Backend) -> Shared_Target_Info,
	style_image_version:           proc(backend: ^Prepare_Cx_Read_Backend) -> u64,
	style_image_info:              proc(
		backend: ^Prepare_Cx_Read_Backend,
		name: string,
	) -> (
		info: Style_Image_Info,
		ok: bool,
	),
	// nil means that there is no such image: an implementation returns a non-nil
	// slice for one without pixels.
	style_image_pixels:            proc(backend: ^Prepare_Cx_Read_Backend, name: string) -> []u8,
}

// What a `Prepare_Cx` changes, and what it makes resources with.
Prepare_Cx_Backend :: struct {
	using vtable: ^Prepare_Cx_Backend_VTable,
}

Prepare_Cx_Backend_VTable :: struct {
	resources:                    proc(backend: ^Prepare_Cx_Backend) -> ^Resources,
	tile_resources:               proc(
		backend: ^Prepare_Cx_Backend,
		tile_id: Tile_Id,
	) -> (
		tile_resources: any,
		err: Error,
	),
	tile_resources_and_allocator: proc(
		backend: ^Prepare_Cx_Backend,
		tile_id: Tile_Id,
	) -> (
		tile_resources: any,
		resources: ^Resources,
		err: Error,
	),
	take_tile_changes:            proc(backend: ^Prepare_Cx_Backend, tile_id: Tile_Id) -> Tile_Changes,
	style_image_texture:          proc(backend: ^Prepare_Cx_Backend, name: string) -> ^Texture,
	read_shared_target:           proc(backend: ^Prepare_Cx_Backend, name: string) -> ^Texture,
	shared_target_info:           proc(
		backend: ^Prepare_Cx_Backend,
		name: string,
	) -> (
		info: Shared_Target_Info,
		ok: bool,
	),
	request_repaint:              proc(backend: ^Prepare_Cx_Backend),
	request_repaint_after_ns:     proc(backend: ^Prepare_Cx_Backend, delay_ns: u64),
}

Tile_Build_Cx_VTable :: struct {
	tile_id:                      proc(cx: ^Tile_Build_Cx) -> Tile_Id,
	zoom:                         proc(cx: ^Tile_Build_Cx) -> f64,
	mode:                         proc(cx: ^Tile_Build_Cx) -> Map_Mode,
	pixel_ratio:                  proc(cx: ^Tile_Build_Cx) -> f32,
	first_load:                   proc(cx: ^Tile_Build_Cx) -> bool,
	layer_count:                  proc(cx: ^Tile_Build_Cx) -> int,
	layer:                        proc(cx: ^Tile_Build_Cx, index: int) -> ^Evaluated_Layer,
	eval_layout_f32:              proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: f32,
		err: Error,
	),
	eval_layout_bool:             proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: bool,
		err: Error,
	),
	eval_layout_color:            proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: Color,
		err: Error,
	),
	eval_layout_vec2:             proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: [2]f32,
		err: Error,
	),
	eval_layout_lat_lng:          proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: Lat_Lng,
		err: Error,
	),
	eval_layout_rotation_degrees: proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: f32,
		err: Error,
	),
	eval_layout_str:              proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: string,
		err: Error,
	),
	eval_layout_enum:             proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: u32,
		err: Error,
	),
	eval_draw_resource:           proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: Maybe(u32),
		err: Error,
	),
	eval_layout_resource:         proc(
		cx: ^Tile_Build_Cx,
		layer_index: int,
		layout_slot: u32,
		for_current_feature: bool,
	) -> (
		value: Maybe(Layout_Resource),
		err: Error,
	),
	feature_count:                proc(cx: ^Tile_Build_Cx) -> int,
	load_feature:                 proc(
		cx: ^Tile_Build_Cx,
		selected_index: int,
		allocator: runtime.Allocator,
	) -> (
		info: Loaded_Feature_Info,
		err: Error,
	),
	// nil means that there is no such ring: an implementation returns a non-nil
	// slice for an empty one.
	feature_ring:                 proc(cx: ^Tile_Build_Cx, ring_index: int) -> [][2]i16,
	ground_frames:                proc(
		cx: ^Tile_Build_Cx,
		points: [][2]i16,
		allocator: runtime.Allocator,
	) -> (
		frames: []Maybe(Ground_Frame),
		err: Error,
	),
	populate_binders:             proc(cx: ^Tile_Build_Cx, vertex_count: int) -> Error,
	index_current_feature:        proc(cx: ^Tile_Build_Cx) -> Error,
	depend_on_image:              proc(cx: ^Tile_Build_Cx, name: string) -> Error,
}

Tile_Geometry_Builder_VTable :: struct {
	add_vertices:       proc(
		b: ^Tile_Geometry_Builder,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		stream: Vertex_Stream_Id,
		err: Error,
	),
	add_indexes:        proc(b: ^Tile_Geometry_Builder, indexes: []u16) -> (stream: Index_Stream_Id, err: Error),
	add_draw_range:     proc(b: ^Tile_Geometry_Builder, range: Draw_Range) -> Error,
	set_metadata:       proc(b: ^Tile_Geometry_Builder, bytes_: []u8) -> Error,
	set_max_elevation:  proc(b: ^Tile_Geometry_Builder, max_elevation: f32) -> Error,
	add_collision_item: proc(b: ^Tile_Geometry_Builder, item: Collision_Item) -> Error,
}

Resources_VTable :: struct {
	create_program:          proc(res: ^Resources, desc: ^Program_Desc) -> (program: ^Program, err: Error),
	create_ground_heights:   proc(res: ^Resources) -> (heights: ^Ground_Heights, err: Error),
	create_vertices:         proc(
		res: ^Resources,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		buffer: ^Vertex_Buffer,
		err: Error,
	),
	create_dynamic_vertices: proc(
		res: ^Resources,
		bytes_: []u8,
		vertex_count: int,
		stride: u32,
	) -> (
		buffer: ^Vertex_Buffer,
		err: Error,
	),
	update_vertices:         proc(res: ^Resources, buffer: ^Vertex_Buffer, bytes_: []u8) -> bool,
	create_indexes:          proc(res: ^Resources, indexes: []u16) -> (buffer: ^Index_Buffer, err: Error),
	quad_indexes:            proc(res: ^Resources) -> (buffer: ^Index_Buffer, err: Error),
	create_texture:          proc(
		res: ^Resources,
		format: Texture_Format,
		sampler: Sampler_State,
	) -> (
		texture: ^Texture,
		err: Error,
	),
	write_texture:           proc(res: ^Resources, texture: ^Texture, data: []u8, width: u32, height: u32) -> Error,
	write_texture_region:    proc(
		res: ^Resources,
		texture: ^Texture,
		data: []u8,
		x: u32,
		y: u32,
		width: u32,
		height: u32,
	) -> Error,
	create_target:           proc(
		res: ^Resources,
		width: u32,
		height: u32,
		channel_type: Texture_Channel_Type,
		clear_color: Color,
	) -> (
		target: ^Target,
		err: Error,
	),
	target_set_size:         proc(res: ^Resources, target: ^Target, width: u32, height: u32) -> Error,
	target_holds:            proc(res: ^Resources, target: ^Target) -> bool,
	create_mesh:             proc(res: ^Resources, desc: ^Mesh_Desc) -> (mesh: ^Mesh, err: Error),
	mesh_set_texture:        proc(res: ^Resources, mesh: ^Mesh, slot: Texture_Slot, texture: ^Texture) -> Error,
	mesh_set_sampler:        proc(res: ^Resources, mesh: ^Mesh, slot: Texture_Slot, sampler: Sampler_State) -> Error,
	mesh_set_paint:          proc(res: ^Resources, mesh: ^Mesh, paint: ^Paint_Attributes) -> Error,
	mesh_bind_vertices:      proc(res: ^Resources, mesh: ^Mesh, binding: ^Vertex_Binding) -> Error,
	apply_ground_heights:    proc(
		res: ^Resources,
		heights: ^Ground_Heights,
		mesh: ^Mesh,
		frame: ^Frame,
		tile_id: Tile_Id,
		attribute_name: string,
		centers: [][2]i16,
	) -> Error,
}

Draws_VTable :: struct {
	main:   proc(d: ^Draws) -> ^Draw_Group,
	shadow: proc(d: ^Draws) -> ^Draw_Group,
	target: proc(d: ^Draws, target: ^Target) -> ^Draw_Group,
	lend:   proc(d: ^Draws, at: Lend_At) -> Error,
}

Draw_Group_VTable :: struct {
	push:          proc(g: ^Draw_Group, mesh: ^Mesh, options: Draw_Options, blocks: [][]u8) -> Error,
	push_at:       proc(
		g: ^Draw_Group,
		mesh: ^Mesh,
		tile_id: Tile_Id,
		projection: ^Projection_Ubo,
		options: Draw_Options,
		blocks: [][]u8,
	) -> Error,
	set_block:     proc(g: ^Draw_Group, program: ^Program, buffer_name: string, bytes_: []u8) -> Error,
	set_composite: proc(g: ^Draw_Group, composite: Composite) -> Error,
}

After_Gpu_Ref_VTable :: struct {
	clone_handle: proc(r: ^After_Gpu_Ref) -> (after_gpu: ^After_Gpu, err: Error),
	push:         proc(r: ^After_Gpu_Ref, callback: support.Task(Gpu_End)) -> Error,
}

Hit_Cx_VTable :: struct {
	info:                         proc(cx: ^Hit_Cx) -> Hit_Info,
	evaluated:                    proc(cx: ^Hit_Cx) -> ^Evaluated_Layer,
	view:                         proc(cx: ^Hit_Cx) -> ^View,
	// nil means that there is no such ring: an implementation returns a non-nil
	// slice for an empty one.
	feature_ring:                 proc(cx: ^Hit_Cx, index: int) -> [][2]i16,
	eval_paint_f32:               proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error),
	eval_paint_bool:              proc(cx: ^Hit_Cx, slot: u32) -> (value: bool, err: Error),
	eval_paint_color:             proc(cx: ^Hit_Cx, slot: u32) -> (value: Color, err: Error),
	eval_paint_vec2:              proc(cx: ^Hit_Cx, slot: u32) -> (value: [2]f32, err: Error),
	eval_paint_rotation_degrees:  proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error),
	eval_paint_enum:              proc(cx: ^Hit_Cx, slot: u32) -> (value: u32, err: Error),
	eval_paint_string:            proc(
		cx: ^Hit_Cx,
		slot: u32,
		allocator: runtime.Allocator,
	) -> (
		value: string,
		err: Error,
	),
	eval_layout_f32:              proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error),
	eval_layout_bool:             proc(cx: ^Hit_Cx, slot: u32) -> (value: bool, err: Error),
	eval_layout_color:            proc(cx: ^Hit_Cx, slot: u32) -> (value: Color, err: Error),
	eval_layout_vec2:             proc(cx: ^Hit_Cx, slot: u32) -> (value: [2]f32, err: Error),
	eval_layout_rotation_degrees: proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error),
	eval_layout_enum:             proc(cx: ^Hit_Cx, slot: u32) -> (value: u32, err: Error),
	eval_layout_string:           proc(
		cx: ^Hit_Cx,
		slot: u32,
		allocator: runtime.Allocator,
	) -> (
		value: string,
		err: Error,
	),
	ground_height:                proc(cx: ^Hit_Cx, point: [2]i16) -> f64,
	translated_query_geometry:    proc(
		cx: ^Hit_Cx,
		translate: [2]f32,
		anchor: Alignment,
		allocator: runtime.Allocator,
	) -> (
		geometry: [][2]i16,
		err: Error,
	),
	plane_geometry:               proc(
		cx: ^Hit_Cx,
		elevation_m: f64,
		translate: [2]f32,
		anchor: Alignment,
		allocator: runtime.Allocator,
	) -> (
		geometry: [][2]i16,
		err: Error,
	),
	viewport_point:               proc(cx: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> (point: [2]f32, ok: bool),
	map_aligned_scale_at:         proc(cx: ^Hit_Cx, x: f64, y: f64) -> f64,
	pitch_scaled_size:            proc(
		cx: ^Hit_Cx,
		size: f32,
		point: [2]i16,
		elevation_m: f64,
		pitch_scale: Alignment,
		pitch_alignment: Alignment,
	) -> f32,
	shows:                        proc(cx: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> bool,
}

// What a `Frame_Query_Cx` reads.
Frame_Query_Cx_Read_Backend :: struct {
	using vtable: ^Frame_Query_Cx_Read_Backend_VTable,
}

Frame_Query_Cx_Read_Backend_VTable :: struct {
	evaluated:         proc(backend: ^Frame_Query_Cx_Read_Backend) -> ^Evaluated_Layer,
	view:              proc(backend: ^Frame_Query_Cx_Read_Backend) -> ^View,
	geometry:          proc(backend: ^Frame_Query_Cx_Read_Backend) -> []Screen_Point,
	has_ground:        proc(backend: ^Frame_Query_Cx_Read_Backend) -> bool,
	ground_height:     proc(backend: ^Frame_Query_Cx_Read_Backend, tile_id: Tile_Id, x: f32, y: f32) -> f32,
	ground_visibility: proc(
		backend: ^Frame_Query_Cx_Read_Backend,
		tile_id: Tile_Id,
		x: f64,
		y: f64,
		elevation_m: f64,
	) -> f64,
}

// Where a `Frame_Query_Cx` puts the features that a query finds.
Frame_Query_Cx_Backend :: struct {
	using vtable: ^Frame_Query_Cx_Backend_VTable,
}

Frame_Query_Cx_Backend_VTable :: struct {
	push_feature_json:  proc(backend: ^Frame_Query_Cx_Backend, geojson_feature: string) -> Error,
	push_point_feature: proc(backend: ^Frame_Query_Cx_Backend, position: Lat_Lng) -> Error,
}

// Source backend

Tile_Request_VTable :: struct {
	// Consumes and frees `request`.
	deliver: proc(request: ^Tile_Request, response: Tile_Response) -> Error,
	// Destroys the implementation and frees it.
	destroy: proc(request: ^Tile_Request),
}
