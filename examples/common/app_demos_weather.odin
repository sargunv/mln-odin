package mln_examples_common

// Showcase: "Weather" (`mln:plugins/particles`).
//
// GPU-instanced volumetric particles overlaid directly on whichever style,
// 3D terrain, or projection the user currently has loaded: rain streaks,
// fluttering snow, glowing embers, and spinning autumn leaves using a
// procedural SDF style image.
//
// Embers stack three layers that share particle positions: a `multiply` soot
// halo, then a soft `plus-lighter` glow and a small hot core. Light only adds,
// so on a light map the glow and core alone would wash out to white; the soot
// darkens the map under each ember so the light has somewhere to go. On a dark
// map the soot barely changes anything and the embers glow as pure light.
//
// Every preset keeps its own layers in the style, and only the selected
// preset's are opaque. Switching effects crossfades their `particle-opacity`,
// so one effect fades out as the next fades in rather than morphing into it.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_particles "mln:plugins/particles"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
LEAF_IMAGE_ID :: "app-weather-leaf"
@(private = "file")
FROZEN_TIME_S :: f64(12.5)
// How long switching effects takes to fade one out and the next in.
@(private = "file")
FADE_MS :: u32(600)

// How one layer of a preset draws its particles. Every pass leaves
// `particle-seed` at its default, so a preset's layers place the same
// particles at the same positions. Its strings are constants.
@(private = "file")
Pass :: struct {
	id:          string,
	color:       string,
	opacity:     f64,
	layer_blend: string,
	size:        f64,
	blur:        f64,
}

// Its strings are constants.
@(private = "file")
Preset_Spec :: struct {
	effect:                string,
	// The preset's layers, bottom to top.
	passes:                []Pass, // Borrowed: static.
	image:                 string,
	base_elevation:        f64,
	wind_elevation_shift:  f64,
	spread:                f64,
	base_speed:            f64,
	wind_speed_boost:      f64,
	stretch:               f64,
	base_turbulence:       f64,
	wind_turbulence_boost: f64,
	spin:                  f64,
}

@(private = "file")
RAIN :: Preset_Spec {
	effect                = "rain",
	passes                = []Pass {
		{
			id = "app-weather-rain",
			color = "rgba(195, 222, 255, 0.72)",
			opacity = 1.0,
			layer_blend = "normal",
			size = 2.2,
			blur = 0.25,
		},
	},
	image                 = "",
	base_elevation        = -86.0,
	wind_elevation_shift  = 28.0,
	spread                = 5.0,
	base_speed            = 480.0,
	wind_speed_boost      = 260.0,
	stretch               = 0.048,
	base_turbulence       = 4.0,
	wind_turbulence_boost = 16.0,
	spin                  = 0.0,
}

@(private = "file")
SNOW :: Preset_Spec {
	effect                = "snow",
	passes                = []Pass {
		{
			id = "app-weather-snow",
			color = "rgba(248, 252, 255, 0.92)",
			opacity = 1.0,
			layer_blend = "normal",
			size = 5.5,
			blur = 0.65,
		},
	},
	image                 = "",
	base_elevation        = -84.0,
	wind_elevation_shift  = 42.0,
	spread                = 18.0,
	base_speed            = 52.0,
	wind_speed_boost      = 75.0,
	stretch               = 0.0,
	base_turbulence       = 22.0,
	wind_turbulence_boost = 44.0,
	spin                  = 75.0,
}

