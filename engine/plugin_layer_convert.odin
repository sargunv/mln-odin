package mln_engine

// Conversions, handle casts, and evaluated-layer adapters between `mln_plugin`
// and `mln_engine`.
//
// The vtables of the handle wrappers are private to this file, so other files
// build the wrappers with the `engine_<x>_make` and, for a boxed handle,
// `engine_<x>_create` procs.
//
// Every `mln_plugin.Error` lives in temp memory.

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// `id` as a plugin's feature id; nil for `Identifier_Null`. Takes ownership of
// `id`, whose string is from `allocator`, as the result's is; free that with
// `mln_plugin.feature_id_destroy`.
@(require_results)
from_identifier :: proc(id: mln_style.Identifier, allocator := context.allocator) -> Maybe(mln_plugin.Feature_Id) {
	switch v in id {
	case mln_style.Identifier_Null:
		return nil
	case u64:
		return mln_plugin.Feature_Id(v)
	case i64:
		return mln_plugin.Feature_Id(v)
	case f64:
		MAX_SAFE_INT :: f64(9_007_199_254_740_991.0)
		if support.is_finite(v) && v - support.trunc(v) == 0.0 && -MAX_SAFE_INT <= v && v <= MAX_SAFE_INT {
			if v >= 0.0 {
				return mln_plugin.Feature_Id(support.saturating_cast(u64, v))
			}
			return mln_plugin.Feature_Id(support.saturating_cast(i64, v))
		}
		text := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&text, v)
		return mln_plugin.Feature_Id(strings.clone(strings.to_string(text), allocator))
	case string:
		return mln_plugin.Feature_Id(v)
	}
	return nil
}

// Value conversions

@(private, require_results)
to_color :: proc(c_: mln_plugin.Color) -> mln_style.Color {
	if mln_plugin.color_is_none(c_) {
		return mln_style.COLOR_NONE
	}
	alpha := support.clamp_nan(c_.a, 0.0, 1.0)
	if math.is_nan(alpha) {
		// `color_rgba` asserts that alpha is no NaN, which a plugin can give.
		color := mln_style.color_rgba(c_.r, c_.g, c_.b, 0.0)
		color.a = alpha
		return color
	}
	return mln_style.color_rgba(c_.r, c_.g, c_.b, alpha)
}

@(private, require_results)
from_color :: proc(c_: mln_style.Color) -> mln_plugin.Color {
	if c_ == mln_style.COLOR_NONE {
		return mln_plugin.COLOR_NONE
	}
	rgba := mln_style.color_straight_rgba(c_)
	return {rgba[0], rgba[1], rgba[2], rgba[3]}
}

@(private)
to_lat_lng :: proc(ll: mln_plugin.Lat_Lng) -> (lat_lng: mln_style.Lat_Lng, err: mln_plugin.Error) {
	if !support.is_finite(ll.latitude) || !support.is_finite(ll.longitude) {
		return {}, mln_plugin.error_invalid_argument("latitude and longitude must be finite")
	}
	return mln_style.lat_lng_saturating(ll.latitude, ll.longitude, .Unwrapped), nil
}

@(private, require_results)
from_lat_lng :: proc(ll: mln_style.Lat_Lng) -> mln_plugin.Lat_Lng {
	return {ll.lat, ll.lon}
}

// nil where a component is not finite.
@(private, require_results)
to_ground_frame :: proc(frame: mln_style.Ground_Frame) -> Maybe(mln_plugin.Ground_Frame) {
	east, north := ([2]f32)(frame.east), ([2]f32)(frame.north)
	if !support.is_finite(east) || !support.is_finite(north) {
		return nil
	}
	return mln_plugin.Ground_Frame{east = east, north = north}
}

@(private, require_results)
from_overscaled_tile_id :: proc(id: Overscaled_Tile_ID) -> mln_plugin.Tile_Id {
	return {
		overscaled_z = u32(id.overscaled_z),
		wrap = i32(id.wrap),
		canonical_z = u32(id.canonical.z),
		canonical_x = id.canonical.x,
		canonical_y = id.canonical.y,
	}
}

@(private, require_results)
from_unwrapped_tile_id :: proc(id: Unwrapped_Tile_ID) -> mln_plugin.Tile_Id {
	return {
		overscaled_z = u32(id.canonical.z),
		wrap = i32(id.wrap),
		canonical_z = u32(id.canonical.z),
		canonical_x = id.canonical.x,
		canonical_y = id.canonical.y,
	}
}

@(private)
overscaled_tile_id :: proc(id: mln_plugin.Tile_Id) -> (tile_id: Overscaled_Tile_ID, err: mln_plugin.Error) {
	oz, oz_ok := support.try_int_cast(u8, id.overscaled_z)
	if !oz_ok {
		return {}, mln_plugin.error_invalid_argument("overscaled_z out of range")
	}
	wrap, wrap_ok := support.try_int_cast(i16, id.wrap)
	if !wrap_ok {
		return {}, mln_plugin.error_invalid_argument("tile wrap out of range")
	}
	cz, cz_ok := support.try_int_cast(u8, id.canonical_z)
	if !cz_ok {
		return {}, mln_plugin.error_invalid_argument("canonical_z out of range")
	}
	canonical, canonical_err := mln_style.canonical_tile_id_make_checked(cz, id.canonical_x, id.canonical_y)
	if canonical_err != nil {
		return {}, mln_plugin.error_invalid_argument(canonical_err.message)
	}
	overscaled, overscaled_err := overscaled_tile_id_try_make(oz, wrap, canonical)
	if overscaled_err != nil {
		return {}, mln_plugin.error_invalid_argument(overscaled_err.message)
	}
	return overscaled, nil
}

@(private)
unwrapped_tile_id :: proc(id: mln_plugin.Tile_Id) -> (tile_id: Unwrapped_Tile_ID, err: mln_plugin.Error) {
	wrap, wrap_ok := support.try_int_cast(i16, id.wrap)
	if !wrap_ok {
		return {}, mln_plugin.error_invalid_argument("tile wrap out of range")
	}
	cz, cz_ok := support.try_int_cast(u8, id.canonical_z)
	if !cz_ok {
		return {}, mln_plugin.error_invalid_argument("canonical_z out of range")
	}
	canonical, canonical_err := mln_style.canonical_tile_id_make_checked(cz, id.canonical_x, id.canonical_y)
	if canonical_err != nil {
		return {}, mln_plugin.error_invalid_argument(canonical_err.message)
	}
	return Unwrapped_Tile_ID{wrap, canonical}, nil
}

