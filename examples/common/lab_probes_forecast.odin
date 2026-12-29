package mln_examples_common

// A live forecast for the world's large cities, drawn with animated
// weather icons and a shimmering animated ocean pattern.
//
// Each weather condition and the ocean fill-pattern are dynamic style images
// rendered on the GPU into one shared RGBA8 texture sheet per frame. A map on
// Metal or Vulkan has a painter for it; on another backend the images stay empty.
// Cities (Natural Earth) and forecast data (Open-Meteo) are fetched at runtime
// when the showcase opens.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
SOURCE :: "lab-forecast"
@(private = "file")
LAYER :: "lab-forecast"
@(private = "file")
WATER_LAYER :: "ocean"
@(private = "file")
WATER_PATTERN_ID :: "forecast-water-pattern"
@(private = "file")
FORECAST_SIDE :: u16(GPU_SIDE)
@(private = "file")
PIXEL_RATIO :: f32(2.0)
// Seconds that each forecast hour stays up during playback.
@(private = "file")
HOUR_SECONDS :: f64(2.0)

@(private)
CITIES_URL :: "https://cdn.jsdelivr.net/gh/nvkelso/natural-earth-vector@v5.1.2/geojson/ne_110m_populated_places_simple.geojson"

@(private)
ICONS :: [18]string {
	"clear-day",
	"clear-night",
	"mostly-clear-day",
	"mostly-clear-night",
	"partly-cloudy-day",
	"partly-cloudy-night",
	"overcast",
	"fog",
	"drizzle",
	"rain",
	"sleet",
	"snow",
	"partly-cloudy-day-rain",
	"partly-cloudy-night-rain",
	"partly-cloudy-day-snow",
	"partly-cloudy-night-snow",
	"thunderstorms-rain",
	"thunderstorms-hail",
}

// The icon name for a WMO weather interpretation code. A constant.
@(private = "file")
icon :: proc(code: u8, day: bool) -> string {
	switch code {
	case 0:
		return "clear-day" if day else "clear-night"
	case 1:
		return "mostly-clear-day" if day else "mostly-clear-night"
	case 2:
		return "partly-cloudy-day" if day else "partly-cloudy-night"
	case 45, 48:
		return "fog"
	case 51, 53, 55:
		return "drizzle"
	case 56, 57, 66, 67:
		return "sleet"
	case 61, 63, 65:
		return "rain"
	case 71, 73, 75, 77:
		return "snow"
	case 80 ..= 82:
		return "partly-cloudy-day-rain" if day else "partly-cloudy-night-rain"
	case 85, 86:
		return "partly-cloudy-day-snow" if day else "partly-cloudy-night-snow"
	case 95:
		return "thunderstorms-rain"
	case 96, 99:
		return "thunderstorms-hail"
	}
	return "overcast"
}

// It holds no allocator: `places_collection_destroy` takes that of what it
// owns, as those of the other types of the two responses do.
// derive(Json)
@(private)
Places_Collection :: struct {
	features: [dynamic]Place_Feature, // Owned, as each feature is.
}

// Frees the features, which came from `allocator`.
@(private)
places_collection_destroy :: proc(self: ^Places_Collection, allocator := context.allocator) {
	support.destroy_list(&self.features, place_feature_destroy, allocator)
	self^ = {}
}

// derive(Json)
@(private)
Place_Feature :: struct {
	// nil for null, and when the JSON has none.
	geometry:   Maybe(Place_Geometry) `json:",optional"`,
	properties: Place_Properties, // Owned.
}

// Frees the properties, which came from `allocator`.
@(private)
place_feature_destroy :: proc(self: ^Place_Feature, allocator := context.allocator) {
	place_properties_destroy(&self.properties, allocator)
	self^ = {}
}

// derive(Json)
@(private)
Place_Geometry :: struct {
	coordinates: [2]f64,
}

// derive(Json)
@(private)
Place_Properties :: struct {
	// nil for null, and when the JSON has none, as `pop_max`.
	name:    Maybe(string) `json:",optional"`, // Owned.
	pop_max: Maybe(f64) `json:",optional"`,
}

