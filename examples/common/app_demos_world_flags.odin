package mln_examples_common

// Showcase: "World flags" (`plugins/vector_sprites`).
//
// Fetches Natural Earth's capitals, and the flag of each country when the map needs
// it: an SVG from jsDelivr (`lipis/flag-icons` or `HatScripts/circle-flags`), all
// drawn with one logical `size` and drawn again, sharp, as the icons grow with the
// zoom or the scale.

import "base:runtime"
import "core:fmt"
import mln_engine "mln:engine"
import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"

@(private)
FLAGS_LAYER :: "world-flags-capitals"
@(private = "file")
RECT_FLAGS_TEMPLATE :: "https://cdn.jsdelivr.net/gh/lipis/flag-icons@7.3.2/flags/4x3/{name}.svg"
@(private = "file")
CIRCLE_FLAGS_TEMPLATE :: "https://cdn.jsdelivr.net/gh/HatScripts/circle-flags@2.9.0/flags/{name}.svg"
@(private)
LOGICAL_SIZE_PX :: 36
@(private)
LABEL_TEXT_SIZE :: f64(11.0)

@(private = "file")
Flag_Style :: enum {
	Rectangular,
	Circular,
}

// The sprite collection of each style's flags.
@(private = "file", rodata)
flag_collections := [Flag_Style]string {
	.Rectangular = "flags-rect",
	.Circular    = "flags-circle",
}

// Half the height of each style's flags in logical pixels at `icon-size: 1`, to keep
// a capital's label clear of its flag at any scale.
@(private = "file", rodata)
flag_half_heights := [Flag_Style]f64 {
	.Rectangular = LOGICAL_SIZE_PX * 0.75 * 0.5,
	.Circular    = LOGICAL_SIZE_PX * 0.5,
}

@(private = "file")
Flag_Region :: struct {
	place:    Place_Item, // Constants.
	lat, lng: f64,
	zoom:     f64,
}

@(private = "file", rodata)
flag_regions := [?]Flag_Region {
	{{"europe", "Europe", "Vatican, Spain, Serbia & Croatia"}, 46.5, 10.5, 4.3},
	{{"central-america", "Central America", "Mexico, Guatemala, Belize & Costa Rica"}, 16.0, -92.5, 4.3},
	{{"south-america", "South America", "Brazil, Ecuador, Peru & Bolivia"}, -14.0, -65.0, 3.3},
	{{"asia", "South & East Asia", "Bhutan, Cambodia, Japan & Sri Lanka"}, 23.0, 105.0, 3.6},
	{{"world", "World", "Global view of all capitals"}, 22.0, 12.0, 1.7},
}

@(private)
World_Flags :: struct {
	demo:       Demo,
	style:      Flag_Style,
	zoom_scale: bool,
	scale:      f64,
	region:     int, // Of `flag_regions`.
}

@(private)
WORLD_FLAGS_DEFAULT :: World_Flags {
	zoom_scale = true,
	scale      = 1.0,
}

@(private)
WORLD_FLAGS_INFO :: Demo_Info {
	id          = "world-flags",
	title       = "World flags",
	icon        = "flag",
	description = "Vector country flags rasterized on demand at any scale.",
	base        = Base_Standalone{},
}

@(private, require_results)
world_flags_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(WORLD_FLAGS_DEFAULT, &world_flags_vtable, allocator)
}

