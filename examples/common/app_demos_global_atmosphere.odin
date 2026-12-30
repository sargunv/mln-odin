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
import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
BASE_STYLE :: "dark"

@(private)
CLOUDS_SOURCE :: "lab-atmosphere-clouds"
@(private)
PRECIP_SOURCE :: "lab-atmosphere-precip"
@(private)
VAPOR_SOURCE :: "lab-atmosphere-vapor"

@(private = "file")
CLOUDS_LAYER :: "lab-atmosphere-clouds-layer"
@(private = "file")
PRECIP_LAYER :: "lab-atmosphere-precip-layer"
@(private = "file")
VAPOR_LAYER :: "lab-atmosphere-vapor-layer"

@(private = "file")
CLOUDS_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/cloud_med.mp4"
@(private = "file")
PRECIP_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/precip_med.mp4"
@(private = "file")
VAPOR_URL :: "https://assets.science.nasa.gov/content/dam/science/cds/svs/a000000/a003800/a003837/vapor_med.mp4"

// All three NASA SVS #3837 loops share the same 19.97 s GEOS-5 run.
@(private = "file")
CLIP_DURATION_S :: f64(19.9)
// Update the timeline slider readout at 5 Hz while playing.
@(private = "file")
UI_STEPS_PER_SECOND :: f64(5.0)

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

// Make it with `global_atmosphere_probe_default`; free it with
// `global_atmosphere_probe_destroy`.
@(private)
Global_Atmosphere_Probe :: struct {
	probe:                 Probe,
	feed:                  string, // Owned.
	playing:               bool,
	position_s:            f64,
	last_frame_generation: u64,
	opacity:               f64,
	blend:                 string, // Owned.
	under_labels:          bool,
	projection:            string, // Owned.
	allocator:             runtime.Allocator,
}

