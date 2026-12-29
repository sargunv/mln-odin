#+test
#+private file
package mln_examples_common

// The showcases' styles and sessions. The golden tests compare the open-now,
// roof-gallery, starfield, street-names, true-width and weather showcases with
// the oracle's: their styles, and a session of each.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Ends the test if an engine or style call failed.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, message: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, fmt.tprintf("%s: %s", message, err.message), loc = loc)
	}
}

// Ends the test if a serde_json call failed.
expect_json_ok :: proc(t: ^testing.T, err: serde_json.Error, message: string, loc := #caller_location) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, message)
		strings.write_string(&b, ": ")
		serde_json.error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc = loc)
	}
}

// Ends the test if `json_` is no style of `registry`.
expect_style_parses :: proc(
	t: ^testing.T,
	registry: ^mln_style.Style_Registry,
	json_: string,
	message: string,
	loc := #caller_location,
) {
	style, err := mln_style.style_from_json(registry, json_)
	defer mln_style.style_destroy(&style)
	expect_ok(t, err, message, loc)
}

// Sets a control and drops the effects.
set_control :: proc(lab: ^Lab, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	destroy_effects(lab_set_control(lab, id, value, map_))
}

// Takes ownership of `effects`.
destroy_effects :: proc(effects: [dynamic]Lab_Effect) {
	effects := effects
	lab_effects_destroy(&effects)
}

sets_center_anchored_zoom :: proc(effects: []Lab_Effect, on: bool) -> bool {
	for effect in effects {
		if anchored, ok := effect.(Lab_Effect_Set_Center_Anchored_Zoom); ok && bool(anchored) == on {
			return true
		}
	}
	return false
}

moves_camera :: proc(effects: []Lab_Effect, mode: mln_engine.Camera_Update_Mode) -> bool {
	for effect in effects {
		if update, ok := effect.(^mln_engine.Camera_Update); ok && update.mode == mode {
			return true
		}
	}
	return false
}

loads_catalog_style :: proc(effects: []Lab_Effect, name: string) -> bool {
	for effect in effects {
		if style, ok := effect.(Lab_Effect_Load_Catalog_Style); ok && string(style) == name {
			return true
		}
	}
	return false
}

sets_projection :: proc(effects: []Lab_Effect, projection: Maybe(string)) -> bool {
	for effect in effects {
		if set, ok := effect.(Lab_Effect_Set_Projection); ok && set.name == projection {
			return true
		}
	}
	return false
}

@(test)
lab__probes__tests__every_showcase_has_a_unique_id_plain_copy_and_serializable_controls :: proc(t: ^testing.T) {
	testkit.begin(t)
	lab := lab_make()
	defer lab_destroy(&lab)
	snapshot := lab_snapshot(&lab, context.temp_allocator)
	testing.expect_value(t, len(snapshot.showcases), 14)

	forbidden := [?]string{"org.", "EPSG", "expression", "shader", "fragment", "GeoJSON", "HOST"}
	ids := make(map[string]struct{}, context.temp_allocator)
	for item in snapshot.showcases {
		testing.expectf(t, item.id not_in ids, "duplicate showcase id: %s", item.id)
		ids[item.id] = {}
		testing.expect(t, item.title != "")
		testing.expect(t, item.icon != "")
		testing.expectf(
			t,
			utf8.rune_count_in_string(item.description) <= 70,
			"description too long: %s",
			item.description,
		)
		for term in forbidden {
			testing.expectf(t, !strings.contains(item.title, term), "jargon '%s' in title: %s", term, item.title)
			testing.expectf(
				t,
				!strings.contains(item.description, term),
				"jargon '%s' in description: %s",
				term,
				item.description,
			)
		}
	}

	host := HOST_STATE_DEFAULT
	probes := all_probes()
	defer {
		for probe in probes {
			probe_destroy(probe)
		}
		delete(probes, context.allocator)
	}
	for probe in probes {
		controls := probe_controls(probe, &host, context.temp_allocator)
		for control in controls {
			for term in forbidden {
				testing.expectf(
					t,
					!strings.contains(control.label, term),
					"jargon '%s' in label: %s",
					term,
					control.label,
				)
			}
		}
	}

	json_ := serde_json.write_document(&snapshot, lab_snapshot_to_json)
	defer delete(json_)
	round_trip, err := serde_json.read_document(json_, lab_snapshot_from_json, context.temp_allocator)
	expect_json_ok(t, err, "LabSnapshot deserializes")
	testing.expect(t, lab_snapshot_equal(&round_trip, &snapshot))
}

@(test)
lab__probes__tests__standalone_showcase_styles_parse_against_lab_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	reg := registry()
	defer support.arc_release(reg)
	style_reg := reg.style

	effects := image_effects_probe_default()
	defer image_effects_probe_destroy(&effects)
	expect_style_parses(
		t,
		style_reg,
		image_effects_probe_build_style_json(&effects, context.temp_allocator),
		"image-effects neon style parses",
	)
	delete(effects.look, effects.allocator)
	effects.look = strings.clone("watercolor", effects.allocator)
	expect_style_parses(
		t,
		style_reg,
		image_effects_probe_build_style_json(&effects, context.temp_allocator),
		"image-effects watercolor style parses",
	)

	sky := starfield_probe_default()
	defer starfield_probe_destroy(&sky)
	expect_style_parses(
		t,
		style_reg,
		starfield_probe_build_style_json(&sky, context.temp_allocator),
		"night sky style parses",
	)

	gallery := roof_gallery_probe_default()
	defer roof_gallery_probe_destroy(&gallery)
	expect_style_parses(
		t,
		style_reg,
		roof_gallery_probe_build_style_json(&gallery, context.temp_allocator),
		"roof-gallery style parses",
	)

	expect_style_parses(t, style_reg, forecast_probe_build_style_json(context.temp_allocator), "forecast style parses")

	true_width := true_width_probe_default()
	defer true_width_probe_destroy(&true_width)
	expect_style_parses(
		t,
		style_reg,
		true_width_probe_build_style_json(&true_width, context.temp_allocator),
		"true-width style parses",
	)

	street_names := street_names_probe_default()
	defer street_names_probe_destroy(&street_names)
	expect_style_parses(
		t,
		style_reg,
		street_names_probe_build_style_json(&street_names, context.temp_allocator),
		"street-names style parses",
	)

	heat := heat_spread_probe_default()
	defer heat_spread_probe_destroy(&heat)
	expect_style_parses(
		t,
		style_reg,
		heat_spread_probe_build_style_json(&heat, context.temp_allocator),
		"heat-spread style parses",
	)
}

