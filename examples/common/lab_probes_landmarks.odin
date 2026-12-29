package mln_examples_common

// Showcase: "3D Landmarks" (`mln:plugins/gltf` + `mln:plugins/clip` + the Open
// Landmarks API).
//
// Fetches the live Open Landmarks catalogue from `open-landmarks.benmaps.fr`,
// overlays its binary glTF 2.0 (`.glb`) models onto Liberty using
// `org.maplibre.mlnrs.plugin.gltf`, and clips Liberty's overlapping `building` and
// `building-3d` footprints in place with `org.maplibre.mlnrs.plugin.clip`.

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_clip "mln:plugins/clip"
import mln_gltf "mln:plugins/gltf"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
OPEN_LANDMARKS_ORIGIN :: "https://open-landmarks.benmaps.fr"
@(private)
SOURCE_ID :: "lab-landmarks-source"
@(private)
CLIP_SOURCE_ID :: "lab-landmarks-clip-source"
@(private = "file")
LAYER_LOW_MAJOR :: "lab-landmarks-low-major"
@(private = "file")
LAYER_DETAIL_MAJOR :: "lab-landmarks-detail-major"
@(private = "file")
LAYER_LOW_STD :: "lab-landmarks-low"
@(private = "file")
LAYER_DETAIL_STD :: "lab-landmarks-detail"
@(private = "file")
ALL_LAYERS :: [4]string{LAYER_LOW_MAJOR, LAYER_DETAIL_MAJOR, LAYER_LOW_STD, LAYER_DETAIL_STD}

@(private = "file")
LAYER_CLIP_ALL :: "lab-landmarks-clip"
@(private)
LAYER_CLIP_MAJOR :: "lab-landmarks-clip-major"
@(private)
LAYER_CLIP_STD :: "lab-landmarks-clip-standard"
@(private = "file")
ALL_CLIP_LAYERS :: [3]string{LAYER_CLIP_ALL, LAYER_CLIP_MAJOR, LAYER_CLIP_STD}

// The catalogue style the showcase runs on.
@(private = "file")
BASE_STYLE :: "liberty"
// Liberty's building layers clipped under landmark footprints.
@(private)
LIBERTY_BUILDING_LAYERS :: [2]string{"building", "building-3d"}
// Layers right above Liberty's `building-3d` so labels stay legible over 3D landmarks.
@(private = "file")
INSERT_BEFORE_CANDIDATES :: [3]string{"boundary_3", "waterway_line_label", "poi_r20"}

// Open Landmarks models use X east / Y up / Z south with heading baked in.
// `org.maplibre.mlnrs.plugin.gltf` maps (+X, +Y, +Z) at heading 0 to (West, Up, North), so
// 180 degrees aligns (+X, +Y, +Z) cleanly to (East, Up, South).
@(private = "file")
OPEN_LANDMARKS_HEADING_DEG :: f64(180.0)

// Its strings are constants.
@(private = "file")
Preset :: struct {
	id:               string,
	name:             string,
	subtitle:         string,
	lat:              f64,
	lon:              f64,
	zoom:             f64,
	pitch:            f64,
	bearing:          f64,
	requires_preview: bool,
}

@(private = "file", rodata)
presets := [7]Preset {
	{
		id = "eiffel",
		name = "Eiffel Tower",
		subtitle = "Paris · 330 m",
		lat = 48.8588,
		lon = 2.2945,
		zoom = 15.4,
		pitch = 56.0,
		bearing = 28.0,
		requires_preview = false,
	},
	{
		id = "notre-dame",
		name = "Notre-Dame de Paris",
		subtitle = "Paris · 96 m",
		lat = 48.8530,
		lon = 2.3499,
		zoom = 16.8,
		pitch = 58.0,
		bearing = -35.0,
		requires_preview = false,
	},
	{
		id = "arc-de-triomphe",
		name = "Arc de Triomphe",
		subtitle = "Paris · 50 m",
		lat = 48.8738,
		lon = 2.2950,
		zoom = 17.0,
		pitch = 56.0,
		bearing = 42.0,
		requires_preview = false,
	},
	{
		id = "westminster",
		name = "Westminster & Big Ben",
		subtitle = "London · Preview",
		lat = 51.5000,
		lon = -0.1246,
		zoom = 16.3,
		pitch = 60.0,
		bearing = -45.0,
		requires_preview = true,
	},
	{
		id = "london-eye",
		name = "London Eye",
		subtitle = "London · Preview",
		lat = 51.5033,
		lon = -0.1197,
		zoom = 16.4,
		pitch = 58.0,
		bearing = 125.0,
		requires_preview = true,
	},
	{
		id = "golden-gate",
		name = "Golden Gate Bridge",
		subtitle = "San Francisco · Preview",
		lat = 37.8198,
		lon = -122.4786,
		zoom = 14.8,
		pitch = 62.0,
		bearing = 36.0,
		requires_preview = true,
	},
	{
		id = "transamerica",
		name = "Transamerica Pyramid",
		subtitle = "San Francisco · Preview",
		lat = 37.7952,
		lon = -122.4028,
		zoom = 16.4,
		pitch = 60.0,
		bearing = -25.0,
		requires_preview = true,
	},
}

// The preset `id`, or nil.
@(private = "file", require_results)
preset_by_id :: proc(id: string) -> ^Preset {
	for &preset in presets {
		if preset.id == id {
			return &preset
		}
	}
	return nil
}

@(private = "file")
Fetch_Step :: enum {
	Pointer,
	Catalogue,
	Assets,
}

// It holds no allocator: `pending_fetch_destroy` takes that of its strings.
@(private = "file")
Pending_Fetch :: struct {
	request_id:  u64,
	channel:     string, // Owned.
	step:        Fetch_Step,
	attribution: string, // Owned.
}

// Frees the strings, which came from `allocator`.
@(private = "file")
pending_fetch_destroy :: proc(self: ^Pending_Fetch, allocator := context.allocator) {
	delete(self.channel, allocator)
	delete(self.attribution, allocator)
	self^ = {}
}

// It holds no allocator: `landmark_asset_destroy` takes that of what it owns.
@(private)
Landmark_Asset :: struct {
	id:          string, // Owned.
	name:        string, // Owned.
	city:        string, // A constant.
	lon:         f64,
	lat:         f64,
	min_zoom:    f64,
	detail_zoom: f64,
	height_m:    u32,
	approved:    bool,
	low_url:     string, // Owned.
	detail_url:  string, // Owned.
	attribution: string, // Owned.
	// Footprint polygons clipped out of Liberty's building layers (each polygon
	// is a list of closed `[lon, lat]` rings).
	footprints:  [dynamic][dynamic][dynamic][2]f64, // Owned, as each list is.
}

