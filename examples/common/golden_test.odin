#+test
#+private file
package mln_examples_common

// Tests of the package's root (style.odin, catalog.odin, theme.odin, lib.odin)
// and of the edits that the showcases log as rejected, against the oracle's.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The text of a golden file, in temp memory.
read_golden :: proc(t: ^testing.T, name: string, loc := #caller_location) -> string {
	path := testkit.package_file(fmt.tprintf("testdata/example-common-root-01/%s", name))
	golden, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, path, loc = loc)
	}
	return string(golden)
}

// The lines that a case answers, in temp memory.
Lines :: [dynamic]string

// Appends `parts`, joined.
put :: proc(lines: ^Lines, parts: ..string) {
	append(lines, strings.concatenate(parts, context.temp_allocator))
}

// `Some("text")` or `None`, as the oracle writes it, in temp memory.
debug_text :: proc(text: Maybe(string)) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_maybe(&b, text, support.write_rust_debug_str)
	return strings.to_string(b)
}

// In temp memory.
number_text :: proc(x: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, x)
	return strings.to_string(b)
}

member :: proc(value: serde_json.Value, key: string) -> serde_json.Value {
	result, _ := serde_json.value_get(value, key)
	return result
}

terrain_lines :: proc(terrain: ^Terrain, lines: ^Lines) {
	put(lines, "source ", terrain.source)
	put(lines, "exaggeration ", number_text(terrain.exaggeration))
	if hillshade, ok := terrain.hillshade.?; ok {
		put(lines, "paint ", hillshade.paint)
		put(lines, "before ", debug_text(hillshade.before))
	}
	put(lines, "sky ", debug_text(terrain.sky))
}

entry_lines :: proc(entry: ^Style_Entry, lines: ^Lines) {
	put(lines, "key ", debug_text(entry.key))
	put(lines, "name ", entry.name)
	put(lines, "provider ", entry.provider)
	switch source in entry.source {
	case Style_Source_Url:
		put(lines, "url ", string(source))
	case Style_Source_Json:
		put(lines, "json ", string(source))
	}
	put(lines, "dark ", "true" if entry.dark else "false")
	if terrain, ok := &entry.terrain.?; ok {
		terrain_lines(terrain, lines)
	}
	if camera, ok := entry.camera.?; ok {
		latitude := number_text(camera.center.lat)
		longitude := number_text(camera.center.lon)
		put(lines, "camera ", latitude, " ", longitude, " ", number_text(camera.zoom))
	}
}

style_entry_lines :: proc(spec: string, lines: ^Lines) {
	// The oracle answers a key of the catalog with its entry of the list.
	for &entry in styles() {
		if entry.key == spec {
			entry_lines(&entry, lines)
			return
		}
	}
	entry := style_for(spec)
	defer style_entry_destroy(&entry)
	entry_lines(&entry, lines)
}

tokens_lines :: proc(lines: ^Lines) {
	put_palette :: proc(lines: ^Lines, name: string, p: Palette) {
		for c in ([?]Rgba{p.paper, p.well, p.surface, p.ink, p.ink_muted, p.rule, p.accent, p.accent_text, p.signal}) {
			put(lines, name, fmt.tprintf(" %d %d %d %d", c.r, c.g, c.b, c.a))
		}
	}
	put_palette(lines, "light", tokens().light)
	put_palette(lines, "dark", tokens().dark)
	put(lines, "json ", fmt.tprintf("%016x", hash.fnv64a(transmute([]byte)string(TOKENS_JSON))))
}

