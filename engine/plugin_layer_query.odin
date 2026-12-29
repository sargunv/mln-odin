package mln_engine

// Plugin rendered-feature hit and frame-query adapters.
//
// Every `mln_plugin.Error` lives in temp memory.

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// Hit & frame query backends

// The context a plugin tests a tile's feature against a query with.
//
// Stack-built by `engine_hit_cx_make`; its pointers are borrowed: valid until
// the hit test returns. Lend it as `&cx.hit_cx_backend`; the C Plugin ABI host
// calls the SDK's `hit_cx_<x>(&cx.hit_cx_backend, ..)`. Free it with
// `engine_hit_cx_destroy`.
Engine_Hit_Cx :: struct {
	hit_cx_backend:  mln_plugin.Hit_Cx,
	evaluated:       Engine_Arc_Evaluated_Layer, // Owned.
	view:            Engine_View,
	region:          ^Query_Region,
	feature:         ^mln_style.Geometry_Tile_Feature,
	feature_state:   ^mln_style.Feature_State,
	query_geometry:  [dynamic][2]i16, // Owned.
	screen_geometry: [dynamic]mln_plugin.Screen_Point, // Owned.
	feature_rings:   [dynamic][dynamic][2]i16, // Owned.
}

// Copies the query's and the feature's geometry into `allocator`, which may be
// the temp allocator, and takes a reference of its own to the evaluated layer
// of `values`. Free it with `engine_hit_cx_destroy`.
@(require_results)
engine_hit_cx_make :: proc(
	values: ^Dynamic_Layer_Values,
	region: ^Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
	allocator := context.allocator,
) -> Engine_Hit_Cx {
	feature_rings := make([dynamic][dynamic][2]i16, 0, len(geometry.rings), allocator)
	for ring in geometry.rings {
		append(&feature_rings, slice.clone_to_dynamic(ring[:], allocator))
	}
	return {
		hit_cx_backend = {vtable = &engine_hit_cx_vtable},
		evaluated = engine_arc_evaluated_layer_make(support.arc_clone(values.evaluated)),
		view = engine_view_make(region.view),
		region = region,
		feature = feature,
		feature_state = feature_state,
		query_geometry = slice.clone_to_dynamic(region.geometry, allocator),
		screen_geometry = slice.clone_to_dynamic(region.screen, allocator),
		feature_rings = feature_rings,
	}
}

engine_hit_cx_destroy :: proc(self: ^Engine_Hit_Cx) {
	engine_evaluated_layer_destroy(&self.evaluated)
	delete(self.query_geometry)
	delete(self.screen_geometry)
	for ring in self.feature_rings {
		delete(ring)
	}
	delete(self.feature_rings)
	self^ = {}
}

// The feature with its state at the view's zoom. The context borrows `self` and
// what it borrows.
@(private, require_results)
engine_hit_cx_eval_context :: proc(self: ^Engine_Hit_Cx) -> mln_style.Evaluation_Context {
	return engine_hit_cx_eval_context_at(self, view_zoom(self.region.view))
}

// As `engine_hit_cx_eval_context`, at `zoom`.
@(private, require_results)
engine_hit_cx_eval_context_at :: proc(self: ^Engine_Hit_Cx, zoom: f64) -> mln_style.Evaluation_Context {
	return {
		zoom = zoom,
		feature = self.feature,
		feature_state = self.feature_state,
		global_state = self.region.global_state,
		canonical = &self.region.projector.tile_id.canonical,
		world = view_world(self.region.view),
	}
}