// Frees its fields, whose memory came from `allocator`.
@(private = "file")
landmark_asset_destroy :: proc(self: ^Landmark_Asset, allocator := context.allocator) {
	delete(self.id, allocator)
	delete(self.name, allocator)
	delete(self.low_url, allocator)
	delete(self.detail_url, allocator)
	delete(self.attribution, allocator)
	footprint_polygons_destroy(&self.footprints)
	self^ = {}
}

// It holds no allocator: `loaded_channel_destroy` takes that of what it owns.
@(private)
Loaded_Channel :: struct {
	attribution:      string, // Owned.
	assets:           [dynamic]Landmark_Asset, // Owned, as each asset is.
	source_json:      string, // Owned.
	clip_source_json: string, // Owned.
}

// Frees its fields, whose memory came from `allocator`.
@(private)
loaded_channel_destroy :: proc(self: ^Loaded_Channel, allocator := context.allocator) {
	delete(self.attribution, allocator)
	support.destroy_list(&self.assets, landmark_asset_destroy, allocator)
	delete(self.source_json, allocator)
	delete(self.clip_source_json, allocator)
	self^ = {}
}

// The JSON documents of the Open Landmarks API. None of their types holds an
// allocator: each `<type>_destroy` takes that of what the value owns.

// derive(Json)
@(private)
Release_Pointer :: struct {
	release:   Maybe(string), // Owned.
	catalogue: Maybe(string), // Owned.
}

// Frees the strings, which came from `allocator`.
@(private)
release_pointer_destroy :: proc(self: ^Release_Pointer, allocator := context.allocator) {
	delete(self.release.? or_else "", allocator)
	delete(self.catalogue.? or_else "", allocator)
	self^ = {}
}

// derive(Json)
@(private)
Catalogue_Response :: struct {
	assets:      string, // Owned.
	// Empty when the JSON has none.
	attribution: string `json:",optional"`, // Owned.
}

// Frees the strings, which came from `allocator`.
@(private)
catalogue_response_destroy :: proc(self: ^Catalogue_Response, allocator := context.allocator) {
	delete(self.assets, allocator)
	delete(self.attribution, allocator)
	self^ = {}
}

// derive(Json)
@(private)
Assets_Response :: struct {
	assets: [dynamic]Raw_Asset, // Owned, as each asset is.
}

// Frees the assets, whose memory came from `allocator`.
@(private)
assets_response_destroy :: proc(self: ^Assets_Response, allocator := context.allocator) {
	support.destroy_list(&self.assets, raw_asset_destroy, allocator)
	self^ = {}
}

// In JSON, its members' names are in camelCase.
// derive(Json)
@(private)
Raw_Asset :: struct {
	id:                    string, // Owned.
	name:                  string, // Owned.
	anchor:                [2]f64,
	// `DEFAULT_MIN_ZOOM` when the JSON has none.
	min_zoom:              f64 `json:"minZoom" default:"DEFAULT_MIN_ZOOM"`,
	// `DEFAULT_DETAIL_ZOOM` when the JSON has none.
	detail_zoom:           f64 `json:"detailZoom" default:"DEFAULT_DETAIL_ZOOM"`,
	approved:              bool `json:",optional"`,
	bounds_blender_m:      Maybe([2][3]f64) `json:"boundsBlenderM,optional"`,
	lods:                  Raw_Lods, // Owned.
	attribution:           Maybe(string) `json:",optional"`, // Owned.
	replacement_footprint: Maybe(Raw_Footprint) `json:"replacementFootprint,optional"`, // Owned.
	bridge_replacement:    Maybe(Raw_Bridge_Replacement) `json:"bridgeReplacement,optional"`, // Owned.
}

// Frees its fields, whose memory came from `allocator`.
@(private)
raw_asset_destroy :: proc(self: ^Raw_Asset, allocator := context.allocator) {
	delete(self.id, allocator)
	delete(self.name, allocator)
	raw_lods_destroy(&self.lods, allocator)
	delete(self.attribution.? or_else "", allocator)
	if footprint, ok := &self.replacement_footprint.?; ok {
		raw_footprint_destroy(footprint, allocator)
	}
	if bridge, ok := &self.bridge_replacement.?; ok {
		raw_bridge_replacement_destroy(bridge, allocator)
	}
	self^ = {}
}

@(private)
DEFAULT_MIN_ZOOM :: 15.0

@(private)
DEFAULT_DETAIL_ZOOM :: 17.0

// derive(Json)
@(private)
Raw_Lods :: struct {
	low:    Raw_Lod, // Owned.
	detail: Raw_Lod, // Owned.
}

// Frees its fields, whose memory came from `allocator`.
@(private)
raw_lods_destroy :: proc(self: ^Raw_Lods, allocator := context.allocator) {
	raw_lod_destroy(&self.low, allocator)
	raw_lod_destroy(&self.detail, allocator)
	self^ = {}
}

// derive(Json)
@(private)
Raw_Lod :: struct {
	url: string, // Owned.
}

// Frees the URL, which came from `allocator`.
@(private)
raw_lod_destroy :: proc(self: ^Raw_Lod, allocator := context.allocator) {
	delete(self.url, allocator)
	self^ = {}
}

// In JSON, its member's name is in camelCase.
// derive(Json)
@(private)
Raw_Bridge_Replacement :: struct {
	building_footprint: Maybe(Raw_Footprint) `json:"buildingFootprint,optional"`, // Owned.
}

// Frees the footprint, whose memory came from `allocator`.
@(private)
raw_bridge_replacement_destroy :: proc(self: ^Raw_Bridge_Replacement, allocator := context.allocator) {
	if footprint, ok := &self.building_footprint.?; ok {
		raw_footprint_destroy(footprint, allocator)
	}
	self^ = {}
}

// In JSON, an object with the variant's name as its member `type` and the
// payload as its member `coordinates`.
@(private = "file")
Raw_Footprint :: union #no_nil {
	[dynamic][dynamic][2]f64, // `Polygon`. Owned, as each ring is.
	[dynamic][dynamic][dynamic][2]f64, // `MultiPolygon`. Owned, as each polygon is.
}

@(private = "file")
Raw_Footprint_Tag :: enum {
	Polygon,
	Multi_Polygon,
}

// `Raw_Footprint`'s `"type"` tags in JSON.
@(private = "file", rodata)
raw_footprint_tag_names := [Raw_Footprint_Tag]string {
	.Polygon       = "Polygon",
	.Multi_Polygon = "MultiPolygon",
}

// Frees the lists, each from its own allocator.
//
// `_allocator` is that of the other types' `_destroy`, as `serde_json.read_list`
// passes one.
@(private = "file")
raw_footprint_destroy :: proc(self: ^Raw_Footprint, _allocator := context.allocator) {
	switch &coordinates in self {
	case [dynamic][dynamic][2]f64:
		footprint_polygon_destroy(&coordinates)
	case [dynamic][dynamic][dynamic][2]f64:
		footprint_polygons_destroy(&coordinates)
	}
	self^ = {}
}