@(private, require_results)
from_projection_variant :: proc(v: mln_gfx.Projection_Variant) -> mln_plugin.Projection_Variant {
	@(static, rodata)
	projection_variants := [mln_gfx.Projection_Variant]mln_plugin.Projection_Variant {
		.Mercator      = .Mercator,
		.Globe         = .Globe,
		.Terrain       = .Mercator_Standing,
		.Globe_Terrain = .Globe_Standing,
	}
	return projection_variants[v]
}

@(private, require_results)
to_projection_variant :: proc(v: mln_plugin.Projection_Variant) -> mln_gfx.Projection_Variant {
	@(static, rodata)
	projection_variants := [mln_plugin.Projection_Variant]mln_gfx.Projection_Variant {
		.Mercator          = .Mercator,
		.Globe             = .Globe,
		.Mercator_Standing = .Terrain,
		.Globe_Standing    = .Globe_Terrain,
	}
	return projection_variants[v]
}

@(private, require_results)
from_projection_ubo :: proc(u: mln_gfx.Projection_UBO) -> mln_plugin.Projection_Ubo {
	return {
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
to_projection_ubo :: proc(u: ^mln_plugin.Projection_Ubo) -> mln_gfx.Projection_UBO {
	return {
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
to_translate_anchor :: proc(a: mln_plugin.Alignment) -> mln_style.Translate_Anchor_Type {
	@(static, rodata)
	translate_anchors := [mln_plugin.Alignment]mln_style.Translate_Anchor_Type {
		.Map      = .Map,
		.Viewport = .Viewport,
	}
	return translate_anchors[a]
}

@(private, require_results)
to_alignment_type :: proc(a: mln_plugin.Alignment) -> mln_style.Alignment_Type {
	@(static, rodata)
	alignment_types := [mln_plugin.Alignment]mln_style.Alignment_Type {
		.Map      = .Map,
		.Viewport = .Viewport,
	}
	return alignment_types[a]
}

@(private, require_results)
to_pitch_scale_type :: proc(a: mln_plugin.Alignment) -> mln_style.Circle_Pitch_Scale_Type {
	@(static, rodata)
	pitch_scale_types := [mln_plugin.Alignment]mln_style.Circle_Pitch_Scale_Type {
		.Map      = .Map,
		.Viewport = .Viewport,
	}
	return pitch_scale_types[a]
}

// A feature's type as a plugin's.
@(require_results)
from_feature_type :: proc(t: mln_style.Feature_Type) -> mln_plugin.Feature_Type {
	@(static, rodata)
	feature_types := [mln_style.Feature_Type]mln_plugin.Feature_Type {
		.Unknown     = .Unknown,
		.Point       = .Point,
		.Line_String = .Line_String,
		.Polygon     = .Polygon,
	}
	return feature_types[t]
}

@(private, require_results)
from_map_mode :: proc(m: Map_Mode) -> mln_plugin.Map_Mode {
	@(static, rodata)
	map_modes := [Map_Mode]mln_plugin.Map_Mode {
		.Continuous = .Continuous,
		.Static     = .Static,
		.Tile       = .Tile,
	}
	return map_modes[m]
}

@(private, require_results)
from_passes :: proc(passes: Passes) -> mln_plugin.Render_Passes {
	out: mln_plugin.Render_Passes
	if .Opaque in passes {
		out += {.Opaque}
	}
	if .Translucent in passes {
		out += {.Translucent}
	}
	return out
}

@(private, require_results)
to_pass :: proc(pass: mln_plugin.Render_Pass) -> Pass {
	@(static, rodata)
	passes := [mln_plugin.Render_Pass]Pass {
		.Opaque      = .Opaque,
		.Translucent = .Translucent,
	}
	return passes[pass]
}

@(private, require_results)
to_color_mode :: proc(m: mln_plugin.Color_Mode) -> mln_gfx.Color_Mode {
	switch m {
	case .Alpha_Blended:
		return mln_gfx.COLOR_MODE_ALPHA_BLENDED
	case .Destination_Over:
		return mln_gfx.COLOR_MODE_DESTINATION_OVER
	case .Unblended:
		return mln_gfx.COLOR_MODE_UNBLENDED
	case .Additive:
		return mln_gfx.COLOR_MODE_ADDITIVE
	case .Disabled:
		return {}
	}
	return mln_gfx.COLOR_MODE_ALPHA_BLENDED
}

@(private, require_results)
to_cull_face_mode :: proc(m: mln_plugin.Cull_Face_Mode) -> mln_gfx.Cull_Face_Mode {
	@(static, rodata)
	sides := [mln_plugin.Cull_Face_Side]mln_gfx.Cull_Face_Side_Type {
		.Back           = .Back,
		.Front          = .Front,
		.Front_And_Back = .Front_And_Back,
	}
	@(static, rodata)
	windings := [mln_plugin.Cull_Face_Winding]mln_gfx.Cull_Face_Winding_Type {
		.Ccw = .Counter_Clockwise,
		.Cw  = .Clockwise,
	}
	return {enabled = m.enabled, side = sides[m.side], winding = windings[m.winding]}
}

@(private, require_results)
to_draw_mode :: proc(m: mln_plugin.Draw_Mode) -> mln_gfx.Draw_Mode {
	switch size in m {
	case mln_plugin.Draw_Mode_Triangles:
		return mln_gfx.DRAW_MODE_TRIANGLES
	case mln_plugin.Draw_Mode_Triangle_Strip:
		return mln_gfx.DRAW_MODE_TRIANGLE_STRIP
	case mln_plugin.Draw_Mode_Triangle_Fan:
		return {kind = .Triangle_Fan, size = 0.0}
	case mln_plugin.Draw_Mode_Lines:
		return mln_gfx.draw_mode_lines(f32(size) if size > 0.0 else 1.0)
	case mln_plugin.Draw_Mode_Line_Loop:
		return {kind = .Line_Loop, size = f32(size) if size > 0.0 else 1.0}
	case mln_plugin.Draw_Mode_Line_Strip:
		return {kind = .Line_Strip, size = f32(size) if size > 0.0 else 1.0}
	case mln_plugin.Draw_Mode_Points:
		return {kind = .Points, size = f32(size) if size > 0.0 else 1.0}
	}
	return mln_gfx.DRAW_MODE_TRIANGLES
}

@(private, require_results)
to_draw_options :: proc(o: mln_plugin.Draw_Options) -> Draw {
	@(static, rodata)
	sub_layers := [mln_plugin.Sub_Layer]Sub_Layer {
		.L0 = .L0,
		.L1 = .L1,
		.L2 = .L2,
	}
	depth: Depth
	switch mode in o.depth {
	case mln_plugin.Depth_Mode_Layer:
		depth = Depth_Layer {
			sub_layer = sub_layers[mode.sub_layer],
			mask      = .Read_Write if mode.write else .Read_Only,
		}
	case mln_plugin.Depth_Mode_Off:
		depth = Depth_Off{}
	case mln_plugin.Depth_Mode_Volume:
		depth = Depth_Volume {
			mask = .Read_Write if mode.write else .Read_Only,
		}
	}
	return {order = o.order, opaque = o.opaque, depth = depth, clip = o.clip}
}

@(private, require_results)
to_layer_blend :: proc(b: mln_plugin.Layer_Blend) -> mln_style.Layer_Blend_Type {
	@(static, rodata)
	layer_blends := [mln_plugin.Layer_Blend]mln_style.Layer_Blend_Type {
		.Normal       = .Normal,
		.Multiply     = .Multiply,
		.Screen       = .Screen,
		.Overlay      = .Overlay,
		.Darken       = .Darken,
		.Lighten      = .Lighten,
		.Color_Dodge  = .Color_Dodge,
		.Color_Burn   = .Color_Burn,
		.Hard_Light   = .Hard_Light,
		.Soft_Light   = .Soft_Light,
		.Difference   = .Difference,
		.Exclusion    = .Exclusion,
		.Hue          = .Hue,
		.Saturation   = .Saturation,
		.Color        = .Color,
		.Luminosity   = .Luminosity,
		.Plus_Lighter = .Plus_Lighter,
	}
	return layer_blends[b]
}

@(private, require_results)
to_texture_format :: proc(f: mln_plugin.Texture_Format) -> mln_gfx.Texture_Format {
	@(static, rodata)
	texture_formats := [mln_plugin.Texture_Format]mln_gfx.Texture_Format {
		.Rgba8_Unorm  = .Rgba8_Unorm,
		.R8_Unorm     = .R8_Unorm,
		.R16_Float    = .R16_Float,
		.R32_Float    = .R32_Float,
		.Rgba16_Float = .Rgba16_Float,
		.Rgba32_Float = .Rgba32_Float,
	}
	return texture_formats[f]
}

@(private, require_results)
from_channel_type :: proc(c_: mln_gfx.Texture_Channel_Data_Type) -> mln_plugin.Texture_Channel_Type {
	@(static, rodata)
	channel_types := [mln_gfx.Texture_Channel_Data_Type]mln_plugin.Texture_Channel_Type {
		.Unsigned_Byte = .Unsigned_Byte,
		.Half_Float    = .Half_Float,
		.Float         = .Float,
	}
	return channel_types[c_]
}

@(private, require_results)
to_channel_type :: proc(c_: mln_plugin.Texture_Channel_Type) -> mln_gfx.Texture_Channel_Data_Type {
	@(static, rodata)
	channel_types := [mln_plugin.Texture_Channel_Type]mln_gfx.Texture_Channel_Data_Type {
		.Unsigned_Byte = .Unsigned_Byte,
		.Half_Float    = .Half_Float,
		.Float         = .Float,
	}
	return channel_types[c_]
}

@(private)
to_texture_slot :: proc(slot: mln_plugin.Texture_Slot) -> (texture_slot: mln_gfx.Texture_Slot, err: mln_plugin.Error) {
	value, slot_err := mln_gfx.texture_slot_try_from_u32(u32(slot))
	if out_of_range, ok := slot_err.?; ok {
		message := strings.builder_make(context.temp_allocator)
		mln_gfx.texture_slot_out_of_range_format(&message, out_of_range)
		return {}, mln_plugin.error_invalid_argument(strings.to_string(message))
	}
	return value, nil
}

@(private, require_results)
to_sampler :: proc(s: mln_plugin.Sampler_State) -> mln_gfx.Sampler_State {
	@(static, rodata)
	wraps := [mln_plugin.Texture_Wrap]mln_gfx.Texture_Wrap_Type {
		.Clamp  = .Clamp,
		.Repeat = .Repeat,
	}
	@(static, rodata)
	filters := [mln_plugin.Texture_Filter]mln_gfx.Texture_Filter_Type {
		.Nearest = .Nearest,
		.Linear  = .Linear,
	}
	return {
		filter = filters[s.filter],
		wrap_u = wraps[s.wrap_u],
		wrap_v = wraps[s.wrap_v],
		max_anisotropy = max(s.max_anisotropy, 1),
		mipmapped = s.mipmapped,
	}
}

@(private, require_results)
to_placement_params :: proc(p: mln_plugin.Placement_Params) -> Dynamic_Placement_Params {
	@(static, rodata)
	overlaps := [mln_plugin.Overlap_Mode]Overlap {
		.Never       = .Never,
		.Always      = .Always,
		.Cooperative = .Cooperative,
	}
	return {
		overlap = overlaps[p.overlap],
		ignore_placement = p.ignore_placement,
		pitch_with_map = p.pitch_with_map,
		rotate_with_map = p.rotate_with_map,
		translate_px = p.translate_px,
		translate_anchor = to_translate_anchor(p.translate_anchor),
		box_scale = p.box_scale,
	}
}

@(private, require_results)
to_evaluation :: proc(ev: mln_plugin.Evaluation, time_point: Maybe(time.Tick)) -> Evaluation {
	opaque := .Opaque in ev.passes
	draws := opaque || .Translucent in ev.passes
	solid: Maybe(mln_style.Color)
	if color, ok := ev.solid_color.?; ok {
		solid = to_color(color)
	}
	repaint_at: Maybe(time.Tick)
	if ns, ok := ev.repaint_after_ns.?; ok {
		if t, timed := time_point.?; timed {
			// A delay that the tick can't count is as good as the last tick: a
			// deadline that never comes.
			delay := i64(min(ns, u64(max(i64))))
			repaint_at = time.Tick{intrinsics.saturating_add(t._nsec, delay)}
		}
	}
	placement: Maybe(Dynamic_Placement_Params)
	if params, ok := ev.placement.?; ok {
		placement = to_placement_params(params)
	}
	// The other fields are `EVALUATION_NONE`'s, the zero value.
	return {
		draws = draws,
		opaque = opaque,
		solid = solid,
		drapes_by_bearing = ev.drapes_by_bearing,
		drapes_by_zoom = ev.drapes_by_zoom,
		repaint = repaint_from_plugin(ev.needs_repaint, repaint_at),
		reads_collision_shapes = ev.reads_collision_shapes,
		reads_backdrop = ev.reads_backdrop,
		blends = ev.blends,
		casts_shadow = ev.casts_shadow,
		placement = placement,
	}
}

@(private, require_results)
to_draw_range :: proc(r: mln_plugin.Draw_Range) -> Draw_Range {
	return {
		first_index = r.first_index,
		index_count = r.index_count,
		base_vertex = r.base_vertex,
		first_instance = r.first_instance,
		instance_count = r.instance_count,
	}
}

@(private, require_results)
from_draw_range :: proc(r: Draw_Range) -> mln_plugin.Draw_Range {
	return {
		first_index = r.first_index,
		index_count = r.index_count,
		base_vertex = r.base_vertex,
		first_instance = r.first_instance,
		instance_count = r.instance_count,
	}
}

// A binding of `binding`'s buffer, with a reference of its own, to `program`'s
// attributes. Returns memory from `allocator`; free it with
// `vertex_binding_destroy`.
@(private)
convert_vertex_binding :: proc(
	program: ^mln_gfx.Program,
	binding: ^mln_plugin.Vertex_Binding,
	allocator := context.allocator,
) -> (
	vertex_binding: Vertex_Binding,
	err: mln_plugin.Error,
) {
	buf := downcast_vertex_buffer(binding.buffer) or_return
	if binding.stride == 0 {
		return {}, mln_plugin.error_invalid_argument("vertex_binding.stride must not be zero")
	}
	attrs := make([dynamic]Vertex_Attribute, 0, len(binding.attributes), allocator)
	defer if err != nil {
		delete(attrs)
	}
	for attr in binding.attributes {
		static_name := resolve_attribute_name(program, attr.name) or_return
		append(
			&attrs,
			Vertex_Attribute{name = static_name, format = to_attribute_format(attr.format), offset = attr.offset},
		)
	}
	return vertex_binding_starting_at(vertex_binding_make(buf, binding.stride, attrs), binding.first_vertex), nil
}

// Host & owned GPU resource handles

@(private)
Engine_Host :: struct {
	host_backend: mln_plugin.Host,
}

@(private, rodata)
engine_host_vtable := mln_plugin.Host_VTable {
	create_program = engine_host_create_program,
}

// The program's handle is from `context.allocator`, which must be thread-safe.
@(private = "file")
engine_host_create_program :: proc(
	backend: ^mln_plugin.Host,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	return create_program(desc)
}

// A vertex buffer lent to a plugin, destroyed with this box. Render thread
// only.
@(private)
Engine_Vertex_Buffer :: struct {
	vertex_buffer_handle: mln_plugin.Vertex_Buffer,
	inner:                Vertex_Buffer, // Owned.
	allocator:            runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_vertex_buffer_vtable := mln_plugin.Vertex_Buffer_VTable {
	destroy = engine_vertex_buffer_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.vertex_buffer_destroy`.
@(private, require_results)
engine_vertex_buffer_create :: proc(
	inner: Vertex_Buffer,
	allocator := context.allocator,
) -> ^mln_plugin.Vertex_Buffer {
	self := new(Engine_Vertex_Buffer, allocator)
	self^ = {
		vertex_buffer_handle = {vtable = &engine_vertex_buffer_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.vertex_buffer_handle
}

// The `Engine_Vertex_Buffer` that `handle` is the interface of; `ok` is false
// for another implementation's.
@(private = "file", require_results)
as_engine_vertex_buffer :: proc(handle: ^mln_plugin.Vertex_Buffer) -> (self: ^Engine_Vertex_Buffer, ok: bool) {
	if handle == nil || handle.vtable != &engine_vertex_buffer_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Vertex_Buffer, "vertex_buffer_handle"), true
}

// Destroys the vertex buffer, then frees the box.
@(private = "file")
engine_vertex_buffer_destroy :: proc(handle: ^mln_plugin.Vertex_Buffer) {
	self := container_of(handle, Engine_Vertex_Buffer, "vertex_buffer_handle")
	vertex_buffer_destroy(&self.inner)
	free(self, self.allocator)
}

// An index buffer lent to a plugin, destroyed with this box. Render thread
// only.
@(private)
Engine_Index_Buffer :: struct {
	index_buffer_handle: mln_plugin.Index_Buffer,
	inner:               Index_Buffer, // Owned.
	allocator:           runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_index_buffer_vtable := mln_plugin.Index_Buffer_VTable {
	destroy = engine_index_buffer_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.index_buffer_destroy`.
@(private, require_results)
engine_index_buffer_create :: proc(inner: Index_Buffer, allocator := context.allocator) -> ^mln_plugin.Index_Buffer {
	self := new(Engine_Index_Buffer, allocator)
	self^ = {
		index_buffer_handle = {vtable = &engine_index_buffer_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.index_buffer_handle
}

// The `Engine_Index_Buffer` that `handle` is the interface of; `ok` is false
// for another implementation's.
@(private = "file", require_results)
as_engine_index_buffer :: proc(handle: ^mln_plugin.Index_Buffer) -> (self: ^Engine_Index_Buffer, ok: bool) {
	if handle == nil || handle.vtable != &engine_index_buffer_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Index_Buffer, "index_buffer_handle"), true
}

// Destroys the index buffer, then frees the box.
@(private = "file")
engine_index_buffer_destroy :: proc(handle: ^mln_plugin.Index_Buffer) {
	self := container_of(handle, Engine_Index_Buffer, "index_buffer_handle")
	store_shared_destroy(&self.inner)
	free(self, self.allocator)
}

// A texture lent to a plugin. Counted by reference: the last release destroys
// it. Render thread only.
@(private)
Engine_Texture :: struct {
	using arc:      support.Arc,
	texture_handle: mln_plugin.Texture,
	inner:          Texture, // Owned.
}

@(private = "file", rodata)
engine_texture_vtable := mln_plugin.Texture_VTable {
	id = engine_texture_id,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.texture_destroy`.
@(private, require_results)
engine_texture_create :: proc(inner: Texture, allocator := context.allocator) -> ^mln_plugin.Texture {
	self := support.arc_create(Engine_Texture{inner = inner}, engine_texture_destroy, allocator)
	self.texture_handle = {
		owner  = &self.arc,
		vtable = &engine_texture_vtable,
	}
	return &self.texture_handle
}

// The `Engine_Texture` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private = "file", require_results)
as_engine_texture :: proc(handle: ^mln_plugin.Texture) -> (self: ^Engine_Texture, ok: bool) {
	if handle == nil || handle.vtable != &engine_texture_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Texture, "texture_handle"), true
}

@(private = "file")
engine_texture_destroy :: proc(self: ^Engine_Texture) {
	store_shared_destroy(&self.inner)
}

@(private = "file")
engine_texture_id :: proc(handle: ^mln_plugin.Texture) -> u64 {
	return container_of(handle, Engine_Texture, "texture_handle").inner.holder.id
}

// A render target lent to a plugin, destroyed with this box. Render thread
// only.
@(private)
Engine_Target :: struct {
	target_handle: mln_plugin.Target,
	inner:         Target, // Owned.
	allocator:     runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_target_vtable := mln_plugin.Target_VTable {
	texture = engine_target_texture,
	destroy = engine_target_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.target_destroy`.
@(private, require_results)
engine_target_create :: proc(inner: Target, allocator := context.allocator) -> ^mln_plugin.Target {
	self := new(Engine_Target, allocator)
	self^ = {
		target_handle = {vtable = &engine_target_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.target_handle
}

// The `Engine_Target` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private = "file", require_results)
as_engine_target :: proc(handle: ^mln_plugin.Target) -> (self: ^Engine_Target, ok: bool) {
	if handle == nil || handle.vtable != &engine_target_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Target, "target_handle"), true
}

// Destroys the render target, then frees the box.
@(private = "file")
engine_target_destroy :: proc(handle: ^mln_plugin.Target) {
	self := container_of(handle, Engine_Target, "target_handle")
	target_destroy(&self.inner)
	free(self, self.allocator)
}

// A new handle to the target's texture; free it with
// `mln_plugin.texture_destroy`.
@(private = "file")
engine_target_texture :: proc(handle: ^mln_plugin.Target) -> ^mln_plugin.Texture {
	self := container_of(handle, Engine_Target, "target_handle")
	texture := store_shared_clone(&self.inner.texture)
	return engine_texture_create(texture, self.allocator)
}

// A paint-attribute snapshot lent to a plugin, destroyed with this box. Render
// thread only.
@(private)
Engine_Paint_Attributes :: struct {
	paint_attributes_handle: mln_plugin.Paint_Attributes,
	inner:                   Paint_Attributes, // Owned.
	allocator:               runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_paint_attributes_vtable := mln_plugin.Paint_Attributes_VTable {
	destroy = engine_paint_attributes_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.paint_attributes_destroy`.
@(private, require_results)
engine_paint_attributes_create :: proc(
	inner: Paint_Attributes,
	allocator := context.allocator,
) -> ^mln_plugin.Paint_Attributes {
	self := new(Engine_Paint_Attributes, allocator)
	self^ = {
		paint_attributes_handle = {vtable = &engine_paint_attributes_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.paint_attributes_handle
}

// The `Engine_Paint_Attributes` that `handle` is the interface of; `ok` is
// false for another implementation's.
@(private = "file", require_results)
as_engine_paint_attributes :: proc(
	handle: ^mln_plugin.Paint_Attributes,
) -> (
	self: ^Engine_Paint_Attributes,
	ok: bool,
) {
	if handle == nil || handle.vtable != &engine_paint_attributes_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Paint_Attributes, "paint_attributes_handle"), true
}

// Destroys the paint-attribute snapshot, then frees the box.
@(private = "file")
engine_paint_attributes_destroy :: proc(handle: ^mln_plugin.Paint_Attributes) {
	self := container_of(handle, Engine_Paint_Attributes, "paint_attributes_handle")
	paint_attributes_destroy(&self.inner)
	free(self, self.allocator)
}

// A mesh lent to a plugin, destroyed with this box. Render thread only.
@(private)
Engine_Mesh :: struct {
	mesh_handle: mln_plugin.Mesh,
	inner:       Objects_Mesh, // Owned.
	allocator:   runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_mesh_vtable := mln_plugin.Mesh_VTable {
	seq     = engine_mesh_seq,
	destroy = engine_mesh_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.mesh_destroy`.
@(private, require_results)
engine_mesh_create :: proc(inner: Objects_Mesh, allocator := context.allocator) -> ^mln_plugin.Mesh {
	self := new(Engine_Mesh, allocator)
	self^ = {
		mesh_handle = {vtable = &engine_mesh_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.mesh_handle
}

// The `Engine_Mesh` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private = "file", require_results)
as_engine_mesh :: proc(handle: ^mln_plugin.Mesh) -> (self: ^Engine_Mesh, ok: bool) {
	if handle == nil || handle.vtable != &engine_mesh_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Mesh, "mesh_handle"), true
}

// Destroys the mesh, then frees the box.
@(private = "file")
engine_mesh_destroy :: proc(handle: ^mln_plugin.Mesh) {
	self := container_of(handle, Engine_Mesh, "mesh_handle")
	objects_mesh_destroy(&self.inner)
	free(self, self.allocator)
}

@(private = "file")
engine_mesh_seq :: proc(handle: ^mln_plugin.Mesh) -> i64 {
	return objects_mesh_seq(&container_of(handle, Engine_Mesh, "mesh_handle").inner)
}

// A ground-height cache lent to a plugin, destroyed with this box. Render
// thread only.
@(private)
Engine_Ground_Heights :: struct {
	ground_heights_handle: mln_plugin.Ground_Heights,
	inner:                 Ground_Heights, // Owned.
	allocator:             runtime.Allocator, // the box's
}

@(private = "file", rodata)
engine_ground_heights_vtable := mln_plugin.Ground_Heights_VTable {
	destroy = engine_ground_heights_destroy,
}

// A new block from `allocator`, which takes ownership of `inner`. Free it with
// `mln_plugin.ground_heights_destroy`.
@(private, require_results)
engine_ground_heights_create :: proc(
	inner: Ground_Heights,
	allocator := context.allocator,
) -> ^mln_plugin.Ground_Heights {
	self := new(Engine_Ground_Heights, allocator)
	self^ = {
		ground_heights_handle = {vtable = &engine_ground_heights_vtable},
		inner = inner,
		allocator = allocator,
	}
	return &self.ground_heights_handle
}

// The `Engine_Ground_Heights` that `handle` is the interface of; `ok` is false
// for another implementation's.
@(private = "file", require_results)
as_engine_ground_heights :: proc(handle: ^mln_plugin.Ground_Heights) -> (self: ^Engine_Ground_Heights, ok: bool) {
	if handle == nil || handle.vtable != &engine_ground_heights_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Ground_Heights, "ground_heights_handle"), true
}

// Destroys the ground-height cache, then frees the box.
@(private = "file")
engine_ground_heights_destroy :: proc(handle: ^mln_plugin.Ground_Heights) {
	self := container_of(handle, Engine_Ground_Heights, "ground_heights_handle")
	ground_heights_destroy(&self.inner)
	free(self, self.allocator)
}

// The engine's object behind a plugin's handle
//
// Each gives what the handle wraps, borrowed: valid while the handle lives.
// They fail for a handle that another host made.

// The program lives for the process.
@(private)
downcast_program :: proc(p: ^mln_plugin.Program) -> (program: ^mln_gfx.Program, err: mln_plugin.Error) {
	wrapper, ok := as_engine_program(p)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("program was not created by the mln_engine host")
	}
	return wrapper.program, nil
}

@(private)
downcast_vertex_buffer :: proc(vb: ^mln_plugin.Vertex_Buffer) -> (buffer: ^Vertex_Buffer, err: mln_plugin.Error) {
	wrapper, ok := as_engine_vertex_buffer(vb)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("vertex buffer was not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_index_buffer :: proc(ib: ^mln_plugin.Index_Buffer) -> (buffer: ^Index_Buffer, err: mln_plugin.Error) {
	wrapper, ok := as_engine_index_buffer(ib)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("index buffer was not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_texture :: proc(tex: ^mln_plugin.Texture) -> (texture: ^Texture, err: mln_plugin.Error) {
	wrapper, ok := as_engine_texture(tex)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("texture was not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_target :: proc(target: ^mln_plugin.Target) -> (inner: ^Target, err: mln_plugin.Error) {
	wrapper, ok := as_engine_target(target)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("target was not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_paint_attributes :: proc(
	paint: ^mln_plugin.Paint_Attributes,
) -> (
	attributes: ^Paint_Attributes,
	err: mln_plugin.Error,
) {
	wrapper, ok := as_engine_paint_attributes(paint)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("paint attributes were not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_mesh :: proc(mesh: ^mln_plugin.Mesh) -> (inner: ^Objects_Mesh, err: mln_plugin.Error) {
	wrapper, ok := as_engine_mesh(mesh)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("mesh was not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

@(private)
downcast_ground_heights :: proc(
	heights: ^mln_plugin.Ground_Heights,
) -> (
	inner: ^Ground_Heights,
	err: mln_plugin.Error,
) {
	wrapper, ok := as_engine_ground_heights(heights)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("ground heights were not created by the mln_engine host")
	}
	return &wrapper.inner, nil
}

// Validates that `bytes_` has length `vertex_count * stride` with a non-zero
// stride.
validate_vertex_bytes :: proc(bytes_: []u8, vertex_count: int, stride: u32) -> mln_plugin.Error {
	if stride == 0 {
		return mln_plugin.error_invalid_argument("stride must not be zero")
	}
	expected, overflowed := intrinsics.overflow_mul(vertex_count, int(stride))
	if overflowed {
		return mln_plugin.error_invalid_argument("vertex_count * stride overflow")
	}
	if len(bytes_) != expected {
		return mln_plugin.error_invalid_argumentf(
			"vertex bytes length %d does not match vertex_count (%d) * stride (%d)",
			len(bytes_),
			vertex_count,
			stride,
		)
	}
	return nil
}

// Evaluated layer backends
//
// The `eval_paint_*` procs read one paint slot of a layer's evaluated values.
// They fail for a slot that isn't of the type they read, but the two that
// return only a `bool`.

// The error for the paint slot `slot`, of which `what` is wrong.
@(private = "file", require_results)
slot_error :: proc(slot: u32, what: string) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argumentf("paint slot %d %s", slot, what)
}

// False for a slot out of range.
@(require_results)
eval_paint_is_constant :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> bool {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	return prop != nil && mln_style.dynamic_evaluated_is_constant(prop)
}

// The uniform float in `slot`.
eval_paint_f32 :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_float(prop); ok {
			return v, nil
		}
	}
	return {}, slot_error(slot, "is not a float property")
}

// The constant float in `slot`, or `fallback` for one that isn't constant.
eval_paint_f32_constant_or :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	fallback: f32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop == nil {
		return {}, slot_error(slot, "out of range")
	}
	if mln_style.dynamic_value_as_float(prop) == nil {
		return {}, slot_error(slot, "is not a float property")
	}
	return mln_style.dynamic_evaluated_constant_or_float(prop, fallback), nil
}

// The uniform bool in `slot`.
eval_paint_bool :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> (value: bool, err: mln_plugin.Error) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_bool(prop); ok {
			return v, nil
		}
	}
	return {}, slot_error(slot, "is not a bool property")
}

// The uniform color in `slot`.
eval_paint_color :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
) -> (
	color: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_color(prop); ok {
			return from_color(v), nil
		}
	}
	return {}, slot_error(slot, "is not a color property")
}

// The constant color in `slot`, or `fallback` for one that isn't constant.
eval_paint_color_constant_or :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	fallback: mln_plugin.Color,
) -> (
	color: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop == nil {
		return {}, slot_error(slot, "out of range")
	}
	if mln_style.dynamic_value_as_color(prop) == nil {
		return {}, slot_error(slot, "is not a color property")
	}
	return from_color(mln_style.dynamic_evaluated_constant_or_color(prop, to_color(fallback))), nil
}

// The uniform vector in `slot`.
eval_paint_vec2 :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> (value: [2]f32, err: mln_plugin.Error) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_vec2(prop); ok {
			return v, nil
		}
	}
	return {}, slot_error(slot, "is not a vec2 property")
}

// The uniform coordinate in `slot`.
eval_paint_lat_lng :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
) -> (
	lat_lng: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_lat_lng(prop); ok {
			return from_lat_lng(v), nil
		}
	}
	return {}, slot_error(slot, "is not a lat_lng property")
}

// The uniform rotation in `slot`.
eval_paint_rotation_degrees :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
) -> (
	degrees: f32,
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_value_uniform_rotation(prop); ok {
			return f32(v.angle), nil
		}
	}
	return {}, slot_error(slot, "is not a rotation property")
}

// The uniform string or enum variant in `slot`. Borrowed: valid while `layer`
// lives.
eval_paint_str :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> (text: string, err: mln_plugin.Error) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		if v, ok := mln_style.dynamic_evaluated_uniform_str(prop); ok {
			return v, nil
		}
	}
	return {}, slot_error(slot, "is not a string/enum property")
}

