package mln_examples_common

// Elevated roads in Liberty, with the same paint as the roads they join.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"

@(private = "file")
City :: enum {
	Dallas,
	Seattle,
}

// The roads of each city: a feature for each level, `piers`, and `replaces`, the
// roads of Liberty's tiles that they stand for.
@(private = "file", rodata)
city_roads := [City]string {
	.Dallas  = #load("../../upstream/examples/common/src/app/demos/elevated_streets/dallas.geojson", string),
	.Seattle = #load("../../upstream/examples/common/src/app/demos/elevated_streets/seattle.geojson", string),
}

@(private = "file", require_results)
city_camera :: proc(city: City) -> mln_engine.Camera_Options {
	lat, lon, zoom, bearing: f64
	switch city {
	case .Dallas:
		lat, lon, zoom, bearing = 32.92423, -96.76337, 16.8, -40.0
	case .Seattle:
		lat, lon, zoom, bearing = 47.62795, -122.32846, 17.3, 67.0
	}
	camera := mln_engine.Camera_Options {
		zoom    = zoom,
		bearing = bearing,
		pitch   = 60.0,
		roll    = 0.0,
	}
	if center, err := mln_style.lat_lng_make(lat, lon); err == nil {
		camera.center = center
	}
	return camera
}

// Free it with `elevated_streets_destroy`.
@(private)
Elevated_Streets :: struct {
	demo:      Demo,
	city:      City,
	raised:    bool,
	piers:     bool,
	shadows:   bool,
	orbit:     bool,
	request:   Maybe(u64),
	// Liberty's style; nil while there is none.
	liberty:   serde_json.Value, // Owned.
	allocator: runtime.Allocator,
}

@(private)
elevated_streets_destroy :: proc(self: ^Elevated_Streets) {
	serde_json.value_destroy(&self.liberty, self.allocator)
	self^ = {}
}

@(private)
ELEVATED_STREETS_INFO :: Demo_Info {
	id          = "elevated-streets",
	title       = "Elevated streets",
	icon        = "navigation",
	description = "Follow flyovers in Dallas and bridges on a Seattle hillside.",
	base        = Base_Standalone{},
}

@(private, require_results)
elevated_streets_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(
		Elevated_Streets{city = .Dallas, raised = true, piers = true, shadows = true, allocator = allocator},
		&elevated_streets_vtable,
		allocator,
	)
}

@(private = "file", rodata)
elevated_streets_vtable := Demo_VTable {
	ui = elevated_streets_ui,
	open = elevated_streets_open,
	on_fetch_result = elevated_streets_on_fetch_result,
	needs_tick = elevated_streets_needs_tick,
	tick = elevated_streets_tick,
	on_camera_change = elevated_streets_on_camera_change,
	destroy = proc(self: ^Demo) {elevated_streets_destroy(container_of(self, Elevated_Streets, "demo"))},
}

// The source of the columns at `points`, each a longitude, a latitude and a
// height in meters. Not ok when a point is something else. Returns memory from
// `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
piers_source :: proc(
	points: serde_json.Value,
	allocator := context.allocator,
) -> (
	source: serde_json.Value,
	ok: bool,
) {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = allocator
	list := points.(serde_json.Array) or_return
	features := make(serde_json.Array, 0, len(list))
	for point in list {
		numbers := point.(serde_json.Array) or_return
		if len(numbers) != 3 {
			return nil, false
		}
		x := serde_json.value_as_f64(numbers[0]) or_return
		y := serde_json.value_as_f64(numbers[1]) or_return
		h := serde_json.value_as_f64(numbers[2]) or_return
		// A square column about 1.3 metres across.
		dy := 0.65 / 111_320.0
		dx := dy / math.cos(math.to_radians(y))
		append(
			&features,
			object(
				{"type", "Feature"},
				{"properties", object({"height", h})},
				{
					"geometry",
					object(
						{"type", "Polygon"},
						{
							"coordinates",
							array(
								array(
									array(x - dx, y - dy),
									array(x + dx, y - dy),
									array(x + dx, y + dy),
									array(x - dx, y + dy),
									array(x - dx, y - dy),
								),
							),
						},
					),
				},
			),
		)
	}
	return object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", features})}), true
}

