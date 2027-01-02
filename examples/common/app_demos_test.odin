#+test
#+private file
package mln_examples_common

import "base:runtime"
import "core:fmt"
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

sets_center_anchored_zoom :: proc(requests: []Host_Request, on: bool) -> bool {
	for request in requests {
		if anchored, ok := request.(Host_Request_Set_Center_Anchored_Zoom); ok && bool(anchored) == on {
			return true
		}
	}
	return false
}

sets_projection :: proc(requests: []Host_Request, projection: Maybe(string)) -> bool {
	for request in requests {
		if set, ok := request.(Host_Request_Set_Projection); ok && set.name == projection {
			return true
		}
	}
	return false
}

@(test)
app__demos__tests__every_showcase_has_a_unique_id_plain_copy_and_serializable_controls :: proc(t: ^testing.T) {
	testkit.begin(t)
	app := app_make()
	defer app_destroy(&app)
	snapshot := app_snapshot(&app, context.temp_allocator)

	forbidden := [?]string{"org.", "EPSG", "expression", "shader", "fragment", "GeoJSON", "HOST"}
	ids := make(map[string]struct{}, context.temp_allocator)
	for item in app_gallery(context.temp_allocator).showcases {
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

	for entry in gallery {
		demo := entry.create(context.allocator)
		defer demo_destroy(demo)
		ui := ui_describe(LIVE_CAMERA_DEFAULT, context.temp_allocator)
		demo_ui(demo, &ui)
		clear(&ids)
		for &control in ui.rows {
			json_ := serde_json.write_document(&control, control_to_json, allocator = context.temp_allocator)
			round_trip, err := serde_json.read_document(json_, control_from_json, context.temp_allocator)
			expect_json_ok(t, err, "a control deserializes")
			testing.expect(t, control_equal(&round_trip, &control), json_)
			testing.expectf(t, control.id not_in ids, "%s duplicates %s", entry.info.id, control.id)
			ids[control.id] = {}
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

	json_ := serde_json.write_document(&snapshot, app_snapshot_to_json, allocator = context.temp_allocator)
	round_trip, err := serde_json.read_document(json_, app_snapshot_from_json, context.temp_allocator)
	expect_json_ok(t, err, "AppSnapshot deserializes")
	testing.expect_value(
		t,
		serde_json.write_document(&round_trip, app_snapshot_to_json, allocator = context.temp_allocator),
		json_,
	)
}

@(test)
app__demos__tests__gallery_groups_cover_the_style_catalog_once_in_provider_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	seen := make(map[string]struct{}, context.temp_allocator)
	for group in app_gallery(context.temp_allocator).style_groups {
		// Where the keys of the group have got to in the catalog.
		next := 0
		for key in group.keys {
			testing.expectf(t, key not_in seen, "duplicate style %s", key)
			seen[key] = {}
			found := false
			for &style in styles()[next:] {
				next += 1
				if (group.heading == "Other" || group.heading == style.provider) && style.key == key {
					found = true
					break
				}
			}
			testing.expectf(t, found, "unexpected style %s", key)
		}
	}
	testing.expect_value(t, len(seen), len(styles()))
}

@(test)
app__demos__tests__standalone_showcase_styles_parse_against_app_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	reg := registry()
	defer support.arc_release(reg)
	context.allocator = context.temp_allocator

	effects := IMAGE_EFFECTS_DEFAULT
	expect_style_parses(t, reg.style, image_effects_build_style_json(&effects), "image-effects neon style parses")
	effects.look = "watercolor"
	expect_style_parses(
		t,
		reg.style,
		image_effects_build_style_json(&effects),
		"image-effects watercolor style parses",
	)

	sky := STARFIELD_DEFAULT
	expect_style_parses(t, reg.style, starfield_build_style_json(&sky), "night sky style parses")

	roofs := roof_gallery_make()
	expect_style_parses(t, reg.style, roof_gallery_build_style_json(&roofs), "roof-gallery style parses")

	expect_style_parses(t, reg.style, forecast_build_style_json(), "forecast style parses")

	data_driven := DATA_DRIVEN_DEFAULT
	expect_style_parses(t, reg.style, data_driven_build_style_json(&data_driven), "data-driven style parses")

	true_width := TRUE_WIDTH_DEFAULT
	expect_style_parses(t, reg.style, true_width_build_style_json(&true_width), "true-width style parses")

	street_names := street_names_make()
	expect_style_parses(t, reg.style, street_names_build_style_json(&street_names), "street-names style parses")

	heat := heat_spread_default()
	expect_style_parses(t, reg.style, heat_spread_build_style_json(&heat), "heat-spread style parses")

	flags := WORLD_FLAGS_DEFAULT
	expect_style_parses(t, reg.style, world_flags_build_style_json(&flags), "world-flags style parses")
}

@(test)
app__demos__tests__runtime_overlay_layers_validate_against_app_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	reg := registry()
	defer support.arc_release(reg)
	style_reg := reg.style
	style, style_err := mln_style.style_from_json(style_reg, `{"version":8,"sources":{},"layers":[]}`)
	defer mln_style.style_destroy(&style)
	expect_ok(t, style_err, "base style")

	// `live-location`: verifies real `puck-*` paint properties parse cleanly.
	puck := LIVE_LOCATION_DEFAULT
	expect_ok(
		t,
		mln_style.style_add_layer_json(&style, live_location_puck_layer_json(&puck, context.temp_allocator), nil),
		"location puck layer parses",
	)

	// `weather`: verifies every preset's layers parse against `org.maplibre.mlnrs.plugin.particle-overlay`
	// and live together in one style.
	weather := WEATHER_DEFAULT
	for json_ in weather_layers_json(&weather, context.temp_allocator) {
		if err := mln_style.style_add_layer_json(&style, json_, nil); err != nil {
			testing.fail_now(t, fmt.tprintf("weather layer parses: %s\n%s", err.message, json_))
		}
	}

	// `global-atmosphere`: verifies all three NASA video sources and blended raster layers parse.
	atmosphere := global_atmosphere_default()
	for spec in global_atmosphere_validation_specs(&atmosphere, context.temp_allocator) {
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
	aerial := aerial_video_default()
	aerial_doc := strings.concatenate(
		{
			`{"version":8,"sources":{"`,
			VIDEO_SOURCE,
			`":`,
			aerial_video_video_source_json(&aerial, context.temp_allocator),
			`,"app-aerial-outline":`,
			aerial_video_outline_source_json(&aerial, context.temp_allocator),
			`},"layers":[`,
			aerial_video_video_layer_json(&aerial, context.temp_allocator),
			`,`,
			aerial_video_outline_layer_json(&aerial, context.temp_allocator),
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
app__demos__tests__open_now_default_timestamp_is_wednesday_afternoon :: proc(t: ^testing.T) {
	testkit.begin(t)
	demo := OPEN_NOW_DEFAULT
	testing.expect_value(t, open_now_unix_seconds(&demo), DEFAULT_OPENING_HOURS_UNIX_SECONDS)
}

@(test)
app__demos__tests__follow_gesture_options_anchor_zoom_and_rotate_at_camera_center :: proc(t: ^testing.T) {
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

// The value of the active demo's control `follow`, in temp memory.
follow_value :: proc(t: ^testing.T, app: ^App, loc := #caller_location) -> string {
	kind, ok := find_control(t, app_controls(t, app, loc), "follow", loc).kind.(Control_Kind_Segmented)
	testing.expect(t, ok, "follow control", loc = loc)
	return kind.value
}

@(test)
app__demos__tests__live_location_ticks_smoothly_and_unlocks_on_pan :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	drop_requests(app_select_demo(app, "live-location", map_))

	// Entering Heading mode enables center-anchored zoom and eases onto the puck.
	edit := Control_Edit {
		panel = Panel_Demo(app.visit),
		id    = "follow",
		value = "heading",
	}
	requests := app_edit(app, edit, map_)
	defer host_requests_destroy(&requests)
	testing.expect(t, sets_center_anchored_zoom(requests[:], true))

	// After the short recenter ease finishes, a single 16 ms frame steps smoothly with Jump.
	drop_requests(app_tick(app, 300.0, map_))
	center := mln_engine.map_camera(map_).center
	drop_requests(app_tick(app, 16.0, map_))
	testing.expect(t, mln_engine.map_camera(map_).center != center)

	// Zoom gesture alone keeps Heading locked.
	zoom_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {zoom = true},
	}
	zoom_requests := app_on_camera_change(app, zoom_change, map_)
	defer host_requests_destroy(&zoom_requests)
	testing.expect_value(t, len(zoom_requests), 0)
	testing.expect_value(t, follow_value(t, app), "heading")

	// Bearing gesture steps Heading down to Follow (keeping center-anchored zoom).
	rotate_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {bearing = true},
	}
	drop_requests(app_on_camera_change(app, rotate_change, map_))
	testing.expect_value(t, follow_value(t, app), "follow")

	// Pan gesture disengages Follow back to Free and restores focal-point zoom.
	pan_change := mln_engine.Camera_Change {
		mode = .Immediate,
		source = .Gesture,
		parts = {pan = true},
	}
	pan_requests := app_on_camera_change(app, pan_change, map_)
	defer host_requests_destroy(&pan_requests)
	testing.expect(t, sets_center_anchored_zoom(pan_requests[:], false))
	testing.expect_value(t, follow_value(t, app), "free")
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

// An app over a map with a style and `players`, a strong reference that it takes
// ownership of. Free it with `app_fixture_destroy`.
loaded_map_with_players :: proc(
	t: ^testing.T,
	fixture: ^App_Fixture,
	players: ^Recording_Players,
	loc := #caller_location,
) {
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.video_players = &players.video_players
	app_fixture_init(t, fixture, options, loc)
	expect_style_loads(
		t,
		&fixture.map_,
		`{
                "version": 8,
                "sources": { "pts": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [] } } },
                "layers": [
                    { "id": "bg", "type": "background" },
                    { "id": "labels", "type": "symbol", "source": "pts" }
                ]
            }`,
		loc,
	)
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
app__demos__tests__global_atmosphere_plays_concurrent_feeds_scrubs_and_reorders_without_reopening :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	players := recording_players_create()
	defer support.arc_release(players)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, support.arc_clone(players))
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_

	requests := app_select_demo(app, "global-atmosphere", map_)
	defer host_requests_destroy(&requests)
	testing.expect(t, loads_catalog_style(requests[:], "dark"))
	loaded := app_on_style_loaded(app, map_)
	defer host_requests_destroy(&loaded)
	testing.expect(t, sets_projection(loaded[:], "globe"))

	// Default `Both` (Clouds + Rain) preset opens two concurrent players.
	testing.expect_value(t, recording_players_events_opened(players.events), 2)

	// Layers sit beneath the symbol `labels` layer by default.
	labels_pos := layer_position(t, map_, "labels", "labels layer")
	clouds_pos := layer_position(t, map_, "app-atmosphere-clouds-layer", "clouds layer")
	testing.expect(t, clouds_pos < labels_pos)

	// Pausing and scrubbing while paused dispatches pause + seek to both active players.
	app_set_control(app, "playback", Control_Value_Trigger{}, map_)
	app_set_control(app, "timeline", 5.0, map_)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Seek(5000)))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Seek(5000)))

	// Toggling `under-labels` moves layers above labels without reopening the video players.
	app_set_control(app, "under-labels", false, map_)
	testing.expect_value(t, recording_players_events_opened(players.events), 2)
	labels_pos = layer_position(t, map_, "labels", "labels layer")
	clouds_pos = layer_position(t, map_, "app-atmosphere-clouds-layer", "clouds layer")
	testing.expect(t, clouds_pos > labels_pos)

	// Switching to `vapor` drops the two prior players and opens a paused player sought to 5.0 s.
	app_set_control(app, "feed", "vapor", map_)
	testing.expect_value(t, recording_players_events_opened(players.events), 3)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Drop{}))
	testing.expect(t, recording_players_events_contain(players.events, 1, Player_Event_Drop{}))
	testing.expect(t, recording_players_events_contain(players.events, 2, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 2, Player_Event_Seek(5000)))

	// Deactivating cleans up sources and restores the projection.
	deactivate := app_select_demo(app, nil, map_)
	defer host_requests_destroy(&deactivate)
	testing.expect(t, sets_projection(deactivate[:], nil))
	testing.expect(t, mln_engine.map_source(map_, VAPOR_SOURCE) == nil)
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
app__demos__tests__aerial_video_updates_coordinates_and_scrubs_without_reopening_player :: proc(t: ^testing.T) {
	testkit.begin(t)
	players := recording_players_create()
	defer support.arc_release(players)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, support.arc_clone(players))
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_

	requests := app_select_demo(app, "aerial-video", map_)
	defer host_requests_destroy(&requests)
	testing.expect(t, loads_catalog_style(requests[:], "liberty-3d"))
	if sync.guard(&players.events.mutex) {
		testing.expect_value(t, len(players.events.events), 0)
	}
	drop_requests(app_on_style_loaded(app, map_))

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

	anchored := current_coords(t, map_)

	// Switching to oblique updates coordinates without reopening the video player.
	app_set_control(app, "footprint", "oblique", map_)
	oblique := current_coords(t, map_)
	testing.expect(t, oblique != anchored)

	// Buffering ticks before any decoded frame arrives do not move sweep corners.
	app_set_control(app, "footprint", "sweep", map_)
	sweep_start := current_coords(t, map_)
	drop_requests(app_tick(app, 500.0, map_))
	testing.expect_value(t, current_coords(t, map_), sweep_start)

	// Once a decoded video frame arrives, sweep corners advance to its playback timestamp.
	recording_players_push_frame(players, 0, 2.5)
	drop_requests(app_tick(app, 16.0, map_))
	sweep_after_frame := current_coords(t, map_)
	testing.expect(t, sweep_after_frame != sweep_start)

	// Pausing stops ticking, and scrubbing while paused updates both player seek and sweep corners.
	app_set_control(app, "playback", Control_Value_Trigger{}, map_)
	testing.expect(t, !app_needs_tick(app))
	app_set_control(app, "timeline", 10.0, map_)
	sweep_after_scrub := current_coords(t, map_)
	testing.expect(t, sweep_after_scrub != sweep_after_frame)
	open_count := recording_players_events_opened(players.events)
	testing.expectf(t, open_count == 1, "coordinate updates must not reopen the video player: %d opened", open_count)
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Pause{}))
	testing.expect(t, recording_players_events_contain(players.events, 0, Player_Event_Seek(10_000)))
}