// Returns memory from `allocator`; free it with `raw_footprint_destroy`. The
// error lives in temp memory.
@(private)
raw_footprint_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Raw_Footprint,
	err: serde_json.Error,
) {
	EXPECTING :: "adjacently tagged enum RawFootprint"
	if serde_json.source_is_array(source) {
		// The tag, then the coordinates.
		r := serde_json.seq_reader_begin(source, EXPECTING) or_return
		if element, ok := serde_json.seq_reader_next(&r); ok {
			tag: Raw_Footprint_Tag
			if tag, r.err = serde_json.read_enum(element, &raw_footprint_tag_names); r.err == nil {
				if element, ok = serde_json.seq_reader_next(&r); ok {
					result, r.err = raw_footprint_coordinates_from_json(tag, element, allocator)
				} else if r.err == nil {
					r.err = serde_json.error_invalid_length(1, EXPECTING)
				}
			}
		} else if r.err == nil {
			r.err = serde_json.error_invalid_length(0, EXPECTING)
		}
		err = serde_json.seq_reader_end(&r)
	} else {
		// Coordinates that come before the tag wait for it in `content`.
		tag: Maybe(Raw_Footprint_Tag)
		content: Maybe(serde_json.Content)
		r := serde_json.struct_reader_begin(
			source,
			EXPECTING,
			{{"type", .Required}, {"coordinates", .Required}},
		) or_return
		for field, value in serde_json.struct_reader_next(&r) {
			switch field {
			case "type":
				variant: Raw_Footprint_Tag
				variant, r.err = serde_json.read_enum(value, &raw_footprint_tag_names)
				tag = variant
				if coordinates, ok := content.?; ok && r.err == nil {
					result, r.err = raw_footprint_coordinates_from_json(variant, coordinates, allocator)
				}
			case "coordinates":
				if variant, ok := tag.?; ok {
					result, r.err = raw_footprint_coordinates_from_json(variant, value, allocator)
					continue
				}
				content, r.err = serde_json.read_content(value)
			}
		}
		err = serde_json.struct_reader_end(&r)
	}
	if err != nil {
		raw_footprint_destroy(&result)
		return {}, err
	}
	return result, nil
}

// The payload of `Raw_Footprint`'s variant `tag`. Returns memory from
// `allocator`; free it with `raw_footprint_destroy`. The error lives in temp
// memory.
@(private = "file", require_results)
raw_footprint_coordinates_from_json :: proc(
	tag: Raw_Footprint_Tag,
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Raw_Footprint,
	err: serde_json.Error,
) {
	switch tag {
	case .Polygon:
		result = footprint_polygon_from_json(source, allocator) or_return
	case .Multi_Polygon:
		destroy_polygon :: proc(polygon: ^[dynamic][dynamic][2]f64, _: runtime.Allocator) {
			footprint_polygon_destroy(polygon)
		}
		result = serde_json.read_list(source, footprint_polygon_from_json, destroy_polygon, allocator) or_return
	}
	return result, nil
}

// The types of these documents' fields that no other file of the package reads.

// A ring of a footprint. Returns memory from `allocator`; free it with
// `delete`.
@(private)
footprint_ring_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: [dynamic][2]f64,
	err: serde_json.Error,
) {
	return serde_json.read_list(source, serde_json.read_vector2f64, nil, allocator)
}

// A polygon of a footprint. Returns memory from `allocator`; free it with
// `footprint_polygon_destroy`.
@(private)
footprint_polygon_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: [dynamic][dynamic][2]f64,
	err: serde_json.Error,
) {
	destroy_ring :: proc(ring: ^[dynamic][2]f64, _: runtime.Allocator) {
		delete(ring^)
	}
	return serde_json.read_list(source, footprint_ring_from_json, destroy_ring, allocator)
}

// Frees its rings, each from its own allocator.
@(private = "file")
footprint_polygon_destroy :: proc(self: ^[dynamic][dynamic][2]f64) {
	for ring in self {
		delete(ring)
	}
	delete(self^)
	self^ = {}
}

// Frees each polygon.
@(private = "file")
footprint_polygons_destroy :: proc(self: ^[dynamic][dynamic][dynamic][2]f64) {
	support.destroy_all(self[:], footprint_polygon_destroy)
	delete(self^)
	self^ = {}
}

// Make it with `landmarks_probe_default`, never from the zero value, and free
// it with `landmarks_probe_destroy`. `probe_destroy(&self.probe)` frees one
// that is in a box from its own allocator.
@(private)
Landmarks_Probe :: struct {
	probe:            Probe,
	channel:          string, // Owned.
	detail_mode:      string, // Owned.
	carve_out:        bool,
	shadow_intensity: f64,
	sun_azimuth:      f64,
	sun_polar:        f64,
	active_place:     Maybe(string), // Owned.
	// By channel.
	cache:            map[string]Loaded_Channel, // Owned, as each key and value is.
	pending:          Maybe(Pending_Fetch), // Owned.
	last_error:       Maybe(string), // Owned.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
landmarks_probe_vtable := Probe_VTable {
	meta = landmarks_probe_meta,
	controls = landmarks_probe_controls,
	activate = landmarks_probe_activate,
	on_style_loaded = landmarks_probe_on_style_loaded,
	on_control = landmarks_probe_on_control,
	on_fetch_result = landmarks_probe_on_fetch_result,
	on_tap = landmarks_probe_on_tap,
	on_query_result = landmarks_probe_on_query_result,
	deactivate = landmarks_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Landmarks_Probe, "probe")
		allocator := self.allocator
		landmarks_probe_destroy(self)
		free(self, allocator)
	},
}

// Returns memory from `allocator`; free it with `landmarks_probe_destroy`.
@(private, require_results)
landmarks_probe_default :: proc(allocator := context.allocator) -> Landmarks_Probe {
	return {
		probe = {vtable = &landmarks_probe_vtable},
		channel = strings.clone("latest", allocator),
		detail_mode = strings.clone("auto", allocator),
		carve_out = true,
		shadow_intensity = 0.75,
		sun_azimuth = 225.0,
		sun_polar = 52.0,
		active_place = strings.clone("eiffel", allocator),
		cache = make(map[string]Loaded_Channel, allocator),
		pending = nil,
		last_error = nil,
		allocator = allocator,
	}
}

@(private)
landmarks_probe_destroy :: proc(self: ^Landmarks_Probe) {
	delete(self.channel, self.allocator)
	delete(self.detail_mode, self.allocator)
	delete(self.active_place.? or_else "", self.allocator)
	for channel, &data in self.cache {
		delete(channel, self.allocator)
		loaded_channel_destroy(&data, self.allocator)
	}
	delete(self.cache)
	landmarks_probe_set_pending(self, nil)
	landmarks_probe_set_last_error(self, nil)
	self^ = {}
}