registry_lines :: proc(lines: ^Lines) {
	registry_ := registry()
	defer support.arc_release(registry_)
	style := registry_.style
	layer_types := mln_style.style_registry_layer_types(style)
	for layer_type in mln_style.style_registry_layer_types_next(&layer_types) {
		info := mln_style.erased_style_layer_type_info(layer_type)
		put(lines, "layer ", info.name)
		mln_style.erased_style_layer_type_release(layer_type)
	}
	source_types := mln_style.style_registry_source_types(style)
	for source_type in mln_style.style_registry_source_types_next(&source_types) {
		put(lines, "source ", mln_style.erased_style_source_type_info(source_type).name)
		mln_style.erased_style_source_type_release(source_type)
	}
	slice.sort(lines[:])
	put(lines, "experimental ", "true" if style.parser.experimental_style else "false")
	NAMES :: [?]string {
		"mercator",
		"globe",
		"vertical-perspective",
		"identity",
		"EPSG:3857",
		"EPSG:3413",
		"EPSG:4326",
		"org.maplibre.mlnrs.plugin.planar",
		"nope",
	}
	for name in NAMES {
		projection := mln_style.style_registry_projection(style, name)
		answer := "-"
		if projection != nil {
			world := mln_style.map_projection_world(projection)
			answer = "true" if mln_style.world_mapping_is_geographic(&world) else "false"
		}
		put(lines, "projection ", name, " ", answer)
	}
}

// `mln_engine.map_make` without a transport: a request of the default one frees
// its memory on a thread of the system, which can be after the test.
@(private = "package")
offline_map_make :: proc(
	options: mln_engine.Map_Options,
	pool: ^mln_engine.Pool,
) -> (
	map_: mln_engine.Map,
	err: mln_style.Error,
) {
	source := mln_engine.stub_file_source_create(.Manual)
	return mln_engine.map_with_file_source(&source.file_source, options, registry(), pool)
}

// A map that plays no video: AVFoundation's players need a main thread that
// runs its run loop.
map_make :: proc(t: ^testing.T, pool: ^mln_engine.Pool) -> mln_engine.Map {
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	options.scale_factor = 1.0
	options.video_players = mln_engine.no_players_create()
	map_, err := offline_map_make(options, pool)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return map_
}

load_style :: proc(t: ^testing.T, map_: ^mln_engine.Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(map_, json_); err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(err), loc = loc)
	}
}

result_text :: proc(err: mln_style.Error) -> string {
	if err == nil {
		return "ok"
	}
	return fmt.tprintf("%s: %s", mln_style.error_kind_debug_names[err.kind], err.message)
}

edits_lines :: proc(t: ^testing.T, pool: ^mln_engine.Pool, input: serde_json.Value, lines: ^Lines) {
	put_property :: proc(t: ^testing.T, map_: ^mln_engine.Map, name: string, lines: ^Lines) {
		value, err := mln_engine.map_style_root_property(map_, name, context.temp_allocator)
		testing.expect(t, err == nil)
		put(lines, name, " ", debug_text(value))
	}
	map_ := map_make(t, pool)
	defer mln_engine.map_destroy(&map_)
	if style, ok := serde_json.value_as_str(member(input, "style")); ok {
		load_style(t, &map_, style)
	}
	projections, _ := member(input, "projections").(serde_json.Array)
	for item in projections {
		projection: Maybe(string)
		if name, ok := serde_json.value_as_str(item); ok {
			projection = name
		}
		geographic := "true " if style_projection_is_geographic(&map_) else "false "
		put(lines, geographic, result_text(set_projection(&map_, projection)))
		put_property(t, &map_, "projection", lines)
	}
	terrains, _ := member(input, "terrains").(serde_json.Array)
	for item in terrains {
		text, _ := serde_json.value_as_str(item)
		terrain, parse_err := terrain_parse(text)
		defer terrain_destroy(&terrain)
		testing.expect_value(t, parse_err, nil)
		put(lines, result_text(add_terrain(&map_, &terrain)))
		put(lines, "added ", "true" if mln_engine.map_source(&map_, TERRAIN_SOURCE) != nil else "false")
		put_property(t, &map_, "terrain", lines)
		put_property(t, &map_, "sky", lines)
		style := &map_.style.style
		ids := make([dynamic]string, context.temp_allocator)
		layers := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&layers) {
			append(&ids, mln_style.layer_id(layer))
		}
		put(lines, "layers ", strings.join(ids[:], " ", context.temp_allocator))
		if json_, ok := mln_style.style_layer_json(style, "terrain-hillshade", context.temp_allocator); ok {
			put(lines, "hillshade ", json_)
		}
	}
}

