package mln_examples_common

// Showcase: "Aerial video" (drone video over 3D terrain with live corner updates).
//
// Drapes the Pacifica, California drone loop (MP4 + WebM multi-URL fallback)
// onto Liberty's 3D terrain, with anchored, oblique (perspective trapezoid),
// and continuously moving footprint modes updated via
// `mln_style.video_source_type_set_coordinates`.

import "base:runtime"
import "core:fmt"
import "core:math"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BASE_STYLE :: "liberty-3d"

@(private)
VIDEO_SOURCE :: "app-aerial-video"
@(private = "file")
VIDEO_LAYER :: "app-aerial-video-layer"
@(private = "file")
OUTLINE_SOURCE :: "app-aerial-outline"
@(private = "file")
OUTLINE_LAYER :: "app-aerial-outline-layer"

@(private = "file")
DRONE_MP4_URL :: "https://static-assets.mapbox.com/mapbox-gl-js/drone.mp4"
@(private = "file")
DRONE_WEBM_URL :: "https://static-assets.mapbox.com/mapbox-gl-js/drone.webm"

// Length of the Pacifica drone clip in seconds.
@(private = "file")
CLIP_DURATION_S :: f64(19.7)
// Canonical georeferenced corners of the Pacifica drone clip (clockwise from top-left).
@(private = "file")
ANCHORED_COORDS :: [4][2]f64 {
	{-122.515_963_912_010_19, 37.562_388_167_660_53},
	{-122.514_676_451_683_04, 37.564_101_833_129_65},
	{-122.513_093_948_364_26, 37.563_391_708_549_425},
	{-122.514_231_204_986_57, 37.561_618_493_666_71},
}

@(private = "file", rodata)
label_insert_before := [?]string{"boundary_3", "waterway_line_label", "road_label", "poi_r20", "place_other"}

// Builds the 4-corner quad `[top_left, top_right, bottom_right, bottom_left]`
// for the active footprint mode and clip position.
@(private, require_results)
footprint_coords :: proc(mode: string, position_s: f64) -> [4][2]f64 {
	switch mode {
	case "oblique":
		return oblique_coords()
	case "sweep":
		return sweep_coords(position_s / CLIP_DURATION_S)
	}
	return ANCHORED_COORDS
}

// Foreshortened camera-frustum trapezoid centered on the Pacifica ridge so
// projective warping over 3D terrain is clearly visible.
@(private = "file")
oblique_coords :: proc() -> [4][2]f64 {
	coords := ANCHORED_COORDS
	tl, tr, br, bl := coords[0], coords[1], coords[2], coords[3]
	top_mid := [2]f64{support.midpoint(tl[0], tr[0]), support.midpoint(tl[1], tr[1])}
	bot_mid := [2]f64{support.midpoint(bl[0], br[0]), support.midpoint(bl[1], br[1])}
	top_half := (tr - tl) * 0.5
	bot_half := (br - bl) * 0.5
	forward := top_mid - bot_mid

	far_center := top_mid + forward * 0.35
	near_center := bot_mid - forward * 0.1

	return {
		far_center - top_half * 1.45,
		far_center + top_half * 1.45,
		near_center + bot_half * 0.55,
		near_center - bot_half * 0.55,
	}
}

// Smoothly glides and banks the 4-corner quad along a closed coastal flight
// loop synchronized with `phase` in `[0, 1)`.
@(private = "file")
sweep_coords :: proc(phase: f64) -> [4][2]f64 {
	theta := support.rem_euclid(phase, 1.0) * math.TAU
	anchored := ANCHORED_COORDS
	center: [2]f64
	for p in anchored {
		center += p
	}
	center *= 0.25
	// Figure-eight flight path hugging the coastal hills around Pacifica.
	sin_theta, cos_theta := support.sin_cos(theta)
	offset_lon := 0.0020 * sin_theta
	offset_lat := 0.0014 * math.sin(2.0 * theta)
	cos_lat := math.cos(math.to_radians(center[1]))
	bank := 0.35 * cos_theta
	sin_b, cos_b := support.sin_cos(bank)

	coords: [4][2]f64
	for p, i in anchored {
		dx := (p[0] - center[0]) * cos_lat
		dy := p[1] - center[1]
		rx := dx * cos_b - dy * sin_b
		ry := dx * sin_b + dy * cos_b
		coords[i] = {center[0] + offset_lon + rx / cos_lat, center[1] + offset_lat + ry}
	}
	return coords
}

@(private = "file")
to_lat_lngs :: proc(coords: [4][2]f64) -> (corners: [4]mln_style.Lat_Lng, ok: bool) {
	lat_lngs: [4]mln_style.Lat_Lng
	for p, i in coords {
		lat_lng, err := mln_style.lat_lng_make(p[1], p[0])
		if err != nil {
			return {}, false
		}
		lat_lngs[i] = lat_lng
	}
	return lat_lngs, true
}

@(private)
Aerial_Video :: struct {
	demo:         Demo,
	playback:     Playback,
	footprint:    string, // A constant.
	opacity:      f64,
	show_outline: bool,
	under_labels: bool,
}