@(test)
lab__probes__tests__runtime_overlay_layers_validate_against_lab_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	reg := registry()
	defer support.arc_release(reg)
	style_reg := reg.style
	style, style_err := mln_style.style_from_json(style_reg, `{"version":8,"sources":{},"layers":[]}`)
	defer mln_style.style_destroy(&style)
	expect_ok(t, style_err, "base style")

	// `live-location`: verifies real `puck-*` paint properties parse cleanly.
	puck := live_location_probe_default()
	defer live_location_probe_destroy(&puck)
	expect_ok(
		t,
		mln_style.style_add_layer_json(
			&style,
			live_location_probe_puck_layer_json(&puck, context.temp_allocator),
			nil,
		),
		"location puck layer parses",
	)

	// `weather`: verifies every preset's layers parse against `org.maplibre.mlnrs.plugin.particle-overlay`
	// and live together in one style.
	weather := weather_probe_default()
	defer weather_probe_destroy(&weather)
	for json_ in weather_probe_layers_json(&weather, context.temp_allocator) {
		if err := mln_style.style_add_layer_json(&style, json_, nil); err != nil {
			testing.fail_now(t, fmt.tprintf("weather layer parses: %s\n%s", err.message, json_))
		}
	}

	// `global-atmosphere`: verifies all three NASA video sources and blended raster layers parse.
	atmosphere := global_atmosphere_probe_default()
	defer global_atmosphere_probe_destroy(&atmosphere)
	for spec in global_atmosphere_probe_validation_specs(&atmosphere, context.temp_allocator) {
		source_id, source_json, layer_json := spec.source_id, spec.source_json, spec.layer_json
		doc := strings.concatenate(
			{`{"version":8,"sources":{"`, source_id, `":`, source_json, `},"layers":[`, layer_json, `]}`},
			context.temp_allocator,
		)
		parsed, err := mln_style.style_from_json(style_reg, doc)
		defer mln_style.style_destroy(&parsed)
		if err != nil {
			testing.fail_now(t, fmt.tprintf("atmosphere spec parses: %s\n%s", err.message, doc))
		}
	}

	// `aerial-video`: verifies the drone video source, raster layer, and corner-frame outline parse.
	aerial := aerial_video_probe_default()
	defer aerial_video_probe_destroy(&aerial)
	aerial_doc := strings.concatenate(
		{
			`{"version":8,"sources":{"`,
			VIDEO_SOURCE,
			`":`,
			aerial_video_probe_video_source_json(&aerial, context.temp_allocator),
			`,"lab-aerial-outline":`,
			aerial_video_probe_outline_source_json(&aerial, context.temp_allocator),
			`},"layers":[`,
			aerial_video_probe_video_layer_json(&aerial, context.temp_allocator),
			`,`,
			aerial_video_probe_outline_layer_json(&aerial, context.temp_allocator),
			`]}`,
		},
		context.temp_allocator,
	)
	aerial_style, aerial_err := mln_style.style_from_json(style_reg, aerial_doc)
	defer mln_style.style_destroy(&aerial_style)
	if aerial_err != nil {
		testing.fail_now(t, fmt.tprintf("aerial spec parses: %s\n%s", aerial_err.message, aerial_doc))
	}
}

@(test)
lab__probes__tests__open_now_default_timestamp_is_wednesday_afternoon :: proc(t: ^testing.T) {
	testkit.begin(t)
	probe := open_now_probe_default()
	testing.expect_value(t, open_now_probe_unix_seconds(&probe), DEFAULT_OPENING_HOURS_UNIX_SECONDS)
}

@(test)
lab__probes__tests__follow_gesture_options_anchor_zoom_and_rotate_at_camera_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	free_ := gesture_options_for_follow(false)
	testing.expect_value(t, free_.gestures.pinch.zoom_anchor, mln_engine.Gesture_Anchor.Focal_Point)
	testing.expect_value(t, free_.gestures.double_tap.anchor, mln_engine.Gesture_Anchor.Focal_Point)

	follow := gesture_options_for_follow(true)
	testing.expect_value(t, follow.gestures.pinch.zoom_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, follow.gestures.pinch.rotate_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, follow.gestures.double_tap.anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, follow.gestures.two_finger_tap.anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, follow.gestures.tap_drag.anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, follow.gestures.drag.rotate_anchor, mln_engine.Gesture_Anchor.Camera_Center)
}

// The value of the active showcase's control `follow`, in temp memory.
follow_value :: proc(t: ^testing.T, lab: ^Lab, loc := #caller_location) -> string {
	snapshot := lab_snapshot(lab, context.temp_allocator)
	active, is_active := snapshot.active.?
	if !is_active {
		testing.fail_now(t, "active probe", loc = loc)
	}
	value: string
	found := false
	for control in active.controls {
		if kind, ok := control.kind.(Control_Kind_Segmented); ok && control.id == "follow" {
			value = strings.clone(kind.value, context.temp_allocator)
			found = true
			break
		}
	}
	if !found {
		testing.fail_now(t, "follow control", loc = loc)
	}
	return value
}

