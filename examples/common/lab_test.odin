#+test
#+private file
package mln_examples_common

// The `Lab`, and the panels and overlays that it drives without a showcase,
// against the oracle's.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// A map of a registry with the built-ins and the debug overlays, all that these
// tests' styles use.
Fixture :: struct {
	context_: mln_engine.Context,
	map_:     mln_engine.Map,
}

fixture_init :: proc(t: ^testing.T, self: ^Fixture) {
	builder := mln_engine.registry_builder_make()
	testing.expect(t, mln_builtins.register_builtins(&builder) == nil)
	testing.expect(t, mln_debug_overlays.register(&builder.plugin_registrar) == nil)
	context_options: mln_engine.Context_Options
	err: mln_style.Error
	self.context_, err = mln_engine.context_with_registry(&context_options, mln_engine.registry_builder_build(builder))
	if err != nil {
		testing.fail_now(t, err.message)
	}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	self.map_, err = mln_engine.context_create_map(&self.context_, options)
	if err != nil {
		testing.fail_now(t, err.message)
	}
}

fixture_destroy :: proc(self: ^Fixture) {
	mln_engine.map_destroy(&self.map_)
	mln_engine.context_destroy(&self.context_)
}

// `lab_make`, with `probes` instead of the Lab's own showcases. Takes ownership
// of `probes`.
lab_of :: proc(probes: []^Probe) -> Lab {
	return Lab {
		probes = probes,
		lod = LOD_STATE_DEFAULT,
		camera = CAMERA_PANEL_STATE_DEFAULT,
		host = HOST_STATE_DEFAULT,
		next_fetch_id = 1,
		revision = 1,
		allocator = context.allocator,
	}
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

// The map's camera settings that the panel sets, and its camera. In temp
// memory.
camera_text :: proc(map_: ^mln_engine.Map) -> string {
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
	camera := mln_engine.map_camera(map_)
	strings.write_string(&b, "; at")
	write(&b, camera.zoom)
	for degrees in ([]f64{camera.pitch, camera.bearing}) {
		strings.write_byte(&b, ' ')
		strings.write_float(&b, degrees, 'f', 6, 64)
	}
	return strings.to_string(b)
}

effect_text :: proc(effect: Lab_Effect) -> string {
	b := strings.builder_make(context.temp_allocator)
	#partial switch v in effect {
	case ^mln_engine.Camera_Update:
		fmt.sbprintf(&b, "camera %v", v.mode)
		optional :: proc(b: ^strings.Builder, name: string, value: Maybe(f64)) {
			fmt.sbprintf(b, " %s=", name)
			if number, ok := value.?; ok {
				support.write_rust_display_f64(b, number)
			} else {
				strings.write_string(b, "-")
			}
		}
		optional(&b, "zoom", v.camera.zoom)
		optional(&b, "pitch", v.camera.pitch)
		optional(&b, "bearing", v.camera.bearing)
		optional(&b, "roll", v.camera.roll)
		optional(&b, "fov", v.camera.fov)
	case Lab_Effect_Set_Globe_Trackball:
		fmt.sbprintf(&b, "trackball %v", v)
	case Lab_Effect_Query_Rendered_Features:
		strings.write_string(&b, "query ")
		support.write_rust_display_f64(&b, v.screen.x)
		strings.write_string(&b, " ")
		support.write_rust_display_f64(&b, v.screen.y)
		fmt.sbprintf(&b, " %v", v.layers != nil)
	case:
		fmt.sbprint(&b, effect)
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

run_step :: proc(t: ^testing.T, lab: ^Lab, map_: ^mln_engine.Map, step: serde_json.Value) -> [dynamic]Lab_Effect {
	id := text_of(step, "id")
	screen := mln_engine.Screen_Coordinate{number_of(step, "x"), number_of(step, "y")}
	value: Control_Value
	defer control_value_destroy(&value)
	if text := member(step, "value"); serde_json.value_is_object(text) {
		err: serde_json.Error
		value, err = control_value_from_json(text)
		testing.expect(t, err == nil)
	}
	switch text_of(step, "op") {
	case "camera":
		return lab_set_camera_control(lab, id, value, map_)
	case "lod":
		return lab_set_lod_control(lab, id, &value, map_)
	case "control":
		return lab_set_control(lab, id, value, map_)
	case "tool":
		on, _ := serde_json.value_as_bool(member(step, "on"))
		return lab_set_tool(lab, id, on, map_)
	case "style":
		err := mln_engine.map_set_style_json(map_, text_of(step, "json"))
		testing.expect(t, err == nil)
		return lab_on_style_loaded(lab, map_)
	case "tap":
		tap := Tap_Event {
			screen = screen,
		}
		if member(step, "lat") != nil {
			position, _ := mln_style.lat_lng_make(number_of(step, "lat"), number_of(step, "lng"))
			tap.lng_lat = position
		}
		return lab_on_tap(lab, tap, map_)
	case "query":
		hits := make([dynamic]Query_Hit, context.temp_allocator)
		for &feature in step_features(t, step) {
			append(&hits, query_hit_from_feature(&feature, context.temp_allocator))
		}
		return lab_on_query_result(lab, screen, hits[:], map_)
	case "live":
		camera, err := live_camera_from_json(member(step, "camera"))
		testing.expect(t, err == nil)
		lab_set_live_camera(lab, camera)
	case "sync":
		settings := mln_engine.map_camera_settings(map_)
		defer mln_engine.camera_settings_destroy(&settings)
		lab_sync_camera_settings(lab, &settings)
	case "max_pitch":
		options := mln_engine.Camera_Settings_Options {
			max_pitch = mln_engine.Pitch_Limit(number_of(step, "value")),
		}
		testing.expect(t, mln_engine.map_set_camera_settings(map_, &options) == nil)
	case "settings":
		options := step_settings(step)
		testing.expect(t, mln_engine.map_set_camera_settings(map_, &options) == nil)
	case "jump":
		mln_engine.map_jump_to(
			map_,
			&mln_engine.Camera_Options {
				zoom = number_of(step, "zoom"),
				pitch = number_of(step, "pitch"),
				bearing = number_of(step, "bearing"),
			},
		)
	case "pitch":
		mln_engine.map_jump_to(map_, &mln_engine.Camera_Options{pitch = number_of(step, "value")})
	case "sync_lod":
		lab_sync_lod(lab, map_)
	case "clear_popup":
		lab_clear_popup(lab)
	case "dismiss":
		return lab_dismiss_style_probe(lab, map_, mln_engine.Camera_Update{camera = {zoom = number_of(step, "zoom")}})
	case "select":
		return lab_select_probe(lab, nil, map_)
	case:
		testing.expectf(t, false, "no such step: %v", step)
	}
	return {}
}

// Plays the golden's steps on a Lab and a map, and compares after each what the
// oracle showed.
@(test)
port__lab__mod__shows_what_rusts_does_after_each_step :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/example-common-lab-01/lab.jsonl")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	lab := lab_of({})
	defer lab_destroy(&lab)

	strings_value :: proc(texts: []string) -> serde_json.Value {
		array := make(serde_json.Array, context.temp_allocator)
		for text in texts {
			append(&array, text)
		}
		return array
	}
	Members :: [?]string {
		"inspected",
		"effects",
		"snapshot",
		"revision",
		"can_hover",
		"layers",
		"sources",
		"tile",
		"camera",
	}
	expected: [len(Members)]serde_json.Value
	lines := string(golden)
	count := 0
	for line in strings.split_lines_iterator(&lines) {
		record, err := serde_json.from_str(line, context.temp_allocator)
		testing.expect(t, err == nil, line)
		step := member(record, "step")

		inspected: serde_json.Value
		if text_of(step, "op") == "query" {
			features := step_features(t, step)
			hits := make([dynamic]string, context.temp_allocator)
			for &feature in features {
				hit := query_hit_from_feature(&feature)
				defer query_hit_destroy(&hit)
				b := strings.builder_make(context.temp_allocator)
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
				append(&hits, strings.to_string(b))
			}
			popup_text: serde_json.Value
			if inspection, ok := inspection_from_features(features); ok {
				inspection := inspection
				defer inspection_destroy(&inspection)
				popup := inspection_popup(&inspection, {1.0, 2.0})
				defer map_popup_destroy(&popup)
				popup_text = serde_json.write_document(&popup, map_popup_to_json, allocator = context.temp_allocator)
			}
			inspected = serde_json.json_object(
				{"hits", strings_value(hits[:])},
				{"popup", popup_text},
				allocator = context.temp_allocator,
			)
		}

		effects := run_step(t, &lab, map_, step)
		defer lab_effects_destroy(&effects)
		effect_texts := make([dynamic]string, context.temp_allocator)
		for effect in effects {
			append(&effect_texts, effect_text(effect))
		}
		snapshot := lab_snapshot(&lab, context.temp_allocator)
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
			text := mln_engine.map_source_json(map_, mln_style.source_id(source), context.temp_allocator) or_else ""
			append(&source_texts, text)
		}
		map_snapshot := mln_engine.map_snapshot(map_)
		defer mln_engine.map_snapshot_destroy(&map_snapshot)
		tile := strings.builder_make(context.temp_allocator)
		support.write_rust_display_f64(&tile, map_snapshot.tile.lod_zoom_tolerance)
		strings.write_string(&tile, " ")
		support.write_rust_display_f64(&tile, map_snapshot.tile.lod_zoom_shift)

		actual := [len(Members)]serde_json.Value {
			inspected,
			strings_value(effect_texts[:]),
			serde_json.write_document(&snapshot, lab_snapshot_to_json, allocator = context.temp_allocator),
			lab.revision,
			lab_can_hover(&lab),
			strings_value(layer_texts[:]),
			strings_value(source_texts[:]),
			strings.to_string(tile),
			camera_text(map_),
		}
		for name, i in Members {
			// A member that didn't change since the step before is left out.
			if value, ok := serde_json.value_get(record, name); ok {
				expected[i] = value
			}
			testing.expectf(
				t,
				serde_json.value_equal(actual[i], expected[i]),
				"%s after step %d, %s\n     got %s\nexpected %s",
				name,
				count,
				serde_json.to_string(step, context.temp_allocator),
				serde_json.to_string(actual[i], context.temp_allocator),
				serde_json.to_string(expected[i], context.temp_allocator),
			)
		}
		count += 1
	}
	testing.expect(t, count > 0)
}

