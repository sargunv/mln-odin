package mln_examples_common

// An illustrative terrain-following route around the Monument Valley buttes.

import "base:runtime"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

@(private)
FLIGHT :: "app-flight"
@(private)
TRACK :: "app-ground-track"
@(private)
EDGE :: "app-flight-edge"
@(private)
ALIGNMENT :: "org.maplibre.mlnrs:line-pitch-alignment"

// Synthetic waypoints, in longitude and latitude. Both ends have a
// vertical leg between the terrain and cruising height.
@(private = "file", rodata)
path := [16][2]f64 {
	{-110.099, 36.9835},
	{-110.096, 36.987},
	{-110.092, 36.9886},
	{-110.0914, 36.991},
	{-110.094, 36.993},
	{-110.098, 36.992},
	{-110.0995, 36.989},
	{-110.091, 36.981},
	{-110.087, 36.978},
	{-110.082, 36.98},
	{-110.079, 36.984},
	{-110.069, 36.984},
	{-110.065, 36.9865},
	{-110.066, 36.991},
	{-110.071, 36.992},
	{-110.075, 36.988},
}

@(private)
Drone_Flight :: struct {
	demo:      Demo,
	clearance: f64,
	alignment: string, // A constant.
	track:     bool,
}

@(private)
DRONE_FLIGHT_DEFAULT :: Drone_Flight {
	clearance = 240.0,
	alignment = "viewport",
	track     = true,
}

@(private)
DRONE_FLIGHT_INFO :: Demo_Info {
	id          = "drone-flight",
	title       = "Drone flight",
	icon        = "navigation",
	description = "Raise a flight path above the buttes of Monument Valley.",
	base        = Base_Catalog("satellite-3d"),
}

@(private, require_results)
drone_flight_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(DRONE_FLIGHT_DEFAULT, &drone_flight_vtable, allocator)
}

@(private = "file", rodata)
drone_flight_vtable := Demo_VTable {
	ui    = drone_flight_ui,
	open  = drone_flight_open,
	setup = drone_flight_setup,
	close = drone_flight_close,
}

// Returns memory from `allocator`; free it with `geojson.geo_json_destroy`.
@(private = "file", require_results)
drone_flight_route :: proc(self: ^Drone_Flight, allocator := context.allocator) -> geojson.Geo_Json {
	coordinates: [len(path) + 2]geojson.Position
	coordinates[0] = geojson.position_from_array2_f64(path[0])
	for p, i in path {
		coordinates[i + 1] = geojson.position_from_array3_f64({p.x, p.y, self.clearance}, allocator)
	}
	coordinates[len(path) + 1] = geojson.position_from_array2_f64(path[len(path) - 1])
	return geojson.geometry_make_line_string(coordinates[:], allocator)
}

// The visibility of the ground track, as JSON. A constant.
@(private = "file", require_results)
drone_flight_track_visibility :: proc(self: ^Drone_Flight) -> string {
	return `"visible"` if self.track else `"none"`
}