// Replaces `self.pending`, freeing the old one. Takes ownership of `pending`,
// whose strings come from `self.allocator`.
@(private = "file")
landmarks_probe_set_pending :: proc(self: ^Landmarks_Probe, pending: Maybe(Pending_Fetch)) {
	if old, ok := &self.pending.?; ok {
		pending_fetch_destroy(old, self.allocator)
	}
	self.pending = pending
}

// Replaces `self.last_error`, freeing the old one, with a copy of `message`.
@(private = "file")
landmarks_probe_set_last_error :: proc(self: ^Landmarks_Probe, message: Maybe(string)) {
	delete(self.last_error.? or_else "", self.allocator)
	self.last_error = nil
	if text, ok := message.?; ok {
		self.last_error = strings.clone(text, self.allocator)
	}
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
landmarks_probe_light_json :: proc(self: ^Landmarks_Probe, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_object(
		{"anchor", "map"},
		{"color", "#ffffff"},
		{"intensity", 0.5},
		{"position", serde_json.json_array(1.5, self.sun_azimuth, self.sun_polar)},
		{"shadow-intensity", self.shadow_intensity},
	)
}

@(private = "file")
landmarks_probe_apply_light :: proc(self: ^Landmarks_Probe, cx: ^Probe_Cx) {
	light := landmarks_probe_light_json(self, context.temp_allocator)
	probe_cx_set_root_property(cx, "light", serde_json.to_string(light, context.temp_allocator))
}

@(private = "file")
landmarks_probe_reset_light :: proc(cx: ^Probe_Cx) {
	probe_cx_set_root_property(
		cx,
		"light",
		`{"anchor":"viewport","color":"#ffffff","intensity":0.5,"position":[1.15,210,30],"shadow-intensity":0}`,
	)
}

// The loaded data of the current channel, or nil. Borrowed: valid until
// `self.cache` changes.
@(private = "file", require_results)
landmarks_probe_active_data :: proc(self: ^Landmarks_Probe) -> ^Loaded_Channel {
	return &self.cache[self.channel]
}

@(private = "file")
landmarks_probe_ensure_channel_loaded :: proc(self: ^Landmarks_Probe, cx: ^Probe_Cx) {
	if self.channel in self.cache {
		return
	}
	if pending, ok := self.pending.?; ok && pending.channel == self.channel {
		return
	}
	landmarks_probe_set_last_error(self, nil)
	url := fmt.tprintf("%s/api/v1/%s.json", OPEN_LANDMARKS_ORIGIN, self.channel)
	request_id := probe_cx_fetch_json(cx, url)
	landmarks_probe_set_pending(
		self,
		Pending_Fetch{request_id = request_id, channel = strings.clone(self.channel, self.allocator), step = .Pointer},
	)
}

@(private = "file")
landmarks_probe_clear_overlay :: proc(cx: ^Probe_Cx) {
	for layer in ALL_LAYERS {
		probe_cx_remove_layer(cx, layer)
	}
	for layer in ALL_CLIP_LAYERS {
		probe_cx_remove_layer(cx, layer)
	}
	probe_cx_remove_source(cx, SOURCE_ID)
	probe_cx_remove_source(cx, CLIP_SOURCE_ID)
}

@(private = "file")
landmarks_probe_apply_carve_outs :: proc(self: ^Landmarks_Probe, cx: ^Probe_Cx) {
	for layer in ALL_CLIP_LAYERS {
		probe_cx_remove_layer(cx, layer)
	}
	if !self.carve_out || landmarks_probe_active_data(self) == nil {
		return
	}
	add_clip_layers :: proc(self: ^Landmarks_Probe, map_: ^mln_engine.Map) -> (err: mln_style.Error) {
		edit := mln_engine.map_edit_loaded_style(map_) or_return
		style := edit.style
		if mln_style.style_source(style, CLIP_SOURCE_ID) == nil {
			return nil
		}
		targets := make([dynamic]string, context.temp_allocator)
		for id in LIBERTY_BUILDING_LAYERS {
			if mln_style.style_layer(style, id) != nil {
				append(&targets, id)
			}
		}
		if len(targets) == 0 {
			return nil
		}
		for layer_json in clip_layer_specs(self.detail_mode, targets[:], context.temp_allocator) {
			mln_style.style_add_layer_json(style, layer_json, nil) or_return
		}
		return nil
	}
	log_err(add_clip_layers(self, cx.map_))
}

@(private = "file")
landmarks_probe_attach :: proc(self: ^Landmarks_Probe, cx: ^Probe_Cx) {
	landmarks_probe_clear_overlay(cx)
	data := landmarks_probe_active_data(self)
	if data == nil {
		return
	}

	probe_cx_add_source_json(cx, SOURCE_ID, data.source_json)
	probe_cx_add_source_json(cx, CLIP_SOURCE_ID, data.clip_source_json)
	candidates := INSERT_BEFORE_CANDIDATES
	for layer_json in landmarks_probe_layer_specs(self, context.temp_allocator) {
		probe_cx_add_layer_json_before_first(cx, layer_json, candidates[:])
	}
	landmarks_probe_apply_carve_outs(self, cx)
}

@(private = "file")
landmarks_probe_attach_layers_only :: proc(self: ^Landmarks_Probe, cx: ^Probe_Cx) {
	for layer in ALL_LAYERS {
		probe_cx_remove_layer(cx, layer)
	}
	if landmarks_probe_active_data(self) == nil {
		return
	}
	candidates := INSERT_BEFORE_CANDIDATES
	for layer_json in landmarks_probe_layer_specs(self, context.temp_allocator) {
		probe_cx_add_layer_json_before_first(cx, layer_json, candidates[:])
	}
	landmarks_probe_apply_carve_outs(self, cx)
}

// Returns memory from `allocator`: free each string and the list with
// `delete`.
@(private, require_results)
landmarks_probe_layer_specs :: proc(self: ^Landmarks_Probe, allocator := context.allocator) -> []string {
	context.allocator = allocator
	specs := make([dynamic]string)
	switch self.detail_mode {
	case "low":
		append(&specs, gltf_layer_json(LAYER_LOW_STD, "low_url", 13.0, nil, nil))
	case "detail":
		append(&specs, gltf_layer_json(LAYER_DETAIL_STD, "detail_url", 13.0, nil, nil))
	case:
		append(
			&specs,
			gltf_layer_json(LAYER_LOW_MAJOR, "low_url", 13.0, 15.0, "major"),
			gltf_layer_json(LAYER_DETAIL_MAJOR, "detail_url", 15.0, nil, "major"),
			gltf_layer_json(LAYER_LOW_STD, "low_url", 14.0, 15.0, "standard"),
			gltf_layer_json(LAYER_DETAIL_STD, "detail_url", 15.0, nil, "standard"),
		)
	}
	return specs[:]
}

@(private = "file")
landmarks_probe_fly_to_preset :: proc(preset: ^Preset, cx: ^Probe_Cx) {
	center, err := mln_style.lat_lng_make(preset.lat, preset.lon)
	if err != nil {
		return
	}
	probe_cx_camera(
		cx,
		{
			mode = .Ease,
			camera = {center = center, zoom = preset.zoom, pitch = preset.pitch, bearing = preset.bearing, roll = 0.0},
			animation = mln_engine.Animation_Options{duration = 750 * time.Millisecond},
			phase = .None,
		},
	)
}

// Returns memory from `allocator`.
@(private = "file", require_results)
landmarks_probe_status_text :: proc(self: ^Landmarks_Probe, allocator := context.allocator) -> string {
	if err, ok := self.last_error.?; ok {
		return fmt.aprintf("Could not load Open Landmarks (%s)", err, allocator = allocator)
	}
	if self.pending != nil {
		return strings.clone("Fetching Open Landmarks catalogue…", allocator)
	}
	data := landmarks_probe_active_data(self)
	if data == nil {
		return strings.clone("Loading Open Landmarks…", allocator)
	}
	count := len(data.assets)
	scope := "approved" if self.channel == "latest" else "preview"
	carve := "cutouts on" if self.carve_out else "cutouts off"
	credit := data.attribution if data.attribution != "" else "Open Landmarks; © OpenStreetMap contributors"
	return fmt.aprintf("%d %s models · %s · %s", count, scope, carve, credit, allocator = allocator)
}

@(private = "file")
landmarks_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "landmarks",
		title = "3D Landmarks",
		icon = "landmark",
		description = "Open Landmarks overlaid on Liberty with building cutouts.",
		needs_tap = true,
		owns_style = false,
	}
}

