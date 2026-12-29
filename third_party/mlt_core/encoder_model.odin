package mln_third_party_mlt_core

import "core:mem"
import "core:slice"
import "core:strings"
import "mln:support"

// Owned variant of `Unknown`.
//
// Owns `value`; free it with `encoded_unknown_destroy`.
Encoded_Unknown :: struct {
	tag:   u8,
	value: [dynamic]u8, // Owned.
}

// Takes ownership of `value`, which it frees when it fails.
encoded_unknown_make :: proc(tag: u8, value: [dynamic]u8) -> (unknown: Encoded_Unknown, err: Mlt_Error) {
	if tag == 1 {
		delete(value)
		return {}, Mlt_Error_Parsing_Column_Type(tag)
	}
	return Encoded_Unknown{tag = tag, value = value}, nil
}

encoded_unknown_destroy :: proc(self: ^Encoded_Unknown) {
	delete(self.value)
	self^ = {}
}

// Returns memory from `allocator`; free it with `encoded_unknown_destroy`.
@(require_results)
encoded_unknown_clone :: proc(self: ^Encoded_Unknown, allocator := context.allocator) -> Encoded_Unknown {
	return Encoded_Unknown{tag = self.tag, value = slice.clone_to_dynamic(self.value[:], allocator)}
}

@(require_results)
encoded_unknown_equal :: proc(a, b: ^Encoded_Unknown) -> bool {
	return a.tag == b.tag && slice.equal(a.value[:], b.value[:])
}

// The parameters of a layer without vertices.
CURVE_PARAMS_DEFAULT :: Curve_Params {
	shift = 0,
	bits  = 1,
}

// Compute params from a flat `[x0, y0, x1, y1, …]` vertex slice.
@(require_results)
curve_params_from_vertices :: proc(vertices: []i32) -> Curve_Params {
	if len(vertices) == 0 {
		return CURVE_PARAMS_DEFAULT
	}
	min_, max_ := max(i32), min(i32)
	for v in vertices {
		min_ = min(min_, v)
		max_ = max(max_, v)
	}
	return hilbert_curve_params_from_bounds(min_, max_)
}

// Columnar layer data being prepared for encoding (stage 2 of the encoding pipeline).
//
// Holds fully-owned columnar data. Constructed directly (synthetics, benches) or
// converted from `Tile_Layer`.
// Consumed by encoding via `staged_layer_encode_into` or `staged_layer_encode_explicit`
// (with explicit encoding mode enabled).
//
// Owns every field, all from `allocator`; free it with `staged_layer_destroy`.
Staged_Layer :: struct {
	name:       string, // Owned.
	extent:     Extent,
	id:         Staged_Id, // Owned.
	geometry:   Geometry_Values, // Owned.
	properties: [dynamic]Staged_Property, // Owned.
	allocator:  mem.Allocator,
}

// Copies `name`; takes ownership of `id`, `geometry` and `properties`, all
// from `allocator`, which it frees when it fails. Free the layer with
// `staged_layer_destroy`.
staged_layer_make :: proc(
	name: string,
	extent: u32,
	id: Staged_Id,
	geometry: Geometry_Values,
	properties: [dynamic]Staged_Property,
	allocator := context.allocator,
) -> (
	layer: Staged_Layer,
	err: Mlt_Error,
) {
	id := id
	geometry := geometry
	properties := properties
	name_out, extent_out, validate_err := validate_staged(name, extent, &id, &geometry, properties[:], allocator)
	if validate_err != nil {
		staged_id_destroy(&id, allocator)
		geometry_values_destroy(&geometry)
		support.destroy_list(&properties, staged_property_destroy, allocator)
		return {}, validate_err
	}
	return Staged_Layer {
			name = name_out,
			extent = extent_out,
			id = id,
			geometry = geometry,
			properties = properties,
			allocator = allocator,
		},
		nil
}

