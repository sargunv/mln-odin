package mln_examples_common

// Showcase: "Global atmosphere" (video sources on a 3D globe).
//
// Blends synchronized NASA SVS #3837 GEOS-5 global water-cycle loops (clouds,
// precipitation, and water vapor) over a dark map on a 3D globe or flat map.
// The `Clouds + Rain` preset plays two video sources concurrently and scrubs
// them together.

import "base:runtime"
import "core:fmt"
import "core:math"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BASE_STYLE :: "dark"

@(private)
CLOUDS_SOURCE :: "app-atmosphere-clouds"
@(private)
PRECIP_SOURCE :: "app-atmosphere-precip"
@(private)
VAPOR_SOURCE :: "app-atmosphere-vapor"

@(private = "file")
CLOUDS_LAYER :: "app-atmosphere-clouds-layer"
@(private = "file")
PRECIP_LAYER :: "app-atmosphere-precip-layer"
@(private = "file")
VAPOR_LAYER :: "app-atmosphere-vapor-layer"

@(private = "file")
CLOUDS_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/cloud_med.mp4"
@(private = "file")
PRECIP_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/precip_med.mp4"
@(private = "file")
VAPOR_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/vapor_med.mp4"

// All three NASA SVS #3837 loops share the same 19.97 s GEOS-5 run.
@(private = "file")
CLIP_DURATION_S :: f64(19.9)
// Full-longitude global quad kept within Web Mercator latitude bounds.
@(private = "file")
GLOBAL_COORDS :: [4][2]f64{{-180.0, 80.0}, {180.0, 80.0}, {180.0, -80.0}, {-180.0, -80.0}}

// Boundary and label layer IDs across Dark Matter and other catalog styles.
@(private = "file", rodata)
label_insert_before := [?]string {
	"boundary_state",
	"boundary_country_z0-4",
	"boundary_3",
	"water_name",
	"place_other",
	"place_city",
	"place_country_major",
}

// Its strings are constants.
@(private = "file")
Feed_Spec :: struct {
	source_id: string,
	layer_id:  string,
	url:       string,
}

@(private = "file")
CLOUDS_FEED :: Feed_Spec {
	source_id = CLOUDS_SOURCE,
	layer_id  = CLOUDS_LAYER,
	url       = CLOUDS_URL,
}
@(private = "file")
PRECIP_FEED :: Feed_Spec {
	source_id = PRECIP_SOURCE,
	layer_id  = PRECIP_LAYER,
	url       = PRECIP_URL,
}
@(private = "file")
VAPOR_FEED :: Feed_Spec {
	source_id = VAPOR_SOURCE,
	layer_id  = VAPOR_LAYER,
	url       = VAPOR_URL,
}
@(private = "file")
ALL_FEEDS :: [3]Feed_Spec{CLOUDS_FEED, PRECIP_FEED, VAPOR_FEED}

@(private)
Global_Atmosphere :: struct {
	demo:         Demo,
	feed:         string, // A constant.
	playback:     Playback,
	opacity:      f64,
	blend:        string, // A constant.
	under_labels: bool,
	projection:   string, // A constant.
}

@(private, require_results)
global_atmosphere_default :: proc() -> Global_Atmosphere {
	return {
		feed = "both",
		playback = playback_make(CLIP_DURATION_S),
		opacity = 0.85,
		blend = "screen",
		under_labels = true,
		projection = "globe",
	}
}

@(private)
GLOBAL_ATMOSPHERE_INFO :: Demo_Info {
	id          = "global-atmosphere",
	title       = "Global atmosphere",
	icon        = "globe",
	description = "NASA cloud, rain, and vapor videos blended on a 3D globe.",
	base        = Base_Catalog(BASE_STYLE),
}

@(private, require_results)
global_atmosphere_create :: proc(allocator: runtime.Allocator) -> ^Demo {
	return demo_create(global_atmosphere_default(), &global_atmosphere_vtable, allocator)
}