// A showcase that records its hooks in the log it shares with the test.
Fake_Probe :: struct {
	probe: Probe,
	meta:  Probe_Meta,
	hooks: ^strings.Builder,
	ticks: bool,
}

@(rodata)
fake_probe_vtable := Probe_VTable {
	meta = proc(self: ^Probe) -> Probe_Meta {
		return container_of(self, Fake_Probe, "probe").meta
	},
	controls = proc(self: ^Probe, host: ^Host_State, allocator: runtime.Allocator) -> []Control {
		controls := make([dynamic]Control, allocator)
		append(
			&controls,
			control_stat("zoom", fmt.tprintf("%d", support.saturating_cast(int, host.camera.zoom)), allocator),
		)
		return controls[:]
	},
	activate = proc(self: ^Probe, cx: ^Probe_Cx) {
		fake := container_of(self, Fake_Probe, "probe")
		fmt.sbprintf(fake.hooks, "activate %s;", fake.meta.id)
		if fake.meta.id != "plain" {
			probe_cx_camera(cx, {camera = {zoom = 1}})
		}
		probe_cx_emit(cx, Lab_Effect_Set_Center_Anchored_Zoom(true))
	},
	on_control = proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
		fake := container_of(self, Fake_Probe, "probe")
		if id == "popup" {
			probe_cx_set_popup(cx, popup_from_hits({screen = {1, 1}}, nil, 0, cx.effects.allocator))
			return
		}
		fmt.sbprintf(fake.hooks, "control %s %v;", id, value)
		fmt.sbprintf(fake.hooks, "fetch %d;", probe_cx_fetch_json(cx, "http://a"))
	},
	on_tap = proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
		probe_cx_set_popup(cx, popup_from_hits(tap, nil, 0, cx.effects.allocator))
	},
	on_query_result = proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx) {
		if len(hits) == 0 {
			probe_cx_set_popup(cx, nil)
		} else {
			probe_cx_set_popup(cx, popup_from_hits(tap, &hits[0], 7, cx.effects.allocator))
		}
	},
	on_fetch_result = proc(self: ^Probe, request_id: u64, body: string, err: Maybe(string), cx: ^Probe_Cx) -> bool {
		return err == nil
	},
	needs_tick = proc(self: ^Probe) -> bool {
		return container_of(self, Fake_Probe, "probe").ticks
	},
	tick = proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
		return dt_ms > 1
	},
	on_camera_change = proc(self: ^Probe, change: mln_engine.Camera_Change, cx: ^Probe_Cx) -> bool {
		return change.gesture_in_progress
	},
	deactivate = proc(self: ^Probe, cx: ^Probe_Cx) {
		fake := container_of(self, Fake_Probe, "probe")
		fmt.sbprintf(fake.hooks, "deactivate %s;", fake.meta.id)
		probe_cx_camera(cx, {camera = {zoom = 2}})
		probe_cx_emit(cx, Lab_Effect_Set_Projection{strings.clone("globe", cx.effects.allocator)})
		probe_cx_emit(cx, Lab_Effect_Restore_Catalog_Style{})
	},
	destroy = proc(self: ^Probe) {
		free(container_of(self, Fake_Probe, "probe"))
	},
}

