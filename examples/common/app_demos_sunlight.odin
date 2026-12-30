package mln_examples_common

// Showcase: "Sunlight & shadows" (3D terrain & ground lighting, ambient-tinted
// cast shadows, building ambient occlusion, per-layer lighting mix, and
// time-of-day sky/fog over hilly cities with rich OSM 3D buildings).

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BASE_STYLE :: "liberty-3d"
@(private)
BUILDING_3D_LAYER :: "building-3d"
@(private)
GROUND_LIGHTING_MIX :: "org.maplibre.mlnrs:ground-lighting-mix"
@(private)
SYMBOL_LIGHTING_MIX :: "org.maplibre.mlnrs:symbol-lighting-mix"
@(private)
PLANET_LIGHT_ANCHOR :: "org.maplibre.mlnrs:planet"
@(private = "file")
ATMOSPHERE_RIM_BLEND :: "org.maplibre.mlnrs:atmosphere-rim-blend"
@(private = "file")
ATMOSPHERE_HALO_COLOR :: "org.maplibre.mlnrs:atmosphere-halo-color"
@(private = "file")
ATMOSPHERE_HALO_SIZE :: "org.maplibre.mlnrs:atmosphere-halo-size"

@(private = "file")
MIN_HOUR :: f64(5.5)
@(private = "file")
MAX_HOUR :: f64(20.0)
// Full daylight cycle (05:30 -> 20:00) takes ~18 seconds when animated.
@(private = "file")
HOURS_PER_SECOND :: f64(0.8)
@(private = "file")
PRESET_TRANSITION_MS :: u64(350)

// A property and its value's JSON. Constants.
@(private = "file")
Paint_Property :: struct {
	name:  string,
	value: string,
}

@(private = "file", require_results)
building_paint :: proc(ao: bool) -> [7]Paint_Property {
	return {
		{"fill-extrusion-opacity", "1"},
		{"fill-extrusion-color", `"#dedede"`},
		{"fill-extrusion-vertical-gradient", "false"},
		{"fill-extrusion-ambient-occlusion-wall-intensity", "0.15" if ao else "0"},
		{"fill-extrusion-ambient-occlusion-wall-radius", "2"},
		{"fill-extrusion-ambient-occlusion-ground-intensity", "0.18" if ao else "0"},
		{"fill-extrusion-ambient-occlusion-ground-radius", "2.5"},
	}
}

// Its strings are constants.
@(private = "file")
City_Preset :: struct {
	id:       string,
	name:     string,
	subtitle: string,
	lat:      f64,
	lon:      f64,
	zoom:     f64,
	pitch:    f64,
	bearing:  f64,
}

@(private = "file", rodata)
cities := [?]City_Preset {
	{"san-francisco", "San Francisco", "Nob Hill & Financial District", 37.7930, -122.4060, 15.1, 65.0, 12.0},
	{"hong-kong", "Hong Kong", "Central & Victoria Peak", 22.2785, 114.1565, 15.1, 64.0, 195.0},
	{"innsbruck", "Innsbruck", "Old Town & Nordkette", 47.2692, 11.3940, 14.8, 66.0, 10.0},
	{"seattle", "Seattle", "Downtown & First Hill", 47.6075, -122.3335, 15.2, 62.0, 35.0},
}

// The city `id`, or else the first.
@(private = "file", require_results)
city_by_id :: proc(id: string) -> ^City_Preset {
	for &city in cities {
		if city.id == id {
			return &city
		}
	}
	return &cities[0]
}

// Atmospheric and lighting keyframe for a solar hour of day. Colors are red,
// green and blue up to 255.
@(private)
Day_Keyframe :: struct {
	hour:              f64,
	azimuth:           f64,
	polar:             f64,
	sun_rgb:           [3]f64,
	sun_intensity:     f64,
	ambient_rgb:       [3]f64,
	ambient_intensity: f64,
	sky_rgb:           [3]f64,
	horizon_rgb:       [3]f64,
	fog_rgb:           [3]f64,
}

