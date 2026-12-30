package mln_examples_common

// The night sky over a globe, with two independently seeded populations.

import "base:runtime"
import "core:math"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private)
PANORAMA :: "milky-way"
@(private)
MASK :: "milky-way-density"

@(private)
Starfield :: struct {
	demo:      Demo,
	orbits:    bool,
	gradient:  string, // A constant.
	angle:     f64,
	stop:      f64,
	photo:     f64,
	longitude: f64,
	latitude:  f64,
	roll:      f64,
	sampled:   bool,
	backdrop:  string, // A constant.
	density:   f64,
	size:      f64,
	twinkle:   f64,
	frozen:    bool,
	band:      f64,
	width:     f64,
	pole:      f64,
}

@(private)
STARFIELD_DEFAULT :: Starfield {
	orbits    = true,
	backdrop  = "midnight",
	gradient  = "none",
	angle     = 15.0,
	stop      = 0.65,
	photo     = 0.65,
	longitude = 140.0,
	latitude  = -13.0,
	roll      = 25.0,
	sampled   = true,
	density   = 2600.0,
	size      = 3.6,
	twinkle   = 0.35,
	band      = 20000.0,
	width     = 4.0,
	pole      = 100.0,
}

@(private)
STARFIELD_INFO :: Demo_Info {
	id          = "starfield",
	title       = "Night sky",
	icon        = "orbit",
	description = "Spin the globe beneath orbit paths and the Milky Way.",
	base        = Base_Standalone{},
}

@(private, require_results)
starfield_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(STARFIELD_DEFAULT, &starfield_vtable, allocator)
}

@(private = "file", rodata)
starfield_vtable := Demo_VTable {
	ui    = starfield_ui,
	open  = starfield_open,
	setup = starfield_setup,
}

// The GeoJSON feature of a circle inclined to the equator. It starts at the
// antimeridian so consecutive points stay in the same copy of the world. Returns
// memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
orbit :: proc(tilt, height: f64, color: string, allocator := context.allocator) -> serde_json.Value {
	object :: serde_json.json_object
	context.allocator = allocator
	sin_tilt, cos_tilt := support.sin_cos(math.to_radians(tilt))
	positions := make(serde_json.Array, 0, 121)
	for angle := -180; angle <= 180; angle += 3 {
		sin, cos := support.sin_cos(math.to_radians(f64(angle)))
		longitude := math.to_degrees(support.atan2(sin * cos_tilt, cos))
		latitude := math.to_degrees(support.asin(sin * sin_tilt))
		append(&positions, serde_json.json_array(longitude, latitude, height))
	}
	return object(
		{"type", "Feature"},
		{"properties", object({"color", color})},
		{"geometry", object({"type", "LineString"}, {"coordinates", positions})},
	)
}

// A constant.
@(private = "file", require_results)
starfield_orbits_visibility :: proc(self: ^Starfield) -> string {
	return "visible" if self.orbits else "none"
}

// A constant.
@(private = "file", require_results)
starfield_start_color :: proc(self: ^Starfield) -> string {
	return "#1a4a77" if self.gradient == "linear" else starfield_space_color(self)
}

// A constant.
@(private = "file", require_results)
starfield_space_color :: proc(self: ^Starfield) -> string {
	switch self.backdrop {
	case "black":
		return "#000000"
	case "clear":
		return "transparent"
	}
	return "#07091e"
}

@(private = "file", require_results)
starfield_center :: proc(self: ^Starfield) -> [2]f64 {
	return {self.longitude, self.latitude}
}

// A constant.
@(private = "file", require_results)
starfield_distribution :: proc(self: ^Starfield) -> string {
	return "uniform" if self.sampled else "band"
}

// A constant.
@(private = "file", require_results)
starfield_mask :: proc(self: ^Starfield) -> string {
	return MASK if self.sampled else ""
}

// The center as an array of longitude and latitude. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
starfield_center_json :: proc(self: ^Starfield, allocator := context.allocator) -> serde_json.Value {
	center := starfield_center(self)
	return serde_json.json_array(center.x, center.y, allocator = allocator)
}