fake_probe :: proc(hooks: ^strings.Builder, meta: Probe_Meta, ticks := false) -> ^Probe {
	fake := new_clone(Fake_Probe{{&fake_probe_vtable}, meta, hooks, ticks})
	return &fake.probe
}

// What `effects` are, by a letter each and a camera's zoom, and frees them.
effect_letters :: proc(effects: [dynamic]Lab_Effect) -> string {
	effects := effects
	defer lab_effects_destroy(&effects)
	b := strings.builder_make(context.temp_allocator)
	for effect in effects {
		#partial switch v in effect {
		case ^mln_engine.Camera_Update:
			fmt.sbprintf(&b, "C%d", support.saturating_cast(int, v.camera.zoom.? or_else -1))
		case Lab_Effect_Set_Projection:
			strings.write_byte(&b, 'P')
		case Lab_Effect_Restore_Catalog_Style:
			strings.write_byte(&b, 'R')
		case Lab_Effect_Set_Center_Anchored_Zoom:
			strings.write_byte(&b, 'A')
		case Lab_Effect_Fetch_Json:
			fmt.sbprintf(&b, "F%d", v.request_id)
		case Lab_Effect_Query_Rendered_Features:
			strings.write_byte(&b, 'Q')
		case:
			strings.write_byte(&b, '?')
		}
	}
	return strings.to_string(b)
}