@(private = "file")
EMBERS :: Preset_Spec {
	effect                = "embers",
	passes                = []Pass {
		// A `particle-blur` of 1 fades from the center out, so the soot and
		// glow have no solid disc or hard rim.
		{
			id = "app-weather-embers-soot",
			color = "#5a200c",
			opacity = 0.55,
			layer_blend = "multiply",
			size = 12.0,
			blur = 1.0,
		},
		{
			id = "app-weather-embers-glow",
			color = "#ff4a0a",
			opacity = 0.5,
			layer_blend = "plus-lighter",
			size = 9.0,
			blur = 1.0,
		},
		{
			id = "app-weather-embers-core",
			color = "#ffd48a",
			opacity = 1.0,
			layer_blend = "plus-lighter",
			size = 2.5,
			blur = 0.6,
		},
	},
	image                 = "",
	base_elevation        = 72.0,
	wind_elevation_shift  = -36.0,
	spread                = 24.0,
	base_speed            = 90.0,
	wind_speed_boost      = 120.0,
	stretch               = 0.016,
	base_turbulence       = 28.0,
	wind_turbulence_boost = 52.0,
	spin                  = 0.0,
}

@(private = "file")
LEAVES :: Preset_Spec {
	effect                = "leaves",
	passes                = []Pass {
		{
			id = "app-weather-leaves",
			color = "#e06a2b",
			opacity = 0.92,
			layer_blend = "normal",
			size = 14.0,
			blur = 0.0,
		},
	},
	image                 = LEAF_IMAGE_ID,
	base_elevation        = -70.0,
	wind_elevation_shift  = 42.0,
	spread                = 24.0,
	base_speed            = 65.0,
	wind_speed_boost      = 95.0,
	stretch               = 0.0,
	base_turbulence       = 30.0,
	wind_turbulence_boost = 60.0,
	spin                  = 135.0,
}

// Every preset, in the order their layers stack.
@(private = "file", rodata)
presets := [4]Preset_Spec{RAIN, SNOW, EMBERS, LEAVES}

// The cursor of `layer_ids`.
@(private = "file")
Layer_Ids_Iter :: struct {
	// The next id's preset, and its pass in it.
	preset: int,
	pass:   int,
}

// The next id, a constant.
@(private = "file")
layer_ids_next :: proc(it: ^Layer_Ids_Iter) -> (id: string, ok: bool) {
	for it.preset < len(presets) {
		passes := presets[it.preset].passes
		if it.pass < len(passes) {
			id = passes[it.pass].id
			it.pass += 1
			return id, true
		}
		it.preset += 1
		it.pass = 0
	}
	return "", false
}

// Generates a crisp 32×32 analytical SDF silhouette of a pointed leaf with a
// short stem, using MapLibre's `0.75` SDF contour convention.
//
// Returns memory from `allocator`; free it with
// `mln_style.style_image_destroy`.
@(private = "file", require_results)
leaf_sdf_image :: proc(allocator := context.allocator) -> mln_style.Style_Image {
	DIM :: 32
	half := f32(DIM) * 0.5
	data := make([dynamic]u8, 0, DIM * DIM * 4, allocator)
	for y in 0 ..< DIM {
		v := (f32(y) + 0.5) / half - 1.0
		v_body := v + 0.08
		stem_dy := v - support.clamp_nan(v, 0.56, 0.84)
		for x in 0 ..< DIM {
			u := (f32(x) + 0.5) / half - 1.0
			// Pointed leaf body: intersection of two symmetric circles.
			d_body := support.max_num(support.hypot(u - 0.48, v_body) - 0.84, support.hypot(u + 0.48, v_body) - 0.84)
			d_stem := support.hypot(u, stem_dy) - 0.055
			dist_px := support.min_num(d_body, d_stem) * half
			alpha := support.clamp_nan(0.75 - dist_px / 6.0, 0.0, 1.0)
			a := support.saturating_cast(u8, math.round(alpha * 255.0))
			append(&data, a, a, a, a)
		}
	}
	bitmap := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {DIM, DIM},
		data = data,
	}
	image, err := mln_style.style_image_make(
		strings.clone(LEAF_IMAGE_ID, allocator),
		bitmap,
		2.0,
		true,
		make(mln_style.Image_Stretches, allocator),
		make(mln_style.Image_Stretches, allocator),
		nil,
		nil,
		nil,
		allocator,
	)
	assert(err == nil, "leaf SDF image dimensions and ratio are valid")
	return image
}