@(private)
global_atmosphere_probe_destroy :: proc(self: ^Global_Atmosphere_Probe) {
	delete(self.feed, self.allocator)
	delete(self.blend, self.allocator)
	delete(self.projection, self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with
// `global_atmosphere_probe_destroy`.
@(private, require_results)
global_atmosphere_probe_default :: proc(allocator := context.allocator) -> Global_Atmosphere_Probe {
	return Global_Atmosphere_Probe {
		probe = {vtable = &global_atmosphere_probe_vtable},
		feed = strings.clone("both", allocator),
		playing = true,
		opacity = 0.85,
		blend = strings.clone("screen", allocator),
		under_labels = true,
		projection = strings.clone("globe", allocator),
		allocator = allocator,
	}
}

// The feeds that the preset plays. Borrowed: static.
@(private = "file")
global_atmosphere_probe_active_feeds :: proc(self: ^Global_Atmosphere_Probe) -> []Feed_Spec {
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

// Returns memory from `allocator`.
@(private, require_results)
global_atmosphere_probe_source_json :: proc(url: string, allocator := context.allocator) -> string {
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
global_atmosphere_probe_layer_json :: proc(
	self: ^Global_Atmosphere_Probe,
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
	global_atmosphere_probe_validation_specs :: proc(
		self: ^Global_Atmosphere_Probe,
		allocator := context.allocator,
	) -> []Feed_Specs {
		specs := make([dynamic]Feed_Specs, 0, len(ALL_FEEDS), allocator)
		for feed in ALL_FEEDS {
			append(
				&specs,
				Feed_Specs {
					feed.source_id,
					global_atmosphere_probe_source_json(feed.url, allocator),
					global_atmosphere_probe_layer_json(self, feed, allocator),
				},
			)
		}
		return specs[:]
	}
}

@(private = "file")
global_atmosphere_probe_clear_all :: proc(cx: ^Probe_Cx) {
	for feed in ALL_FEEDS {
		probe_cx_remove_layer(cx, feed.layer_id)
		probe_cx_remove_source(cx, feed.source_id)
	}
}

@(private = "file")
global_atmosphere_probe_sync_playback :: proc(self: ^Global_Atmosphere_Probe, cx: ^Probe_Cx) {
	pos, _ := support.duration_try_from_secs_f64(self.position_s)
	for feed in global_atmosphere_probe_active_feeds(self) {
		if self.playing {
			if self.position_s > 0.0 {
				probe_cx_video_seek(cx, feed.source_id, pos)
			}
			probe_cx_video_play(cx, feed.source_id)
		} else {
			probe_cx_video_pause(cx, feed.source_id)
			probe_cx_video_seek(cx, feed.source_id, pos)
		}
	}
}

// A constant.
@(private = "file")
global_atmosphere_probe_primary_source_id :: proc(self: ^Global_Atmosphere_Probe) -> string {
	return global_atmosphere_probe_active_feeds(self)[0].source_id
}

@(private = "file")
global_atmosphere_probe_sync_time_from_video :: proc(self: ^Global_Atmosphere_Probe, cx: ^Probe_Cx) -> bool {
	generation, time_, ok := probe_cx_video_frame_time(cx, global_atmosphere_probe_primary_source_id(self))
	if !ok || generation == self.last_frame_generation {
		return false
	}
	self.last_frame_generation = generation
	prev_step := math.floor(self.position_s * UI_STEPS_PER_SECOND)
	self.position_s = support.clamp_nan(time_, 0.0, CLIP_DURATION_S)
	next_step := math.floor(self.position_s * UI_STEPS_PER_SECOND)
	return next_step != prev_step
}

@(private = "file")
global_atmosphere_probe_attach :: proc(self: ^Global_Atmosphere_Probe, cx: ^Probe_Cx) {
	global_atmosphere_probe_clear_all(cx)
	self.last_frame_generation = 0
	for feed in global_atmosphere_probe_active_feeds(self) {
		probe_cx_add_source_json(
			cx,
			feed.source_id,
			global_atmosphere_probe_source_json(feed.url, context.temp_allocator),
		)
		global_atmosphere_probe_add_feed_layer(self, feed, cx)
	}
	global_atmosphere_probe_sync_playback(self, cx)
}

@(private = "file")
global_atmosphere_probe_add_feed_layer :: proc(self: ^Global_Atmosphere_Probe, feed: Feed_Spec, cx: ^Probe_Cx) {
	json := global_atmosphere_probe_layer_json(self, feed, context.temp_allocator)
	if self.under_labels {
		probe_cx_add_layer_json_before_labels(cx, json, label_insert_before[:])
	} else {
		probe_cx_add_layer_json(cx, json, nil)
	}
}

@(private = "file")
global_atmosphere_probe_reattach_layers_only :: proc(self: ^Global_Atmosphere_Probe, cx: ^Probe_Cx) {
	for feed in ALL_FEEDS {
		probe_cx_remove_layer(cx, feed.layer_id)
	}
	for feed in global_atmosphere_probe_active_feeds(self) {
		global_atmosphere_probe_add_feed_layer(self, feed, cx)
	}
}

@(private = "file")
global_atmosphere_probe_apply_layer_paint :: proc(
	self: ^Global_Atmosphere_Probe,
	property, value_json: string,
	cx: ^Probe_Cx,
) {
	for feed in global_atmosphere_probe_active_feeds(self) {
		probe_cx_set_layer_property(cx, feed.layer_id, property, value_json)
	}
}

@(private = "file")
global_atmosphere_probe_apply_projection :: proc(self: ^Global_Atmosphere_Probe, cx: ^Probe_Cx) {
	key := "mercator" if self.projection == "flat" else "globe"
	probe_cx_emit(cx, Lab_Effect_Set_Projection{strings.clone(key, cx.effects.allocator)})
}

@(private = "file", rodata)
global_atmosphere_probe_vtable := Probe_VTable {
	meta = global_atmosphere_probe_meta,
	controls = global_atmosphere_probe_controls,
	activate = global_atmosphere_probe_activate,
	on_style_loaded = global_atmosphere_probe_on_style_loaded,
	on_control = global_atmosphere_probe_on_control,
	needs_tick = global_atmosphere_probe_needs_tick,
	tick = global_atmosphere_probe_tick,
	deactivate = global_atmosphere_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Global_Atmosphere_Probe, "probe")
		allocator := self.allocator
		global_atmosphere_probe_destroy(self)
		free(self, allocator)
	},
}

@(private = "file")
global_atmosphere_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "global-atmosphere",
		title = "Global atmosphere",
		icon = "globe",
		description = "NASA cloud, rain, and vapor videos blended on a 3D globe.",
		needs_tap = false,
		owns_style = false,
	}
}

@(private = "file")
global_atmosphere_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	context.allocator = allocator
	feeds := make([dynamic]Segment_Option)
	append(
		&feeds,
		segment_option_make("both", "Both"),
		segment_option_make("clouds", "Clouds"),
		segment_option_make("rain", "Rain"),
		segment_option_make("vapor", "Vapor"),
	)
	blends := make([dynamic]Segment_Option)
	append(
		&blends,
		segment_option_make("screen", "Screen"),
		segment_option_make("plus-lighter", "Add"),
		segment_option_make("normal", "Normal"),
	)
	projections := make([dynamic]Segment_Option)
	append(&projections, segment_option_make("globe", "Globe"), segment_option_make("flat", "Flat"))
	opacity_percent := support.saturating_cast(i32, math.round(self.opacity * 100.0))
	controls := make([dynamic]Control)
	append(
		&controls,
		control_segmented("feed", "Feed", self.feed, feeds[:]),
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
		control_slider_display(
			"opacity",
			"Opacity",
			self.opacity,
			0.1,
			1.0,
			0.05,
			fmt.tprintf("%d%%", opacity_percent),
		),
		control_segmented("blend", "Blend", self.blend, blends[:]),
		control_switch("under-labels", "Under labels", self.under_labels),
		control_segmented("projection", "View", self.projection, projections[:]),
		control_stat("credit", "NASA SVS · GEOS-5 global water cycle (public domain)"),
	)
	return controls[:]
}

