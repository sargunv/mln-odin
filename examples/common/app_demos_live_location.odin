package mln_examples_common

// Showcase: "Live location" (`mln:plugins/location_puck`).
//
// Smooth per-frame simulated walk across the Brooklyn Bridge into Lower
// Manhattan, plus quick jumps to 3D Alps terrain and the Date Line. While
// following the puck, zoom and rotate gestures stay anchored on the camera
// center and panning unlocks Follow back to Free.

import "base:runtime"
import "core:math"
import "core:time"
import mln_engine "mln:engine"
import mln_location_puck "mln:plugins/location_puck"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
PUCK_LAYER :: "app-live-location-puck"
@(private = "file")
ROUTE_SOURCE :: "app-live-location-route"
@(private = "file")
ROUTE_LAYER :: "app-live-location-route-line"

// One-shot recenter ease duration when switching into Follow or Heading mode.
@(private = "file")
RECENTER_EASE_MS :: f64(280.0)

@(private = "file")
BROOKLYN_START :: [2]f64{-73.9901, 40.7003}

// Brooklyn Bridge pedestrian promenade waypoints into City Hall Park.
@(private = "file", rodata)
brooklyn_walk := [?][2]f64 {
	BROOKLYN_START,
	{-73.9922, 40.7019},
	{-73.9946, 40.7040},
	{-73.9969, 40.7061},
	{-73.9992, 40.7082},
	{-74.0014, 40.7102},
	{-74.0035, 40.7118},
	{-74.0056, 40.7128},
}

// Shortest signed angular difference `target - current` in `(-180, 180]`.
@(private = "file")
shortest_angle_delta :: proc(current_deg, target_deg: f64) -> f64 {
	return support.rem_euclid(target_deg - current_deg + 540.0, 360.0) - 180.0
}

@(private)
Live_Location :: struct {
	demo:          Demo,
	place:         string, // A constant.
	follow:        string, // A constant.
	signal:        string, // A constant.
	playing:       bool,
	position:      [2]f64,
	bearing:       f64,
	walk_progress: f64,
	// Remaining ms of a one-shot Ease onto the puck before per-frame Jump tracking takes over.
	recenter_ms:   f64,
}

@(private)
LIVE_LOCATION_DEFAULT :: Live_Location {
	place    = "brooklyn",
	follow   = "free",
	signal   = "strong",
	playing  = true,
	position = BROOKLYN_START,
	bearing  = 318.0,
}

@(private)
LIVE_LOCATION_INFO :: Demo_Info {
	id          = "live-location",
	title       = "Live location",
	icon        = "navigation",
	description = "Simulated walk across the Brooklyn Bridge or tap anywhere.",
	base        = Base_Current{},
}

@(private, require_results)
live_location_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(LIVE_LOCATION_DEFAULT, &live_location_vtable, allocator)
}

@(private = "file")
live_location_is_following :: proc(self: ^Live_Location) -> bool {
	return self.follow != "free"
}

@(private = "file")
live_location_accuracy_m :: proc(self: ^Live_Location) -> f64 {
	return 110.0 if self.signal == "weak" else 36.0
}

@(private = "file")
live_location_bearing_accuracy :: proc(self: ^Live_Location) -> f64 {
	return 75.0 if self.signal == "weak" else 32.0
}

// Returns memory from `allocator`.
@(private = "file")
live_location_route_json :: proc(allocator := context.allocator) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	source := object(
		{"type", "geojson"},
		{
			"data",
			object(
				{"type", "Feature"},
				{"geometry", object({"type", "LineString"}, {"coordinates", json_positions(brooklyn_walk[:])})},
				{"properties", object()},
			),
		},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private, require_results)
live_location_puck_layer_json :: proc(self: ^Live_Location, allocator := context.allocator) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", PUCK_LAYER},
		{"type", mln_location_puck.LAYER_TYPE},
		{
			"paint",
			object(
				{"puck-position", json_position(self.position)},
				{"puck-bearing", serde_json.value_from_f64(self.bearing)},
				{"puck-bearing-visible", true},
				{"puck-bearing-accuracy", live_location_bearing_accuracy(self)},
				{"puck-bearing-accuracy-radius", f64(68.0)},
				{"puck-accuracy-radius", live_location_accuracy_m(self)},
				{"puck-accuracy-border-width", f64(1.5)},
				{"puck-color", "#0F5C99"},
				{"puck-radius", f64(10.0)},
				{"puck-border-width", f64(2.5)},
				{"puck-shadow-radius", f64(14.0)},
				{"puck-perspective-compensation", f64(0.85)},
				{"puck-tilt-displacement", f64(4.0)},
			),
		},
	)
	return serde_json.to_string(layer, allocator)
}

