package mln_examples_common

// Showcase: "Line and area heatmaps" (`heatmap-geometry-mode`).
//
// Heatmaps of real points, lines and polygons, each drawn as points at
// their vertices, spread along lines, or spread over areas. Every scene
// has a natural mode, and switching modes shows what the others draw.

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// USGS earthquakes, the data of GL JS's heatmap example.
@(private = "file")
EARTHQUAKES_URL :: "https://maplibre.org/maplibre-gl-js/docs/assets/earthquakes.geojson"

// The layer this showcase edits.
@(private = "file")
HEAT_LAYER :: "heat"

// Where a scene's features come from.
@(private = "file")
Data :: union #no_nil {
	Data_Earthquakes,
	Data_Tile_Layer,
}

// The source layer of the map tiles. A constant.
@(private = "file")
Data_Tile_Layer :: distinct string

@(private = "file")
Data_Earthquakes :: struct {}

// Its strings are constants.
@(private = "file")
Scene :: struct {
	id:         string,
	name:       string,
	subtitle:   string,
	data:       Data,
	lat:        f64,
	lng:        f64,
	zoom:       f64,
	// The mode that suits the scene's geometry.
	mode:       string,
	radius:     f64,
	// The density that the color ramp's top stands for, in overlapping
	// features: the scene's heat goes red where this many overlap.
	saturation: f64,
}

@(private = "file", rodata)
scenes := [3]Scene {
	{
		id = "earthquakes",
		name = "Earthquakes",
		subtitle = "Points · USGS",
		data = Data_Earthquakes{},
		lat = 45.0,
		lng = -140.0,
		zoom = 1.6,
		mode = "point",
		radius = 16.0,
		saturation = 1.0,
	},
	{
		id = "roads",
		name = "San Francisco roads",
		subtitle = "Lines · OpenStreetMap",
		data = "transportation",
		lat = 37.765,
		lng = -122.43,
		zoom = 12.6,
		mode = "line",
		radius = 10.0,
		saturation = 6.0,
	},
	{
		id = "buildings",
		name = "San Francisco buildings",
		subtitle = "Areas · OpenStreetMap",
		data = "building",
		lat = 37.789,
		lng = -122.401,
		zoom = 15.0,
		mode = "polygon",
		radius = 9.0,
		saturation = 1.0,
	},
}

// The scene `id`, or else the first.
@(private = "file", require_results)
scene :: proc(id: string) -> ^Scene {
	for &scene in scenes {
		if scene.id == id {
			return &scene
		}
	}
	return &scenes[0]
}

@(private = "file")
ROAD_CLASSES :: [7]string{"motorway", "trunk", "primary", "secondary", "tertiary", "minor", "service"}

// A road's traffic, roughly, by its class. Returns memory from `allocator`;
// free it with `serde_json.value_destroy`.
@(private = "file", require_results)
by_road_class :: proc(
	major, arterial, tertiary, minor, other: f64,
	allocator := context.allocator,
) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	return array(
		"match",
		array("get", "class"),
		array("motorway", "trunk"),
		major,
		array("primary", "secondary"),
		arterial,
		"tertiary",
		tertiary,
		"minor",
		minor,
		other,
	)
}

// Make it with `heat_spread_probe_default`; free it with
// `heat_spread_probe_destroy`.
@(private)
Heat_Spread_Probe :: struct {
	probe:             Probe,
	scene:             string, // A constant.
	mode:              string, // Owned.
	radius:            f64,
	saturation:        f64,
	radius_by_feature: bool,
	allocator:         runtime.Allocator,
}

@(private = "file", rodata)
heat_spread_probe_vtable := Probe_VTable {
	meta = heat_spread_probe_meta,
	controls = heat_spread_probe_controls,
	activate = heat_spread_probe_activate,
	on_control = heat_spread_probe_on_control,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Heat_Spread_Probe, "probe")
		allocator := self.allocator
		heat_spread_probe_destroy(self)
		free(self, allocator)
	},
}

// Returns memory from `allocator`; free it with `heat_spread_probe_destroy`.
@(private, require_results)
heat_spread_probe_default :: proc(allocator := context.allocator) -> Heat_Spread_Probe {
	first := &scenes[0]
	return {
		probe = {vtable = &heat_spread_probe_vtable},
		scene = first.id,
		mode = strings.clone(first.mode, allocator),
		radius = first.radius,
		saturation = first.saturation,
		allocator = allocator,
	}
}

@(private)
heat_spread_probe_destroy :: proc(self: ^Heat_Spread_Probe) {
	delete(self.mode, self.allocator)
	self^ = {}
}

@(private = "file", require_results)
heat_spread_probe_scene :: proc(self: ^Heat_Spread_Probe) -> ^Scene {
	return scene(self.scene)
}

