package mln_engine

// Plugin tile-worker build and geometry builder adapters.
//
// Every `mln_plugin.Error` lives in temp memory.

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// Tile-worker build backends

// The feature a plugin loaded last. Free it with `loaded_feature_destroy`.
@(private)
Loaded_Feature :: struct {
	feature_index: int,
	feature:       Tile_Data_Feature, // Owned. It borrows the source layer.
	geometry:      mln_style.Tile_Feature_Geometry_Collection, // Owned.
}

@(private)
loaded_feature_destroy :: proc(self: ^Loaded_Feature) {
	tile_data_feature_destroy(&self.feature)
	mln_style.tile_feature_geometry_collection_destroy(&self.geometry)
	self^ = {}
}

// The context a plugin builds a tile's geometry with.
//
// Stack-built by `engine_tile_build_cx_make`; its borrowed pointers and slices
// are valid until the bucket is built. Lend it as `&cx.tile_build_cx_backend`;
// the C Plugin ABI host calls the SDK's
// `tile_build_cx_<x>(&cx.tile_build_cx_backend, ..)`. Free it with
// `engine_tile_build_cx_destroy`.
Engine_Tile_Build_Cx :: struct {
	tile_build_cx_backend: mln_plugin.Tile_Build_Cx,
	tile:                  Overscaled_Tile_ID,
	canonical:             mln_style.Canonical_Tile_ID,
	world:                 ^mln_style.World_Mapping, // Borrowed: valid until the bucket is built.
	zoom:                  f64,
	params:                mln_style.Property_Evaluation_Parameters, // Owned.
	mode:                  Map_Mode,
	pixel_ratio:           f32,
	first_load:            bool,
	selected_features:     []int, // Borrowed: valid until the bucket is built.
	source_layer:          ^Tile_Layer, // Borrowed: valid until the bucket is built.
	layers:                [dynamic]Engine_Arc_Evaluated_Layer, // Owned.
	cx:                    ^Dynamic_Build_Cx, // Borrowed: valid until the bucket is built.
	current:               Maybe(Loaded_Feature), // Owned.
	layout_text:           string, // Owned.
	// The files the features draw with, for the bucket.
	draw_resources:        Dynamic_Bucket, // Owned.
	allocator:             runtime.Allocator, // that of what it owns
}

// `source_layer` is `dynamic_build_cx_source_layer(cx)`'s, and must not move.
// What the context keeps comes from `allocator`; free it with
// `engine_tile_build_cx_destroy`.
@(require_results)
engine_tile_build_cx_make :: proc(
	cx: ^Dynamic_Build_Cx,
	source_layer: ^Tile_Layer,
	allocator := context.allocator,
) -> Engine_Tile_Build_Cx {
	params := dynamic_build_cx_parameters(cx)
	layers := make([dynamic]Engine_Arc_Evaluated_Layer, 0, len(cx.layers), allocator)
	for l in cx.layers {
		append(&layers, engine_arc_evaluated_layer_make(support.arc_clone(l)))
	}
	return {
		tile_build_cx_backend = {vtable = &engine_tile_build_cx_vtable},
		tile = cx.parameters.tile_id,
		canonical = cx.parameters.tile_id.canonical,
		world = &cx.parameters.world,
		zoom = dynamic_build_cx_zoom(cx),
		params = params,
		mode = cx.parameters.mode,
		pixel_ratio = cx.parameters.pixel_ratio,
		first_load = cx.first_load,
		selected_features = cx.selected_features,
		source_layer = source_layer,
		layers = layers,
		cx = cx,
		draw_resources = dynamic_bucket_default(allocator),
		allocator = allocator,
	}
}

engine_tile_build_cx_destroy :: proc(self: ^Engine_Tile_Build_Cx) {
	mln_style.property_evaluation_parameters_destroy(&self.params)
	support.destroy_list(&self.layers, engine_evaluated_layer_destroy)
	if loaded, ok := &self.current.?; ok {
		loaded_feature_destroy(loaded)
	}
	delete(self.layout_text, self.allocator)
	dynamic_bucket_destroy(&self.draw_resources)
	self^ = {}
}