@(private = "file")
live_location_attach :: proc(self: ^Live_Location, cx: ^Scene) {
	object :: serde_json.json_object
	scene_remove_layer(cx, PUCK_LAYER)
	scene_remove_layer(cx, ROUTE_LAYER)
	scene_remove_source(cx, ROUTE_SOURCE)

	if self.place == "brooklyn" {
		scene_add_source_json(cx, ROUTE_SOURCE, live_location_route_json(context.temp_allocator))
		route: string
		{
			context.allocator = context.temp_allocator
			route = serde_json.to_string(
				object(
					{"id", ROUTE_LAYER},
					{"type", "line"},
					{"source", ROUTE_SOURCE},
					{"layout", object({"line-cap", "round"}, {"line-join", "round"})},
					{
						"paint",
						object(
							{"line-color", "#0F5C99"},
							{"line-width", u64(4)},
							{"line-opacity", f64(0.45)},
							{"line-dasharray", serde_json.json_array(u64(2), u64(2))},
						),
					},
				),
			)
		}
		scene_add_layer_json(cx, route, nil)
	}

	scene_add_layer_json(cx, live_location_puck_layer_json(self, context.temp_allocator), nil)
}

@(private = "file")
live_location_sync_puck_layer :: proc(self: ^Live_Location, cx: ^Scene) {
	position := serde_json.to_string(json_position(self.position, context.temp_allocator), context.temp_allocator)
	scene_set_layer_property(cx, PUCK_LAYER, "puck-position", position)
	scene_set_layer_property(cx, PUCK_LAYER, "puck-bearing", fixed_text(self.bearing, 2))
}

@(private = "file")
live_location_sync_follow_camera :: proc(self: ^Live_Location, cx: ^Scene, ease: bool) {
	if !live_location_is_following(self) {
		return
	}
	center, err := mln_style.lat_lng_make(self.position[1], self.position[0])
	if err != nil {
		return
	}
	bearing: Maybe(f64)
	if self.follow == "heading" {
		bearing = scene_bearing_for_heading_at(cx, &center, self.bearing) or_else self.bearing
	}
	recenter :: time.Duration(RECENTER_EASE_MS) * time.Millisecond
	scene_camera(
		cx,
		{
			mode = .Ease if ease else .Jump,
			camera = {center = center, bearing = bearing},
			animation = mln_engine.Animation_Options{duration = recenter} if ease else {},
			phase = .None,
		},
	)
}

@(private = "file")
live_location_change_place :: proc(self: ^Live_Location, cx: ^Scene) {
	live_location_jump_to_place(self, cx)
	if !cx.state.loading {
		live_location_attach(self, cx)
	}
}

@(private = "file")
live_location_jump_to_place :: proc(self: ^Live_Location, cx: ^Scene) {
	lon, lat, zoom, pitch, bearing: f64
	switch self.place {
	case "alps":
		self.playing = false
		scene_load_catalog(cx, "liberty-3d")
		lon, lat, zoom, pitch, bearing = 7.7491, 46.0207, 13.4, 65.0, 215.0 // Zermatt / Matterhorn
	case "dateline":
		self.playing = false
		lon, lat, zoom, pitch, bearing = 179.96, -16.82, 11.2, 0.0, 90.0 // Taveuni 180° meridian
	case:
		self.walk_progress = 0.0
		self.playing = true
		start := brooklyn_walk[0]
		lon, lat, zoom, pitch, bearing = start[0], start[1], 14.6, 42.0, 318.0
	}
	self.position = {lon, lat}
	self.bearing = bearing
	self.recenter_ms = 0.0
	center, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		return
	}
	scene_camera(
		cx,
		{
			mode = .Fly,
			camera = {center = center, zoom = zoom, pitch = pitch, bearing = bearing},
			animation = {},
			phase = .None,
		},
	)
}

@(private = "file", rodata)
live_location_vtable := Demo_VTable {
	ui               = live_location_ui,
	open             = live_location_open,
	setup            = live_location_setup,
	close            = live_location_close,
	on_tap           = live_location_on_tap,
	on_camera_change = live_location_on_camera_change,
	needs_tick       = live_location_needs_tick,
	tick             = live_location_tick,
}

@(private = "file")
live_location_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Live_Location, "demo")
	hint := "Simulated GPS walk · Tap map to move puck"
	if live_location_is_following(self) {
		hint = "Simulated walk · Zoom stays centered · Pan to unlock"
	}
	play_label := "Walk Brooklyn Bridge" if self.place == "alps" else "Walk route"

	if playing, cx := ui_play(ui, "play", play_label, "Pause walk", self.playing); cx != nil {
		if !self.playing && self.place == "alps" {
			self.place = "brooklyn"
			live_location_change_place(self, cx)
		} else {
			self.playing = playing
		}
	}
	if cx := ui_choice(
		ui,
		"follow",
		"Camera",
		&self.follow,
		{{"free", "Free"}, {"follow", "Follow"}, {"heading", "Heading"}},
	); cx != nil {
		following := live_location_is_following(self)
		scene_emit(cx, Host_Request_Set_Center_Anchored_Zoom(following))
		if following {
			self.recenter_ms = RECENTER_EASE_MS
			live_location_sync_follow_camera(self, cx, true)
		} else {
			self.recenter_ms = 0.0
		}
	}
	if cx := ui_choice(ui, "signal", "GPS signal", &self.signal, {{"strong", "Strong"}, {"weak", "Weak"}}); cx != nil {
		scene_set_layer_property(cx, PUCK_LAYER, "puck-accuracy-radius", fixed_text(live_location_accuracy_m(self), 1))
		scene_set_layer_property(
			cx,
			PUCK_LAYER,
			"puck-bearing-accuracy",
			fixed_text(live_location_bearing_accuracy(self), 1),
		)
	}
	if cx := ui_choice(
		ui,
		"place",
		"Location",
		&self.place,
		{{"brooklyn", "Brooklyn"}, {"alps", "Alps 3D"}, {"dateline", "Date Line"}},
	); cx != nil {
		live_location_change_place(self, cx)
	}
	ui_stat(ui, "source", hint)
}