@(test)
app__demos__tests__reopening_starts_fresh_and_drops_edits_from_the_previous_visit :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	drop_requests(app_select_demo(app, "weather", map_))
	visit := app.visit
	first := app_controls(t, app)
	wind, is_slider := find_control(t, first, "wind").kind.(Control_Kind_Slider)
	testing.expect(t, is_slider, "wind slider")
	edit := Control_Edit {
		panel = Panel_Demo(visit),
		id    = "wind",
		value = wind.min if wind.value == wind.max else wind.max,
	}
	drop_requests(app_edit(app, edit, map_))
	testing.expect(t, !controls_equal(app_controls(t, app), first))

	drop_requests(app_select_demo(app, nil, map_))
	drop_requests(app_select_demo(app, "weather", map_))
	drop_requests(app_edit(app, edit, map_))
	testing.expect(t, controls_equal(app_controls(t, app), first))
}

// Whether both have the same JSON.
@(private = "file")
control_equal :: proc(a, b: ^Control) -> bool {
	x := serde_json.write_document(a, control_to_json, allocator = context.temp_allocator)
	return x == serde_json.write_document(b, control_to_json, allocator = context.temp_allocator)
}

controls_equal :: proc(a, b: []Control) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &control, i in a {
		if !control_equal(&control, &b[i]) {
			return false
		}
	}
	return true
}