// The evaluated layer at `index`, nil out of range. Borrowed: valid while
// `self` lives.
@(require_results)
engine_tile_build_cx_layer_ref :: proc(self: ^Engine_Tile_Build_Cx, index: int) -> ^Dynamic_Evaluated_Layer {
	if index < 0 || index >= len(self.layers) {
		return nil
	}
	return self.layers[index].inner
}

// Whether a feature is loaded.
@(require_results)
engine_tile_build_cx_has_loaded_feature :: proc(self: ^Engine_Tile_Build_Cx) -> bool {
	return self.current != nil
}

// The loaded feature's ring at `ring_index`; `ok` is false without a loaded
// feature or out of range, not for an empty ring. Borrowed: valid until the
// next feature loads.
@(require_results)
engine_tile_build_cx_raw_feature_ring :: proc(
	self: ^Engine_Tile_Build_Cx,
	ring_index: int,
) -> (
	ring: []mln_style.Geometry_Coordinate,
	ok: bool,
) {
	loaded := (&self.current.?) or_return
	if ring_index < 0 || ring_index >= len(loaded.geometry.rings) {
		return nil, false
	}
	return loaded.geometry.rings[ring_index][:], true
}

// Takes the draw resources the plugin asked for. The caller owns the list,
// whose URLs come from its allocator, and `self` keeps none.
@(require_results)
engine_tile_build_cx_take_draw_resources :: proc(self: ^Engine_Tile_Build_Cx) -> [dynamic]Draw_Resource_Ref {
	return take_all(&self.draw_resources.draw_resources)
}

// The ground frame at each of `points`, `[east_x, east_y, north_x, north_y]`,
// nil where the point has none. Returns memory from `allocator`.
@(require_results)
engine_tile_build_cx_raw_ground_frames :: proc(
	self: ^Engine_Tile_Build_Cx,
	points: [][2]i16,
	allocator := context.allocator,
) -> []Maybe([4]f32) {
	frames := mln_style.world_mapping_tile_ground_frames(self.world, &self.canonical, points, context.temp_allocator)
	raw := make([]Maybe([4]f32), len(frames), allocator)
	for frame, i in frames {
		f := frame.? or_continue
		raw[i] = [4]f32{f32(f.east[0]), f32(f.east[1]), f32(f.north[0]), f32(f.north[1])}
	}
	return raw
}

// The value of the layout property at `layout_slot` of the layer at
// `layer_index`: the loaded feature's, or, without `for_current_feature`, the
// tile's. Fails for a layer or slot out of range, a property of another type, or
// without a loaded feature that the value depends on.
//
// `extract` gives the property's value, borrowed from `prop`, and its default,
// which it copies into `allocator`; `ok` is false for a property that isn't of
// the type `T`. Returns memory from `allocator`.
@(private)
engine_tile_build_cx_eval_layout_value :: proc(
	$T: typeid,
	self: ^Engine_Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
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
	if layer_index < 0 || layer_index >= len(self.layers) {
		return {}, layer_index_error(layer_index)
	}
	slot := int(layout_slot)
	style := self.layers[layer_index].inner.style
	if slot >= len(style.layout) {
		return {}, layout_slot_error(layout_slot, "out of range")
	}
	prop := &style.layout[slot]
	desc := mln_style.dynamic_style_layer_type_layout_property(style.layer_type, slot)
	if desc == nil {
		return {}, layout_slot_error(layout_slot, "out of range")
	}
	pv, default, matches := extract(prop, &desc.default, allocator)
	if !matches {
		return {}, layout_slot_error(layout_slot, "has mismatched property type")
	}
	when T == string {
		destroy_t := proc(item: ^T, allocator: runtime.Allocator) {delete(item^, allocator)}
	} else {
		destroy_t: proc(item: ^T, allocator: runtime.Allocator)
	}
	evaluated := mln_style.evaluated_plain(pv, &self.params, default, destroy_t, allocator)
	defer mln_style.evaluated_destroy(&evaluated, allocator)
	if val, ok := mln_style.evaluated_constant(&evaluated, allocator); ok {
		return val, nil
	}
	ctx := mln_style.Evaluation_Context {
		zoom               = self.zoom,
		global_state       = &self.params.global_state.global_state_map if self.params.global_state != nil else nil,
		canonical          = &self.canonical,
		world              = self.world,
		available_images   = self.cx.available_images,
		unavailable_images = self.cx.unavailable_images,
	}
	if for_current_feature {
		loaded, ok := &self.current.?
		if !ok {
			return {}, mln_plugin.error_invalid_state("no feature loaded; call load_feature first")
		}
		ctx.feature = &loaded.feature.geometry_tile_feature
	}
	return mln_style.evaluated_evaluate(&evaluated, &ctx, allocator), nil
}