@(test)
port__lab__mod__a_showcase_gets_its_hooks_and_defers_its_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	hooks := strings.builder_make()
	defer strings.builder_destroy(&hooks)
	probes := make([dynamic]^Probe)
	append(&probes, fake_probe(&hooks, {id = "own", title = "Own", owns_style = true}))
	append(&probes, fake_probe(&hooks, {id = "tap", needs_tap = true}))
	append(&probes, fake_probe(&hooks, {id = "true-width"}, ticks = true))
	lab := lab_of(probes[:])
	defer lab_destroy(&lab)
	expect_log :: proc(t: ^testing.T, hooks: ^strings.Builder, expected: string, loc := #caller_location) {
		testing.expect_value(t, strings.to_string(hooks^), expected, loc)
		strings.builder_reset(hooks)
	}

	testing.expect_value(t, lab_active_probe_id(&lab), nil)
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "nothing", map_)), "")
	testing.expect_value(t, lab.revision, 1)

	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C1A")
	expect_log(t, &hooks, "activate own;")
	testing.expect_value(t, lab_active_probe_id(&lab), "own")
	testing.expect(t, lab_active_owns_style(&lab) && !lab_needs_tick(&lab))
	testing.expect_value(t, lab.revision, 2)
	{
		snapshot := lab_snapshot(&lab, context.temp_allocator)
		testing.expect_value(t, len(snapshot.showcases), 3)
		active := snapshot.active.?
		testing.expect_value(t, active.title, "Own")
		testing.expect_value(t, active.controls[0].kind.(Control_Kind_Stat).text, "2")
	}

	// From a style of its own to the catalog's: the cameras wait for it, the
	// last wins.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "tap", map_)), "PRRA")
	expect_log(t, &hooks, "deactivate own;activate tap;")
	testing.expect_value(t, effect_letters(lab_on_style_loaded(&lab, map_)), "C1")
	testing.expect_value(t, effect_letters(lab_on_style_loaded(&lab, map_)), "")

	// Between showcases of the catalog's style, nothing waits.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "true-width", map_)), "C2PRC1A")
	testing.expect(t, lab.pending_camera == nil)
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C2PRC1A")

	// Stopping it leaves the camera that its end asked for.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, nil, map_)), "PRR")
	testing.expect_value(t, effect_letters(lab_on_style_loaded(&lab, map_)), "C2")

	// Dismissed for the host's own style, with the host's own camera.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C1A")
	strings.builder_reset(&hooks)
	dismissed := lab_dismiss_style_probe(&lab, map_, mln_engine.Camera_Update{camera = {zoom = 9}})
	testing.expect_value(t, effect_letters(dismissed), "P")
	expect_log(t, &hooks, "deactivate own;")
	testing.expect_value(t, lab_active_probe_id(&lab), nil)
	testing.expect_value(t, effect_letters(lab_dismiss_style_probe(&lab, map_, nil)), "")
	testing.expect(t, lab.pending_camera == nil)

	// Taps, and the queries they lead to.
	tap := Tap_Event {
		screen = {3, 4},
	}
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "tap", map_)), "C1A")
	testing.expect_value(t, effect_letters(lab_on_tap(&lab, tap, map_)), "")
	testing.expect(t, lab.popup != nil)
	testing.expect_value(t, effect_letters(lab_set_tool(&lab, "inspect", true, map_)), "")
	testing.expect_value(t, effect_letters(lab_on_tap(&lab, tap, map_)), "Q")
	hit := Query_Hit {
		layer    = "road",
		geometry = "Line",
	}
	subtitle :: proc(lab: ^Lab) -> string {
		popup, _ := &lab.popup.?
		return popup.subtitle
	}
	// The showcase's popup, then, as it shows none that is new, the Lab's own.
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, {3, 4}, {hit}, map_)), "")
	testing.expect_value(t, subtitle(&lab), "Line in road (+7 more)")
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, {3, 4}, {hit}, map_)), "")
	testing.expect_value(t, subtitle(&lab), "Line in road")
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, {3, 4}, {}, map_)), "")
	testing.expect_value(t, subtitle(&lab), "Try tapping a label, road, or marker")

	// Controls, fetches and ticks.
	strings.builder_reset(&hooks)
	testing.expect_value(t, effect_letters(lab_set_control(&lab, "x", 1.5, map_)), "F1")
	testing.expect_value(t, effect_letters(lab_set_control(&lab, "x", true, map_)), "F2")
	expect_log(t, &hooks, "control x 1.5;fetch 1;control x true;fetch 2;")
	revision := lab.revision
	testing.expect_value(t, effect_letters(lab_on_fetch_result(&lab, 1, "", "offline", map_)), "")
	testing.expect_value(t, effect_letters(lab_tick(&lab, 5, map_)), "")
	testing.expect_value(t, effect_letters(lab_on_camera_change(&lab, {}, map_)), "")
	testing.expect_value(t, lab.revision, revision)
	testing.expect_value(t, effect_letters(lab_on_fetch_result(&lab, 1, "{}", nil, map_)), "")
	testing.expect_value(t, lab.revision, revision + 1)
	lab_set_live_camera(&lab, {zoom = 5})
	testing.expect_value(t, lab.revision, revision + 1)

	// `true-width` shows a scale, which the zoom changes by tenths.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "true-width", map_)), "C2PRC1A")
	testing.expect(t, lab_needs_tick(&lab))
	revision = lab.revision
	lab_set_live_camera(&lab, {zoom = 5.04, latitude = 0.4})
	testing.expect_value(t, lab.revision, revision)
	lab_set_live_camera(&lab, {zoom = 5.06, latitude = 0.4})
	testing.expect_value(t, lab.revision, revision + 1)
	lab_set_live_camera(&lab, {zoom = 5.06, latitude = 0.6})
	testing.expect_value(t, lab.revision, revision + 2)
	testing.expect_value(t, effect_letters(lab_tick(&lab, 1, map_)), "")
	testing.expect_value(t, lab.revision, revision + 2)
	testing.expect_value(t, effect_letters(lab_tick(&lab, 5, map_)), "")
	testing.expect_value(t, lab.revision, revision + 3)
}