@(test)
lab__probes__tests__live_location_ticks_smoothly_and_unlocks_on_pan :: proc(t: ^testing.T) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_ok(t, context_err, "context starts")
	map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	expect_ok(t, map_err, "create map")

	lab := lab_make()
	defer lab_destroy(&lab)
	destroy_effects(lab_select_probe(&lab, "live-location", &map_))

	// Entering Heading mode enables center-anchored zoom and eases onto the puck.
	effects := lab_set_control(&lab, "follow", "heading", &map_)
	defer lab_effects_destroy(&effects)
	testing.expect(t, sets_center_anchored_zoom(effects[:], true))
	testing.expect(t, moves_camera(effects[:], .Ease))

	// After the short recenter ease finishes, a single 16 ms frame steps smoothly with Jump.
	destroy_effects(lab_tick(&lab, 300.0, &map_))
	frame_effects := lab_tick(&lab, 16.0, &map_)
	defer lab_effects_destroy(&frame_effects)
	testing.expect(t, moves_camera(frame_effects[:], .Jump), "expected per-frame Jump camera update in Heading mode")

	// Zoom gesture alone keeps Heading locked.
	zoom_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {zoom = true},
	}
	zoom_effects := lab_on_camera_change(&lab, zoom_change, &map_)
	defer lab_effects_destroy(&zoom_effects)
	testing.expect_value(t, len(zoom_effects), 0)
	testing.expect_value(t, follow_value(t, &lab), "heading")

	// Bearing gesture steps Heading down to Follow (keeping center-anchored zoom).
	rotate_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {bearing = true},
	}
	destroy_effects(lab_on_camera_change(&lab, rotate_change, &map_))
	testing.expect_value(t, follow_value(t, &lab), "follow")

	// Pan gesture disengages Follow back to Free and restores focal-point zoom.
	pan_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {pan = true},
	}
	pan_effects := lab_on_camera_change(&lab, pan_change, &map_)
	defer lab_effects_destroy(&pan_effects)
	testing.expect(t, sets_center_anchored_zoom(pan_effects[:], false))
	testing.expect_value(t, follow_value(t, &lab), "free")
}

// What happened to a player. Free one with `player_event_destroy`.
Player_Event :: union #no_nil {
	Player_Event_Open,
	Player_Event_Play,
	Player_Event_Pause,
	Player_Event_Seek,
	Player_Event_Drop,
}

// Opened, with the URLs.
Player_Event_Open :: distinct [dynamic]string // Owned, as is each URL, from the list's allocator.

// Sought, to the time in milliseconds.
Player_Event_Seek :: distinct u128

Player_Event_Play :: struct {}

Player_Event_Pause :: struct {}

Player_Event_Drop :: struct {}

// Leaves `Player_Event_Play`, which owns nothing.
player_event_destroy :: proc(self: ^Player_Event) {
	if urls, ok := self.(Player_Event_Open); ok {
		for url in urls {
			delete(url, urls.allocator)
		}
		delete(urls)
	}
	self^ = Player_Event_Play{}
}

player_event_equal :: proc(a, b: ^Player_Event) -> bool {
	switch x in a {
	case Player_Event_Open:
		y := b.(Player_Event_Open) or_return
		return slice.equal(x[:], y[:])
	case Player_Event_Play:
		_, ok := b.(Player_Event_Play)
		return ok
	case Player_Event_Pause:
		_, ok := b.(Player_Event_Pause)
		return ok
	case Player_Event_Seek:
		return x == (b.(Player_Event_Seek) or_return)
	case Player_Event_Drop:
		_, ok := b.(Player_Event_Drop)
		return ok
	}
	return false
}

// A player's ID and what happened to it.
Recording_Players_Event :: struct {
	id:    int,
	event: Player_Event, // Owned.
}

// The list and what the events own come from `arc.allocator` or know their
// allocator. Crosses threads.
Recording_Players_Events :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	events:    [dynamic]Recording_Players_Event, // guarded by mutex. Owned, as is each event.
}

recording_players_events_destroy :: proc(self: ^Recording_Players_Events) {
	for &event in self.events {
		player_event_destroy(&event.event)
	}
	delete(self.events)
}

// Takes ownership of `event`.
recording_players_events_push :: proc(self: ^Recording_Players_Events, id: int, event: Player_Event) {
	sync.guard(&self.mutex)
	append(&self.events, Recording_Players_Event{id, event})
}

// `event` owns nothing.
recording_players_events_contain :: proc(self: ^Recording_Players_Events, id: int, event: Player_Event) -> bool {
	event := event
	sync.guard(&self.mutex)
	for &logged in self.events {
		if logged.id == id && player_event_equal(&logged.event, &event) {
			return true
		}
	}
	return false
}

// How many players were opened.
recording_players_events_opened :: proc(self: ^Recording_Players_Events) -> (count: int) {
	sync.guard(&self.mutex)
	for logged in self.events {
		if _, ok := logged.event.(Player_Event_Open); ok {
			count += 1
		}
	}
	return count
}

// Crosses threads.
Recording_Players_Sinks :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	sinks:     [dynamic]mln_engine.Frame_Sink, // guarded by mutex. Owned, as is each sink.
}

recording_players_sinks_destroy :: proc(self: ^Recording_Players_Sinks) {
	support.destroy_list(&self.sinks, mln_engine.frame_sink_destroy)
}