@(private = "file")
global_atmosphere_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	probe_cx_emit(cx, Lab_Effect_Load_Catalog_Style(BASE_STYLE))
	global_atmosphere_probe_apply_projection(self, cx)
	global_atmosphere_probe_attach(self, cx)
	if center, err := mln_style.lat_lng_make(20.0, -35.0); err == nil {
		probe_cx_camera(
			cx,
			{
				mode = .Ease,
				camera = {center = center, zoom = 1.8, pitch = 0.0, bearing = 0.0, roll = 0.0},
				animation = {duration = 800 * time.Millisecond},
			},
		)
	}
}

@(private = "file")
global_atmosphere_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	global_atmosphere_probe_apply_projection(self, cx)
	global_atmosphere_probe_attach(self, cx)
}

@(private = "file")
global_atmosphere_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	switch id {
	case "feed":
		if feed, ok := value.(string); ok {
			switch feed {
			case "both", "clouds", "rain", "vapor":
				if self.feed != feed {
					_ = global_atmosphere_probe_sync_time_from_video(self, cx)
					probe_set_string(&self.feed, feed, self.allocator)
					global_atmosphere_probe_attach(self, cx)
				}
			}
		}
	case "playback":
		if playing, ok := value.(bool); ok && self.playing != playing {
			if !playing {
				_ = global_atmosphere_probe_sync_time_from_video(self, cx)
			}
			self.playing = playing
			for feed in global_atmosphere_probe_active_feeds(self) {
				if self.playing {
					probe_cx_video_play(cx, feed.source_id)
				} else {
					probe_cx_video_pause(cx, feed.source_id)
				}
			}
		}
	case "timeline":
		if pos, ok := value.(f64); ok {
			self.position_s = support.clamp_nan(pos, 0.0, CLIP_DURATION_S)
			self.last_frame_generation = probe_cx_video_frame_generation(
				cx,
				global_atmosphere_probe_primary_source_id(self),
			)
			target, _ := support.duration_try_from_secs_f64(self.position_s)
			for feed in global_atmosphere_probe_active_feeds(self) {
				probe_cx_video_seek(cx, feed.source_id, target)
			}
		}
	case "opacity":
		if opacity, ok := value.(f64); ok {
			self.opacity = support.clamp_nan(opacity, 0.1, 1.0)
			value_json := serde_json.to_string(serde_json.value_from_f64(self.opacity), context.temp_allocator)
			global_atmosphere_probe_apply_layer_paint(self, "raster-opacity", value_json, cx)
		}
	case "blend":
		if blend, ok := value.(string); ok {
			switch blend {
			case "screen", "plus-lighter", "normal":
				if self.blend != blend {
					probe_set_string(&self.blend, blend, self.allocator)
					value_json := serde_json.to_string(self.blend, context.temp_allocator)
					global_atmosphere_probe_apply_layer_paint(self, "raster-layer-blend", value_json, cx)
				}
			}
		}
	case "under-labels":
		if under_labels, ok := value.(bool); ok && self.under_labels != under_labels {
			self.under_labels = under_labels
			global_atmosphere_probe_reattach_layers_only(self, cx)
		}
	case "projection":
		if proj, ok := value.(string); ok {
			switch proj {
			case "globe", "flat":
				if self.projection != proj {
					probe_set_string(&self.projection, proj, self.allocator)
					global_atmosphere_probe_apply_projection(self, cx)
				}
			}
		}
	}
}

@(private = "file")
global_atmosphere_probe_needs_tick :: proc(self: ^Probe) -> bool {
	return container_of(self, Global_Atmosphere_Probe, "probe").playing
}

@(private = "file")
global_atmosphere_probe_tick :: proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	return self.playing && global_atmosphere_probe_sync_time_from_video(self, cx)
}

@(private = "file")
global_atmosphere_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Global_Atmosphere_Probe, "probe")
	self.last_frame_generation = 0
	global_atmosphere_probe_clear_all(cx)
	probe_cx_emit(cx, Lab_Effect_Set_Projection{nil})
}