// The feature's value of the layout property at `slot`. Fails for a slot out of
// range or one of another type.
//
// `extract` gives the property's value, borrowed from `prop`, and its default,
// which it copies into `allocator`; `ok` is false for a property that isn't of
// the type `T`. Returns memory from `allocator`.
@(private)
engine_hit_cx_eval_layout_value :: proc(
	$T: typeid,
	self: ^Engine_Hit_Cx,
	slot: u32,
	$extract: proc(
		prop: ^mln_style.Dynamic_Property_Value,
		def: ^mln_style.Dynamic_Default,
		allocator: runtime.Allocator,
	) -> (
		value: ^mln_style.Property_Value(T),
		default: T,
		ok: bool,
	),
	allocator := context.allocator,
) -> (
	value: T,
	err: mln_plugin.Error,
) {
	idx := int(slot)
	style := self.evaluated.inner.style
	if idx >= len(style.layout) {
		return {}, layout_slot_error(slot, "out of range")
	}
	prop := &style.layout[idx]
	desc := mln_style.dynamic_style_layer_type_layout_property(style.layer_type, idx)
	if desc == nil {
		return {}, layout_slot_error(slot, "out of range")
	}
	pv, default, matches := extract(prop, &desc.default, allocator)
	if !matches {
		return {}, layout_slot_error(slot, "has mismatched property type")
	}
	switch &v in pv {
	case mln_style.Property_Value_Undefined:
		return default, nil
	case T:
		when T == string {
			delete(default, allocator)
			return strings.clone(v, allocator), nil
		} else {
			return v, nil
		}
	case mln_style.Property_Expression(T):
		// Layout properties were evaluated at the tile's overscaled_z during build.
		eval_cx := engine_hit_cx_eval_context_at(self, f64(self.region.tile_id.overscaled_z))
		return mln_style.property_expression_evaluate(&v, &eval_cx, default, allocator), nil
	}
	return {}, nil
}

@(private = "file", rodata)
engine_hit_cx_vtable := mln_plugin.Hit_Cx_VTable {
	info                         = engine_hit_cx_info,
	evaluated                    = engine_hit_cx_evaluated,
	view                         = engine_hit_cx_view,
	feature_ring                 = engine_hit_cx_feature_ring,
	eval_paint_f32               = engine_hit_cx_eval_paint_f32,
	eval_paint_bool              = engine_hit_cx_eval_paint_bool,
	eval_paint_color             = engine_hit_cx_eval_paint_color,
	eval_paint_vec2              = engine_hit_cx_eval_paint_vec2,
	eval_paint_enum              = engine_hit_cx_eval_paint_enum,
	eval_paint_rotation_degrees  = engine_hit_cx_eval_paint_rotation_degrees,
	eval_paint_string            = engine_hit_cx_eval_paint_string,
	eval_layout_f32              = engine_hit_cx_eval_layout_f32,
	eval_layout_bool             = engine_hit_cx_eval_layout_bool,
	eval_layout_color            = engine_hit_cx_eval_layout_color,
	eval_layout_vec2             = engine_hit_cx_eval_layout_vec2,
	eval_layout_rotation_degrees = engine_hit_cx_eval_layout_rotation_degrees,
	eval_layout_enum             = engine_hit_cx_eval_layout_enum,
	eval_layout_string           = engine_hit_cx_eval_layout_string,
	ground_height                = engine_hit_cx_ground_height,
	translated_query_geometry    = engine_hit_cx_translated_query_geometry,
	plane_geometry               = engine_hit_cx_plane_geometry,
	viewport_point               = engine_hit_cx_viewport_point,
	map_aligned_scale_at         = engine_hit_cx_map_aligned_scale_at,
	pitch_scaled_size            = engine_hit_cx_pitch_scaled_size,
	shows                        = engine_hit_cx_shows,
}