// Players that record what is asked of them instead of playing. Make it with
// `recording_players_create`. Crosses threads.
Recording_Players :: struct {
	using arc:     support.Arc,
	video_players: mln_engine.Video_Players,
	events:        ^Recording_Players_Events, // Strong.
	sinks:         ^Recording_Players_Sinks, // Strong.
	next_id:       int, // atomic
}

@(rodata)
recording_players_vtable := mln_engine.Video_Players_VTable {
	open = recording_players_open,
}

// A strong reference to memory from `allocator`, which must be thread-safe.
recording_players_create :: proc(allocator := context.allocator) -> ^Recording_Players {
	events := Recording_Players_Events {
		events = make([dynamic]Recording_Players_Event, allocator),
	}
	sinks := Recording_Players_Sinks {
		sinks = make([dynamic]mln_engine.Frame_Sink, allocator),
	}
	self := support.arc_create(
		Recording_Players {
			events = support.arc_create(events, recording_players_events_destroy, allocator),
			sinks = support.arc_create(sinks, recording_players_sinks_destroy, allocator),
		},
		recording_players_destroy,
		allocator,
	)
	self.video_players = {
		owner  = &self.arc,
		vtable = &recording_players_vtable,
	}
	return self
}

// Releases the events and the sinks.
recording_players_destroy :: proc(self: ^Recording_Players) {
	support.arc_release(self.events)
	support.arc_release(self.sinks)
}

recording_players_push_frame :: proc(self: ^Recording_Players, player_id: int, time_s: f64) {
	sink: mln_engine.Frame_Sink
	if sync.guard(&self.sinks.mutex) {
		sink = mln_engine.frame_sink_clone(&self.sinks.sinks[player_id])
	}
	defer mln_engine.frame_sink_destroy(&sink)
	size := mln_gfx.Size{1, 1}
	data := slice.clone_to_dynamic([]u8{0, 0, 0, 255})
	mln_engine.frame_sink_push(&sink, {size = size, pixels = mln_engine.video_pixels_rgba(size, data), time = time_s})
}

// Free it with `recording_player_destroy`, its vtable's `destroy`.
Recording_Player :: struct {
	video_player: mln_engine.Video_Player,
	id:           int,
	events:       ^Recording_Players_Events, // Strong.
	allocator:    runtime.Allocator,
}

@(rodata)
recording_player_vtable := mln_engine.Video_Player_VTable {
	play    = recording_player_play,
	pause   = recording_player_pause,
	seek    = recording_player_seek,
	destroy = recording_player_destroy,
}

recording_players_open :: proc(
	self: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	request := request
	defer mln_engine.open_request_destroy(&request)
	players := container_of(self, Recording_Players, "video_players")
	id := sync.atomic_add_explicit(&players.next_id, 1, .Relaxed)
	if sync.guard(&players.sinks.mutex) {
		append(&players.sinks.sinks, request.frames)
		request.frames = {}
	}
	recording_players_events_push(players.events, id, Player_Event_Open(request.urls))
	request.urls = nil
	recording := new_clone(
		Recording_Player {
			video_player = {vtable = &recording_player_vtable},
			id = id,
			events = support.arc_clone(players.events),
			allocator = allocator,
		},
		allocator,
	)
	return &recording.video_player, nil
}

recording_player_play :: proc(self: ^mln_engine.Video_Player) {
	player := container_of(self, Recording_Player, "video_player")
	recording_players_events_push(player.events, player.id, Player_Event_Play{})
}

recording_player_pause :: proc(self: ^mln_engine.Video_Player) {
	player := container_of(self, Recording_Player, "video_player")
	recording_players_events_push(player.events, player.id, Player_Event_Pause{})
}

recording_player_seek :: proc(self: ^mln_engine.Video_Player, position: time.Duration) {
	player := container_of(self, Recording_Player, "video_player")
	recording_players_events_push(player.events, player.id, Player_Event_Seek(position / time.Millisecond))
}

// Records the end of the player.
recording_player_destroy :: proc(self: ^mln_engine.Video_Player) {
	player := container_of(self, Recording_Player, "video_player")
	recording_players_events_push(player.events, player.id, Player_Event_Drop{})
	support.arc_release(player.events)
	free(player, player.allocator)
}

// Takes ownership of `players`, a strong reference. Free the map with
// `mln_engine.map_destroy`.
loaded_map_with_players :: proc(
	t: ^testing.T,
	players: ^Recording_Players,
	loc := #caller_location,
) -> mln_engine.Map {
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_ok(t, context_err, "context starts", loc)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.video_players = &players.video_players
	map_, map_err := mln_engine.context_create_map(&context_, options)
	expect_ok(t, map_err, "create map", loc)
	mln_engine.map_load_style_json(
		&map_,
		`{
                "version": 8,
                "sources": { "pts": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [] } } },
                "layers": [
                    { "id": "bg", "type": "background" },
                    { "id": "labels", "type": "symbol", "source": "pts" }
                ]
            }`,
	)
	return map_
}

// The place of the layer `name` in drawing order.
layer_position :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	name: string,
	message: string,
	loc := #caller_location,
) -> int {
	it := mln_style.style_layers(&map_.style.style)
	position := 0
	for layer in mln_style.style_layers_next(&it) {
		if mln_style.layer_id(layer) == name {
			return position
		}
		position += 1
	}
	testing.fail_now(t, message, loc = loc)
}