// Frees every field.
staged_layer_destroy :: proc(self: ^Staged_Layer) {
	delete(self.name, self.allocator)
	staged_id_destroy(&self.id, self.allocator)
	geometry_values_destroy(&self.geometry)
	support.destroy_list(&self.properties, staged_property_destroy, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `staged_layer_destroy`.
@(require_results)
staged_layer_clone :: proc(self: ^Staged_Layer, allocator := context.allocator) -> Staged_Layer {
	properties := make([dynamic]Staged_Property, 0, len(self.properties), allocator)
	for &p in self.properties {
		append(&properties, staged_property_clone(&p, allocator))
	}
	return Staged_Layer {
		name = strings.clone(self.name, allocator),
		extent = self.extent,
		id = staged_id_clone(&self.id, allocator),
		geometry = geometry_values_clone(&self.geometry, allocator),
		properties = properties,
		allocator = allocator,
	}
}

@(require_results)
staged_layer_equal :: proc(a, b: ^Staged_Layer) -> bool {
	if a.name != b.name || a.extent != b.extent || !staged_id_equal(&a.id, &b.id) {
		return false
	}
	ga, gb := &a.geometry, &b.geometry
	if !slice.equal(ga.vector_types[:], gb.vector_types[:]) ||
	   !maybe_dynamic_equal(ga.geometry_offsets, gb.geometry_offsets) ||
	   !maybe_dynamic_equal(ga.part_offsets, gb.part_offsets) ||
	   !maybe_dynamic_equal(ga.ring_offsets, gb.ring_offsets) ||
	   !maybe_dynamic_equal(ga.index_buffer, gb.index_buffer) ||
	   !maybe_dynamic_equal(ga.triangle_offsets, gb.triangle_offsets) ||
	   !maybe_dynamic_equal(ga.vertices, gb.vertices) ||
	   ga.layout != gb.layout {
		return false
	}
	if len(a.properties) != len(b.properties) {
		return false
	}
	for &p, i in a.properties {
		if !staged_property_equal(&p, &b.properties[i]) {
			return false
		}
	}
	return true
}

@(private = "file")
maybe_dynamic_equal :: proc(a, b: Maybe([dynamic]$T)) -> bool {
	x, x_ok := a.?
	y, y_ok := b.?
	if x_ok != y_ok {
		return false
	}
	return !x_ok || slice.equal(x[:], y[:])
}

// Check a staged layer's name, extent and columns, returning the validated fields.
//
// The name is copied into `allocator`.
@(private = "file")
validate_staged :: proc(
	name: string,
	extent: u32,
	id: ^Staged_Id,
	geometry: ^Geometry_Values,
	properties: []Staged_Property,
	allocator := context.allocator,
) -> (
	name_out: string,
	extent_out: Extent,
	err: Mlt_Error,
) {
	if len(name) == 0 {
		return "", {}, Mlt_Error_Missing_Layer_Name{}
	}
	extent_out = extent_make(extent) or_return
	feature_count := geometry_values_feature_count(geometry)
	if actual, ok := staged_id_feature_count(id); ok && actual != feature_count {
		return "", {}, Mlt_Error_Staged_Feature_Count_Mismatch{column = "id", expected = feature_count, actual = actual}
	}
	// A shared dictionary's `staged_property_name` is only its prefix, which may repeat.
	// Its real columns are `{prefix}{suffix}`, so those are the names the layer's namespace holds.
	//
	// Each name is paired with its role, which the uniqueness check reads.
	columns := make([dynamic]Reject_Taken_Name_Taken, 0, len(properties), context.temp_allocator)
	for &property in properties {
		actual := staged_property_feature_count(&property)
		if actual != feature_count {
			column := strings.clone(staged_property_name(&property), context.temp_allocator)
			return "", {}, Mlt_Error_Staged_Feature_Count_Mismatch{column = column, expected = feature_count, actual = actual}
		}
		if sd, ok := &property.(Staged_Shared_Dict); ok {
			for &item in sd.items {
				column := strings.concatenate({sd.prefix, item.suffix}, context.temp_allocator)
				reject_taken_name(column, .Property, columns[:]) or_return
				append(&columns, Reject_Taken_Name_Taken{column, .Property})
			}
			continue
		}
		column := staged_property_name(&property)
		reject_taken_name(column, .Property, columns[:]) or_return
		append(&columns, Reject_Taken_Name_Taken{column, .Property})
	}
	return strings.clone(name, allocator), extent_out, nil
}

// When the encoder stores the earcut triangles of a layer's polygons.
Tessellation :: union #no_nil {
	// Store no triangles, so the client cuts every polygon itself.
	Tessellation_Off,
	// Store a layer's triangles when they save this client more CPU time than their bytes cost on this network.
	Tessellation_Auto,
	// Store the triangles of every layer with polygons.
	Tessellation_Always,
}

Tessellation_Off :: struct {}
Tessellation_Auto :: struct {
	client:  Client,
	network: Network,
}
Tessellation_Always :: struct {}

// Encoder defaults for one kind of tile consumer, which explicit settings override.
//
// The default is `profile_default`.
Profile :: union #no_nil {
	// `MapLibre GL JS`: no triangles, which it ignores, and no `FastPFOR` or
	// `FSST` unless `Network.Offline`, since they lose bytes after HTTP
	// compression.
	Profile_Web,
	// `MapLibre Native`: `Tessellation_Auto` on this network and every codec.
	Profile_Native,
	// The fewest stored bytes: no triangles, and Hilbert and feature-ID sorts.
	Profile_Min_Size,
	// Small binary diffs between releases: no triangles, and no `FSST`,
	// `FastPFOR` or shared dictionaries.
	Profile_Diffable,
	// The quickest encode: no triangles, sorts or optional codecs, so tiles
	// come out larger.
	Profile_Fast_Encoding,
}