// Its geometry borrows `backend`.
@(private = "file")
engine_hit_cx_info :: proc(backend: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit_Info {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return {
		tile_id = from_unwrapped_tile_id(self.region.projector.tile_id),
		pixels_to_tile_units = self.region.pixels_to_tile_units,
		has_ground = self.region.ground != nil,
		query_geometry = self.query_geometry[:],
		screen_geometry = self.screen_geometry[:],
		feature_ring_count = len(self.feature_rings),
	}
}

@(private = "file")
engine_hit_cx_evaluated :: proc(backend: ^mln_plugin.Hit_Cx) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
engine_hit_cx_view :: proc(backend: ^mln_plugin.Hit_Cx) -> ^mln_plugin.View {
	return &container_of(backend, Engine_Hit_Cx, "hit_cx_backend").view.view_backend
}

// Borrows `backend`; nil out of range, never for an empty ring.
@(private = "file")
engine_hit_cx_feature_ring :: proc(backend: ^mln_plugin.Hit_Cx, index: int) -> [][2]i16 {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	if index < 0 || index >= len(self.feature_rings) {
		return nil
	}
	ring := self.feature_rings[index][:]
	if raw_data(ring) == nil {
		@(static, rodata)
		empty_storage: [1][2]i16
		return empty_storage[:0]
	}
	return ring
}

@(private = "file")
engine_hit_cx_eval_paint_f32 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if x, ok := mln_style.dynamic_value_evaluate_float(v, &eval_cx); ok {
			return x, nil
		}
	}
	return 0, paint_slot_error(slot, "is not a float property")
}

@(private = "file")
engine_hit_cx_eval_paint_bool :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: bool, err: mln_plugin.Error) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if x, ok := mln_style.dynamic_value_evaluate_bool(v, &eval_cx); ok {
			return x, nil
		}
	}
	return false, paint_slot_error(slot, "is not a bool property")
}

@(private = "file")
engine_hit_cx_eval_paint_color :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if color, ok := mln_style.dynamic_value_evaluate_color(v, &eval_cx); ok {
			return from_color(color), nil
		}
	}
	return {}, paint_slot_error(slot, "is not a color property")
}

@(private = "file")
engine_hit_cx_eval_paint_vec2 :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if xy, ok := mln_style.dynamic_value_evaluate_vec2(v, &eval_cx); ok {
			return xy, nil
		}
	}
	return {}, paint_slot_error(slot, "is not a vec2 property")
}

@(private = "file")
engine_hit_cx_eval_paint_enum :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: u32, err: mln_plugin.Error) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	desc := mln_style.dynamic_style_layer_type_paint_property(self.evaluated.inner.style.layer_type, int(slot))
	if desc == nil {
		return 0, paint_slot_error(slot, "out of range")
	}
	enum_default, ok := &desc.default.(mln_style.Dynamic_Default_Enum)
	if !ok {
		return 0, paint_slot_error(slot, "is not an enum property")
	}
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		index, found := mln_style.dynamic_evaluated_evaluate_enum_index(
			v,
			&eval_cx,
			enum_default.variants[:],
			enum_default.default,
		)
		if found {
			return index, nil
		}
	}
	return 0, paint_slot_error(slot, "is not an enum property")
}

@(private = "file")
engine_hit_cx_eval_paint_rotation_degrees :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if r, ok := mln_style.dynamic_value_evaluate_rotation(v, &eval_cx); ok {
			return f32(r.angle), nil
		}
	}
	return 0, paint_slot_error(slot, "is not a rotation property")
}

// Returns the text in memory from `allocator`.
@(private = "file")
engine_hit_cx_eval_paint_string :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	eval_cx := engine_hit_cx_eval_context(self)
	if v := paint_value(self, slot); v != nil {
		if s, ok := mln_style.dynamic_evaluated_evaluate_string(v, &eval_cx, allocator); ok {
			return s, nil
		}
	}
	return "", paint_slot_error(slot, "is not a string/enum property")
}

@(private = "file")
engine_hit_cx_eval_layout_f32 :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: f32, err: mln_plugin.Error) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return engine_hit_cx_eval_layout_value(f32, self, slot, extract_layout_float)
}

@(private = "file")
engine_hit_cx_eval_layout_bool :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: bool,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return engine_hit_cx_eval_layout_value(bool, self, slot, extract_layout_bool)
}

@(private = "file")
engine_hit_cx_eval_layout_color :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	color := engine_hit_cx_eval_layout_value(mln_style.Color, self, slot, extract_layout_color) or_return
	return from_color(color), nil
}