@(private = "file", require_results)
starfield_time :: proc(self: ^Starfield) -> f64 {
	return 0.0 if self.frozen else -1.0
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
starfield_build_style_json :: proc(self: ^Starfield, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	style := object(
		{"version", u64(8)},
		{"name", "Night sky"},
		{"projection", object({"type", "globe"})},
		{"light", object({"anchor", "viewport"}, {"position", array(1.5, u64(330), u64(150))})},
		{
			"sky",
			object(
				{"atmosphere-blend", 0.25},
				{"org.maplibre.mlnrs:atmosphere-rim-blend", 1.0},
				{"org.maplibre.mlnrs:atmosphere-halo-color", "rgba(72, 148, 255, 0.55)"},
				{"org.maplibre.mlnrs:atmosphere-halo-size", 0.12},
				{"sky-color", "#121839"},
				{"horizon-color", "#98cafa"},
			),
		},
		{
			"sources",
			object(
				{"earth", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})},
				{
					"orbits",
					object(
						{"type", "geojson"},
						{"heightMode", "absolute"},
						{
							"data",
							object(
								{"type", "FeatureCollection"},
								{
									"features",
									array(orbit(52.0, 1_200_000.0, "#ffc05b"), orbit(-32.0, 2_400_000.0, "#69f5ea")),
								},
							),
						},
					),
				},
			),
		},
		{
			"layers",
			array(
				object(
					{"id", "stars"},
					{"type", "org.maplibre.mlnrs.plugin.starfield"},
					{
						"paint",
						object(
							{"star-color", "#fff5e3"},
							{"star-density", self.density},
							{"star-seed", u64(42)},
							{"star-size", self.size},
							{"star-size-variation", 0.65},
							{"star-brightness-variation", 0.7},
							{"star-twinkle", self.twinkle},
							{"star-twinkle-speed", 0.65},
							{"star-time", starfield_time(self)},
						),
					},
				),
				object(
					{"id", "milky-way"},
					{"type", "org.maplibre.mlnrs.plugin.starfield"},
					{
						"paint",
						object(
							{"star-distribution", starfield_distribution(self)},
							{"star-density-image", starfield_mask(self)},
							{"star-center", starfield_center_json(self)},
							{"star-roll", self.roll},
							{"star-band-pole", array(self.pole, u64(52))},
							{"star-band-width", self.width},
							{"star-density", self.band},
							{"star-color", "#afcaff"},
							{"star-opacity", 0.9},
							{"star-size", 2.45},
							{"star-size-variation", 0.55},
							{"star-brightness-variation", 0.6},
							{"star-seed", u64(17)},
						),
					},
				),
				object(
					{"id", "space"},
					{"type", "org.maplibre.mlnrs.plugin.backdrop"},
					{
						"paint",
						object(
							{"backdrop-color", starfield_start_color(self)},
							{"backdrop-gradient", self.gradient},
							{"backdrop-gradient-color", starfield_space_color(self)},
							{"backdrop-gradient-angle", self.angle},
							{"backdrop-gradient-stops", array(u64(0), self.stop)},
							{"backdrop-image", PANORAMA},
							{"backdrop-image-opacity", self.photo},
							{"backdrop-center", starfield_center_json(self)},
							{"backdrop-roll", self.roll},
						),
					},
				),
				object({"id", "land"}, {"type", "background"}, {"paint", object({"background-color", "#397b85"})}),
				object(
					{"id", "water"},
					{"type", "fill"},
					{"source", "earth"},
					{"source-layer", "water"},
					{"paint", object({"fill-color", "#102f54"})},
				),
				object(
					{"id", "borders"},
					{"type", "line"},
					{"source", "earth"},
					{"source-layer", "boundary"},
					{"filter", array("==", "admin_level", u64(2))},
					{"paint", object({"line-color", "#92e1df"}, {"line-opacity", 0.5}, {"line-width", 0.7})},
				),
				object(
					{"id", "orbits"},
					{"type", "line"},
					{"source", "orbits"},
					{
						"layout",
						object(
							{"visibility", starfield_orbits_visibility(self)},
							{"org.maplibre.mlnrs:line-pitch-alignment", "viewport"},
						),
					},
					{"paint", object({"line-color", array("get", "color")}, {"line-width", 2.5})},
				),
			),
		},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file")
starfield_sync_backdrop :: proc(self: ^Starfield, cx: ^Scene) {
	scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Starfield) -> mln_style.Error {
		set_json(style, "space", "backdrop-gradient", self.gradient) or_return
		set_json(style, "space", "backdrop-color", starfield_start_color(self)) or_return
		return set_json(style, "space", "backdrop-gradient-color", starfield_space_color(self))
	})
}