// Returns memory from `allocator`; free it with `serde_json.value_destroy`.
@(private = "file", require_results)
elevated_streets_light :: proc(self: ^Elevated_Streets, allocator := context.allocator) -> serde_json.Value {
	context.allocator = allocator
	return serde_json.json_object(
		{"anchor", "map"},
		{"position", serde_json.json_array(1.5, u64(220), u64(48))},
		{"intensity", 0.4},
		{"shadow-intensity", 0.35 if self.shadows else 0.0},
	)
}

// Liberty with the roads of the city raised, in temp memory. Not ok when Liberty
// isn't the style that the demo edits.
@(private = "file", require_results)
elevated_streets_style :: proc(self: ^Elevated_Streets) -> (style: serde_json.Value, ok: bool) {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator

	style = serde_json.value_clone(self.liberty)
	roads, roads_err := serde_json.from_str(city_roads[self.city])
	if roads_err != nil {
		return nil, false
	}
	data := (&roads.(serde_json.Object)) or_return
	ids := serde_json.object_remove(data, "replaces") or_return
	points := serde_json.object_remove(data, "piers") or_return
	piers := piers_source(points) or_return
	root := (&style.(serde_json.Object)) or_return
	sources_member := serde_json.object_member(root, "sources")
	if sources_member == nil {
		return nil, false
	}
	sources := (&sources_member.(serde_json.Object)) or_return
	object_set(sources, "piers", piers)
	object_set(
		sources,
		"decks",
		object({"type", "geojson"}, {"heightMode", "absolute"}, {"tolerance", u64(0)}, {"data", roads}),
	)
	if self.city == .Seattle {
		entry := style_for("liberty-3d")
		terrain := entry.terrain.? or_return
		source, source_err := serde_json.from_str(terrain.source)
		if source_err != nil {
			return nil, false
		}
		object_set(sources, "terrain", source)
		// The absolute deck elevations and the ground must share a vertical scale.
		object_set(root, "terrain", object({"source", "terrain"}, {"exaggeration", u64(1)}))
	}
	object_set(root, "light", elevated_streets_light(self))
	object_set(
		root,
		"state",
		object({"raised", object({"default", self.raised})}, {"piers", object({"default", self.piers})}),
	)
	enabled := array("==", array("global-state", "raised"), true)
	layers_member := serde_json.object_member(root, "layers")
	if layers_member == nil {
		return nil, false
	}
	layers := (&layers_member.(serde_json.Array)) or_return
	decks := make([dynamic]serde_json.Value)
	append(
		&decks,
		object(
			{"id", "piers"},
			{"type", "fill-extrusion"},
			{"source", "piers"},
			{"minzoom", u64(14)},
			{"filter", array("all", enabled, array("==", array("global-state", "piers"), true))},
			{
				"paint",
				object({"fill-extrusion-color", "hsl(35,8%,75%)"}, {"fill-extrusion-height", array("get", "height")}),
			},
		),
	)
	// At lower zooms Liberty uses generalized roads with different feature IDs.
	replaced := array(
		"all",
		enabled,
		array(">=", array("zoom"), u64(14)),
		array("in", array("id"), array("literal", ids)),
	)
	for &layer in layers {
		elevated_streets_adapt_layer(self, &layer, replaced) or_return
	}
	// Each level covers the casing as well as the surface of the one below it.
	features := serde_json.value_index(roads, "features").(serde_json.Array) or_return
	for road in features {
		properties := serde_json.value_index(road, "properties")
		kind := serde_json.value_as_str(serde_json.value_index(properties, "kind")) or_return
		level := serde_json.value_index(properties, "level").(u64) or_return
		for suffix in ([2]string{"_casing", ""}) {
			base := layer_index(layers[:], fmt.tprintf("bridge_%s%s", kind, suffix)) or_return
			paint := serde_json.value_get(layers[base], "paint") or_return
			append(
				&decks,
				object(
					{"id", fmt.tprintf("deck-%d%s", level, suffix)},
					{"type", "line"},
					{"source", "decks"},
					{"minzoom", u64(14)},
					{"filter", array("all", enabled, array("==", array("get", "level"), level))},
					{"layout", object({"line-join", "round"}, {"org.maplibre.mlnrs:line-pitch-alignment", "map"})},
					{"paint", paint},
				),
			)
		}
	}
	at := layer_index(layers[:], "building-3d") or_return
	inject_at(layers, at, ..decks[:])
	return style, true
}

