package mln_ffi_plugin_c

import "core:slice"
import "core:strings"

import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The native error that carries `err`'s text, in temp memory. nil stays nil, so
// that a caller writes `abi_err(err) or_return`.
@(private)
abi_err :: proc(err: mln_plugin_abi.Abi_Error) -> mln_plugin.Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_plugin_abi.abi_error_format(&b, err)
	return mln_plugin.error_native(strings.to_string(b))
}

// Conversions to and from wire and POD messages

@(private, require_results)
color_to_wire :: proc(c_: mln_plugin.Color) -> mln_plugin_abi.Wire_Color {
	return mln_plugin_abi.Wire_Color{r = c_.r, g = c_.g, b = c_.b, a = c_.a}
}

@(private, require_results)
color_from_wire :: proc(c_: mln_plugin_abi.Wire_Color) -> mln_plugin.Color {
	return mln_plugin.Color{r = c_.r, g = c_.g, b = c_.b, a = c_.a}
}

@(private, require_results)
vec2_to_wire :: proc(v: [2]f32) -> mln_plugin_abi.Wire_Vec2 {
	return mln_plugin_abi.Wire_Vec2{x = v.x, y = v.y}
}

@(private, require_results)
vec2_from_wire :: proc(v: mln_plugin_abi.Wire_Vec2) -> [2]f32 {
	return {v.x, v.y}
}

@(private, require_results)
lat_lng_to_wire :: proc(ll: mln_plugin.Lat_Lng) -> mln_plugin_abi.Wire_Lat_Lng {
	return mln_plugin_abi.Wire_Lat_Lng{latitude = ll.latitude, longitude = ll.longitude}
}

@(private, require_results)
lat_lng_from_wire :: proc(ll: mln_plugin_abi.Wire_Lat_Lng) -> mln_plugin.Lat_Lng {
	return mln_plugin.Lat_Lng{latitude = ll.latitude, longitude = ll.longitude}
}

@(private, require_results)
screen_point_from_wire :: proc(pt: mln_plugin_abi.Wire_Screen_Point) -> mln_plugin.Screen_Point {
	return {pt.x, pt.y}
}

@(private, require_results)
point_i16_to_wire :: proc(pt: [2]i16) -> mln_plugin_abi.Wire_Point_I16 {
	return mln_plugin_abi.Wire_Point_I16{x = pt.x, y = pt.y}
}

@(private, require_results)
point_i16_from_wire :: proc(pt: mln_plugin_abi.Wire_Point_I16) -> [2]i16 {
	return {pt.x, pt.y}
}

@(private, require_results)
tile_id_to_wire :: proc(id: mln_plugin.Tile_Id) -> mln_plugin_abi.Wire_Tile_Id {
	return mln_plugin_abi.Wire_Tile_Id {
		overscaled_z = id.overscaled_z,
		wrap = id.wrap,
		canonical_z = id.canonical_z,
		canonical_x = id.canonical_x,
		canonical_y = id.canonical_y,
	}
}

@(private, require_results)
tile_id_from_wire :: proc(id: mln_plugin_abi.Wire_Tile_Id) -> mln_plugin.Tile_Id {
	return mln_plugin.Tile_Id {
		overscaled_z = id.overscaled_z,
		wrap = id.wrap,
		canonical_z = id.canonical_z,
		canonical_x = id.canonical_x,
		canonical_y = id.canonical_y,
	}
}

@(private, require_results)
draw_range_to_wire :: proc(r: mln_plugin.Draw_Range) -> mln_plugin_abi.Wire_Draw_Range {
	return mln_plugin_abi.Wire_Draw_Range {
		first_index = r.first_index,
		index_count = r.index_count,
		base_vertex = r.base_vertex,
		first_instance = r.first_instance,
		instance_count = r.instance_count,
	}
}

@(private, require_results)
draw_range_from_wire :: proc(r: mln_plugin_abi.Wire_Draw_Range) -> mln_plugin.Draw_Range {
	return mln_plugin.Draw_Range {
		first_index = r.first_index,
		index_count = r.index_count,
		base_vertex = r.base_vertex,
		first_instance = r.first_instance,
		instance_count = r.instance_count,
	}
}

@(private, require_results)
projection_ubo_to_wire :: proc(u: ^mln_plugin.Projection_Ubo) -> mln_plugin_abi.Wire_Projection_Ubo {
	return mln_plugin_abi.Wire_Projection_Ubo {
		matrix_ = u.matrix_,
		fallback_matrix = u.fallback_matrix,
		tile_mercator_coords = u.tile_mercator_coords,
		clipping_plane = u.clipping_plane,
		projection_transition = u.projection_transition,
		depth_offset = u.depth_offset,
		translate = u.translate,
		anchor = u.anchor,
		anchor_angles = u.anchor_angles,
	}
}

@(private, require_results)
projection_ubo_from_wire :: proc(u: mln_plugin_abi.Wire_Projection_Ubo) -> mln_plugin.Projection_Ubo {
	return mln_plugin.Projection_Ubo {
		matrix_ = u.matrix_,
		fallback_matrix = u.fallback_matrix,
		tile_mercator_coords = u.tile_mercator_coords,
		clipping_plane = u.clipping_plane,
		projection_transition = u.projection_transition,
		depth_offset = u.depth_offset,
		translate = u.translate,
		anchor = u.anchor,
		anchor_angles = u.anchor_angles,
	}
}

@(private = "file", require_results)
collision_shape_kind_from_wire :: proc(
	kind: mln_plugin_abi.Wire_Collision_Shape_Kind,
) -> mln_plugin.Collision_Shape_Kind {
	switch shape in kind {
	case mln_plugin_abi.Wire_Collision_Shape_Kind_Box:
		return mln_plugin.Collision_Shape_Kind_Box{min = vec2_from_wire(shape.min), max = vec2_from_wire(shape.max)}
	case mln_plugin_abi.Wire_Collision_Shape_Kind_Circle:
		return mln_plugin.Collision_Shape_Kind_Circle{center = vec2_from_wire(shape.center), radius = shape.radius}
	}
	return {}
}

@(private, require_results)
collision_shape_from_wire :: proc(s: mln_plugin_abi.Wire_Collision_Shape) -> mln_plugin.Collision_Shape {
	return mln_plugin.Collision_Shape{kind = collision_shape_kind_from_wire(s.kind), placed = s.placed}
}

@(private, require_results)
map_mode_from_wire :: proc(m: mln_plugin_abi.Wire_Map_Mode) -> mln_plugin.Map_Mode {
	switch m {
	case .Continuous:
		return .Continuous
	case .Static:
		return .Static
	case .Tile:
		return .Tile
	}
	return {}
}

@(private, require_results)
projection_variant_to_wire :: proc(v: mln_plugin.Projection_Variant) -> mln_plugin_abi.Wire_Projection_Variant {
	switch v {
	case .Mercator:
		return .Mercator
	case .Globe:
		return .Globe
	case .Mercator_Standing:
		return .Mercator_Standing
	case .Globe_Standing:
		return .Globe_Standing
	}
	return {}
}