// Frees the name, which came from `allocator`.
@(private)
place_properties_destroy :: proc(self: ^Place_Properties, allocator := context.allocator) {
	if name, ok := self.name.?; ok {
		delete(name, allocator)
	}
	self^ = {}
}

// Parses Natural Earth populated places into `(name, lon, lat)` sorted largest
// first, with coordinates rounded to two decimal places for the forecast query.
//
// The list and its names are from `allocator`; `ok` is false for a body that
// can't be read or has no place.
@(private = "file")
parse_cities :: proc(
	body: string,
	allocator := context.allocator,
) -> (
	cities: [dynamic]Forecast_Probe_City,
	ok: bool,
) {
	Ranked :: struct {
		population: f64,
		city:       Forecast_Probe_City, // Owned.
	}
	round :: proc(v: f64) -> f64 {
		return math.round(v * 100.0) / 100.0
	}

	collection, err := serde_json.read_document(body, places_collection_from_json, allocator)
	if err != nil {
		return nil, false
	}
	defer places_collection_destroy(&collection, allocator)
	ranked := make([dynamic]Ranked, context.temp_allocator)
	for &feature in collection.features {
		geometry := feature.geometry.? or_continue
		name := feature.properties.name.? or_continue
		feature.properties.name = nil // moved
		lon, lat := geometry.coordinates[0], geometry.coordinates[1]
		append(&ranked, Ranked{feature.properties.pop_max.? or_else 0.0, {name, round(lon), round(lat)}})
	}
	if len(ranked) == 0 {
		return nil, false
	}
	slice.sort_by_cmp(ranked[:], proc(a, b: Ranked) -> slice.Ordering {
		return support.total_cmp(b.population, a.population)
	})
	cities = make([dynamic]Forecast_Probe_City, 0, len(ranked), allocator)
	for entry in ranked {
		append(&cities, entry.city)
	}
	return cities, true
}

// derive(Json)
@(private)
Place :: struct {
	hourly: Hourly, // Owned.
}

// Frees the hours, which came from `allocator`.
@(private)
place_destroy :: proc(self: ^Place, allocator := context.allocator) {
	hourly_destroy(&self.hourly, allocator)
	self^ = {}
}

// Returns memory from `allocator`: free each place with `place_destroy`, then
// the list. The error lives in temp memory.
@(private)
dynamic_place_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: [dynamic]Place,
	err: serde_json.Error,
) {
	return serde_json.read_list(source, place_from_json, place_destroy, allocator)
}

// derive(Json)
@(private)
Hourly :: struct {
	time:           [dynamic]i64, // Owned.
	temperature_2m: [dynamic]Maybe(f64), // Owned.
	weather_code:   [dynamic]Maybe(u8), // Owned.
	is_day:         [dynamic]Maybe(u8), // Owned.
}

// The lists know their allocator: `allocator` is not used.
@(private)
hourly_destroy :: proc(self: ^Hourly, allocator := context.allocator) {
	delete(self.time)
	delete(self.temperature_2m)
	delete(self.weather_code)
	delete(self.is_day)
	self^ = {}
}

// Make it with `sheet_make`; free it with `sheet_destroy`.
@(private = "file")
Sheet :: struct {
	ids:       [dynamic]string, // Owned, as each string is.
	seconds:   f64,
	gpu:       Maybe(Gpu_Painter), // Owned.
	allocator: runtime.Allocator,
}

@(private = "file")
sheet_destroy :: proc(self: ^Sheet) {
	for id in self.ids {
		delete(id, self.allocator)
	}
	delete(self.ids)
	sheet_destroy_gpu(self)
	self^ = {}
}

// Returns memory from `allocator`; free it with `sheet_destroy`.
@(private = "file")
sheet_make :: proc(allocator := context.allocator) -> Sheet {
	ids := make([dynamic]string, 0, len(ICONS), allocator)
	for name in ICONS {
		append(&ids, fmt.aprintf("forecast-%s", name, allocator = allocator))
	}
	return Sheet{ids = ids, allocator = allocator}
}

