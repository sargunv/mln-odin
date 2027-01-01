package mln_ffi_c

@(require) import "core:slice" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:time" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
import mln_plugin_abi "mln:ffi/plugin_abi"
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
import mln_style "mln:style"
@(require) import "mln:support" // feature: plugins
@(require) import mln_wire "mln:wire" // feature: plugins

// Host context wrappers and RPC handlers for evaluated layers, views, frames,
// tiles, buckets, tile-worker geometry building, and decoded resources.

when FEATURE_PLUGINS {
	// Host wrapper types stored as borrowed entries during synchronous callbacks.
	//
	// Each is built on the stack for one call, and must not move while a handle
	// names it.

	@(private)
	Host_Tile :: struct {
		frame_tile:     mln_engine.Dynamic_Frame_Tile,
		paint_vertices: mln_engine.Paint_Vertex_Cache, // Owned.
	}

	@(private)
	host_tile_destroy :: proc(self: ^Host_Tile) {
		mln_engine.paint_vertex_cache_destroy(&self.paint_vertices)
	}

	// A `Host_Tile` of each of `tiles`, in memory from `allocator`; free it with
	// `host_tiles_destroy`.
	@(private = "file", require_results)
	host_tiles_make :: proc(
		tiles: []mln_engine.Dynamic_Frame_Tile,
		allocator := context.allocator,
	) -> [dynamic]Host_Tile {
		made := make([dynamic]Host_Tile, 0, len(tiles), allocator)
		for tile in tiles {
			append(&made, Host_Tile{frame_tile = tile})
		}
		return made
	}

	@(private = "file")
	host_tiles_destroy :: proc(tiles: ^[dynamic]Host_Tile) {
		support.destroy_all(tiles[:], host_tile_destroy)
		delete(tiles^)
		tiles^ = nil
	}

	@(private)
	Host_Update_Cx :: struct {
		evaluated:       ^mln_engine.Dynamic_Evaluated_Layer, // Borrowed: valid until the call returns.
		source_max_zoom: Maybe(u8),
		tiles:           [dynamic]Host_Tile, // Owned.
		raw_cx:          ^mln_engine.Dynamic_Update_Cx, // Borrowed: valid until the call returns.
	}

	// Borrows `cx` and `tiles`. Returns memory from `allocator`; free it with
	// `host_update_cx_destroy`.
	@(private, require_results)
	host_update_cx_make :: proc(
		cx: ^mln_engine.Dynamic_Update_Cx,
		tiles: []mln_engine.Dynamic_Frame_Tile,
		allocator := context.allocator,
	) -> Host_Update_Cx {
		return {
			evaluated = cx.values.evaluated,
			source_max_zoom = mln_engine.dynamic_update_cx_source_max_zoom(cx),
			tiles = host_tiles_make(tiles, allocator),
			raw_cx = cx,
		}
	}

	@(private)
	host_update_cx_destroy :: proc(self: ^Host_Update_Cx) {
		host_tiles_destroy(&self.tiles)
	}

	@(private)
	Host_Tile_Cx :: struct {
		evaluated:       ^mln_engine.Dynamic_Evaluated_Layer, // Borrowed: valid until the call returns.
		frame:           ^mln_engine.Layer_Frame, // Borrowed: valid until the call returns.
		tile:            Host_Tile, // Owned.
		res:             ^mln_engine.Resources, // Borrowed: valid until the call returns.
		paint_resources: ^mln_engine.Paint_Resources, // Borrowed: valid until the call returns.
	}

	// Borrows `cx` and `tile`. Free it with `host_tile_cx_destroy`.
	@(private, require_results)
	host_tile_cx_make :: proc(cx: ^mln_engine.Dynamic_Tile_Cx, tile: ^mln_engine.Dynamic_Frame_Tile) -> Host_Tile_Cx {
		return {
			evaluated = cx.values.evaluated,
			frame = cx.frame,
			tile = Host_Tile{frame_tile = tile^},
			res = &cx.res,
			paint_resources = cx.paint_resources,
		}
	}

	@(private)
	host_tile_cx_destroy :: proc(self: ^Host_Tile_Cx) {
		host_tile_destroy(&self.tile)
	}

	@(private)
	Host_Prepare_Cx :: struct {
		evaluated:       ^mln_engine.Dynamic_Evaluated_Layer, // Borrowed: valid until the call returns.
		frame:           ^mln_engine.Layer_Frame, // Borrowed: valid until the call returns.
		tiles:           [dynamic]Host_Tile, // Owned.
		picked:          []mln_engine.Overscaled_Tile_ID, // Borrowed: valid until the call returns.
		images:          ^mln_engine.Image_Store, // Borrowed: valid until the call returns.
		res:             ^mln_engine.Resources, // Borrowed: valid until the call returns.
		paint_resources: ^mln_engine.Paint_Resources, // Borrowed: valid until the call returns.
		raw_cx:          ^mln_engine.Dynamic_Prepare_Cx, // Borrowed: valid until the call returns.
	}

	// Borrows `cx` and `tiles`. Returns memory from `allocator`; free it with
	// `host_prepare_cx_destroy`.
	@(private, require_results)
	host_prepare_cx_make :: proc(
		cx: ^mln_engine.Dynamic_Prepare_Cx,
		tiles: []mln_engine.Dynamic_Frame_Tile,
		allocator := context.allocator,
	) -> Host_Prepare_Cx {
		return {
			evaluated = cx.values.evaluated,
			frame = cx.frame,
			tiles = host_tiles_make(tiles, allocator),
			picked = cx.picked,
			images = cx.images,
			res = &cx.res,
			paint_resources = cx.paint_resources,
			raw_cx = cx,
		}
	}

	@(private)
	host_prepare_cx_destroy :: proc(self: ^Host_Prepare_Cx) {
		host_tiles_destroy(&self.tiles)
	}

	// Always behind a reference, and read-only. Crosses threads.
	@(private)
	Host_Loaded_Resource :: struct {
		using arc: support.Arc,
		inner:     ^mln_engine.Decoded_Resource, // Strong.
		resource:  support.Weak(mln_engine.Layer_Resource), // Weak.
	}

	@(private)
	host_loaded_resource_destroy :: proc(self: ^Host_Loaded_Resource) {
		support.arc_release(self.inner)
		support.weak_release(&self.resource)
	}

	// Takes ownership of the strong reference `inner`, and borrows `resource`.
	@(private = "file")
	reply_loaded_resource :: proc(
		owner: Handle_Owner,
		id: u64,
		inner: ^mln_engine.Decoded_Resource,
		resource: ^mln_engine.Layer_Resource,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		buffer_count := u32(len(inner.buffers))
		image_count := u32(len(inner.images))
		handle := next_handle()
		// The table that keeps it outlives `context.allocator`, and any thread
		// may release it.
		loaded := support.arc_create(
			Host_Loaded_Resource{inner = inner, resource = support.arc_downgrade(resource)},
			host_loaded_resource_destroy,
			support.process_allocator(),
		)
		global := global_handles()
		if sync.guard(&global.mutex) {
			owned_handle_map_insert(&global.global_handle_tables.loaded_resources, owner, handle, loaded)
		}
		meta: Maybe(mln_plugin_abi.Loaded_Resource_Meta) = mln_plugin_abi.Loaded_Resource_Meta {
			handle       = handle,
			id           = id,
			buffer_count = buffer_count,
			image_count  = image_count,
		}
		return host_reply_wire(&meta)
	}

	// Borrowed handle lookup helpers: what each returns is borrowed until the
	// enclosing synchronous callback returns.

	// What the value owns, and the error, live in temp memory.
	@(private)
	decode_req :: proc($T: typeid, bytes_: []u8) -> (value: T, err: Error) {
		decoded, abi_err := mln_plugin_abi.decode_wire(T, bytes_, context.temp_allocator)
		return decoded, abi_error(abi_err)
	}

	// The reply that there is no `T`.
	@(private = "file")
	none_reply :: proc($T: typeid) -> (reply: Host_Reply, err: Error) {
		none: Maybe(T)
		return host_reply_wire(&none)
	}

	// What `handle` names on the calling thread, if that is a `T`: a `<name>`, as the
	// error calls it.
	@(private)
	borrow_entry :: proc($T: typeid, handle: u64, name: string) -> (value: T, err: Error) {
		if entry, found := lookup_borrowed(handle); found {
			if v, ok := entry.(T); ok {
				return v, nil
			}
		}
		return nil, error_invalid_argumentf("invalid %s handle %d", name, handle)
	}

	@(private)
	borrow_evaluated_layer :: proc(handle: u64) -> (layer: ^mln_engine.Dynamic_Evaluated_Layer, err: Error) {
		return borrow_entry(^mln_engine.Dynamic_Evaluated_Layer, handle, "evaluated_layer")
	}

	@(private)
	borrow_evaluate_cx :: proc(handle: u64) -> (parameters: ^mln_style.Property_Evaluation_Parameters, err: Error) {
		return borrow_entry(^mln_style.Property_Evaluation_Parameters, handle, "evaluate_cx")
	}

	@(private)
	borrow_frame :: proc(handle: u64) -> (frame: ^mln_engine.Layer_Frame, err: Error) {
		return borrow_entry(^mln_engine.Layer_Frame, handle, "frame")
	}

	@(private = "file")
	borrow_view :: proc(handle: u64) -> (view: ^mln_engine.View, err: Error) {
		return borrow_entry(^mln_engine.View, handle, "view")
	}

	@(private = "file")
	borrow_tile :: proc(handle: u64) -> (tile: ^Host_Tile, err: Error) {
		return borrow_entry(^Host_Tile, handle, "tile")
	}

	@(private = "file")
	borrow_bucket :: proc(handle: u64) -> (bucket: ^mln_engine.Dynamic_Bucket, err: Error) {
		entry := borrow_entry(Borrowed_Entry_Tile_Geometry, handle, "tile_geometry") or_return
		return (^mln_engine.Dynamic_Bucket)(entry), nil
	}

	@(private = "file")
	borrow_update_cx :: proc(handle: u64) -> (cx: ^Host_Update_Cx, err: Error) {
		return borrow_entry(^Host_Update_Cx, handle, "update_cx")
	}

	@(private = "file")
	borrow_prepare_cx :: proc(handle: u64) -> (cx: ^Host_Prepare_Cx, err: Error) {
		return borrow_entry(^Host_Prepare_Cx, handle, "prepare_cx")
	}

	@(private = "file")
	borrow_build_cx :: proc(handle: u64) -> (cx: ^mln_engine.Engine_Tile_Build_Cx, err: Error) {
		return borrow_entry(^mln_engine.Engine_Tile_Build_Cx, handle, "tile_build_cx")
	}

	@(private = "file")
	borrow_bucket_builder :: proc(handle: u64) -> (bucket: ^mln_engine.Dynamic_Bucket, err: Error) {
		entry := borrow_entry(Borrowed_Entry_Tile_Geometry_Builder, handle, "tile_geometry_builder") or_return
		return (^mln_engine.Dynamic_Bucket)(entry), nil
	}

	@(private = "file")
	borrow_resource_builder :: proc(handle: u64) -> (builder: ^mln_engine.Resource_Decode_Builder, err: Error) {
		return borrow_entry(^mln_engine.Resource_Decode_Builder, handle, "resource_builder")
	}

	@(private, require_results)
	projection_ubo_to_wire :: proc(ubo: mln_gfx.Projection_UBO) -> mln_plugin_abi.Wire_Projection_Ubo {
		return {
			matrix_ = ubo.matrix_,
			fallback_matrix = ubo.fallback_matrix,
			tile_mercator_coords = ubo.tile_mercator_coords,
			clipping_plane = ubo.clipping_plane,
			projection_transition = ubo.projection_transition,
			depth_offset = ubo.depth_offset,
			translate = ubo.translate,
			anchor = ubo.anchor,
			anchor_angles = ubo.anchor_angles,
		}
	}

	@(private, require_results)
	projection_ubo_from_wire :: proc(ubo: mln_plugin_abi.Wire_Projection_Ubo) -> mln_gfx.Projection_UBO {
		return {
			matrix_ = ubo.matrix_,
			fallback_matrix = ubo.fallback_matrix,
			tile_mercator_coords = ubo.tile_mercator_coords,
			clipping_plane = ubo.clipping_plane,
			projection_transition = ubo.projection_transition,
			depth_offset = ubo.depth_offset,
			translate = ubo.translate,
			anchor = ubo.anchor,
			anchor_angles = ubo.anchor_angles,
		}
	}

	@(private = "file")
	wire_lat_lng :: proc(ll: mln_plugin_abi.Wire_Lat_Lng) -> (value: mln_style.Lat_Lng, err: Error) {
		lat_lng, geo_err := mln_style.lat_lng_make(ll.latitude, ll.longitude)
		if geo_err != nil {
			return {}, error_invalid_argument(geo_err.message)
		}
		return lat_lng, nil
	}

	// 0x0200: Evaluated layer

	@(private)
	evaluated_layer_id :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		layer := borrow_evaluated_layer(handle) or_return
		value := mln_plugin_abi.String_Reply {
			value = layer.style.id,
		}
		return host_reply_wire(&value)
	}

	// The key of a map property in `payload`. Borrowed: valid while `payload` is.
	@(private = "file")
	map_key :: proc(payload: []u8) -> (key: string, err: Error) {
		if _, ok := support.utf8_validate(payload); !ok {
			return "", error_invalid_argument("map key must be valid UTF-8")
		}
		return string(payload), nil
	}

	// The entry `key` of the map property in `slot` as a `kind`,
	// `Property_Value_Reply_None` where it has none. A string lives in temp memory.
	@(private = "file")
	eval_paint_map_entry :: proc(
		layer: ^mln_engine.Dynamic_Evaluated_Layer,
		slot: u32,
		key: string,
		kind: mln_plugin_abi.Layout_Value_Kind,
	) -> (
		value: mln_plugin_abi.Property_Value_Reply,
		err: Error,
	) {
		switch kind {
		case .F32:
			entry, eval_err := mln_engine.eval_paint_map_f32(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return v, nil
			}
		case .Bool:
			entry, eval_err := mln_engine.eval_paint_map_bool(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return v, nil
			}
		case .Color:
			entry, eval_err := mln_engine.eval_paint_map_color(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return wire_color_from_plugin(v), nil
			}
		case .Vec2:
			entry, eval_err := mln_engine.eval_paint_map_vec2(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return wire_vec2_from_plugin(v), nil
			}
		case .Lat_Lng:
			entry, eval_err := mln_engine.eval_paint_map_lat_lng(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return wire_lat_lng_from_plugin(v), nil
			}
		case .Rotation_Degrees:
			entry, eval_err := mln_engine.eval_paint_map_rotation_degrees(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return v, nil
			}
		case .String:
			entry, eval_err := mln_engine.eval_paint_map_string(layer, slot, key, context.temp_allocator)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return v, nil
			}
		case .Enum:
			entry, eval_err := mln_engine.eval_paint_map_enum(layer, slot, key)
			plugin_error(eval_err) or_return
			if v, ok := entry.?; ok {
				return v, nil
			}
		}
		return mln_plugin_abi.Property_Value_Reply_None{}, nil
	}

	@(private)
	evaluated_layer_paint :: proc(handle: u64, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		layer := borrow_evaluated_layer(handle) or_return
		decoded := decode_req(mln_plugin_abi.Evaluated_Paint_Req, req) or_return

		value: mln_plugin_abi.Property_Value_Reply
		switch query in decoded.query {
		case mln_plugin_abi.Evaluated_Paint_Query_Is_Constant:
			value = mln_engine.eval_paint_is_constant(layer, decoded.slot)
		case mln_plugin_abi.Evaluated_Paint_Query_F32:
			v, eval_err := mln_engine.eval_paint_f32(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = v
		case f32:
			v, eval_err := mln_engine.eval_paint_f32_constant_or(layer, decoded.slot, query)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_Bool:
			v, eval_err := mln_engine.eval_paint_bool(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_Color:
			v, eval_err := mln_engine.eval_paint_color(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = wire_color_from_plugin(v)
		case mln_plugin_abi.Wire_Color:
			rgba := mln_style.color_straight_rgba(to_color(query) or_return)
			fallback := mln_plugin.Color{rgba[0], rgba[1], rgba[2], rgba[3]}
			v, eval_err := mln_engine.eval_paint_color_constant_or(layer, decoded.slot, fallback)
			plugin_error(eval_err) or_return
			value = wire_color_from_plugin(v)
		case mln_plugin_abi.Evaluated_Paint_Query_Vec2:
			v, eval_err := mln_engine.eval_paint_vec2(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = wire_vec2_from_plugin(v)
		case mln_plugin_abi.Evaluated_Paint_Query_Lat_Lng:
			v, eval_err := mln_engine.eval_paint_lat_lng(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = wire_lat_lng_from_plugin(v)
		case mln_plugin_abi.Evaluated_Paint_Query_Rotation_Degrees:
			v, eval_err := mln_engine.eval_paint_rotation_degrees(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_String:
			v, eval_err := mln_engine.eval_paint_str(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_Enum:
			v, eval_err := mln_engine.eval_paint_enum(layer, decoded.slot)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_Map_Keys:
			v, eval_err := mln_engine.eval_paint_map_keys(layer, decoded.slot, context.temp_allocator)
			plugin_error(eval_err) or_return
			value = v
		case mln_plugin_abi.Evaluated_Paint_Query_Map_Is_Constant:
			key := map_key(payload) or_return
			value = mln_engine.eval_paint_map_is_constant(layer, decoded.slot, key)
		case mln_plugin_abi.Layout_Value_Kind:
			key := map_key(payload) or_return
			value = eval_paint_map_entry(layer, decoded.slot, key, query) or_return
		}
		return host_reply_wire(&value)
	}

	// 0x0300: View & frame

	@(private)
	view_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		size := mln_engine.view_size(v)
		info := mln_plugin_abi.Wire_View_Info {
			width                     = size.width,
			height                    = size.height,
			zoom                      = mln_engine.view_zoom(v),
			integer_zoom              = mln_engine.view_integer_zoom(v),
			angle_rad                 = -mln_engine.view_bearing_rad(v),
			pitch_rad                 = mln_engine.view_pitch(v),
			camera_to_center_distance = mln_engine.view_camera_to_center_distance(v),
			is_globe                  = mln_engine.view_is_globe(v),
			world_wraps               = mln_style.world_mapping_wraps(mln_engine.view_world(v)),
			center                    = from_lat_lng(mln_engine.view_center(v, .Unwrapped)),
			roll_rad                  = mln_engine.view_roll(v),
			fov_rad                   = mln_engine.view_fov(v),
		}
		return host_reply_wire(&info)
	}

	@(private)
	view_eye_world :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		eye := ([3]f64)(mln_engine.view_eye_position(v))
		return host_reply_wire(&eye)
	}

	@(private)
	view_world_from_lat_lng :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		lat_lng := wire_lat_lng(decode_req(mln_plugin_abi.Wire_Lat_Lng, req) or_return) or_return
		world := mln_style.world_mapping_world_from_lat_lng(mln_engine.view_world(v), &lat_lng)
		return host_reply_wire(&world)
	}

	@(private)
	view_lat_lng_near_center :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		lat_lng := wire_lat_lng(decode_req(mln_plugin_abi.Wire_Lat_Lng, req) or_return) or_return
		near := from_lat_lng(mln_engine.view_lat_lng_near_center(v, &lat_lng))
		return host_reply_wire(&near)
	}

	@(private)
	view_ground_meters_per_world_unit :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		lat_lng := wire_lat_lng(decode_req(mln_plugin_abi.Wire_Lat_Lng, req) or_return) or_return
		m := mln_engine.view_ground_meters_per_world_unit_at(v, &lat_lng)
		return host_reply_wire(&m)
	}

	@(private)
	view_world_copies :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		wraps := mln_engine.visible_world_copies(v, context.temp_allocator)
		return host_reply_wire(&wraps)
	}

	@(private)
	view_project_tile_point :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		decoded := decode_req(mln_plugin_abi.Project_Tile_Point_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		projector := mln_engine.tile_projector_make(v, tile)
		point := [2]f64{decoded.x, decoded.y}
		projected := mln_engine.tile_projector_project_as_drawn(&projector, &point, decoded.elevation_m)
		value := mln_plugin_abi.Wire_Projected_Point {
			clip_x                      = projected.point.x,
			clip_y                      = projected.point.y,
			signed_distance_from_camera = projected.signed_distance_from_camera,
			occluded                    = projected.occluded,
		}
		return host_reply_wire(&value)
	}

	@(private)
	view_map_aligned_scale_at :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Point_F64_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		projector := mln_engine.tile_projector_make(v, tile)
		point := [2]f64{decoded.x, decoded.y}
		scale := mln_engine.tile_projector_map_aligned_scale_at(&projector, &point)
		return host_reply_wire(&scale)
	}

	@(private)
	view_globe_extrude_scale :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		tile := unwrapped_tile_id(decode_req(mln_plugin_abi.Wire_Tile_Id, req) or_return) or_return
		scale := mln_engine.globe_extrude_scale(v, tile)
		return host_reply_wire(&scale)
	}

	@(private)
	view_tile_unit_translation :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Unit_Translation_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		anchor := to_translate_anchor_wire(decoded.anchor)
		translate := [2]f32{decoded.translate.x, decoded.translate.y}
		t := mln_engine.render_tile_tile_unit_translation(tile, translate, anchor, v)
		value := mln_plugin_abi.Wire_Vec2{t[0], t[1]}
		return host_reply_wire(&value)
	}

	@(private)
	view_tile_ground_frame :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Point_F64_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		frame: Maybe(mln_plugin_abi.Wire_Ground_Frame)
		point := [2]f64{decoded.x, decoded.y}
		if f, ok := mln_style.world_mapping_tile_ground_frame(mln_engine.view_world(v), &tile.canonical, point); ok {
			east := [2]f32{f32(f.east.x), f32(f.east.y)}
			north := [2]f32{f32(f.north.x), f32(f.north.y)}
			if support.is_finite(east) && support.is_finite(north) {
				frame = mln_plugin_abi.Wire_Ground_Frame {
					east  = {east.x, east.y},
					north = {north.x, north.y},
				}
			}
		}
		return host_reply_wire(&frame)
	}

	@(private)
	view_height_meters_per_world_unit :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		v := borrow_view(handle) or_return
		center := mln_engine.view_center(v, .Unwrapped)
		m := mln_style.world_mapping_height_meters_per_world_unit(mln_engine.view_world(v), &center)
		return host_reply_wire(&m)
	}

	@(private)
	frame_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		size := frame.renderable_size
		time_point_ns: Maybe(i64)
		if time_point, ok := frame.time_point.?; ok {
			time_point_ns = mln_style.instant_to_ns(time_point)
		}
		value: mln_plugin_abi.Frame_Meta_Reply
		value.info = {
			width                       = size.width,
			height                      = size.height,
			pixel_ratio                 = frame.pixel_ratio,
			pixel_scale                 = frame.transform_params.pixel_scale,
			pixels_to_gl_units          = frame.pixels_to_gl_units,
			camera_moving               = frame.camera_moving,
			terrain                     = frame.terrain,
			composites_with_frame_depth = frame.composites_with_frame_depth,
			drape_lit                   = mln_engine.layer_frame_drape_lit(frame),
			has_ground                  = frame.ground != nil,
			time_point_ns               = time_point_ns,
			placement_fade              = frame.placement_fade,
		}
		light := frame.light
		light_anchor := mln_style.evaluated_uniform(&light.anchor)
		position := mln_style.position_cartesian(mln_style.evaluated_uniform(&light.position))
		if light_anchor == .Planet {
			position = mln_engine.light_position(light, &frame.transform_params.view)
		}
		value.light = {
			anchor    = .Viewport if light_anchor == .Viewport else .Map,
			position  = position,
			color     = from_color(mln_style.evaluated_uniform(&light.color)),
			intensity = mln_style.evaluated_uniform(&light.intensity),
		}
		if color, intensity, ok := mln_style.light_properties_ambient(light); ok {
			value.light.ambient = mln_plugin_abi.Wire_Ambient_Light {
				color     = from_color(color),
				intensity = intensity,
			}
		}
		if s := frame.shadow; s != nil {
			p := s.fit.params
			rx := s.fit.frame_receiver
			value.shadow = mln_plugin_abi.Wire_Shadow_Frame {
				intensity        = p.intensity,
				ground_darkening = p.ground_darkening,
				depth_bias       = p.depth_bias,
				penumbra         = p.penumbra,
				texel_size       = p.texel_size,
				flat_z           = rx.flat_z,
				globe_rows       = rx.globe_rows,
			}
		}
		value.view_handle = push_borrowed(frame.view) or_return
		return host_reply_wire(&value)
	}

	@(private = "file", require_results)
	to_tile_transform :: proc(t: mln_plugin_abi.Wire_Tile_Transform) -> mln_engine.Tile_Transform {
		tile_matrix: mln_engine.Tile_Matrix
		switch t.matrix_ {
		case .Main:
			tile_matrix = .Main
		case .Near_Clipped:
			tile_matrix = .Near_Clipped
		case .Pixel_Aligned:
			tile_matrix = .Pixel_Aligned
		}
		return {translate = t.translate, anchor = to_translate_anchor_wire(t.translate_anchor), matrix_ = tile_matrix}
	}

	@(private)
	frame_tile_projection :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Projection_Req, req) or_return
		t := decoded.transform
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		ubo := mln_engine.tile_projection_ubo_with_depth(
			tile,
			frame,
			to_tile_transform(t),
			t.volume_depth,
			f64(t.depth_setback),
		)
		value := projection_ubo_to_wire(ubo)
		return host_reply_wire(&value)
	}

	@(private)
	frame_camera_relative_projection :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		decoded := decode_req(mln_plugin_abi.Camera_Relative_Projection_Req, req) or_return
		projection := mln_engine.camera_relative_projection(frame, decoded.origin_world, decoded.volume_depth)
		return host_reply_wire(&projection)
	}

	@(private)
	frame_ground_height :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		decoded := decode_req(mln_plugin_abi.Ground_Height_F32_Req, req) or_return
		height: f32
		if ground := frame.ground; ground != nil {
			tile := unwrapped_tile_id(decoded.tile_id) or_return
			tile_ground := mln_engine.frame_ground_tile(ground, tile)
			height = mln_engine.tile_ground_height(&tile_ground, {decoded.x, decoded.y})
		}
		return host_reply_wire(&height)
	}

	@(private)
	frame_ground_depth_texture :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		depth: Maybe(mln_engine.Texture)
		if ground := frame.ground; ground != nil {
			if tex := mln_engine.frame_ground_depth(ground); tex != nil {
				depth = mln_engine.store_shared_clone(tex)
			}
		}
		return optional_texture_reply(owner, depth)
	}

	@(private)
	frame_collision_shapes :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		tested_shapes := frame.collision_shapes
		shapes := make([dynamic]mln_plugin_abi.Wire_Collision_Shape, 0, len(tested_shapes), context.temp_allocator)
		for tested in tested_shapes {
			kind: mln_plugin_abi.Wire_Collision_Shape_Kind
			switch shape in tested.shape {
			case mln_engine.Grid_Aabb:
				kind = mln_plugin_abi.Wire_Collision_Shape_Kind_Box {
					min = {shape.min.x, shape.min.y},
					max = {shape.max.x, shape.max.y},
				}
			case mln_engine.Shape_Circle:
				kind = mln_plugin_abi.Wire_Collision_Shape_Kind_Circle {
					center = {shape.center.x, shape.center.y},
					radius = shape.radius,
				}
			}
			append(&shapes, mln_plugin_abi.Wire_Collision_Shape{kind = kind, placed = tested.placed})
		}
		return host_reply_wire(&shapes)
	}

	// The shadow of `frame`, which must have one. Borrowed: valid while `frame` is.
	@(private = "file")
	active_shadow :: proc(frame: ^mln_engine.Layer_Frame) -> (shadow: ^mln_engine.Frame_Shadow, err: Error) {
		if frame.shadow == nil {
			return nil, error_make(.Invalid_State, "shadows are not active for this frame")
		}
		return frame.shadow, nil
	}

	@(private)
	frame_shadow_map_texture :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		shadow := active_shadow(frame) or_return
		info := insert_texture_handle(owner, mln_engine.store_shared_clone(&shadow.map_))
		return host_reply_wire(&info)
	}

	@(private)
	frame_shadow_caster_projection :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Projection_Req, req) or_return
		shadow := active_shadow(frame) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		ubo := mln_engine.frame_shadow_caster_projection(shadow, tile, to_tile_transform(decoded.transform))
		value := projection_ubo_to_wire(ubo)
		return host_reply_wire(&value)
	}

	@(private)
	frame_shadow_tile_receiver :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		frame := borrow_frame(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Projection_Req, req) or_return
		shadow := active_shadow(frame) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		rx := mln_engine.frame_shadow_tile_receiver(shadow, tile, to_tile_transform(decoded.transform))
		value := mln_plugin_abi.Wire_Shadow_Tile_Receiver {
			flat  = rx.flat,
			globe = rx.globe,
		}
		return host_reply_wire(&value)
	}

	// 0x0400: Tile & tile geometry

	// The geometry of `tile`, if it has one. Borrowed: valid until the frame ends.
	@(private = "file")
	tile_geometry :: proc(tile: ^Host_Tile) -> (geometry: mln_engine.Dynamic_Tile_Data_Geometry, ok: bool) {
		return tile.frame_tile.data.(mln_engine.Dynamic_Tile_Data_Geometry)
	}

	@(private)
	tile_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		data_passes: u32
		if mln_engine.dynamic_frame_tile_has_data_for_pass(&tile.frame_tile, .Opaque) {
			data_passes |= mln_plugin_abi.RENDER_PASS_OPAQUE
		}
		if mln_engine.dynamic_frame_tile_has_data_for_pass(&tile.frame_tile, .Translucent) {
			data_passes |= mln_plugin_abi.RENDER_PASS_TRANSLUCENT
		}
		geometry_handle, placement_version: u64
		if geometry, ok := tile_geometry(tile); ok {
			geometry_handle = push_borrowed(Borrowed_Entry_Tile_Geometry(geometry.bucket)) or_return
			placement_version = tile.frame_tile.placement_version
		}
		value := mln_plugin_abi.Tile_Info_Reply {
			id                = from_overscaled_tile_id(mln_engine.dynamic_frame_tile_id(&tile.frame_tile)),
			draw_id           = from_overscaled_tile_id(mln_engine.dynamic_frame_tile_draw_id(&tile.frame_tile)),
			shadow_only       = tile.frame_tile.tile.shadow_only,
			render_passes     = passes_to_flags(mln_engine.dynamic_frame_tile_render_passes(&tile.frame_tile)),
			data_passes       = data_passes,
			geometry_handle   = geometry_handle,
			placement_version = placement_version,
		}
		return host_reply_wire(&value)
	}

	@(private)
	tile_geometry_vertices :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		data, has_geometry := tile_geometry(tile)
		if !has_geometry {
			return none_reply(u64)
		}
		index := int(decoded.value)
		if index >= len(data.bucket.vertices) {
			return none_reply(u64)
		}
		buf, uploaded := mln_engine.bucket_vertices(data.geometry, &data.bucket.vertices[index].bytes)
		if !uploaded {
			return none_reply(u64)
		}
		buf_handle := Maybe(u64)(insert_render_handle(owner, buf, vertex_buffers_of))
		return host_reply_wire(&buf_handle)
	}

	@(private)
	tile_geometry_indexes :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		data, has_geometry := tile_geometry(tile)
		if !has_geometry {
			return none_reply(u64)
		}
		index := int(decoded.value)
		if index >= len(data.bucket.indexes) {
			return none_reply(u64)
		}
		buf, uploaded := mln_engine.bucket_indexes(data.geometry, &data.bucket.indexes[index])
		if !uploaded {
			return none_reply(u64)
		}
		buf_handle := Maybe(u64)(insert_render_handle(owner, buf, index_buffers_of))
		return host_reply_wire(&buf_handle)
	}

	// The map keys in `bytes_`, on the wire a list of slot and key. The list
	// lives in temp memory, and its keys are borrowed from `bytes_`.
	//
	// `mln_plugin_abi.decode_wire` takes no struct of another package, so this
	// reads the list with `mln_wire`'s own procs.
	@(private = "file")
	decode_map_keys :: proc(
		bytes_: []u8,
	) -> (
		keys: []mln_engine.Dynamic_Paint_Binders_Paint_With_Keys_Key,
		err: Error,
	) {
		read_keys :: proc(
			r: ^mln_wire.Reader,
		) -> (
			keys: []mln_engine.Dynamic_Paint_Binders_Paint_With_Keys_Key,
			ok: bool,
		) {
			count := mln_wire.reader_length(r) or_return
			keys = make([]mln_engine.Dynamic_Paint_Binders_Paint_With_Keys_Key, count, context.temp_allocator)
			for &entry in keys {
				slot := mln_wire.wire_read(u32, r) or_return
				key := mln_wire.read_str(r) or_return
				entry = {slot, key}
			}
			return keys, true
		}
		r := mln_wire.Reader {
			bytes = bytes_,
		}
		read, read_ok := read_keys(&r)
		if !read_ok {
			return nil, abi_error(mln_plugin_abi.Abi_Error_Wire_Decode(string(mln_wire.reader_error(&r))))
		}
		if len(r.bytes) != 0 {
			return nil, abi_error(mln_plugin_abi.Abi_Error_Wire_Decode("bytes after the end"))
		}
		return read, nil
	}

	@(private)
	tile_paint_attributes :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		tile := borrow_tile(handle) or_return
		decoded := decode_req(mln_plugin_abi.Tile_Paint_Attributes_Req, req) or_return
		keys: []mln_engine.Dynamic_Paint_Binders_Paint_With_Keys_Key
		if len(payload) != 0 {
			keys = decode_map_keys(payload) or_return
		}
		res := borrow_resources(decoded.resources_handle) or_return
		evaluated := borrow_evaluated_layer(decoded.evaluated_handle) or_return
		data, has_geometry := tile_geometry(tile)
		if !has_geometry {
			return none_reply(u64)
		}
		binders := mln_engine.layer_binders_get(&data.bucket.binders, evaluated.style.id)
		if binders == nil {
			return none_reply(u64)
		}
		Paint_Env :: struct {
			tile:     ^Host_Tile,
			geometry: ^mln_engine.Bucket_Geometry,
			res:      ^mln_engine.Resources,
		}
		env := Paint_Env{tile, data.geometry, res}
		paint := mln_engine.dynamic_paint_binders_paint_with_keys(
			binders,
			evaluated.style.layer_type,
			&evaluated.paint,
			keys,
			proc(
				buffer: ^mln_engine.Interleaved_Vertex_Buffer,
				depends: bool,
				env: ^Paint_Env,
			) -> (
				vertices: mln_engine.Vertex_Buffer,
				ok: bool,
			) {
				return mln_engine.paint_vertex_cache_resolve_with_resources(
					&env.tile.paint_vertices,
					env.res,
					env.geometry,
					buffer,
					depends,
				)
			},
			&env,
			// The table that keeps the attributes outlives `context.allocator`.
			support.heap_allocator(),
		)
		paint_handle := Maybe(u64)(insert_render_handle(owner, paint, paint_attributes_of))
		return host_reply_wire(&paint_handle)
	}

	@(private)
	tile_raster_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		raster, ok := tile.frame_tile.data.(mln_engine.Raster_Tile)
		if !ok {
			return none_reply(mln_plugin_abi.Raster_Tile_Meta)
		}
		// A plugin layer's source decodes its tiles to texels.
		img := mln_engine.raster_tile_pixels(raster)
		if img == nil {
			return {}, error_make(.Not_Found, "tile's texels are not in memory")
		}
		h := support.hasher_make()
		support.hasher_write_u64(&h, u64(mln_engine.raster_tile_id(raster)))
		meta: Maybe(mln_plugin_abi.Raster_Tile_Meta) = mln_plugin_abi.Raster_Tile_Meta {
			image_id = support.hasher_finish(&h),
			width    = img.size.width,
			height   = img.size.height,
		}
		return host_reply_wire_with_payload(&meta, slice.clone_to_dynamic(img.data[:]))
	}

	@(private)
	tile_resource :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		data, has_geometry := tile_geometry(tile)
		if !has_geometry {
			return none_reply(mln_plugin_abi.Loaded_Resource_Meta)
		}
		index := int(decoded.value)
		if index >= len(data.bucket.held) {
			return none_reply(mln_plugin_abi.Loaded_Resource_Meta)
		}
		resource := data.bucket.held[index]
		id, inner, loaded := mln_engine.layer_resource_loaded(resource)
		if !loaded {
			return none_reply(mln_plugin_abi.Loaded_Resource_Meta)
		}
		return reply_loaded_resource(owner, id, inner, resource)
	}

	@(private)
	tile_placement_states :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		tile := borrow_tile(handle) or_return
		placement_states := tile.frame_tile.placement_states
		states := make(
			[dynamic]mln_plugin_abi.Wire_Placement_Item_State,
			0,
			len(placement_states),
			context.temp_allocator,
		)
		for s in placement_states {
			append(&states, mln_plugin_abi.Wire_Placement_Item_State{opacity = s.opacity, placed = s.placed})
		}
		return host_reply_wire(&states)
	}

	@(private)
	tile_geometry_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket(handle) or_return
		value: mln_plugin_abi.Tile_Geometry_Info_Reply
		value.vertex_streams = make(
			[dynamic]mln_plugin_abi.Vertex_Stream_Info,
			0,
			len(bucket.vertices),
			context.temp_allocator,
		)
		for s in bucket.vertices {
			append(
				&value.vertex_streams,
				mln_plugin_abi.Vertex_Stream_Info{count = u32(s.vertex_count), stride = s.stride},
			)
		}
		value.index_counts = make([dynamic]u32, 0, len(bucket.indexes), context.temp_allocator)
		for &i in bucket.indexes {
			append(&value.index_counts, u32(mln_engine.geometry_list_len(&i)))
		}
		value.draw_ranges = make(
			[dynamic]mln_plugin_abi.Wire_Draw_Range,
			0,
			len(bucket.ranges),
			context.temp_allocator,
		)
		for r in bucket.ranges {
			append(
				&value.draw_ranges,
				mln_plugin_abi.Wire_Draw_Range {
					first_index = r.first_index,
					index_count = r.index_count,
					base_vertex = r.base_vertex,
					first_instance = r.first_instance,
					instance_count = r.instance_count,
				},
			)
		}
		value.max_elevation = bucket.max_elevation
		return host_reply_wire_with_payload(&value, slice.clone_to_dynamic(bucket.metadata[:]))
	}

	@(private)
	tile_geometry_binder_interpolation_factor :: proc(
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		bucket := borrow_bucket(handle) or_return
		layer_id, paint_slot, zoom, abi_err := mln_plugin_abi.decode_binder_interp_req_borrowed(req)
		abi_error(abi_err) or_return
		key: Maybe(string)
		if len(payload) != 0 {
			key = decode_req(string, payload) or_return
		}
		factor: f32
		if slot, ok := support.try_int_cast(u16, paint_slot); ok {
			if b := mln_engine.layer_binders_get(&bucket.binders, layer_id); b != nil {
				if k, has_key := key.?; has_key {
					factor = mln_engine.dynamic_paint_binders_map_interpolation_factor(b, slot, k, zoom)
				} else {
					factor = mln_engine.dynamic_paint_binders_interpolation_factor(b, slot, zoom)
				}
			}
		}
		return host_reply_wire(&factor)
	}

	@(private)
	tile_geometry_binder_statistics_max_f32 :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket(handle) or_return
		decoded := decode_req(mln_plugin_abi.Binder_Stats_Req, req) or_return
		slot, in_range := support.try_int_cast(u16, decoded.paint_slot)
		if !in_range {
			return {}, error_invalid_argument("paint_slot out of range")
		}
		max_f32: Maybe(f32)
		if b := mln_engine.layer_binders_get(&bucket.binders, decoded.layer_id); b != nil {
			max_f32 = mln_engine.dynamic_paint_binders_statistics_max_f32(b, slot)
		}
		return host_reply_wire(&max_f32)
	}

	// 0x0500: Update cx, prepare cx & paint resources

	// The new borrowed handles of `tiles`, in temp memory.
	@(private = "file")
	push_borrowed_tiles :: proc(tiles: []Host_Tile) -> (handles: [dynamic]u64, err: Error) {
		handles = make([dynamic]u64, 0, len(tiles), context.temp_allocator)
		for &tile in tiles {
			append(&handles, push_borrowed(&tile) or_return)
		}
		return handles, nil
	}

	@(private)
	update_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_update_cx(handle) or_return
		value := mln_plugin_abi.Update_Cx_Info_Reply {
			source_max_zoom = cx.source_max_zoom,
			tile_handles    = push_borrowed_tiles(cx.tiles[:]) or_return,
		}
		return host_reply_wire(&value)
	}

	@(private)
	update_cx_pick_tiles :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_update_cx(handle) or_return
		raw_tiles := decode_req([dynamic]mln_plugin_abi.Wire_Tile_Id, req) or_return
		parsed := make([dynamic]mln_engine.Overscaled_Tile_ID, 0, len(raw_tiles), context.temp_allocator)
		for raw in raw_tiles {
			append(&parsed, overscaled_tile_id(raw) or_return)
		}
		mln_engine.dynamic_update_cx_pick_tiles(cx.raw_cx, parsed[:])
		return {}, nil
	}

	@(private)
	update_cx_set_elevation_bounds :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_update_cx(handle) or_return
		min_elevation, max_elevation, abi_err := mln_plugin_abi.decode_f32_pair(req)
		abi_error(abi_err) or_return
		mln_engine.dynamic_update_cx_set_elevation_bounds(cx.raw_cx, min_elevation, max_elevation)
		return {}, nil
	}

	@(private)
	prepare_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		value: mln_plugin_abi.Prepare_Cx_Info_Reply
		value.resources_handle = push_borrowed(cx.res) or_return
		value.tile_handles = push_borrowed_tiles(cx.tiles[:]) or_return
		value.picked_tiles = make([dynamic]mln_plugin_abi.Wire_Tile_Id, 0, len(cx.picked), context.temp_allocator)
		for id in cx.picked {
			append(&value.picked_tiles, from_overscaled_tile_id(id))
		}
		size, kind := mln_engine.dynamic_prepare_cx_destination_info(cx.raw_cx)
		value.destination = {
			width        = size.width,
			height       = size.height,
			channel_type = from_channel_type(kind),
		}
		value.style_image_version = cx.raw_cx.style_image_version
		return host_reply_wire(&value)
	}

	@(private)
	prepare_cx_tile_resources :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		id := overscaled_tile_id(decode_req(mln_plugin_abi.Wire_Tile_Id, req) or_return) or_return
		tile_res: u64
		state := mln_engine.dynamic_prepare_cx_tile_state(cx.raw_cx, id)
		if tile_state, ok := &state.(Plugin_Tile_State); ok {
			tile_res = tile_state.handle
		}
		return u64_reply(tile_res), nil
	}

	@(private)
	prepare_cx_take_tile_changes :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		id := overscaled_tile_id(decode_req(mln_plugin_abi.Wire_Tile_Id, req) or_return) or_return
		changes := mln_engine.dynamic_prepare_cx_take_tile_changes(cx.raw_cx, id)
		flags: u32
		if changes.paint {
			flags |= 1 << 0
		}
		if changes.opacity {
			flags |= 1 << 1
		}
		if changes.dynamic_ {
			flags |= 1 << 2
		}
		if changes.sort {
			flags |= 1 << 3
		}
		value := mln_plugin_abi.U32_Reply {
			value = flags,
		}
		return host_reply_wire(&value)
	}

	@(private)
	prepare_cx_style_image :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Style_Image_Req, req) or_return
		mln_engine.dynamic_prepare_cx_record_image(cx.raw_cx, decoded.name)
		img := mln_engine.image_store_image(cx.images, decoded.name)
		if img == nil || (decoded.include_pixels && mln_style.style_image_is_dynamic(img)) {
			return none_reply(mln_plugin_abi.Wire_Style_Image_Info)
		}
		size := mln_style.style_image_size(img)
		info: Maybe(mln_plugin_abi.Wire_Style_Image_Info) = mln_plugin_abi.Wire_Style_Image_Info {
			width       = size.width,
			height      = size.height,
			pixel_ratio = img.pixel_ratio,
			sdf         = img.sdf,
		}
		pixels: [dynamic]u8
		if decoded.include_pixels {
			if static_pixels := mln_style.style_image_pixels(img); static_pixels != nil {
				pixels = slice.clone_to_dynamic(static_pixels.data[:])
			}
		}
		return host_reply_wire_with_payload(&info, pixels)
	}

	@(private)
	prepare_cx_read_shared_target :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		cx := borrow_prepare_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Name_Req, req) or_return
		texture: Maybe(mln_engine.Texture)
		if tex, ok := mln_engine.dynamic_prepare_cx_read_target(cx.raw_cx, decoded.name); ok {
			texture = tex
		}
		return optional_texture_reply(owner, texture)
	}

	@(private)
	prepare_cx_style_image_texture :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		cx := borrow_prepare_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Name_Req, req) or_return
		texture: Maybe(mln_engine.Texture)
		if tex, ok := mln_engine.dynamic_prepare_cx_style_image_texture(cx.raw_cx, decoded.name); ok {
			texture = tex
		}
		return optional_texture_reply(owner, texture)
	}

	@(private)
	prepare_cx_shared_target_info :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Name_Req, req) or_return
		info: Maybe(mln_plugin_abi.Wire_Shared_Target_Info)
		if size, kind, ok := mln_engine.dynamic_prepare_cx_target_info(cx.raw_cx, decoded.name); ok {
			info = mln_plugin_abi.Wire_Shared_Target_Info {
				width        = size.width,
				height       = size.height,
				channel_type = from_channel_type(kind),
			}
		}
		return host_reply_wire(&info)
	}

	@(private)
	prepare_cx_request_repaint :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_prepare_cx(handle) or_return
		delay_ns := decode_req(Maybe(u64), req) or_return
		if ns, ok := delay_ns.?; ok {
			delay := time.Duration(min(ns, u64(max(i64))))
			mln_engine.dynamic_prepare_cx_request_repaint_after(cx.raw_cx, delay)
		} else {
			mln_engine.dynamic_prepare_cx_request_repaint(cx.raw_cx)
		}
		return {}, nil
	}

	@(private)
	paint_resource :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		paint_resources: ^mln_engine.Paint_Resources
		if entry, found := lookup_borrowed(handle); found {
			#partial switch cx in entry {
			case ^Host_Tile_Cx:
				paint_resources = cx.paint_resources
			case ^Host_Prepare_Cx:
				paint_resources = cx.paint_resources
			}
		}
		if paint_resources == nil {
			return {}, error_invalid_argumentf("invalid tile_cx/prepare_cx handle %d", handle)
		}
		resource := mln_engine.paint_resources_get(paint_resources, decoded.value)
		if resource == nil {
			return none_reply(mln_plugin_abi.Loaded_Resource_Meta)
		}
		id, inner, loaded := mln_engine.layer_resource_loaded(resource)
		if !loaded {
			return none_reply(mln_plugin_abi.Loaded_Resource_Meta)
		}
		return reply_loaded_resource(owner, id, inner, resource)
	}

	// 0x0600: Tile build cx & tile geometry builder

	@(private)
	tile_build_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_build_cx(handle) or_return
		backend := &cx.tile_build_cx_backend
		count := mln_plugin.tile_build_cx_layer_count(backend)
		layer_handles := make([dynamic]u64, 0, count, context.temp_allocator)
		for index in 0 ..< count {
			if layer := mln_engine.engine_tile_build_cx_layer_ref(cx, index); layer != nil {
				append(&layer_handles, push_borrowed(layer) or_return)
			}
		}
		info := mln_plugin_abi.Tile_Build_Cx_Info_Reply {
			tile_id       = wire_tile_id_from_plugin(mln_plugin.tile_build_cx_tile_id(backend)),
			zoom          = mln_plugin.tile_build_cx_zoom(backend),
			mode          = wire_map_mode_from_plugin(mln_plugin.tile_build_cx_mode(backend)),
			pixel_ratio   = mln_plugin.tile_build_cx_pixel_ratio(backend),
			first_load    = mln_plugin.tile_build_cx_first_load(backend),
			feature_count = u32(mln_plugin.tile_build_cx_feature_count(backend)),
			layer_handles = layer_handles,
		}
		return host_reply_wire(&info)
	}

	@(private)
	tile_build_cx_eval_layout :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.Tile_Build_Eval_Layout_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		backend := &cx.tile_build_cx_backend
		layer_index := int(decoded.layer_index)
		property: mln_plugin_abi.Property_Value_Reply
		switch decoded.kind {
		case .F32:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_f32(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = v
		case .Bool:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_bool(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = v
		case .Color:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_color(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = wire_color_from_plugin(v)
		case .Vec2:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_vec2(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = wire_vec2_from_plugin(v)
		case .Lat_Lng:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_lat_lng(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = wire_lat_lng_from_plugin(v)
		case .Rotation_Degrees:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_rotation_degrees(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = v
		case .String:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_str(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = v
		case .Enum:
			v, eval_err := mln_plugin.tile_build_cx_eval_layout_enum(
				backend,
				layer_index,
				decoded.layout_slot,
				decoded.for_current_feature,
			)
			plugin_error(eval_err) or_return
			property = v
		}
		return host_reply_wire(&property)
	}

	@(private)
	tile_build_cx_eval_draw_resource :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.Tile_Build_Resource_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		index, eval_err := mln_plugin.tile_build_cx_eval_draw_resource(
			&cx.tile_build_cx_backend,
			int(decoded.layer_index),
			decoded.layout_slot,
			decoded.for_current_feature,
		)
		plugin_error(eval_err) or_return
		return host_reply_wire(&index)
	}

	@(private)
	tile_build_cx_eval_layout_resource :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.Tile_Build_Resource_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		found, eval_err := mln_plugin.tile_build_cx_eval_layout_resource(
			&cx.tile_build_cx_backend,
			int(decoded.layer_index),
			decoded.layout_slot,
			decoded.for_current_feature,
		)
		plugin_error(eval_err) or_return
		resource, ok := found.?
		if !ok {
			return none_reply(u64)
		}
		id := Maybe(u64)(u64(resource.id))
		return host_reply_wire_with_payload(&id, slice.clone_to_dynamic(resource.bytes))
	}

	@(private)
	tile_build_cx_load_feature :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		selected_index := int(decoded.value)
		info, load_err := mln_plugin.tile_build_cx_load_feature(
			&cx.tile_build_cx_backend,
			selected_index,
			context.temp_allocator,
		)
		plugin_error(load_err) or_return
		wire_info := mln_plugin_abi.Wire_Loaded_Feature_Info {
			feature_index = u32(info.feature_index),
			feature_type  = wire_feature_type_from_plugin(info.feature_type),
			ring_count    = u32(info.ring_count),
		}
		if id, ok := info.id.?; ok {
			wire_info.id = wire_feature_id_from_plugin(id)
		}
		return host_reply_wire(&wire_info)
	}

	@(private)
	tile_build_cx_feature_ring :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		if !mln_engine.engine_tile_build_cx_has_loaded_feature(cx) {
			return {}, error_invalid_state("no feature loaded; call load_feature first")
		}
		ring_index := int(decoded.value)
		ring, ok := mln_engine.engine_tile_build_cx_raw_feature_ring(cx, ring_index)
		present := mln_plugin_abi.Bool_Reply {
			value = ok,
		}
		if !ok {
			return host_reply_wire(&present)
		}
		payload := mln_plugin_abi.scratch_buf_take()
		reserve(&payload, len(ring) * 4)
		for p in ring {
			x, y := transmute([2]u8)i16le(p.x), transmute([2]u8)i16le(p.y)
			append(&payload, x[0], x[1], y[0], y[1])
		}
		return host_reply_wire_with_payload(&present, payload)
	}

	@(private)
	tile_build_cx_populate_binders :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		vertex_count := int(decoded.value)
		plugin_error(mln_plugin.tile_build_cx_populate_binders(&cx.tile_build_cx_backend, vertex_count)) or_return
		return {}, nil
	}

	@(private)
	tile_build_cx_index_current_feature :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_build_cx(handle) or_return
		plugin_error(mln_plugin.tile_build_cx_index_current_feature(&cx.tile_build_cx_backend)) or_return
		return {}, nil
	}

	@(private)
	tile_build_cx_depend_on_image :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.Name_Req, req) or_return
		cx := borrow_build_cx(handle) or_return
		name := decoded.name
		plugin_error(mln_plugin.tile_build_cx_depend_on_image(&cx.tile_build_cx_backend, name)) or_return
		return {}, nil
	}

	// The ground frames at the tile points of `payload` (`[2]i16` each), as
	// packed `[east_x, east_y, north_x, north_y]` (`f32`) per point: all NaN
	// where the point has none.
	@(private)
	tile_build_cx_ground_frames :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		points, abi_err := mln_plugin_abi.decode_i16_pairs(payload, context.temp_allocator)
		abi_error(abi_err) or_return
		cx := borrow_build_cx(handle) or_return
		frames := mln_engine.engine_tile_build_cx_raw_ground_frames(cx, points[:], context.temp_allocator)
		return Host_Reply{payload = mln_plugin_abi.encode_ground_frames(frames)}, nil
	}

	@(private)
	tile_geom_builder_add_vertices :: proc(handle: u64, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		decoded := decode_req(mln_plugin_abi.Add_Vertices_Req, req) or_return
		vertex_count := int(decoded.vertex_count)
		plugin_error(mln_engine.validate_vertex_bytes(payload, vertex_count, decoded.stride)) or_return
		bytes_ := slice.clone_to_dynamic(payload, bucket.allocator)
		idx := mln_engine.dynamic_bucket_add_vertices(bucket, bytes_, vertex_count, decoded.stride)
		value := mln_plugin_abi.U32_Reply {
			value = u32(idx),
		}
		return host_reply_wire(&value)
	}

	@(private)
	tile_geom_builder_add_indexes :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		indexes, abi_err := mln_plugin_abi.decode_u16_slice(payload, bucket.allocator)
		abi_error(abi_err) or_return
		idx := mln_engine.dynamic_bucket_add_indexes(bucket, indexes)
		value := mln_plugin_abi.U32_Reply {
			value = u32(idx),
		}
		return host_reply_wire(&value)
	}

	@(private)
	tile_geom_builder_add_draw_range :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		range := decode_req(mln_plugin_abi.Wire_Draw_Range, req) or_return
		append(
			&bucket.ranges,
			mln_engine.Draw_Range {
				first_index = range.first_index,
				index_count = range.index_count,
				base_vertex = range.base_vertex,
				first_instance = range.first_instance,
				instance_count = range.instance_count,
			},
		)
		return {}, nil
	}

	@(private)
	tile_geom_builder_set_metadata :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		delete(bucket.metadata)
		bucket.metadata = slice.clone_to_dynamic(payload, bucket.allocator)
		return {}, nil
	}

	@(private)
	tile_geom_builder_set_max_elevation :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		max_elevation, abi_err := mln_plugin_abi.decode_f32(req)
		abi_error(abi_err) or_return
		bucket.max_elevation = max_elevation
		return {}, nil
	}

	@(private)
	tile_geom_builder_add_collision_item :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		bucket := borrow_bucket_builder(handle) or_return
		raw := decode_req(mln_plugin_abi.Wire_Collision_Item, req) or_return
		idx := len(bucket.collision_items)
		append(
			&bucket.collision_items,
			mln_engine.Dynamic_Collision_Item {
				anchor = raw.anchor,
				elevation = raw.elevation,
				base_box_px = raw.base_box_px,
				sort_key = raw.sort_key,
				cross_tile_key = raw.cross_tile_key,
				feature_index = raw.feature_index,
			},
		)
		value := mln_plugin_abi.U32_Reply {
			value = u32(idx),
		}
		return host_reply_wire(&value)
	}

	// 0x0900: Decoded resources (resource builder, loaded resource, weak resource)

	@(private)
	resource_builder_set_layout :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		builder := borrow_resource_builder(handle) or_return
		mln_engine.resource_decode_builder_set_layout(builder, payload)
		return {}, nil
	}

	@(private)
	resource_builder_add_buffer :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		builder := borrow_resource_builder(handle) or_return
		idx := mln_engine.resource_decode_builder_add_buffer(builder, payload)
		value := mln_plugin_abi.U32_Reply {
			value = u32(idx),
		}
		return host_reply_wire(&value)
	}

	@(private)
	resource_builder_add_encoded_image :: proc(
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		builder := borrow_resource_builder(handle) or_return
		alpha := decode_req(mln_plugin_abi.Wire_Image_Alpha, req) or_return
		premultiplied := alpha == .Premultiplied
		idx := mln_engine.resource_decode_builder_add_encoded_image(builder, payload, premultiplied)
		value := mln_plugin_abi.U32_Reply {
			value = u32(idx),
		}
		return host_reply_wire(&value)
	}

	// A new strong reference to the loaded resource `handle`.
	@(private = "file")
	loaded_resource_resolve :: proc(owner: Handle_Owner, handle: u64) -> (res: ^Host_Loaded_Resource, err: Error) {
		global := global_handles()
		if sync.guard(&global.mutex) {
			if found := owned_handle_map_get(&global.global_handle_tables.loaded_resources, owner, handle);
			   found != nil {
				return support.arc_clone(found^), nil
			}
		}
		return nil, error_invalid_argumentf("unknown loaded_resource handle %d", handle)
	}

	@(private)
	loaded_resource_buffer :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		res := loaded_resource_resolve(owner, handle) or_return
		defer support.arc_release(res)
		index := int(decoded.value)
		present := mln_plugin_abi.Bool_Reply {
			value = index < len(res.inner.buffers),
		}
		if !present.value {
			return host_reply_wire(&present)
		}
		return host_reply_wire_with_payload(&present, slice.clone_to_dynamic(res.inner.buffers[index].bytes[:]))
	}

	@(private)
	loaded_resource_image :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		res := loaded_resource_resolve(owner, handle) or_return
		defer support.arc_release(res)
		index := int(decoded.value)
		if index >= len(res.inner.images) {
			return none_reply(mln_plugin_abi.Decoded_Image_Meta)
		}
		img := &res.inner.images[index]
		meta: Maybe(mln_plugin_abi.Decoded_Image_Meta) = mln_plugin_abi.Decoded_Image_Meta {
			width  = img.width,
			height = img.height,
			alpha  = .Premultiplied if img.premultiplied else .Straight,
		}
		return host_reply_wire_with_payload(&meta, slice.clone_to_dynamic(img.pixels[:]))
	}

	@(private)
	loaded_resource_downgrade :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		res := loaded_resource_resolve(owner, handle) or_return
		defer support.arc_release(res)
		weak_handle := next_handle()
		global := global_handles()
		if sync.guard(&global.mutex) {
			weak := support.weak_clone(res.resource)
			owned_handle_map_insert(&global.global_handle_tables.weak_resources, owner, weak_handle, weak)
		}
		return u64_reply(weak_handle), nil
	}

	@(private, require_results)
	loaded_resource_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_global_handle(
			owner,
			handle,
			proc(tables: ^Global_Handle_Tables) -> ^Owned_Handle_Map(^Host_Loaded_Resource) {
				return &tables.loaded_resources
			},
		)
	}

	@(private)
	weak_resource_is_alive :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		alive: mln_plugin_abi.Bool_Reply
		global := global_handles()
		if sync.guard(&global.mutex) {
			weak := owned_handle_map_get(&global.global_handle_tables.weak_resources, owner, handle)
			alive.value = weak != nil && weak.header != nil && support.arc_strong_count(weak.header) > 0
		}
		return host_reply_wire(&alive)
	}

	@(private, require_results)
	weak_resource_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_global_handle(
			owner,
			handle,
			proc(tables: ^Global_Handle_Tables) -> ^Owned_Handle_Map(support.Weak(mln_engine.Layer_Resource)) {
				return &tables.weak_resources
			},
		)
	}
}

// Outside the `when`, as it shadows geo.odin's proc of this name
// (`-vet-when-shadowing`).
@(private = "file", require_results)
from_lat_lng :: proc(ll: mln_style.Lat_Lng) -> mln_plugin_abi.Wire_Lat_Lng {
	return {latitude = ll.lat, longitude = ll.lon}
}