@(private = "file")
engine_hit_cx_eval_layout_vec2 :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return engine_hit_cx_eval_layout_value([2]f32, self, slot, extract_layout_vec2)
}

@(private = "file")
engine_hit_cx_eval_layout_rotation_degrees :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	r := engine_hit_cx_eval_layout_value(mln_style.Rotation, self, slot, extract_layout_rotation) or_return
	return f32(r.angle), nil
}

@(private = "file")
engine_hit_cx_eval_layout_enum :: proc(backend: ^mln_plugin.Hit_Cx, slot: u32) -> (value: u32, err: mln_plugin.Error) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	desc := mln_style.dynamic_style_layer_type_layout_property(self.evaluated.inner.style.layer_type, int(slot))
	if desc == nil {
		return 0, layout_slot_error(slot, "out of range")
	}
	enum_default, ok := &desc.default.(mln_style.Dynamic_Default_Enum)
	if !ok {
		return 0, layout_slot_error(slot, "is not an enum property")
	}
	val := engine_hit_cx_eval_layout_value(string, self, slot, extract_layout_enum) or_return
	defer delete(val)
	position, found := slice.linear_search(enum_default.variants[:], val)
	return u32(position) if found else enum_default.default, nil
}

// Returns the text in memory from `allocator`.
@(private = "file")
engine_hit_cx_eval_layout_string :: proc(
	backend: ^mln_plugin.Hit_Cx,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return engine_hit_cx_eval_layout_value(string, self, slot, extract_layout_string, allocator)
}

@(private = "file")
engine_hit_cx_ground_height :: proc(backend: ^mln_plugin.Hit_Cx, point: [2]i16) -> f64 {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return query_region_ground_height(self.region, point)
}

// Returns memory from `allocator`.
@(private = "file")
engine_hit_cx_translated_query_geometry :: proc(
	backend: ^mln_plugin.Hit_Cx,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
	allocator: runtime.Allocator,
) -> (
	geometry: [][2]i16,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	bearing := f32(-view_bearing_rad(self.region.view))
	translated, ok := translate_query_geometry(
		self.region.geometry,
		translate,
		to_translate_anchor(anchor),
		bearing,
		self.region.pixels_to_tile_units,
		allocator,
	)
	if !ok {
		return slice.clone(self.region.geometry, allocator), nil
	}
	return translated[:], nil
}

// Returns memory from `allocator`.
@(private = "file")
engine_hit_cx_plane_geometry :: proc(
	backend: ^mln_plugin.Hit_Cx,
	elevation_m: f64,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
	allocator: runtime.Allocator,
) -> (
	geometry: [][2]i16,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	points := query_region_plane_geometry(self.region, elevation_m, translate, to_translate_anchor(anchor), allocator)
	return points[:], nil
}