@(private = "file", require_results)
layer_index :: proc(layers: []serde_json.Value, id: string) -> (index: int, ok: bool) {
	for layer, i in layers {
		if (serde_json.value_as_str(serde_json.value_index(layer, "id")) or_else "") == id {
			return i, true
		}
	}
	return 0, false
}

// Sets `key` of the member `member` of `layer`; not ok when that isn't an object.
@(private = "file", require_results)
set_layer_member :: proc(layer: ^serde_json.Value, member, key: string, value: serde_json.Value) -> (ok: bool) {
	properties := serde_json.value_member(layer, member)
	if properties == nil {
		return false
	}
	object := (&properties.(serde_json.Object)) or_return
	object_set(object, key, value)
	return true
}

// Edits a layer of Liberty, whose JSON is in temp memory. `replaced` is the
// condition under which the raised roads stand for one of the layer's. Not ok for
// a layer that isn't as Liberty's are.
@(private = "file", require_results)
elevated_streets_adapt_layer :: proc(
	self: ^Elevated_Streets,
	layer: ^serde_json.Value,
	replaced: serde_json.Value,
) -> (
	ok: bool,
) {
	array :: serde_json.json_array
	narrow :: proc(layer: ^serde_json.Value, condition: serde_json.Value) {
		// The old one is freed when the new one replaces it.
		filter := serde_json.value_clone(serde_json.value_index(layer^, "filter"))
		if object, is_object := &layer.(serde_json.Object); is_object {
			object_set(object, "filter", array("all", filter, condition))
		}
	}
	id := serde_json.value_as_str(serde_json.value_index(layer^, "id")) or_return
	seattle := self.city == .Seattle
	switch {
	case id == "building-3d":
		return set_layer_member(layer, "paint", "fill-extrusion-opacity", u64(1))
	case id == "highway-shield-us-interstate" || id == "road_shield_us":
		return set_layer_member(layer, "layout", "symbol-spacing", u64(760))
	case seattle && strings.has_prefix(id, "poi_"):
		// Dozens of adjacent art installations are mapped under I-5.
		narrow(layer, array("!=", array("get", "subclass"), "artwork"))
	case seattle && id == "highway-name-major":
		// A road label follows the terrain underneath the viaduct.
		narrow(layer, array("!=", array("get", "name"), "Lakeview Boulevard East"))
	case (serde_json.value_as_str(serde_json.value_index(layer^, "source-layer")) or_else "") == "transportation":
		if strings.contains(id, "motorway") || strings.contains(id, "secondary_tertiary") {
			// Widen approaches and decks together at street zooms.
			main := strings.contains(id, "motorway") && !strings.contains(id, "link")
			edge := u64(2 if strings.has_suffix(id, "_casing") else 0)
			at_16, at_19 := u64(7), u64(34)
			if main {
				at_16, at_19 = 11, 62
			}
			width := array(
				"interpolate",
				array("exponential", 1.75),
				array("zoom"),
				u64(5),
				u64(0),
				u64(14),
				u64(3) + edge,
				u64(16),
				at_16 + edge,
				u64(19),
				at_19 + edge,
			)
			set_layer_member(layer, "paint", "line-width", width) or_return
		}
		if strings.has_prefix(id, "bridge_motorway") ||
		   strings.has_prefix(id, "road_one_way_arrow") ||
		   (seattle &&
				   (strings.has_prefix(id, "road_motorway_link") ||
						   strings.has_prefix(id, "bridge_secondary_tertiary") ||
						   strings.has_prefix(id, "bridge_path_pedestrian"))) {
			narrow(layer, array("!", replaced))
		}
	}
	return true
}

