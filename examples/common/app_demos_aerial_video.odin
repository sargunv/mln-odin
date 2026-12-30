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
import "core:strings"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BASE_STYLE :: "liberty-3d"

@(private)
VIDEO_SOURCE :: "lab-aerial-video"
@(private = "file")
VIDEO_LAYER :: "lab-aerial-video-layer"
@(private = "file")
OUTLINE_SOURCE :: "lab-aerial-outline"
@(private = "file")
OUTLINE_LAYER :: "lab-aerial-outline-layer"

@(private = "file")
DRONE_MP4_URL :: "https://static-assets.mapbox.com/mapbox-gl-js/drone.mp4"
@(private = "file")
DRONE_WEBM_URL :: "https://static-assets.mapbox.com/mapbox-gl-js/drone.webm"

// Length of the Pacifica drone clip in seconds.
@(private = "file")
CLIP_DURATION_S :: f64(19.7)
// Update the timeline slider readout at 5 Hz while playing.
@(private = "file")
UI_STEPS_PER_SECOND :: f64(5.0)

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

// Make it with `aerial_video_probe_default`; free it with
// `aerial_video_probe_destroy`.
@(private)
Aerial_Video_Probe :: struct {
	probe:                 Probe,
	playing:               bool,
	position_s:            f64,
	last_frame_generation: u64,
	footprint:             string, // Owned.
	opacity:               f64,
	show_outline:          bool,
	under_labels:          bool,
	allocator:             runtime.Allocator,
}

