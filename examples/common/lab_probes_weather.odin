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
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_particles "mln:plugins/particles"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
LEAF_IMAGE_ID :: "lab-weather-leaf"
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
			id = "lab-weather-rain",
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
			id = "lab-weather-snow",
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
			id = "lab-weather-embers-soot",
			color = "#5a200c",
			opacity = 0.55,
			layer_blend = "multiply",
			size = 12.0,
			blur = 1.0,
		},
		{
			id = "lab-weather-embers-glow",
			color = "#ff4a0a",
			opacity = 0.5,
			layer_blend = "plus-lighter",
			size = 9.0,
			blur = 1.0,
		},
		{
			id = "lab-weather-embers-core",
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
			id = "lab-weather-leaves",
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
			d_body := support.max_num(libc.hypotf(u - 0.48, v_body) - 0.84, libc.hypotf(u + 0.48, v_body) - 0.84)
			d_stem := libc.hypotf(u, stem_dy) - 0.055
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

// Make it with `weather_probe_default`; free it with `weather_probe_destroy`.
@(private)
Weather_Probe :: struct {
	probe:     Probe,
	effect:    string, // Owned.
	intensity: f64,
	wind_dir:  f64,
	wind:      f64,
	frozen:    bool,
	allocator: runtime.Allocator,
}

@(private)
weather_probe_destroy :: proc(self: ^Weather_Probe) {
	delete(self.effect, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `weather_probe_destroy`.
@(private, require_results)
weather_probe_default :: proc(allocator := context.allocator) -> Weather_Probe {
	return {
		probe = {vtable = &weather_probe_vtable},
		effect = strings.clone("rain", allocator),
		intensity = 12.0,
		wind_dir = 135.0,
		wind = 35.0,
		frozen = false,
		allocator = allocator,
	}
}

@(private = "file", require_results)
weather_probe_wind_factor :: proc(self: ^Weather_Probe) -> f64 {
	return support.clamp_nan(self.wind / 100.0, 0.0, 1.0)
}

@(private = "file", require_results)
weather_probe_elevation :: proc(self: ^Weather_Probe, s: ^Preset_Spec) -> f64 {
	return support.clamp_nan(s.base_elevation + s.wind_elevation_shift * weather_probe_wind_factor(self), -90.0, 90.0)
}

@(private = "file", require_results)
weather_probe_speed :: proc(self: ^Weather_Probe, s: ^Preset_Spec) -> f64 {
	return s.base_speed + s.wind_speed_boost * weather_probe_wind_factor(self)
}

@(private = "file", require_results)
weather_probe_turbulence :: proc(self: ^Weather_Probe, s: ^Preset_Spec) -> f64 {
	return s.base_turbulence + s.wind_turbulence_boost * weather_probe_wind_factor(self)
}

// The opacity `pass` of `preset` draws at: its own while `preset` is the
// selected effect, otherwise `0`, which also stops its draws.
@(private = "file", require_results)
weather_probe_opacity :: proc(self: ^Weather_Probe, preset: ^Preset_Spec, pass: ^Pass) -> f64 {
	return pass.opacity if preset.effect == self.effect else 0.0
}

@(private = "file", require_results)
weather_probe_time_value :: proc(self: ^Weather_Probe) -> f64 {
	return FROZEN_TIME_S if self.frozen else -1.0
}

// Every preset's layers, bottom to top. The list and each string are from
// `allocator`, and the caller's to delete.
@(private, require_results)
weather_probe_layers_json :: proc(self: ^Weather_Probe, allocator := context.allocator) -> []string {
	layers := make([dynamic]string, allocator)
	for &s in presets {
		for &pass in s.passes {
			append(&layers, weather_probe_layer_json(self, &s, &pass, allocator))
		}
	}
	return layers[:]
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
weather_probe_layer_json :: proc(
	self: ^Weather_Probe,
	s: ^Preset_Spec,
	pass: ^Pass,
	allocator := context.allocator,
) -> string {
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
				{"particle-opacity", weather_probe_opacity(self, s, pass)},
				{"particle-opacity-transition", object({"duration", u64(FADE_MS)}, {"delay", u64(0)})},
				{"particle-layer-blend", pass.layer_blend},
				{"particle-size", pass.size},
				{"particle-blur", pass.blur},
				{"particle-image", s.image},
				{"particle-direction", self.wind_dir},
				{"particle-elevation", weather_probe_elevation(self, s)},
				{"particle-spread", s.spread},
				{"particle-speed", weather_probe_speed(self, s)},
				{"particle-stretch", s.stretch},
				{"particle-turbulence", weather_probe_turbulence(self, s)},
				{"particle-spin", s.spin},
				{"particle-time", weather_probe_time_value(self)},
			),
		},
	)
	return serde_json.to_string(layer, allocator)
}

@(private = "file")
weather_probe_attach :: proc(self: ^Weather_Probe, cx: ^Probe_Cx) {
	probe_cx_set_style_image(cx, leaf_sdf_image(cx.map_.style.style.allocator))
	weather_probe_remove_layers(cx)
	for json_ in weather_probe_layers_json(self, context.temp_allocator) {
		probe_cx_add_layer_json(cx, json_, nil)
	}
}

@(private = "file")
weather_probe_remove_layers :: proc(cx: ^Probe_Cx) {
	ids: Layer_Ids_Iter
	for id in layer_ids_next(&ids) {
		probe_cx_remove_layer(cx, id)
	}
}

// Sets a property to the same value on every preset's layers, so a hidden
// preset is current when it fades in.
@(private = "file")
weather_probe_set_all :: proc(cx: ^Probe_Cx, property, value_json: string) {
	ids: Layer_Ids_Iter
	for id in layer_ids_next(&ids) {
		probe_cx_set_layer_property(cx, id, property, value_json)
	}
}

// Sets a property to a per-preset value on each preset's layers.
@(private = "file")
weather_probe_set_each :: proc(
	self: ^Weather_Probe,
	cx: ^Probe_Cx,
	property: string,
	value: proc(self: ^Weather_Probe, preset: ^Preset_Spec) -> f64,
) {
	for &preset in presets {
		value_json := fixed_text(value(self, &preset), 1)
		for pass in preset.passes {
			probe_cx_set_layer_property(cx, pass.id, property, value_json)
		}
	}
}

// Fades the selected preset's layers in and every other preset's out.
@(private = "file")
weather_probe_show_selected :: proc(self: ^Weather_Probe, cx: ^Probe_Cx) {
	for &preset in presets {
		for &pass in preset.passes {
			probe_cx_set_layer_property(
				cx,
				pass.id,
				"particle-opacity",
				fixed_text(weather_probe_opacity(self, &preset, &pass), 2),
			)
		}
	}
}

@(private = "file", rodata)
weather_probe_vtable := Probe_VTable {
	meta = weather_probe_meta,
	controls = weather_probe_controls,
	activate = weather_probe_activate,
	on_style_loaded = weather_probe_on_style_loaded,
	on_control = weather_probe_on_control,
	deactivate = weather_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Weather_Probe, "probe")
		allocator := self.allocator
		weather_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
weather_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "weather",
		title = "Weather",
		icon = "cloud-rain",
		description = "Rain, snow, embers, and falling leaves over any map.",
		needs_tap = false,
		owns_style = false,
	}
}