@(private = "file")
drone_flight_attach :: proc(self: ^Drone_Flight, cx: ^Scene) {
	object :: serde_json.json_object
	array :: serde_json.json_array
	if mln_engine.map_source(cx.map_, FLIGHT) != nil {
		return
	}
	temp := context.temp_allocator
	track, flight, track_layer: serde_json.Value
	{
		context.allocator = temp
		track = object(
			{"type", "geojson"},
			{"data", object({"type", "LineString"}, {"coordinates", json_positions(path[:])})},
		)
		track_layer = object(
			{"id", TRACK},
			{"source", TRACK},
			{"type", "line"},
			{"layout", object({"visibility", "visible" if self.track else "none"})},
			{
				"paint",
				object({"line-color", "#fff9df"}, {"line-width", u64(3)}, {"line-dasharray", array(u64(2), u64(2))}),
			},
		)
		route := json_positions(path[:]).(serde_json.Array)
		for &p in route {
			position := p.(serde_json.Array)
			append(&position, self.clearance)
			p = position
		}
		inject_at(&route, 0, json_position(path[0]))
		append(&route, json_position(path[len(path) - 1]))
		flight = object(
			{"type", "geojson"},
			{"heightMode", "ground"},
			{"lineMetrics", true},
			{"data", object({"type", "LineString"}, {"coordinates", route})},
		)
	}
	scene_add_source_json(cx, TRACK, serde_json.to_string(track, temp))
	scene_add_layer_json(cx, serde_json.to_string(track_layer, temp), nil)
	scene_add_source_json(cx, FLIGHT, serde_json.to_string(flight, temp))
	for id in ([2]string{EDGE, FLIGHT}) {
		layer: serde_json.Value
		{
			context.allocator = temp
			paint: serde_json.Value
			if id == EDGE {
				paint = object({"line-color", "#102039"}, {"line-width", u64(10)})
			} else {
				paint = object(
					{"line-width", u64(6)},
					{
						"line-gradient",
						array(
							"interpolate",
							array("linear"),
							array("line-progress"),
							u64(0),
							"#15c1ff",
							0.48,
							"#23ffbc",
							u64(1),
							"#ffdf42",
						),
					},
				)
			}
			layer = object(
				{"id", id},
				{"type", "line"},
				{"source", FLIGHT},
				{"paint", paint},
				{"layout", object({"line-join", "round"}, {"line-cap", "round"}, {ALIGNMENT, self.alignment})},
			)
		}
		scene_add_layer_json(cx, serde_json.to_string(layer, temp), nil)
	}
}

@(private = "file")
drone_flight_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Drone_Flight, "demo")
	ui_stat(ui, "route", "Simulated flight · Blue takeoff to yellow landing")
	if cx := ui_slider(ui, "clearance", "Height above ground", &self.clearance, 0.0, 500.0, 10.0, " m"); cx != nil {
		scene_edit_style(
			cx,
			self,
			proc(style: ^mln_style.Style, self: ^Drone_Flight) -> mln_style.Error {
				// The style keeps the data and frees it on any thread.
				allocator := style.allocator
				options := mln_style.geo_json_options_default(context.temp_allocator)
				options.height_mode = .Ground
				options.line_metrics = true
				data := mln_builtins.create_geojson_data(
					drone_flight_route(self, allocator),
					&options,
					allocator,
				) or_return
				return mln_style.style_apply(style, mln_builtins.set_data(FLIGHT, data, allocator))
			},
		)
	}
	if cx := ui_choice(ui, "alignment", "Line faces", &self.alignment, {{"viewport", "Screen"}, {"map", "Map"}});
	   cx != nil {
		alignment := serde_json.to_string(self.alignment, context.temp_allocator)
		for layer in ([2]string{EDGE, FLIGHT}) {
			scene_set_layer_property(cx, layer, ALIGNMENT, alignment)
		}
	}
	if cx := ui_switch(ui, "track", "Show ground track", &self.track); cx != nil {
		scene_set_layer_property(cx, TRACK, "visibility", drone_flight_track_visibility(self))
	}
}

@(private = "file")
drone_flight_open :: proc(self: ^Demo, cx: ^Scene) {
	camera := mln_engine.Camera_Options {
		zoom    = 13.7,
		pitch   = 60.0,
		bearing = 20.0,
		roll    = 0.0,
	}
	if center, err := mln_style.lat_lng_make(36.985, -110.0835); err == nil {
		camera.center = center
	}
	scene_camera(cx, {mode = .Jump, camera = camera})
}

@(private = "file")
drone_flight_setup :: proc(self: ^Demo, cx: ^Scene) {
	drone_flight_attach(container_of(self, Drone_Flight, "demo"), cx)
}

@(private = "file")
drone_flight_close :: proc(self: ^Demo, cx: ^Scene) {
	for layer in ([3]string{FLIGHT, EDGE, TRACK}) {
		scene_remove_layer(cx, layer)
	}
	scene_remove_source(cx, FLIGHT)
	scene_remove_source(cx, TRACK)
}