@(private)
aerial_video_probe_destroy :: proc(self: ^Aerial_Video_Probe) {
	delete(self.footprint, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `aerial_video_probe_destroy`.
@(private, require_results)
aerial_video_probe_default :: proc(allocator := context.allocator) -> Aerial_Video_Probe {
	return Aerial_Video_Probe {
		probe = {vtable = &aerial_video_probe_vtable},
		playing = true,
		footprint = strings.clone("anchored", allocator),
		opacity = 0.95,
		show_outline = true,
		under_labels = true,
		allocator = allocator,
	}
}

@(private = "file")
aerial_video_probe_current_coords :: proc(self: ^Aerial_Video_Probe) -> [4][2]f64 {
	return footprint_coords(self.footprint, self.position_s)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_probe_video_source_json :: proc(self: ^Aerial_Video_Probe, allocator := context.allocator) -> string {
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	coords := aerial_video_probe_current_coords(self)
	source := serde_json.json_object(
		{"type", "video"},
		{"urls", serde_json.json_array(DRONE_MP4_URL, DRONE_WEBM_URL)},
		{"coordinates", json_positions(coords[:])},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_probe_video_layer_json :: proc(self: ^Aerial_Video_Probe, allocator := context.allocator) -> string {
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
aerial_video_probe_outline_geojson :: proc(coords: [4][2]f64, allocator := context.allocator) -> serde_json.Value {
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
aerial_video_probe_outline_source_json :: proc(self: ^Aerial_Video_Probe, allocator := context.allocator) -> string {
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	source := serde_json.json_object(
		{"type", "geojson"},
		{"synchronousUpdate", true},
		{"data", aerial_video_probe_outline_geojson(aerial_video_probe_current_coords(self))},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private, require_results)
aerial_video_probe_outline_layer_json :: proc(self: ^Aerial_Video_Probe, allocator := context.allocator) -> string {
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
aerial_video_probe_clear_all :: proc(cx: ^Probe_Cx) {
	probe_cx_remove_layer(cx, OUTLINE_LAYER)
	probe_cx_remove_layer(cx, VIDEO_LAYER)
	probe_cx_remove_source(cx, OUTLINE_SOURCE)
	probe_cx_remove_source(cx, VIDEO_SOURCE)
}

@(private = "file")
aerial_video_probe_add_layers :: proc(self: ^Aerial_Video_Probe, cx: ^Probe_Cx) {
	video_layer := aerial_video_probe_video_layer_json(self, context.temp_allocator)
	outline_layer := aerial_video_probe_outline_layer_json(self, context.temp_allocator)
	if self.under_labels {
		probe_cx_add_layer_json_before_labels(cx, video_layer, label_insert_before[:])
		probe_cx_add_layer_json_before_labels(cx, outline_layer, label_insert_before[:])
	} else {
		probe_cx_add_layer_json(cx, video_layer, nil)
		probe_cx_add_layer_json(cx, outline_layer, nil)
	}
}

@(private = "file")
aerial_video_probe_sync_playback :: proc(self: ^Aerial_Video_Probe, cx: ^Probe_Cx) {
	pos, _ := support.duration_try_from_secs_f64(self.position_s)
	if self.playing {
		if self.position_s > 0.0 {
			probe_cx_video_seek(cx, VIDEO_SOURCE, pos)
		}
		probe_cx_video_play(cx, VIDEO_SOURCE)
	} else {
		probe_cx_video_pause(cx, VIDEO_SOURCE)
		probe_cx_video_seek(cx, VIDEO_SOURCE, pos)
	}
}

// Whether the video shows another frame, and whether the timeline's readout
// changed with it.
@(private = "file")
aerial_video_probe_sync_time_from_video :: proc(
	self: ^Aerial_Video_Probe,
	cx: ^Probe_Cx,
) -> (
	frame_changed, ui_changed: bool,
) {
	generation, time_, ok := probe_cx_video_frame_time(cx, VIDEO_SOURCE)
	if !ok || generation == self.last_frame_generation {
		return false, false
	}
	self.last_frame_generation = generation
	prev_step := math.floor(self.position_s * UI_STEPS_PER_SECOND)
	self.position_s = support.clamp_nan(time_, 0.0, CLIP_DURATION_S)
	next_step := math.floor(self.position_s * UI_STEPS_PER_SECOND)
	return true, next_step != prev_step
}

@(private = "file")
aerial_video_probe_attach :: proc(self: ^Aerial_Video_Probe, cx: ^Probe_Cx) {
	aerial_video_probe_clear_all(cx)
	self.last_frame_generation = 0
	probe_cx_add_source_json(cx, VIDEO_SOURCE, aerial_video_probe_video_source_json(self, context.temp_allocator))
	probe_cx_add_source_json(cx, OUTLINE_SOURCE, aerial_video_probe_outline_source_json(self, context.temp_allocator))
	aerial_video_probe_add_layers(self, cx)
	aerial_video_probe_sync_playback(self, cx)
}

@(private = "file")
aerial_video_probe_apply_coordinates :: proc(self: ^Aerial_Video_Probe, cx: ^Probe_Cx) {
	coords := aerial_video_probe_current_coords(self)
	lat_lngs, ok := to_lat_lngs(coords)
	if !ok {
		return
	}
	ring := make([dynamic]geojson.Position, 0, 5, self.allocator)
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
	outline_data, _ := mln_builtins.create_geojson_data(outline, options, self.allocator)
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
aerial_video_probe_vtable := Probe_VTable {
	meta = aerial_video_probe_meta,
	controls = aerial_video_probe_controls,
	activate = aerial_video_probe_activate,
	on_style_loaded = aerial_video_probe_on_style_loaded,
	on_control = aerial_video_probe_on_control,
	needs_tick = aerial_video_probe_needs_tick,
	tick = aerial_video_probe_tick,
	deactivate = aerial_video_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Aerial_Video_Probe, "probe")
		allocator := self.allocator
		aerial_video_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
aerial_video_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "aerial-video",
		title = "Aerial video",
		icon = "video",
		description = "Georeferenced drone footage draped over 3D coastal terrain.",
		needs_tap = false,
		owns_style = false,
	}
}

@(private = "file")
aerial_video_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Aerial_Video_Probe, "probe")
	context.allocator = allocator
	footprints := make([dynamic]Segment_Option)
	append(
		&footprints,
		segment_option_make("anchored", "Anchored"),
		segment_option_make("oblique", "Oblique"),
		segment_option_make("sweep", "Moving"),
	)
	opacity_percent := support.saturating_cast(i32, math.round(self.opacity * 100.0))
	controls := make([dynamic]Control)
	append(
		&controls,
		control_play("playback", "Play", "Pause", self.playing),
		control_slider_display(
			"timeline",
			"Timeline",
			self.position_s,
			0.0,
			CLIP_DURATION_S,
			0.1,
			fmt.tprintf("%s s", fixed_text(self.position_s, 1)),
		),
		control_segmented("footprint", "Footprint", self.footprint, footprints[:]),
		control_slider_display(
			"opacity",
			"Opacity",
			self.opacity,
			0.2,
			1.0,
			0.05,
			fmt.tprintf("%d%%", opacity_percent),
		),
		control_switch("outline", "Show corner frame", self.show_outline),
		control_switch("under-labels", "Under labels", self.under_labels),
		control_stat("info", "Pacifica, California · MP4 + WebM draped on 3D terrain"),
	)
	return controls[:]
}

@(private = "file")
aerial_video_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Aerial_Video_Probe, "probe")
	probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style(BASE_STYLE))
	aerial_video_probe_attach(self, cx)
	if center, err := mln_style.lat_lng_make(37.5629, -122.5145); err == nil {
		probe_cx_camera(
			cx,
			{
				mode = .Ease,
				camera = {center = center, zoom = 16.2, pitch = 58.0, bearing = 35.0, roll = 0.0},
				animation = {duration = 800 * time.Millisecond},
			},
		)
	}
}

@(private = "file")
aerial_video_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	aerial_video_probe_attach(container_of(self, Aerial_Video_Probe, "probe"), cx)
}

@(private = "file")
aerial_video_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Aerial_Video_Probe, "probe")
	switch id {
	case "playback":
		if playing, ok := value.(bool); ok && self.playing != playing {
			if !playing {
				frame_changed, _ := aerial_video_probe_sync_time_from_video(self, cx)
				if frame_changed && self.footprint == "sweep" {
					aerial_video_probe_apply_coordinates(self, cx)
				}
			}
			self.playing = playing
			if self.playing {
				probe_cx_video_play(cx, VIDEO_SOURCE)
			} else {
				probe_cx_video_pause(cx, VIDEO_SOURCE)
			}
		}
	case "timeline":
		if pos, ok := value.(f64); ok {
			self.position_s = support.clamp_nan(pos, 0.0, CLIP_DURATION_S)
			self.last_frame_generation = probe_cx_video_frame_generation(cx, VIDEO_SOURCE)
			target, _ := support.duration_try_from_secs_f64(self.position_s)
			probe_cx_video_seek(cx, VIDEO_SOURCE, target)
			if self.footprint == "sweep" {
				aerial_video_probe_apply_coordinates(self, cx)
			}
		}
	case "footprint":
		if mode, ok := value.(string); ok {
			switch mode {
			case "anchored", "oblique", "sweep":
				if self.footprint != mode {
					probe_set_string(&self.footprint, mode, self.allocator)
					aerial_video_probe_apply_coordinates(self, cx)
				}
			}
		}
	case "opacity":
		if opacity, ok := value.(f64); ok {
			self.opacity = support.clamp_nan(opacity, 0.2, 1.0)
			value_json := serde_json.to_string(serde_json.value_from_f64(self.opacity), context.temp_allocator)
			probe_cx_set_layer_property(cx, VIDEO_LAYER, "raster-opacity", value_json)
		}
	case "outline":
		if show, ok := value.(bool); ok && self.show_outline != show {
			self.show_outline = show
			visibility := `"visible"` if self.show_outline else `"none"`
			probe_cx_set_layer_property(cx, OUTLINE_LAYER, "visibility", visibility)
		}
	case "under-labels":
		if under_labels, ok := value.(bool); ok && self.under_labels != under_labels {
			self.under_labels = under_labels
			probe_cx_remove_layer(cx, OUTLINE_LAYER)
			probe_cx_remove_layer(cx, VIDEO_LAYER)
			aerial_video_probe_add_layers(self, cx)
		}
	}
}

@(private = "file")
aerial_video_probe_needs_tick :: proc(self: ^Probe) -> bool {
	return container_of(self, Aerial_Video_Probe, "probe").playing
}

@(private = "file")
aerial_video_probe_tick :: proc(self: ^Probe, _: f64, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Aerial_Video_Probe, "probe")
	if !self.playing {
		return false
	}
	frame_changed, ui_changed := aerial_video_probe_sync_time_from_video(self, cx)
	if frame_changed && self.footprint == "sweep" {
		aerial_video_probe_apply_coordinates(self, cx)
	}
	return ui_changed
}

@(private = "file")
aerial_video_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Aerial_Video_Probe, "probe")
	self.last_frame_generation = 0
	aerial_video_probe_clear_all(cx)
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

// Replaces the owned string `field`, from `allocator`, with a copy of `value`,
// which may be lent from it.
@(private)
probe_set_string :: proc(field: ^string, value: string, allocator: runtime.Allocator) {
	copied := strings.clone(value, allocator)
	delete(field^, allocator)
	field^ = copied
}