@(private = "file")
weather_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Weather_Probe, "probe")
	intensity_display := "Off"
	if !(self.intensity <= 0.0) {
		intensity_display = fmt.tprintf("%d", support.saturating_cast(u32, math.round(self.intensity)))
	}
	effects := make([dynamic]Segment_Option, 0, 4, allocator)
	append(
		&effects,
		segment_option_make("rain", "Rain", allocator),
		segment_option_make("snow", "Snow", allocator),
		segment_option_make("embers", "Embers", allocator),
		segment_option_make("leaves", "Leaves", allocator),
	)

	controls := make([dynamic]Control, 0, 6, allocator)
	append(
		&controls,
		control_segmented_compact("effect", "Effect", self.effect, effects[:], allocator),
		control_slider_display("intensity", "Intensity", self.intensity, 0.0, 24.0, 1.0, intensity_display, allocator),
		control_slider("wind_dir", "Wind direction", self.wind_dir, 0.0, 360.0, 5.0, "°", allocator),
		control_slider("wind", "Wind", self.wind, 0.0, 100.0, 5.0, "%", allocator),
		control_switch("frozen", "Freeze in mid-air", self.frozen, allocator),
		control_stat("hint", "Works over any map style, 3D terrain, or globe", allocator),
	)
	return controls[:]
}

@(private = "file")
weather_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	weather_probe_attach(container_of(self, Weather_Probe, "probe"), cx)
}

@(private = "file")
weather_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	weather_probe_attach(container_of(self, Weather_Probe, "probe"), cx)
}

@(private = "file")
weather_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Weather_Probe, "probe")
	switch id {
	case "effect":
		if v, ok := value.(string); ok {
			delete(self.effect, self.allocator)
			self.effect = strings.clone(v, self.allocator)
			weather_probe_show_selected(self, cx)
		}
	case "intensity":
		if n, ok := value.(f64); ok {
			self.intensity = support.clamp_nan(n, 0.0, 24.0)
			weather_probe_set_all(cx, "particle-density", fixed_text(self.intensity, 2))
		}
	case "wind_dir":
		if n, ok := value.(f64); ok {
			self.wind_dir = support.clamp_nan(n, 0.0, 360.0)
			weather_probe_set_all(cx, "particle-direction", fixed_text(self.wind_dir, 1))
		}
	case "wind":
		if n, ok := value.(f64); ok {
			self.wind = support.clamp_nan(n, 0.0, 100.0)
			weather_probe_set_each(self, cx, "particle-elevation", weather_probe_elevation)
			weather_probe_set_each(self, cx, "particle-speed", weather_probe_speed)
			weather_probe_set_each(self, cx, "particle-turbulence", weather_probe_turbulence)
		}
	case "frozen":
		if b, ok := value.(bool); ok {
			self.frozen = b
			weather_probe_set_all(cx, "particle-time", fixed_text(weather_probe_time_value(self), 1))
		}
	}
}

@(private = "file")
weather_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	weather_probe_remove_layers(cx)
	probe_cx_remove_style_image(cx, LEAF_IMAGE_ID)
}