// The sheet's image ids, then the water pattern's: a list from temp memory of
// strings lent from the sheet.
@(private = "file")
sheet_image_ids :: proc(self: ^Sheet) -> []string {
	ids := make([]string, len(self.ids) + 1, context.temp_allocator)
	copy(ids, self.ids[:])
	ids[len(self.ids)] = WATER_PATTERN_ID
	return ids
}

@(private = "file")
sheet_destroy_gpu :: proc(self: ^Sheet) {
	if painter, ok := &self.gpu.?; ok {
		gpu_painter_destroy(painter)
	}
	self.gpu = nil
}

@(private = "file")
sheet_register :: proc(self: ^Sheet, cx: ^Probe_Cx) {
	size := mln_style.Size{u32(FORECAST_SIDE), u32(FORECAST_SIDE)}
	for id in sheet_image_ids(self) {
		image, err := mln_style.style_image_make(
			strings.clone(id, self.allocator),
			size,
			PIXEL_RATIO,
			false,
			{},
			{},
			nil,
			nil,
			nil,
			self.allocator,
		)
		if err == nil {
			probe_cx_set_style_image(cx, image)
		}
	}
}

@(private = "file")
sheet_publish :: proc(self: ^Sheet, cx: ^Probe_Cx) {
	if !cx.map_.loader.document_loaded {
		return
	}
	if mln_engine.map_device(cx.map_) != nil {
		if painter, ok := &self.gpu.?; !ok || !gpu_painter_matches(painter, cx.map_) {
			made, supported := gpu_painter_make(cx.map_, self.allocator)
			sheet_destroy_gpu(self)
			if supported {
				self.gpu = made
			}
		}
		if painter, ok := &self.gpu.?; ok {
			frames, rendered := gpu_painter_render_frames(
				painter,
				cx.map_,
				self.ids[:],
				WATER_PATTERN_ID,
				f32(self.seconds),
				context.temp_allocator,
			)
			if rendered {
				log_err(mln_engine.map_update_style_images(cx.map_, frames))
			}
		}
		return
	}
	sheet_destroy_gpu(self)

	// Headless fallback only when no GPU target is attached (e.g. unit tests).
	size := mln_style.Size{u32(FORECAST_SIDE), u32(FORECAST_SIDE)}
	phase := u8(support.saturating_cast(u32, self.seconds * 40.0) & 0xff)
	ids := sheet_image_ids(self)
	frames := make([dynamic]Gpu_Painter_Render_Frames_Result, 0, len(ids), context.temp_allocator)
	for id, i in ids {
		data := make([dynamic]u8, int(size.width * size.height * 4), self.allocator)
		pixel := [4]u8{phase + u8(i) * 11, 120, 200, 255}
		for start := 0; start < len(data); start += 4 {
			copy(data[start:], pixel[:])
		}
		image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = size,
			data = data,
		}
		append(&frames, Gpu_Painter_Render_Frames_Result{id, mln_engine.Image_Frame(image)})
	}
	log_err(mln_engine.map_update_style_images(cx.map_, frames[:]))
}

@(private = "file")
sheet_remove :: proc(self: ^Sheet, cx: ^Probe_Cx) {
	for id in sheet_image_ids(self) {
		probe_cx_remove_style_image(cx, id)
	}
	sheet_destroy_gpu(self)
}

// Make it with `forecast_probe_default`; free it with
// `forecast_probe_destroy`.
@(private)
Forecast_Probe :: struct {
	probe:             Probe,
	cities:            [dynamic]Forecast_Probe_City, // Owned, as each city's name is.
	sheet:             Sheet, // Owned.
	// The hours of the loaded forecast, as Unix seconds.
	hours:             [dynamic]i64, // Owned.
	features:          Maybe(string), // Owned.
	images_registered: bool,
	attached:          bool,
	cities_request:    Maybe(u64),
	forecast_request:  Maybe(u64),
	failed:            bool,
	hour:              int,
	playing:           bool,
	since_hour:        f64,
	allocator:         runtime.Allocator,
}