// The images that the starfield decodes.
images_lines :: proc(t: ^testing.T, pool: ^mln_engine.Pool, lines: ^Lines) {
	map_ := map_make(t, pool)
	defer mln_engine.map_destroy(&map_)
	lab := lab_make()
	defer lab_destroy(&lab)
	effects := lab_select_probe(&lab, "starfield", &map_)
	for effect in effects {
		if style, ok := effect.(Lab_Effect_Load_Style_Json); ok {
			load_style(t, &map_, style.json)
		}
	}
	lab_effects_destroy(&effects)
	effects = lab_on_style_loaded(&lab, &map_)
	lab_effects_destroy(&effects)
	for image in map_.style.style.images.image_list {
		pixels := mln_style.style_image_pixels(image)
		if pixels == nil {
			testing.fail_now(t, image.id)
		}
		text := fmt.tprintf(
			"%s %dx%d %s %t %t %016x",
			image.id,
			pixels.size.width,
			pixels.size.height,
			number_text(f64(image.pixel_ratio)),
			image.sdf,
			image.keep_unused,
			hash.fnv64a(pixels.data[:]),
		)
		put(lines, text)
	}
	slice.sort(lines[:])
}

@(test)
port__root__the_package_answers_as_rusts_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := mln_engine.pool_make(1)
	defer mln_engine.pool_destroy(&pool)
	golden := read_golden(t, "root.jsonl")
	cases := 0
	for line in strings.split_lines_iterator(&golden) {
		step, parse_err := serde_json.from_str(line, context.temp_allocator)
		if parse_err != nil {
			testing.fail_now(t, line)
		}
		cases += 1
		op, _ := serde_json.value_as_str(member(step, "op"))
		input := member(step, "input")
		text, _ := serde_json.value_as_str(input)
		lines := make(Lines, context.temp_allocator)
		switch op {
		case "terrain":
			terrain, err := terrain_parse(text)
			defer terrain_destroy(&terrain)
			if message, failed := err.?; failed {
				put(&lines, "error ", message)
			} else {
				terrain_lines(&terrain, &lines)
			}
		case "default":
			entry_lines(default_style(), &lines)
		case "style":
			style_entry_lines(text, &lines)
		case "tokens":
			tokens_lines(&lines)
		case "registry":
			registry_lines(&lines)
		case "edits":
			edits_lines(t, &pool, input, &lines)
		case "images":
			images_lines(t, &pool, &lines)
		case:
			testing.fail_now(t, op)
		}
		output, _ := member(step, "output").(serde_json.Array)
		for i in 0 ..< max(len(output), len(lines)) {
			expected := "(none)"
			if i < len(output) {
				expected, _ = serde_json.value_as_str(output[i])
			}
			actual := lines[i] if i < len(lines) else "(none)"
			testing.expectf(t, actual == expected, "%s %s\n got %s\nwant %s", op, text, actual, expected)
		}
	}
	testing.expect_value(t, cases, 116)
}

// Writes the events of the Lab in `capture` as the oracle does, equal ones that
// follow each other as one line, and forgets them.
write_events :: proc(b: ^strings.Builder, capture: ^support.Capture) {
	last := ""
	count := 0
	flush :: proc(b: ^strings.Builder, line: string, count: int) {
		if count > 0 {
			fmt.sbprintf(b, "%d %s\n", count, line)
		}
	}
	for event in capture.events {
		if event.target != "mln_example::lab" {
			continue
		}
		@(static, rodata)
		levels := [support.Level]string {
			.Trace = "TRACE",
			.Debug = "DEBUG",
			.Info  = "INFO",
			.Warn  = "WARN",
			.Error = "ERROR",
		}
		text := strings.builder_make(context.temp_allocator)
		support.event_write_line(&text, event)
		one_line, _ := strings.replace_all(strings.to_string(text), "\n", "\\n", context.temp_allocator)
		line := strings.concatenate({levels[event.level], " message=", one_line}, context.temp_allocator)
		if line != last {
			flush(b, last, count)
			last = line
			count = 0
		}
		count += 1
	}
	flush(b, last, count)
	support.capture_destroy(capture)
	capture^ = support.capture_make()
}