@(private = "file")
starfield_sync_orientation :: proc(self: ^Starfield, cx: ^Scene) {
	scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Starfield) -> mln_style.Error {
		set_json(style, "space", "backdrop-roll", self.roll) or_return
		return set_json(style, "milky-way", "star-roll", self.roll)
	})
	scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Starfield) -> mln_style.Error {
		center := starfield_center_json(self, context.temp_allocator)
		set_json(style, "space", "backdrop-center", center) or_return
		return set_json(style, "milky-way", "star-center", center)
	})
}

// Sets `property` of the layer `layer` to `value`.
@(private = "file")
starfield_set :: proc(cx: ^Scene, layer, property: string, value: serde_json.Value) {
	scene_set_layer_property(cx, layer, property, serde_json.to_string(value, context.temp_allocator))
}

@(private = "file")
starfield_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Starfield, "demo")
	array :: serde_json.json_array
	temp := context.temp_allocator

	if cx := ui_switch(ui, "orbits", "Orbits at 1,200 and 2,400 km", &self.orbits); cx != nil {
		starfield_set(cx, "orbits", "visibility", starfield_orbits_visibility(self))
	}
	ui_stat(ui, "credit", "Adapted from ESO/S. Brunier · CC BY 4.0")
	if cx := ui_slider(ui, "photo", "Panorama opacity", &self.photo, 0.0, 1.0, 0.05, ""); cx != nil {
		starfield_set(cx, "space", "backdrop-image-opacity", self.photo)
	}
	if cx := ui_select(
		ui,
		"distribution",
		"Milky Way",
		&self.sampled,
		{{true, "sampled", "From photo"}, {false, "band", "Band"}},
	); cx != nil {
		scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Starfield) -> mln_style.Error {
			set_json(style, "milky-way", "star-distribution", starfield_distribution(self)) or_return
			return set_json(style, "milky-way", "star-density-image", starfield_mask(self))
		})
	}
	if cx := ui_slider(ui, "band", "Milky Way density", &self.band, 0.0, 32000.0, 500.0, ""); cx != nil {
		starfield_set(cx, "milky-way", "star-density", self.band)
	}

	if !self.sampled {
		if cx := ui_slider(ui, "width", "Band width", &self.width, 1.0, 30.0, 0.5, "°"); cx != nil {
			starfield_set(cx, "milky-way", "star-band-width", self.width)
		}
		if cx := ui_slider(ui, "pole", "Band longitude", &self.pole, -180.0, 180.0, 1.0, "°"); cx != nil {
			starfield_set(cx, "milky-way", "star-band-pole", array(self.pole, u64(52), allocator = temp))
		}
	}

	if cx := ui_slider(ui, "longitude", "Sky longitude", &self.longitude, -180.0, 180.0, 1.0, "°"); cx != nil {
		starfield_sync_orientation(self, cx)
	}
	if cx := ui_slider(ui, "latitude", "Sky latitude", &self.latitude, -90.0, 90.0, 1.0, "°"); cx != nil {
		starfield_sync_orientation(self, cx)
	}
	if cx := ui_slider(ui, "roll", "Sky roll", &self.roll, -180.0, 180.0, 1.0, "°"); cx != nil {
		starfield_sync_orientation(self, cx)
	}
	if cx := ui_choice(
		ui,
		"backdrop",
		"Space color",
		&self.backdrop,
		{{"midnight", "Midnight"}, {"black", "Black"}, {"clear", "Clear"}},
	); cx != nil {
		starfield_sync_backdrop(self, cx)
	}
	if cx := ui_choice(ui, "gradient", "Gradient", &self.gradient, {{"none", "Off"}, {"linear", "Linear"}});
	   cx != nil {
		starfield_sync_backdrop(self, cx)
	}

	if self.gradient != "none" {
		if cx := ui_slider(ui, "angle", "Gradient angle", &self.angle, 0.0, 360.0, 5.0, "°"); cx != nil {
			starfield_set(cx, "space", "backdrop-gradient-angle", self.angle)
		}
		if cx := ui_slider(ui, "stop", "End stop", &self.stop, 0.1, 1.0, 0.05, ""); cx != nil {
			starfield_set(cx, "space", "backdrop-gradient-stops", array(u64(0), self.stop, allocator = temp))
		}
	}

	if cx := ui_slider(ui, "density", "Star density", &self.density, 0.0, 10000.0, 100.0, ""); cx != nil {
		starfield_set(cx, "stars", "star-density", self.density)
	}
	if cx := ui_slider(ui, "size", "Star size", &self.size, 0.5, 6.0, 0.1, " px"); cx != nil {
		starfield_set(cx, "stars", "star-size", self.size)
	}
	if cx := ui_slider(ui, "twinkle", "Twinkle", &self.twinkle, 0.0, 1.0, 0.05, ""); cx != nil {
		starfield_set(cx, "stars", "star-twinkle", self.twinkle)
	}
	if cx := ui_switch(ui, "frozen", "Freeze twinkle", &self.frozen); cx != nil {
		starfield_set(cx, "stars", "star-time", starfield_time(self))
	}
}