@(private = "file")
landmarks_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Landmarks_Probe, "probe")
	items := make([dynamic]Place_Item, 0, len(presets), allocator)
	for p in presets {
		append(&items, place_item_make(p.id, p.name, p.subtitle, allocator))
	}
	shadow_display := "Off"
	if !(self.shadow_intensity <= 0.005) {
		percent := support.saturating_cast(i32, math.round(self.shadow_intensity * 100.0))
		shadow_display = fmt.tprintf("%d%%", percent)
	}
	channels := make([dynamic]Segment_Option, allocator)
	append(
		&channels,
		segment_option_make("preview", "Preview", allocator),
		segment_option_make("latest", "Approved", allocator),
	)
	detail_modes := make([dynamic]Segment_Option, allocator)
	append(
		&detail_modes,
		segment_option_make("auto", "Auto", allocator),
		segment_option_make("low", "Low", allocator),
		segment_option_make("detail", "Detail", allocator),
	)
	status := landmarks_probe_status_text(self, context.temp_allocator)

	controls := make([dynamic]Control, allocator)
	append(
		&controls,
		control_places("places", "Jump to landmark", items, self.active_place, allocator),
		control_slider_display(
			"shadow_intensity",
			"Shadows",
			self.shadow_intensity,
			0.0,
			1.0,
			0.05,
			shadow_display,
			allocator,
		),
		control_slider("sun_azimuth", "Sun angle", self.sun_azimuth, 0.0, 360.0, 5.0, "°", allocator),
		control_slider("sun_polar", "Sun tilt", self.sun_polar, 10.0, 80.0, 5.0, "°", allocator),
		control_switch("carve-out", "Carve out base buildings", self.carve_out, allocator),
		control_segmented("channel", "Catalogue", self.channel, channels[:], allocator),
		control_segmented("detail", "Model detail", self.detail_mode, detail_modes[:], allocator),
		control_stat("status", status, allocator),
	)
	return controls[:]
}

@(private = "file")
landmarks_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Landmarks_Probe, "probe")
	probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style(BASE_STYLE))
	landmarks_probe_apply_light(self, cx)
	landmarks_probe_ensure_channel_loaded(self, cx)
	landmarks_probe_attach(self, cx)
	target := preset_by_id(self.active_place.? or_else "")
	if target == nil {
		target = &presets[0]
	}
	landmarks_probe_fly_to_preset(target, cx)
}

@(private = "file")
landmarks_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Landmarks_Probe, "probe")
	landmarks_probe_apply_light(self, cx)
	landmarks_probe_ensure_channel_loaded(self, cx)
	landmarks_probe_attach(self, cx)
}

@(private = "file")
landmarks_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Landmarks_Probe, "probe")
	switch id {
	case "places":
		place := value.(string) or_break
		preset := preset_by_id(place)
		if preset == nil {
			break
		}
		delete(self.active_place.? or_else "", self.allocator)
		self.active_place = strings.clone(place, self.allocator)
		if preset.requires_preview && self.channel != "preview" {
			delete(self.channel, self.allocator)
			self.channel = strings.clone("preview", self.allocator)
			landmarks_probe_ensure_channel_loaded(self, cx)
			if landmarks_probe_active_data(self) != nil {
				landmarks_probe_attach(self, cx)
			}
		}
		landmarks_probe_fly_to_preset(preset, cx)
	case "shadow_intensity":
		if v, ok := value.(f64); ok {
			self.shadow_intensity = support.clamp_nan(v, 0.0, 1.0)
			landmarks_probe_apply_light(self, cx)
		}
	case "sun_azimuth":
		if v, ok := value.(f64); ok {
			self.sun_azimuth = support.rem_euclid(v, 360.0)
			landmarks_probe_apply_light(self, cx)
		}
	case "sun_polar":
		if v, ok := value.(f64); ok {
			self.sun_polar = support.clamp_nan(v, 10.0, 80.0)
			landmarks_probe_apply_light(self, cx)
		}
	case "carve-out":
		if on, ok := value.(bool); ok {
			self.carve_out = on
			landmarks_probe_apply_carve_outs(self, cx)
		}
	case "channel":
		channel, ok := value.(string)
		if ok && (channel == "preview" || channel == "latest") && self.channel != channel {
			delete(self.channel, self.allocator)
			self.channel = strings.clone(channel, self.allocator)
			landmarks_probe_set_last_error(self, nil)
			landmarks_probe_ensure_channel_loaded(self, cx)
			if landmarks_probe_active_data(self) != nil {
				landmarks_probe_attach(self, cx)
			}
		}
	case "detail":
		mode, ok := value.(string)
		if ok && (mode == "auto" || mode == "low" || mode == "detail") && self.detail_mode != mode {
			delete(self.detail_mode, self.allocator)
			self.detail_mode = strings.clone(mode, self.allocator)
			landmarks_probe_attach_layers_only(self, cx)
		}
	}
}