// Every value a control can take, as the oracle picks them, in temp memory.
control_values :: proc(kind: ^Control_Kind) -> []Control_Value {
	values := make([dynamic]Control_Value, context.temp_allocator)
	switch &v in kind {
	case Control_Kind_Segmented:
		for option in v.options {
			append(&values, option.value)
		}
	case Control_Kind_Slider:
		append(&values, v.max)
	case Control_Kind_Switch:
		append(&values, !v.value, v.value)
	case Control_Kind_Swatches:
		for preset in v.presets {
			append(&values, preset)
		}
	case Control_Kind_Search:
		append(&values, "a")
	case Control_Kind_Places:
		for item in v.items {
			append(&values, item.id)
		}
	case Control_Kind_Play:
		append(&values, Control_Value_Trigger{})
	case Control_Kind_Stat:
	}
	return values[:]
}

control_value_text :: proc(value: Control_Value) -> string {
	switch v in value {
	case bool:
		return "bool true" if v else "bool false"
	case f64:
		return strings.concatenate({"number ", number_text(v)}, context.temp_allocator)
	case string:
		return strings.concatenate({"string ", v}, context.temp_allocator)
	case Control_Value_Trigger:
		return "trigger"
	}
	return ""
}

// Every showcase on a map without a style, then on one with an empty style,
// where the map refuses most of its edits.
@(test)
port__root__the_showcases_log_the_edits_rusts_do_as_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := mln_engine.pool_make(1)
	defer mln_engine.pool_destroy(&pool)
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	b := strings.builder_make(context.temp_allocator)
	list := all_probes()
	defer delete(list, context.allocator)
	defer for probe in list {
		probe_destroy(probe)
	}
	for has_style in ([?]bool{false, true}) {
		for probe in list {
			id := probe_meta(probe).id
			map_ := map_make(t, &pool)
			defer mln_engine.map_destroy(&map_)
			if has_style {
				load_style(t, &map_, `{"version":8,"sources":{},"layers":[]}`)
			}
			lab := lab_make()
			defer lab_destroy(&lab)
			support.capture_destroy(&capture)
			capture = support.capture_make()
			fmt.sbprintf(&b, "> select %s %t\n", id, has_style)
			effects := lab_select_probe(&lab, id, &map_)
			lab_effects_destroy(&effects)
			write_events(&b, &capture)
			strings.write_string(&b, "> loaded\n")
			effects = lab_on_style_loaded(&lab, &map_)
			lab_effects_destroy(&effects)
			write_events(&b, &capture)
			snapshot := lab_snapshot(&lab, context.temp_allocator)
			active, ok := snapshot.active.?
			if !ok {
				testing.fail_now(t, id)
			}
			for &control in active.controls {
				for value in control_values(&control.kind) {
					fmt.sbprintf(&b, "> set %s %s\n", control.id, control_value_text(value))
					effects = lab_set_control(&lab, control.id, value, &map_)
					lab_effects_destroy(&effects)
					write_events(&b, &capture)
				}
			}
			strings.write_string(&b, "> tick\n")
			effects = lab_tick(&lab, 500.0, &map_)
			lab_effects_destroy(&effects)
			write_events(&b, &capture)
			strings.write_string(&b, "> deselect\n")
			effects = lab_select_probe(&lab, nil, &map_)
			lab_effects_destroy(&effects)
			write_events(&b, &capture)
		}
	}
	expected := read_golden(t, "rejected.txt")
	actual := strings.to_string(b)
	step := ""
	for line in strings.split_lines_iterator(&expected) {
		got, _ := strings.split_lines_iterator(&actual)
		if strings.has_prefix(line, ">") {
			step = line
		}
		if got != line {
			testing.expectf(t, false, "after %q\n got %s\nwant %s", step, got, line)
			return
		}
	}
	testing.expect_value(t, actual, "")
}