// The index of the variant of the enum in `slot`.
eval_paint_enum :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32) -> (index: u32, err: mln_plugin.Error) {
	idx := int(slot)
	desc := mln_style.dynamic_style_layer_type_paint_property(layer.style.layer_type, idx)
	if desc == nil {
		return {}, slot_error(slot, "out of range")
	}
	enum_default, ok := &desc.default.(mln_style.Dynamic_Default_Enum)
	if !ok {
		return 0, slot_error(slot, "is not an enum property")
	}
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, idx)
	if prop != nil {
		variants := enum_default.variants[:]
		if v, found := mln_style.dynamic_evaluated_enum_index(prop, variants, enum_default.default); found {
			return v, nil
		}
	}
	return 0, slot_error(slot, "is not an enum property")
}

// The map in `slot`. Borrowed: valid while `layer` lives.
@(private = "file")
paint_map_at :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
) -> (
	value: ^mln_style.Dynamic_Map_Value(.Possibly_Evaluated),
	err: mln_plugin.Error,
) {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	if prop != nil {
		value = mln_style.dynamic_evaluated_as_map(prop)
	}
	if value == nil {
		return nil, slot_error(slot, "is not a map property")
	}
	return value, nil
}

// The keys of the map in `slot`. Returns the keys and their text in memory from
// `allocator`.
eval_paint_map_keys :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	allocator := context.allocator,
) -> (
	keys: [dynamic]string,
	err: mln_plugin.Error,
) {
	m := paint_map_at(layer, slot) or_return
	return mln_style.dynamic_map_value_keys(m, allocator), nil
}

