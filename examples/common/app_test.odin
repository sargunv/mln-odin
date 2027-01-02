#+test
#+private file
package mln_examples_common

// Sessions of the app and its map against the oracle's, and what no session
// shows.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The videos that a map plays, all on the test's thread, and what was asked of
// each. The test owns it, past the map.
Players :: struct {
	using arc:     support.Arc,
	video_players: mln_engine.Video_Players,
	// Since the step before. Each from `allocator`.
	events:        [dynamic]string, // Owned.
	sinks:         [dynamic]mln_engine.Frame_Sink, // Owned.
}

@(rodata)
players_vtable := mln_engine.Video_Players_VTable {
	open = players_open,
}

players_create :: proc() -> ^Players {
	self := support.arc_create(Players{}, proc(self: ^Players) {
		players_clear_events(self)
		delete(self.events)
		support.destroy_list(&self.sinks, mln_engine.frame_sink_destroy)
	})
	self.events = make([dynamic]string)
	self.sinks = make([dynamic]mln_engine.Frame_Sink)
	self.video_players = {
		owner  = &self.arc,
		vtable = &players_vtable,
	}
	return self
}

players_clear_events :: proc(self: ^Players) {
	for event in self.events {
		delete(event, self.events.allocator)
	}
	clear(&self.events)
}

players_log :: proc(self: ^Players, id: int, what: string) {
	append(&self.events, fmt.aprintf("%d %s", id, what, allocator = self.events.allocator))
}

Player :: struct {
	video_player: mln_engine.Video_Player,
	id:           int,
	players:      ^Players, // Strong.
	allocator:    runtime.Allocator,
}

@(rodata)
player_vtable := mln_engine.Video_Player_VTable {
	play = proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Player, "video_player")
		players_log(player.players, player.id, "play")
	},
	pause = proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Player, "video_player")
		players_log(player.players, player.id, "pause")
	},
	seek = proc(self: ^mln_engine.Video_Player, position: time.Duration) {
		player := container_of(self, Player, "video_player")
		players_log(player.players, player.id, fmt.tprintf("seek %d", i64(position)))
	},
	destroy = proc(self: ^mln_engine.Video_Player) {
		player := container_of(self, Player, "video_player")
		players_log(player.players, player.id, "drop")
		support.arc_release(player.players)
		free(player, player.allocator)
	},
}

players_open :: proc(
	self: ^mln_engine.Video_Players,
	request: mln_engine.Open_Request,
	allocator: runtime.Allocator,
) -> (
	^mln_engine.Video_Player,
	Maybe(string),
) {
	request := request
	defer mln_engine.open_request_destroy(&request)
	players := container_of(self, Players, "video_players")
	id := len(players.sinks)
	append(&players.sinks, request.frames)
	request.frames = {}
	urls := strings.join(request.urls[:], " ", context.temp_allocator)
	players_log(players, id, strings.concatenate({"open ", urls}, context.temp_allocator))
	player := new_clone(Player{{vtable = &player_vtable}, id, support.arc_clone(players), allocator}, allocator)
	return &player.video_player, nil
}

member :: proc(value: serde_json.Value, key: string) -> serde_json.Value {
	result, _ := serde_json.value_get(value, key)
	return result
}

text_of :: proc(value: serde_json.Value, key: string) -> string {
	text, _ := serde_json.value_as_str(member(value, key))
	return text
}

number_of :: proc(value: serde_json.Value, key: string) -> f64 {
	number, _ := serde_json.value_as_f64(member(value, key))
	return number
}

numbers_of :: proc(value: serde_json.Value, key: string) -> []f64 {
	array, _ := member(value, key).(serde_json.Array)
	numbers := make([]f64, len(array), context.temp_allocator)
	for item, i in array {
		numbers[i], _ = serde_json.value_as_f64(item)
	}
	return numbers
}

flag_of :: proc(value: serde_json.Value, key: string) -> bool {
	flag, _ := serde_json.value_as_bool(member(value, key))
	return flag
}