@(private = "file")
live_location_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Live_Location, "demo")
	scene_emit(cx, Host_Request_Set_Center_Anchored_Zoom(live_location_is_following(self)))
	live_location_jump_to_place(self, cx)
}

@(private = "file")
live_location_setup :: proc(self: ^Demo, cx: ^Scene) {
	live_location_attach(container_of(self, Live_Location, "demo"), cx)
}

@(private = "file")
live_location_on_tap :: proc(self: ^Demo, tap: Tap_Event, cx: ^Scene) {
	self := container_of(self, Live_Location, "demo")
	pos, ok := tap.lng_lat.?
	if !ok {
		return
	}
	next := [2]f64{pos.lon, pos.lat}
	d := next - self.position
	if support.hypot(d.x, d.y) > 1e-6 {
		self.bearing = support.rem_euclid(math.to_degrees(support.atan2(d.x, d.y)), 360.0)
	}
	self.position = next
	self.playing = false
	live_location_sync_puck_layer(self, cx)
	if live_location_is_following(self) {
		self.recenter_ms = RECENTER_EASE_MS
		live_location_sync_follow_camera(self, cx, true)
	}
}

@(private = "file")
live_location_on_camera_change :: proc(self: ^Demo, change: mln_engine.Camera_Change, cx: ^Scene) -> bool {
	self := container_of(self, Live_Location, "demo")
	if change.source != .Gesture {
		return false
	}
	if change.parts.pan && live_location_is_following(self) {
		self.follow = "free"
		self.recenter_ms = 0.0
		scene_emit(cx, Host_Request_Set_Center_Anchored_Zoom(false))
		return true
	}
	if change.parts.bearing && self.follow == "heading" {
		self.follow = "follow"
		self.recenter_ms = 0.0
		return true
	}
	return false
}

@(private = "file")
live_location_needs_tick :: proc(self: ^Demo) -> bool {
	return container_of(self, Live_Location, "demo").playing
}

@(private = "file")
live_location_tick :: proc(self: ^Demo, dt_ms: f64, cx: ^Scene) -> bool {
	self := container_of(self, Live_Location, "demo")
	dt_s := support.max_num(dt_ms / 1000.0, 0.0)
	if dt_s == 0.0 {
		return false
	}
	if self.recenter_ms > 0.0 {
		self.recenter_ms = support.max_num(self.recenter_ms - dt_ms, 0.0)
	}

	if self.place == "dateline" {
		lon := self.position[0] + dt_s * 0.08
		if lon > 180.0 {
			lon -= 360.0
		}
		self.position[0] = lon
		self.bearing = 90.0
	} else {
		walk := brooklyn_walk[:]
		segments := f64(len(walk) - 1)
		prev_progress := self.walk_progress
		self.walk_progress = math.mod(self.walk_progress + dt_s * 0.22, segments)
		idx := min(support.saturating_cast(int, math.floor(self.walk_progress)), len(walk) - 2)
		t := self.walk_progress - f64(idx)
		a := walk[idx]
		b := walk[idx + 1]
		d := b - a
		self.position = a + d * t
		target_bearing := support.rem_euclid(math.to_degrees(support.atan2(d.x, d.y)), 360.0)
		if self.walk_progress < prev_progress {
			// Loop wrapped back to start of bridge: snap heading cleanly.
			self.bearing = target_bearing
		} else {
			blend := 1.0 - math.exp(-dt_s * 6.0)
			self.bearing = support.rem_euclid(
				self.bearing + shortest_angle_delta(self.bearing, target_bearing) * blend,
				360.0,
			)
		}
	}

	live_location_sync_puck_layer(self, cx)
	if self.recenter_ms <= 0.0 {
		live_location_sync_follow_camera(self, cx, false)
	}
	return false
}

@(private = "file")
live_location_close :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Live_Location, "demo")
	self.playing = false
	self.recenter_ms = 0.0
	scene_emit(cx, Host_Request_Set_Center_Anchored_Zoom(false))
	scene_remove_layer(cx, PUCK_LAYER)
	scene_remove_layer(cx, ROUTE_LAYER)
	scene_remove_source(cx, ROUTE_SOURCE)
}
