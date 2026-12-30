package mln_examples_common

// Showcase: "Line and area heatmaps" (`heatmap-geometry-mode`).
//
// Heatmaps of real points, lines and polygons, each drawn as points at
// their vertices, spread along lines, or spread over areas. Every scene
// has a natural mode, and switching modes shows what the others draw.

import "base:runtime"
import "core:strings"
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
Location :: struct {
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
scenes := [3]Location {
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
scene :: proc(id: string) -> ^Location {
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

@(private)
Heat_Spread :: struct {
	demo:              Demo,
	scene:             string, // A constant.
	mode:              string, // A constant.
	radius:            f64,
	saturation:        f64,
	radius_by_feature: bool,
}

@(private, require_results)
heat_spread_default :: proc() -> Heat_Spread {
	first := &scenes[0]
	return {scene = first.id, mode = first.mode, radius = first.radius, saturation = first.saturation}
}

@(private)
HEAT_SPREAD_INFO :: Demo_Info {
	id          = "heat-spread",
	title       = "Line and area heatmaps",
	icon        = "flame",
	description = "Heat along roads and over buildings, not only at points.",
	base        = Base_Standalone{},
}

@(private, require_results)
heat_spread_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(heat_spread_default(), &heat_spread_vtable, allocator)
}

@(private = "file", rodata)
heat_spread_vtable := Demo_VTable {
	ui   = heat_spread_ui,
	open = heat_spread_open,
}

@(private = "file", require_results)
heat_spread_scene :: proc(self: ^Heat_Spread) -> ^Location {
	return scene(self.scene)
}

// The scene's filter, if it draws only some of its source's features. Returns
// memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_filter :: proc(
	self: ^Heat_Spread,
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
heat_spread_weight :: proc(self: ^Heat_Spread, allocator := context.allocator) -> serde_json.Value {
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
heat_spread_radius_factor :: proc(self: ^Heat_Spread, allocator := context.allocator) -> serde_json.Value {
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
heat_spread_radius_json :: proc(self: ^Heat_Spread, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	if self.radius_by_feature {
		return serde_json.json_array("*", self.radius, heat_spread_radius_factor(self))
	}
	return self.radius
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
heat_spread_heat_layer :: proc(self: ^Heat_Spread, allocator := context.allocator) -> serde_json.Value {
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
				{"heatmap-weight", heat_spread_weight(self)},
				{"heatmap-radius", heat_spread_radius_json(self)},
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
	switch data in heat_spread_scene(self).data {
	case Data_Earthquakes:
		object_set(&layer, "source", "earthquakes")
	case Data_Tile_Layer:
		object_set(&layer, "source", "openmaptiles")
		object_set(&layer, "source-layer", string(data))
	}
	if filter, ok := heat_spread_filter(self); ok {
		object_set(&layer, "filter", filter)
	}
	return layer
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
heat_spread_build_style_json :: proc(self: ^Heat_Spread, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	sources := serde_json.object_make()
	object_set(&sources, "openmaptiles", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"}))
	if _, ok := heat_spread_scene(self).data.(Data_Earthquakes); ok {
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
		heat_spread_heat_layer(self),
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
heat_spread_load :: proc(self: ^Heat_Spread, cx: ^Scene) {
	scene_load_json(cx, heat_spread_build_style_json(self, context.temp_allocator), false)
	scene := heat_spread_scene(self)
	scene_top_down(cx, scene.lat, scene.lng, scene.zoom)
}

@(private = "file")
heat_spread_sync_radius :: proc(self: ^Heat_Spread, cx: ^Scene) {
	radius := heat_spread_radius_json(self, context.temp_allocator)
	scene_set_layer_property(cx, HEAT_LAYER, "heatmap-radius", serde_json.to_string(radius, context.temp_allocator))
}

@(private = "file")
heat_spread_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Heat_Spread, "demo")
	places: [len(scenes)]Place_Item
	for scene, i in scenes {
		places[i] = {scene.id, scene.name, scene.subtitle}
	}
	if id, cx := ui_places(ui, "scene", "Data", places[:], self.scene); cx != nil {
		next := scene(id)
		self.scene = next.id
		self.mode = next.mode
		self.radius = next.radius
		self.saturation = next.saturation
		heat_spread_load(self, cx)
	}
	if cx := ui_choice(
		ui,
		"mode",
		"Spread heat",
		&self.mode,
		{{"point", "At points"}, {"line", "Along lines"}, {"polygon", "Over areas"}},
	); cx != nil {
		scene_set_layer_property(
			cx,
			HEAT_LAYER,
			"heatmap-geometry-mode",
			serde_json.to_string(self.mode, context.temp_allocator),
		)
	}
	if cx := ui_slider(ui, "radius", "Radius", &self.radius, 1.0, 60.0, 1.0, "px"); cx != nil {
		heat_spread_sync_radius(self, cx)
	}
	if cx := ui_switch(ui, "by-feature", "Radius by feature size", &self.radius_by_feature); cx != nil {
		heat_spread_sync_radius(self, cx)
	}
	display := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&display, self.saturation)
	strings.write_string(&display, " overlapping")
	if saturation, cx := ui_slider_display(
		ui,
		"saturation",
		"Full heat at",
		self.saturation,
		1.0,
		100.0,
		1.0,
		strings.to_string(display),
	); cx != nil {
		self.saturation = saturation
		intensity := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&intensity, 1.0 / self.saturation)
		scene_set_layer_property(cx, HEAT_LAYER, "heatmap-intensity", strings.to_string(intensity))
	}
}

@(private = "file")
heat_spread_open :: proc(self: ^Demo, cx: ^Scene) {
	heat_spread_load(container_of(self, Heat_Spread, "demo"), cx)
}