// What the host sets itself, past the panels.
step_settings :: proc(step: serde_json.Value) -> mln_engine.Camera_Settings_Options {
	options: mln_engine.Camera_Settings_Options
	if v := numbers_of(step, "max_pitch"); len(v) == 4 {
		options.max_pitch = mln_engine.Pitch_Limit_Curve {
			low_zoom   = v[0],
			high_zoom  = v[1],
			low_pitch  = v[2],
			high_pitch = v[3],
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
		}
	} else if len(v) == 1 {
		options.max_pitch = mln_engine.Pitch_Limit(v[0])
	}
	if v := numbers_of(step, "bearing"); len(v) == 2 {
		options.bearing = mln_engine.Bearing_Limit_Locked_Below {
			min_zoom = v[0],
			bearing  = v[1],
		}
	} else if len(v) == 1 {
		options.bearing = mln_engine.Bearing_Limit_Locked {
			bearing = v[0],
		}
	}
	if v := numbers_of(step, "elasticity"); len(v) == 4 {
		axis :: proc(axis: mln_engine.Axis_Elasticity, max_overscroll: f64) -> mln_engine.Axis_Elasticity {
			if max_overscroll == 0 {
				return mln_engine.AXIS_ELASTICITY_NONE
			}
			axis := axis
			axis.max_overscroll = max_overscroll
			return axis
		}
		options.elasticity = mln_engine.Camera_Elasticity {
			pan     = axis(mln_engine.AXIS_ELASTICITY_DEFAULT_PAN, v[0]),
			zoom    = axis(mln_engine.AXIS_ELASTICITY_DEFAULT_ZOOM, v[1]),
			pitch   = axis(mln_engine.AXIS_ELASTICITY_DEFAULT_PITCH, v[2]),
			bearing = axis(mln_engine.AXIS_ELASTICITY_DEFAULT_BEARING, v[3]),
		}
	}
	if v := numbers_of(step, "detents"); len(v) == 3 {
		detent :: proc(detent: mln_engine.Detent, width: f64) -> mln_engine.Detent {
			if width == 0 {
				return mln_engine.DETENT_DISABLED
			}
			detent := detent
			detent.width = width
			return detent
		}
		options.detents = mln_engine.Camera_Detents {
			zoom    = detent(mln_engine.DETENT_ZOOM, v[0]),
			bearing = detent(mln_engine.DETENT_BEARING, v[1]),
			pitch   = detent(mln_engine.DETENT_PITCH, v[2]),
		}
	}
	return options
}

// The map's camera settings that the panel sets, in temp memory.
settings_text :: proc(map_: ^mln_engine.Map) -> string {
	settings := mln_engine.map_camera_settings(map_)
	defer mln_engine.camera_settings_destroy(&settings)
	b := strings.builder_make(context.temp_allocator)
	write :: proc(b: ^strings.Builder, numbers: ..f64) {
		for number in numbers {
			strings.write_byte(b, ' ')
			support.write_rust_display_f64(b, number)
		}
	}
	strings.write_string(&b, "zoom")
	write(&b, settings.min_zoom, settings.max_zoom)
	switch limit in settings.max_pitch {
	case mln_engine.Pitch_Limit_Curve:
		strings.write_string(&b, "; pitch curve")
		write(&b, limit.low_zoom, limit.high_zoom, limit.low_pitch, limit.high_pitch)
	case f64:
		strings.write_string(&b, "; pitch fixed")
		write(&b, limit)
	}
	switch limit in settings.bearing {
	case mln_engine.Bearing_Limit_Locked_Below:
		strings.write_string(&b, "; bearing below")
		write(&b, limit.min_zoom, limit.bearing)
	case mln_engine.Bearing_Limit_Free:
		strings.write_string(&b, "; bearing free")
	case mln_engine.Bearing_Limit_Locked:
		strings.write_string(&b, "; bearing locked")
		write(&b, limit.bearing)
	}
	fmt.sbprintf(&b, "; trackball %v; elasticity", settings.globe_pan_mode == .Trackball)
	e := settings.elasticity
	for a, i in ([]mln_engine.Axis_Elasticity{e.pan, e.zoom, e.pitch, e.bearing}) {
		strings.write_string(&b, "," if i > 0 else "")
		write(&b, a.max_overscroll, a.resistance)
		fmt.sbprintf(&b, " %d", i64(a.response / time.Millisecond))
		write(&b, a.damping_ratio)
	}
	strings.write_string(&b, "; detents")
	for d, i in ([]mln_engine.Detent{settings.detents.zoom, settings.detents.bearing, settings.detents.pitch}) {
		strings.write_string(&b, "," if i > 0 else "")
		write(&b, d.spacing, d.offset, d.width, d.strength, d.snap_tolerance)
	}
	return strings.to_string(b)
}

// The features of the step's GeoJSON, each with its layer. In temp memory.
step_features :: proc(t: ^testing.T, step: serde_json.Value) -> []mln_engine.Tile_Feature {
	context.allocator = context.temp_allocator
	parsed, parse_err := geojson.geo_json_from_str(text_of(step, "geojson"))
	testing.expect(t, parse_err == nil)
	features, err := mln_style.features(parsed)
	testing.expect(t, err == nil)
	result := make([dynamic]mln_engine.Tile_Feature)
	layers, _ := member(step, "layers").(serde_json.Array)
	for feature, i in features {
		tile_feature := mln_engine.tile_feature_from_feature(feature)
		tile_feature.layer, _ = serde_json.value_as_str(layers[i])
		append(&result, tile_feature)
	}
	return result[:]
}