// The feeds that the preset plays. Borrowed: static.
@(private = "file")
global_atmosphere_active_feeds :: proc(self: ^Global_Atmosphere) -> []Feed_Spec {
	@(static, rodata)
	clouds := [?]Feed_Spec{CLOUDS_FEED}
	@(static, rodata)
	rain := [?]Feed_Spec{PRECIP_FEED}
	@(static, rodata)
	vapor := [?]Feed_Spec{VAPOR_FEED}
	@(static, rodata)
	both := [?]Feed_Spec{CLOUDS_FEED, PRECIP_FEED}
	switch self.feed {
	case "clouds":
		return clouds[:]
	case "rain":
		return rain[:]
	case "vapor":
		return vapor[:]
	}
	return both[:]
}

// The source of each feed that the preset plays, in temp memory.
@(private = "file", require_results)
global_atmosphere_active_sources :: proc(self: ^Global_Atmosphere) -> []string {
	feeds := global_atmosphere_active_feeds(self)
	sources := make([]string, len(feeds), context.temp_allocator)
	for feed, i in feeds {
		sources[i] = feed.source_id
	}
	return sources
}

// Returns memory from `allocator`.
@(private, require_results)
global_atmosphere_source_json :: proc(url: string, allocator := context.allocator) -> string {
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	coords := GLOBAL_COORDS
	source := serde_json.json_object(
		{"type", "video"},
		{"urls", serde_json.json_array(url)},
		{"coordinates", json_positions(coords[:])},
	)
	return serde_json.to_string(source, allocator)
}

// Returns memory from `allocator`.
@(private = "file")
global_atmosphere_layer_json :: proc(
	self: ^Global_Atmosphere,
	feed: Feed_Spec,
	allocator := context.allocator,
) -> string {
	object :: serde_json.json_object
	context.allocator = context.temp_allocator // the tree that `to_string` writes
	layer := object(
		{"id", feed.layer_id},
		{"type", "raster"},
		{"source", feed.source_id},
		{
			"paint",
			object(
				{"raster-opacity", serde_json.value_from_f64(self.opacity)},
				{"raster-layer-blend", self.blend},
				{"raster-fade-duration", u64(0)},
			),
		},
	)
	return serde_json.to_string(layer, allocator)
}

when ODIN_TEST {
	// A feed's source ID, its source's JSON and its layer's.
	@(private)
	Feed_Specs :: struct {
		source_id:   string, // A constant.
		source_json: string, // Owned.
		layer_json:  string, // Owned.
	}

	// The list and the JSON are from `allocator`, and the caller's to delete.
	@(private, require_results)
	global_atmosphere_validation_specs :: proc(
		self: ^Global_Atmosphere,
		allocator := context.allocator,
	) -> []Feed_Specs {
		specs := make([dynamic]Feed_Specs, 0, len(ALL_FEEDS), allocator)
		for feed in ALL_FEEDS {
			append(
				&specs,
				Feed_Specs {
					feed.source_id,
					global_atmosphere_source_json(feed.url, allocator),
					global_atmosphere_layer_json(self, feed, allocator),
				},
			)
		}
		return specs[:]
	}
}

@(private = "file")
global_atmosphere_clear_all :: proc(cx: ^Scene) {
	for feed in ALL_FEEDS {
		scene_remove_layer(cx, feed.layer_id)
		scene_remove_source(cx, feed.source_id)
	}
}

@(private = "file")
global_atmosphere_attach :: proc(self: ^Global_Atmosphere, cx: ^Scene) {
	global_atmosphere_clear_all(cx)
	for feed in global_atmosphere_active_feeds(self) {
		scene_add_source_json(cx, feed.source_id, global_atmosphere_source_json(feed.url, context.temp_allocator))
		global_atmosphere_add_feed_layer(self, feed, cx)
	}
	playback_attach(&self.playback, cx, global_atmosphere_active_sources(self))
}

@(private = "file")
global_atmosphere_add_feed_layer :: proc(self: ^Global_Atmosphere, feed: Feed_Spec, cx: ^Scene) {
	json := global_atmosphere_layer_json(self, feed, context.temp_allocator)
	if self.under_labels {
		scene_add_layer_json_before_labels(cx, json, label_insert_before[:])
	} else {
		scene_add_layer_json(cx, json, nil)
	}
}

@(private = "file")
global_atmosphere_reattach_layers_only :: proc(self: ^Global_Atmosphere, cx: ^Scene) {
	for feed in ALL_FEEDS {
		scene_remove_layer(cx, feed.layer_id)
	}
	for feed in global_atmosphere_active_feeds(self) {
		global_atmosphere_add_feed_layer(self, feed, cx)
	}
}