@(private)
Weather :: struct {
	demo:      Demo,
	effect:    string, // A constant.
	intensity: f64,
	wind_dir:  f64,
	wind:      f64,
	frozen:    bool,
}

@(private)
WEATHER_DEFAULT :: Weather {
	effect    = "rain",
	intensity = 12.0,
	wind_dir  = 135.0,
	wind      = 35.0,
	frozen    = false,
}

@(private)
WEATHER_INFO :: Demo_Info {
	id          = "weather",
	title       = "Weather",
	icon        = "cloud-rain",
	description = "Rain, snow, embers, and falling leaves over any map.",
	base        = Base_Current{},
}

@(private, require_results)
weather_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(WEATHER_DEFAULT, &weather_vtable, allocator)
}

@(private = "file", require_results)
weather_wind_factor :: proc(self: ^Weather) -> f64 {
	return support.clamp_nan(self.wind / 100.0, 0.0, 1.0)
}

@(private = "file", require_results)
weather_elevation :: proc(self: ^Weather, s: ^Preset_Spec) -> f64 {
	return support.clamp_nan(s.base_elevation + s.wind_elevation_shift * weather_wind_factor(self), -90.0, 90.0)
}

@(private = "file", require_results)
weather_speed :: proc(self: ^Weather, s: ^Preset_Spec) -> f64 {
	return s.base_speed + s.wind_speed_boost * weather_wind_factor(self)
}

@(private = "file", require_results)
weather_turbulence :: proc(self: ^Weather, s: ^Preset_Spec) -> f64 {
	return s.base_turbulence + s.wind_turbulence_boost * weather_wind_factor(self)
}

// The opacity `pass` of `preset` draws at: its own while `preset` is the
// selected effect, otherwise `0`, which also stops its draws.
@(private = "file", require_results)
weather_opacity :: proc(self: ^Weather, preset: ^Preset_Spec, pass: ^Pass) -> f64 {
	return pass.opacity if preset.effect == self.effect else 0.0
}

@(private = "file", require_results)
weather_time_value :: proc(self: ^Weather) -> f64 {
	return FROZEN_TIME_S if self.frozen else -1.0
}

// Every preset's layers, bottom to top. The list and each string are from
// `allocator`, and the caller's to delete.
@(private, require_results)
weather_layers_json :: proc(self: ^Weather, allocator := context.allocator) -> []string {
	layers := make([dynamic]string, allocator)
	for &s in presets {
		for &pass in s.passes {
			append(&layers, weather_layer_json(self, &s, &pass, allocator))
		}
	}
	return layers[:]
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
weather_layer_json :: proc(self: ^Weather, s: ^Preset_Spec, pass: ^Pass, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", pass.id},
		{"type", mln_particles.LAYER_TYPE},
		{
			"paint",
			object(
				{"particle-density", self.intensity},
				{"particle-color", pass.color},
				{"particle-opacity", weather_opacity(self, s, pass)},
				{"particle-opacity-transition", object({"duration", u64(FADE_MS)}, {"delay", u64(0)})},
				{"particle-layer-blend", pass.layer_blend},
				{"particle-size", pass.size},
				{"particle-blur", pass.blur},
				{"particle-image", s.image},
				{"particle-direction", self.wind_dir},
				{"particle-elevation", weather_elevation(self, s)},
				{"particle-spread", s.spread},
				{"particle-speed", weather_speed(self, s)},
				{"particle-stretch", s.stretch},
				{"particle-turbulence", weather_turbulence(self, s)},
				{"particle-spin", s.spin},
				{"particle-time", weather_time_value(self)},
			),
		},
	)
	return serde_json.to_string(layer, allocator)
}