// Ordered keyframes spanning early dawn through blue-hour twilight.
// Polar angles stay within `26°..=78°` so cast shadows stay crisp and
// unbroken inside the shadow frustum's grazing limit.
@(private = "file", rodata)
keyframes := [?]Day_Keyframe {
	{
		hour = 5.5,
		azimuth = 84.0,
		polar = 78.0,
		sun_rgb = {232.0, 128.0, 104.0},
		sun_intensity = 0.72,
		ambient_rgb = {88.0, 114.0, 174.0},
		ambient_intensity = 0.66,
		sky_rgb = {36.0, 56.0, 102.0},
		horizon_rgb = {224.0, 146.0, 128.0},
		fog_rgb = {158.0, 134.0, 152.0},
	},
	{
		hour = 6.5,
		azimuth = 96.0,
		polar = 72.0,
		sun_rgb = {255.0, 176.0, 136.0},
		sun_intensity = 0.92,
		ambient_rgb = {138.0, 166.0, 212.0},
		ambient_intensity = 0.68,
		sky_rgb = {90.0, 130.0, 186.0},
		horizon_rgb = {244.0, 188.0, 154.0},
		fog_rgb = {234.0, 198.0, 178.0},
	},
	{
		hour = 9.5,
		azimuth = 132.0,
		polar = 46.0,
		sun_rgb = {255.0, 244.0, 228.0},
		sun_intensity = 0.82,
		ambient_rgb = {176.0, 206.0, 242.0},
		ambient_intensity = 0.56,
		sky_rgb = {104.0, 172.0, 244.0},
		horizon_rgb = {220.0, 238.0, 255.0},
		fog_rgb = {228.0, 240.0, 252.0},
	},
	{
		hour = 12.5,
		azimuth = 178.0,
		polar = 26.0,
		sun_rgb = {255.0, 253.0, 248.0},
		sun_intensity = 0.72,
		ambient_rgb = {184.0, 212.0, 245.0},
		ambient_intensity = 0.52,
		sky_rgb = {92.0, 166.0, 242.0},
		horizon_rgb = {230.0, 243.0, 255.0},
		fog_rgb = {238.0, 246.0, 255.0},
	},
	{
		hour = 16.75,
		azimuth = 248.0,
		polar = 68.0,
		sun_rgb = {255.0, 184.0, 108.0},
		sun_intensity = 0.78,
		ambient_rgb = {126.0, 163.0, 216.0},
		ambient_intensity = 0.72,
		sky_rgb = {74.0, 115.0, 178.0},
		horizon_rgb = {245.0, 176.0, 118.0},
		fog_rgb = {232.0, 190.0, 158.0},
	},
	{
		hour = 19.25,
		azimuth = 276.0,
		polar = 77.0,
		sun_rgb = {232.0, 122.0, 94.0},
		sun_intensity = 0.75,
		ambient_rgb = {77.0, 108.0, 168.0},
		ambient_intensity = 0.68,
		sky_rgb = {27.0, 44.0, 82.0},
		horizon_rgb = {134.0, 94.0, 122.0},
		fog_rgb = {82.0, 82.0, 122.0},
	},
	{
		hour = 20.0,
		azimuth = 284.0,
		polar = 78.0,
		sun_rgb = {204.0, 98.0, 92.0},
		sun_intensity = 0.55,
		ambient_rgb = {58.0, 84.0, 144.0},
		ambient_intensity = 0.64,
		sky_rgb = {18.0, 30.0, 62.0},
		horizon_rgb = {96.0, 74.0, 110.0},
		fog_rgb = {58.0, 62.0, 98.0},
	},
}

@(private = "file", require_results)
rgb_hex :: proc(rgb: [3]f64) -> string {
	component :: proc(x: f64) -> u8 {
		return u8(support.clamp_nan(math.round(x), 0.0, 255.0))
	}
	return fmt.tprintf("#%02x%02x%02x", component(rgb.r), component(rgb.g), component(rgb.b))
}