// The scene's filter, if it draws only some of its source's features. Returns
// memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_probe_filter :: proc(
	self: ^Heat_Spread_Probe,
	allocator := context.allocator,
) -> (
	filter: serde_json.Value,
	ok: bool,
) {
	array :: serde_json.json_array
	context.allocator = allocator
	switch self.scene {
	case "roads":
		road_classes := ROAD_CLASSES
		return array("in", array("get", "class"), array("literal", array_from_strings(road_classes[:]))), true
	}
	return {}, false
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_probe_weight :: proc(self: ^Heat_Spread_Probe, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	switch self.scene {
	case "earthquakes":
		return array("interpolate", array("linear"), array("get", "mag"), u64(0), u64(0), u64(6), u64(1))
	case "roads":
		return by_road_class(1.0, 0.6, 0.4, 0.25, 0.1)
	}
	return 0.8
}

// How much larger or smaller than the radius a feature's kernel is. Returns
// memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_probe_radius_factor :: proc(self: ^Heat_Spread_Probe, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	switch self.scene {
	case "earthquakes":
		return array("interpolate", array("linear"), array("get", "mag"), u64(0), 0.5, u64(6), u64(2))
	case "roads":
		return by_road_class(2.0, 1.5, 1.2, 1.0, 0.8)
	}
	return array(
		"interpolate",
		array("linear"),
		array("coalesce", array("get", "render_height"), u64(0)),
		u64(0),
		0.6,
		u64(60),
		2.5,
	)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_probe_radius_json :: proc(self: ^Heat_Spread_Probe, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	if self.radius_by_feature {
		return serde_json.json_array("*", self.radius, heat_spread_probe_radius_factor(self))
	}
	return self.radius
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_probe_heat_layer :: proc(self: ^Heat_Spread_Probe, allocator := context.allocator) -> serde_json.Value {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = allocator
	layer, _ := object(
		{"id", HEAT_LAYER},
		{"type", "heatmap"},
		{"layout", object({"heatmap-geometry-mode", self.mode})},
		{
			"paint",
			object(
				{"heatmap-weight", heat_spread_probe_weight(self)},
				{"heatmap-radius", heat_spread_probe_radius_json(self)},
				{"heatmap-intensity", 1.0 / self.saturation},
				{"heatmap-opacity", 0.85},
				{
					"heatmap-color",
					array(
						"interpolate",
						array("linear"),
						array("heatmap-density"),
						u64(0),
						"rgba(0, 0, 255, 0)",
						0.1,
						"royalblue",
						0.3,
						"cyan",
						0.5,
						"lime",
						0.7,
						"yellow",
						u64(1),
						"red",
					),
				},
			),
		},
	).(serde_json.Object)
	switch data in heat_spread_probe_scene(self).data {
	case Data_Earthquakes:
		object_set(&layer, "source", "earthquakes")
	case Data_Tile_Layer:
		object_set(&layer, "source", "openmaptiles")
		object_set(&layer, "source-layer", string(data))
	}
	if filter, ok := heat_spread_probe_filter(self); ok {
		object_set(&layer, "filter", filter)
	}
	return layer
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
heat_spread_probe_build_style_json :: proc(self: ^Heat_Spread_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	sources := serde_json.object_make()
	object_set(&sources, "openmaptiles", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"}))
	if _, ok := heat_spread_probe_scene(self).data.(Data_Earthquakes); ok {
		object_set(&sources, "earthquakes", object({"type", "geojson"}, {"data", EARTHQUAKES_URL}))
	}

	road_classes := ROAD_CLASSES
	layers := array(
		object({"id", "background"}, {"type", "background"}, {"paint", object({"background-color", "#eef0f2"})}),
		object(
			{"id", "park"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "park"},
			{"paint", object({"fill-color", "#e2eadf"})},
		),
		object(
			{"id", "water"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "water"},
			{"paint", object({"fill-color", "#c8d5df"})},
		),
		object(
			{"id", "roads"},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "transportation"},
			{"minzoom", u64(9)},
			{"filter", array("in", array("get", "class"), array("literal", array_from_strings(road_classes[:])))},
			{
				"paint",
				object(
					{"line-color", "#ffffff"},
					{
						"line-width",
						array("interpolate", array("exponential", 1.5), array("zoom"), u64(10), 0.5, u64(16), u64(4)),
					},
				),
			},
		),
		object(
			{"id", "buildings"},
			{"type", "fill"},
			{"source", "openmaptiles"},
			{"source-layer", "building"},
			{"minzoom", u64(14)},
			{"paint", object({"fill-color", "#dfe2e6"})},
		),
		object(
			{"id", "boundaries"},
			{"type", "line"},
			{"source", "openmaptiles"},
			{"source-layer", "boundary"},
			{
				"filter",
				array(
					"all",
					array("<=", array("get", "admin_level"), u64(4)),
					array("!=", array("get", "maritime"), u64(1)),
				),
			},
			{"paint", object({"line-color", "#a3acb6"}, {"line-width", 0.7})},
		),
		heat_spread_probe_heat_layer(self),
		object(
			{"id", "places"},
			{"type", "symbol"},
			{"source", "openmaptiles"},
			{"source-layer", "place"},
			{
				"filter",
				array("in", array("get", "class"), array("literal", array("country", "state", "city", "suburb"))),
			},
			{
				"layout",
				object(
					{"text-field", array("coalesce", array("get", "name:en"), array("get", "name"))},
					{"text-font", array("Noto Sans Regular")},
					{"text-size", array("match", array("get", "class"), "country", u64(12), u64(11))},
				),
			},
			{"paint", object({"text-color", "#3b4652"}, {"text-halo-color", "#eef0f2"}, {"text-halo-width", 1.4})},
		),
	)

	style := object(
		{"version", u64(8)},
		{"name", "Line and area heatmaps"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{"sources", sources},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
heat_spread_probe_jump_to_scene :: proc(self: ^Heat_Spread_Probe, cx: ^Probe_Cx) {
	scene := heat_spread_probe_scene(self)
	if center, err := mln_style.lat_lng_make(scene.lat, scene.lng); err == nil {
		probe_cx_camera(cx, {mode = .Jump, camera = {center = center, zoom = scene.zoom, pitch = 0.0, bearing = 0.0}})
	}
}

@(private = "file")
heat_spread_probe_load :: proc(self: ^Heat_Spread_Probe, cx: ^Probe_Cx) {
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json {
			json = heat_spread_probe_build_style_json(self, cx.effects.allocator),
			dark = false,
		},
	)
	heat_spread_probe_jump_to_scene(self, cx)
}

// Sets `property` of the heat layer on the map.
@(private = "file")
heat_spread_probe_set_heat_property :: proc(self: ^Heat_Spread_Probe, cx: ^Probe_Cx, property: string) {
	layer := heat_spread_probe_heat_layer(self, context.temp_allocator)
	layout, paint := serde_json.value_index(layer, "layout"), serde_json.value_index(layer, "paint")
	value := serde_json.value_get(layout, property) or_else serde_json.value_index(paint, property)
	probe_cx_set_layer_property(cx, HEAT_LAYER, property, serde_json.to_string(value, context.temp_allocator))
}

@(private = "file")
heat_spread_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "heat-spread",
		title = "Line and area heatmaps",
		icon = "flame",
		description = "Heat along roads and over buildings, not only at points.",
		needs_tap = false,
		owns_style = true,
	}
}

@(private = "file")
heat_spread_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Heat_Spread_Probe, "probe")
	places := make([dynamic]Place_Item, 0, len(scenes), allocator)
	for scene in scenes {
		append(&places, place_item_make(scene.id, scene.name, scene.subtitle, allocator))
	}
	modes := make([dynamic]Segment_Option, allocator)
	append(
		&modes,
		segment_option_make("point", "At points", allocator),
		segment_option_make("line", "Along lines", allocator),
		segment_option_make("polygon", "Over areas", allocator),
	)
	display := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&display, self.saturation)
	strings.write_string(&display, " overlapping")

	controls := make([dynamic]Control, allocator)
	append(
		&controls,
		control_places("scene", "Data", places, self.scene, allocator),
		control_segmented("mode", "Spread heat", self.mode, modes[:], allocator),
		control_slider("radius", "Radius", self.radius, 1.0, 60.0, 1.0, "px", allocator),
		control_switch("by-feature", "Radius by feature size", self.radius_by_feature, allocator),
		control_slider_display(
			"saturation",
			"Full heat at",
			self.saturation,
			1.0,
			100.0,
			1.0,
			strings.to_string(display),
			allocator,
		),
	)
	return controls[:]
}

