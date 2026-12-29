package mln_examples_common

// Showcase: "Live location" (`mln:plugins/location_puck`).
//
// Smooth per-frame simulated walk across the Brooklyn Bridge into Lower
// Manhattan, plus quick jumps to 3D Alps terrain and the Date Line. While
// following the puck, zoom and rotate gestures stay anchored on the camera
// center and panning unlocks Follow back to Free.

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_location_puck "mln:plugins/location_puck"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
PUCK_LAYER :: "lab-live-location-puck"
@(private = "file")
ROUTE_SOURCE :: "lab-live-location-route"
@(private = "file")
ROUTE_LAYER :: "lab-live-location-route-line"

// One-shot recenter ease duration when switching into Follow or Heading mode.
@(private = "file")
RECENTER_EASE_MS :: f64(280.0)

// Brooklyn Bridge pedestrian promenade waypoints into City Hall Park.
@(private = "file", rodata)
brooklyn_walk := [?][2]f64 {
	{-73.9901, 40.7003},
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

// Make it with `live_location_probe_default`; free it with
// `live_location_probe_destroy`.
@(private)
Live_Location_Probe :: struct {
	probe:         Probe,
	place:         string, // Owned.
	follow:        string, // Owned.
	signal:        string, // Owned.
	playing:       bool,
	position:      [2]f64,
	bearing:       f64,
	walk_progress: f64,
	// Remaining ms of a one-shot Ease onto the puck before per-frame Jump tracking takes over.
	recenter_ms:   f64,
	allocator:     runtime.Allocator,
}

@(private)
live_location_probe_destroy :: proc(self: ^Live_Location_Probe) {
	delete(self.place, self.allocator)
	delete(self.follow, self.allocator)
	delete(self.signal, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `live_location_probe_destroy`.
@(private, require_results)
live_location_probe_default :: proc(allocator := context.allocator) -> Live_Location_Probe {
	return {
		probe = {vtable = &live_location_probe_vtable},
		place = strings.clone("brooklyn", allocator),
		follow = strings.clone("free", allocator),
		signal = strings.clone("strong", allocator),
		playing = true,
		position = brooklyn_walk[0],
		bearing = 318.0,
		walk_progress = 0.0,
		recenter_ms = 0.0,
		allocator = allocator,
	}
}

@(private = "file")
live_location_probe_is_following :: proc(self: ^Live_Location_Probe) -> bool {
	return self.follow != "free"
}

@(private = "file")
live_location_probe_accuracy_m :: proc(self: ^Live_Location_Probe) -> f64 {
	return 110.0 if self.signal == "weak" else 36.0
}

@(private = "file")
live_location_probe_bearing_accuracy :: proc(self: ^Live_Location_Probe) -> f64 {
	return 75.0 if self.signal == "weak" else 32.0
}

// Returns memory from `allocator`.
@(private = "file")
live_location_probe_route_json :: proc(allocator := context.allocator) -> string {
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
live_location_probe_puck_layer_json :: proc(self: ^Live_Location_Probe, allocator := context.allocator) -> string {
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
				{"puck-bearing-accuracy", live_location_probe_bearing_accuracy(self)},
				{"puck-bearing-accuracy-radius", f64(68.0)},
				{"puck-accuracy-radius", live_location_probe_accuracy_m(self)},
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
live_location_probe_attach :: proc(self: ^Live_Location_Probe, cx: ^Probe_Cx) {
	object :: serde_json.json_object
	probe_cx_remove_layer(cx, PUCK_LAYER)
	probe_cx_remove_layer(cx, ROUTE_LAYER)
	probe_cx_remove_source(cx, ROUTE_SOURCE)

	if self.place == "brooklyn" {
		probe_cx_add_source_json(cx, ROUTE_SOURCE, live_location_probe_route_json(context.temp_allocator))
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
		probe_cx_add_layer_json(cx, route, nil)
	}

	probe_cx_add_layer_json(cx, live_location_probe_puck_layer_json(self, context.temp_allocator), nil)
}

@(private = "file")
live_location_probe_sync_puck_layer :: proc(self: ^Live_Location_Probe, cx: ^Probe_Cx) {
	position := serde_json.to_string(json_position(self.position, context.temp_allocator), context.temp_allocator)
	probe_cx_set_layer_property(cx, PUCK_LAYER, "puck-position", position)
	probe_cx_set_layer_property(cx, PUCK_LAYER, "puck-bearing", fixed_text(self.bearing, 2))
}

@(private = "file")
live_location_probe_sync_follow_camera :: proc(self: ^Live_Location_Probe, cx: ^Probe_Cx, ease: bool) {
	if !live_location_probe_is_following(self) {
		return
	}
	center, err := mln_style.lat_lng_make(self.position[1], self.position[0])
	if err != nil {
		return
	}
	bearing: Maybe(f64)
	if self.follow == "heading" {
		bearing = probe_cx_bearing_for_heading_at(cx, &center, self.bearing) or_else self.bearing
	}
	recenter :: time.Duration(RECENTER_EASE_MS) * time.Millisecond
	probe_cx_camera(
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
live_location_probe_jump_to_place :: proc(self: ^Live_Location_Probe, cx: ^Probe_Cx) {
	lon, lat, zoom, pitch, bearing: f64
	switch self.place {
	case "alps":
		self.playing = false
		probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style("liberty-3d"))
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
	live_location_probe_attach(self, cx)
	center, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		return
	}
	probe_cx_camera(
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
live_location_probe_vtable := Probe_VTable {
	meta = live_location_probe_meta,
	controls = live_location_probe_controls,
	activate = live_location_probe_activate,
	on_style_loaded = live_location_probe_on_style_loaded,
	on_control = live_location_probe_on_control,
	on_tap = live_location_probe_on_tap,
	on_camera_change = live_location_probe_on_camera_change,
	needs_tick = live_location_probe_needs_tick,
	tick = live_location_probe_tick,
	deactivate = live_location_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Live_Location_Probe, "probe")
		allocator := self.allocator
		live_location_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
live_location_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "live-location",
		title = "Live location",
		icon = "navigation",
		description = "Simulated walk across the Brooklyn Bridge or tap anywhere.",
		needs_tap = true,
		owns_style = false,
	}
}

@(private = "file")
live_location_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Live_Location_Probe, "probe")
	context.allocator = allocator
	hint := "Simulated GPS walk · Tap map to move puck"
	if live_location_probe_is_following(self) {
		hint = "Simulated walk · Zoom stays centered · Pan to unlock"
	}
	play_label := "Walk Brooklyn Bridge" if self.place == "alps" else "Walk route"
	follows := make([dynamic]Segment_Option)
	append(
		&follows,
		segment_option_with_icon(segment_option_make("free", "Free"), "hand"),
		segment_option_with_icon(segment_option_make("follow", "Follow"), "locate-fixed"),
		segment_option_with_icon(segment_option_make("heading", "Heading"), "navigation"),
	)
	signals := make([dynamic]Segment_Option)
	append(&signals, segment_option_make("strong", "Strong"), segment_option_make("weak", "Weak"))
	places := make([dynamic]Segment_Option)
	append(
		&places,
		segment_option_make("brooklyn", "Brooklyn"),
		segment_option_make("alps", "Alps 3D"),
		segment_option_make("dateline", "Date Line"),
	)
	controls := make([dynamic]Control)
	append(
		&controls,
		control_play("play", play_label, "Pause walk", self.playing),
		control_segmented("follow", "Camera", self.follow, follows[:]),
		control_segmented("signal", "GPS signal", self.signal, signals[:]),
		control_segmented("place", "Location", self.place, places[:]),
		control_stat("source", hint),
	)
	return controls[:]
}

@(private = "file")
live_location_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Live_Location_Probe, "probe")
	probe_cx_emit(cx, Lab_Effect_Set_Center_Anchored_Zoom(live_location_probe_is_following(self)))
	live_location_probe_jump_to_place(self, cx)
}

@(private = "file")
live_location_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	live_location_probe_attach(container_of(self, Live_Location_Probe, "probe"), cx)
}

@(private = "file")
live_location_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Live_Location_Probe, "probe")
	switch id {
	case "play":
		#partial switch _ in value {
		case Control_Value_Trigger, bool:
			if !self.playing && self.place == "alps" {
				probe_set_string(&self.place, "brooklyn", self.allocator)
				live_location_probe_jump_to_place(self, cx)
			} else {
				self.playing = !self.playing
			}
		}
	case "follow":
		if v, ok := value.(string); ok {
			probe_set_string(&self.follow, v, self.allocator)
			following := live_location_probe_is_following(self)
			probe_cx_emit(cx, Lab_Effect_Set_Center_Anchored_Zoom(following))
			if following {
				self.recenter_ms = RECENTER_EASE_MS
				live_location_probe_sync_follow_camera(self, cx, true)
			} else {
				self.recenter_ms = 0.0
			}
		}
	case "signal":
		if v, ok := value.(string); ok {
			probe_set_string(&self.signal, v, self.allocator)
			accuracy := fixed_text(live_location_probe_accuracy_m(self), 1)
			probe_cx_set_layer_property(cx, PUCK_LAYER, "puck-accuracy-radius", accuracy)
			bearing_accuracy := fixed_text(live_location_probe_bearing_accuracy(self), 1)
			probe_cx_set_layer_property(cx, PUCK_LAYER, "puck-bearing-accuracy", bearing_accuracy)
		}
	case "place":
		if v, ok := value.(string); ok {
			probe_set_string(&self.place, v, self.allocator)
			live_location_probe_jump_to_place(self, cx)
		}
	}
}

