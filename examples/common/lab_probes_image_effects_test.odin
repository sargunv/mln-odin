#+test
#+private file
package mln_examples_common

// Golden tests of the image-effects, heat-spread and landmarks probes.

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
port__lab__probes__image_effects__styles_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		look:       string,
		spread:     f64,
		atmosphere: bool,
	}
	cases := [?]Case {
		{"neon", 11.0, true},
		{"neon", 17.3, false},
		{"neon", 1.0, true},
		{"watercolor", 11.0, true},
		{"watercolor", 6.7, false},
		{"watercolor", 99.0, true},
	}
	golden, err := os.read_entire_file(
		testkit.package_file("testdata/lab_probes/styles.jsonl"),
		context.temp_allocator,
	)
	testing.expect(t, err == nil, "styles.jsonl")
	rest := string(golden)
	for c in cases {
		probe := image_effects_probe_default()
		defer image_effects_probe_destroy(&probe)
		delete(probe.look)
		probe.look = strings.clone(c.look)
		probe.spread = c.spread
		probe.atmosphere = c.atmosphere
		style := image_effects_probe_build_style_json(&probe)
		defer delete(style)
		expected, _ := strings.split_lines_iterator(&rest)
		testing.expectf(t, style == expected, "%v:\n%s\nexpected:\n%s", c, style, expected)
	}
}

// The lines of styles.jsonl before heat-spread's: image-effects'.
SKIPPED_STYLES :: 6

@(test)
port__lab__probes__heat_spread__styles_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each scene with its mode, radius and saturation.
	Case :: struct {
		scene, mode:        string,
		radius, saturation: f64,
	}
	cases := [?]Case {
		{"earthquakes", "point", 16.0, 1.0},
		{"roads", "line", 10.0, 6.0},
		{"buildings", "polygon", 9.0, 1.0},
	}
	golden, err := os.read_entire_file(
		testkit.package_file("testdata/lab_probes/styles.jsonl"),
		context.temp_allocator,
	)
	testing.expect(t, err == nil, "styles.jsonl")
	rest := string(golden)
	for _ in 0 ..< SKIPPED_STYLES {
		_, _ = strings.split_lines_iterator(&rest)
	}
	for c in cases {
		for by_feature in ([2]bool{false, true}) {
			probe := heat_spread_probe_default()
			defer heat_spread_probe_destroy(&probe)
			probe.scene = c.scene
			delete(probe.mode)
			probe.mode = strings.clone(c.mode)
			probe.radius = c.radius
			probe.saturation = c.saturation
			probe.radius_by_feature = by_feature
			style := heat_spread_probe_build_style_json(&probe)
			defer delete(style)
			expected, _ := strings.split_lines_iterator(&rest)
			testing.expectf(t, style == expected, "%v, %v:\n%s\nexpected:\n%s", c, by_feature, style, expected)
		}
	}
}