// Whether the entry `key` of the map in `slot` doesn't depend on a
// feature; true for a slot out of range.
@(require_results)
eval_paint_map_is_constant :: proc(layer: ^Dynamic_Evaluated_Layer, slot: u32, key: string) -> bool {
	prop := mln_style.dynamic_evaluated_paint_get(&layer.paint, int(slot))
	return prop == nil || mln_style.dynamic_evaluated_map_is_constant(prop, key)
}

// The constant float of the entry `key` of the map in `slot`, nil where it has
// none.
eval_paint_map_f32 :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(f32),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Float(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a float map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	return constant if has_constant else nil, nil
}

// The constant bool of the entry `key` of the map in `slot`, nil where it has
// none.
eval_paint_map_bool :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(bool),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Bool(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a bool map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	return constant if has_constant else nil, nil
}

// The constant color of the entry `key` of the map in `slot`, nil where it has
// none or has `mln_style.COLOR_NONE`.
eval_paint_map_color :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	color: Maybe(mln_plugin.Color),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Color(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a color map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	if !has_constant || constant == mln_style.COLOR_NONE {
		return nil, nil
	}
	return from_color(constant), nil
}

// The constant vector of the entry `key` of the map in `slot`, nil where it has
// none.
eval_paint_map_vec2 :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe([2]f32),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Vec2(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a vec2 map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	return constant if has_constant else nil, nil
}

