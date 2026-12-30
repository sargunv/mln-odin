#+test
#+private file
package mln_examples_common

// Tests of the aerial-video, city-flights, forecast, global-atmosphere and
// live-location probes: the footprints of the video, the JSON that they write,
// and a session of each against the oracle's.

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

// The bits are those of the oracle, built with optimizations.
@(test)
port__lab__probes__aerial_video__footprint_coords_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		mode:       string,
		position_s: f64,
		want:       [4][2]u64,
	}
	cases := []Case {
		{
			"oblique",
			0.0,
			{
				{0xc05ea113cde00000, 0x4042c7f82fcd048a},
				{0xc05ea0f537e00000, 0x4042c8499bf072de},
				{0xc05ea0d802000000, 0x4042c80db8b09fe2},
				{0xc05ea0e241800000, 0x4042c7edc38c24ce},
			},
		},
		{
			"sweep",
			0.0,
			{
				{0xc05ea100a3ab1436, 0x4042c7f02ff8107a},
				{0xc05ea0f8f8441c4d, 0x4042c83067400a53},
				{0xc05ea0db94c198f1, 0x4042c828a3b94b5d},
				{0xc05ea0e0844f368b, 0x4042c7e7edac0691},
			},
		},
		{
			"sweep",
			1.3,
			{
				{0xc05ea0f3f4ba96d6, 0x4042c812eeb9e187},
				{0xc05ea0eb16b705c0, 0x4042c852c27aba31},
				{0xc05ea0cddbaffc6c, 0x4042c8499e260594},
				{0xc05ea0d40087fa49, 0x4042c8092ac7d18b},
			},
		},
		{
			"sweep",
			7.77,
			{
				{0xc05ea0f333e4b1f4, 0x4042c7dad617c8d3},
				{0xc05ea0d543006211, 0x4042c807c3337284},
				{0xc05ea0c04f614186, 0x4042c7e62e1aba3d},
				{0xc05ea0dc37de8c29, 0x4042c7b65061a1cb},
			},
		},
		{
			"sweep",
			12.6,
			{
				{0xc05ea120611532a9, 0x4042c83253d2e3e7},
				{0xc05ea103f37672eb, 0x4042c861a8c180f8},
				{0xc05ea0eded567849, 0x4042c841d912b1c9},
				{0xc05ea1083a97e433, 0x4042c80fbf687888},
			},
		},
	}
	for c in cases {
		coords := footprint_coords(c.mode, c.position_s)
		for p, i in coords {
			got := [2]u64{transmute(u64)p[0], transmute(u64)p[1]}
			testing.expectf(
				t,
				got == c.want[i],
				"%s at %v, corner %d: %x, want %x",
				c.mode,
				c.position_s,
				i,
				got,
				c.want[i],
			)
		}
	}
}

// The probes free what they own, and the JSON that they write
// without the lab's readers is JSON.
@(test)
port__lab__probes__probes_write_json_and_free_what_they_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_json :: proc(t: ^testing.T, text: string, loc := #caller_location) {
		_, err := serde_json.from_str(text, context.temp_allocator)
		testing.expectf(t, err == nil, "not JSON: %s", text, loc = loc)
	}

	video := aerial_video_probe_default()
	defer aerial_video_probe_destroy(&video)
	expect_json(t, aerial_video_probe_video_source_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_probe_video_layer_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_probe_outline_source_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_probe_outline_layer_json(&video, context.temp_allocator))

	atmosphere := global_atmosphere_probe_default()
	defer global_atmosphere_probe_destroy(&atmosphere)
	specs := global_atmosphere_probe_validation_specs(&atmosphere, context.temp_allocator)
	testing.expect_value(t, len(specs), 3)
	for spec in specs {
		expect_json(t, spec.source_json)
		expect_json(t, spec.layer_json)
	}

	location := live_location_probe_default()
	defer live_location_probe_destroy(&location)
	expect_json(t, live_location_probe_puck_layer_json(&location, context.temp_allocator))

	forecast := forecast_probe_default()
	defer forecast_probe_destroy(&forecast)
	expect_json(t, forecast_probe_build_style_json(context.temp_allocator))

	flights := city_flights_probe_default()
	defer city_flights_probe_destroy(&flights)
}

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

flag_of :: proc(value: serde_json.Value, key: string) -> bool {
	flag, _ := serde_json.value_as_bool(member(value, key))
	return flag
}

write_numbers :: proc(b: ^strings.Builder, numbers: ..f64) {
	for number in numbers {
		strings.write_byte(b, ' ')
		support.write_rust_display_f64(b, number)
	}
}