@(private = "file")
elevated_streets_load :: proc(self: ^Elevated_Streets, cx: ^Scene) {
	style, ok := elevated_streets_style(self)
	if !ok {
		serde_json.value_destroy(&self.liberty, self.allocator)
		return
	}
	scene_load_json(cx, serde_json.to_string(style, context.temp_allocator), false)
	scene_camera(cx, {mode = .Jump, camera = city_camera(self.city)})
}

@(private = "file")
elevated_streets_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Elevated_Streets, "demo")
	if self.request != nil {
		ui_stat(ui, "status", "Loading Liberty…")
		return
	}
	if self.liberty == nil {
		ui_stat(ui, "status", "Could not load Liberty. Reopen this scene to try again.")
		return
	}
	location: string
	switch self.city {
	case .Dallas:
		location = "High Five interchange · Illustrative heights"
	case .Seattle:
		location = "I-5 at Lakeview Boulevard · Heights estimated from USGS lidar"
	}

	if cx := ui_select(
		ui,
		"city",
		"City",
		&self.city,
		{{.Dallas, "dallas", "Dallas"}, {.Seattle, "seattle", "Seattle"}},
	); cx != nil {
		elevated_streets_load(self, cx)
	}
	if cx := ui_switch(ui, "raised", "Elevated roads", &self.raised); cx != nil {
		log_err(mln_engine.map_set_global_state_property(cx.map_, "raised", "true" if self.raised else "false"))
	}
	if cx := ui_switch(ui, "piers", "Bridge piers", &self.piers); cx != nil {
		log_err(mln_engine.map_set_global_state_property(cx.map_, "piers", "true" if self.piers else "false"))
	}
	if cx := ui_switch(ui, "shadows", "Shadows", &self.shadows); cx != nil {
		light := elevated_streets_light(self, context.temp_allocator)
		scene_set_root_property(cx, "light", serde_json.to_string(light, context.temp_allocator))
	}
	ui_switch(ui, "orbit", "Orbit", &self.orbit)
	ui_stat(ui, "location", location)
}

@(private = "file")
elevated_streets_open :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Elevated_Streets, "demo")
	entry := style_for("liberty", context.temp_allocator)
	if url, ok := entry.source.(Style_Source_Url); ok {
		self.request = scene_fetch_json(cx, string(url))
	}
}

@(private = "file")
elevated_streets_on_fetch_result :: proc(
	self: ^Demo,
	request_id: u64,
	body: string,
	err: Maybe(string),
	cx: ^Scene,
) -> bool {
	self := container_of(self, Elevated_Streets, "demo")
	if self.request != request_id {
		return false
	}
	self.request = nil
	serde_json.value_destroy(&self.liberty, self.allocator)
	if err == nil {
		liberty, parse_err := serde_json.from_str(body, self.allocator)
		if parse_err == nil {
			self.liberty = liberty
		}
	}
	elevated_streets_load(self, cx)
	return true
}

@(private = "file")
elevated_streets_needs_tick :: proc(self: ^Demo) -> bool {
	self := container_of(self, Elevated_Streets, "demo")
	return self.orbit && self.liberty != nil
}

@(private = "file")
elevated_streets_tick :: proc(self: ^Demo, dt_ms: f64, cx: ^Scene) -> bool {
	bearing := mln_engine.map_camera(cx.map_).bearing + dt_ms * 0.004
	scene_camera(cx, {mode = .Jump, camera = {bearing = bearing}})
	return false
}

@(private = "file")
elevated_streets_on_camera_change :: proc(self: ^Demo, change: mln_engine.Camera_Change, _: ^Scene) -> bool {
	self := container_of(self, Elevated_Streets, "demo")
	if !change.gesture_in_progress {
		return false
	}
	orbited := self.orbit
	self.orbit = false
	return orbited
}
