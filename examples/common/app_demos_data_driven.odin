package mln_examples_common

// Showcase: "Data-driven transitions".
//
// Switches real OpenFreeMap roads and buildings between constant and
// data-driven paint values, which fade feature by feature instead of
// jumping, colors and widths alike. Picking another option before a fade
// ends starts the next fade from what shows.

import "base:runtime"
import "core:fmt"
import "core:math"
import serde_json "mln:third_party/serde_json"

@(private = "file")
ROADS :: "dd-roads"
@(private = "file")
BUILDINGS :: "dd-buildings"

@(private)
Data_Driven :: struct {
	demo:        Demo,
	roads:       string, // A constant.
	width:       string, // A constant.
	buildings:   string, // A constant.
	duration_ms: f64,
}

@(private)
DATA_DRIVEN_DEFAULT :: Data_Driven {
	roads       = "plain",
	width       = "even",
	buildings   = "plain",
	duration_ms = 1000.0,
}

@(private)
DATA_DRIVEN_INFO :: Demo_Info {
	id          = "data-driven",
	title       = "Data-driven transitions",
	icon        = "palette",
	description = "Change road widths and colors as buildings fade between palettes.",
	base        = Base_Standalone{},
}

@(private, require_results)
data_driven_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(DATA_DRIVEN_DEFAULT, &data_driven_vtable, allocator)
}

@(private = "file", rodata)
data_driven_vtable := Demo_VTable {
	ui   = data_driven_ui,
	open = data_driven_open,
}

// The values below are from `allocator`; free them with
// `serde_json.value_destroy`.

@(private = "file", require_results)
data_driven_road_color :: proc(self: ^Data_Driven, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	switch self.roads {
	case "class":
		return array(
			"match",
			array("get", "class"),
			array("motorway", "trunk"),
			"#e8590c",
			"primary",
			"#f59f00",
			"secondary",
			"#37b24d",
			"tertiary",
			"#1c7ed6",
			"minor",
			"#7048e8",
			"#adb5bd",
		)
	case "surface":
		return array("match", array("get", "surface"), "unpaved", "#a0522d", "paved", "#343a40", "#ced4da")
	case "brunnel":
		return array("match", array("get", "brunnel"), "bridge", "#d6336c", "tunnel", "#1098ad", "#ced4da")
	}
	return serde_json.value_from_str("#7c8796")
}

@(private = "file", require_results)
data_driven_road_width :: proc(self: ^Data_Driven, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	at :: proc(z12, z18: serde_json.Value) -> serde_json.Value {
		return array("interpolate", array("exponential", 1.5), array("zoom"), u64(12), z12, u64(18), z18)
	}
	context.allocator = allocator
	switch self.width {
	case "class":
		return at(
			array("match", array("get", "class"), array("motorway", "trunk", "primary"), u64(2), u64(1)),
			array(
				"match",
				array("get", "class"),
				array("motorway", "trunk", "primary"),
				u64(26),
				array("secondary", "tertiary"),
				u64(16),
				u64(5),
			),
		)
	case "minor":
		return at(
			array("match", array("get", "class"), array("minor", "service"), u64(2), 0.5),
			array("match", array("get", "class"), array("minor", "service"), u64(22), u64(4)),
		)
	}
	return at(u64(1), u64(8))
}

@(private = "file", require_results)
data_driven_building_color :: proc(self: ^Data_Driven, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	switch self.buildings {
	case "height":
		return array(
			"interpolate",
			array("linear"),
			array("coalesce", array("get", "render_height"), u64(0)),
			u64(0),
			"#fff3bf",
			u64(30),
			"#ffa94d",
			u64(100),
			"#e8590c",
			u64(300),
			"#862e9c",
		)
	case "colour":
		return array("to-color", array("coalesce", array("get", "colour"), "#d0d4db"), "#d0d4db")
	}
	return serde_json.value_from_str("#d0d4db")
}