// When a showcase's popup goes, and what a query's popup takes from the tap.
@(test)
port__lab__mod__a_popup_stays_until_what_ends_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	hooks := strings.builder_make()
	defer strings.builder_destroy(&hooks)
	probes := make([dynamic]^Probe)
	append(&probes, fake_probe(&hooks, {id = "own", owns_style = true}))
	append(&probes, fake_probe(&hooks, {id = "plain"}))
	lab := lab_of(probes[:])
	defer lab_destroy(&lab)
	position, _ := mln_style.lat_lng_make(1, 2)
	tap := Tap_Event {
		screen  = {3, 4},
		lng_lat = position,
	}

	// The camera that the end of "own" asks for is dropped for a showcase, also
	// for one that sets none.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C1A")
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "plain", map_)), "PRRA")
	testing.expect_value(t, effect_letters(lab_on_style_loaded(&lab, map_)), "")

	// A camera that waits for the catalog's style goes with the next choice.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C2PRC1A")
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, nil, map_)), "PRR")
	testing.expect(t, lab.pending_camera != nil)
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "plain", map_)), "A")
	testing.expect_value(t, effect_letters(lab_on_style_loaded(&lab, map_)), "")

	// A tap that no showcase asks for dismisses it; so do the choice of another
	// showcase and the host's own style.
	testing.expect_value(t, effect_letters(lab_set_control(&lab, "popup", true, map_)), "")
	testing.expect(t, lab.popup != nil)
	revision := lab.revision
	testing.expect_value(t, effect_letters(lab_on_tap(&lab, tap, map_)), "")
	testing.expect(t, lab.popup == nil)
	testing.expect_value(t, lab.revision, revision + 1)
	testing.expect_value(t, effect_letters(lab_on_tap(&lab, tap, map_)), "")
	testing.expect_value(t, lab.revision, revision + 1)
	testing.expect_value(t, effect_letters(lab_set_control(&lab, "popup", true, map_)), "")
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "plain", map_)), "")
	testing.expect(t, lab.popup != nil)
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "own", map_)), "C2PRC1A")
	testing.expect(t, lab.popup == nil)
	testing.expect_value(t, effect_letters(lab_set_control(&lab, "popup", true, map_)), "")
	testing.expect_value(t, effect_letters(lab_dismiss_style_probe(&lab, map_, nil)), "P")
	testing.expect(t, lab.popup == nil)

	// Hits reach only a showcase that wants taps.
	testing.expect_value(t, effect_letters(lab_select_probe(&lab, "plain", map_)), "A")
	hit := Query_Hit {
		layer    = "road",
		geometry = "Line",
	}
	revision = lab.revision
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, tap.screen, {hit}, map_)), "")
	testing.expect(t, lab.popup == nil)
	testing.expect_value(t, lab.revision, revision + 1)

	// A query's popup has the last tap's position where it is the tap's.
	testing.expect_value(t, effect_letters(lab_set_tool(&lab, "inspect", true, map_)), "")
	testing.expect(t, lab_can_hover(&lab))
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, tap.screen, {hit}, map_)), "")
	{
		popup := lab.popup.? or_else {}
		testing.expect_value(t, popup.screen_x, 3)
		testing.expect_value(t, popup.subtitle, "Line in road")
		testing.expect(t, len(popup.rows) == 1 && popup.rows[0].value == "1.00000, 2.00000")
	}
	testing.expect_value(t, effect_letters(lab_on_query_result(&lab, {3, 5}, {hit}, map_)), "")
	{
		popup := lab.popup.? or_else {}
		testing.expect_value(t, popup.screen_y, 5)
		testing.expect_value(t, len(popup.rows), 0)
	}
	testing.expect(t, !lab_can_hover(&lab))

	// A camera change counts where the showcase says so.
	revision = lab.revision
	testing.expect_value(t, effect_letters(lab_on_camera_change(&lab, {}, map_)), "")
	testing.expect_value(t, lab.revision, revision)
	testing.expect_value(t, effect_letters(lab_on_camera_change(&lab, {gesture_in_progress = true}, map_)), "")
	testing.expect_value(t, lab.revision, revision + 1)
}