// The constant coordinate of the entry `key` of the map in `slot`, nil where it
// has none.
eval_paint_map_lat_lng :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	lat_lng: Maybe(mln_plugin.Lat_Lng),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a lat_lng map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	return from_lat_lng(constant) if has_constant else nil, nil
}

// The constant rotation of the entry `key` of the map in `slot`, nil where it
// has none.
eval_paint_map_rotation_degrees :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	degrees: Maybe(f32),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	m, ok := &paint_map.(mln_style.Dynamic_Map_Value_Rotation(.Possibly_Evaluated))
	if !ok {
		return nil, slot_error(slot, "is not a rotation map property")
	}
	constant, has_constant := mln_style.evaluated_map_constant(&m.property_map, key)
	return f32(constant.angle) if has_constant else nil, nil
}

// The constant string or enum variant of the entry `key` of the map in `slot`,
// nil where it has none. Returns memory from `allocator`.
eval_paint_map_string :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
	allocator := context.allocator,
) -> (
	text: Maybe(string),
	err: mln_plugin.Error,
) {
	paint_map := paint_map_at(layer, slot) or_return
	#partial switch &m in paint_map {
	case mln_style.Dynamic_Map_Value_String(.Possibly_Evaluated):
		constant, ok := mln_style.evaluated_map_constant(&m.property_map, key, allocator)
		return constant if ok else nil, nil
	case mln_style.Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		constant, ok := mln_style.evaluated_map_constant(&m.property_map, key, allocator)
		return constant if ok else nil, nil
	}
	return nil, slot_error(slot, "is not a string/enum map property")
}