@(private = "file")
heat_spread_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	heat_spread_probe_load(container_of(self, Heat_Spread_Probe, "probe"), cx)
}

@(private = "file")
heat_spread_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Heat_Spread_Probe, "probe")
	switch id {
	case "scene":
		if name, ok := value.(string); ok {
			next := scene(name)
			self.scene = next.id
			probe_set_string(&self.mode, next.mode, self.allocator)
			self.radius = next.radius
			self.saturation = next.saturation
			heat_spread_probe_load(self, cx)
		}
	case "mode":
		if mode, ok := value.(string); ok {
			probe_set_string(&self.mode, mode, self.allocator)
			heat_spread_probe_set_heat_property(self, cx, "heatmap-geometry-mode")
		}
	case "radius":
		if radius, ok := value.(f64); ok {
			self.radius = radius
			heat_spread_probe_set_heat_property(self, cx, "heatmap-radius")
		}
	case "by-feature":
		if on, ok := value.(bool); ok {
			self.radius_by_feature = on
			heat_spread_probe_set_heat_property(self, cx, "heatmap-radius")
		}
	case "saturation":
		if saturation, ok := value.(f64); ok {
			self.saturation = support.max_num(saturation, 1.0)
			heat_spread_probe_set_heat_property(self, cx, "heatmap-intensity")
		}
	}
}