@(test)
lab__probes__tests__global_atmosphere_plays_concurrent_feeds_scrubs_and_reorders_without_reopening :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	players := recording_players_create()
	defer support.arc_release(players)
	map_ := loaded_map_with_players(t, support.arc_clone(players))
	defer mln_engine.map_destroy(&map_)

	lab := lab_make()
	defer lab_destroy(&lab)
	effects := lab_select_probe(&lab, "global-atmosphere", &map_)
	defer lab_effects_destroy(&effects)
	testing.expect(t, loads_catalog_style(effects[:], "dark"))
	testing.expect(t, sets_projection(effects[:], "globe"))

	// Default `Both` (Clouds + Rain) preset opens two concurrent players.
	testing.expect_value(t, recording_players_events_opened(players.events), 2)

	// Layers sit beneath the symbol `labels` layer by default.
	labels_pos := layer_position(t, &map_, "labels", "labels layer")
	clouds_pos := layer_position(t, &map_, "lab-atmosphere-clouds-layer", "clouds layer")
	testing.expect(t, clouds_pos < labels_pos)

	// Pausing and scrubbing while paused dispatches pause + seek to both active players.
	set_control(&lab, "playback", false, &map_)
	set_control(&lab, "timeline", 5.0, &map_)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Seek(5000)))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Seek(5000)))

	// Toggling `under-labels` moves layers above labels without reopening the video players.
	set_control(&lab, "under-labels", false, &map_)
	testing.expect_value(t, recording_players_events_opened(players.events), 2)
	labels_pos = layer_position(t, &map_, "labels", "labels layer")
	clouds_pos = layer_position(t, &map_, "lab-atmosphere-clouds-layer", "clouds layer")
	testing.expect(t, clouds_pos > labels_pos)

	// Switching to `vapor` drops the two prior players and opens a paused player sought to 5.0 s.
	set_control(&lab, "feed", "vapor", &map_)
	testing.expect_value(t, recording_players_events_opened(players.events), 3)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Drop{}))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Drop{}))
	testing.expect(t, recording_players_events_contain(players.events, 2, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 2, Player_Event_Seek(5000)))

	// Deactivating cleans up sources and restores the projection.
	deactivate := lab_select_probe(&lab, nil, &map_)
	defer lab_effects_destroy(&deactivate)
	testing.expect(t, sets_projection(deactivate[:], nil))
	testing.expect(t, mln_engine.map_source(&map_, VAPOR_SOURCE) == nil)
}

// The corners of the drone video.
current_coords :: proc(t: ^testing.T, map_: ^mln_engine.Map, loc := #caller_location) -> [4]mln_style.Lat_Lng {
	source := mln_engine.map_source(map_, VIDEO_SOURCE)
	if source == nil {
		testing.fail_now(t, "video source", loc = loc)
	}
	data := mln_style.source_data_recover(mln_style.Video_Source_Type, source)
	if data == nil {
		testing.fail_now(t, "video data", loc = loc)
	}
	return data.options.coordinates
}

has_extension :: proc(url, extension: string) -> bool {
	ext := support.path_extension(url) or_return
	return support.eq_ignore_ascii_case(ext, extension)
}

@(test)
lab__probes__tests__aerial_video_updates_coordinates_and_scrubs_without_reopening_player :: proc(t: ^testing.T) {
	testkit.begin(t)
	players := recording_players_create()
	defer support.arc_release(players)
	map_ := loaded_map_with_players(t, support.arc_clone(players))
	defer mln_engine.map_destroy(&map_)

	lab := lab_make()
	defer lab_destroy(&lab)
	effects := lab_select_probe(&lab, "aerial-video", &map_)
	defer lab_effects_destroy(&effects)
	testing.expect(t, loads_catalog_style(effects[:], "liberty-3d"))

	// Opens one player with both MP4 and WebM URLs for codec fallback.
	if sync.guard(&players.events.mutex) {
		// The URLs are borrowed under the lock.
		opens := make([dynamic][]string, context.temp_allocator)
		for logged in players.events.events {
			if urls, ok := logged.event.(Player_Event_Open); ok {
				append(&opens, urls[:])
			}
		}
		if !testing.expect_value(t, len(opens), 1) do return
		if !testing.expect_value(t, len(opens[0]), 2) do return
		testing.expect(t, has_extension(opens[0][0], "mp4"))
		testing.expect(t, has_extension(opens[0][1], "webm"))
	}

	anchored := current_coords(t, &map_)

	// Switching to oblique updates coordinates without reopening the video player.
	set_control(&lab, "footprint", "oblique", &map_)
	oblique := current_coords(t, &map_)
	testing.expect(t, oblique != anchored)

	// Buffering ticks before any decoded frame arrives do not move sweep corners.
	set_control(&lab, "footprint", "sweep", &map_)
	sweep_start := current_coords(t, &map_)
	destroy_effects(lab_tick(&lab, 500.0, &map_))
	testing.expect_value(t, current_coords(t, &map_), sweep_start)

	// Once a decoded video frame arrives, sweep corners advance to its playback timestamp.
	recording_players_push_frame(players, 0, 2.5)
	destroy_effects(lab_tick(&lab, 16.0, &map_))
	sweep_after_frame := current_coords(t, &map_)
	testing.expect(t, sweep_after_frame != sweep_start)

	// Pausing stops ticking, and scrubbing while paused updates both player seek and sweep corners.
	set_control(&lab, "playback", false, &map_)
	testing.expect(t, !lab_needs_tick(&lab))
	set_control(&lab, "timeline", 10.0, &map_)
	sweep_after_scrub := current_coords(t, &map_)
	testing.expect(t, sweep_after_scrub != sweep_after_frame)
	open_count := recording_players_events_opened(players.events)
	testing.expectf(t, open_count == 1, "coordinate updates must not reopen the video player: %d opened", open_count)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Seek(10_000)))
}

// The text of a golden file of these tests, in temp memory.
read_golden :: proc(t: ^testing.T, name: string, loc := #caller_location) -> string {
	path := testkit.package_file(fmt.tprintf("testdata/example-common-probes-03/%s", name))
	golden, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, path, loc = loc)
	}
	return string(golden)
}