// The tile whose features tell what data an edit set. They are those of the
// oracle's `data_tile`.
data_tile :: proc(source: string) -> mln_style.Canonical_Tile_ID {
	switch source {
	case "app-aerial-outline":
		return mln_style.canonical_tile_id_make(13, 1308, 3172)
	case "app-flight":
		return mln_style.canonical_tile_id_make(13, 1590, 3188)
	}
	return {}
}

// The data that an edit gave `source`: its heights, and its lines in a tile. In
// temp memory; not ok while it has the style's.
data_text :: proc(t: ^testing.T, source: ^mln_style.Source) -> (text: string, ok: bool) {
	data := mln_builtins.geojson_data(source)
	if data == nil {
		return "", false
	}
	b := strings.builder_make(context.temp_allocator)
	if range, has_range := mln_builtins.geo_json_data_height_range(data).?; has_range {
		strings.write_string(&b, "heights ")
		support.write_rust_display_f32(&b, range.min)
		strings.write_byte(&b, ' ')
		support.write_rust_display_f32(&b, range.max)
	}
	features := mln_builtins.geo_json_data_tile(data, data_tile(mln_style.source_id(source)))
	defer support.arc_release(features)
	for feature in features.geo_json_features {
		geometry, _ := feature.geometry.?
		line, is_line := geometry.(geo_types.Line_String(i16))
		testing.expect(t, is_line)
		strings.write_string(&b, "; LINESTRING(")
		for coord, i in line.coords {
			fmt.sbprintf(&b, ",%d %d" if i > 0 else "%d %d", coord.x, coord.y)
		}
		strings.write_byte(&b, ')')
	}
	return strings.to_string(b), true
}

// An app and its map.
Session :: struct {
	app:       App,
	map_:      mln_engine.Map,
	pool:      mln_engine.Pool,
	players:   ^Players, // Strong.
	clock:     mln_engine.Transform_Frame_Clock,
	start:     time.Tick,
	waited_ms: f64,
	// The styles asked for that haven't been loaded.
	loads:     [dynamic]Style_Load, // Owned.
}

// `style` is the one the app starts with, or nil for the default one. Free it
// with `session_destroy`; `self` must not move until then.
session_init :: proc(t: ^testing.T, self: ^Session, style: Maybe(string)) {
	self.pool = mln_engine.pool_make(1)
	self.players = players_create()
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	options.video_players = mln_engine.video_players_retain(&self.players.video_players)
	err: mln_style.Error
	self.map_, err = offline_map_make(options, &self.pool)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	self.start = mln_style.clock_now(nil)
	self.waited_ms = 0
	self.clock = mln_engine.map_frame_clock(&self.map_)
	mln_engine.transform_frame_clock_hold(&self.clock, self.start)
	if key, ok := style.?; ok {
		self.app = app_with_style(style_for(key))
	} else {
		self.app = app_make()
	}
	self.loads = make([dynamic]Style_Load)
}

session_destroy :: proc(self: ^Session) {
	for &load in self.loads {
		style_load_destroy(&load)
	}
	delete(self.loads)
	app_destroy(&self.app)
	mln_engine.transform_frame_clock_destroy(&self.clock)
	mln_engine.map_destroy(&self.map_)
	mln_engine.pool_destroy(&self.pool)
	support.arc_release(self.players)
}

style_load_destroy :: proc(self: ^Style_Load) {
	if demo, ok := self.(Style_Load_Demo); ok {
		delete(demo.json)
	}
}

set_style_json :: proc(t: ^testing.T, map_: ^mln_engine.Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(map_, json_); err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(err), loc = loc)
	}
}

tap_of :: proc(step: serde_json.Value) -> Tap_Event {
	tap := Tap_Event {
		screen = {number_of(step, "x"), number_of(step, "y")},
	}
	if member(step, "lat") != nil {
		position, _ := mln_style.lat_lng_make(number_of(step, "lat"), number_of(step, "lng"))
		tap.lng_lat = position
	}
	return tap
}

popup_text :: proc(popup: ^Maybe(Map_Popup)) -> string {
	if open, ok := &popup.?; ok {
		return serde_json.write_document(open, map_popup_to_json, allocator = context.temp_allocator)
	}
	return "null"
}