@(private = "file", rodata)
engine_tile_build_cx_vtable := mln_plugin.Tile_Build_Cx_VTable {
	tile_id                      = engine_tile_build_cx_tile_id,
	zoom                         = engine_tile_build_cx_zoom,
	mode                         = engine_tile_build_cx_mode,
	pixel_ratio                  = engine_tile_build_cx_pixel_ratio,
	first_load                   = engine_tile_build_cx_first_load,
	layer_count                  = engine_tile_build_cx_layer_count,
	layer                        = engine_tile_build_cx_layer,
	eval_layout_f32              = engine_tile_build_cx_eval_layout_f32,
	eval_layout_bool             = engine_tile_build_cx_eval_layout_bool,
	eval_layout_color            = engine_tile_build_cx_eval_layout_color,
	eval_layout_vec2             = engine_tile_build_cx_eval_layout_vec2,
	eval_layout_lat_lng          = engine_tile_build_cx_eval_layout_lat_lng,
	eval_layout_rotation_degrees = engine_tile_build_cx_eval_layout_rotation_degrees,
	eval_layout_str              = engine_tile_build_cx_eval_layout_str,
	eval_draw_resource           = engine_tile_build_cx_eval_draw_resource,
	eval_layout_resource         = engine_tile_build_cx_eval_layout_resource,
	eval_layout_enum             = engine_tile_build_cx_eval_layout_enum,
	feature_count                = engine_tile_build_cx_feature_count,
	load_feature                 = engine_tile_build_cx_load_feature,
	feature_ring                 = engine_tile_build_cx_feature_ring,
	ground_frames                = engine_tile_build_cx_ground_frames,
	populate_binders             = engine_tile_build_cx_populate_binders,
	index_current_feature        = engine_tile_build_cx_index_current_feature,
	depend_on_image              = engine_tile_build_cx_depend_on_image,
}

@(private = "file")
engine_tile_build_cx_tile_id :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Tile_Id {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	return from_overscaled_tile_id(self.tile)
}

@(private = "file")
engine_tile_build_cx_zoom :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> f64 {
	return container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend").zoom
}

@(private = "file")
engine_tile_build_cx_mode :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Map_Mode {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	return from_map_mode(self.mode)
}

@(private = "file")
engine_tile_build_cx_pixel_ratio :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> f32 {
	return container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend").pixel_ratio
}

@(private = "file")
engine_tile_build_cx_first_load :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> bool {
	return container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend").first_load
}

@(private = "file")
engine_tile_build_cx_layer_count :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
	return len(container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend").layers)
}

// The result borrows `backend`.
@(private = "file")
engine_tile_build_cx_layer :: proc(backend: ^mln_plugin.Tile_Build_Cx, index: int) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	if index < 0 || index >= len(self.layers) {
		return nil
	}
	return &self.layers[index].evaluated_layer_backend
}

@(private = "file")
engine_tile_build_cx_eval_layout_f32 :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	return engine_tile_build_cx_eval_layout_value(
		f32,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_float,
	)
}

@(private = "file")
engine_tile_build_cx_eval_layout_bool :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: bool,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	return engine_tile_build_cx_eval_layout_value(
		bool,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_bool,
	)
}