@(private = "file", require_results)
data_driven_transition :: proc(self: ^Data_Driven, allocator := context.allocator) -> serde_json.Value {
	return serde_json.json_object({"duration", math.round(self.duration_ms)}, {"delay", u64(0)}, allocator = allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
data_driven_build_style_json :: proc(self: ^Data_Driven, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	style := object(
		{"version", u64(8)},
		{"name", "OpenFreeMap · Data-driven transitions"},
		{
			"sources",
			object({"openmaptiles", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})}),
		},
		{
			"layers",
			array(
				object({"id", "bg"}, {"type", "background"}, {"paint", object({"background-color", "#f4f5f7"})}),
				object(
					{"id", "water"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "water"},
					{"paint", object({"fill-color", "#cfe2f3"})},
				),
				object(
					{"id", "parks"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "park"},
					{"paint", object({"fill-color", "#dcecd8"})},
				),
				object(
					{"id", ROADS},
					{"type", "line"},
					{"source", "openmaptiles"},
					{"source-layer", "transportation"},
					{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
					{
						"paint",
						object(
							{"line-width", data_driven_road_width(self)},
							{"line-width-transition", data_driven_transition(self)},
							{"line-color", data_driven_road_color(self)},
							{"line-color-transition", data_driven_transition(self)},
						),
					},
				),
				object(
					{"id", BUILDINGS},
					{"type", "fill-extrusion"},
					{"source", "openmaptiles"},
					{"source-layer", "building"},
					{"minzoom", u64(14)},
					{
						"paint",
						object(
							{"fill-extrusion-color", data_driven_building_color(self)},
							{"fill-extrusion-color-transition", data_driven_transition(self)},
							{"fill-extrusion-height", array("coalesce", array("get", "render_height"), u64(0))},
							{"fill-extrusion-base", array("coalesce", array("get", "render_min_height"), u64(0))},
							{"fill-extrusion-opacity", 0.9},
						),
					},
				),
			),
		},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
data_driven_sync_transitions :: proc(self: ^Data_Driven, cx: ^Scene) {
	temp := context.temp_allocator
	transition := serde_json.to_string(data_driven_transition(self, temp), temp)
	scene_set_layer_property(cx, ROADS, "line-color-transition", transition)
	scene_set_layer_property(cx, ROADS, "line-width-transition", transition)
	scene_set_layer_property(cx, BUILDINGS, "fill-extrusion-color-transition", transition)
}

@(private = "file")
data_driven_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Data_Driven, "demo")
	scene_load_json(cx, data_driven_build_style_json(self, context.temp_allocator), false)
	scene_ease_to(cx, 40.7549, -73.9840, 15.5, 50.0, -29.0)
}

@(private = "file")
data_driven_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Data_Driven, "demo")
	temp := context.temp_allocator
	if cx := ui_choice(
		ui,
		"roads",
		"Road color",
		&self.roads,
		{{"plain", "Plain"}, {"class", "Class"}, {"surface", "Surface"}, {"brunnel", "Bridges"}},
	); cx != nil {
		color := data_driven_road_color(self, temp)
		scene_set_layer_property(cx, ROADS, "line-color", serde_json.to_string(color, temp))
	}
	if cx := ui_choice(
		ui,
		"width",
		"Road width",
		&self.width,
		{{"even", "Even"}, {"class", "Major roads"}, {"minor", "Side streets"}},
	); cx != nil {
		width := data_driven_road_width(self, temp)
		scene_set_layer_property(cx, ROADS, "line-width", serde_json.to_string(width, temp))
	}
	if cx := ui_choice(
		ui,
		"buildings",
		"Building color",
		&self.buildings,
		{{"plain", "Plain"}, {"height", "Height"}, {"colour", "OSM color"}},
	); cx != nil {
		color := data_driven_building_color(self, temp)
		scene_set_layer_property(cx, BUILDINGS, "fill-extrusion-color", serde_json.to_string(color, temp))
	}
	if v, cx := ui_slider_display(
		ui,
		"duration",
		"Transition",
		self.duration_ms,
		0.0,
		4000.0,
		100.0,
		fmt.tprintf("%s s", fixed_text(self.duration_ms / 1000.0, 1)),
	); cx != nil {
		self.duration_ms = v
		data_driven_sync_transitions(self, cx)
	}
	ui_stat(ui, "hint", "Try another color while the first change is still fading.")
}