Profile_Web :: distinct Network
Profile_Native :: distinct Network
Profile_Min_Size :: struct {}
Profile_Diffable :: struct {}
Profile_Fast_Encoding :: struct {}

// `Profile_Native` on the default network.
@(require_results)
profile_default :: proc() -> Profile {
	return Profile_Native(NETWORK_DEFAULT)
}

// The renderer that draws the tiles.
Client :: enum u8 {
	// `MapLibre GL JS`.
	Gl_Js,
	// `MapLibre Native`.
	Native,
}

// How tiles reach the client, which prices a stored byte against the client CPU time it spares.
Network :: enum u8 {
	// Read from local storage, where a byte costs nothing.
	Offline,
	// 2 Mbit/s.
	Cellular3_G,
	// 20 Mbit/s.
	Cellular4_G,
	// 200 Mbit/s.
	Cellular5_G,
}

NETWORK_DEFAULT :: Network.Cellular4_G

// Global encoder settings controlling which optimization strategies are attempted.
Encoder_Config :: struct {
	// When to store the triangles of polygons and multi-polygons.
	tessellation:                 Tessellation,
	// Try sorting features by the Z-order (Morton) curve index of their first vertex.
	attempt_spatial_morton_sort:  bool,
	// Try sorting features by the Hilbert curve index of their first vertex.
	attempt_spatial_hilbert_sort: bool,
	// Try sorting features by their feature ID in ascending order.
	attempt_id_sort:              bool,
	// Try chaining features, each starting nearest where the previous one ended.
	attempt_chain_sort:           bool,
	// Start each feature's rings, lines and points near where the previous feature ended.
	vertex_sort:                  bool,
	// Allow `FSST` string compression
	allow_fsst:                   bool,
	// Allow `FastPFOR` integer compression
	allow_fastpfor:               bool,
	// Allow string grouping into shared dictionaries
	allow_shared_dict:            bool,
}

// The settings `profile` picks, which the `with_*` procs override.
@(require_results)
encoder_config_from_profile :: proc(profile: Profile) -> Encoder_Config {
	switch network in profile {
	case Profile_Native:
		return Encoder_Config {
			tessellation = Tessellation_Auto{.Native, Network(network)},
			allow_fsst = true,
			allow_fastpfor = true,
			allow_shared_dict = true,
		}
	case Profile_Web:
		return Encoder_Config {
			tessellation = Tessellation_Off{},
			allow_fsst = Network(network) == .Offline,
			allow_fastpfor = Network(network) == .Offline,
			allow_shared_dict = true,
		}
	case Profile_Min_Size:
		return Encoder_Config {
			tessellation = Tessellation_Off{},
			attempt_spatial_hilbert_sort = true,
			attempt_id_sort = true,
			allow_fsst = true,
			allow_fastpfor = true,
			allow_shared_dict = true,
		}
	case Profile_Diffable:
		return Encoder_Config{tessellation = Tessellation_Off{}}
	case Profile_Fast_Encoding:
		return Encoder_Config{tessellation = Tessellation_Off{}}
	}
	return {}
}

// The `FastPFor` encoding to race, or nil when `FastPFor` is switched off.
@(private, require_results)
encoder_config_fastpfor :: proc(self: Encoder_Config) -> Maybe(Physical_Encoding) {
	if self.allow_fastpfor {
		return Physical_Encoding(Fast_PFor_Kind.Block256_Be)
	}
	return nil
}

// Whether 8-bit integer columns stay 8-bit, which only v2 can express.
@(require_results)
encoder_config_allow_8bit_ints :: proc(self: Encoder_Config) -> bool {
	return false
}

@(require_results)
encoder_config_with_tessellation :: proc(self: Encoder_Config, tessellation: Tessellation) -> Encoder_Config {
	self := self
	self.tessellation = tessellation
	return self
}

@(require_results)
encoder_config_with_spatial_morton_sort :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.attempt_spatial_morton_sort = enabled
	return self
}

@(require_results)
encoder_config_with_spatial_hilbert_sort :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.attempt_spatial_hilbert_sort = enabled
	return self
}

@(require_results)
encoder_config_with_id_sort :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.attempt_id_sort = enabled
	return self
}