@(private, require_results)
sample_day :: proc(hour: f64) -> Day_Keyframe {
	lerp :: proc(a, b: $T, t: f64) -> T {
		return a + (b - a) * t
	}
	clamped := support.clamp_nan(hour, MIN_HOUR, MAX_HOUR)
	next := 0
	for next < len(keyframes) && keyframes[next].hour < clamped {
		next += 1
	}
	next = clamp(next, 1, len(keyframes) - 1)
	a, b := &keyframes[next - 1], &keyframes[next]
	t := (clamped - a.hour) / (b.hour - a.hour)
	return Day_Keyframe {
		hour = clamped,
		azimuth = lerp(a.azimuth, b.azimuth, t),
		polar = lerp(a.polar, b.polar, t),
		sun_rgb = lerp(a.sun_rgb, b.sun_rgb, t),
		sun_intensity = lerp(a.sun_intensity, b.sun_intensity, t),
		ambient_rgb = lerp(a.ambient_rgb, b.ambient_rgb, t),
		ambient_intensity = lerp(a.ambient_intensity, b.ambient_intensity, t),
		sky_rgb = lerp(a.sky_rgb, b.sky_rgb, t),
		horizon_rgb = lerp(a.horizon_rgb, b.horizon_rgb, t),
		fog_rgb = lerp(a.fog_rgb, b.fog_rgb, t),
	}
}

// Returns temp memory.
@(private = "file", require_results)
format_clock :: proc(hours: f64) -> string {
	total_minutes := support.saturating_cast(u32, math.round(support.clamp_nan(hours, 0.0, 24.0) * 60.0))
	return fmt.tprintf("%02d:%02d", (total_minutes / 60) % 24, total_minutes % 60)
}

// Converts a local `(azimuth, polar)` sun direction at `(lat_deg, lon_deg)`
// into Earth's fixed planetary frame (`org.maplibre.mlnrs:planet`).
@(private = "file", require_results)
local_to_planet_position :: proc(lat_deg, lon_deg, azimuth_deg, polar_deg: f64) -> [3]f64 {
	sin_lng, cos_lng := support.sin_cos(math.to_radians(lon_deg))
	sin_lat, cos_lat := support.sin_cos(math.to_radians(lat_deg))
	east := [3]f64{cos_lng, 0.0, -sin_lng}
	south := [3]f64{sin_lng * sin_lat, -cos_lat, cos_lng * sin_lat}
	up := [3]f64{sin_lng * cos_lat, sin_lat, cos_lng * cos_lat}

	sin_az, cos_az := support.sin_cos(math.to_radians(azimuth_deg))
	sin_p, cos_p := support.sin_cos(math.to_radians(polar_deg))
	le := sin_az * sin_p
	ls := -cos_az * sin_p
	lu := cos_p
	s := east * le + south * ls + up * lu

	planet_polar := math.to_degrees(support.acos(support.clamp_nan(s.z, -1.0, 1.0)))
	planet_azimuth := support.rem_euclid(math.to_degrees(support.atan2(s.x, s.y)), 360.0)
	return {1.5, planet_azimuth, planet_polar}
}

// Snapshot of style state captured before patching so closing the demo restores
// the host catalog style cleanly. Its strings come from the demo's allocator.
@(private = "file")
Saved_Style :: struct {
	light:  Maybe(string), // Owned.
	sky:    Maybe(string), // Owned.
	layers: [dynamic]Saved_Property, // Owned, as each property is.
}

@(private = "file")
Saved_Property :: struct {
	layer:    string, // Owned.
	property: string, // A constant.
	value:    Maybe(string), // Owned.
}

@(private = "file")
saved_property_destroy :: proc(self: ^Saved_Property, allocator := context.allocator) {
	delete(self.layer, allocator)
	delete(self.value.? or_else "", allocator)
	self^ = {}
}

@(private = "file")
saved_style_destroy :: proc(self: ^Saved_Style, allocator := context.allocator) {
	delete(self.light.? or_else "", allocator)
	delete(self.sky.? or_else "", allocator)
	support.destroy_list(&self.layers, saved_property_destroy, allocator)
	self^ = {}
}

// Free it with `sunlight_destroy`.
@(private)
Sunlight :: struct {
	demo:                  Demo,
	active_city:           string, // A constant.
	time_hours:            f64,
	animate:               bool,
	directional_intensity: Maybe(f64),
	ambient_intensity:     Maybe(f64),
	ground_mix:            f64,
	viewport_light:        bool,
	shadow_intensity:      f64,
	ambient_occlusion:     bool,
	shade_labels:          bool,
	last_ui_minute_bucket: i32,
	saved:                 Maybe(Saved_Style), // Owned.
	allocator:             runtime.Allocator,
}