@(test)
port__lab__probes__landmarks__assets_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases, cases_err := os.read_entire_file(
		testkit.package_file("testdata/lab_probes/landmarks_assets_cases.txt"),
		context.temp_allocator,
	)
	testing.expect(t, cases_err == nil, "landmarks_assets_cases.txt")
	golden, golden_err := os.read_entire_file(
		testkit.package_file("testdata/lab_probes/landmarks_assets.txt"),
		context.temp_allocator,
	)
	testing.expect(t, golden_err == nil, "landmarks_assets.txt")
	bodies := string(cases)
	rest := string(golden)
	line := 0
	for body in strings.split_lines_iterator(&bodies) {
		line += 1
		loaded, err := parse_assets_channel(body, "Fallback")
		defer loaded_channel_destroy(&loaded)
		text: string
		if message, failed := err.?; failed {
			text = fmt.tprintf("error %s\n", message)
		} else {
			text = fmt.tprintf("channel %s\n%s\n%s\n", loaded.attribution, loaded.source_json, loaded.clip_source_json)
		}
		if !testing.expectf(t, strings.has_prefix(rest, text), "case %d: %s\ngot %s", line, body, text) {
			return
		}
		rest = rest[len(text):]
	}
	testing.expect_value(t, rest, "")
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
	case Lab_Effect_Load_Catalog_Style:
		return fmt.tprintf("load_catalog %s", v)
	case Lab_Effect_Fetch_Json:
		return fmt.tprintf("fetch %d %s", v.request_id, v.url)
	case Lab_Effect_Query_Rendered_Features:
		x, y := number_text(v.screen.x), number_text(v.screen.y)
		layers, _ := v.layers.?
		return fmt.tprintf("query %s %s %s", x, y, strings.join(layers[:], ",", context.temp_allocator))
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
	#partial switch kind in control.kind {
	case Control_Kind_Segmented:
		testing.expect_value(t, kind.style, Segment_Style.Pills)
		options := make([dynamic]string, context.temp_allocator)
		for option in kind.options {
			append(&options, fmt.tprintf("%s=%s", option.value, option.label))
		}
		list := strings.join(options[:], ",", context.temp_allocator)
		return fmt.tprintf("segmented %s %s %s %s", control.id, control.label, kind.value, list)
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
	case Control_Kind_Places:
		items := make([dynamic]string, context.temp_allocator)
		for item in kind.items {
			append(&items, fmt.tprintf("%s=%s=%s", item.id, item.name, item.subtitle.? or_else ""))
		}
		list := strings.join(items[:], ",", context.temp_allocator)
		return fmt.tprintf("places %s %s %s %s", control.id, control.label, list, kind.active.? or_else "none")
	case Control_Kind_Stat:
		return fmt.tprintf("stat %s %s", control.id, kind.text)
	}
	testing.fail_now(t, "a control that no showcase of the replay has")
}

// Cuts and returns the text of `line` before its next space.
next_word :: proc(line: ^string) -> string {
	word, rest, _ := support.split_once(line^, " ")
	line^ = rest
	return word
}

// Makes the edit of the replay's `line` to `map_`. False for a line that is no
// edit.
apply_edit :: proc(line: string, map_: ^mln_engine.Map) -> bool {
	rest := line
	// An edit that fails does so on the showcase's map too.
	switch next_word(&rest) {
	case "edit_style": // The lines after it are what it did.
	case "layer_property":
		layer := next_word(&rest)
		property := next_word(&rest)
		_ = mln_engine.map_set_style_layer_property(map_, layer, property, rest)
	case "root":
		property := next_word(&rest)
		_ = mln_engine.map_set_style_root_property(map_, property, rest)
	case "add_source":
		id := next_word(&rest)
		_ = mln_engine.map_add_style_source_json(map_, id, rest)
	case "remove_source":
		_ = mln_engine.map_remove_style_source(map_, rest)
	case "remove_layer":
		_ = mln_engine.map_remove_style_layer(map_, rest)
	case "add_layer":
		json_, id, _ := support.rsplit_once(rest, " ")
		before: Maybe(string)
		if id != "none" {
			before = id
		}
		_ = mln_engine.map_add_style_layer_json(map_, json_, before)
	case:
		return false
	}
	return true
}

// The layers, the sources and the light of the style of `map_`, in temp memory.
style_text :: proc(map_: ^mln_engine.Map) -> string {
	style := &map_.style.style
	b := strings.builder_make(context.temp_allocator)
	layers := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&layers) {
		text := mln_style.style_layer_json(style, mln_style.layer_id(layer), context.temp_allocator) or_else ""
		fmt.sbprintln(&b, text)
	}
	fmt.sbprintln(&b, mln_engine.map_sources_json(map_, context.temp_allocator))
	light, _ := mln_engine.map_style_root_property(map_, "light", context.temp_allocator)
	fmt.sbprintln(&b, light)
	return strings.to_string(b)
}