// A city's name, longitude and latitude.
@(private = "file")
Forecast_Probe_City :: struct {
	name:      string, // Owned.
	longitude: f64,
	latitude:  f64,
}

@(private)
forecast_probe_destroy :: proc(self: ^Forecast_Probe) {
	forecast_probe_clear_cities(self)
	delete(self.cities)
	sheet_destroy(&self.sheet)
	delete(self.hours)
	forecast_probe_clear_features(self)
	self^ = {}
}

// Frees the cities' names and empties the list.
@(private = "file")
forecast_probe_clear_cities :: proc(self: ^Forecast_Probe) {
	for city in self.cities {
		delete(city.name, self.allocator)
	}
	clear(&self.cities)
}

@(private = "file")
forecast_probe_clear_features :: proc(self: ^Forecast_Probe) {
	if features, ok := self.features.?; ok {
		delete(features, self.allocator)
	}
	self.features = nil
}

// Returns memory from `allocator`, which must be thread-safe, as the renderer
// lets go of the sheet's images on its own thread; free it with
// `forecast_probe_destroy`.
@(private, require_results)
forecast_probe_default :: proc(allocator := context.allocator) -> Forecast_Probe {
	return Forecast_Probe {
		probe = {vtable = &forecast_probe_vtable},
		cities = make([dynamic]Forecast_Probe_City, allocator),
		sheet = sheet_make(allocator),
		hours = make([dynamic]i64, allocator),
		allocator = allocator,
	}
}

// Returns memory from `allocator`.
@(private, require_results)
forecast_probe_build_style_json :: proc(allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	style := object(
		{"version", u64(8)},
		{"name", "Forecast"},
		{"glyphs", "https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf"},
		{"sources", object({"earth", object({"type", "vector"}, {"url", "https://tiles.openfreemap.org/planet"})})},
		{
			"layers",
			array(
				object({"id", "land"}, {"type", "background"}, {"paint", object({"background-color", "#2c3c4e"})}),
				object(
					{"id", "ice"},
					{"type", "fill"},
					{"source", "earth"},
					{"source-layer", "landcover"},
					{"filter", array("==", "class", "ice")},
					{"paint", object({"fill-color", "#3a4b5e"})},
				),
				object(
					{"id", WATER_LAYER},
					{"type", "fill"},
					{"source", "earth"},
					{"source-layer", "water"},
					{"paint", object({"fill-color", "#17222f"}, {"fill-pattern", WATER_PATTERN_ID})},
				),
				object(
					{"id", "borders"},
					{"type", "line"},
					{"source", "earth"},
					{"source-layer", "boundary"},
					{"filter", array("all", array("==", "admin_level", u64(2)), array("!=", "maritime", u64(1)))},
					{"paint", object({"line-color", "#465a70"}, {"line-width", 0.8})},
				),
			),
		},
	)
	return serde_json.to_string(style, allocator)
}

// Returns memory from `allocator`.
@(private = "file")
forecast_probe_forecast_url :: proc(self: ^Forecast_Probe, allocator := context.allocator) -> string {
	join :: proc(b: ^strings.Builder, cities: []Forecast_Probe_City, pick: proc(city: ^Forecast_Probe_City) -> f64) {
		for &city, i in cities {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			support.write_rust_display_f64(b, pick(&city))
		}
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, "https://api.open-meteo.com/v1/forecast?latitude=")
	join(&b, self.cities[:], proc(city: ^Forecast_Probe_City) -> f64 {return city.latitude})
	strings.write_string(&b, "&longitude=")
	join(&b, self.cities[:], proc(city: ^Forecast_Probe_City) -> f64 {return city.longitude})
	strings.write_string(&b, "&hourly=temperature_2m,weather_code,is_day&forecast_hours=48&timeformat=unixtime")
	return strings.to_string(b)
}