// The index of the constant variant of the entry `key` of the enum map in
// `slot`, the default's for a variant the enum doesn't have; nil where the
// entry has none.
eval_paint_map_enum :: proc(
	layer: ^Dynamic_Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	index: Maybe(u32),
	err: mln_plugin.Error,
) {
	desc := mln_style.dynamic_style_layer_type_paint_property(layer.style.layer_type, int(slot))
	if desc == nil {
		return nil, slot_error(slot, "out of range")
	}
	inner, is_map := desc.default.(^mln_style.Dynamic_Default)
	if !is_map {
		return nil, slot_error(slot, "is not an enum map property")
	}
	enum_default, is_enum := &inner.(mln_style.Dynamic_Default_Enum)
	if !is_enum {
		return nil, slot_error(slot, "is not an enum map property")
	}
	paint_map := paint_map_at(layer, slot) or_return
	if _, ok := paint_map.(mln_style.Dynamic_Map_Value_Enum(.Possibly_Evaluated)); !ok {
		return nil, slot_error(slot, "is not an enum map property")
	}
	s, ok := mln_style.dynamic_map_value_constant_str(paint_map, key)
	if !ok {
		return nil, nil
	}
	position, found := slice.linear_search(enum_default.variants[:], s)
	return u32(position) if found else enum_default.default, nil
}