@(private)
sunlight_destroy :: proc(self: ^Sunlight) {
	sunlight_forget_style(self)
	self^ = {}
}

@(private = "file")
sunlight_forget_style :: proc(self: ^Sunlight) {
	if saved, ok := &self.saved.?; ok {
		saved_style_destroy(saved, self.allocator)
	}
	self.saved = nil
}

// It owns memory of `allocator` once it is set up; free it with
// `sunlight_destroy`.
@(private, require_results)
sunlight_make :: proc(allocator := context.allocator) -> Sunlight {
	return {
		active_city = "san-francisco",
		time_hours = 16.75,
		ground_mix = 1.0,
		shadow_intensity = 0.85,
		ambient_occlusion = true,
		last_ui_minute_bucket = i32(16.75 * 12.0),
		allocator = allocator,
	}
}

@(private)
SUNLIGHT_INFO :: Demo_Info {
	id          = "sunlight",
	title       = "Sunlight & shadows",
	icon        = "sun",
	description = "Sunlit hills, cast shadows, and ambient occlusion over 3D cities.",
	base        = Base_Catalog(BASE_STYLE),
}

@(private, require_results)
sunlight_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(sunlight_make(allocator), &sunlight_vtable, allocator)
}

@(private = "file", rodata)
sunlight_vtable := Demo_VTable {
	ui = sunlight_ui,
	open = sunlight_open,
	setup = sunlight_setup,
	close = sunlight_close,
	needs_tick = sunlight_needs_tick,
	tick = sunlight_tick,
	destroy = proc(self: ^Demo) {sunlight_destroy(container_of(self, Sunlight, "demo"))},
}

// A constant.
@(private = "file", require_results)
sunlight_preset_key :: proc(self: ^Sunlight) -> string {
	switch {
	case self.time_hours < 9.0:
		return "dawn"
	case self.time_hours < 15.0:
		return "noon"
	case self.time_hours < 18.25:
		return "golden"
	}
	return "twilight"
}