@(test)
port__lab__probes__mod__the_showcases_build_rusts_styles :: proc(t: ^testing.T) {
	testkit.begin(t)
	rest := read_golden(t, "styles.jsonl")
	expect_next :: proc(t: ^testing.T, rest: ^string, actual: string, loc := #caller_location) {
		expected, ok := strings.split_lines_iterator(rest)
		testing.expectf(
			t,
			ok && testkit.golden_text(actual, expected),
			"got\n%s\nexpected\n%s",
			actual,
			expected,
			loc = loc,
		)
	}
	starfield := starfield_probe_default()
	defer starfield_probe_destroy(&starfield)
	expect_next(t, &rest, starfield_probe_build_style_json(&starfield, context.temp_allocator))
	gallery := roof_gallery_probe_default()
	defer roof_gallery_probe_destroy(&gallery)
	expect_next(t, &rest, roof_gallery_probe_build_style_json(&gallery, context.temp_allocator))
	true_width := true_width_probe_default()
	defer true_width_probe_destroy(&true_width)
	expect_next(t, &rest, true_width_probe_build_style_json(&true_width, context.temp_allocator))
	street_names := street_names_probe_default()
	defer street_names_probe_destroy(&street_names)
	expect_next(t, &rest, street_names_probe_build_style_json(&street_names, context.temp_allocator))
	weather := weather_probe_default()
	defer weather_probe_destroy(&weather)
	for layer in weather_probe_layers_json(&weather, context.temp_allocator) {
		expect_next(t, &rest, layer)
	}
	testing.expect_value(t, rest, "")

	// The maps of the replay don't tell a GeoJSON source's data.
	ADD_VENUES :: "\nadd_source lab-open-now-venues "
	replay := read_golden(t, "replay.txt")
	rest = replay[max(strings.index(replay, ADD_VENUES), 0):]
	rest = strings.trim_prefix(rest, ADD_VENUES)
	expect_next(t, &rest, open_now_probe_source_json(context.temp_allocator))
}

// In temp memory.
number_text :: proc(x: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, x)
	return strings.to_string(b)
}

optional_text :: proc(x: Maybe(f64)) -> string {
	value, ok := x.?
	return number_text(value) if ok else "none"
}

// The line that the replay has for `effect`, in temp memory.
effect_line :: proc(t: ^testing.T, effect: Lab_Effect) -> string {
	#partial switch v in effect {
	case Lab_Effect_Load_Style_Json:
		return fmt.tprintf("load_style %v %d %016x", v.dark, len(v.json), hash.fnv64a(transmute([]u8)v.json))
	case Lab_Effect_Set_Projection:
		return fmt.tprintf("projection %s", v.name.? or_else "none")
	case Lab_Effect_Set_Opening_Hours_Clock:
		return fmt.tprintf("clock %d", v)
	case Lab_Effect_Query_Rendered_Features:
		layers, _ := v.layers.?
		return fmt.tprintf(
			"query %s %s %s",
			number_text(v.screen.x),
			number_text(v.screen.y),
			strings.join(layers[:], ",", context.temp_allocator),
		)
	case ^mln_engine.Camera_Update:
		center, _ := v.camera.center.?
		duration := "none"
		if d, ok := v.animation.duration.?; ok {
			duration = fmt.tprint(i64(d / time.Millisecond))
		}
		return fmt.tprintf(
			"camera %v %s %s %s %s %s %s %s %v",
			v.mode,
			number_text(center.lat),
			number_text(center.lon),
			optional_text(v.camera.zoom),
			optional_text(v.camera.pitch),
			optional_text(v.camera.bearing),
			optional_text(v.camera.roll),
			duration,
			v.phase,
		)
	}
	testing.fail_now(t, fmt.tprintf("an effect that no showcase of the replay has: %v", effect))
}

// What the replay has for `control`, in temp memory.
control_line :: proc(t: ^testing.T, control: ^Control) -> string {
	switch kind in control.kind {
	case Control_Kind_Segmented:
		options := make([dynamic]string, context.temp_allocator)
		for option in kind.options {
			append(&options, fmt.tprintf("%s=%s", option.value, option.label))
		}
		return fmt.tprintf(
			"%s %s %s %s %s",
			"segmented_compact" if kind.style == .Compact else "segmented",
			control.id,
			control.label,
			kind.value,
			strings.join(options[:], ",", context.temp_allocator),
		)
	case Control_Kind_Slider:
		display, has_display := kind.display.?
		return fmt.tprintf(
			"%s %s %s %s %s %s %s %s",
			"slider_display" if has_display else "slider",
			control.id,
			control.label,
			number_text(kind.value),
			number_text(kind.min),
			number_text(kind.max),
			number_text(kind.step),
			display if has_display else kind.unit,
		)
	case Control_Kind_Switch:
		return fmt.tprintf("switch %s %s %v", control.id, control.label, kind.value)
	case Control_Kind_Search:
		return fmt.tprintf("search %s %s %s %s", control.id, control.label, kind.value, kind.placeholder)
	case Control_Kind_Play:
		return fmt.tprintf("play %s %s %s %v", control.id, kind.play_label, kind.pause_label, kind.playing)
	case Control_Kind_Stat:
		return fmt.tprintf("stat %s %s", control.id, kind.text)
	case Control_Kind_Swatches, Control_Kind_Places:
	}
	testing.fail_now(t, "a control that no showcase of the replay has")
}

// Cuts and returns the text of `line` before its next space.
next_word :: proc(line: ^string) -> string {
	word, rest, _ := support.split_once(line^, " ")
	line^ = rest
	return word
}