@(private = "file")
weather_attach :: proc(self: ^Weather, cx: ^Scene) {
	scene_set_style_image(cx, leaf_sdf_image(cx.map_.style.style.allocator))
	weather_remove_layers(cx)
	for json_ in weather_layers_json(self, context.temp_allocator) {
		scene_add_layer_json(cx, json_, nil)
	}
}

@(private = "file")
weather_remove_layers :: proc(cx: ^Scene) {
	ids: Layer_Ids_Iter
	for id in layer_ids_next(&ids) {
		scene_remove_layer(cx, id)
	}
}

// Sets a property to the same value on every preset's layers, so a hidden
// preset is current when it fades in.
@(private = "file")
weather_set_all :: proc(cx: ^Scene, property, value_json: string) {
	ids: Layer_Ids_Iter
	for id in layer_ids_next(&ids) {
		scene_set_layer_property(cx, id, property, value_json)
	}
}

// Sets a property to a per-preset value on each preset's layers.
@(private = "file")
weather_set_each :: proc(
	self: ^Weather,
	cx: ^Scene,
	property: string,
	value: proc(self: ^Weather, preset: ^Preset_Spec) -> f64,
) {
	for &preset in presets {
		value_json := fixed_text(value(self, &preset), 1)
		for pass in preset.passes {
			scene_set_layer_property(cx, pass.id, property, value_json)
		}
	}
}

// Fades the selected preset's layers in and every other preset's out.
@(private = "file")
weather_show_selected :: proc(self: ^Weather, cx: ^Scene) {
	for &preset in presets {
		for &pass in preset.passes {
			scene_set_layer_property(
				cx,
				pass.id,
				"particle-opacity",
				fixed_text(weather_opacity(self, &preset, &pass), 2),
			)
		}
	}
}

@(private = "file", rodata)
weather_vtable := Demo_VTable {
	ui    = weather_ui,
	setup = weather_setup,
	close = weather_close,
}

@(private = "file")
weather_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Weather, "demo")
	intensity_display := "Off"
	if !(self.intensity <= 0.0) {
		intensity_display = fmt.tprintf("%d", support.saturating_cast(u32, math.round(self.intensity)))
	}
	if cx := ui_choice(
		ui,
		"effect",
		"Effect",
		&self.effect,
		{{"rain", "Rain"}, {"snow", "Snow"}, {"embers", "Embers"}, {"leaves", "Leaves"}},
	); cx != nil {
		weather_show_selected(self, cx)
	}
	if intensity, cx := ui_slider_display(
		ui,
		"intensity",
		"Intensity",
		self.intensity,
		0.0,
		24.0,
		1.0,
		intensity_display,
	); cx != nil {
		self.intensity = intensity
		weather_set_all(cx, "particle-density", fixed_text(self.intensity, 2))
	}
	if cx := ui_slider(ui, "wind_dir", "Wind direction", &self.wind_dir, 0.0, 360.0, 5.0, "°"); cx != nil {
		weather_set_all(cx, "particle-direction", fixed_text(self.wind_dir, 1))
	}
	if cx := ui_slider(ui, "wind", "Wind", &self.wind, 0.0, 100.0, 5.0, "%"); cx != nil {
		weather_set_each(self, cx, "particle-elevation", weather_elevation)
		weather_set_each(self, cx, "particle-speed", weather_speed)
		weather_set_each(self, cx, "particle-turbulence", weather_turbulence)
	}
	if cx := ui_switch(ui, "frozen", "Freeze in mid-air", &self.frozen); cx != nil {
		weather_set_all(cx, "particle-time", fixed_text(weather_time_value(self), 1))
	}
	ui_stat(ui, "hint", "Works over any map style, 3D terrain, or globe")
}

@(private = "file")
weather_setup :: proc(self: ^Demo, cx: ^Scene) {
	weather_attach(container_of(self, Weather, "demo"), cx)
}

@(private = "file")
weather_close :: proc(self: ^Demo, cx: ^Scene) {
	weather_remove_layers(cx)
	scene_remove_style_image(cx, LEAF_IMAGE_ID)
}