// Makes the step that starts each line of a golden, and appends to `did` what
// it answered. Returns the app's requests.
run_step :: proc(
	t: ^testing.T,
	self: ^Session,
	step: serde_json.Value,
	did: ^[dynamic]string,
) -> [dynamic]Host_Request {
	app := &self.app
	map_ := &self.map_
	projection: Maybe(string)
	if name, ok := serde_json.value_as_str(member(step, "projection")); ok {
		projection = name
	}
	optional :: proc(step: serde_json.Value, key: string) -> Maybe(f64) {
		number, ok := serde_json.value_as_f64(member(step, key))
		return number if ok else nil
	}
	switch op := text_of(step, "op"); op {
	case "base":
		set_style_json(t, map_, text_of(step, "json"))
	case "select":
		id: Maybe(string)
		if text, ok := serde_json.value_as_str(member(step, "id")); ok {
			id = text
		}
		return app_select_demo(app, id, map_)
	case "load":
		for &load in self.loads {
			_, own := load.(Style_Load_Demo)
			json_, stands_in := serde_json.value_as_str(member(step, "json"))
			if own || !stands_in {
				app_load_style(app, &load, map_)
				continue
			}
			// The step has the style, as the catalog's is at a URL.
			app.scene.loading = true
			if key, ok := load.(Style_Load_Catalog); ok {
				style_entry_destroy(&app.style)
				app.style = style_for(string(key))
			}
			set_style_json(t, map_, json_)
		}
		for &load in self.loads {
			style_load_destroy(&load)
		}
		clear(&self.loads)
		return app_finish_style(app, map_, projection)
	case "loaded":
		return app_on_style_loaded(app, map_)
	case "finish":
		return app_finish_style(app, map_, projection)
	case "fail":
		app_style_failed(app)
	case "pick":
		return app_pick_style(app, style_for(text_of(step, "style")), map_)
	case "override":
		app_override_camera(app, {camera = {zoom = number_of(step, "zoom")}})
	case "edit":
		edit := Control_Edit {
			id = text_of(step, "id"),
		}
		switch text_of(step, "panel") {
		case "tools":
			edit.panel = Panel_Tools{}
		case "camera":
			edit.panel = Panel_Camera{}
		case "lod":
			edit.panel = Panel_Lod{}
		case "stale":
			edit.panel = Panel_Demo(app.visit - 1)
		case:
			edit.panel = Panel_Demo(app.visit)
		}
		err: serde_json.Error
		edit.value, err = control_value_from_json(member(step, "value"))
		defer control_value_destroy(&edit.value)
		testing.expect(t, err == nil)
		return app_edit(app, edit, map_)
	case "restore":
		tools, tools_err := tool_state_from_json(member(step, "tools"))
		lod, lod_err := lod_state_from_json(member(step, "lod"))
		testing.expect(t, tools_err == nil && lod_err == nil)
		app_restore_view(app, tools, lod, map_)
	case "sync_lod":
		app_sync_lod(app, map_)
	case "sync":
		settings := mln_engine.map_camera_settings(map_)
		defer mln_engine.camera_settings_destroy(&settings)
		app_sync_camera_settings(app, &settings)
	case "live":
		camera, err := live_camera_from_json(member(step, "camera"))
		testing.expect(t, err == nil)
		app_set_live_camera(app, camera)
	case "settings":
		options := step_settings(step)
		testing.expect(t, mln_engine.map_set_camera_settings(map_, &options) == nil)
	case "jump":
		camera := mln_engine.Camera_Options {
			zoom    = optional(step, "zoom"),
			pitch   = optional(step, "pitch"),
			bearing = optional(step, "bearing"),
		}
		if member(step, "lat") != nil {
			center, _ := mln_style.lat_lng_make(number_of(step, "lat"), number_of(step, "lng"))
			camera.center = center
		}
		mln_engine.map_jump_to(map_, &camera)
	case "clear_popup":
		app_clear_popup(app)
	case "tick":
		return app_tick(app, number_of(step, "ms"), map_)
	case "frame":
		return app_frame(app, number_of(step, "now"), map_)
	case "video":
		size := mln_gfx.Size{1, 1}
		pixels := mln_engine.video_pixels_rgba(size, slice.clone_to_dynamic([]u8{0, 0, 0, 255}))
		player := support.saturating_cast(int, number_of(step, "player"))
		frame := mln_engine.Video_Frame {
			size   = size,
			pixels = pixels,
			time   = optional(step, "time"),
		}
		mln_engine.frame_sink_push(&self.players.sinks[player], frame)
	case "tap":
		return app_on_tap(app, tap_of(step), map_)
	case "popup":
		active, is_active := app.active.?
		if !is_active {
			testing.fail_now(t, "a popup of no demo")
		}
		hit := Query_Hit {
			layer      = "l",
			geometry   = "Point",
			properties = make([dynamic]Map_Popup_Row, context.temp_allocator),
		}
		properties, _ := member(step, "properties").(serde_json.Object)
		for property in properties {
			text, _ := serde_json.value_as_str(property.value)
			append(&hit.properties, Map_Popup_Row{property.key, text})
		}
		layers := strings.join(active.demo.vtable.pick_layers, " ", context.temp_allocator)
		append(did, fmt.tprintf("layers %s", layers))
		popup: Maybe(Map_Popup)
		if made, ok := demo_popup(active.demo, tap_of(step), &hit, context.temp_allocator); ok {
			popup = made
		}
		append(did, fmt.tprintf("popup %s", popup_text(&popup)))
	case "inspect":
		inspect(t, self, step, did)
	case "camera_change":
		change := mln_engine.Camera_Change {
			source = .Gesture if flag_of(step, "gesture") else .Command,
			parts = {pan = flag_of(step, "pan"), zoom = true, bearing = flag_of(step, "bearing"), pitch = true},
			gesture_in_progress = flag_of(step, "in_progress"),
		}
		return app_on_camera_change(app, change, map_)
	case "fetched":
		request := support.saturating_cast(u64, number_of(step, "request"))
		if body, ok := serde_json.value_as_str(member(step, "body")); ok {
			return app_on_fetch_result(app, request, body, nil, map_)
		}
		return app_on_fetch_result(app, request, "", "offline", map_)
	case "wait":
		self.waited_ms += number_of(step, "ms")
		now := time.tick_add(self.start, time.Duration(self.waited_ms) * time.Millisecond)
		mln_engine.transform_frame_clock_hold(&self.clock, now)
		mln_engine.map_sample_frame(map_)
	case:
		testing.fail_now(t, op)
	}
	return {}
}