@(test)
app__demos__tests__changing_a_palette_keeps_the_other_controls_and_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	finish_load(app, map_, app_select_demo(app, "data-driven", map_))
	app_set_control(app, "duration", 1700.0, map_)
	for choice in ([?][2]string{{"roads", "class"}, {"width", "minor"}, {"buildings", "height"}, {"roads", "surface"}}) {
		app_set_control(app, choice[0], choice[1], map_)
	}
	at :: proc(value: serde_json.Value, i: int) -> serde_json.Value {
		array, _ := value.(serde_json.Array)
		return array[i] if i < len(array) else nil
	}
	expect_json(t, at(at(layer_property(t, map_, "dd-roads", "line-color"), 1), 1), `"surface"`)
	expect_json(t, at(layer_property(t, map_, "dd-roads", "line-width"), 0), `"interpolate"`)
	expect_json(t, at(layer_property(t, map_, "dd-buildings", "fill-extrusion-color"), 0), `"interpolate"`)
	for property in ([?][2]string{{"dd-roads", "line-width-transition"}, {"dd-roads", "line-color-transition"}, {"dd-buildings", "fill-extrusion-color-transition"}}) {
		duration := serde_json.value_index(layer_property(t, map_, property[0], property[1]), "duration")
		testing.expect_value(t, serde_json.value_as_f64(duration) or_else -1, 1700.0)
	}
}