@(private = "file")
engine_tile_build_cx_eval_layout_color :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	color := engine_tile_build_cx_eval_layout_value(
		mln_style.Color,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_color,
	) or_return
	return from_color(color), nil
}

@(private = "file")
engine_tile_build_cx_eval_layout_vec2 :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	return engine_tile_build_cx_eval_layout_value(
		[2]f32,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_vec2,
	)
}

@(private = "file")
engine_tile_build_cx_eval_layout_lat_lng :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	lat_lng := engine_tile_build_cx_eval_layout_value(
		mln_style.Lat_Lng,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_lat_lng,
	) or_return
	return from_lat_lng(lat_lng), nil
}

@(private = "file")
engine_tile_build_cx_eval_layout_rotation_degrees :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	rotation := engine_tile_build_cx_eval_layout_value(
		mln_style.Rotation,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_rotation,
	) or_return
	return f32(rotation.angle), nil
}

// Borrows `backend`: valid until its next string value.
@(private = "file")
engine_tile_build_cx_eval_layout_str :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	val := engine_tile_build_cx_eval_layout_value(
		string,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_string,
		self.allocator,
	) or_return
	delete(self.layout_text, self.allocator)
	self.layout_text = val
	return self.layout_text, nil
}

// The index of the file among the draw resources; nil for an empty URL.
@(private = "file")
engine_tile_build_cx_eval_draw_resource :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Maybe(u32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	prop, desc := resource_property(self, layer_index, layout_slot) or_return
	spec, ok := desc.resource.?
	if !ok || .Draw not_in spec.usage {
		return nil, layout_slot_error(layout_slot, "is not a draw resource property")
	}
	origin := mln_style.dynamic_property_value_url_origin(prop)
	kind := spec.kind
	url := engine_tile_build_cx_eval_layout_str(backend, layer_index, layout_slot, for_current_feature) or_return
	if url == "" {
		return nil, nil
	}
	index, fits := support.try_int_cast(u32, dynamic_bucket_add_draw_resource(&self.draw_resources, kind, url, origin))
	if !fits {
		return nil, mln_plugin.error_invalid_state("too many draw resources")
	}
	return index, nil
}

// Borrowed: valid until the bucket is built. nil for an empty URL, or for a file
// that was not requested, refused, or failed.
@(private = "file")
engine_tile_build_cx_eval_layout_resource :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Maybe(mln_plugin.Layout_Resource),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	prop, desc := resource_property(self, layer_index, layout_slot) or_return
	spec, ok := desc.resource.?
	if !ok || .Layout not_in spec.usage {
		return nil, layout_slot_error(layout_slot, "is not a layout resource property")
	}
	if !for_current_feature && reads_feature(prop) {
		return nil, mln_plugin.error_invalid_state(
			"feature-dependent layout resource requires for_current_feature = true",
		)
	}
	kind := spec.kind
	origin := mln_style.dynamic_property_value_url_origin(prop)
	url := engine_tile_build_cx_eval_layout_str(backend, layer_index, layout_slot, for_current_feature) or_return
	if url == "" {
		return nil, nil
	}
	resource := dynamic_build_cx_layer_resource(self.cx, kind, url, origin)
	if resource == nil {
		return nil, nil
	}
	return mln_plugin.Layout_Resource{id = mln_plugin.Resource_Id(resource.id), bytes = resource.bytes[:]}, nil
}

@(private = "file")
engine_tile_build_cx_eval_layout_enum :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: u32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	if layer_index < 0 || layer_index >= len(self.layers) {
		return 0, layer_index_error(layer_index)
	}
	desc := mln_style.dynamic_style_layer_type_layout_property(
		self.layers[layer_index].inner.style.layer_type,
		int(layout_slot),
	)
	if desc == nil {
		return 0, layout_slot_error(layout_slot, "out of range")
	}
	enum_default, ok := &desc.default.(mln_style.Dynamic_Default_Enum)
	if !ok {
		return 0, layout_slot_error(layout_slot, "is not an enum property")
	}
	val := engine_tile_build_cx_eval_layout_value(
		string,
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		extract_layout_enum,
	) or_return
	defer delete(val)
	position, found := slice.linear_search(enum_default.variants[:], val)
	return u32(position) if found else enum_default.default, nil
}