// Keeps the forecast as one feature per city carrying all 48 hours, so
// switching hours updates only two layout properties. Returns whether `body`
// has a forecast.
@(private = "file")
forecast_probe_load_forecast :: proc(self: ^Forecast_Probe, body: string) -> bool {
	object :: serde_json.json_object
	places, err := serde_json.read_document(body, dynamic_place_from_json, self.allocator)
	if err != nil {
		return false
	}
	defer {
		support.destroy_list(&places, place_destroy, self.allocator)
	}
	if len(places) == 0 {
		return false
	}
	hours := slice.clone_to_dynamic(places[0].hourly.time[:], self.allocator)
	features := make(serde_json.Array, context.temp_allocator)
	for &city, rank in self.cities[:min(len(self.cities), len(places))] {
		h := &places[rank].hourly
		if len(h.temperature_2m) != len(hours) || len(h.weather_code) != len(hours) || len(h.is_day) != len(hours) {
			continue
		}
		icon_names := ICONS
		icons := make(serde_json.Array, 0, len(hours), context.temp_allocator)
		for code, i in h.weather_code {
			name := icon(code.? or_else 3, (h.is_day[i].? or_else 1) == 1)
			index, found := slice.linear_search(icon_names[:], name)
			append(&icons, u64(index if found else 0))
		}
		degrees := make(serde_json.Array, 0, len(hours), context.temp_allocator)
		for t in h.temperature_2m {
			degree := support.saturating_cast(i32, math.round(t.? or_else 0.0))
			append(&degrees, serde_json.value_from_i64(i64(degree)))
		}
		context.allocator = context.temp_allocator // the feature's tree
		append(
			&features,
			object(
				{"type", "Feature"},
				{
					"geometry",
					object({"type", "Point"}, {"coordinates", json_position({city.longitude, city.latitude})}),
				},
				{
					"properties",
					object({"name", city.name}, {"rank", u64(rank)}, {"icons", icons}, {"degrees", degrees}),
				},
			),
		)
	}
	collection := object({"type", "FeatureCollection"}, {"features", features}, allocator = context.temp_allocator)
	forecast_probe_clear_features(self)
	self.features = serde_json.to_string(collection, self.allocator)
	delete(self.hours)
	self.hours = hours
	self.hour = 0
	return true
}

@(private = "file")
forecast_probe_ensure_images :: proc(self: ^Forecast_Probe, cx: ^Probe_Cx) {
	if self.images_registered || !cx.map_.loader.document_loaded {
		return
	}
	sheet_register(&self.sheet, cx)
	self.images_registered = true
	sheet_publish(&self.sheet, cx)
}

@(private = "file")
forecast_probe_attach :: proc(self: ^Forecast_Probe, cx: ^Probe_Cx) {
	forecast_probe_ensure_images(self, cx)
	features, ok := self.features.?
	if !ok || self.attached || !cx.map_.loader.document_loaded {
		return
	}
	probe_cx_add_source_json(
		cx,
		SOURCE,
		strings.concatenate(
			{`{"type":"geojson","attribution":"Weather data by Open-Meteo.com","data":`, features, `}`},
			context.temp_allocator,
		),
	)
	probe_cx_add_layer_json(cx, forecast_probe_layer_json(self, context.temp_allocator), nil)
	self.attached = true
	sheet_publish(&self.sheet, cx)
}

// The symbol layer's JSON, from `allocator`.
@(private = "file")
forecast_probe_layer_json :: proc(self: ^Forecast_Probe, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", LAYER},
		{"source", SOURCE},
		{"type", "symbol"},
		{
			"layout",
			object(
				{"icon-image", icon_image_expr(self.sheet.ids[:], self.hour)},
				{"icon-size", array("interpolate", array("linear"), array("zoom"), u64(1), 0.55, u64(5), 0.85)},
				{"text-field", text_field_expr(self.hour)},
				{"text-font", array("Noto Sans Regular")},
				{"text-size", u64(12)},
				{"text-anchor", "top"},
				{"text-offset", array(u64(0), 1.5)},
				{"text-line-height", 1.15},
				{"symbol-sort-key", array("get", "rank")},
			),
		},
		{"paint", object({"text-color", "#eef2f6"}, {"text-halo-color", "#1c2836"}, {"text-halo-width", 1.4})},
	)
	return serde_json.to_string(layer, allocator)
}