// What inspecting the features of `step` shows.
inspect :: proc(t: ^testing.T, self: ^Session, step: serde_json.Value, did: ^[dynamic]string) {
	features := step_features(t, step)
	tap := tap_of(step)
	for &feature in features {
		hit := query_hit_from_feature(&feature)
		defer query_hit_destroy(&hit)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "hit ")
		s := serde_json.Serializer {
			b = &b,
		}
		serde_json.serializer_begin_array(&s)
		serde_json.serializer_element(&s)
		serde_json.serializer_str(&s, hit.layer)
		serde_json.serializer_element(&s)
		if id, ok := hit.id.?; ok {
			serde_json.serializer_str(&s, id)
		} else {
			serde_json.serializer_null(&s)
		}
		serde_json.serializer_element(&s)
		serde_json.serializer_str(&s, hit.geometry)
		serde_json.serializer_element(&s)
		serde_json.serializer_list(&s, hit.properties[:], map_popup_row_to_json)
		serde_json.serializer_end_array(&s)
		append(did, strings.to_string(b))
	}
	popup: Maybe(Map_Popup)
	defer {
		if open, ok := &popup.?; ok {
			map_popup_destroy(open)
		}
	}
	first: ^Query_Hit
	more := 0
	inspection, is_hit := inspection_from_features(features)
	defer if is_hit {
		inspection_destroy(&inspection)
	}
	if is_hit {
		popup = inspection_popup(&inspection, tap.screen)
		first = &inspection.first
		more = inspection.more
	}
	append(did, fmt.tprintf("popup %s", popup_text(&popup)))
	app_clear_popup_quietly(&self.app)
	self.app.scene.popup = popup_from_hits(tap, first, more, self.app.allocator)
	append(did, fmt.tprintf("tapped %s", popup_text(&self.app.scene.popup)))
}

app_clear_popup_quietly :: proc(app: ^App) {
	if open, ok := &app.scene.popup.?; ok {
		map_popup_destroy(open)
		app.scene.popup = nil
	}
}

request_text :: proc(request: Host_Request) -> string {
	switch v in request {
	case Host_Request_Load_Style:
		switch load in v.load {
		case Style_Load_Current:
			return "load current"
		case Style_Load_Catalog:
			return fmt.tprintf("load catalog %s", string(load))
		case Style_Load_Demo:
			return fmt.tprintf("load demo %v %s", load.dark, load.json)
		}
	case Host_Request_Set_Projection:
		return fmt.tprintf("projection %s", v.name.? or_else "-")
	case Host_Request_Set_Globe_Trackball:
		return fmt.tprintf("trackball %v", bool(v))
	case Host_Request_Set_Center_Anchored_Zoom:
		return fmt.tprintf("anchored %v", bool(v))
	case Host_Request_Sync_Opening_Hours_Clock:
		return fmt.tprintf("clock %d", i64(v))
	case Host_Request_Fetch_Json:
		return fmt.tprintf("fetch %d %s", v.request_id, v.url)
	}
	return ""
}