@(private = "file")
landmarks_probe_on_fetch_result :: proc(
	self: ^Probe,
	request_id: u64,
	body: string,
	err: Maybe(string),
	cx: ^Probe_Cx,
) -> bool {
	self := container_of(self, Landmarks_Probe, "probe")
	pending := self.pending.? or_return
	if pending.request_id != request_id {
		return false
	}
	self.pending = nil
	defer pending_fetch_destroy(&pending, self.allocator)

	if message, failed := err.?; failed {
		landmarks_probe_set_last_error(self, message)
		return true
	}

	bytes_ := transmute([]u8)body
	switch pending.step {
	case .Pointer:
		pointer, json_err := serde_json.read_document(string(bytes_), release_pointer_from_json, self.allocator)
		defer release_pointer_destroy(&pointer, self.allocator)
		if json_err != nil {
			landmarks_probe_set_last_error(self, json_error_text("invalid release pointer: ", json_err))
			break
		}
		catalogue_path, has_catalogue := pointer.catalogue.?
		if pointer.release == nil || !has_catalogue {
			landmarks_probe_set_last_error(self, "channel has no published release")
			break
		}
		next_id := probe_cx_fetch_json(cx, resolve_url(catalogue_path, context.temp_allocator))
		self.pending = Pending_Fetch {
			request_id = next_id,
			channel    = pending.channel,
			step       = .Catalogue,
		}
		pending.channel = "" // moved
	case .Catalogue:
		catalogue, json_err := serde_json.read_document(string(bytes_), catalogue_response_from_json, self.allocator)
		defer catalogue_response_destroy(&catalogue, self.allocator)
		if json_err != nil {
			landmarks_probe_set_last_error(self, json_error_text("invalid catalogue: ", json_err))
			break
		}
		next_id := probe_cx_fetch_json(cx, resolve_url(catalogue.assets, context.temp_allocator))
		self.pending = Pending_Fetch {
			request_id  = next_id,
			channel     = pending.channel,
			step        = .Assets,
			attribution = catalogue.attribution,
		}
		pending.channel = "" // moved
		catalogue.attribution = "" // moved
	case .Assets:
		loaded, parse_err := parse_assets_channel(body, pending.attribution, self.allocator)
		if message, failed := parse_err.?; failed {
			landmarks_probe_set_last_error(self, message)
			break
		}
		landmarks_probe_set_last_error(self, nil)
		if old := &self.cache[pending.channel]; old != nil {
			loaded_channel_destroy(old, self.allocator)
			old^ = loaded
		} else {
			self.cache[strings.clone(pending.channel, self.allocator)] = loaded
		}
		if pending.channel == self.channel {
			landmarks_probe_attach(self, cx)
		}
	}
	return true
}

@(private = "file")
landmarks_probe_on_tap :: proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
	layers := make([dynamic]string, 0, len(ALL_LAYERS), cx.effects.allocator)
	for layer in ALL_LAYERS {
		append(&layers, strings.clone(layer, cx.effects.allocator))
	}
	probe_cx_emit(cx, Lab_Effect_Query_Rendered_Features{screen = tap.screen, layers = layers})
}

@(private = "file")
landmarks_probe_on_query_result :: proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx) {
	allocator := container_of(self, Landmarks_Probe, "probe").allocator
	hit: ^Query_Hit
	all_layers := ALL_LAYERS
	for &h in hits {
		if slice.contains(all_layers[:], h.layer) {
			hit = &h
			break
		}
	}
	if hit == nil {
		probe_cx_set_popup(cx, nil)
		return
	}
	title := query_hit_prop(hit, "name") or_else "Landmark"
	city := query_hit_prop(hit, "city") or_else "Landmark"
	height := query_hit_prop(hit, "height_m") or_else "?"
	approved := query_hit_prop(hit, "approved") or_else ""
	status := "Approved" if approved == "true" else "Preview"
	subtitle := fmt.aprintf("%s · %s m · %s", city, height, status, allocator = allocator)
	rows := make([dynamic]Map_Popup_Row, allocator)
	if z, ok := query_hit_prop(hit, "min_zoom"); ok {
		append(
			&rows,
			Map_Popup_Row{strings.clone("Visible from", allocator), fmt.aprintf("z%s", z, allocator = allocator)},
		)
	}
	if z, ok := query_hit_prop(hit, "detail_zoom"); ok {
		append(
			&rows,
			Map_Popup_Row{strings.clone("Detail from", allocator), fmt.aprintf("z%s", z, allocator = allocator)},
		)
	}
	attribution := query_hit_prop(hit, "attribution") or_else "Open Landmarks; © OpenStreetMap contributors"
	append(&rows, Map_Popup_Row{strings.clone("Credit", allocator), strings.clone(attribution, allocator)})
	probe_cx_set_popup(
		cx,
		Map_Popup {
			screen_x = tap.screen.x,
			screen_y = tap.screen.y,
			title = strings.clone(title, allocator),
			subtitle = subtitle,
			rows = rows,
			allocator = allocator,
		},
	)
}

@(private = "file")
landmarks_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Landmarks_Probe, "probe")
	landmarks_probe_set_pending(self, nil)
	landmarks_probe_clear_overlay(cx)
	landmarks_probe_reset_light(cx)
}

// `prefix` and the text of `err`, in temp memory.
@(private = "file", require_results)
json_error_text :: proc(prefix: string, err: serde_json.Error) -> string {
	return strings.concatenate({prefix, serde_json.error_text(err)}, context.temp_allocator)
}

// Returns memory from `allocator`.
@(private = "file", require_results)
resolve_url :: proc(path: string, allocator := context.allocator) -> string {
	if strings.has_prefix(path, "http://") || strings.has_prefix(path, "https://") {
		return strings.clone(path, allocator)
	}
	if strings.has_prefix(path, "/") {
		return strings.concatenate({OPEN_LANDMARKS_ORIGIN, path}, allocator)
	}
	return strings.concatenate({OPEN_LANDMARKS_ORIGIN, "/", path}, allocator)
}

// A constant.
@(private = "file", require_results)
classify_city :: proc(lon, lat: f64) -> string {
	switch {
	case -123.0 <= lon && lon <= -122.0 && 37.5 <= lat && lat <= 38.0:
		return "San Francisco"
	case -0.5 <= lon && lon <= 0.3 && 51.3 <= lat && lat <= 51.7:
		return "London"
	case 2.0 <= lon && lon <= 2.6 && 48.7 <= lat && lat <= 49.0:
		return "Paris"
	}
	return "Landmark"
}