// Makes the edit of the replay's `line` to `expected`, or for an image compares
// it with `actual`'s. False for a line that is no edit. The properties that an
// `edit_style` sets are the lines that it takes from `next_lines`.
apply_edit :: proc(t: ^testing.T, line: string, next_lines: ^string, expected, actual: ^mln_engine.Map) -> bool {
	rest := line
	// An edit that fails does so on both maps.
	switch next_word(&rest) {
	case "edit_style":
		edit, err := mln_engine.map_edit_loaded_style(expected)
		loaded := err == nil
		for loaded && strings.has_prefix(next_lines^, "style_property ") {
			property_line, _ := strings.split_lines_iterator(next_lines)
			_ = next_word(&property_line)
			layer := next_word(&property_line)
			property := next_word(&property_line)
			// The showcase's edit ends at its first error, which undoes it.
			if err == nil {
				err = mln_style.style_set_layer_property_json(edit.style, layer, property, property_line)
			}
		}
	case "layer_property":
		layer := next_word(&rest)
		property := next_word(&rest)
		_ = mln_engine.map_set_style_layer_property(expected, layer, property, rest)
	case "root":
		property := next_word(&rest)
		_ = mln_engine.map_set_style_root_property(expected, property, rest)
	case "add_source":
		id := next_word(&rest)
		_ = mln_engine.map_add_style_source_json(expected, id, rest)
	case "remove_source":
		_ = mln_engine.map_remove_style_source(expected, rest)
	case "remove_layer":
		_ = mln_engine.map_remove_style_layer(expected, rest)
	case "add_layer":
		at := strings.last_index_byte(rest, ' ')
		before: Maybe(string)
		if rest[at + 1:] != "none" {
			before = rest[at + 1:]
		}
		_ = mln_engine.map_add_style_layer_json(expected, rest[:at], before)
	case "remove_image":
		testing.expect(t, mln_style.style_image(&actual.style.style, rest) == nil, line)
	case "image":
		id := next_word(&rest)
		image := mln_style.style_image(&actual.style.style, id)
		if image == nil {
			testing.fail_now(t, line)
		}
		pixels := mln_style.style_image_pixels(image)
		tail := fmt.tprintf("%s %v %v ", number_text(f64(image.pixel_ratio)), image.sdf, image.keep_unused)
		size := next_word(&rest)
		if size == "1x1" {
			// The oracle's stand-in for an image that the probe decodes.
			testing.expect(t, strings.has_prefix(rest, tail), line)
			testing.expect(t, pixels.size.width > 1, line)
			break
		}
		testing.expect_value(t, fmt.tprintf("%dx%d", pixels.size.width, pixels.size.height), size)
		testing.expect_value(t, fmt.tprintf("%s%016x", tail, hash.fnv64a(pixels.data[:])), rest)
	case:
		return false
	}
	return true
}

// The layers, the sources and the root properties of the style of `map_`, in
// temp memory.
style_text :: proc(map_: ^mln_engine.Map) -> string {
	style := &map_.style.style
	b := strings.builder_make(context.temp_allocator)
	layers := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&layers) {
		text := mln_style.style_layer_json(style, mln_style.layer_id(layer), context.temp_allocator) or_else ""
		fmt.sbprintln(&b, text)
	}
	fmt.sbprintln(&b, mln_engine.map_sources_json(map_, context.temp_allocator))
	for name in ([?]string{"light", "sky", "projection", "terrain", "transition"}) {
		text, _ := mln_engine.map_style_root_property(map_, name, context.temp_allocator)
		fmt.sbprintln(&b, name, text)
	}
	return strings.to_string(b)
}

make_probe :: proc(t: ^testing.T, name: string) -> ^Probe {
	switch name {
	case "open_now":
		return &new_clone(open_now_probe_default()).probe
	case "roof_gallery":
		return &new_clone(roof_gallery_probe_default()).probe
	case "starfield":
		return &new_clone(starfield_probe_default()).probe
	case "street_names":
		return &new_clone(street_names_probe_default()).probe
	case "true_width":
		return &new_clone(true_width_probe_default()).probe
	case "weather":
		return &new_clone(weather_probe_default()).probe
	}
	testing.fail_now(t, name)
}

// A popup that no showcase opens: one that a step leaves is one it didn't set.
UNSET :: "unset"

// The style that a showcase without its own draws over.
BASE_STYLE :: `{"version":8,"sources":{},"layers":[{"id":"base","type":"background"}]}`