// Appends what the step had the players and the app's log do, and forgets it.
append_events :: proc(self: ^Session, capture: ^support.Capture, did: ^[dynamic]string) {
	// The map drops the players of a style it replaces in no set order.
	events := self.players.events[:]
	drops := 0
	for event, i in events {
		if !strings.has_suffix(event, " drop") {
			drops = i + 1
		} else {
			slice.sort(events[drops:i + 1])
		}
	}
	for event in events {
		append(did, fmt.tprintf("player %s", event))
	}
	players_clear_events(self.players)

	last := ""
	count := 0
	for event in capture.events {
		if event.target != "mln_example::app" {
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		@(static, rodata)
		levels := [support.Level]string {
			.Trace = "TRACE ",
			.Debug = "DEBUG ",
			.Info  = "INFO ",
			.Warn  = "WARN ",
			.Error = "ERROR ",
		}
		strings.write_string(&b, levels[event.level])
		support.event_write_line(&b, event)
		line := strings.to_string(b)
		if line != last {
			if count > 0 {
				append(did, fmt.tprintf("log %d %s", count, last))
			}
			last = line
			count = 0
		}
		count += 1
	}
	if count > 0 {
		append(did, fmt.tprintf("log %d %s", count, last))
	}
	support.capture_destroy(capture)
	capture^ = support.capture_make()
}

// What the app and its map show, by name, in temp memory.
shown_of :: proc(t: ^testing.T, self: ^Session) -> map[string]string {
	context.allocator = context.temp_allocator
	app, map_ := &self.app, &self.map_
	shown := make(map[string]string)
	put_controls :: proc(shown: ^map[string]string, panel: string, rows: []Control) -> string {
		ids := make([dynamic]string)
		for &row in rows {
			append(&ids, row.id)
			shown[fmt.tprintf("%s %s", panel, row.id)] = serde_json.write_document(&row, control_to_json)
		}
		return strings.join(ids[:], " ")
	}
	snapshot := app_snapshot(app)
	shown["active"] = "none"
	if active, ok := snapshot.active.?; ok {
		ids := put_controls(&shown, "control", active.controls)
		shown["active"] = fmt.tprintf("%s %d %v: %s", active.id, active.visit, active.owns_style, ids)
	}
	shown["tools"] = put_controls(&shown, "tool", snapshot.tool_controls)
	shown["cameras"] = put_controls(&shown, "camera", snapshot.camera)
	shown["lods"] = put_controls(&shown, "lod", snapshot.lod)
	shown["popup"] = popup_text(&snapshot.popup)
	tools := serde_json.write_document(&snapshot.tools, tool_state_to_json)
	lod := serde_json.write_document(&snapshot.lod_settings, lod_state_to_json)
	shown["settings"] = fmt.tprintf("[%s,%s]", tools, lod)
	style_name := app.style.key.? or_else app.style.name
	shown["app"] = fmt.tprintf("%s %v %v", style_name, app_needs_tick(app), app_can_hover(app))
	shown["revision"] = fmt.tprint(app.revision)
	map_snapshot := mln_engine.map_snapshot(map_)
	defer mln_engine.map_snapshot_destroy(&map_snapshot)
	b := strings.builder_make()
	support.write_rust_display_f64(&b, map_snapshot.tile.lod_zoom_tolerance)
	strings.write_byte(&b, ' ')
	support.write_rust_display_f64(&b, map_snapshot.tile.lod_zoom_shift)
	shown["tile"] = strings.to_string(b)
	shown["limits"] = settings_text(map_)
	c := mln_engine.map_camera(map_)
	shown["view"] = fmt.tprintf(
		"%.7f %.7f %.6f %.6f %.6f %.6f %.6f", // lint: fmt-verb (no value here is a tie, so every rounding agrees)
		c.center.lat,
		c.center.lon,
		c.zoom,
		c.pitch,
		c.bearing,
		c.roll,
		c.fov,
	)
	style := &map_.style.style
	ids := make([dynamic]string)
	layers := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&layers) {
		id := mln_style.layer_id(layer)
		append(&ids, id)
		shown[fmt.tprintf("layer %s", id)] = mln_style.style_layer_json(style, id) or_else ""
	}
	shown["layers"] = strings.join(ids[:], " ")
	clear(&ids)
	sources := mln_style.source_list_iter(style.sources)
	for source in mln_style.source_list_iter_next(&sources) {
		id := mln_style.source_id(source)
		append(&ids, id)
		shown[fmt.tprintf("source %s", id)] = mln_engine.map_source_json(map_, id) or_else ""
		if text, ok := data_text(t, source); ok {
			shown[fmt.tprintf("data %s", id)] = text
		}
	}
	shown["sources"] = strings.join(ids[:], " ")
	for name in ([?]string{"light", "sky", "projection", "terrain", "transition"}) {
		value, err := mln_style.style_root_property_json(style, name)
		testing.expect(t, err == nil)
		shown[fmt.tprintf("root %s", name)] = value.? or_else "-"
	}
	shown["state"] = mln_style.style_global_state_json(style)
	for image in style.images.image_list {
		size := mln_style.style_image_size(image)
		ratio := strings.builder_make()
		support.write_rust_display_f32(&ratio, image.pixel_ratio)
		shown[fmt.tprintf("image %s", image.id)] = fmt.tprintf(
			"%dx%d %s %v %v",
			size.width,
			size.height,
			strings.to_string(ratio),
			image.sdf,
			image.keep_unused,
		)
	}
	reader := mln_engine.map_update_reader(map_)
	defer mln_engine.update_reader_destroy(&reader)
	update, updated := mln_engine.update_reader_latest(&reader)
	defer mln_engine.update_destroy(&update)
	if updated {
		for id, frame in update.parameters.image_frames.image_frames {
			pixels, is_pixels := frame.image_frame.(mln_style.Premultiplied_Image)
			testing.expect(t, is_pixels, id)
			shown[fmt.tprintf("frame %s", id)] = fmt.tprintf("%016x", hash.fnv64a(pixels.data[:]))
		}
	}
	return shown
}

