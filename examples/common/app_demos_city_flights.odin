package mln_examples_common

// Showcase: "City flights" (Camera API).
//
// Scenic flights between world landmarks with selectable camera motion
// (Fly, Ease, Jump).

import "base:runtime"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"

// Make it with `city_flights_probe_default`; free it with
// `city_flights_probe_destroy`.
@(private)
City_Flights_Probe :: struct {
	probe:        Probe,
	motion:       string, // Owned.
	active_place: Maybe(string), // Owned.
	allocator:    runtime.Allocator,
}

@(private)
city_flights_probe_destroy :: proc(self: ^City_Flights_Probe) {
	delete(self.motion, self.allocator)
	if place, ok := self.active_place.?; ok {
		delete(place, self.allocator)
	}
	self^ = {}
}

// Returns memory from `allocator`; free it with `city_flights_probe_destroy`.
@(private, require_results)
city_flights_probe_default :: proc(allocator := context.allocator) -> City_Flights_Probe {
	return City_Flights_Probe {
		probe = {vtable = &city_flights_probe_vtable},
		motion = strings.clone("fly", allocator),
		allocator = allocator,
	}
}

@(private = "file")
city_flights_probe_camera_mode :: proc(
	self: ^City_Flights_Probe,
) -> (
	mode: mln_engine.Camera_Update_Mode,
	animation: mln_engine.Animation_Options,
	duration_ms: Maybe(u64),
) {
	switch self.motion {
	case "ease":
		return .Ease, {duration = 1200 * time.Millisecond}, 1200
	case "jump":
		return .Jump, {}, 0
	}
	// Stock `map_fly_to`: lets the camera pick its own natural zoom-out arc and duration.
	return .Fly, {}, nil
}

@(private = "file")
city_flights_probe_move_to :: proc(self: ^City_Flights_Probe, cx: ^Probe_Cx, lat, lon, zoom, pitch, bearing: f64) {
	center, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		return
	}
	mode, animation, _ := city_flights_probe_camera_mode(self)
	probe_cx_camera(
		cx,
		{
			mode = mode,
			camera = {center = center, zoom = zoom, pitch = pitch, bearing = bearing, roll = 0.0},
			animation = animation,
		},
	)
}

@(private = "file", rodata)
city_flights_probe_vtable := Probe_VTable {
	meta = city_flights_probe_meta,
	controls = city_flights_probe_controls,
	activate = city_flights_probe_activate,
	on_control = city_flights_probe_on_control,
	destroy = proc(self: ^Probe) {
		self := container_of(self, City_Flights_Probe, "probe")
		allocator := self.allocator
		city_flights_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
city_flights_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "city-flights",
		title = "City flights",
		icon = "compass",
		description = "Fly between world landmarks in different camera motions.",
		needs_tap = false,
		owns_style = false,
	}
}

@(private = "file")
city_flights_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, City_Flights_Probe, "probe")
	context.allocator = allocator
	motions := make([dynamic]Segment_Option)
	append(
		&motions,
		segment_option_make("fly", "Fly"),
		segment_option_make("ease", "Ease"),
		segment_option_make("jump", "Jump"),
	)
	places := make([dynamic]Place_Item)
	append(
		&places,
		place_item_make("manhattan", "Lower Manhattan", "New York · 3D skyline"),
		place_item_make("canyon", "Grand Canyon", "Arizona · 3D terrain"),
		place_item_make("tokyo", "Central Tokyo", "Japan · Urban skyline"),
		place_item_make("alps", "Matterhorn, Alps", "Switzerland · 3D ridges"),
		place_item_make("europe", "Western Europe", "Fit bounds"),
	)
	controls := make([dynamic]Control)
	append(
		&controls,
		control_segmented("motion", "Flight style", self.motion, motions[:]),
		control_places("places", "Destinations", places, self.active_place),
	)
	return controls[:]
}

@(private = "file")
city_flights_probe_activate :: proc(self: ^Probe, _: ^Probe_Cx) {}

@(private = "file")
city_flights_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, City_Flights_Probe, "probe")
	switch id {
	case "motion":
		if v, ok := value.(string); ok {
			probe_set_string(&self.motion, v, self.allocator)
		}
	case "places":
		if place, ok := value.(string); ok {
			active := strings.clone(place, self.allocator)
			if old, was_set := self.active_place.?; was_set {
				delete(old, self.allocator)
			}
			self.active_place = active
			switch active {
			case "manhattan":
				city_flights_probe_move_to(self, cx, 40.7082, -74.0112, 15.2, 62.0, 28.0)
			case "canyon":
				probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style("liberty-3d"))
				city_flights_probe_move_to(self, cx, 36.1069, -112.1129, 12.2, 68.0, 35.0)
			case "tokyo":
				city_flights_probe_move_to(self, cx, 35.6812, 139.7671, 13.6, 54.0, -22.0)
			case "alps":
				probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style("satellite-3d"))
				city_flights_probe_move_to(self, cx, 45.9766, 7.6585, 12.5, 72.0, 210.0)
			case "europe":
				sw, sw_err := mln_style.lat_lng_make(36.0, -10.0)
				ne, ne_err := mln_style.lat_lng_make(60.0, 26.0)
				if sw_err == nil && ne_err == nil {
					mode, _, duration_ms := city_flights_probe_camera_mode(self)
					probe_cx_emit(
						cx,
						Lab_Effect_Fit_Bounds {
							bounds = mln_style.lat_lng_bounds_hull(sw, ne),
							margin = {top = 48.0, left = 48.0, bottom = 48.0, right = 48.0},
							mode = mode,
							duration_ms = duration_ms,
						},
					)
				}
			}
		}
	}
}