@(test)
app__demos__tests__heat_radius_slider_updates_the_layer_within_its_advertised_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	finish_load(app, map_, app_select_demo(app, "heat-spread", map_))
	for c in ([?][2]f64{{23.0, 23.0}, {200.0, 60.0}}) {
		app_set_control(app, "radius", c[0], map_)
		radius := serde_json.value_as_f64(layer_property(t, map_, "heat", "heatmap-radius")) or_else -1
		testing.expect_value(t, radius, c[1])
	}
}

@(test)
app__demos__tests__picking_a_style_keeps_overlays_but_replaces_standalone_scenes_and_their_cameras :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	drop_requests(app_select_demo(app, "weather", map_))
	visit := app.visit
	finish_load(app, map_, app_pick_style(app, style_for("osm-carto"), map_))
	testing.expect_value(t, app.visit, visit)
	testing.expect_value(t, app_active_demo_id(app), "weather")

	finish_load(app, map_, app_select_demo(app, "roof-gallery", map_))
	arctic := style_for("arctic")
	camera, has_camera := arctic.camera.?
	testing.expect(t, has_camera)
	finish_load(app, map_, app_pick_style(app, arctic, map_))
	testing.expect_value(t, app_active_demo_id(app), nil)
	testing.expect_value(t, app.style.key, "arctic")
	actual := mln_engine.map_camera(map_)
	testing.expect(t, abs(actual.center.lat - camera.center.lat) < 1e-8)
	testing.expect(t, abs(actual.center.lon - camera.center.lon) < 1e-8)
	testing.expect(t, abs(actual.zoom - camera.zoom) < 1e-8)
}