@(private, require_results)
sunlight_daylight :: proc(self: ^Sunlight) -> Day_Keyframe {
	sample := sample_day(self.time_hours)
	sample.sun_intensity = self.directional_intensity.? or_else sample.sun_intensity
	sample.ambient_intensity = self.ambient_intensity.? or_else sample.ambient_intensity
	return sample
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
sunlight_light_json :: proc(
	self: ^Sunlight,
	s: ^Day_Keyframe,
	transition_ms: u64,
	allocator := context.allocator,
) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	tr := object({"duration", transition_ms}, {"delay", u64(0)})
	anchor := "viewport"
	position := [3]f64{1.5, s.azimuth, s.polar}
	if !self.viewport_light {
		city := city_by_id(self.active_city)
		anchor = PLANET_LIGHT_ANCHOR
		position = local_to_planet_position(city.lat, city.lon, s.azimuth, s.polar)
	}
	light := object(
		{"anchor", anchor},
		{"position", serde_json.json_array(position.x, position.y, position.z)},
		{"position-transition", tr},
		{"color", rgb_hex(s.sun_rgb)},
		{"color-transition", tr},
		{"intensity", s.sun_intensity},
		{"intensity-transition", tr},
		{"ambient-color", rgb_hex(s.ambient_rgb)},
		{"ambient-color-transition", tr},
		{"ambient-intensity", s.ambient_intensity},
		{"ambient-intensity-transition", tr},
		{"shadow-intensity", self.shadow_intensity},
		{"shadow-intensity-transition", tr},
		{GROUND_LIGHTING_MIX, self.ground_mix},
		{GROUND_LIGHTING_MIX + "-transition", tr},
	)
	return serde_json.to_string(light, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
sunlight_sky_json :: proc(s: ^Day_Keyframe, transition_ms: u64, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	tr := object({"duration", transition_ms}, {"delay", u64(0)})
	sky := object(
		{"sky-color", rgb_hex(s.sky_rgb)},
		{"sky-color-transition", tr},
		{"horizon-color", rgb_hex(s.horizon_rgb)},
		{"horizon-color-transition", tr},
		{"fog-color", rgb_hex(s.fog_rgb)},
		{"fog-color-transition", tr},
		{"sky-horizon-blend", 0.65},
		{"horizon-fog-blend", 0.75},
		{"fog-ground-blend", 0.6},
		{"atmosphere-blend", array("interpolate", array("linear"), array("zoom"), u64(5), 0.15, u64(7), u64(0))},
		{ATMOSPHERE_RIM_BLEND, array("interpolate", array("linear"), array("zoom"), u64(5), 1.0, u64(7), u64(0))},
		{ATMOSPHERE_HALO_COLOR, "rgba(100, 175, 255, 0.4)"},
		{ATMOSPHERE_HALO_SIZE, 0.08},
	)
	return serde_json.to_string(sky, allocator)
}

@(private = "file")
sunlight_apply_light :: proc(self: ^Sunlight, cx: ^Scene) {
	sample := sunlight_daylight(self)
	scene_set_root_property(cx, "light", sunlight_light_json(self, &sample, 0, context.temp_allocator))
}

@(private = "file")
sunlight_apply_atmosphere :: proc(self: ^Sunlight, cx: ^Scene, transition_ms: u64) {
	Atmosphere :: struct {
		light, sky: string,
	}
	sample := sunlight_daylight(self)
	atmosphere := Atmosphere {
		light = sunlight_light_json(self, &sample, transition_ms, context.temp_allocator),
		sky   = sunlight_sky_json(&sample, transition_ms, context.temp_allocator),
	}
	scene_edit_style(cx, atmosphere, proc(style: ^mln_style.Style, atmosphere: Atmosphere) -> mln_style.Error {
		mln_style.style_set_root_property_json(style, "light", atmosphere.light) or_return
		return mln_style.style_set_root_property_json(style, "sky", atmosphere.sky)
	})
}

@(private = "file")
sunlight_apply_buildings :: proc(self: ^Sunlight, cx: ^Scene) {
	scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Sunlight) -> mln_style.Error {
		if mln_style.style_layer(style, BUILDING_3D_LAYER) != nil {
			for paint in building_paint(self.ambient_occlusion) {
				mln_style.style_set_layer_property_json(style, BUILDING_3D_LAYER, paint.name, paint.value) or_return
			}
		}
		return nil
	})
}

@(private = "file")
hide_hillshade :: proc(cx: ^Scene) {
	scene_edit_style(
		cx,
		0,
		proc(style: ^mln_style.Style, _: int) -> mln_style.Error {
			if mln_style.style_layer(style, TERRAIN_HILLSHADE) != nil {
				// Hide the catalog's baked NW hillshade so 3D terrain relief is
				// lit solely by the dynamic sun and cast shadows.
				return mln_style.style_set_layer_property_json(style, TERRAIN_HILLSHADE, "visibility", `"none"`)
			}
			return nil
		},
	)
}

@(private = "file")
sunlight_apply_label_mix :: proc(self: ^Sunlight, cx: ^Scene) {
	mix := self.ground_mix if self.shade_labels else 0.0
	scene_edit_style(cx, fixed_text(mix, 2), proc(style: ^mln_style.Style, value_json: string) -> mln_style.Error {
		symbol_ids := make([dynamic]string, context.temp_allocator)
		it := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&it) {
			if mln_style.layer_info(layer).name == "symbol" {
				append(&symbol_ids, strings.clone(mln_style.layer_id(layer), context.temp_allocator))
			}
		}
		for id in symbol_ids {
			mln_style.style_set_layer_property_json(style, id, SYMBOL_LIGHTING_MIX, value_json) or_return
		}
		return nil
	})
}

