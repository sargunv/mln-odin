package mln_examples_common

// The night sky over a globe, with two independently seeded populations.

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private)
PANORAMA :: "milky-way"
@(private)
MASK :: "milky-way-density"

// Make it with `starfield_probe_default`; free it with
// `starfield_probe_destroy`.
@(private)
Starfield_Probe :: struct {
	probe:     Probe,
	gradient:  string, // Owned.
	angle:     f64,
	stop:      f64,
	photo:     f64,
	longitude: f64,
	latitude:  f64,
	roll:      f64,
	sampled:   bool,
	backdrop:  string, // Owned.
	density:   f64,
	size:      f64,
	twinkle:   f64,
	frozen:    bool,
	band:      f64,
	width:     f64,
	pole:      f64,
	allocator: runtime.Allocator,
}

@(private)
starfield_probe_destroy :: proc(self: ^Starfield_Probe) {
	delete(self.gradient, self.allocator)
	delete(self.backdrop, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `starfield_probe_destroy`.
@(private, require_results)
starfield_probe_default :: proc(allocator := context.allocator) -> Starfield_Probe {
	return {
		probe = {vtable = &starfield_probe_vtable},
		backdrop = strings.clone("midnight", allocator),
		gradient = strings.clone("none", allocator),
		angle = 15.0,
		stop = 0.65,
		photo = 0.65,
		longitude = 140.0,
		latitude = -13.0,
		roll = 25.0,
		sampled = true,
		density = 2600.0,
		size = 3.6,
		twinkle = 0.35,
		frozen = false,
		band = 20000.0,
		width = 4.0,
		pole = 100.0,
		allocator = allocator,
	}
}

// A constant.
@(private = "file", require_results)
starfield_probe_start_color :: proc(self: ^Starfield_Probe) -> string {
	switch self.gradient {
	case "linear":
		return "#1a4a77"
	case "radial":
		return "#16345e"
	}
	return starfield_probe_space_color(self)
}

// A constant.
@(private = "file", require_results)
starfield_probe_space_color :: proc(self: ^Starfield_Probe) -> string {
	switch self.backdrop {
	case "black":
		return "#000000"
	case "clear":
		return "transparent"
	}
	return "#07091e"
}

@(private = "file", require_results)
starfield_probe_center :: proc(self: ^Starfield_Probe) -> [2]f64 {
	return {self.longitude, self.latitude}
}

// A constant.
@(private = "file", require_results)
starfield_probe_distribution :: proc(self: ^Starfield_Probe) -> string {
	return "uniform" if self.sampled else "band"
}

// A constant.
@(private = "file", require_results)
starfield_probe_mask :: proc(self: ^Starfield_Probe) -> string {
	return MASK if self.sampled else ""
}

// The center as an array of longitude and latitude. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
starfield_probe_center_json :: proc(self: ^Starfield_Probe, allocator := context.allocator) -> serde_json.Value {
	center := starfield_probe_center(self)
	return serde_json.json_array(center.x, center.y, allocator = allocator)
}

@(private = "file", require_results)
starfield_probe_time :: proc(self: ^Starfield_Probe) -> f64 {
	return 0.0 if self.frozen else -1.0
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
starfield_probe_build_style_json :: proc(self: ^Starfield_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	style := object(
		{"version", u64(8)},
		{"name", "Night sky"},
		{"projection", object({"type", "globe"})},
		{"sky", object({"atmosphere-blend", 0.85}, {"sky-color", "#121839"}, {"horizon-color", "#98cafa"})},
		{"sources", object({"earth", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})})},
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
							{"star-time", starfield_probe_time(self)},
						),
					},
				),
				object(
					{"id", "milky-way"},
					{"type", "org.maplibre.mlnrs.plugin.starfield"},
					{
						"paint",
						object(
							{"star-distribution", starfield_probe_distribution(self)},
							{"star-density-image", starfield_probe_mask(self)},
							{"star-center", starfield_probe_center_json(self)},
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
							{"backdrop-color", starfield_probe_start_color(self)},
							{"backdrop-gradient", self.gradient},
							{"backdrop-gradient-color", starfield_probe_space_color(self)},
							{"backdrop-gradient-angle", self.angle},
							{"backdrop-gradient-stops", array(u64(0), self.stop)},
							{"backdrop-image", PANORAMA},
							{"backdrop-image-opacity", self.photo},
							{"backdrop-center", starfield_probe_center_json(self)},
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
			),
		},
	)
	return serde_json.to_string(style, allocator)
}