// Order features greedily, each the one whose first vertex is nearest where the previous one ended.
@(require_results)
encoder_config_with_chain_sort :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.attempt_chain_sort = enabled
	return self
}

// Reorder the vertices inside each feature, never the features, so each starts
// near where the previous one ended. Rings are rotated without changing their
// winding, lines may be reversed, and the points of a `Multi_Point` are chained
// nearest first. No profile turns it on, because line direction, ring start and
// point order can carry meaning the encoder cannot see.
@(require_results)
encoder_config_with_vertex_sort :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.vertex_sort = enabled
	return self
}

@(require_results)
encoder_config_with_fsst :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.allow_fsst = enabled
	return self
}

@(require_results)
encoder_config_with_fastpfor :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.allow_fastpfor = enabled
	return self
}

@(require_results)
encoder_config_with_shared_dict :: proc(self: Encoder_Config, enabled: bool) -> Encoder_Config {
	self := self
	self.allow_shared_dict = enabled
	return self
}

// How to encode a string column.
Str_Encoding :: enum u8 {
	Plain,
	Dict,
	Fsst,
	Fsst_Dict,
	Front_Dict,
	Fsst_Front_Dict,
}

// How to encode a float column, pinned rather than costed against the alternatives.
Float_Encoding :: enum u8 {
	None,
}

Column_Kind :: enum u8 {
	Id,
	Geometry,
	Property,
}

// Context for per-stream encoding decisions in `Explicit_Encoder` callbacks.
Stream_Ctx :: struct {
	kind:        Column_Kind,
	stream_type: Stream_Type,
	name:        string, // Borrowed: valid until the stream is written.
	subname:     string, // Borrowed: valid until the stream is written.
}

@(require_results)
stream_ctx_id :: #force_inline proc(stream_type: Stream_Type) -> Stream_Ctx {
	return Stream_Ctx{kind = .Id, stream_type = stream_type}
}

@(require_results)
stream_ctx_geom :: #force_inline proc(stream_type: Stream_Type, name: string) -> Stream_Ctx {
	return Stream_Ctx{kind = .Geometry, stream_type = stream_type, name = name}
}

@(require_results)
stream_ctx_prop :: #force_inline proc(stream_type: Stream_Type, name: string) -> Stream_Ctx {
	return Stream_Ctx{kind = .Property, stream_type = stream_type, name = name}
}

@(require_results)
stream_ctx_prop_data :: #force_inline proc(name: string) -> Stream_Ctx {
	return stream_ctx_prop(Dictionary_Type.None, name)
}

@(require_results)
stream_ctx_prop2 :: #force_inline proc(stream_type: Stream_Type, prefix: string, suffix: string) -> Stream_Ctx {
	return Stream_Ctx{kind = .Property, stream_type = stream_type, name = prefix, subname = suffix}
}

// The name an `Explicit_Encoder` pins an encoding by, the column's plus any path within it.
//
// Returns the column's name itself, or the joined name in temp memory.
@(require_results)
stream_ctx_qualified :: proc(self: ^Stream_Ctx) -> string {
	if len(self.subname) == 0 {
		return self.name
	}
	return strings.concatenate({self.name, self.subname}, context.temp_allocator)
}

// Explicit, deterministic encoding configuration for synthetics and tests.
//
// All encoding choices are caller-specified via callbacks so one struct can cover any combination without per-stream boilerplate.
//
// Owns its callbacks' captures; free it with `explicit_encoder_destroy`.
Explicit_Encoder :: struct {
	// Vertex buffer layout for geometry streams.
	vertex_buffer_type: Vertex_Buffer_Type,
	// Per-stream override for the skip-empty-stream rule used by `write_geo_u32_stream`.
	force_stream:       support.Closure(proc(env: rawptr, ctx: ^Stream_Ctx) -> bool),
	// Return the `Int_Encoder` for a stream identified by `Stream_Ctx`.
	get_int_encoder:    support.Closure(proc(env: rawptr, ctx: ^Stream_Ctx) -> Int_Encoder),
	// Return the string encoding strategy for a string property column.
	get_str_encoding:   support.Closure(proc(env: rawptr, name: string) -> Str_Encoding),
	// Return the logical encoding for a float property column.
	get_float_encoding: support.Closure(proc(env: rawptr, name: string) -> Float_Encoding),
}

// Destroys the callbacks.
explicit_encoder_destroy :: proc(self: ^Explicit_Encoder) {
	support.closure_destroy(&self.force_stream)
	support.closure_destroy(&self.get_int_encoder)
	support.closure_destroy(&self.get_str_encoding)
	support.closure_destroy(&self.get_float_encoding)
	self^ = {}
}