@(private = "file")
live_location_probe_on_tap :: proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
	self := container_of(self, Live_Location_Probe, "probe")
	pos, ok := tap.lng_lat.?
	if !ok {
		return
	}
	next := [2]f64{pos.lon, pos.lat}
	d := next - self.position
	if libc.hypot(d.x, d.y) > 1e-6 {
		self.bearing = support.rem_euclid(math.to_degrees(libc.atan2(d.x, d.y)), 360.0)
	}
	self.position = next
	self.playing = false
	live_location_probe_sync_puck_layer(self, cx)
	if live_location_probe_is_following(self) {
		self.recenter_ms = RECENTER_EASE_MS
		live_location_probe_sync_follow_camera(self, cx, true)
	}
}

@(private = "file")
live_location_probe_on_camera_change :: proc(self: ^Probe, change: mln_engine.Camera_Change, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Live_Location_Probe, "probe")
	if change.source != .Gesture {
		return false
	}
	if change.parts.pan && live_location_probe_is_following(self) {
		probe_set_string(&self.follow, "free", self.allocator)
		self.recenter_ms = 0.0
		probe_cx_emit(cx, Lab_Effect_Set_Center_Anchored_Zoom(false))
		return true
	}
	if change.parts.bearing && self.follow == "heading" {
		probe_set_string(&self.follow, "follow", self.allocator)
		self.recenter_ms = 0.0
		return true
	}
	return false
}

@(private = "file")
live_location_probe_needs_tick :: proc(self: ^Probe) -> bool {
	return container_of(self, Live_Location_Probe, "probe").playing
}

@(private = "file")
live_location_probe_tick :: proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Live_Location_Probe, "probe")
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
		target_bearing := support.rem_euclid(math.to_degrees(libc.atan2(d.x, d.y)), 360.0)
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

	live_location_probe_sync_puck_layer(self, cx)
	if self.recenter_ms <= 0.0 {
		live_location_probe_sync_follow_camera(self, cx, false)
	}
	return false
}

@(private = "file")
live_location_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Live_Location_Probe, "probe")
	self.playing = false
	self.recenter_ms = 0.0
	probe_cx_emit(cx, Lab_Effect_Set_Center_Anchored_Zoom(false))
	probe_cx_remove_layer(cx, PUCK_LAYER)
	probe_cx_remove_layer(cx, ROUTE_LAYER)
	probe_cx_remove_source(cx, ROUTE_SOURCE)
}