// Always ok: other hosts may not answer.
@(private = "file")
engine_hit_cx_viewport_point :: proc(
	backend: ^mln_plugin.Hit_Cx,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> (
	point: [2]f32,
	ok: bool,
) {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return query_region_viewport_point(self.region, {x, y}, elevation_m), true
}

@(private = "file")
engine_hit_cx_map_aligned_scale_at :: proc(backend: ^mln_plugin.Hit_Cx, x: f64, y: f64) -> f64 {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return tile_projector_map_aligned_scale_at(self.region.projector, &{x, y})
}

@(private = "file")
engine_hit_cx_pitch_scaled_size :: proc(
	backend: ^mln_plugin.Hit_Cx,
	size: f32,
	point: [2]i16,
	elevation_m: f64,
	pitch_scale: mln_plugin.Alignment,
	pitch_alignment: mln_plugin.Alignment,
) -> f32 {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return query_region_pitch_scaled_size(
		self.region,
		size,
		point,
		elevation_m,
		to_pitch_scale_type(pitch_scale),
		to_alignment_type(pitch_alignment),
	)
}

@(private = "file")
engine_hit_cx_shows :: proc(backend: ^mln_plugin.Hit_Cx, x: f64, y: f64, elevation_m: f64) -> bool {
	self := container_of(backend, Engine_Hit_Cx, "hit_cx_backend")
	return query_region_shows(self.region, {x, y}, elevation_m)
}

// Stack-built by `engine_frame_query_cx_ro_make`; its borrowed pointers are
// valid until the query returns. Free it with
// `engine_frame_query_cx_ro_destroy`.
@(private)
Engine_Frame_Query_Cx_Ro :: struct {
	frame_query_cx_read_backend: mln_plugin.Frame_Query_Cx_Read_Backend,
	evaluated:                   Engine_Arc_Evaluated_Layer, // Owned.
	view:                        Engine_View,
	query:                       ^Dynamic_Frame_Query, // Borrowed: valid until the query returns.
	screen_geometry:             [dynamic]mln_plugin.Screen_Point, // Owned.
}

// Copies the query's geometry into `allocator` and takes a reference of its own
// to the evaluated layer. Free it with `engine_frame_query_cx_ro_destroy`.
@(private, require_results)
engine_frame_query_cx_ro_make :: proc(
	query: ^Dynamic_Frame_Query,
	allocator := context.allocator,
) -> Engine_Frame_Query_Cx_Ro {
	return {
		frame_query_cx_read_backend = {vtable = &engine_frame_query_cx_ro_vtable},
		evaluated = engine_arc_evaluated_layer_make(support.arc_clone(query.values.evaluated)),
		view = engine_view_make(query.view),
		query = query,
		screen_geometry = slice.clone_to_dynamic(query.geometry, allocator),
	}
}

@(private)
engine_frame_query_cx_ro_destroy :: proc(self: ^Engine_Frame_Query_Cx_Ro) {
	engine_evaluated_layer_destroy(&self.evaluated)
	delete(self.screen_geometry)
	self^ = {}
}

@(private = "file", rodata)
engine_frame_query_cx_ro_vtable := mln_plugin.Frame_Query_Cx_Read_Backend_VTable {
	evaluated         = engine_frame_query_cx_ro_evaluated,
	view              = engine_frame_query_cx_ro_view,
	geometry          = engine_frame_query_cx_ro_geometry,
	has_ground        = engine_frame_query_cx_ro_has_ground,
	ground_height     = engine_frame_query_cx_ro_ground_height,
	ground_visibility = engine_frame_query_cx_ro_ground_visibility,
}

@(private = "file")
engine_frame_query_cx_ro_evaluated :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
engine_frame_query_cx_ro_view :: proc(backend: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> ^mln_plugin.View {
	self := container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend")
	return &self.view.view_backend
}

// The result borrows `backend`.
@(private = "file")
engine_frame_query_cx_ro_geometry :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
) -> []mln_plugin.Screen_Point {
	return container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend").screen_geometry[:]
}

@(private = "file")
engine_frame_query_cx_ro_has_ground :: proc(backend: ^mln_plugin.Frame_Query_Cx_Read_Backend) -> bool {
	self := container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend")
	_, has_ground := dynamic_frame_query_ground(self.query, unwrapped_tile_id_make(0, 0, 0))
	return has_ground
}

// 0 for an invalid tile, or without a ground.
@(private = "file")
engine_frame_query_cx_ro_ground_height :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
	tile_id: mln_plugin.Tile_Id,
	x: f32,
	y: f32,
) -> f32 {
	self := container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend")
	tile, err := unwrapped_tile_id(tile_id)
	if err != nil {
		return 0.0
	}
	g, ok := dynamic_frame_query_ground(self.query, tile)
	return tile_ground_height(&g, {x, y}) if ok else 0.0
}

// 1 for an invalid tile, or without a ground.
@(private = "file")
engine_frame_query_cx_ro_ground_visibility :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Read_Backend,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> f64 {
	self := container_of(backend, Engine_Frame_Query_Cx_Ro, "frame_query_cx_read_backend")
	tile, err := unwrapped_tile_id(tile_id)
	if err != nil {
		return 1.0
	}
	g, ok := dynamic_frame_query_ground(self.query, tile)
	if !ok {
		return 1.0
	}
	return tile_ground_visibility(&g, self.query.view, {x, y}, elevation_m)
}