@(private = "file")
engine_tile_build_cx_feature_count :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
	return len(container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend").selected_features)
}

// Returns memory from `allocator`; free it with
// `mln_plugin.loaded_feature_info_destroy`.
@(private = "file")
engine_tile_build_cx_load_feature :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	selected_index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Loaded_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	if selected_index < 0 || selected_index >= len(self.selected_features) {
		return {}, mln_plugin.error_not_found("selected_index out of range")
	}
	feature_index := self.selected_features[selected_index]
	feature, feature_err := tile_layer_feature(self.source_layer, feature_index, self.allocator)
	if feature_err != nil {
		message := tile_error_text(feature_err)
		return {}, mln_plugin.error_nativef("failed to decode feature %d: %s", feature_index, message)
	}
	feature_type := from_feature_type(mln_style.geometry_tile_feature_feature_type(&feature.geometry_tile_feature))
	// A plugin loads each of a tile's many features: the decoded geometry goes
	// back to temp memory once it is copied. An error stays there.
	temp := runtime.default_temp_allocator_temp_begin()
	decoded, geometry_err := tile_data_feature_geometry(&feature)
	if geometry_err != nil {
		runtime.arena_temp_ignore(temp)
		message := tile_error_text(geometry_err)
		tile_data_feature_destroy(&feature)
		return {}, mln_plugin.error_nativef("failed to decode feature %d geometry: %s", feature_index, message)
	}
	geometry := mln_style.tile_feature_geometry_collection_clone(decoded, self.allocator)
	runtime.default_temp_allocator_temp_end(temp)
	id := from_identifier(mln_style.geometry_tile_feature_id(&feature.geometry_tile_feature, allocator), allocator)
	ring_count := len(geometry.rings)
	if previous, ok := &self.current.?; ok {
		loaded_feature_destroy(previous)
	}
	self.current = Loaded_Feature {
		feature_index = feature_index,
		feature       = feature,
		geometry      = geometry,
	}
	return {feature_index = feature_index, feature_type = feature_type, ring_count = ring_count, id = id}, nil
}

// In temp memory; nil without a loaded feature or out of range, never for an
// empty ring.
@(private = "file")
engine_tile_build_cx_feature_ring :: proc(backend: ^mln_plugin.Tile_Build_Cx, ring_index: int) -> [][2]i16 {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	ring, ok := engine_tile_build_cx_raw_feature_ring(self, ring_index)
	if !ok {
		return nil
	}
	if len(ring) == 0 {
		@(static, rodata)
		empty_storage: [1][2]i16
		return empty_storage[:0]
	}
	return slice.clone(ring, context.temp_allocator)
}

// Returns memory from `allocator`.
@(private = "file")
engine_tile_build_cx_ground_frames :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	points: [][2]i16,
	allocator: runtime.Allocator,
) -> (
	frames: []Maybe(mln_plugin.Ground_Frame),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	world_frames := mln_style.world_mapping_tile_ground_frames(
		self.world,
		&self.canonical,
		points,
		context.temp_allocator,
	)
	frames = make([]Maybe(mln_plugin.Ground_Frame), len(world_frames), allocator)
	for frame, i in world_frames {
		frames[i] = to_ground_frame(frame.? or_continue)
	}
	return frames, nil
}

@(private = "file")
engine_tile_build_cx_populate_binders :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	vertex_count: int,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	loaded, ok := &self.current.?
	if !ok {
		return mln_plugin.error_invalid_state("no feature loaded; call load_feature first")
	}
	dynamic_build_cx_populate_binders(
		self.cx,
		loaded.feature_index,
		&loaded.feature.geometry_tile_feature,
		vertex_count,
	)
	return nil
}