@(test)
app__demos__tests__switching_between_standalone_demos_keeps_the_original_catalog_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	app_destroy(app)
	app^ = app_with_style(style_for("osm-carto"))
	center, _ := mln_style.lat_lng_make(41.0, 12.0)
	mln_engine.map_update_camera(map_, &{camera = {center = center, zoom = 11.0}})
	original := mln_engine.map_camera(map_)
	for name in ([?]string{"roof-gallery", "true-width"}) {
		finish_load(app, map_, app_select_demo(app, name, map_))
	}
	testing.expect(t, mln_engine.map_camera(map_).center != original.center)
	finish_load(app, map_, app_select_demo(app, nil, map_))
	testing.expect_value(t, app.style.key, "osm-carto")
	testing.expect(t, mln_engine.map_source(map_, "osm") != nil)
	testing.expect_value(t, mln_engine.map_camera(map_).center, original.center)
	testing.expect_value(t, mln_engine.map_camera(map_).zoom, original.zoom)
}

@(test)
app__demos__tests__a_video_button_toggles_the_playback_shown_in_the_sheet :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	loaded_map_with_players(t, &fixture, recording_players_create())
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	drop_requests(app_select_demo(app, "aerial-video", map_))
	drop_requests(app_finish_style(app, map_, nil))
	button: string
	for control in app_controls(t, app) {
		if _, ok := control.kind.(Control_Kind_Play); ok {
			button = control.id
			break
		}
	}
	for expected in ([?]bool{false, true}) {
		app_set_control(app, button, Control_Value_Trigger{}, map_)
		found := false
		for control in app_controls(t, app) {
			play, ok := control.kind.(Control_Kind_Play)
			found ||= ok && play.playing == expected
		}
		testing.expect(t, found)
		testing.expect_value(t, app_needs_tick(app), expected)
	}
}