// A constant.
@(private = "file", require_results)
asset_tier :: proc(min_zoom: f64) -> string {
	return "major" if min_zoom < 14.5 else "standard"
}

// Returns memory from `allocator`; free it with `loaded_channel_destroy`. The
// error, why `body` isn't an assets document, lives in temp memory.
@(private, require_results)
parse_assets_channel :: proc(
	body, catalogue_attribution: string,
	allocator := context.allocator,
) -> (
	loaded: Loaded_Channel,
	err: Maybe(string),
) {
	response, json_err := serde_json.read_document(body, assets_response_from_json, allocator)
	defer assets_response_destroy(&response, allocator)
	if json_err != nil {
		return {}, json_error_text("invalid assets payload: ", json_err)
	}
	assets := make([dynamic]Landmark_Asset, 0, len(response.assets), allocator)
	for &raw in response.assets {
		lon, lat := raw.anchor[0], raw.anchor[1]
		if !support.is_finite(raw.anchor) {
			continue
		}
		height_m: u32
		if bounds, ok := raw.bounds_blender_m.?; ok {
			height_m = support.saturating_cast(u32, math.round(support.max_num(bounds[1][2] - bounds[0][2], 0.0)))
		}
		footprint_src: Maybe(Raw_Footprint)
		if bridge, ok := &raw.bridge_replacement.?; ok {
			footprint_src = bridge.building_footprint
			bridge.building_footprint = nil // moved
		}
		if footprint_src == nil {
			footprint_src = raw.replacement_footprint
			raw.replacement_footprint = nil // moved
		}
		footprints: [dynamic][dynamic][dynamic][2]f64
		if footprint, ok := footprint_src.?; ok {
			footprints = clean_footprint_polygons(footprint, allocator)
		} else {
			footprints = make([dynamic][dynamic][dynamic][2]f64, allocator)
		}
		append(
			&assets,
			Landmark_Asset {
				id = raw.id,
				name = raw.name,
				city = classify_city(lon, lat),
				lon = lon,
				lat = lat,
				min_zoom = raw.min_zoom,
				detail_zoom = raw.detail_zoom,
				height_m = height_m,
				approved = raw.approved,
				low_url = resolve_url(raw.lods.low.url, allocator),
				detail_url = resolve_url(raw.lods.detail.url, allocator),
				attribution = raw.attribution.? or_else strings.clone(catalogue_attribution, allocator),
				footprints = footprints,
			},
		)
		raw.id, raw.name, raw.attribution = "", "", nil // moved
	}

	attribution := strings.clone(
		"Open Landmarks; © OpenStreetMap contributors" if catalogue_attribution == "" else catalogue_attribution,
		allocator,
	)

	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the trees that `to_string` writes

	features := make(serde_json.Array, 0, len(assets))
	for a, idx in assets {
		append(
			&features,
			object(
				{"type", "Feature"},
				{"id", u64(idx + 1)},
				{"geometry", object({"type", "Point"}, {"coordinates", array(a.lon, a.lat)})},
				{
					"properties",
					object(
						{"id", a.id},
						{"name", a.name},
						{"city", a.city},
						{"tier", asset_tier(a.min_zoom)},
						{"min_zoom", a.min_zoom},
						{"detail_zoom", a.detail_zoom},
						{"height_m", u64(a.height_m)},
						{"approved", a.approved},
						{"low_url", a.low_url},
						{"detail_url", a.detail_url},
						{"attribution", a.attribution},
					),
				},
			),
		)
	}

	source := object(
		{"type", "geojson"},
		{"attribution", attribution},
		{"data", object({"type", "FeatureCollection"}, {"features", features})},
	)
	source_json := serde_json.to_string(source, allocator)

	clip_features := make(serde_json.Array)
	for a in assets {
		if len(a.footprints) == 0 {
			continue
		}
		geometry: serde_json.Value
		if len(a.footprints) == 1 {
			geometry = object({"type", "Polygon"}, {"coordinates", footprint_polygon_to_value(a.footprints[0])})
		} else {
			polygons := make(serde_json.Array, 0, len(a.footprints))
			for polygon in a.footprints {
				append(&polygons, footprint_polygon_to_value(polygon))
			}
			geometry = object({"type", "MultiPolygon"}, {"coordinates", polygons})
		}
		append(
			&clip_features,
			object(
				{"type", "Feature"},
				{"geometry", geometry},
				{"properties", object({"id", a.id}, {"tier", asset_tier(a.min_zoom)})},
			),
		)
	}

	clip_source := object(
		{"type", "geojson"},
		{"tolerance", u64(0)},
		{"data", object({"type", "FeatureCollection"}, {"features", clip_features})},
	)
	clip_source_json := serde_json.to_string(clip_source, allocator)

	return {
			attribution = attribution,
			assets = assets,
			source_json = source_json,
			clip_source_json = clip_source_json,
		},
		nil
}

// The polygon as nested arrays of numbers. Returns memory from `allocator`;
// free it with `serde_json.value_destroy`.
@(private = "file", require_results)
footprint_polygon_to_value :: proc(
	polygon: [dynamic][dynamic][2]f64,
	allocator := context.allocator,
) -> serde_json.Value {
	context.allocator = allocator
	rings := make(serde_json.Array, 0, len(polygon))
	for ring in polygon {
		points := make(serde_json.Array, 0, len(ring))
		for p in ring {
			append(&points, serde_json.json_array(p[0], p[1]))
		}
		append(&rings, points)
	}
	return rings
}

// Tiny outward buffer applied to clip footprints so z14 vector-tile
// quantization and simplification differences along curved building outlines
// don't leave tall, razor-thin extrusion slivers behind.
@(private)
CLIP_MARGIN_M :: f64(1.5)

// Validates, closes, and slightly expands rings of a raw GeoJSON `Polygon` or
// `MultiPolygon` footprint so malformed entries don't break GeoJSON tiling and
// vector-tile quantization jitter along curved edges is cleanly absorbed.
//
// Takes ownership of `raw`. Returns memory from `allocator`; free it with
// `footprint_polygons_destroy`.
@(private = "file", require_results)
clean_footprint_polygons :: proc(
	raw: Raw_Footprint,
	allocator := context.allocator,
) -> [dynamic][dynamic][dynamic][2]f64 {
	raw := raw
	defer raw_footprint_destroy(&raw)
	raw_polys: [][dynamic][dynamic][2]f64
	switch &coordinates in raw {
	case [dynamic][dynamic][2]f64:
		raw_polys = slice.from_ptr(&coordinates, 1)
	case [dynamic][dynamic][dynamic][2]f64:
		raw_polys = coordinates[:]
	}
	out := make([dynamic][dynamic][dynamic][2]f64, 0, len(raw_polys), allocator)
	for rings in raw_polys {
		if len(rings) == 0 {
			continue
		}
		exterior := clean_ring(rings[0][:], context.temp_allocator) or_continue
		cleaned := make([dynamic][dynamic][2]f64, 0, len(rings), allocator)
		append(&cleaned, offset_ring(exterior[:], CLIP_MARGIN_M, allocator))
		for ring in rings[1:] {
			if hole, ok := clean_ring(ring[:], context.temp_allocator); ok {
				append(&cleaned, offset_ring(hole[:], -CLIP_MARGIN_M, allocator))
			}
		}
		append(&out, cleaned)
	}
	return out
}