@(private = "file", rodata)
starfield_probe_vtable := Probe_VTable {
	meta = starfield_probe_meta,
	controls = starfield_probe_controls,
	on_style_loaded = starfield_probe_on_style_loaded,
	activate = starfield_probe_activate,
	on_control = starfield_probe_on_control,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Starfield_Probe, "probe")
		allocator := self.allocator
		starfield_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
starfield_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "starfield",
		title = "Night sky",
		icon = "orbit",
		description = "Spin the globe under the Milky Way or sample the photo to place stars.",
		needs_tap = false,
		owns_style = true,
	}
}

@(private = "file")
starfield_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Starfield_Probe, "probe")
	distributions := make([dynamic]Segment_Option, 0, 2, allocator)
	append(
		&distributions,
		segment_option_make("sampled", "From photo", allocator),
		segment_option_make("band", "Band", allocator),
	)
	controls := make([dynamic]Control, allocator)
	append(
		&controls,
		control_stat("credit", "Adapted from ESO/S. Brunier · CC BY 4.0", allocator),
		control_slider("photo", "Panorama opacity", self.photo, 0.0, 1.0, 0.05, "", allocator),
		control_segmented(
			"distribution",
			"Milky Way",
			"sampled" if self.sampled else "band",
			distributions[:],
			allocator,
		),
		control_slider("band", "Milky Way density", self.band, 0.0, 32000.0, 500.0, "", allocator),
	)
	if !self.sampled {
		append(
			&controls,
			control_slider("width", "Band width", self.width, 1.0, 30.0, 0.5, "°", allocator),
			control_slider("pole", "Band longitude", self.pole, -180.0, 180.0, 1.0, "°", allocator),
		)
	}
	backdrops := make([dynamic]Segment_Option, 0, 3, allocator)
	append(
		&backdrops,
		segment_option_make("midnight", "Midnight", allocator),
		segment_option_make("black", "Black", allocator),
		segment_option_make("clear", "Clear", allocator),
	)
	gradients := make([dynamic]Segment_Option, 0, 3, allocator)
	append(
		&gradients,
		segment_option_make("none", "Off", allocator),
		segment_option_make("linear", "Linear", allocator),
		segment_option_make("radial", "Radial", allocator),
	)
	append(
		&controls,
		control_slider("longitude", "Sky longitude", self.longitude, -180.0, 180.0, 1.0, "°", allocator),
		control_slider("latitude", "Sky latitude", self.latitude, -90.0, 90.0, 1.0, "°", allocator),
		control_slider("roll", "Sky roll", self.roll, -180.0, 180.0, 1.0, "°", allocator),
		control_segmented("backdrop", "Space color", self.backdrop, backdrops[:], allocator),
		control_segmented("gradient", "Gradient", self.gradient, gradients[:], allocator),
	)
	if self.gradient == "linear" {
		append(&controls, control_slider("angle", "Gradient angle", self.angle, 0.0, 360.0, 5.0, "°", allocator))
	}
	if self.gradient != "none" {
		append(&controls, control_slider("stop", "End stop", self.stop, 0.1, 1.0, 0.05, "", allocator))
	}
	append(
		&controls,
		control_slider("density", "Star density", self.density, 0.0, 10000.0, 100.0, "", allocator),
		control_slider("size", "Star size", self.size, 0.5, 6.0, 0.1, " px", allocator),
		control_slider("twinkle", "Twinkle", self.twinkle, 0.0, 1.0, 0.05, "", allocator),
		control_switch("frozen", "Freeze twinkle", self.frozen, allocator),
	)
	return controls[:]
}

@(private = "file")
starfield_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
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
		probe_cx_set_style_image(cx, image)
	}
}

@(private = "file")
starfield_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Starfield_Probe, "probe")
	snapshot := mln_engine.map_snapshot(cx.map_, context.temp_allocator)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	size := snapshot.view.extent.size
	zoom := support.max_num(libc.log2(f64(max(min(size.width, size.height), 1)) / 240.0), 0.0)
	probe_cx_emit(cx, Lab_Effect_Set_Projection{nil})
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json{json = starfield_probe_build_style_json(self, cx.effects.allocator), dark = true},
	)
	center: Maybe(mln_style.Lat_Lng)
	if lat_lng, err := mln_style.lat_lng_make(20.0, -20.0); err == nil {
		center = lat_lng
	}
	probe_cx_camera(
		cx,
		{mode = .Jump, camera = {center = center, zoom = zoom, pitch = 0.0, bearing = 0.0, roll = 0.0}},
	)
}