@(test)
port__lab__mod__an_effects_clone_is_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := make([dynamic]string)
	append(&layers, strings.clone("a"))
	effects := make([dynamic]Lab_Effect)
	defer lab_effects_destroy(&effects)
	append(
		&effects,
		Lab_Effect_Load_Style_Json{strings.clone("{}"), true},
		"liberty-3d",
		new_clone(mln_engine.Camera_Update{camera = {zoom = 4}}),
		Lab_Effect_Set_Projection{strings.clone("globe")},
		Lab_Effect_Set_Projection{nil},
		Lab_Effect_Set_Opening_Hours_Clock(7),
		Lab_Effect_Query_Rendered_Features{screen = {1, 2}, layers = layers},
		Lab_Effect_Fetch_Json{3, strings.clone("http://a")},
	)
	for &effect in effects {
		clone := lab_effect_clone(&effect)
		defer lab_effect_destroy(&clone)
		if update, ok := effect.(^mln_engine.Camera_Update); ok {
			copied := clone.(^mln_engine.Camera_Update)
			testing.expect(t, copied != update && copied^ == update^)
			continue
		}
		testing.expect_value(t, fmt.tprint(clone), fmt.tprint(effect))
	}
}

@(test)
port__lab__mod__layers_go_before_the_first_candidate_or_label :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: Fixture
	fixture_init(t, &fixture)
	defer fixture_destroy(&fixture)
	map_ := &fixture.map_
	style_json := `{"version":8,"sources":{"s":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
		"layers":[{"id":"bg","type":"background"},{"id":"label","type":"symbol","source":"s"},
		{"id":"line","type":"line","source":"s"}]}`
	testing.expect(t, mln_engine.map_set_style_json(map_, style_json) == nil)
	effects := make([dynamic]Lab_Effect)
	defer lab_effects_destroy(&effects)
	popup: Maybe(Map_Popup)
	next_fetch_id := u64(1)
	cx := Probe_Cx{map_, &effects, &popup, &next_fetch_id}
	layer_ids :: proc(map_: ^mln_engine.Map) -> string {
		ids := make([dynamic]string, context.temp_allocator)
		layers := mln_style.style_layers(&map_.style.style)
		for layer in mln_style.style_layers_next(&layers) {
			append(&ids, mln_style.layer_id(layer))
		}
		return strings.join(ids[:], " ", context.temp_allocator)
	}
	probe_cx_add_layer_json_before_first(&cx, `{"id":"a","type":"background"}`, {"nope", "line", "bg"})
	testing.expect_value(t, layer_ids(map_), "bg label a line")
	probe_cx_add_layer_json_before_first(&cx, `{"id":"b","type":"background"}`, {"nope"})
	testing.expect_value(t, layer_ids(map_), "bg label a line b")
	probe_cx_add_layer_json_before_labels(&cx, `{"id":"c","type":"background"}`, {"nope"})
	testing.expect_value(t, layer_ids(map_), "bg c label a line b")
	probe_cx_add_layer_json_before_labels(&cx, `{"id":"d","type":"background"}`, {"bg", "line"})
	testing.expect_value(t, layer_ids(map_), "d bg c label a line b")
	probe_cx_remove_layer(&cx, "b")
	probe_cx_remove_layer(&cx, "nope")
	probe_cx_add_layer_json(&cx, `{"id":"e","type":"background"}`, "bg")
	testing.expect_value(t, layer_ids(map_), "d e bg c label a line")

	// What isn't there is logged, and answers nothing.
	probe_cx_video_play(&cx, "s")
	probe_cx_video_pause(&cx, "nope")
	probe_cx_video_seek(&cx, "nope", 0)
	_, _, has_time := probe_cx_video_frame_time(&cx, "s")
	testing.expect(t, !has_time)
	testing.expect_value(t, probe_cx_video_frame_generation(&cx, "nope"), 0)
}

@(test)
port__lab__mod__following_anchors_gestures_at_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	following := gesture_options_for_follow(true)
	testing.expect_value(t, following.gestures.pinch.zoom_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect_value(t, following.gestures.drag.rotate_anchor, mln_engine.Gesture_Anchor.Camera_Center)
	testing.expect(t, following != mln_engine.GESTURE_OPTIONS_DEFAULT)
	apply_follow_anchors(&following, false)
	testing.expect_value(t, following, mln_engine.GESTURE_OPTIONS_DEFAULT)
	testing.expect_value(t, gesture_options_for_follow(false), mln_engine.GESTURE_OPTIONS_DEFAULT)
}