// In temp memory, as every text of a step is.
effect_text :: proc(t: ^testing.T, effect: Lab_Effect) -> string {
	b := strings.builder_make(context.temp_allocator)
	optional :: proc(b: ^strings.Builder, name: string, value: Maybe(f64)) {
		strings.write_string(b, name)
		if number, ok := value.?; ok {
			support.write_rust_display_f64(b, number)
		} else {
			strings.write_byte(b, '-')
		}
	}
	effect := effect
	#partial switch &v in effect {
	case Lab_Effect_Load_Style_Json:
		return fmt.tprintf("load_style %v %s", v.dark, v.json)
	case Lab_Effect_Load_Catalog_Style:
		return fmt.tprintf("load_catalog %s", v)
	case Lab_Effect_Restore_Catalog_Style:
		return "restore"
	case ^mln_engine.Camera_Update:
		testing.expect(t, v.camera.anchor == nil && v.camera.fov == nil)
		fmt.sbprintf(&b, "camera %v ", v.mode)
		if center, ok := v.camera.center.?; ok {
			support.write_rust_display_f64(&b, center.lat)
			write_numbers(&b, center.lon)
		} else {
			strings.write_string(&b, "- -")
		}
		optional(&b, " zoom=", v.camera.zoom)
		optional(&b, " pitch=", v.camera.pitch)
		optional(&b, " bearing=", v.camera.bearing)
		optional(&b, " roll=", v.camera.roll)
		if duration, ok := v.animation.duration.?; ok {
			fmt.sbprintf(&b, " %d %v", i64(duration), v.phase)
		} else {
			fmt.sbprintf(&b, " - %v", v.phase)
		}
	case Lab_Effect_Fit_Bounds:
		strings.write_string(&b, "fit")
		write_numbers(
			&b,
			v.bounds.sw.lat,
			v.bounds.sw.lon,
			v.bounds.ne.lat,
			v.bounds.ne.lon,
			v.margin.top,
			v.margin.left,
			v.margin.bottom,
			v.margin.right,
		)
		fmt.sbprintf(&b, " %v ", v.mode)
		if duration, ok := v.duration_ms.?; ok {
			fmt.sbprint(&b, duration)
		} else {
			strings.write_byte(&b, '-')
		}
	case Lab_Effect_Set_Projection:
		return fmt.tprintf("projection %s", v.name.? or_else "-")
	case Lab_Effect_Set_Center_Anchored_Zoom:
		return fmt.tprintf("anchored %v", bool(v))
	case Lab_Effect_Fetch_Json:
		return fmt.tprintf("fetch %d %s", v.request_id, v.url)
	case:
		return fmt.tprint("an effect of no showcase here:", effect)
	}
	return strings.to_string(b)
}

// What a GeoJSON source draws: the GeoJSON that the style gives, or the
// features that data set later has in a tile.
append_data_texts :: proc(
	t: ^testing.T,
	texts: ^[dynamic]string,
	map_: ^mln_engine.Map,
	source_id: string,
	z: u8,
	x, y: u32,
) {
	source := mln_engine.map_source(map_, source_id)
	if source == nil {
		return
	}
	data := mln_builtins.geojson_data(source)
	if data == nil {
		b := strings.builder_make(context.temp_allocator)
		options := &mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source).options
		inline, is_inline := options.input.(^mln_style.Inline_Geo_Json)
		if !testing.expect(t, is_inline) {
			return
		}
		geojson.geo_json_format(&b, &inline.value)
		append(texts, strings.to_string(b))
		return
	}
	features := mln_builtins.geo_json_data_tile(data, mln_style.canonical_tile_id_make(z, x, y))
	defer support.arc_release(features)
	for feature in features.geo_json_features {
		geometry, _ := feature.geometry.?
		line, is_line := geometry.(geo_types.Line_String(i16))
		testing.expect(t, is_line)
		b := strings.builder_make(context.temp_allocator)
		for coord, i in line.coords {
			fmt.sbprintf(&b, " %d,%d" if i > 0 else "%d,%d", coord.x, coord.y)
		}
		append(texts, strings.to_string(b))
	}
}