@(private)
Engine_Frame_Query_Cx_Rw :: struct {
	frame_query_cx_backend: mln_plugin.Frame_Query_Cx_Backend,
	hits:                   ^[dynamic]Tile_Feature, // Borrowed: valid until the query returns.
}

// The `rw` of an `mln_plugin.Frame_Query_Cx`, as `&rw.frame_query_cx_backend`.
@(private, require_results)
engine_frame_query_cx_rw_make :: proc(hits: ^[dynamic]Tile_Feature) -> Engine_Frame_Query_Cx_Rw {
	return {frame_query_cx_backend = {vtable = &engine_frame_query_cx_rw_vtable}, hits = hits}
}

// Parses a GeoJSON Feature object and appends it to `hits`, which owns it, in
// memory from the allocator of `hits`.
push_geojson_feature :: proc(hits: ^[dynamic]Tile_Feature, geojson_feature: string) -> (err: mln_plugin.Error) {
	allocator := hits.allocator if hits.allocator.procedure != nil else context.allocator
	parsed, parse_err := geojson.geo_json_from_json_str(geojson_feature, allocator)
	if parse_err != nil {
		return mln_plugin.error_invalid_argumentf("invalid GeoJSON: %s", serde_json.error_text(parse_err))
	}
	if _, ok := parsed.(geojson.Feature); !ok {
		geojson.geo_json_destroy(&parsed, allocator)
		return mln_plugin.error_invalid_argument("geojson_feature must be a GeoJSON Feature object")
	}
	features, features_err := mln_style.features(parsed, allocator)
	if features_err != nil {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "invalid GeoJSON feature: ")
		geojson.error_format(&message, features_err)
		return mln_plugin.error_invalid_argument(strings.to_string(message))
	}
	if converted, ok := pop_safe(&features); ok {
		append(hits, tile_feature_from_feature(converted, allocator))
	}
	for &feature in features {
		mln_style.feature_destroy(&feature, allocator)
	}
	delete(features)
	return nil
}

@(private = "file", rodata)
engine_frame_query_cx_rw_vtable := mln_plugin.Frame_Query_Cx_Backend_VTable {
	push_feature_json  = engine_frame_query_cx_rw_push_feature_json,
	push_point_feature = engine_frame_query_cx_rw_push_point_feature,
}

@(private = "file")
engine_frame_query_cx_rw_push_feature_json :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Backend,
	geojson_feature: string,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Frame_Query_Cx_Rw, "frame_query_cx_backend")
	return push_geojson_feature(self.hits, geojson_feature)
}

@(private = "file")
engine_frame_query_cx_rw_push_point_feature :: proc(
	backend: ^mln_plugin.Frame_Query_Cx_Backend,
	position: mln_plugin.Lat_Lng,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Frame_Query_Cx_Rw, "frame_query_cx_backend")
	ll := to_lat_lng(position) or_return
	point := geo_types.point_make(ll.lon, ll.lat)
	hits := self.hits
	append(
		hits,
		Tile_Feature {
			geometry = geo_types.Geometry(f64)(point),
			allocator = hits.allocator if hits.allocator.procedure != nil else context.allocator,
		},
	)
	return nil
}

// The layer's paint value at `slot`, borrowed; nil out of range.
@(private = "file", require_results)
paint_value :: proc(self: ^Engine_Hit_Cx, slot: u32) -> ^mln_style.Dynamic_Evaluated {
	return mln_style.dynamic_evaluated_paint_get(&self.evaluated.inner.paint, int(slot))
}

// The error for the paint slot `slot`, of which `what` is wrong.
@(private = "file", require_results)
paint_slot_error :: proc(slot: u32, what: string) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argumentf("paint slot %d %s", slot, what)
}