@(private = "file")
starfield_setup :: proc(self: ^Demo, cx: ^Scene) {
	Asset :: struct {
		id:    string,
		bytes: []u8,
	}
	assets := [2]Asset {
		{PANORAMA, #load("../../upstream/examples/common/assets/starfield/milky-way.webp")},
		{MASK, #load("../../upstream/examples/common/assets/starfield/density.png")},
	}
	// The images are the style's from here on.
	allocator := cx.map_.style.style.allocator
	for asset in assets {
		image: mln_style.Style_Image
		bitmap, err := mln_engine.decode_image(asset.bytes, allocator)
		if err == nil {
			image, err = mln_style.style_image_make(
				strings.clone(asset.id, allocator),
				bitmap,
				1.0,
				false,
				make(mln_style.Image_Stretches, allocator),
				make(mln_style.Image_Stretches, allocator),
				nil,
				nil,
				nil,
				allocator,
			)
		}
		if err != nil {
			log_err(err)
			continue
		}
		// Switching back from the band or zero opacity needs the image again.
		image.keep_unused = true
		scene_set_style_image(cx, image)
	}
}

@(private = "file")
starfield_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Starfield, "demo")
	snapshot := mln_engine.map_snapshot(cx.map_, context.temp_allocator)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	size := snapshot.view.extent.size
	zoom := support.max_num(support.log2(f64(max(min(size.width, size.height), 1)) / 240.0), 0.0)
	scene_emit(cx, Host_Request_Set_Projection{nil})
	scene_load_json(cx, starfield_build_style_json(self, context.temp_allocator), true)
	center: Maybe(mln_style.Lat_Lng)
	if lat_lng, err := mln_style.lat_lng_make(20.0, -20.0); err == nil {
		center = lat_lng
	}
	scene_camera(cx, {mode = .Jump, camera = {center = center, zoom = zoom, pitch = 0.0, bearing = 0.0, roll = 0.0}})
}

// Sets the property `name` of the layer `layer` to `value`.
@(private = "file")
set_json :: proc(style: ^mln_style.Style, layer, name: string, value: serde_json.Value) -> mln_style.Error {
	json_ := serde_json.to_string(value, context.temp_allocator)
	return mln_style.style_set_layer_property_json(style, layer, name, json_)
}