// What the demo changes in `style`, as it is. The error lives in temp memory.
@(private = "file", require_results)
sunlight_capture :: proc(self: ^Sunlight, style: ^mln_style.Style) -> (saved: Saved_Style, err: mln_style.Error) {
	context.allocator = self.allocator
	defer if err != nil {
		saved_style_destroy(&saved)
	}
	save :: proc(saved: ^Saved_Style, style: ^mln_style.Style, id, property: string) -> mln_style.Error {
		value := mln_style.style_layer_property_json(style, id, property) or_return
		append(&saved.layers, Saved_Property{strings.clone(id), property, value})
		return nil
	}
	saved.layers = make([dynamic]Saved_Property)
	saved.light = mln_style.style_root_property_json(style, "light") or_return
	saved.sky = mln_style.style_root_property_json(style, "sky") or_return
	it := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&it) {
		id := mln_style.layer_id(layer)
		switch {
		case id == BUILDING_3D_LAYER:
			for paint in building_paint(self.ambient_occlusion) {
				save(&saved, style, id, paint.name) or_return
			}
		case id == TERRAIN_HILLSHADE:
			save(&saved, style, id, "visibility") or_return
		case mln_style.layer_info(layer).name == "symbol":
			save(&saved, style, id, SYMBOL_LIGHTING_MIX) or_return
		}
	}
	return saved, nil
}

@(private = "file")
sunlight_capture_and_apply_all :: proc(self: ^Sunlight, cx: ^Scene) {
	sunlight_forget_style(self)
	scene_edit_style(cx, self, proc(style: ^mln_style.Style, self: ^Sunlight) -> mln_style.Error {
		self.saved = sunlight_capture(self, style) or_return
		return nil
	})
	if self.saved != nil {
		sunlight_apply_atmosphere(self, cx, 0)
		hide_hillshade(cx)
		sunlight_apply_buildings(self, cx)
		sunlight_apply_label_mix(self, cx)
	}
}

@(private = "file")
sunlight_restore_style :: proc(self: ^Sunlight, cx: ^Scene) {
	if self.saved == nil {
		return
	}
	scene_edit_style(cx, &self.saved.?, proc(style: ^mln_style.Style, saved: ^Saved_Style) -> mln_style.Error {
		mln_style.style_set_root_property_json(style, "light", saved.light.? or_else "null") or_return
		mln_style.style_set_root_property_json(style, "sky", saved.sky.? or_else "null") or_return
		for entry in saved.layers {
			if mln_style.style_layer(style, entry.layer) != nil {
				mln_style.style_set_layer_property_json(
					style,
					entry.layer,
					entry.property,
					entry.value.? or_else "null",
				) or_return
			}
		}
		return nil
	})
	sunlight_forget_style(self)
}

@(private = "file")
fly_to_city :: proc(city: ^City_Preset, cx: ^Scene) {
	scene_ease_to(cx, city.lat, city.lon, city.zoom, city.pitch, city.bearing)
}

// The sheet's slider moves once in each of these, twelve an hour.
@(private = "file", require_results)
sunlight_minute_bucket :: proc(self: ^Sunlight) -> i32 {
	return support.saturating_cast(i32, math.round(self.time_hours * 12.0))
}