@(private = "file")
global_atmosphere_apply_layer_paint :: proc(self: ^Global_Atmosphere, property, value_json: string, cx: ^Scene) {
	for feed in global_atmosphere_active_feeds(self) {
		scene_set_layer_property(cx, feed.layer_id, property, value_json)
	}
}

@(private = "file")
global_atmosphere_apply_projection :: proc(self: ^Global_Atmosphere, cx: ^Scene) {
	key := "mercator" if self.projection == "flat" else "globe"
	scene_emit(cx, Host_Request_Set_Projection{key})
}

@(private = "file", rodata)
global_atmosphere_vtable := Demo_VTable {
	ui         = global_atmosphere_ui,
	open       = global_atmosphere_open,
	setup      = global_atmosphere_setup,
	close      = global_atmosphere_close,
	needs_tick = global_atmosphere_needs_tick,
	tick       = global_atmosphere_tick,
}

@(private = "file")
global_atmosphere_ui :: proc(self: ^Demo, ui: ^Ui) {
	self := container_of(self, Global_Atmosphere, "demo")
	previous_feed := global_atmosphere_active_feeds(self)[0].source_id
	if cx := ui_choice(
		ui,
		"feed",
		"Feed",
		&self.feed,
		{{"both", "Both"}, {"clouds", "Clouds"}, {"rain", "Rain"}, {"vapor", "Vapor"}},
	); cx != nil {
		playback_advance(&self.playback, cx, previous_feed)
		global_atmosphere_attach(self, cx)
	}
	playback_ui(&self.playback, ui, global_atmosphere_active_sources(self))
	if opacity, cx := ui_slider_display(
		ui,
		"opacity",
		"Opacity",
		self.opacity,
		0.1,
		1.0,
		0.05,
		fmt.tprintf("%d%%", support.saturating_cast(i32, math.round(self.opacity * 100.0))),
	); cx != nil {
		self.opacity = opacity
		value_json := serde_json.to_string(serde_json.value_from_f64(self.opacity), context.temp_allocator)
		global_atmosphere_apply_layer_paint(self, "raster-opacity", value_json, cx)
	}
	if cx := ui_choice(
		ui,
		"blend",
		"Blend",
		&self.blend,
		{{"screen", "Screen"}, {"plus-lighter", "Add"}, {"normal", "Normal"}},
	); cx != nil {
		value_json := serde_json.to_string(self.blend, context.temp_allocator)
		global_atmosphere_apply_layer_paint(self, "raster-layer-blend", value_json, cx)
	}
	if cx := ui_switch(ui, "under-labels", "Under labels", &self.under_labels); cx != nil {
		global_atmosphere_reattach_layers_only(self, cx)
	}
	if cx := ui_choice(ui, "projection", "View", &self.projection, {{"globe", "Globe"}, {"flat", "Flat"}}); cx != nil {
		global_atmosphere_apply_projection(self, cx)
	}
	ui_stat(ui, "credit", "NASA SVS · GEOS-5 global water cycle (public domain)")
}

@(private = "file")
global_atmosphere_open :: proc(self: ^Demo, cx: ^Scene) {
	scene_ease_to(cx, 20.0, -35.0, 1.8, 0.0, 0.0)
}

@(private = "file")
global_atmosphere_setup :: proc(self: ^Demo, cx: ^Scene) {
	self := container_of(self, Global_Atmosphere, "demo")
	global_atmosphere_apply_projection(self, cx)
	global_atmosphere_attach(self, cx)
}

@(private = "file")
global_atmosphere_needs_tick :: proc(self: ^Demo) -> bool {
	return container_of(self, Global_Atmosphere, "demo").playback.playing
}

@(private = "file")
global_atmosphere_tick :: proc(self: ^Demo, _: f64, cx: ^Scene) -> bool {
	self := container_of(self, Global_Atmosphere, "demo")
	return playback_advance(&self.playback, cx, global_atmosphere_active_feeds(self)[0].source_id)
}

@(private = "file")
global_atmosphere_close :: proc(self: ^Demo, cx: ^Scene) {
	global_atmosphere_clear_all(cx)
	scene_emit(cx, Host_Request_Set_Projection{nil})
}