@(private = "file")
engine_tile_build_cx_index_current_feature :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	loaded, ok := &self.current.?
	if !ok {
		return mln_plugin.error_invalid_state("no feature loaded; call load_feature first")
	}
	dynamic_build_cx_index_feature(self.cx, loaded.feature_index, &loaded.geometry)
	return nil
}

@(private = "file")
engine_tile_build_cx_depend_on_image :: proc(backend: ^mln_plugin.Tile_Build_Cx, name: string) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	dynamic_build_cx_depend_on_image(self.cx, name)
	return nil
}

// Builds the bucket that a plugin's geometry makes. Whoever moves `bucket` out
// zeroes it; free the builder with `engine_tile_geometry_builder_destroy`.
@(private)
Engine_Tile_Geometry_Builder :: struct {
	tile_geometry_builder_backend: mln_plugin.Tile_Geometry_Builder,
	bucket:                        Dynamic_Bucket, // Owned.
}

// An empty bucket, whose containers grow in memory from `allocator`; lend it as `&b.tile_geometry_builder_backend`.
@(private, require_results)
engine_tile_geometry_builder_make :: proc(allocator := context.allocator) -> Engine_Tile_Geometry_Builder {
	return {
		tile_geometry_builder_backend = {vtable = &engine_tile_geometry_builder_vtable},
		bucket = dynamic_bucket_default(allocator),
	}
}

@(private)
engine_tile_geometry_builder_destroy :: proc(self: ^Engine_Tile_Geometry_Builder) {
	dynamic_bucket_destroy(&self.bucket)
	self^ = {}
}

@(private = "file", rodata)
engine_tile_geometry_builder_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices       = engine_tile_geometry_builder_add_vertices,
	add_indexes        = engine_tile_geometry_builder_add_indexes,
	add_draw_range     = engine_tile_geometry_builder_add_draw_range,
	set_metadata       = engine_tile_geometry_builder_set_metadata,
	set_max_elevation  = engine_tile_geometry_builder_set_max_elevation,
	add_collision_item = engine_tile_geometry_builder_add_collision_item,
}

@(private = "file")
engine_tile_geometry_builder_add_vertices :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	stream: mln_plugin.Vertex_Stream_Id,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	validate_vertex_bytes(bytes_, vertex_count, stride) or_return
	index, fits := support.try_int_cast(u32, len(self.bucket.vertices))
	if !fits {
		return {}, mln_plugin.error_invalid_argument("too many vertex streams")
	}
	dynamic_bucket_add_vertices(
		&self.bucket,
		slice.clone_to_dynamic(bytes_, self.bucket.allocator),
		vertex_count,
		stride,
	)
	return mln_plugin.Vertex_Stream_Id(index), nil
}

@(private = "file")
engine_tile_geometry_builder_add_indexes :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	indexes: []u16,
) -> (
	stream: mln_plugin.Index_Stream_Id,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	index, fits := support.try_int_cast(u32, len(self.bucket.indexes))
	if !fits {
		return {}, mln_plugin.error_invalid_argument("too many index streams")
	}
	dynamic_bucket_add_indexes(&self.bucket, slice.clone_to_dynamic(indexes, self.bucket.allocator))
	return mln_plugin.Index_Stream_Id(index), nil
}

@(private = "file")
engine_tile_geometry_builder_add_draw_range :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	range: mln_plugin.Draw_Range,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	append(&self.bucket.ranges, to_draw_range(range))
	return nil
}

@(private = "file")
engine_tile_geometry_builder_set_metadata :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	bytes_: []u8,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	delete(self.bucket.metadata)
	self.bucket.metadata = slice.clone_to_dynamic(bytes_, self.bucket.allocator)
	return nil
}

@(private = "file")
engine_tile_geometry_builder_set_max_elevation :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	max_elevation: f32,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	self.bucket.max_elevation = max_elevation
	return nil
}

