package mln_examples_common

// Showcase: "City flights" (Camera API).
//
// Scenic flights between world landmarks with selectable camera motion
// (Fly, Ease, Jump).

import "base:runtime"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"

@(private)
City_Flights :: struct {
	demo:         Demo,
	motion:       string, // A constant.
	active_place: Maybe(string), // A constant.
}

@(private)
CITY_FLIGHTS_DEFAULT :: City_Flights {
	motion = "fly",
}

@(private)
CITY_FLIGHTS_INFO :: Demo_Info {
	id          = "city-flights",
	title       = "City flights",
	icon        = "compass",
	description = "Fly between world landmarks in different camera motions.",
	base        = Base_Current{},
}

@(private, require_results)
city_flights_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(CITY_FLIGHTS_DEFAULT, &city_flights_vtable, allocator)
}

@(private = "file")
city_flights_camera_mode :: proc(
	self: ^City_Flights,
) -> (
	mode: mln_engine.Camera_Update_Mode,
	animation: mln_engine.Animation_Options,
) {
	switch self.motion {
	case "ease":
		return .Ease, {duration = 1200 * time.Millisecond}
	case "jump":
		return .Jump, {}
	}
	// Stock `map_fly_to`: lets the camera pick its own natural zoom-out arc and duration.
	return .Fly, {}
}

@(private = "file")
city_flights_move_to :: proc(self: ^City_Flights, cx: ^Scene, lat, lon, zoom, pitch, bearing: f64) {
	center, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		return
	}
	mode, animation := city_flights_camera_mode(self)
	scene_camera(
		cx,
		{
			mode = mode,
			camera = {center = center, zoom = zoom, pitch = pitch, bearing = bearing, roll = 0.0},
			animation = animation,
		},
	)
}

@(private = "file", rodata)
city_flights_vtable := Demo_VTable {
	ui = city_flights_ui,
}

@(private = "file", rodata)
city_flights_places := [?]Place_Item {
	{"manhattan", "Lower Manhattan", "New York · 3D skyline"},
	{"canyon", "Grand Canyon", "Arizona · 3D terrain"},
	{"tokyo", "Central Tokyo", "Japan · Urban skyline"},
	{"alps", "Matterhorn, Alps", "Switzerland · 3D ridges"},
	{"europe", "Western Europe", "Fit bounds"},
}

@(private = "file")
city_flights_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, City_Flights, "demo")
	ui_choice(ui, "motion", "Flight style", &self.motion, {{"fly", "Fly"}, {"ease", "Ease"}, {"jump", "Jump"}})
	place, cx := ui_places(ui, "places", "Destinations", city_flights_places[:], self.active_place)
	if cx == nil {
		return
	}
	self.active_place = place
	switch place {
	case "manhattan":
		city_flights_move_to(self, cx, 40.7082, -74.0112, 15.2, 62.0, 28.0)
	case "canyon":
		scene_load_catalog(cx, "liberty-3d")
		city_flights_move_to(self, cx, 36.1069, -112.1129, 12.2, 68.0, 35.0)
	case "tokyo":
		city_flights_move_to(self, cx, 35.6812, 139.7671, 13.6, 54.0, -22.0)
	case "alps":
		scene_load_catalog(cx, "satellite-3d")
		city_flights_move_to(self, cx, 45.9766, 7.6585, 12.5, 72.0, 210.0)
	case "europe":
		sw, sw_err := mln_style.lat_lng_make(36.0, -10.0)
		ne, ne_err := mln_style.lat_lng_make(60.0, 26.0)
		if sw_err == nil && ne_err == nil {
			update: mln_engine.Camera_Fit_Update
			update.mode, update.animation = city_flights_camera_mode(self)
			update.fit.margin = {
				top    = 48.0,
				left   = 48.0,
				bottom = 48.0,
				right  = 48.0,
			}
			area := mln_engine.Camera_Fit_Area(mln_style.lat_lng_bounds_hull(sw, ne))
			_, _ = mln_engine.map_fit_camera(cx.map_, &area, &update)
		}
	}
}