@(private = "file")
sunlight_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Sunlight, "demo")
	percent :: proc(x: f64) -> string {
		return fmt.tprintf("%s%%", fixed_text(x * 100.0, 0))
	}
	items: [len(cities)]Place_Item
	for city, i in cities {
		items[i] = {city.id, city.name, city.subtitle}
	}

	sample := sunlight_daylight(self)
	altitude := support.saturating_cast(i32, math.round(90.0 - sample.polar))
	azimuth := support.saturating_cast(i32, math.round(sample.azimuth))

	preset := sunlight_preset_key(self)
	if cx := ui_choice(
		ui,
		"preset",
		"Lighting preset",
		&preset,
		{{"dawn", "Dawn"}, {"noon", "Noon"}, {"golden", "Golden"}, {"twilight", "Twilight"}},
	); cx != nil {
		self.animate = false
		self.directional_intensity = nil
		self.ambient_intensity = nil
		switch preset {
		case "dawn":
			self.time_hours = 6.5
		case "noon":
			self.time_hours = 12.5
		case "twilight":
			self.time_hours = 19.25
		case:
			self.time_hours = 16.75
		}
		self.last_ui_minute_bucket = sunlight_minute_bucket(self)
		sunlight_apply_atmosphere(self, cx, PRESET_TRANSITION_MS)
	}
	if hour, cx := ui_slider_display(
		ui,
		"time",
		"Time of day",
		self.time_hours,
		MIN_HOUR,
		MAX_HOUR,
		0.25,
		format_clock(self.time_hours),
	); cx != nil {
		self.animate = false
		self.time_hours = hour
		self.last_ui_minute_bucket = sunlight_minute_bucket(self)
		sunlight_apply_atmosphere(self, cx, 0)
	}
	if cx := ui_switch(ui, "viewport_light", "Anchor light to viewport", &self.viewport_light); cx != nil {
		sunlight_apply_light(self, cx)
	}
	if v, cx := ui_slider_display(
		ui,
		"directional_intensity",
		"Directional intensity",
		sample.sun_intensity,
		0.0,
		1.0,
		0.01,
		percent(sample.sun_intensity),
	); cx != nil {
		self.directional_intensity = v
		sunlight_apply_light(self, cx)
	}
	if v, cx := ui_slider_display(
		ui,
		"ambient_intensity",
		"Ambient intensity",
		sample.ambient_intensity,
		0.0,
		1.0,
		0.01,
		percent(sample.ambient_intensity),
	); cx != nil {
		self.ambient_intensity = v
		sunlight_apply_light(self, cx)
	}
	if v, cx := ui_slider_display(
		ui,
		"ground_mix",
		"Ground light mix",
		self.ground_mix,
		0.0,
		1.0,
		0.01,
		percent(self.ground_mix),
	); cx != nil {
		self.ground_mix = v
		sunlight_apply_light(self, cx)
		if self.shade_labels {
			sunlight_apply_label_mix(self, cx)
		}
	}
	if v, cx := ui_slider_display(
		ui,
		"shadow_intensity",
		"Shadow intensity",
		self.shadow_intensity,
		0.0,
		1.0,
		0.01,
		percent(self.shadow_intensity),
	); cx != nil {
		self.shadow_intensity = v
		sunlight_apply_light(self, cx)
	}
	ui_switch(ui, "animate", "Animate day", &self.animate)
	if cx := ui_switch(ui, "ambient_occlusion", "Ambient occlusion", &self.ambient_occlusion); cx != nil {
		sunlight_apply_buildings(self, cx)
	}
	if cx := ui_switch(ui, "shade_labels", "Shade map labels", &self.shade_labels); cx != nil {
		sunlight_apply_label_mix(self, cx)
	}
	ui_stat(ui, "sun_info", fmt.tprintf("Azimuth %d° · Elevation %d°", azimuth, altitude))
	if place, cx := ui_places(ui, "places", "Cities", items[:], self.active_city); cx != nil {
		self.active_city = place
		if !self.viewport_light {
			sunlight_apply_light(self, cx)
		}
		fly_to_city(city_by_id(place), cx)
	}
}

@(private = "file")
sunlight_open :: proc(self: ^Demo, cx: ^Scene) {
	fly_to_city(city_by_id(container_of(self, Sunlight, "demo").active_city), cx)
}

@(private = "file")
sunlight_setup :: proc(self: ^Demo, cx: ^Scene) {
	sunlight_capture_and_apply_all(container_of(self, Sunlight, "demo"), cx)
}

@(private = "file")
sunlight_needs_tick :: proc(self: ^Demo) -> bool {
	return container_of(self, Sunlight, "demo").animate
}

@(private = "file")
sunlight_tick :: proc(self: ^Demo, dt_ms: f64, cx: ^Scene) -> bool {
	self := container_of(self, Sunlight, "demo")
	if !self.animate {
		return false
	}
	next := self.time_hours + support.max_num(dt_ms, 0.0) * 1e-3 * HOURS_PER_SECOND
	self.time_hours = MIN_HOUR + support.rem_euclid(next - MIN_HOUR, MAX_HOUR - MIN_HOUR)
	sunlight_apply_atmosphere(self, cx, 0)
	bucket := sunlight_minute_bucket(self)
	if bucket == self.last_ui_minute_bucket {
		return false
	}
	self.last_ui_minute_bucket = bucket
	return true
}

@(private = "file")
sunlight_close :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Sunlight, "demo")
	self.animate = false
	sunlight_restore_style(self, cx)
}