// Lends an evaluated layer to a plugin, owned or borrowed. Only an owned one
// has an `as_any`, which `paint_attributes` of a tile needs. Lend it as
// `&evaluated.evaluated_layer_backend`.
//
// Make one with `engine_arc_evaluated_layer_make` or
// `engine_ref_evaluated_layer_make`.
@(private)
Engine_Evaluated_Layer :: struct {
	evaluated_layer_backend: mln_plugin.Evaluated_Layer,
	// Strong where `owned`; else Borrowed: valid while the wrapper is used.
	inner:                   ^Dynamic_Evaluated_Layer,
	owned:                   bool,
}

// The owned form. Free it with `engine_evaluated_layer_destroy`.
@(private)
Engine_Arc_Evaluated_Layer :: Engine_Evaluated_Layer
// The borrowed form, which owns nothing.
@(private)
Engine_Ref_Evaluated_Layer :: Engine_Evaluated_Layer

// Takes ownership of one strong reference to `inner`
// (`support.arc_clone(layer)`).
@(private, require_results)
engine_arc_evaluated_layer_make :: proc(inner: ^Dynamic_Evaluated_Layer) -> Engine_Arc_Evaluated_Layer {
	return {evaluated_layer_backend = {vtable = &engine_evaluated_layer_vtable}, inner = inner, owned = true}
}

// Borrows `inner`.
@(private, require_results)
engine_ref_evaluated_layer_make :: proc(inner: ^Dynamic_Evaluated_Layer) -> Engine_Ref_Evaluated_Layer {
	return {evaluated_layer_backend = {vtable = &engine_evaluated_layer_vtable}, inner = inner, owned = false}
}