@(private = "file")
starfield_probe_restyle_backdrop :: proc(self: ^Starfield_Probe, map_: ^mln_engine.Map) -> (err: mln_style.Error) {
	edit := mln_engine.map_edit_loaded_style(map_) or_return
	set_json(edit.style, "space", "backdrop-gradient", self.gradient) or_return
	set_json(edit.style, "space", "backdrop-color", starfield_probe_start_color(self)) or_return
	return set_json(edit.style, "space", "backdrop-gradient-color", starfield_probe_space_color(self))
}

@(private = "file")
starfield_probe_restyle_distribution :: proc(self: ^Starfield_Probe, map_: ^mln_engine.Map) -> (err: mln_style.Error) {
	edit := mln_engine.map_edit_loaded_style(map_) or_return
	set_json(edit.style, "milky-way", "star-distribution", starfield_probe_distribution(self)) or_return
	return set_json(edit.style, "milky-way", "star-density-image", starfield_probe_mask(self))
}

@(private = "file")
restyle_sky :: proc(map_: ^mln_engine.Map, sky: Sky_Edit) -> (err: mln_style.Error) {
	edit := mln_engine.map_edit_loaded_style(map_) or_return
	set_json(edit.style, "space", fmt.tprintf("backdrop-%s", sky.key), sky.value) or_return
	return set_json(edit.style, "milky-way", fmt.tprintf("star-%s", sky.key), sky.value)
}

@(private = "file")
starfield_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Starfield_Probe, "probe")
	array :: serde_json.json_array
	temp := context.temp_allocator
	layer, property: string
	edited: serde_json.Value // In temp memory.
	switch v in value {
	case string:
		switch id {
		case "backdrop", "gradient":
			if id == "backdrop" {
				delete(self.backdrop, self.allocator)
				self.backdrop = strings.clone(v, self.allocator)
			} else {
				delete(self.gradient, self.allocator)
				self.gradient = strings.clone(v, self.allocator)
			}
			log_err(starfield_probe_restyle_backdrop(self, cx.map_))
		case "distribution":
			self.sampled = v == "sampled"
			log_err(starfield_probe_restyle_distribution(self, cx.map_))
		}
		return
	case bool:
		if id != "frozen" {
			return
		}
		self.frozen = v
		layer, property, edited = "stars", "star-time", starfield_probe_time(self)
	case f64:
		switch id {
		case "angle":
			self.angle = v
			layer, property, edited = "space", "backdrop-gradient-angle", v
		case "stop":
			self.stop = v
			layer, property, edited = "space", "backdrop-gradient-stops", array(u64(0), v, allocator = temp)
		case "photo":
			self.photo = v
			layer, property, edited = "space", "backdrop-image-opacity", v
		case "longitude", "latitude", "roll":
			edit: Sky_Edit
			switch id {
			case "roll":
				self.roll = v
				edit = {"roll", v}
			case "latitude":
				self.latitude = v
				edit = {"center", starfield_probe_center_json(self, temp)}
			case:
				self.longitude = v
				edit = {"center", starfield_probe_center_json(self, temp)}
			}
			log_err(restyle_sky(cx.map_, edit))
			return
		case "density":
			self.density = v
			layer, property, edited = "stars", "star-density", v
		case "size":
			self.size = v
			layer, property, edited = "stars", "star-size", v
		case "twinkle":
			self.twinkle = v
			layer, property, edited = "stars", "star-twinkle", v
		case "band":
			self.band = v
			layer, property, edited = "milky-way", "star-density", v
		case "width":
			self.width = v
			layer, property, edited = "milky-way", "star-band-width", v
		case "pole":
			self.pole = v
			layer, property, edited = "milky-way", "star-band-pole", array(v, u64(52), allocator = temp)
		case:
			return
		}
	case Control_Value_Trigger:
		return
	}
	probe_cx_set_layer_property(cx, layer, property, serde_json.to_string(edited, temp))
}

// What an edit of the sky's center or roll captures: the property's name after
// `backdrop-` and `star-`, and its value.
@(private = "file")
Sky_Edit :: struct {
	key:   string, // A constant.
	value: serde_json.Value, // Borrowed: valid for the edit.
}

// Sets the property `name` of the layer `layer` to `value`.
@(private = "file")
set_json :: proc(style: ^mln_style.Style, layer, name: string, value: serde_json.Value) -> mln_style.Error {
	json_ := serde_json.to_string(value, context.temp_allocator)
	return mln_style.style_set_layer_property_json(style, layer, name, json_)
}