// Plays the steps of the golden `<name>.jsonl` on an app and a map, and compares
// after each what the oracle's did and showed.
play_session :: proc(t: ^testing.T, name: string) {
	path := testkit.package_file(fmt.tprintf("testdata/app/sessions/%s.jsonl", name))
	golden, read_err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	session: Session
	session_init(t, &session, nil)
	defer session_destroy(&session)
	expected := make(map[string]string)
	defer {
		for key, text in expected {
			delete(key)
			delete(text)
		}
		delete(expected)
	}

	count := 0
	failures := 0
	lines := string(golden)
	for line in strings.split_lines_iterator(&lines) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		record, err := serde_json.from_str(line, context.temp_allocator)
		testing.expect(t, err == nil, line)
		step := member(record, "step")
		did := make([dynamic]string, context.temp_allocator)
		if text_of(step, "op") == "restart" {
			session_destroy(&session)
			style: Maybe(string)
			if key, ok := serde_json.value_as_str(member(step, "style")); ok {
				style = key
			}
			session_init(t, &session, style)
		} else {
			logger := context.logger
			context.logger = support.subscriber_logger(&subscriber)
			requests := run_step(t, &session, step, &did)
			context.logger = logger
			for &request in requests {
				append(&did, request_text(request))
				if load, ok := request.(Host_Request_Load_Style); ok {
					// The session's now.
					append(&session.loads, load.load)
					request = Host_Request_Set_Globe_Trackball(false)
				}
			}
			host_requests_destroy(&requests)
		}
		append_events(&session, &capture, &did)
		expect_text :: proc(t: ^testing.T, step: serde_json.Value, at: int, name, got, want: string) -> bool {
			if got == want || testkit.golden_text(got, want, hashes = strings.has_prefix(name, "frame ")) {
				return true
			}
			step_text := serde_json.to_string(step, context.temp_allocator)
			STEP_SHOWN :: 120
			same := 0
			for same < min(len(got), len(want)) && got[same] == want[same] {
				same += 1
			}
			TEXT_SHOWN :: 600
			from := max(same - 60, 0)
			testing.expectf(
				t,
				false,
				"%s after step %d, %s, from byte %d\n     got %s\nexpected %s",
				name,
				at,
				step_text[:min(len(step_text), STEP_SHOWN)],
				from,
				got[from:min(len(got), from + TEXT_SHOWN)],
				want[from:min(len(want), from + TEXT_SHOWN)],
			)
			return false
		}
		expected_did, _ := member(record, "did").(serde_json.Array)
		for i in 0 ..< max(len(did), len(expected_did)) {
			got := did[i] if i < len(did) else "(nothing)"
			want := "(nothing)"
			if i < len(expected_did) {
				want, _ = serde_json.value_as_str(expected_did[i])
			}
			failures += 0 if expect_text(t, step, count, "did", got, want) else 1
		}
		// What didn't change since the step before is left out.
		if changes, ok := member(record, "shown").(serde_json.Object); ok {
			for change in changes {
				old_key, old_text := delete_key(&expected, change.key)
				delete(old_key)
				delete(old_text)
				if text, is_text := serde_json.value_as_str(change.value); is_text {
					expected[strings.clone(change.key)] = strings.clone(text)
				}
			}
		}
		shown := shown_of(t, &session)
		for key, text in shown {
			want := expected[key] or_else "(nothing)"
			failures += 0 if expect_text(t, step, count, key, text, want) else 1
		}
		for key, text in expected {
			if key not_in shown {
				failures += 0 if expect_text(t, step, count, key, "(nothing)", text) else 1
			}
		}
		count += 1
		// The steps that follow a wrong one would only say so again.
		if failures > 0 {
			return
		}
	}
	testing.expect(t, count > 0)
}