@(private, require_results)
aerial_video_default :: proc() -> Aerial_Video {
	return Aerial_Video {
		playback = playback_make(CLIP_DURATION_S),
		footprint = "anchored",
		opacity = 0.95,
		show_outline = true,
		under_labels = true,
	}
}

@(private)
AERIAL_VIDEO_INFO :: Demo_Info {
	id          = "aerial-video",
	title       = "Aerial video",
	icon        = "video",
	description = "Georeferenced drone footage draped over 3D coastal terrain.",
	base        = Base_Catalog(BASE_STYLE),
}

@(private, require_results)
aerial_video_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(aerial_video_default(), &aerial_video_vtable, allocator)
}

@(private = "file")
aerial_video_current_coords :: proc(self: ^Aerial_Video) -> [4][2]f64 {
	return footprint_coords(self.footprint, self.playback.position)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_video_source_json :: proc(self: ^Aerial_Video, allocator := context.allocator) -> string {
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	coords := aerial_video_current_coords(self)
	source := serde_json.json_object(
		{"type", "video"},
		{"urls", serde_json.json_array(DRONE_MP4_URL, DRONE_WEBM_URL)},
		{"coordinates", json_positions(coords[:])},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_video_layer_json :: proc(self: ^Aerial_Video, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", VIDEO_LAYER},
		{"type", "raster"},
		{"source", VIDEO_SOURCE},
		{
			"paint",
			object({"raster-opacity", serde_json.value_from_f64(self.opacity)}, {"raster-fade-duration", u64(0)}),
		},
	)
	return serde_json.to_string(layer, allocator)
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file")
aerial_video_outline_geojson :: proc(coords: [4][2]f64, allocator := context.allocator) -> serde_json.Value {
	object :: serde_json.json_object
	context.allocator = allocator
	ring := [5][2]f64{coords[0], coords[1], coords[2], coords[3], coords[0]}
	return object(
		{"type", "FeatureCollection"},
		{
			"features",
			serde_json.json_array(
				object(
					{"type", "Feature"},
					{"geometry", object({"type", "LineString"}, {"coordinates", json_positions(ring[:])})},
					{"properties", object()},
				),
			),
		},
	)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_outline_source_json :: proc(self: ^Aerial_Video, allocator := context.allocator) -> string {
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	source := serde_json.json_object(
		{"type", "geojson"},
		{"synchronousUpdate", true},
		{"data", aerial_video_outline_geojson(aerial_video_current_coords(self))},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_outline_layer_json :: proc(self: ^Aerial_Video, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", OUTLINE_LAYER},
		{"type", "line"},
		{"source", OUTLINE_SOURCE},
		{"layout", object({"visibility", "visible" if self.show_outline else "none"})},
		{
			"paint",
			object(
				{"line-color", "#ffffff"},
				{"line-width", f64(2.0)},
				{"line-opacity", f64(0.9)},
				{"line-dasharray", serde_json.json_array(u64(3), u64(2))},
			),
		},
	)
	return serde_json.to_string(layer, allocator)
}

@(private = "file")
aerial_video_clear_all :: proc(cx: ^Scene) {
	scene_remove_layer(cx, OUTLINE_LAYER)
	scene_remove_layer(cx, VIDEO_LAYER)
	scene_remove_source(cx, OUTLINE_SOURCE)
	scene_remove_source(cx, VIDEO_SOURCE)
}

@(private = "file")
aerial_video_add_layers :: proc(self: ^Aerial_Video, cx: ^Scene) {
	video_layer := aerial_video_video_layer_json(self, context.temp_allocator)
	outline_layer := aerial_video_outline_layer_json(self, context.temp_allocator)
	if self.under_labels {
		scene_add_layer_json_before_labels(cx, video_layer, label_insert_before[:])
		scene_add_layer_json_before_labels(cx, outline_layer, label_insert_before[:])
	} else {
		scene_add_layer_json(cx, video_layer, nil)
		scene_add_layer_json(cx, outline_layer, nil)
	}
}

@(private = "file")
aerial_video_attach :: proc(self: ^Aerial_Video, cx: ^Scene) {
	aerial_video_clear_all(cx)
	scene_add_source_json(cx, VIDEO_SOURCE, aerial_video_video_source_json(self, context.temp_allocator))
	scene_add_source_json(cx, OUTLINE_SOURCE, aerial_video_outline_source_json(self, context.temp_allocator))
	aerial_video_add_layers(self, cx)
	playback_attach(&self.playback, cx, {VIDEO_SOURCE})
}

@(private = "file")
aerial_video_apply_coordinates :: proc(self: ^Aerial_Video, cx: ^Scene) {
	coords := aerial_video_current_coords(self)
	lat_lngs, ok := to_lat_lngs(coords)
	if !ok {
		return
	}
	ring := make([dynamic]geojson.Position, 0, 5, self.demo.allocator)
	for p in coords {
		append(&ring, geojson.position_from_array2_f64(p))
	}
	append(&ring, geojson.position_from_array2_f64(coords[0]))
	outline := geojson.Geometry {
		value = geojson.Geometry_Value_Line_String{coordinates = ring},
	}
	options := mln_style.geo_json_options_default_options()
	defer support.arc_release(options)
	// nil for an outline that can't be tiled.
	outline_data, _ := mln_builtins.create_geojson_data(outline, options, self.demo.allocator)
	defer mln_builtins.geo_json_data_release(outline_data)
	edit, err := mln_engine.map_edit_loaded_style(cx.map_)
	if err == nil {
		coordinates := mln_style.video_source_type_set_coordinates(VIDEO_SOURCE, lat_lngs, edit.style.allocator)
		err = mln_style.style_apply(edit.style, coordinates)
	}
	if err == nil && outline_data != nil {
		moved := outline_data
		outline_data = nil
		_ = mln_style.style_apply(edit.style, mln_builtins.set_data(OUTLINE_SOURCE, moved, edit.style.allocator))
	}
	log_err(err)
}

@(private = "file", rodata)
aerial_video_vtable := Demo_VTable {
	ui         = aerial_video_ui,
	open       = aerial_video_open,
	setup      = aerial_video_setup,
	close      = aerial_video_close,
	needs_tick = aerial_video_needs_tick,
	tick       = aerial_video_tick,
}

@(private = "file")
aerial_video_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Aerial_Video, "demo")
	if cx := playback_ui(&self.playback, ui, {VIDEO_SOURCE}); cx != nil && self.footprint == "sweep" {
		aerial_video_apply_coordinates(self, cx)
	}
	if cx := ui_choice(
		ui,
		"footprint",
		"Footprint",
		&self.footprint,
		{{"anchored", "Anchored"}, {"oblique", "Oblique"}, {"sweep", "Moving"}},
	); cx != nil {
		aerial_video_apply_coordinates(self, cx)
	}
	if opacity, cx := ui_slider_display(
		ui,
		"opacity",
		"Opacity",
		self.opacity,
		0.2,
		1.0,
		0.05,
		fmt.tprintf("%d%%", support.saturating_cast(i32, math.round(self.opacity * 100.0))),
	); cx != nil {
		self.opacity = opacity
		value_json := serde_json.to_string(serde_json.value_from_f64(self.opacity), context.temp_allocator)
		scene_set_layer_property(cx, VIDEO_LAYER, "raster-opacity", value_json)
	}
	if cx := ui_switch(ui, "outline", "Show corner frame", &self.show_outline); cx != nil {
		visibility := `"visible"` if self.show_outline else `"none"`
		scene_set_layer_property(cx, OUTLINE_LAYER, "visibility", visibility)
	}
	if cx := ui_switch(ui, "under-labels", "Under labels", &self.under_labels); cx != nil {
		scene_remove_layer(cx, OUTLINE_LAYER)
		scene_remove_layer(cx, VIDEO_LAYER)
		aerial_video_add_layers(self, cx)
	}
	ui_stat(ui, "info", "Pacifica, California · MP4 + WebM draped on 3D terrain")
}

@(private = "file")
aerial_video_open :: proc(self: ^Demo, cx: ^Scene) {
	scene_ease_to(cx, 37.5629, -122.5145, 16.2, 58.0, 35.0)
}

@(private = "file")
aerial_video_setup :: proc(self: ^Demo, cx: ^Scene) {
	aerial_video_attach(container_of(self, Aerial_Video, "demo"), cx)
}

@(private = "file")
aerial_video_needs_tick :: proc(self: ^Demo) -> bool {
	return container_of(self, Aerial_Video, "demo").playback.playing
}

@(private = "file")
aerial_video_tick :: proc(self: ^Demo, _: f64, cx: ^Scene) -> bool {
	self := container_of(self, Aerial_Video, "demo")
	previous := self.playback.position
	ui_changed := playback_advance(&self.playback, cx, VIDEO_SOURCE)
	if previous != self.playback.position && self.footprint == "sweep" {
		aerial_video_apply_coordinates(self, cx)
	}
	return ui_changed
}

@(private = "file")
aerial_video_close :: proc(self: ^Demo, cx: ^Scene) {
	aerial_video_clear_all(cx)
}

// A position's JSON, longitude first. Returns memory from `allocator`; free it
// with `serde_json.value_destroy`.
@(private)
json_position :: proc(p: [2]f64, allocator := context.allocator) -> serde_json.Value {
	return serde_json.json_array(
		serde_json.value_from_f64(p[0]),
		serde_json.value_from_f64(p[1]),
		allocator = allocator,
	)
}

// The JSON array of positions. Returns memory from `allocator`; free it with
// `serde_json.value_destroy`.
@(private)
json_positions :: proc(points: [][2]f64, allocator := context.allocator) -> serde_json.Value {
	array := make(serde_json.Array, 0, len(points), allocator)
	for p in points {
		append(&array, json_position(p, allocator))
	}
	return array
}