make_probe :: proc(t: ^testing.T, name: string) -> ^Probe {
	switch name {
	case "image_effects":
		return &new_clone(image_effects_probe_default()).probe
	case "heat_spread":
		return &new_clone(heat_spread_probe_default()).probe
	case "landmarks":
		return &new_clone(landmarks_probe_default()).probe
	}
	testing.fail_now(t, name)
}

// A popup that no showcase opens: one that a call leaves is one it didn't set.
UNSET :: "unset"

// Each showcase goes through its session of replay.txt over a map. The edits
// that the oracle makes go to a second map, and both must end up with one style.
@(test)
port__lab__probes__landmarks__sessions_golden :: proc(t: ^testing.T) {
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
	defer if open, ok := &popup.?; ok {
		map_popup_destroy(open)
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

	golden, golden_err := os.read_entire_file(
		testkit.package_file("testdata/lab_probes/replay.txt"),
		context.temp_allocator,
	)
	testing.expect(t, golden_err == nil, "replay.txt")
	number :: proc(t: ^testing.T, text: string) -> f64 {
		value, ok := support.parse_f64(text)
		testing.expect(t, ok, text)
		return value
	}
	steps := 0
	rest := string(golden)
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
		taken := ""
		loaded := ""
		switch w[0] {
		case "probe":
			probe_destroy(probe)
			probe = make_probe(t, w[1])
			next_fetch_id = 1
		case "style":
			loaded = w[1]
		case "meta":
			m := probe_meta(probe)
			text := fmt.tprintf("%s | %s | %s | %s", m.id, m.title, m.icon, m.description)
			append(&actual, fmt.tprintf("%s | %v %v", text, m.needs_tap, m.owns_style))
		case "controls":
			host := HOST_STATE_DEFAULT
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
		case "fetched", "failed":
			id, _ := support.parse_int(u64, w[1])
			body, err := w[2], Maybe(string)(nil)
			if w[0] == "failed" {
				body, err = "", w[2]
			}
			taken = fmt.tprint(probe_on_fetch_result(probe, id, body, err, &cx))
		case "tap":
			probe_on_tap(probe, {screen = {number(t, w[1]), number(t, w[2])}}, &cx)
		case "hits":
			hits := make([dynamic]Query_Hit, context.temp_allocator)
			for text in w[3:] {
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
			probe_on_query_result(probe, {screen = {number(t, w[1]), number(t, w[2])}}, hits[:], &cx)
		case "deactivate":
			probe_deactivate(probe, &cx)
		case:
			testing.fail_now(t, line)
		}

		for &effect in effects {
			append(&actual, effect_line(t, effect))
			if style, ok := effect.(Lab_Effect_Load_Style_Json); ok {
				loaded = strings.clone(style.json, context.temp_allocator)
			}
			lab_effect_destroy(&effect, effects.allocator)
		}
		clear(&effects)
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
		if taken != "" {
			append(&actual, taken)
		}

		expected := make([dynamic]string, context.temp_allocator)
		for rest != "" && !strings.has_prefix(rest, "> ") {
			result, _ := strings.split_lines_iterator(&rest)
			if !apply_edit(result, &expected_map) {
				append(&expected, result)
			}
		}
		actual_text := strings.join(actual[:], "\n", context.temp_allocator)
		expected_text := strings.join(expected[:], "\n", context.temp_allocator)
		testing.expectf(t, actual_text == expected_text, "%s\ngot\n%s\nexpected\n%s", line, actual_text, expected_text)
		if w[0] != "controls" && w[0] != "style" && w[0] != "probe" {
			style, expected_style := style_text(&map_), style_text(&expected_map)
			testing.expectf(t, style == expected_style, "%s\ngot\n%s\nexpected\n%s", line, style, expected_style)
		}
		if loaded != "" {
			load(t, maps, loaded)
		}
	}
	testing.expect_value(t, steps, 374)
}