@(test)
port__app__mod__the_app_changes_styles_and_demos_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "app")
}

@(test)
port__app__mod__the_panels_do_what_rusts_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "panels")
}

@(test)
port__app__demos__landmarks__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "landmarks")
}

@(test)
port__app__demos__sunlight__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "sunlight")
}

@(test)
port__app__demos__live_location__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "live-location")
}

@(test)
port__app__demos__global_atmosphere__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "global-atmosphere")
}

@(test)
port__app__demos__elevated_streets__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "elevated-streets")
}

@(test)
port__app__demos__drone_flight__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "drone-flight")
}

@(test)
port__app__demos__aerial_video__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "aerial-video")
}

@(test)
port__app__demos__forecast__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "forecast")
}

@(test)
port__app__demos__weather__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "weather")
}

@(test)
port__app__demos__starfield__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "starfield")
}

@(test)
port__app__demos__image_effects__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "image-effects")
}

@(test)
port__app__demos__data_driven__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "data-driven")
}

@(test)
port__app__demos__true_width__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "true-width")
}

@(test)
port__app__demos__street_names__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "street-names")
}

@(test)
port__app__demos__highway_shields__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "highway-shields")
}

@(test)
port__app__demos__world_flags__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "world-flags")
}

@(test)
port__app__demos__open_now__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "open-now")
}

@(test)
port__app__demos__city_flights__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "city-flights")
}

@(test)
port__app__demos__roof_gallery__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "roof-gallery")
}

@(test)
port__app__demos__heat_spread__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "heat-spread")
}

@(test)
port__app__mod__layers_go_before_the_first_candidate_or_label :: proc(t: ^testing.T) {
	testkit.begin(t)
	session: Session
	session_init(t, &session, nil)
	defer session_destroy(&session)
	map_ := &session.map_
	style_json := `{"version":8,"sources":{"s":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
		"layers":[{"id":"bg","type":"background"},{"id":"label","type":"symbol","source":"s"},
		{"id":"line","type":"line","source":"s"}]}`
	testing.expect(t, mln_engine.map_set_style_json(map_, style_json) == nil)
	requests := make([dynamic]Host_Request)
	defer host_requests_destroy(&requests)
	state: Scene_State
	cx := Scene{map_, &requests, &state}
	layer_ids :: proc(map_: ^mln_engine.Map) -> string {
		ids := make([dynamic]string, context.temp_allocator)
		layers := mln_style.style_layers(&map_.style.style)
		for layer in mln_style.style_layers_next(&layers) {
			append(&ids, mln_style.layer_id(layer))
		}
		return strings.join(ids[:], " ", context.temp_allocator)
	}
	scene_add_layer_json_before_first(&cx, `{"id":"a","type":"background"}`, {"nope", "line", "bg"})
	testing.expect_value(t, layer_ids(map_), "bg label a line")
	scene_add_layer_json_before_first(&cx, `{"id":"b","type":"background"}`, {"nope"})
	testing.expect_value(t, layer_ids(map_), "bg label a line b")
	scene_add_layer_json_before_labels(&cx, `{"id":"c","type":"background"}`, {"nope"})
	testing.expect_value(t, layer_ids(map_), "bg c label a line b")
	scene_add_layer_json_before_labels(&cx, `{"id":"d","type":"background"}`, {"bg", "line"})
	testing.expect_value(t, layer_ids(map_), "d bg c label a line b")
	scene_remove_layer(&cx, "b")
	scene_remove_layer(&cx, "nope")
	scene_add_layer_json(&cx, `{"id":"e","type":"background"}`, "bg")
	testing.expect_value(t, layer_ids(map_), "d e bg c label a line")

	// What isn't there is logged, and answers nothing.
	scene_video_play(&cx, "s")
	scene_video_pause(&cx, "nope")
	scene_video_seek(&cx, "nope", 0)
	_, _, has_time := scene_video_frame_time(&cx, "s")
	testing.expect(t, !has_time)
	testing.expect_value(t, scene_video_frame_generation(&cx, "nope"), 0)
}

@(test)
port__app__mod__following_anchors_gestures_at_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	following := gesture_options_for_follow(true)
	testing.expect_value(t, following.gestures.pinch.zoom_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, following.gestures.drag.rotate_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect(t, following != mln_engine.GESTURE_OPTIONS_DEFAULT)
	apply_follow_anchors(&following, false)
	testing.expect_value(t, following, mln_engine.GESTURE_OPTIONS_DEFAULT)
	testing.expect_value(t, gesture_options_for_follow(false), mln_engine.GESTURE_OPTIONS_DEFAULT)
}