@(private, require_results)
projection_variant_from_pod :: proc(v: mln_plugin_abi.Projection_Variant_Pod) -> mln_plugin.Projection_Variant {
	switch v {
	case .Mercator:
		return .Mercator
	case .Globe:
		return .Globe
	case .Mercator_Standing:
		return .Mercator_Standing
	case .Globe_Standing:
		return .Globe_Standing
	}
	return {}
}

@(private, require_results)
alignment_to_wire :: proc(a: mln_plugin.Alignment) -> mln_plugin_abi.Wire_Alignment {
	return .Viewport if a == .Viewport else .Map
}

@(private, require_results)
alignment_to_pod :: proc(a: mln_plugin.Alignment) -> mln_plugin_abi.Alignment_Pod {
	return .Viewport if a == .Viewport else .Map
}

@(private, require_results)
feature_type_from_wire :: proc(ft: mln_plugin_abi.Wire_Feature_Type) -> mln_plugin.Feature_Type {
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

@(private, require_results)
feature_type_to_wire :: proc(ft: mln_plugin.Feature_Type) -> mln_plugin_abi.Wire_Feature_Type {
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

// Takes ownership of `id`: its string moves into the result, still on the
// allocator the message was decoded with. Free it with
// `mln_plugin.feature_id_destroy`.
@(private, require_results)
feature_id_from_wire :: proc(id: mln_plugin_abi.Wire_Feature_Id) -> mln_plugin.Feature_Id {
	switch v in id {
	case u64:
		return v
	case i64:
		return v
	case string:
		return v
	}
	return {}
}

@(private, require_results)
style_image_info_from_wire :: proc(i: mln_plugin_abi.Wire_Style_Image_Info) -> mln_plugin.Style_Image_Info {
	return mln_plugin.Style_Image_Info{width = i.width, height = i.height, pixel_ratio = i.pixel_ratio, sdf = i.sdf}
}

@(private, require_results)
texture_channel_type_to_wire :: proc(ct: mln_plugin.Texture_Channel_Type) -> mln_plugin_abi.Wire_Texture_Channel_Type {
	switch ct {
	case .Unsigned_Byte:
		return .Unsigned_Byte
	case .Half_Float:
		return .Half_Float
	case .Float:
		return .Float
	}
	return {}
}

@(private, require_results)
texture_channel_type_from_wire :: proc(
	ct: mln_plugin_abi.Wire_Texture_Channel_Type,
) -> mln_plugin.Texture_Channel_Type {
	switch ct {
	case .Unsigned_Byte:
		return .Unsigned_Byte
	case .Half_Float:
		return .Half_Float
	case .Float:
		return .Float
	}
	return {}
}

@(private, require_results)
shared_target_info_from_wire :: proc(i: mln_plugin_abi.Wire_Shared_Target_Info) -> mln_plugin.Shared_Target_Info {
	return mln_plugin.Shared_Target_Info {
		width = i.width,
		height = i.height,
		channel_type = texture_channel_type_from_wire(i.channel_type),
	}
}

@(private = "file", require_results)
tile_matrix_to_wire :: proc(m: mln_plugin.Tile_Matrix) -> mln_plugin_abi.Wire_Tile_Matrix {
	switch m {
	case .Main:
		return .Main
	case .Near_Clipped:
		return .Near_Clipped
	case .Pixel_Aligned:
		return .Pixel_Aligned
	}
	return {}
}

@(private, require_results)
tile_transform_to_wire :: proc(t: mln_plugin.Tile_Transform) -> mln_plugin_abi.Wire_Tile_Transform {
	return mln_plugin_abi.Wire_Tile_Transform {
		translate = t.translate,
		translate_anchor = alignment_to_wire(t.translate_anchor),
		matrix_ = tile_matrix_to_wire(t.matrix_),
		volume_depth = t.volume_depth,
		depth_setback = t.depth_setback,
	}
}

@(private, require_results)
light_info_from_wire :: proc(l: mln_plugin_abi.Wire_Light_Info) -> mln_plugin.Light_Info {
	ambient: Maybe(mln_plugin.Ambient_Light)
	if a, ok := l.ambient.?; ok {
		ambient = mln_plugin.Ambient_Light {
			color     = color_from_wire(a.color),
			intensity = a.intensity,
		}
	}
	return mln_plugin.Light_Info {
		anchor = .Viewport if l.anchor == .Viewport else .Map,
		position = l.position,
		color = color_from_wire(l.color),
		intensity = l.intensity,
		ambient = ambient,
	}
}

@(private, require_results)
collision_item_to_wire :: proc(c_: mln_plugin.Collision_Item) -> mln_plugin_abi.Wire_Collision_Item {
	return mln_plugin_abi.Wire_Collision_Item {
		anchor         = c_.anchor,
		elevation      = c_.elevation,
		base_box_px    = c_.base_box_px,
		sort_key       = c_.sort_key,
		// 0 is no key on both sides.
		cross_tile_key = c_.cross_tile_key,
		feature_index  = c_.feature_index,
	}
}

@(private, require_results)
placement_item_state_from_wire :: proc(
	s: mln_plugin_abi.Wire_Placement_Item_State,
) -> mln_plugin.Placement_Item_State {
	return mln_plugin.Placement_Item_State{opacity = s.opacity, placed = s.placed}
}

@(private, require_results)
frame_info_from_wire :: proc(f: mln_plugin_abi.Wire_Frame_Info) -> mln_plugin.Frame_Info {
	return mln_plugin.Frame_Info {
		width = f.width,
		height = f.height,
		pixel_ratio = f.pixel_ratio,
		pixel_scale = f.pixel_scale,
		pixels_to_gl_units = f.pixels_to_gl_units,
		camera_moving = f.camera_moving,
		terrain = f.terrain,
		composites_with_frame_depth = f.composites_with_frame_depth,
		drape_lit = f.drape_lit,
		has_ground = f.has_ground,
		time_point_ns = f.time_point_ns,
		placement_fade = f.placement_fade,
	}
}

@(private, require_results)
view_info_from_wire :: proc(v: mln_plugin_abi.Wire_View_Info) -> mln_plugin.View_Info {
	return mln_plugin.View_Info {
		width = v.width,
		height = v.height,
		zoom = v.zoom,
		integer_zoom = v.integer_zoom,
		angle_rad = v.angle_rad,
		pitch_rad = v.pitch_rad,
		camera_to_center_distance = v.camera_to_center_distance,
		is_globe = v.is_globe,
		world_wraps = v.world_wraps,
		center = lat_lng_from_wire(v.center),
		roll_rad = v.roll_rad,
		fov_rad = v.fov_rad,
	}
}

@(private, require_results)
ground_frame_from_wire :: proc(f: mln_plugin_abi.Wire_Ground_Frame) -> mln_plugin.Ground_Frame {
	return mln_plugin.Ground_Frame{east = vec2_from_wire(f.east), north = vec2_from_wire(f.north)}
}

@(private, require_results)
projected_point_from_wire :: proc(p: mln_plugin_abi.Wire_Projected_Point) -> mln_plugin.Projected_Point {
	return mln_plugin.Projected_Point {
		clip_x = p.clip_x,
		clip_y = p.clip_y,
		signed_distance_from_camera = p.signed_distance_from_camera,
		occluded = p.occluded,
	}
}

@(private, require_results)
color_mode_to_wire :: proc(m: mln_plugin.Color_Mode) -> mln_plugin_abi.Wire_Color_Mode {
	switch m {
	case .Alpha_Blended:
		return .Alpha_Blended
	case .Destination_Over:
		return .Destination_Over
	case .Unblended:
		return .Unblended
	case .Additive:
		return .Additive
	case .Disabled:
		return .Disabled
	}
	return {}
}

@(private = "file", require_results)
cull_face_side_to_wire :: proc(side: mln_plugin.Cull_Face_Side) -> mln_plugin_abi.Wire_Cull_Face_Side {
	switch side {
	case .Back:
		return .Back
	case .Front:
		return .Front
	case .Front_And_Back:
		return .Front_And_Back
	}
	return {}
}

@(private, require_results)
cull_face_mode_to_wire :: proc(m: mln_plugin.Cull_Face_Mode) -> mln_plugin_abi.Wire_Cull_Face_Mode {
	return mln_plugin_abi.Wire_Cull_Face_Mode {
		enabled = m.enabled,
		side = cull_face_side_to_wire(m.side),
		winding = .Cw if m.winding == .Cw else .Ccw,
	}
}

@(private, require_results)
draw_mode_to_wire :: proc(m: mln_plugin.Draw_Mode) -> mln_plugin_abi.Wire_Draw_Mode {
	switch size in m {
	case mln_plugin.Draw_Mode_Triangles:
		return mln_plugin_abi.Wire_Draw_Mode_Triangles{}
	case mln_plugin.Draw_Mode_Triangle_Strip:
		return mln_plugin_abi.Wire_Draw_Mode_Triangle_Strip{}
	case mln_plugin.Draw_Mode_Triangle_Fan:
		return mln_plugin_abi.Wire_Draw_Mode_Triangle_Fan{}
	case mln_plugin.Draw_Mode_Lines:
		return mln_plugin_abi.Wire_Draw_Mode_Lines(size)
	case mln_plugin.Draw_Mode_Line_Loop:
		return mln_plugin_abi.Wire_Draw_Mode_Line_Loop(size)
	case mln_plugin.Draw_Mode_Line_Strip:
		return mln_plugin_abi.Wire_Draw_Mode_Line_Strip(size)
	case mln_plugin.Draw_Mode_Points:
		return mln_plugin_abi.Wire_Draw_Mode_Points(size)
	}
	return {}
}

@(private = "file", require_results)
depth_mode_to_wire :: proc(depth: mln_plugin.Depth_Mode) -> mln_plugin_abi.Wire_Depth_Mode {
	switch mode in depth {
	case mln_plugin.Depth_Mode_Layer:
		return mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = u8(mode.sub_layer), write = mode.write}
	case mln_plugin.Depth_Mode_Off:
		return mln_plugin_abi.Wire_Depth_Mode_Off{}
	case mln_plugin.Depth_Mode_Volume:
		return mln_plugin_abi.Wire_Depth_Mode_Volume{write = mode.write}
	}
	return {}
}

@(private, require_results)
draw_options_to_wire :: proc(o: mln_plugin.Draw_Options) -> mln_plugin_abi.Wire_Draw_Options {
	return mln_plugin_abi.Wire_Draw_Options {
		order = o.order,
		opaque = o.opaque,
		depth = depth_mode_to_wire(o.depth),
		clip = o.clip,
	}
}

@(private, require_results)
texture_format_to_wire :: proc(f: mln_plugin.Texture_Format) -> mln_plugin_abi.Wire_Texture_Format {
	switch f {
	case .Rgba8_Unorm:
		return .Rgba8_Unorm
	case .R8_Unorm:
		return .R8_Unorm
	case .R16_Float:
		return .R16_Float
	case .R32_Float:
		return .R32_Float
	case .Rgba16_Float:
		return .Rgba16_Float
	case .Rgba32_Float:
		return .Rgba32_Float
	}
	return {}
}

@(private, require_results)
sampler_state_to_wire :: proc(s: mln_plugin.Sampler_State) -> mln_plugin_abi.Wire_Sampler_State {
	return mln_plugin_abi.Wire_Sampler_State {
		filter = .Linear if s.filter == .Linear else .Nearest,
		wrap_u = .Repeat if s.wrap_u == .Repeat else .Clamp,
		wrap_v = .Repeat if s.wrap_v == .Repeat else .Clamp,
		max_anisotropy = s.max_anisotropy,
		mipmapped = s.mipmapped,
	}
}

@(private = "file", require_results)
layer_blend_to_wire :: proc(blend: mln_plugin.Layer_Blend) -> mln_plugin_abi.Wire_Layer_Blend {
	switch blend {
	case .Normal:
		return .Normal
	case .Multiply:
		return .Multiply
	case .Screen:
		return .Screen
	case .Overlay:
		return .Overlay
	case .Darken:
		return .Darken
	case .Lighten:
		return .Lighten
	case .Color_Dodge:
		return .Color_Dodge
	case .Color_Burn:
		return .Color_Burn
	case .Hard_Light:
		return .Hard_Light
	case .Soft_Light:
		return .Soft_Light
	case .Difference:
		return .Difference
	case .Exclusion:
		return .Exclusion
	case .Hue:
		return .Hue
	case .Saturation:
		return .Saturation
	case .Color:
		return .Color
	case .Luminosity:
		return .Luminosity
	case .Plus_Lighter:
		return .Plus_Lighter
	}
	return {}
}

@(private, require_results)
composite_to_wire :: proc(c_: mln_plugin.Composite) -> mln_plugin_abi.Wire_Composite {
	return mln_plugin_abi.Wire_Composite {
		opacity = c_.opacity,
		blend = layer_blend_to_wire(c_.blend),
		frame_depth = c_.frame_depth,
	}
}

@(private, require_results)
image_alpha_to_wire :: proc(a: mln_plugin.Image_Alpha) -> mln_plugin_abi.Wire_Image_Alpha {
	return .Straight if a == .Straight else .Premultiplied
}

@(private, require_results)
image_alpha_from_wire :: proc(a: mln_plugin_abi.Wire_Image_Alpha) -> mln_plugin.Image_Alpha {
	return .Straight if a == .Straight else .Premultiplied
}

@(private, require_results)
attribute_format_to_wire :: proc(f: mln_plugin.Attribute_Format) -> mln_plugin_abi.Wire_Attribute_Format {
	switch f {
	case .Byte:
		return .Byte
	case .Byte2:
		return .Byte2
	case .Byte3:
		return .Byte3
	case .Byte4:
		return .Byte4
	case .U_Byte:
		return .U_Byte
	case .U_Byte2:
		return .U_Byte2
	case .U_Byte3:
		return .U_Byte3
	case .U_Byte4:
		return .U_Byte4
	case .Short:
		return .Short
	case .Short2:
		return .Short2
	case .Short3:
		return .Short3
	case .Short4:
		return .Short4
	case .U_Short:
		return .U_Short
	case .U_Short2:
		return .U_Short2
	case .U_Short3:
		return .U_Short3
	case .U_Short4:
		return .U_Short4
	case .Int:
		return .Int
	case .Int2:
		return .Int2
	case .Int3:
		return .Int3
	case .Int4:
		return .Int4
	case .U_Int:
		return .U_Int
	case .U_Int2:
		return .U_Int2
	case .U_Int3:
		return .U_Int3
	case .U_Int4:
		return .U_Int4
	case .Float:
		return .Float
	case .Float2:
		return .Float2
	case .Float3:
		return .Float3
	case .Float4:
		return .Float4
	case .U_Byte4_Normalized:
		return .U_Byte4_Normalized
	}
	return {}
}

@(private, require_results)
lend_at_to_pod :: proc(at: mln_plugin.Lend_At) -> mln_plugin_abi.Lend_At_Pod {
	switch at {
	case .Before_Passes:
		return .Before_Passes
	case .Pass:
		return .Pass
	}
	return {}
}

@(private, require_results)
lend_at_from_pod :: proc(at: mln_plugin_abi.Lend_At_Pod) -> mln_plugin.Lend_At {
	return .Pass if at == .Pass else .Before_Passes
}

@(private, require_results)
gpu_end_from_pod :: proc(end: mln_plugin_abi.Gpu_End_Pod) -> mln_plugin.Gpu_End {
	return .Context_Lost if end == .Context_Lost else .Completed
}

@(private, require_results)
render_backend_from_pod :: proc(b: mln_plugin_abi.Render_Backend_Pod) -> mln_plugin.Render_Backend {
	switch b {
	case .Metal:
		return .Metal
	case .Vulkan:
		return .Vulkan
	case .Open_Gl:
		return .Open_Gl
	case .Web_Gpu:
		return .Web_Gpu
	case .D3d12:
		return .D3d12
	}
	return {}
}

@(private, require_results)
evaluation_to_pod :: proc(e: mln_plugin.Evaluation) -> mln_plugin_abi.Evaluation_Result_Pod {
	solid_color: Maybe([4]f32)
	if color, ok := e.solid_color.?; ok {
		solid_color = [4]f32{color.r, color.g, color.b, color.a}
	}
	placement: Maybe(mln_plugin_abi.Placement_Params_Pod)
	if params, ok := e.placement.?; ok {
		placement = placement_params_to_pod(params)
	}
	return mln_plugin_abi.Evaluation_Result_Pod {
		passes = transmute(u32)e.passes,
		solid_color = solid_color,
		drapes_by_bearing = e.drapes_by_bearing,
		drapes_by_zoom = e.drapes_by_zoom,
		needs_repaint = e.needs_repaint,
		repaint_after_ns = e.repaint_after_ns,
		reads_collision_shapes = e.reads_collision_shapes,
		blend = layer_blend_to_wire(e.blend),
		casts_shadow = e.casts_shadow,
		placement = placement,
	}
}

@(private, require_results)
shadow_frame_from_wire :: proc(
	s: mln_plugin_abi.Wire_Shadow_Frame,
) -> (
	params: mln_plugin.Shadow_Params,
	receiver: mln_plugin.Shadow_Frame_Receiver,
) {
	params = mln_plugin.Shadow_Params {
		intensity        = s.intensity,
		ground_darkening = s.ground_darkening,
		normal_bias_m    = s.normal_bias_m,
		depth_bias       = s.depth_bias,
		slope_bias       = s.slope_bias,
		texel_size       = s.texel_size,
	}
	receiver = mln_plugin.Shadow_Frame_Receiver {
		flat_z     = s.flat_z,
		globe_rows = s.globe_rows,
	}
	return params, receiver
}

@(private, require_results)
shadow_tile_receiver_from_wire :: proc(
	rx: mln_plugin_abi.Wire_Shadow_Tile_Receiver,
) -> mln_plugin.Shadow_Tile_Receiver {
	return mln_plugin.Shadow_Tile_Receiver{flat = rx.flat, globe = rx.globe}
}

@(private = "file", require_results)
overlap_mode_to_pod :: proc(overlap: mln_plugin.Overlap_Mode) -> mln_plugin_abi.Overlap_Mode_Pod {
	switch overlap {
	case .Never:
		return .Never
	case .Always:
		return .Always
	case .Cooperative:
		return .Cooperative
	}
	return {}
}

@(private = "file", require_results)
placement_params_to_pod :: proc(p: mln_plugin.Placement_Params) -> mln_plugin_abi.Placement_Params_Pod {
	return mln_plugin_abi.Placement_Params_Pod {
		overlap = overlap_mode_to_pod(p.overlap),
		translate_x = p.translate_px.x,
		translate_y = p.translate_px.y,
		translate_anchor = alignment_to_pod(p.translate_anchor),
		box_scale = p.box_scale,
		ignore_placement = p.ignore_placement,
		pitch_with_map = p.pitch_with_map,
		rotate_with_map = p.rotate_with_map,
	}
}

@(private, require_results)
lend_frame_from_pod :: proc(f: ^mln_plugin_abi.Lend_Frame_Pod) -> mln_plugin.Lend_Frame {
	return mln_plugin.Lend_Frame {
		center = mln_plugin.Lat_Lng{f.center_latitude, f.center_longitude},
		zoom = f.zoom,
		bearing_deg = f.bearing_deg,
		pitch_deg = f.pitch_deg,
		projection_matrix = f.projection_matrix,
		clip_depth_zero_to_one = f.clip_depth_zero_to_one,
		near_distance = f.near_distance,
		far_distance = f.far_distance,
		far_depth = f.far_depth,
		globe = f.globe,
		width = f.width,
		height = f.height,
	}
}

// Native GPU pointer addresses fit in a pointer on native targets.
@(private = "file", require_results)
u64_to_ptr :: proc(addr: u64) -> rawptr {
	return rawptr(uintptr(addr))
}

@(private = "file", require_results)
vulkan_context_from_pod :: proc(c_: mln_plugin_abi.Vulkan_Context_Pod) -> mln_plugin.Vulkan_Context_Descriptor {
	return mln_plugin.Vulkan_Context_Descriptor {
		instance = u64_to_ptr(c_.instance),
		physical_device = u64_to_ptr(c_.physical_device),
		device = u64_to_ptr(c_.device),
		graphics_queue = u64_to_ptr(c_.graphics_queue),
		graphics_queue_family_index = c_.graphics_queue_family_index,
		get_instance_proc_addr = u64_to_ptr(c_.get_instance_proc_addr),
		get_device_proc_addr = u64_to_ptr(c_.get_device_proc_addr),
	}
}

@(private = "file", require_results)
lend_encoder_from_pod :: proc(encoder: mln_plugin_abi.Lend_Encoder_Pod) -> mln_plugin.Lend_Encoder {
	switch v in encoder {
	case mln_plugin_abi.Metal_Encoder_Pod:
		return mln_plugin.Metal_Encoder{command_buffer = u64_to_ptr(v.command_buffer)}
	case mln_plugin_abi.Vulkan_Encoder_Pod:
		return mln_plugin.Vulkan_Encoder {
			context_ = vulkan_context_from_pod(v.context_),
			command_buffer = u64_to_ptr(v.command_buffer),
		}
	case mln_plugin_abi.Open_Gl_Encoder_Pod:
		return mln_plugin.Open_Gl_Encoder{web_context = v.web_context}
	case mln_plugin_abi.Web_Gpu_Encoder_Pod:
		return mln_plugin.Web_Gpu_Encoder{device = v.device, encoder = v.encoder}
	case mln_plugin_abi.D3d12_Encoder_Pod:
		return mln_plugin.D3d12_Encoder{device = u64_to_ptr(v.device), command_list = u64_to_ptr(v.command_list)}
	}
	return {}
}

// The format strings of a `Lend_Pass_Web_Gpu` are borrowed from `pass`.
@(private = "file", require_results)
lend_pass_from_pod :: proc(pass: mln_plugin_abi.Lend_Pass_Pod) -> mln_plugin.Lend_Pass {
	switch v in pass {
	case mln_plugin_abi.Metal_Pass_Pod:
		return mln_plugin.Metal_Pass {
			encoder = u64_to_ptr(v.encoder),
			command_buffer = u64_to_ptr(v.command_buffer),
			color_format = v.color_format,
			depth_format = v.depth_format,
			stencil_format = v.stencil_format,
			sample_count = v.sample_count,
		}
	case mln_plugin_abi.Vulkan_Pass_Pod:
		return mln_plugin.Vulkan_Pass {
			context_ = vulkan_context_from_pod(v.context_),
			command_buffer = u64_to_ptr(v.command_buffer),
			render_pass = v.render_pass,
			subpass = v.subpass,
			sample_count = v.sample_count,
			color_format = v.color_format,
			depth_stencil_format = v.depth_stencil_format,
		}
	case mln_plugin_abi.Open_Gl_Pass_Pod:
		return mln_plugin.Open_Gl_Pass {
			framebuffer = v.framebuffer,
			web_context = v.web_context,
			web_framebuffer = v.web_framebuffer,
		}
	case mln_plugin_abi.Web_Gpu_Pass_Pod:
		return mln_plugin.Lend_Pass_Web_Gpu {
			device = v.device,
			encoder = v.encoder,
			color_format = v.color_format,
			depth_stencil_format = v.depth_stencil_format,
			sample_count = v.sample_count,
		}
	case mln_plugin_abi.D3d12_Pass_Pod:
		return mln_plugin.D3d12_Pass {
			device = u64_to_ptr(v.device),
			command_list = u64_to_ptr(v.command_list),
			render_target_view = v.render_target_view,
			color_format = v.color_format,
			depth_stencil_view = v.depth_stencil_view,
			depth_stencil_format = v.depth_stencil_format,
			sample_count = v.sample_count,
		}
	}
	return {}
}

// The format strings of a `Lend_Pass_Web_Gpu` pass borrow `pod`'s: they are
// valid until it is destroyed.
@(private, require_results)
lend_stage_from_pod :: proc(pod: ^mln_plugin_abi.Lend_Parameters_Pod) -> mln_plugin.Lend_Stage {
	switch &stage in pod.stage {
	case mln_plugin_abi.Lend_Stage_Pod_Before_Passes:
		backend := render_backend_from_pod(mln_plugin_abi.lend_encoder_pod_backend(&stage.encoder))
		return mln_plugin.Lend_Stage_Before_Passes{backend = backend, encoder = lend_encoder_from_pod(stage.encoder)}
	case mln_plugin_abi.Lend_Stage_Pod_Pass:
		backend := render_backend_from_pod(mln_plugin_abi.lend_pass_pod_backend(&stage.pass))
		return mln_plugin.Lend_Stage_Pass {
			backend = backend,
			pass = lend_pass_from_pod(stage.pass),
			layer_depth = stage.layer_depth,
		}
	}
	return {}
}

// Descriptors, which cross as JSON when a plugin registers

@(private = "file", require_results)
layer_input_to_json :: proc(input: mln_plugin.Layer_Input) -> mln_plugin_abi.Layer_Input_Json {
	switch input {
	case .Frame:
		return .Frame
	case .Viewport_Tiles:
		return .Viewport_Tiles
	case .Geometry_Tiles:
		return .Geometry_Tiles
	case .Geometry_Data:
		return .Geometry_Data
	case .Raster_Tiles:
		return .Raster_Tiles
	case .Raster_Dem_Tiles:
		return .Raster_Dem_Tiles
	case .Source_Tiles:
		return .Source_Tiles
	}
	return {}
}

@(private = "file", require_results)
terrain_mode_to_json :: proc(mode: mln_plugin.Terrain_Mode) -> mln_plugin_abi.Terrain_Mode_Json {
	switch mode {
	case .Flat:
		return .Flat
	case .Stands:
		return .Stands
	case .Stands_Hiding_Behind_Ground:
		return .Stands_Hiding_Behind_Ground
	case .Drapes:
		return .Drapes
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.layer_desc_json_destroy`.
@(private, require_results)
layer_desc_to_json :: proc(
	desc: ^mln_plugin.Layer_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Layer_Desc_Json {
	properties := make([dynamic]mln_plugin_abi.Property_Desc_Json, 0, len(desc.properties), allocator)
	for &item in desc.properties {
		append(&properties, property_desc_to_json(&item, allocator))
	}
	return mln_plugin_abi.Layer_Desc_Json {
		name = strings.clone(desc.name, allocator),
		input = layer_input_to_json(desc.input),
		tile_order = .By_Y if desc.tile_order == .By_Y else .By_Id,
		terrain_mode = terrain_mode_to_json(desc.terrain_mode),
		is_volume = desc.is_volume,
		properties = properties,
		reports_content_elevation = desc.reports_content_elevation,
		reads_style_images = desc.reads_style_images,
		participates_in_placement = desc.participates_in_placement,
	}
}

// Copies of `items`, each and the array from `allocator`.
@(private = "file")
strings_clone :: proc(items: []string, allocator := context.allocator) -> [dynamic]string {
	owned := make([dynamic]string, 0, len(items), allocator)
	for item in items {
		append(&owned, strings.clone(item, allocator))
	}
	return owned
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.property_default_json_destroy`.
@(private = "file")
property_default_to_json :: proc(
	default: mln_plugin.Property_Default,
	allocator := context.allocator,
) -> mln_plugin_abi.Property_Default_Json {
	switch v in default {
	case mln_plugin.Property_Default_Float:
		return mln_plugin_abi.Property_Default_Json_Float{value = f32(v)}
	case bool:
		return mln_plugin_abi.Property_Default_Json_Bool{value = v}
	case mln_plugin.Color:
		if mln_plugin.color_is_none(v) {
			return mln_plugin_abi.Property_Default_Json_Color{none = true}
		}
		return mln_plugin_abi.Property_Default_Json_Color{r = v.r, g = v.g, b = v.b, a = v.a}
	case [2]f32:
		return mln_plugin_abi.Property_Default_Json_Vec2{x = v.x, y = v.y}
	case mln_plugin.Lat_Lng:
		return mln_plugin_abi.Property_Default_Json_Lat_Lng{latitude = v.latitude, longitude = v.longitude}
	case mln_plugin.Property_Default_Rotation_Degrees:
		return mln_plugin_abi.Property_Default_Json_Rotation_Degrees{value = f32(v)}
	case string:
		return mln_plugin_abi.Property_Default_Json_String{value = strings.clone(v, allocator)}
	case mln_plugin.Property_Default_Enum:
		return mln_plugin_abi.Property_Default_Json_Enum {
			variants = strings_clone(v.variants, allocator),
			default_index = v.default_index,
		}
	case mln_plugin.Property_Default_Resource:
		flags := make([dynamic]mln_plugin_abi.Resource_Use_Flag_Json, allocator)
		if .Draw in v.usage {
			append(&flags, mln_plugin_abi.Resource_Use_Flag_Json.Draw)
		}
		if .Layout in v.usage {
			append(&flags, mln_plugin_abi.Resource_Use_Flag_Json.Layout)
		}
		return mln_plugin_abi.Property_Default_Json_Resource {
			default_url = strings.clone(v.default_url, allocator),
			usage = flags,
			kind = v.kind,
		}
	case ^mln_plugin.Property_Default:
		return mln_plugin_abi.Property_Default_Json_Map {
			value = new_clone(property_default_to_json(v^, allocator), allocator),
		}
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.property_desc_json_destroy`.
@(private = "file")
property_desc_to_json :: proc(
	p: ^mln_plugin.Property_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Property_Desc_Json {
	return mln_plugin_abi.Property_Desc_Json {
		name = strings.clone(p.name, allocator),
		scope = .Layout if p.scope == .Layout else .Paint,
		data_driven = p.data_driven,
		paint_lays_out = p.paint_lays_out,
		attribute_name = strings.clone(p.attribute_name, allocator),
		default = property_default_to_json(p.default, allocator),
		transitions = p.transitions,
	}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.program_desc_json_destroy`.
@(private, require_results)
program_desc_to_json :: proc(
	desc: ^mln_plugin.Program_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Program_Desc_Json {
	result: mln_plugin_abi.Program_Desc_Json
	result.name = strings.clone(desc.name, allocator)
	result.buffers = make([dynamic]mln_plugin_abi.Buffer_Desc_Json, 0, len(desc.buffers), allocator)
	for &item in desc.buffers {
		append(&result.buffers, buffer_desc_to_json(&item, allocator))
	}
	if stages, ok := desc.paint_params.?; ok {
		result.paint_params = shader_stages_to_json(stages)
	}
	switch desc.projection {
	case .None:
		result.projection = .None
	case .Per_Draw:
		result.projection = .Per_Draw
	case .Own:
		result.projection = .Own
	}
	result.clip_layer_depth = desc.clip_layer_depth
	result.attributes = make([dynamic]mln_plugin_abi.Attribute_Desc_Json, 0, len(desc.attributes), allocator)
	for &item in desc.attributes {
		append(&result.attributes, attribute_desc_to_json(&item, allocator))
	}
	result.instance_attributes = make(
		[dynamic]mln_plugin_abi.Attribute_Desc_Json,
		0,
		len(desc.instance_attributes),
		allocator,
	)
	for &item in desc.instance_attributes {
		append(&result.instance_attributes, attribute_desc_to_json(&item, allocator))
	}
	result.textures = make([dynamic]mln_plugin_abi.Texture_Desc_Json, 0, len(desc.textures), allocator)
	for &item in desc.textures {
		append(&result.textures, texture_desc_to_json(&item, allocator))
	}
	result.properties = strings_clone(desc.properties, allocator)
	if wgsl, ok := desc.wgsl.?; ok {
		result.wgsl = wgsl_source_to_json(wgsl, allocator)
	}
	if msl, ok := desc.msl.?; ok {
		result.msl = msl_source_to_json(msl, allocator)
	}
	if hlsl, ok := desc.hlsl.?; ok {
		result.hlsl = mln_plugin_abi.Hlsl_Source_Json {
			shared   = strings.clone(hlsl.shared, allocator),
			vertex   = strings.clone(hlsl.vertex, allocator),
			fragment = strings.clone(hlsl.fragment, allocator),
		}
	}
	if desc.spirv != nil {
		result.spirv = slice.clone_to_dynamic(desc.spirv, allocator)
	}
	if glsl_es, ok := desc.glsl_es.?; ok {
		result.glsl_es = glsl_es_source_to_json(glsl_es, allocator)
	}
	return result
}

@(private = "file")
shader_stages_to_json :: proc(s: mln_plugin.Shader_Stages) -> mln_plugin_abi.Shader_Stages_Json {
	switch s {
	case .Vertex:
		return .Vertex
	case .Fragment:
		return .Fragment
	case .Both:
		return .Both
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.variants_json_destroy`.
@(private = "file")
variants_to_json :: proc(v: mln_plugin.Variants, allocator := context.allocator) -> mln_plugin_abi.Variants_Json {
	switch defined in v {
	case mln_plugin.Variants_All:
		return mln_plugin_abi.Variants_Json_All{}
	case mln_plugin.Variants_Standing:
		return mln_plugin_abi.Variants_Json_Standing{}
	case mln_plugin.Variants_Per_Vertex:
		return mln_plugin_abi.Variants_Json_Per_Vertex{}
	case string:
		return strings.clone(defined, allocator)
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.block_desc_json_destroy`.
@(private = "file")
block_desc_to_json :: proc(
	b: mln_plugin.Block_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Block_Desc_Json {
	members := make([dynamic]mln_plugin_abi.Block_Member_Json, 0, len(b.members), allocator)
	for &item in b.members {
		append(&members, block_member_to_json(&item, allocator))
	}
	return mln_plugin_abi.Block_Desc_Json {
		name = strings.clone(b.name, allocator),
		byte_size = b.byte_size,
		members = members,
	}
}

@(private = "file", require_results)
block_member_type_to_json :: proc(ty: mln_plugin.Block_Member_Type) -> mln_plugin_abi.Block_Member_Type_Json {
	switch n in ty {
	case mln_plugin.Block_Member_Type_Float:
		return mln_plugin_abi.Block_Member_Type_Json_Float{}
	case mln_plugin.Block_Member_Type_Int:
		return mln_plugin_abi.Block_Member_Type_Json_Int{}
	case mln_plugin.Block_Member_Type_Uint:
		return mln_plugin_abi.Block_Member_Type_Json_Uint{}
	case mln_plugin.Block_Member_Type_Vec2:
		return mln_plugin_abi.Block_Member_Type_Json_Vec2{}
	case mln_plugin.Block_Member_Type_Vec3:
		return mln_plugin_abi.Block_Member_Type_Json_Vec3{}
	case mln_plugin.Block_Member_Type_Vec4:
		return mln_plugin_abi.Block_Member_Type_Json_Vec4{}
	case mln_plugin.Block_Member_Type_Mat4:
		return mln_plugin_abi.Block_Member_Type_Json_Mat4{}
	case u32:
		return n
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.block_member_json_destroy`.
@(private = "file")
block_member_to_json :: proc(
	m: ^mln_plugin.Block_Member,
	allocator := context.allocator,
) -> mln_plugin_abi.Block_Member_Json {
	return mln_plugin_abi.Block_Member_Json {
		name = strings.clone(m.name, allocator),
		ty = block_member_type_to_json(m.ty),
		offset = m.offset,
	}
}

@(private = "file", require_results)
buffer_kind_to_json :: proc(kind: mln_plugin.Buffer_Kind) -> mln_plugin_abi.Buffer_Kind_Json {
	switch kind {
	case .Uniform:
		return .Uniform
	case .Draw_Uniform:
		return .Draw_Uniform
	case .Storage:
		return .Storage
	case .Vertices_Uint:
		return .Vertices_Uint
	case .Vertices_Float:
		return .Vertices_Float
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.buffer_desc_json_destroy`.
@(private = "file")
buffer_desc_to_json :: proc(
	b: ^mln_plugin.Buffer_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Buffer_Desc_Json {
	result := mln_plugin_abi.Buffer_Desc_Json {
		name           = strings.clone(b.name, allocator),
		kind           = buffer_kind_to_json(b.kind),
		slot           = b.slot,
		stages         = shader_stages_to_json(b.stages),
		variants       = variants_to_json(b.variants, allocator),
		storage_stride = b.storage_stride,
	}
	if block, ok := b.block.?; ok {
		result.block = block_desc_to_json(block, allocator)
	}
	return result
}

@(private = "file")
attribute_format_to_json :: proc(f: mln_plugin.Attribute_Format) -> mln_plugin_abi.Attribute_Format_Json {
	switch f {
	case .Byte:
		return .Byte
	case .Byte2:
		return .Byte2
	case .Byte3:
		return .Byte3
	case .Byte4:
		return .Byte4
	case .U_Byte:
		return .U_Byte
	case .U_Byte2:
		return .U_Byte2
	case .U_Byte3:
		return .U_Byte3
	case .U_Byte4:
		return .U_Byte4
	case .Short:
		return .Short
	case .Short2:
		return .Short2
	case .Short3:
		return .Short3
	case .Short4:
		return .Short4
	case .U_Short:
		return .U_Short
	case .U_Short2:
		return .U_Short2
	case .U_Short3:
		return .U_Short3
	case .U_Short4:
		return .U_Short4
	case .Int:
		return .Int
	case .Int2:
		return .Int2
	case .Int3:
		return .Int3
	case .Int4:
		return .Int4
	case .U_Int:
		return .U_Int
	case .U_Int2:
		return .U_Int2
	case .U_Int3:
		return .U_Int3
	case .U_Int4:
		return .U_Int4
	case .Float:
		return .Float
	case .Float2:
		return .Float2
	case .Float3:
		return .Float3
	case .Float4:
		return .Float4
	case .U_Byte4_Normalized:
		return .U_Byte4_Normalized
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.attribute_desc_json_destroy`.
@(private = "file")
attribute_desc_to_json :: proc(
	a: ^mln_plugin.Attribute_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Attribute_Desc_Json {
	return mln_plugin_abi.Attribute_Desc_Json {
		name = strings.clone(a.name, allocator),
		format = attribute_format_to_json(a.format),
		variants = variants_to_json(a.variants, allocator),
	}
}

@(private = "file", require_results)
texture_read_to_json :: proc(read: mln_plugin.Texture_Read) -> mln_plugin_abi.Texture_Read_Json {
	switch read {
	case .Filtered:
		return .Filtered
	case .Unfiltered:
		return .Unfiltered
	case .Texels:
		return .Texels
	case .Depth_Compare:
		return .Depth_Compare
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.texture_desc_json_destroy`.
@(private = "file")
texture_desc_to_json :: proc(
	t: ^mln_plugin.Texture_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Texture_Desc_Json {
	return mln_plugin_abi.Texture_Desc_Json {
		name = strings.clone(t.name, allocator),
		read = texture_read_to_json(t.read),
		stages = shader_stages_to_json(t.stages),
		variants = variants_to_json(t.variants, allocator),
	}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.wgsl_source_json_destroy`.
@(private = "file")
wgsl_source_to_json :: proc(
	w: mln_plugin.Wgsl_Source,
	allocator := context.allocator,
) -> mln_plugin_abi.Wgsl_Source_Json {
	return mln_plugin_abi.Wgsl_Source_Json {
		vertex = strings.clone(w.vertex, allocator),
		fragment = strings.clone(w.fragment, allocator),
		prelude = strings.clone(w.prelude, allocator),
	}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.msl_source_json_destroy`.
@(private = "file")
msl_source_to_json :: proc(
	m: mln_plugin.Msl_Source,
	allocator := context.allocator,
) -> mln_plugin_abi.Msl_Source_Json {
	return mln_plugin_abi.Msl_Source_Json {
		vertex_main_function = strings.clone(m.vertex_main_function, allocator),
		fragment_main_function = strings.clone(m.fragment_main_function, allocator),
		source = strings.clone(m.source, allocator),
		fast_math = m.fast_math,
	}
}

@(private = "file")
glsl_precision_to_json :: proc(p: mln_plugin.Glsl_Precision) -> mln_plugin_abi.Glsl_Precision_Json {
	switch p {
	case .Low:
		return .Low
	case .Medium:
		return .Medium
	case .High:
		return .High
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.glsl_es_source_json_destroy`.
@(private = "file")
glsl_es_source_to_json :: proc(
	g: mln_plugin.Glsl_Es_Source,
	allocator := context.allocator,
) -> mln_plugin_abi.Glsl_Es_Source_Json {
	result: mln_plugin_abi.Glsl_Es_Source_Json
	result.vertex = strings.clone(g.vertex, allocator)
	result.fragment = strings.clone(g.fragment, allocator)
	result.member_precisions = make(
		[dynamic]mln_plugin_abi.Glsl_Es_Member_Precision_Json,
		0,
		len(g.member_precisions),
		allocator,
	)
	for mp in g.member_precisions {
		append(
			&result.member_precisions,
			mln_plugin_abi.Glsl_Es_Member_Precision_Json {
				block_name = strings.clone(mp.block_name, allocator),
				precision = glsl_precision_to_json(mp.precision),
				member_names = strings_clone(mp.member_names, allocator),
			},
		)
	}
	result.attribute_precisions = make(
		[dynamic]mln_plugin_abi.Glsl_Es_Attribute_Precision_Json,
		0,
		len(g.attribute_precisions),
		allocator,
	)
	for ap in g.attribute_precisions {
		append(
			&result.attribute_precisions,
			mln_plugin_abi.Glsl_Es_Attribute_Precision_Json {
				precision = glsl_precision_to_json(ap.precision),
				attribute_names = strings_clone(ap.attribute_names, allocator),
			},
		)
	}
	result.highp_samplers = strings_clone(g.highp_samplers, allocator)
	return result
}

// Fails on a fixed zero-length array type, which the Plugin ABI cannot say, and
// on a length above `max(u32)`. Returns memory from `allocator`; free with
// `mln_plugin_abi.expr_type_json_destroy`.
@(private)
expr_type_to_json :: proc(
	ty: ^mln_plugin.Expr_Type,
	allocator := context.allocator,
) -> (
	value: mln_plugin_abi.Expr_Type_Json,
	err: mln_plugin.Error,
) {
	switch array in ty {
	case mln_plugin.Expr_Type_Null:
		return mln_plugin_abi.Expr_Type_Json_Null{}, nil
	case mln_plugin.Expr_Type_Boolean:
		return mln_plugin_abi.Expr_Type_Json_Boolean{}, nil
	case mln_plugin.Expr_Type_Number:
		return mln_plugin_abi.Expr_Type_Json_Number{}, nil
	case mln_plugin.Expr_Type_String:
		return mln_plugin_abi.Expr_Type_Json_String{}, nil
	case mln_plugin.Expr_Type_Color:
		return mln_plugin_abi.Expr_Type_Json_Color{}, nil
	case mln_plugin.Expr_Type_Object:
		return mln_plugin_abi.Expr_Type_Json_Object{}, nil
	case mln_plugin.Expr_Type_Value:
		return mln_plugin_abi.Expr_Type_Json_Value{}, nil
	case mln_plugin.Expr_Type_Array:
		len_json: Maybe(u32)
		if n, ok := array.len.?; ok {
			if n == 0 {
				return {}, mln_plugin.error_invalid_argument("fixed zero-length array expression types are not supported over the Plugin ABI")
			}
			len_u32, fits := support.try_int_cast(u32, n)
			if !fits {
				return {}, mln_plugin.error_invalid_argument("array expression type length exceeds u32::MAX")
			}
			len_json = len_u32
		}
		item := expr_type_to_json(array.item, allocator) or_return
		return mln_plugin_abi.Expr_Type_Json_Array{item = new_clone(item, allocator), len = len_json}, nil
	}
	return {}, nil
}

// Fails as `expr_type_to_json` does. Returns memory from `allocator`; free with
// `mln_plugin_abi.expr_params_json_destroy`.
@(private)
expr_params_to_json :: proc(
	params: ^mln_plugin.Expr_Params,
	allocator := context.allocator,
) -> (
	value: mln_plugin_abi.Expr_Params_Json,
	err: mln_plugin.Error,
) {
	switch &types in params {
	case [dynamic]mln_plugin.Expr_Type:
		out := make([dynamic]mln_plugin_abi.Expr_Type_Json, 0, len(types), allocator)
		defer if err != nil {
			fixed := mln_plugin_abi.Expr_Params_Json(out)
			mln_plugin_abi.expr_params_json_destroy(&fixed, allocator)
		}
		for &ty in types {
			append(&out, expr_type_to_json(&ty, allocator) or_return)
		}
		return out, nil
	case mln_plugin.Expr_Params_Varargs:
		item := expr_type_to_json((^mln_plugin.Expr_Type)(&types), allocator) or_return
		return mln_plugin_abi.Expr_Params_Json_Varargs(item), nil
	}
	return {}, nil
}

// Returns memory from `allocator`; free with `delete`.
@(private)
expr_capabilities_to_json :: proc(
	caps: mln_plugin.Expr_Capabilities,
	allocator := context.allocator,
) -> [dynamic]mln_plugin_abi.Expr_Capability_Json {
	out := make([dynamic]mln_plugin_abi.Expr_Capability_Json, allocator)
	if .Camera in caps {
		append(&out, mln_plugin_abi.Expr_Capability_Json.Camera)
	}
	if .Host in caps {
		append(&out, mln_plugin_abi.Expr_Capability_Json.Host)
	}
	if .Tile in caps {
		append(&out, mln_plugin_abi.Expr_Capability_Json.Tile)
	}
	if .Feature in caps {
		append(&out, mln_plugin_abi.Expr_Capability_Json.Feature)
	}
	return out
}

@(private = "file", require_results)
distance_metric_to_json :: proc(distance_metric: mln_plugin.Distance_Metric) -> mln_plugin_abi.Distance_Metric_Json {
	switch metric in distance_metric {
	case mln_plugin.Distance_Metric_Spherical:
		return mln_plugin_abi.Distance_Metric_Json_Spherical{radius_m = metric.radius_m}
	case mln_plugin.Distance_Metric_Planar:
		return mln_plugin_abi.Distance_Metric_Json_Planar{}
	}
	return {}
}

// Returns memory from `allocator`; free with
// `mln_plugin_abi.projection_desc_json_destroy`.
@(private, require_results)
projection_desc_to_json :: proc(
	desc: ^mln_plugin.Projection_Desc,
	allocator := context.allocator,
) -> mln_plugin_abi.Projection_Desc_Json {
	return mln_plugin_abi.Projection_Desc_Json {
		name = strings.clone(desc.name, allocator),
		tile_matrix_set = tile_matrix_set_to_json(desc.tile_matrix_set),
		valid_bounds = crs_bounds_to_json(desc.valid_bounds),
		latitude_range = desc.latitude_range,
		meters_per_unit = desc.meters_per_unit,
		wraps = desc.wraps,
		distance_metric = distance_metric_to_json(desc.distance_metric),
	}
}

@(private = "file")
crs_point_to_json :: proc(pt: mln_plugin.Crs_Point) -> mln_plugin_abi.Crs_Point_Json {
	return mln_plugin_abi.Crs_Point_Json{x = pt.x, y = pt.y}
}

@(private = "file")
crs_bounds_to_json :: proc(b: mln_plugin.Crs_Bounds) -> mln_plugin_abi.Crs_Bounds_Json {
	return mln_plugin_abi.Crs_Bounds_Json{min = crs_point_to_json(b.min), max = crs_point_to_json(b.max)}
}

@(private = "file")
tile_matrix_set_to_json :: proc(tms: mln_plugin.Tile_Matrix_Set) -> mln_plugin_abi.Tile_Matrix_Set_Json {
	return mln_plugin_abi.Tile_Matrix_Set_Json {
		origin = crs_point_to_json(tms.origin),
		extent_at_zoom0 = tms.extent_at_zoom0,
	}
}

@(private, require_results)
member_place_to_json :: proc(place: mln_plugin.Member_Place) -> mln_plugin_abi.Member_Place_Json {
	return .Layer if place == .Layer else .Root
}