// The style's images, and the frames that the map has for them.
append_image_texts :: proc(t: ^testing.T, texts: ^[dynamic]string, map_: ^mln_engine.Map) {
	for image in map_.style.style.images.image_list {
		testing.expect(t, len(image.stretch_x) == 0 && len(image.stretch_y) == 0 && image.content == nil)
		testing.expect(t, image.text_fit_width == nil && image.text_fit_height == nil)
		size, is_dynamic := image.source.(mln_style.Size)
		testing.expect(t, is_dynamic, image.id)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "%s %dx%d", image.id, size.width, size.height)
		write_numbers(&b, f64(image.pixel_ratio))
		fmt.sbprintf(&b, " %v %v", image.sdf, image.keep_unused)
		append(texts, strings.to_string(b))
	}
	reader := mln_engine.map_update_reader(map_)
	defer mln_engine.update_reader_destroy(&reader)
	update, updated := mln_engine.update_reader_latest(&reader)
	defer mln_engine.update_destroy(&update)
	if !updated {
		return
	}
	first := len(texts)
	for id, frame in update.parameters.image_frames.image_frames {
		pixels, is_pixels := frame.image_frame.(mln_style.Premultiplied_Image)
		testing.expect(t, is_pixels, id)
		digest := hash.fnv64a(pixels.data[:])
		append(texts, fmt.tprintf("%s: %dx%d %016x", id, pixels.size.width, pixels.size.height, digest))
	}
	slice.sort(texts[first:])
}

run_step :: proc(
	t: ^testing.T,
	lab: ^Lab,
	map_: ^mln_engine.Map,
	players: ^Players,
	step: serde_json.Value,
) -> [dynamic]Lab_Effect {
	switch text_of(step, "op") {
	case "select":
		id: Maybe(string)
		if text, ok := serde_json.value_as_str(member(step, "id")); ok {
			id = text
		}
		return lab_select_probe(lab, id, map_)
	case "style":
		testing.expect(t, mln_engine.map_set_style_json(map_, text_of(step, "json")) == nil)
		return lab_on_style_loaded(lab, map_)
	case "bare_style":
		// A style that the host puts in without telling the Lab yet.
		testing.expect(t, mln_engine.map_set_style_json(map_, text_of(step, "json")) == nil)
	case "control":
		value, err := control_value_from_json(member(step, "value"))
		defer control_value_destroy(&value)
		testing.expect(t, err == nil)
		return lab_set_control(lab, text_of(step, "id"), value, map_)
	case "tick":
		return lab_tick(lab, number_of(step, "ms"), map_)
	case "frame":
		size := mln_gfx.Size{1, 1}
		pixels := mln_engine.video_pixels_rgba(size, slice.clone_to_dynamic([]u8{0, 0, 0, 255}))
		frame := mln_engine.Video_Frame {
			size   = size,
			pixels = pixels,
		}
		if seconds, ok := serde_json.value_as_f64(member(step, "time")); ok {
			frame.time = seconds
		}
		mln_engine.frame_sink_push(&players.sinks[support.saturating_cast(int, number_of(step, "player"))], frame)
	case "tap":
		tap := Tap_Event {
			screen = {1, 2},
		}
		if member(step, "lat") != nil {
			position, _ := mln_style.lat_lng_make(number_of(step, "lat"), number_of(step, "lng"))
			tap.lng_lat = position
		}
		return lab_on_tap(lab, tap, map_)
	case "camera_change":
		change := mln_engine.Camera_Change {
			source = .Gesture if flag_of(step, "gesture") else .Command,
			parts = {pan = flag_of(step, "pan"), zoom = true, bearing = flag_of(step, "bearing"), pitch = true},
		}
		return lab_on_camera_change(lab, change, map_)
	case "jump":
		center, _ := mln_style.lat_lng_make(number_of(step, "lat"), number_of(step, "lng"))
		camera := mln_engine.Camera_Options {
			center  = center,
			zoom    = number_of(step, "zoom"),
			bearing = number_of(step, "bearing"),
		}
		mln_engine.map_jump_to(map_, &camera)
	case "fetched":
		request := support.saturating_cast(u64, number_of(step, "request"))
		if body, ok := serde_json.value_as_str(member(step, "body")); ok {
			return lab_on_fetch_result(lab, request, body, nil, map_)
		}
		return lab_on_fetch_result(lab, request, "", "offline", map_)
	case:
		testing.expectf(t, false, "no such step: %v", step)
	}
	return {}
}

// What a step that changes some of a session's state left, each a member of
// the golden's record that differs.
Members :: [?]string{"effects", "active", "revision", "needs_tick", "players", "layers", "sources", "data", "images"}