// Offsets a closed `[lon, lat]` ring outward by `margin_m` meters (or inward
// when negative) with miter clamping. Falls back to the original ring if
// degenerate. Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
offset_ring :: proc(ring: [][2]f64, margin_m: f64, allocator := context.allocator) -> [dynamic][2]f64 {
	if margin_m == 0.0 || len(ring) < 4 {
		return slice.clone_to_dynamic(ring, allocator)
	}
	// Strip closing vertex and deduplicate consecutive identical points.
	open := make([dynamic][2]f64, 0, len(ring), context.temp_allocator)
	for p in ring[:len(ring) - 1] {
		if len(open) == 0 || open[len(open) - 1] != p {
			append(&open, p)
		}
	}
	if len(open) < 3 {
		return slice.clone_to_dynamic(ring, allocator)
	}
	ref: [2]f64
	for p in open {
		ref += p
	}
	ref /= f64(len(open))
	m_per_degree := [2]f64{support.max_num(111_320.0 * math.cos(math.to_radians(ref[1])), 1.0), 111_320.0}

	n := len(open)
	pts := make([][2]f64, n, context.temp_allocator)
	for p, i in open {
		pts[i] = (p - ref) * m_per_degree
	}
	area2: f64
	for i in 0 ..< n {
		a := pts[i]
		b := pts[(i + 1) % n]
		area2 += linalg.cross(a, b)
	}
	if abs(area2) < 1e-6 {
		return slice.clone_to_dynamic(ring, allocator)
	}
	// For CCW rings (area2 > 0), the right-hand normal (+dy, -dx) points outward.
	sign := f64(1.0) if area2 > 0.0 else f64(-1.0)

	edge_normal :: proc(a, b: [2]f64, sign: f64) -> (normal: [2]f64, ok: bool) {
		d := b - a
		length := libc.hypot(d.x, d.y)
		if length < 1e-6 {
			return {}, false
		}
		return {sign * d.y / length, -sign * d.x / length}, true
	}

	shifted := make([dynamic][2]f64, 0, n + 1, allocator)
	for i in 0 ..< n {
		prev := pts[(i + n - 1) % n]
		curr := pts[i]
		next := pts[(i + 1) % n]
		offset: [2]f64
		n0, has_n0 := edge_normal(prev, curr, sign)
		n1, has_n1 := edge_normal(curr, next, sign)
		switch {
		case has_n0 && has_n1:
			b := n0 + n1
			blen := libc.hypot(b.x, b.y)
			if blen < 1e-6 {
				offset = n0 * margin_m
			} else {
				u := b / blen
				cos_half := support.max_num(linalg.dot(u, n0), 0.5)
				scale := margin_m / cos_half
				offset = u * scale
			}
		case has_n0:
			offset = n0 * margin_m
		case has_n1:
			offset = n1 * margin_m
		}
		append(&shifted, ref + (curr + offset) / m_per_degree)
	}
	if len(shifted) > 0 {
		append(&shifted, shifted[0])
	}
	return shifted
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
clean_ring :: proc(ring: [][2]f64, allocator := context.allocator) -> (cleaned: [dynamic][2]f64, ok: bool) {
	pts := make([dynamic][2]f64, 0, len(ring) + 1, allocator)
	for p in ring {
		if support.is_finite(p) {
			append(&pts, p)
		}
	}
	if len(pts) < 3 {
		delete(pts)
		return {}, false
	}
	if pts[0] != pts[len(pts) - 1] {
		append(&pts, pts[0])
	}
	if len(pts) < 4 {
		delete(pts)
		return {}, false
	}
	return pts, true
}

// Returns memory from `allocator`: free each string and the list with
// `delete`.
@(private, require_results)
clip_layer_specs :: proc(detail_mode: string, target_layers: []string, allocator := context.allocator) -> []string {
	context.allocator = allocator
	specs := make([dynamic]string)
	switch detail_mode {
	case "low", "detail":
		append(&specs, clip_layer_json(LAYER_CLIP_ALL, target_layers, 13.0, nil))
	case:
		append(
			&specs,
			clip_layer_json(LAYER_CLIP_MAJOR, target_layers, 13.0, "major"),
			clip_layer_json(LAYER_CLIP_STD, target_layers, 14.0, "standard"),
		)
	}
	return specs[:]
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
clip_layer_json :: proc(
	id: string,
	target_layers: []string,
	minzoom: f64,
	tier: Maybe(string),
	allocator := context.allocator,
) -> string {
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	obj := serde_json.object_make()
	object_set(&obj, "id", id)
	object_set(&obj, "type", mln_clip.LAYER_TYPE)
	object_set(&obj, "source", CLIP_SOURCE_ID)
	object_set(&obj, "minzoom", minzoom)
	if tier, ok := tier.?; ok {
		object_set(&obj, "filter", array("==", array("get", "tier"), tier))
	}
	object_set(&obj, mln_clip.CLIP_LAYERS_MEMBER, array_from_strings(target_layers))
	object_set(&obj, mln_clip.CLIP_MODE_MEMBER, "exclude")
	return serde_json.to_string(obj, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
gltf_layer_json :: proc(
	id, url_prop: string,
	minzoom: f64,
	maxzoom: Maybe(f64),
	tier: Maybe(string),
	allocator := context.allocator,
) -> string {
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	obj := serde_json.object_make()
	object_set(&obj, "id", id)
	object_set(&obj, "type", mln_gltf.LAYER_TYPE)
	object_set(&obj, "source", SOURCE_ID)
	object_set(&obj, "minzoom", minzoom)
	if maxzoom, ok := maxzoom.?; ok {
		object_set(&obj, "maxzoom", maxzoom)
	}
	if tier, ok := tier.?; ok {
		object_set(&obj, "filter", array("==", array("get", "tier"), tier))
	}
	object_set(&obj, "layout", serde_json.json_object({"model-url", array("get", url_prop)}))
	object_set(
		&obj,
		"paint",
		serde_json.json_object(
			{"model-heading", OPEN_LANDMARKS_HEADING_DEG},
			{"model-scale", 1.0},
			{"model-scale-mode", "meters"},
			{"model-occlusion", true},
		),
	)
	return serde_json.to_string(obj, allocator)
}