@(private = "file")
forecast_probe_show_hour :: proc(self: ^Forecast_Probe, hour: int, cx: ^Probe_Cx) {
	if hour == self.hour || hour >= len(self.hours) {
		return
	}
	self.hour = hour
	icon_image := icon_image_expr(self.sheet.ids[:], self.hour, context.temp_allocator)
	probe_cx_set_layer_property(cx, LAYER, "icon-image", serde_json.to_string(icon_image, context.temp_allocator))
	text_field := text_field_expr(self.hour, context.temp_allocator)
	probe_cx_set_layer_property(cx, LAYER, "text-field", serde_json.to_string(text_field, context.temp_allocator))
}

// "Wed 14:00 UTC" for the selected hour. Returns memory from `allocator`.
@(private = "file")
forecast_probe_hour_label :: proc(self: ^Forecast_Probe, allocator := context.allocator) -> string {
	if self.hour >= len(self.hours) {
		return strings.clone("", allocator)
	}
	time_ := self.hours[self.hour]
	days := [7]string{"Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"}
	day := days[support.rem_euclid(support.div_euclid(time_, 86_400), 7)]
	return fmt.aprintf("%s %02d:00 UTC", day, support.rem_euclid(time_, 86_400) / 3600, allocator = allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file")
icon_image_expr :: proc(ids: []string, hour: int, allocator := context.allocator) -> serde_json.Value {
	array :: serde_json.json_array
	context.allocator = allocator
	literal := make(serde_json.Array, 0, len(ids))
	for id in ids {
		append(&literal, serde_json.value_from_str(id))
	}
	return array("image", array("at", array("at", u64(hour), array("get", "icons")), array("literal", literal)))
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file")
text_field_expr :: proc(hour: int, allocator := context.allocator) -> serde_json.Value {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = allocator
	return array(
		"format",
		array("concat", array("to-string", array("at", u64(hour), array("get", "degrees"))), "°"),
		object({"font-scale", 1.3}, {"text-font", array("literal", array("Noto Sans Bold"))}),
		"\n",
		object(),
		array("get", "name"),
		object(),
	)
}

@(private = "file", rodata)
forecast_probe_vtable := Probe_VTable {
	meta = forecast_probe_meta,
	controls = forecast_probe_controls,
	activate = forecast_probe_activate,
	on_style_loaded = forecast_probe_on_style_loaded,
	on_fetch_result = forecast_probe_on_fetch_result,
	on_control = forecast_probe_on_control,
	needs_tick = forecast_probe_needs_tick,
	tick = forecast_probe_tick,
	deactivate = forecast_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Forecast_Probe, "probe")
		allocator := self.allocator
		forecast_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
forecast_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "forecast",
		title = "Forecast",
		icon = "cloud-sun",
		description = "Standard symbol icons and fill-pattern water from one GPU texture.",
		needs_tap = false,
		owns_style = true,
	}
}

@(private = "file")
forecast_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Forecast_Probe, "probe")
	controls := make([dynamic]Control, allocator)
	if len(self.hours) == 0 {
		status := "The forecast could not be loaded" if self.failed else "Loading the forecast…"
		append(&controls, control_stat("status", status, allocator))
		return controls[:]
	}
	append(
		&controls,
		control_slider_display(
			"hour",
			"Time",
			f64(self.hour),
			0.0,
			f64(len(self.hours) - 1),
			1.0,
			forecast_probe_hour_label(self, context.temp_allocator),
			allocator,
		),
		control_play("play", "Play", "Pause", self.playing, allocator),
		control_stat("credit", "Open-Meteo · Natural Earth", allocator),
	)
	return controls[:]
}