@(private = "file", rodata)
world_flags_vtable := Demo_VTable {
	ui   = world_flags_ui,
	open = world_flags_open,
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
world_flags_icon_image :: proc(self: ^World_Flags, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	prefix := fmt.tprintf("%s:", flag_collections[self.style])
	country := array("case", array("==", array("get", "adm0_a3"), "KOS"), "xk", array("get", "iso_a2"))
	return array("concat", prefix, array("downcase", country))
}

// `size * factor + offset` for the icons' size: a number, or an expression of the
// zoom. Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
world_flags_scaled :: proc(
	self: ^World_Flags,
	factor, offset: f64,
	allocator := context.allocator,
) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	s := self.scale
	if !self.zoom_scale {
		return s * factor + offset
	}
	return array(
		"interpolate",
		array("linear"),
		array("zoom"),
		u64(1),
		0.55 * s * factor + offset,
		u64(5),
		1.35 * s * factor + offset,
		u64(9),
		3.0 * s * factor + offset,
	)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
world_flags_icon_size :: proc(self: ^World_Flags, allocator := context.allocator) -> serde_json.Value {
	return world_flags_scaled(self, 1.0, 0.0, allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
world_flags_text_radial_offset :: proc(self: ^World_Flags, allocator := context.allocator) -> serde_json.Value {
	return world_flags_scaled(self, flag_half_heights[self.style] / LABEL_TEXT_SIZE, 0.55, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
world_flags_build_style_json :: proc(self: ^World_Flags, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	collection :: proc(style: Flag_Style, template: string) -> serde_json.Value {
		return object(
			{"id", flag_collections[style]},
			{"org.maplibre.mlnrs:type", "svg"},
			{"url", template},
			{"org.maplibre.mlnrs:options", object({"size", u64(LOGICAL_SIZE_PX)})},
		)
	}
	layers := array(
		object({"id", "land"}, {"type", "background"}, {"paint", object({"background-color", "#263445"})}),
		object(
			{"id", "ice"},
			{"type", "fill"},
			{"source", "earth"},
			{"source-layer", "landcover"},
			{"filter", array("==", "class", "ice")},
			{"paint", object({"fill-color", "#384a5e"})},
		),
		object(
			{"id", "water"},
			{"type", "fill"},
			{"source", "earth"},
			{"source-layer", "water"},
			{"paint", object({"fill-color", "#1a2533"})},
		),
		object(
			{"id", "borders"},
			{"type", "line"},
			{"source", "earth"},
			{"source-layer", "boundary"},
			{"filter", array("all", array("==", "admin_level", u64(2)), array("!=", "maritime", u64(1)))},
			{"paint", object({"line-color", "#485b70"}, {"line-width", 0.9})},
		),
		object(
			{"id", FLAGS_LAYER},
			{"type", "symbol"},
			{"source", "capitals"},
			{
				"filter",
				array(
					"all",
					array("==", array("get", "adm0cap"), u64(1)),
					array(
						"any",
						array("!=", array("get", "iso_a2"), "-99"),
						array("==", array("get", "adm0_a3"), "KOS"),
					),
				),
			},
			{
				"layout",
				object(
					{"icon-image", world_flags_icon_image(self)},
					{"icon-size", world_flags_icon_size(self)},
					{"icon-padding", u64(3)},
					{"text-field", array("get", "name")},
					{"text-font", array("Noto Sans Regular")},
					{"text-size", LABEL_TEXT_SIZE},
					{"text-anchor", "top"},
					{"text-radial-offset", world_flags_text_radial_offset(self)},
					{"text-optional", true},
					{"symbol-sort-key", array("-", array("coalesce", array("get", "pop_max"), u64(0)))},
				),
			},
			{"paint", object({"text-color", "#eef2f6"}, {"text-halo-color", "#1a2533"}, {"text-halo-width", 1.3})},
		),
	)
	style := object(
		{"version", u64(8)},
		{"name", "World Flags"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{"sprite", array(collection(.Rectangular, RECT_FLAGS_TEMPLATE), collection(.Circular, CIRCLE_FLAGS_TEMPLATE))},
		{
			"sources",
			object(
				{"earth", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})},
				{"capitals", object({"type", "geojson"}, {"attribution", "Natural Earth"}, {"data", CITIES_URL})},
			),
		},
		{"layers", layers},
	)
	return serde_json.to_string(style, allocator)
}

// Takes ownership of `value`, which is in temp memory.
@(private = "file")
set_flags_property :: proc(cx: ^Scene, name: string, value: serde_json.Value) {
	scene_set_layer_property(cx, FLAGS_LAYER, name, serde_json.to_string(value, context.temp_allocator))
}

@(private = "file")
world_flags_sync_size :: proc(self: ^World_Flags, cx: ^Scene) {
	set_flags_property(cx, "icon-size", world_flags_icon_size(self, context.temp_allocator))
	set_flags_property(cx, "text-radial-offset", world_flags_text_radial_offset(self, context.temp_allocator))
}

@(private = "file")
world_flags_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, World_Flags, "demo")
	if cx := ui_select(
		ui,
		"style",
		"Flag style",
		&self.style,
		{{.Rectangular, "rect", "Rectangular"}, {.Circular, "circle", "Circular"}},
	); cx != nil {
		set_flags_property(cx, "icon-image", world_flags_icon_image(self, context.temp_allocator))
		set_flags_property(cx, "text-radial-offset", world_flags_text_radial_offset(self, context.temp_allocator))
	}
	if cx := ui_switch(ui, "zoom-scale", "Zoom scaling", &self.zoom_scale); cx != nil {
		world_flags_sync_size(self, cx)
	}
	if cx := ui_slider(ui, "scale", "Flag scale", &self.scale, 0.5, 4.0, 0.25, "×"); cx != nil {
		world_flags_sync_size(self, cx)
	}
	places: [len(flag_regions)]Place_Item
	for region, i in flag_regions {
		places[i] = region.place
	}
	active := flag_regions[self.region].place.id
	if id, cx := ui_places(ui, "region", "Regions", places[:], active); cx != nil {
		for region, i in flag_regions {
			if region.place.id == id {
				self.region = i
				world_flags_go_to_region(self, cx)
			}
		}
	}
	ui_stat(ui, "credit", "Natural Earth · flag-icons · circle-flags")
}

@(private = "file")
world_flags_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, World_Flags, "demo")
	scene_load_json(cx, world_flags_build_style_json(self, context.temp_allocator), false)
	world_flags_go_to_region(self, cx)
}

@(private = "file")
world_flags_go_to_region :: proc(self: ^World_Flags, cx: ^Scene) {
	region := &flag_regions[self.region]
	camera := mln_engine.Camera_Options {
		zoom    = region.zoom,
		bearing = 0.0,
		pitch   = 0.0,
		roll    = 0.0,
	}
	if center, err := mln_style.lat_lng_make(region.lat, region.lng); err == nil {
		camera.center = center
	}
	scene_camera(cx, {mode = .Jump, camera = camera})
}