@(private = "file")
engine_tile_geometry_builder_add_collision_item :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	item: mln_plugin.Collision_Item,
) -> mln_plugin.Error {
	self := container_of(backend, Engine_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	append(
		&self.bucket.collision_items,
		Dynamic_Collision_Item {
			anchor = item.anchor,
			elevation = item.elevation,
			base_box_px = item.base_box_px,
			sort_key = item.sort_key,
			cross_tile_key = item.cross_tile_key,
			feature_index = item.feature_index,
		},
	)
	return nil
}

// The text of `err`, in temp memory.
@(private = "file", require_results)
tile_error_text :: proc(err: Tile_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	tile_error_format(&b, err)
	return strings.to_string(b)
}

@(private = "file", require_results)
layer_index_error :: proc(layer_index: int) -> mln_plugin.Error {
	return mln_plugin.error_not_foundf("layer_index %d out of range", layer_index)
}

// The error for the layout slot `slot`, of which `what` is wrong.
@(private, require_results)
layout_slot_error :: proc(slot: u32, what: string) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argumentf("layout slot %d %s", slot, what)
}

// The value and the description of the layout property at `layout_slot` of the
// layer at `layer_index`, for one that names a file. Borrowed from the layer.
@(private = "file")
resource_property :: proc(
	self: ^Engine_Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
) -> (
	prop: ^mln_style.Dynamic_Property_Value,
	desc: ^mln_style.Dynamic_Property_Desc,
	err: mln_plugin.Error,
) {
	if layer_index < 0 || layer_index >= len(self.layers) {
		return nil, nil, layer_index_error(layer_index)
	}
	slot := int(layout_slot)
	style := self.layers[layer_index].inner.style
	desc = mln_style.dynamic_style_layer_type_layout_property(style.layer_type, slot)
	if slot >= len(style.layout) || desc == nil {
		return nil, nil, layout_slot_error(layout_slot, "is not a resource property")
	}
	return &style.layout[slot], desc, nil
}

// Whether `prop` is a string expression that reads the feature.
@(private = "file", require_results)
reads_feature :: proc(prop: ^mln_style.Dynamic_Property_Value) -> bool {
	text := (&prop.(mln_style.Dynamic_Value_String(.Unevaluated))) or_return
	expr := (&text.style_value.(mln_style.Property_Expression(string))) or_return
	return !expr.base.is_feature_constant
}

// The `extract` procs of `engine_tile_build_cx_eval_layout_value`, for the
// tile's build and for the hit test.

@(private)
extract_layout_float :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(f32),
	default: f32,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Float(.Unevaluated))) or_return
	d := def.(f32) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_bool :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(bool),
	default: bool,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Bool(.Unevaluated))) or_return
	d := def.(bool) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_color :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(mln_style.Color),
	default: mln_style.Color,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Color(.Unevaluated))) or_return
	d := def.(mln_style.Color) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_vec2 :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value([2]f32),
	default: [2]f32,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Vec2(.Unevaluated))) or_return
	d := def.([2]f32) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_lat_lng :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(mln_style.Lat_Lng),
	default: mln_style.Lat_Lng,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Lat_Lng(.Unevaluated))) or_return
	d := def.(mln_style.Lat_Lng) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_rotation :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(mln_style.Rotation),
	default: mln_style.Rotation,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Rotation(.Unevaluated))) or_return
	d := def.(mln_style.Rotation) or_return
	return &pv.style_value, d, true
}

@(private)
extract_layout_string :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(string),
	default: string,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_String(.Unevaluated))) or_return
	d := def.(string) or_return
	return &pv.style_value, strings.clone(d, allocator), true
}

@(private)
extract_layout_enum :: proc(
	prop: ^mln_style.Dynamic_Property_Value,
	def: ^mln_style.Dynamic_Default,
	allocator: runtime.Allocator,
) -> (
	value: ^mln_style.Property_Value(string),
	default: string,
	ok: bool,
) {
	pv := (&prop.(mln_style.Dynamic_Value_Enum(.Unevaluated))) or_return
	d := (&def.(mln_style.Dynamic_Default_Enum)) or_return
	variant := d.variants[d.default] if int(d.default) < len(d.variants) else ""
	return &pv.style_value, strings.clone(variant, allocator), true
}
