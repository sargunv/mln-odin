package mln_ffi_c

@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import geo_types "mln:third_party/geo_types" // feature: plugins

// Rendered-feature query host calls (`mln_engine.Engine_Hit_Cx` and
// `Host_Frame_Query_Cx`, `0x0A00`).

when FEATURE_PLUGINS {
	// Wrapper types

	// Built on the stack for one call, and must not move while a handle names it.
	@(private)
	Host_Frame_Query_Cx :: struct {
		evaluated:       ^mln_engine.Dynamic_Evaluated_Layer, // Borrowed: valid until the call returns.
		query:           ^mln_engine.Dynamic_Frame_Query, // Borrowed: valid until the call returns.
		screen_geometry: [dynamic]mln_plugin_abi.Wire_Screen_Point, // Owned.
		hits:            ^[dynamic]mln_engine.Tile_Feature, // Borrowed: valid until the call returns.
	}

	// Borrows both. Returns memory from `allocator`; free it with
	// `host_frame_query_cx_destroy`.
	@(private, require_results)
	host_frame_query_cx_make :: proc(
		query_: ^mln_engine.Dynamic_Frame_Query,
		hits: ^[dynamic]mln_engine.Tile_Feature,
		allocator := context.allocator,
	) -> Host_Frame_Query_Cx {
		geometry := query_.geometry
		screen_geometry := make([dynamic]mln_plugin_abi.Wire_Screen_Point, 0, len(geometry), allocator)
		for p in geometry {
			append(&screen_geometry, mln_plugin_abi.Wire_Screen_Point{p.x, p.y})
		}
		return {evaluated = query_.values.evaluated, query = query_, screen_geometry = screen_geometry, hits = hits}
	}

	@(private)
	host_frame_query_cx_destroy :: proc(self: ^Host_Frame_Query_Cx) {
		delete(self.screen_geometry)
		self^ = {}
	}

	// Borrowed until the enclosing synchronous `Layer_Hit` call returns.
	@(private = "file")
	borrow_hit_cx :: proc(handle: u64) -> (cx: ^mln_engine.Engine_Hit_Cx, err: Error) {
		return borrow_entry(^mln_engine.Engine_Hit_Cx, handle, "hit_cx")
	}

	// Borrowed until the enclosing synchronous `Layer_Hit_Frame` call returns.
	@(private = "file")
	borrow_frame_query_cx :: proc(handle: u64) -> (cx: ^Host_Frame_Query_Cx, err: Error) {
		return borrow_entry(^Host_Frame_Query_Cx, handle, "frame_query_cx")
	}

	// Hit cx host calls

	@(private)
	hit_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		info := mln_plugin.hit_cx_info(&cx.hit_cx_backend)
		value: mln_plugin_abi.Hit_Cx_Info_Reply
		value.evaluated_handle = push_borrowed(cx.evaluated.inner) or_return
		value.view_handle = push_borrowed(cx.region.view) or_return
		value.tile_id = wire_tile_id_from_plugin(info.tile_id)
		value.pixels_to_tile_units = info.pixels_to_tile_units
		value.has_ground = info.has_ground
		value.query_geometry = make(
			[dynamic]mln_plugin_abi.Wire_Point_I16,
			0,
			len(info.query_geometry),
			context.temp_allocator,
		)
		for p in info.query_geometry {
			append(&value.query_geometry, mln_plugin_abi.Wire_Point_I16{p.x, p.y})
		}
		value.screen_geometry = make(
			[dynamic]mln_plugin_abi.Wire_Screen_Point,
			0,
			len(info.screen_geometry),
			context.temp_allocator,
		)
		for p in info.screen_geometry {
			append(&value.screen_geometry, mln_plugin_abi.Wire_Screen_Point{p.x, p.y})
		}
		value.feature_ring_count = u32(info.feature_ring_count)
		return host_reply_wire(&value)
	}

	@(private)
	hit_cx_feature_ring :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.U32_Req, req) or_return
		ring := mln_plugin.hit_cx_feature_ring(&cx.hit_cx_backend, int(decoded.value))
		present := mln_plugin_abi.Bool_Reply {
			value = ring != nil,
		}
		if !present.value {
			return host_reply_wire(&present)
		}
		return host_reply_wire_with_payload(&present, mln_plugin_abi.encode_i16_pairs(ring))
	}

	@(private)
	hit_cx_eval_property :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Eval_Property_Req, req) or_return
		backend, slot := &cx.hit_cx_backend, decoded.slot
		value: mln_plugin_abi.Property_Value_Reply
		eval_err: mln_plugin.Error
		switch decoded.scope {
		case .Paint:
			switch decoded.kind {
			case .F32:
				value, eval_err = mln_plugin.hit_cx_eval_paint_f32(backend, slot)
			case .Bool:
				value, eval_err = mln_plugin.hit_cx_eval_paint_bool(backend, slot)
			case .Color:
				color: mln_plugin.Color
				color, eval_err = mln_plugin.hit_cx_eval_paint_color(backend, slot)
				value = wire_color_from_plugin(color)
			case .Vec2:
				vec2: [2]f32
				vec2, eval_err = mln_plugin.hit_cx_eval_paint_vec2(backend, slot)
				value = wire_vec2_from_plugin(vec2)
			case .Rotation_Degrees:
				value, eval_err = mln_plugin.hit_cx_eval_paint_rotation_degrees(backend, slot)
			case .Enum:
				value, eval_err = mln_plugin.hit_cx_eval_paint_enum(backend, slot)
			case .String:
				value, eval_err = mln_plugin.hit_cx_eval_paint_string(backend, slot, context.temp_allocator)
			}
		case .Layout:
			switch decoded.kind {
			case .F32:
				value, eval_err = mln_plugin.hit_cx_eval_layout_f32(backend, slot)
			case .Bool:
				value, eval_err = mln_plugin.hit_cx_eval_layout_bool(backend, slot)
			case .Color:
				color: mln_plugin.Color
				color, eval_err = mln_plugin.hit_cx_eval_layout_color(backend, slot)
				value = wire_color_from_plugin(color)
			case .Vec2:
				vec2: [2]f32
				vec2, eval_err = mln_plugin.hit_cx_eval_layout_vec2(backend, slot)
				value = wire_vec2_from_plugin(vec2)
			case .Rotation_Degrees:
				value, eval_err = mln_plugin.hit_cx_eval_layout_rotation_degrees(backend, slot)
			case .Enum:
				value, eval_err = mln_plugin.hit_cx_eval_layout_enum(backend, slot)
			case .String:
				value, eval_err = mln_plugin.hit_cx_eval_layout_string(backend, slot, context.temp_allocator)
			}
		}
		plugin_error(eval_err) or_return
		return host_reply_wire(&value)
	}

	@(private)
	hit_cx_ground_height :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		p := decode_req(mln_plugin_abi.Wire_Point_I16, req) or_return
		height := mln_plugin.hit_cx_ground_height(&cx.hit_cx_backend, {p.x, p.y})
		return host_reply_wire(&height)
	}

	@(private)
	hit_cx_translated_query_geometry :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Translated_Geometry_Req, req) or_return
		points, geometry_err := mln_plugin.hit_cx_translated_query_geometry(
			&cx.hit_cx_backend,
			{decoded.translate.x, decoded.translate.y},
			plugin_alignment_from_wire(decoded.anchor),
			context.temp_allocator,
		)
		plugin_error(geometry_err) or_return
		return {payload = mln_plugin_abi.encode_i16_pairs(points)}, nil
	}

	@(private)
	hit_cx_plane_geometry :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Plane_Geometry_Req, req) or_return
		points, geometry_err := mln_plugin.hit_cx_plane_geometry(
			&cx.hit_cx_backend,
			decoded.elevation_m,
			{decoded.translate.x, decoded.translate.y},
			plugin_alignment_from_wire(decoded.anchor),
			context.temp_allocator,
		)
		plugin_error(geometry_err) or_return
		return {payload = mln_plugin_abi.encode_i16_pairs(points)}, nil
	}

	@(private)
	hit_cx_viewport_point :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Point3_Req, req) or_return
		value: Maybe(mln_plugin_abi.Wire_Vec2)
		if point, ok := mln_plugin.hit_cx_viewport_point(
			&cx.hit_cx_backend,
			decoded.x,
			decoded.y,
			decoded.elevation_m,
		); ok {
			value = wire_vec2_from_plugin(point)
		}
		return host_reply_wire(&value)
	}

	@(private)
	hit_cx_map_aligned_scale_at :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		point := decode_req([2]f64, req) or_return
		scale := mln_plugin.hit_cx_map_aligned_scale_at(&cx.hit_cx_backend, point[0], point[1])
		return host_reply_wire(&scale)
	}

	@(private)
	hit_cx_pitch_scaled_size :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Pitch_Scaled_Size_Req, req) or_return
		size := mln_plugin.hit_cx_pitch_scaled_size(
			&cx.hit_cx_backend,
			decoded.size,
			{decoded.point.x, decoded.point.y},
			decoded.elevation_m,
			plugin_alignment_from_wire(decoded.pitch_scale),
			plugin_alignment_from_wire(decoded.pitch_alignment),
		)
		return host_reply_wire(&size)
	}

	@(private)
	hit_cx_shows :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_hit_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Hit_Point3_Req, req) or_return
		value := mln_plugin_abi.Bool_Reply {
			value = mln_plugin.hit_cx_shows(&cx.hit_cx_backend, decoded.x, decoded.y, decoded.elevation_m),
		}
		return host_reply_wire(&value)
	}

	// Frame query cx host calls

	@(private)
	frame_query_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_frame_query_cx(handle) or_return
		value: mln_plugin_abi.Frame_Query_Cx_Info_Reply
		value.evaluated_handle = push_borrowed(cx.evaluated) or_return
		value.view_handle = push_borrowed(cx.query.view) or_return
		_, value.has_ground = mln_engine.dynamic_frame_query_ground(
			cx.query,
			mln_engine.unwrapped_tile_id_make(0, 0, 0),
		)
		// Borrowed: the reply encodes it at once.
		value.geometry = cx.screen_geometry
		return host_reply_wire(&value)
	}

	@(private)
	frame_query_cx_ground_height :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_frame_query_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Ground_Height_F32_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		height: f32
		if g, ok := mln_engine.dynamic_frame_query_ground(cx.query, tile); ok {
			height = mln_engine.tile_ground_height(&g, {decoded.x, decoded.y})
		}
		return host_reply_wire(&height)
	}

	@(private)
	frame_query_cx_ground_visibility :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_frame_query_cx(handle) or_return
		decoded := decode_req(mln_plugin_abi.Ground_Visibility_Req, req) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		vis := 1.0
		if g, ok := mln_engine.dynamic_frame_query_ground(cx.query, tile); ok {
			view := cx.query.view
			point := [2]f64{decoded.x, decoded.y}
			vis = mln_engine.tile_ground_visibility(&g, view, point, decoded.elevation_m)
		}
		return host_reply_wire(&vis)
	}

	@(private)
	frame_query_cx_push_feature_json :: proc(handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_frame_query_cx(handle) or_return
		if _, ok := support.utf8_validate(payload); !ok {
			return {}, error_invalid_argument("geojson_feature must be valid UTF-8")
		}
		plugin_error(mln_engine.push_geojson_feature(cx.hits, string(payload))) or_return
		return {}, nil
	}

	@(private)
	frame_query_cx_push_point_feature :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_frame_query_cx(handle) or_return
		pos := decode_req(mln_plugin_abi.Wire_Lat_Lng, req) or_return
		ll, geo_err := mln_style.lat_lng_make(pos.latitude, pos.longitude)
		if geo_err != nil {
			return {}, error_invalid_argument(geo_err.message)
		}
		point := geo_types.point_make(ll.lon, ll.lat)
		allocator := cx.hits.allocator if cx.hits.allocator.procedure != nil else context.allocator
		append(cx.hits, mln_engine.Tile_Feature{geometry = geo_types.Geometry(f64)(point), allocator = allocator})
		return {}, nil
	}
}