@(private = "file")
forecast_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Forecast_Probe, "probe")
	self.cities_request = probe_cx_fetch_json(cx, CITIES_URL)
	probe_cx_emit(cx, Lab_Effect_Set_Projection{nil})
	probe_cx_emit(
		cx,
		Lab_Effect_Load_Style_Json{json = forecast_probe_build_style_json(cx.effects.allocator), dark = true},
	)
	camera := mln_engine.Camera_Options {
		zoom    = 3.4,
		pitch   = 0.0,
		bearing = 0.0,
	}
	if center, err := mln_style.lat_lng_make(48.0, 9.0); err == nil {
		camera.center = center
	}
	probe_cx_camera(cx, {mode = .Jump, camera = camera})
}

@(private = "file")
forecast_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Forecast_Probe, "probe")
	self.images_registered = false
	self.attached = false
	forecast_probe_attach(self, cx)
}

@(private = "file")
forecast_probe_on_fetch_result :: proc(
	self: ^Probe,
	request_id: u64,
	body: string,
	err: Maybe(string),
	cx: ^Probe_Cx,
) -> bool {
	self := container_of(self, Forecast_Probe, "probe")
	if self.cities_request == request_id {
		self.cities_request = nil
		cities: [dynamic]Forecast_Probe_City
		ok := false
		if err == nil {
			cities, ok = parse_cities(body, self.allocator)
		}
		if ok {
			forecast_probe_clear_cities(self)
			delete(self.cities)
			self.cities = cities
			self.forecast_request = probe_cx_fetch_json(cx, forecast_probe_forecast_url(self, context.temp_allocator))
		} else {
			self.failed = true
		}
		return true
	}
	if self.forecast_request == request_id {
		self.forecast_request = nil
		self.failed = !(err == nil && forecast_probe_load_forecast(self, body))
		forecast_probe_attach(self, cx)
		return true
	}
	return false
}

@(private = "file")
forecast_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Forecast_Probe, "probe")
	switch id {
	case "play":
		#partial switch _ in value {
		case Control_Value_Trigger, bool:
			self.playing = !self.playing
			self.since_hour = 0.0
		}
	case "hour":
		if hour, ok := value.(f64); ok {
			self.playing = false
			forecast_probe_show_hour(self, support.saturating_cast(int, support.max_num(math.round(hour), 0.0)), cx)
		}
	}
}

@(private = "file")
forecast_probe_needs_tick :: proc(self: ^Probe) -> bool {
	self := container_of(self, Forecast_Probe, "probe")
	return self.images_registered && !self.failed
}

@(private = "file")
forecast_probe_tick :: proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Forecast_Probe, "probe")
	self.sheet.seconds += dt_ms / 1000.0
	if self.images_registered {
		sheet_publish(&self.sheet, cx)
	}
	if self.playing && len(self.hours) > 1 {
		self.since_hour += dt_ms / 1000.0
		if self.since_hour >= HOUR_SECONDS {
			// In `u64`: a host's `dt_ms` can saturate `steps`, and the sum must not
			// turn negative.
			steps := support.saturating_cast(u64, self.since_hour / HOUR_SECONDS)
			self.since_hour = math.mod(self.since_hour, HOUR_SECONDS)
			forecast_probe_show_hour(self, int((u64(self.hour) + steps) % u64(len(self.hours))), cx)
			return true
		}
	}
	return false
}

@(private = "file")
forecast_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Forecast_Probe, "probe")
	self.cities_request = nil
	self.forecast_request = nil
	if self.attached {
		probe_cx_remove_layer(cx, LAYER)
		probe_cx_remove_source(cx, SOURCE)
	}
	if self.images_registered {
		sheet_remove(&self.sheet, cx)
	}
	forecast_probe_clear_cities(self)
	clear(&self.hours)
	forecast_probe_clear_features(self)
	self.images_registered = false
	self.attached = false
	self.failed = false
	self.hour = 0
	self.playing = false
	self.since_hour = 0.0
	probe_cx_emit(cx, Lab_Effect_Restore_Catalog_Style{})
}