// Each showcase goes through its session of replay.txt over a map. The edits
// that the oracle made go to a second map, and both must end up with one style.
@(test)
port__lab__probes__mod__the_showcases_do_what_rusts_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := mln_engine.pool_make(1)
	defer mln_engine.pool_destroy(&pool)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {1024, 700}
	map_, map_err := offline_map_make(options, &pool)
	defer mln_engine.map_destroy(&map_)
	expected_map, expected_map_err := offline_map_make(options, &pool)
	defer mln_engine.map_destroy(&expected_map)
	testing.expect(t, map_err == nil && expected_map_err == nil)
	load :: proc(t: ^testing.T, maps: []^mln_engine.Map, json_: string) {
		for m in maps {
			err := mln_engine.map_set_style_json(m, json_)
			testing.expect(t, err == nil, json_)
		}
	}
	maps := []^mln_engine.Map{&map_, &expected_map}

	effects := make([dynamic]Lab_Effect)
	defer lab_effects_destroy(&effects)
	popup: Maybe(Map_Popup)
	defer {
		if open, ok := &popup.?; ok {
			map_popup_destroy(open)
		}
	}
	next_fetch_id := u64(1)
	cx := Probe_Cx {
		map_          = &map_,
		effects       = &effects,
		popup         = &popup,
		next_fetch_id = &next_fetch_id,
	}
	probe: ^Probe
	defer probe_destroy(probe)
	// The controls shown before.
	shown := make([dynamic]string)
	defer {
		for line in shown {
			delete(line)
		}
		delete(shown)
	}

	golden := read_golden(t, "replay.txt")
	number :: proc(t: ^testing.T, text: string) -> f64 {
		value, ok := support.parse_f64(text)
		testing.expect(t, ok, text)
		return value
	}
	steps := 0
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		steps += 1
		w := strings.split(strings.trim_prefix(line, "> "), "\t", context.temp_allocator)
		if popup == nil {
			popup = Map_Popup {
				title     = strings.clone(UNSET),
				allocator = context.allocator,
			}
		}
		actual := make([dynamic]string, context.temp_allocator)
		tick_line := ""
		switch w[0] {
		case "probe":
			probe_destroy(probe)
			probe = make_probe(t, w[1])
			load(t, maps, BASE_STYLE)
		case "map":
			size := [2]u32{u32(number(t, w[1])), u32(number(t, w[2]))}
			testing.expect(t, mln_engine.map_set_size(&map_, {size.x, size.y}) == nil)
		case "meta":
			m := probe_meta(probe)
			append(
				&actual,
				fmt.tprintf(
					"%s | %s | %s | %s | %v %v",
					m.id,
					m.title,
					m.icon,
					m.description,
					m.needs_tap,
					m.owns_style,
				),
			)
		case "controls":
			host := HOST_STATE_DEFAULT
			host.camera.latitude = number(t, w[1])
			host.camera.zoom = number(t, w[2])
			controls := probe_controls(probe, &host, context.temp_allocator)
			for &control, i in controls {
				text := control_line(t, &control)
				if i == len(shown) {
					append(&shown, "")
				} else if shown[i] == text {
					continue
				}
				delete(shown[i])
				shown[i] = strings.clone(text)
				append(&actual, fmt.tprintf("control %d %s", i, text))
			}
			for len(shown) > len(controls) {
				delete(pop(&shown))
			}
		case "activate":
			probe_activate(probe, &cx)
		case "style_loaded":
			probe_on_style_loaded(probe, &cx)
		case "bool":
			probe_on_control(probe, w[1], w[2] == "true", &cx)
		case "number":
			probe_on_control(probe, w[1], number(t, w[2]), &cx)
		case "string":
			probe_on_control(probe, w[1], w[2], &cx)
		case "trigger":
			probe_on_control(probe, w[1], Control_Value_Trigger{}, &cx)
		case "tick":
			needs := probe_needs_tick(probe)
			tick_line = fmt.tprintf("%v %v ", needs, probe_tick(probe, number(t, w[1]), &cx))
		case "tap":
			probe_on_tap(probe, {screen = {number(t, w[1]), number(t, w[2])}}, &cx)
		case "hits":
			tap := Tap_Event {
				screen = {number(t, w[1]), number(t, w[2])},
			}
			if w[3] != "" {
				lng_lat, err := mln_style.lat_lng_make(number(t, w[3]), number(t, w[4]))
				testing.expect(t, err == nil, line)
				tap.lng_lat = lng_lat
			}
			hits := make([dynamic]Query_Hit, context.temp_allocator)
			for text in w[5:] {
				parts := strings.split(text, ";", context.temp_allocator)
				hit := Query_Hit {
					layer      = parts[0],
					properties = make([dynamic]Map_Popup_Row, context.temp_allocator),
				}
				for property in parts[1:] {
					key, value, _ := support.split_once(property, "=")
					append(&hit.properties, Map_Popup_Row{key, value})
				}
				append(&hits, hit)
			}
			probe_on_query_result(probe, tap, hits[:], &cx)
		case "deactivate":
			probe_deactivate(probe, &cx)
		case:
			testing.fail_now(t, line)
		}

		loaded := ""
		for &effect in effects {
			append(&actual, effect_line(t, effect))
			if style, ok := effect.(Lab_Effect_Load_Style_Json); ok {
				loaded = strings.clone(style.json, context.temp_allocator)
			}
			lab_effect_destroy(&effect, effects.allocator)
		}
		clear(&effects)
		if tick_line != "" {
			append(&actual, tick_line)
		}
		if open, ok := &popup.?; !ok {
			append(&actual, "popup none")
		} else if open.title != UNSET {
			x, y := number_text(open.screen_x), number_text(open.screen_y)
			append(&actual, fmt.tprintf("popup %s %s %s | %s", x, y, open.title, open.subtitle))
			for row in open.rows {
				append(&actual, fmt.tprintf("  %s: %s", row.name, row.value))
			}
			map_popup_destroy(open)
			popup = nil
		}

		expected := make([dynamic]string, context.temp_allocator)
		for rest != "" && !strings.has_prefix(rest, "> ") {
			result, _ := strings.split_lines_iterator(&rest)
			if !apply_edit(t, result, &rest, &expected_map, &map_) {
				append(&expected, result)
			}
		}
		actual_text := strings.join(actual[:], "\n", context.temp_allocator)
		expected_text := strings.join(expected[:], "\n", context.temp_allocator)
		same := testkit.golden_text(actual_text, expected_text, hashes = true)
		testing.expectf(t, same, "%s\ngot\n%s\nexpected\n%s", line, actual_text, expected_text)
		if w[0] != "controls" {
			style, expected_style := style_text(&map_), style_text(&expected_map)
			testing.expectf(
				t,
				testkit.golden_text(style, expected_style),
				"%s\ngot\n%s\nexpected\n%s",
				line,
				style,
				expected_style,
			)
		}
		if loaded != "" {
			load(t, maps, loaded)
		}
	}
	testing.expect_value(t, steps, 1497)
}