// Releases the layer where it owns a reference.
@(private)
engine_evaluated_layer_destroy :: proc(self: ^Engine_Evaluated_Layer) {
	inner := self.inner if self.owned else nil
	self^ = {}
	support.arc_release(inner)
}

// The wrapper where it owns its layer; else `any{}`.
@(private, require_results)
dynamic_evaluated_layer_as_any_holder :: proc(wrapper: ^Engine_Evaluated_Layer) -> any {
	if !wrapper.owned {
		return {}
	}
	return any{wrapper, typeid_of(Engine_Evaluated_Layer)}
}

@(private = "file", rodata)
engine_evaluated_layer_vtable := mln_plugin.Evaluated_Layer_VTable {
	id                         = engine_evaluated_layer_id,
	paint_is_constant          = engine_evaluated_layer_paint_is_constant,
	paint_f32                  = engine_evaluated_layer_paint_f32,
	paint_f32_constant_or      = engine_evaluated_layer_paint_f32_constant_or,
	paint_bool                 = engine_evaluated_layer_paint_bool,
	paint_color                = engine_evaluated_layer_paint_color,
	paint_color_constant_or    = engine_evaluated_layer_paint_color_constant_or,
	paint_vec2                 = engine_evaluated_layer_paint_vec2,
	paint_lat_lng              = engine_evaluated_layer_paint_lat_lng,
	paint_rotation_degrees     = engine_evaluated_layer_paint_rotation_degrees,
	paint_str                  = engine_evaluated_layer_paint_str,
	paint_enum                 = engine_evaluated_layer_paint_enum,
	paint_map_keys             = engine_evaluated_layer_paint_map_keys,
	paint_map_is_constant      = engine_evaluated_layer_paint_map_is_constant,
	paint_map_f32              = engine_evaluated_layer_paint_map_f32,
	paint_map_bool             = engine_evaluated_layer_paint_map_bool,
	paint_map_color            = engine_evaluated_layer_paint_map_color,
	paint_map_vec2             = engine_evaluated_layer_paint_map_vec2,
	paint_map_lat_lng          = engine_evaluated_layer_paint_map_lat_lng,
	paint_map_rotation_degrees = engine_evaluated_layer_paint_map_rotation_degrees,
	paint_map_string           = engine_evaluated_layer_paint_map_string,
	paint_map_enum             = engine_evaluated_layer_paint_map_enum,
	member_any                 = engine_evaluated_layer_member_any,
	as_any                     = engine_evaluated_layer_as_any,
}

// Borrowed: valid while the wrapper is used.
@(private = "file", require_results)
evaluated_layer_of :: proc(backend: ^mln_plugin.Evaluated_Layer) -> ^Dynamic_Evaluated_Layer {
	return container_of(backend, Engine_Evaluated_Layer, "evaluated_layer_backend").inner
}

// Borrowed: valid while the layer lives.
@(private = "file")
engine_evaluated_layer_id :: proc(backend: ^mln_plugin.Evaluated_Layer) -> string {
	return evaluated_layer_of(backend).style.id
}

@(private = "file")
engine_evaluated_layer_paint_is_constant :: proc(backend: ^mln_plugin.Evaluated_Layer, slot: u32) -> bool {
	return eval_paint_is_constant(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_f32 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	return eval_paint_f32(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_f32_constant_or :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	fallback: f32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	return eval_paint_f32_constant_or(evaluated_layer_of(backend), slot, fallback)
}

@(private = "file")
engine_evaluated_layer_paint_bool :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: bool,
	err: mln_plugin.Error,
) {
	return eval_paint_bool(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_color :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	return eval_paint_color(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_color_constant_or :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	fallback: mln_plugin.Color,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	return eval_paint_color_constant_or(evaluated_layer_of(backend), slot, fallback)
}

@(private = "file")
engine_evaluated_layer_paint_vec2 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	return eval_paint_vec2(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_lat_lng :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	return eval_paint_lat_lng(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_rotation_degrees :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	return eval_paint_rotation_degrees(evaluated_layer_of(backend), slot)
}

// Borrowed: valid while the layer lives.
@(private = "file")
engine_evaluated_layer_paint_str :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	return eval_paint_str(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_enum :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: u32,
	err: mln_plugin.Error,
) {
	return eval_paint_enum(evaluated_layer_of(backend), slot)
}

@(private = "file")
engine_evaluated_layer_paint_map_keys :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	keys: []string,
	err: mln_plugin.Error,
) {
	found := eval_paint_map_keys(evaluated_layer_of(backend), slot, allocator) or_return
	return found[:], nil
}

@(private = "file")
engine_evaluated_layer_paint_map_is_constant :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> bool {
	return eval_paint_map_is_constant(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_f32 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(f32),
	err: mln_plugin.Error,
) {
	return eval_paint_map_f32(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_bool :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(bool),
	err: mln_plugin.Error,
) {
	return eval_paint_map_bool(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_color :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(mln_plugin.Color),
	err: mln_plugin.Error,
) {
	return eval_paint_map_color(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_vec2 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe([2]f32),
	err: mln_plugin.Error,
) {
	return eval_paint_map_vec2(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_lat_lng :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(mln_plugin.Lat_Lng),
	err: mln_plugin.Error,
) {
	return eval_paint_map_lat_lng(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_rotation_degrees :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(f32),
	err: mln_plugin.Error,
) {
	return eval_paint_map_rotation_degrees(evaluated_layer_of(backend), slot, key)
}

@(private = "file")
engine_evaluated_layer_paint_map_string :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
	allocator: runtime.Allocator,
) -> (
	value: Maybe(string),
	err: mln_plugin.Error,
) {
	return eval_paint_map_string(evaluated_layer_of(backend), slot, key, allocator)
}

@(private = "file")
engine_evaluated_layer_paint_map_enum :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(u32),
	err: mln_plugin.Error,
) {
	return eval_paint_map_enum(evaluated_layer_of(backend), slot, key)
}

// Borrows the layer.
@(private = "file")
engine_evaluated_layer_member_any :: proc(backend: ^mln_plugin.Evaluated_Layer, name: string) -> any {
	base := mln_style.erased_layer_style_base(&evaluated_layer_of(backend).style.erased_layer_style)
	return borrow_parsed(mln_style.members_parsed(&base.members, name))
}

@(private = "file")
engine_evaluated_layer_as_any :: proc(backend: ^mln_plugin.Evaluated_Layer) -> any {
	return dynamic_evaluated_layer_as_any_holder(
		container_of(backend, Engine_Evaluated_Layer, "evaluated_layer_backend"),
	)
}