// Plays the steps of the golden `<id>.jsonl` on a Lab and a map, and compares
// after each what the oracle's showed.
play_session :: proc(t: ^testing.T, id: string) {
	path := testkit.package_file(fmt.tprintf("testdata/example-common-probes-01/%s.jsonl", id))
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	testing.expect(t, context_err == nil)
	players := players_create()
	defer support.arc_release(players)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	options.video_players = mln_engine.video_players_retain(&players.video_players)
	map_, map_err := mln_engine.context_create_map(&context_, options)
	defer mln_engine.map_destroy(&map_)
	testing.expect(t, map_err == nil)
	lab := lab_make()
	defer lab_destroy(&lab)

	strings_value :: proc(texts: []string) -> serde_json.Value {
		array := make(serde_json.Array, context.temp_allocator)
		for text in texts {
			append(&array, text)
		}
		return array
	}
	expected: [len(Members)]serde_json.Value
	count := 0
	lines := string(golden)
	for line in strings.split_lines_iterator(&lines) {
		record, err := serde_json.from_str(line, context.temp_allocator)
		testing.expect(t, err == nil, line)
		step := member(record, "step")
		effects := run_step(t, &lab, &map_, players, step)
		defer lab_effects_destroy(&effects)
		effect_texts := make([dynamic]string, context.temp_allocator)
		for effect in effects {
			append(&effect_texts, effect_text(t, effect))
		}

		snapshot := lab_snapshot(&lab, context.temp_allocator)
		active_text := "none"
		if active, ok := &snapshot.active.?; ok {
			active_text = serde_json.write_document(
				active,
				active_probe_snapshot_to_json,
				allocator = context.temp_allocator,
			)
		}
		events := make([dynamic]string, context.temp_allocator)
		for event in players.events {
			append(&events, strings.clone(event, context.temp_allocator))
		}
		players_clear_events(players)
		// The map drops the players of a style it replaces in no set order.
		drops := 0
		for event, i in events {
			if !strings.has_suffix(event, " drop") {
				drops = i + 1
			} else {
				slice.sort(events[drops:i + 1])
			}
		}
		style := &map_.style.style
		layer_texts := make([dynamic]string, context.temp_allocator)
		layers := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&layers) {
			text := mln_style.style_layer_json(style, mln_style.layer_id(layer), context.temp_allocator) or_else ""
			append(&layer_texts, text)
		}
		source_texts := make([dynamic]string, context.temp_allocator)
		sources := mln_style.source_list_iter(style.sources)
		for source in mln_style.source_list_iter_next(&sources) {
			text := mln_engine.map_source_json(&map_, mln_style.source_id(source), context.temp_allocator) or_else ""
			append(&source_texts, text)
		}
		data_texts := make([dynamic]string, context.temp_allocator)
		append_data_texts(t, &data_texts, &map_, "lab-forecast", 0, 0, 0)
		append_data_texts(t, &data_texts, &map_, "lab-aerial-outline", 13, 1308, 3172)
		append_data_texts(t, &data_texts, &map_, "lab-live-location-route", 9, 150, 192)
		image_texts := make([dynamic]string, context.temp_allocator)
		append_image_texts(t, &image_texts, &map_)

		actual := [len(Members)]serde_json.Value {
			strings_value(effect_texts[:]),
			active_text,
			lab.revision,
			lab_needs_tick(&lab),
			strings_value(events[:]),
			strings_value(layer_texts[:]),
			strings_value(source_texts[:]),
			strings_value(data_texts[:]),
			strings_value(image_texts[:]),
		}
		for name, i in Members {
			// A member that didn't change since the step before is left out.
			if value, changed := serde_json.value_get(record, name); changed {
				expected[i] = value
			}
			got := serde_json.to_string(actual[i], context.temp_allocator)
			want := serde_json.to_string(expected[i], context.temp_allocator)
			testing.expectf(
				t,
				serde_json.value_equal(actual[i], expected[i]) || testkit.golden_text(got, want),
				"%s after step %d, %s\n     got %s\nexpected %s",
				name,
				count,
				serde_json.to_string(step, context.temp_allocator),
				got,
				want,
			)
		}
		count += 1
	}
	testing.expect(t, count > 0)
}

@(test)
port__lab__probes__aerial_video__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "aerial-video")
}

@(test)
port__lab__probes__city_flights__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "city-flights")
}

@(test)
port__lab__probes__forecast__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "forecast")
}

@(test)
port__lab__probes__global_atmosphere__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "global-atmosphere")
}

@(test)
port__lab__probes__live_location__goes_through_rusts_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	play_session(t, "live-location")
}
