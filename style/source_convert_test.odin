#+test
#+private file
package mln_style

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The source `value` converts to through `registry`; a failure fails the test
// `t` with the value and the error's message. Free the source with
// `source_destroy`.
convert :: proc(t: ^testing.T, registry: ^Style_Registry, value: ^serde_json.Value) -> Source {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(value)
	source, ok := convert_source(&convertible, &error, "source", registry)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%s: %s", serde_json.to_string(value^, context.temp_allocator), error.message))
	}
	return source
}

// A source serializes to the style JSON of its options, which converts
// back to a source that serializes the same.
@(test)
source__convert__tests__a_source_serializes_to_json_that_makes_the_same_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	Case :: struct {
		given:    string,
		expected: string,
	}
	cases := [?]Case {
		{
			`{"type": "vector", "url": "https://example.test/tiles.json", "volatile": true}`,
			`{"type": "vector", "url": "https://example.test/tiles.json", "volatile": true}`,
		},
		{
			`{
                "type": "vector", "tiles": ["a/{z}/{x}/{y}"], "minzoom": 2, "maxzoom": 9,
                "scheme": "tms", "bounds": [-10, -20, 30, 40], "encoding": "mlt",
                "promoteId": {"roads": "osm_id"}, "attribution": "Tiles"
            }`,
			`{
                "type": "vector", "tiles": ["a/{z}/{x}/{y}"], "minzoom": 2, "maxzoom": 9,
                "attribution": "Tiles", "scheme": "tms", "bounds": [-10.0, -20.0, 30.0, 40.0],
                "encoding": "mlt", "promoteId": {"roads": "osm_id"}
            }`,
		},
		{
			`{
                "type": "raster-dem", "tiles": ["d/{z}/{x}/{y}"], "tileSize": 256, "encoding": "custom",
                "redFactor": 0.1, "greenFactor": 2, "blueFactor": 3, "baseShift": 100
            }`,
			`{
                "type": "raster-dem", "tiles": ["d/{z}/{x}/{y}"], "encoding": "custom", "redFactor": 0.1,
                "greenFactor": 2.0, "blueFactor": 3.0, "baseShift": 100.0, "tileSize": 256
            }`,
		},
		{
			`{"type": "image", "coordinates": [[2, 1], [3, 1], [3, 0], [2, 0]]}`,
			`{"type": "image", "coordinates": [[2.0, 1.0], [3.0, 1.0], [3.0, 0.0], [2.0, 0.0]]}`,
		},
		{
			`{
                "type": "geojson", "data": "https://example.test/points.geojson", "maxzoom": 12,
                "cluster": true, "clusterProperties": {"total": ["+", ["get", "weight"]]},
                "filter": ["==", ["get", "kind"], "a"], "promoteId": "id"
            }`,
			`{
                "type": "geojson", "data": "https://example.test/points.geojson", "minzoom": 0, "maxzoom": 12,
                "buffer": 128, "tolerance": 0.375, "lineMetrics": false, "cluster": true, "clusterRadius": 50,
                "clusterMaxZoom": 17, "clusterMinPoints": 2,
                "clusterProperties": {
                    "total": [
                        ["+", ["number", ["accumulated"]], ["number", ["get", "total"]]],
                        ["get", "weight"]
                    ]
                },
                "generateId": false, "promoteId": "id", "filter": ["==", ["get", "kind"], "a"],
                "synchronousUpdate": false
            }`,
		},
		{
			`{"type": "geojson", "data": {"type": "Point", "coordinates": [1.0, 2.0]}, "heightMode": "absolute", "synchronousUpdate": true}`,
			`{
                "type": "geojson", "minzoom": 0, "maxzoom": 18, "buffer": 128, "tolerance": 0.375, "lineMetrics": false, "heightMode": "absolute", "cluster": false,
                "clusterRadius": 50, "clusterMaxZoom": 17, "clusterMinPoints": 2, "generateId": false,
                "synchronousUpdate": true
            }`,
		},
	}
	for c in cases {
		given := parse_json(c.given)
		defer serde_json.value_destroy(&given)
		expected := parse_json(c.expected)
		defer serde_json.value_destroy(&expected)
		given_text := serde_json.to_string(given, context.temp_allocator)
		source := convert(t, registry, &given)
		defer source_destroy(&source)
		serialized := source_serialize(&source)
		defer serde_json.value_destroy(&serialized)
		testing.expectf(
			t,
			serde_json.value_equal(serialized, expected),
			"%s: got %s",
			given_text,
			serde_json.to_string(serialized, context.temp_allocator),
		)
		converted_back := convert(t, registry, &serialized)
		defer source_destroy(&converted_back)
		reserialized := source_serialize(&converted_back)
		defer serde_json.value_destroy(&reserialized)
		testing.expectf(
			t,
			serde_json.value_equal(reserialized, expected),
			"%s: got %s",
			given_text,
			serde_json.to_string(reserialized, context.temp_allocator),
		)
	}
}

// A GeoJSON source's `data` is a URL or GeoJSON when it has one; one
// without `data` starts empty.
@(test)
source__convert__tests__geojson_data_that_is_neither_a_url_nor_an_object_fails_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	// Takes ownership of `data`.
	fails := proc(registry: ^Style_Registry, data: serde_json.Value) -> bool {
		value := serde_json.json_object({"type", "geojson"}, {"data", data})
		defer serde_json.value_destroy(&value)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&value)
		source, ok := convert_source(&convertible, &error, "source", registry)
		defer source_destroy(&source)
		return !ok && error.message == "GeoJSON data must be a URL or an object"
	}
	testing.expect(t, fails(registry, u64(123)))
	testing.expect(t, fails(registry, true))
	testing.expect(t, fails(registry, serde_json.json_array("https://example.test/points.geojson")))
	testing.expect(t, fails(registry, nil))
	empty := serde_json.json_object({"type", "geojson"})
	defer serde_json.value_destroy(&empty)
	source := convert(t, registry, &empty)
	defer source_destroy(&source)
	serialized := source_serialize(&source)
	defer serde_json.value_destroy(&serialized)
	_, has_data := serde_json.value_get(serialized, "data")
	testing.expect(t, !has_data)
}

@(test)
source__convert__tests__a_volatile_that_is_not_a_boolean_fails_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	value := serde_json.json_object(
		{"type", "vector"},
		{"url", "https://example.test/tiles.json"},
		{"volatile", "yes"},
	)
	defer serde_json.value_destroy(&value)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(&value)
	source, ok := convert_source(&convertible, &error, "source", registry)
	defer source_destroy(&source)
	testing.expect(t, !ok)
	testing.expect_value(t, error.message, "source volatile must be a boolean")
}

// ---------------------------------------------------------------------------
// Sources against the oracle's
//
// testdata/style-source-02/README.md describes the script and the oracle that
// writes its golden output.

// `source`'s `Debug` without the number of its instance, which counts the
// sources of the process.
golden_debug :: proc(source: ^Source) -> string {
	b := strings.builder_make(context.temp_allocator)
	source_debug_format(&b, source)
	instance := fmt.tprintf("SourceInstance(%d)", u64(source.instance))
	text, _ := strings.replace(strings.to_string(b), instance, "SourceInstance", 1, context.temp_allocator)
	return text
}

golden_maybe_string :: proc(value: Maybe(string)) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_maybe(&b, value, support.write_rust_debug_str)
	return strings.to_string(b)
}

golden_json :: proc(source: ^Source) -> string {
	json := source_serialize(source)
	defer serde_json.value_destroy(&json)
	return serde_json.to_string(json, context.temp_allocator)
}

// The options of a tileset source and the kind of its tiles; nil for another
// type's.
golden_tileset_options :: proc(source: ^Source) -> (options: ^Tileset_Source_Options, kind: Source_Kind) {
	if data := source_data_recover(Vector_Source_Type, source); data != nil {
		return &data.options, .Geometry
	}
	if data := source_data_recover(Raster_Source_Type, source); data != nil {
		return &data.options, .Raster
	}
	if data := source_data_recover(Raster_Dem_Source_Type, source); data != nil {
		return &data.options, .Raster_Dem
	}
	return nil, .None
}

// `tileset` as the style JSON of a source that lists all of it. Takes
// ownership of `tileset`.
golden_tileset :: proc(tileset: Tileset) -> string {
	tileset := tileset
	defer tileset_destroy(&tileset)
	tiles := make([dynamic]string)
	for tile in tileset.tiles {
		append(&tiles, strings.clone(tile))
	}
	partial := Partial_Tileset {
		tiles           = tiles,
		min_zoom        = tileset.zoom_range.min,
		max_zoom        = tileset.zoom_range.max,
		attribution     = strings.clone(tileset.attribution),
		scheme          = tileset.scheme,
		raster_encoding = tileset.raster_encoding,
		vector_encoding = tileset.vector_encoding,
		bounds          = tileset.bounds,
		sparse          = tileset.sparse,
		allocator       = context.allocator,
	}
	source := raster_dem_source("t", nil, partial, 1)
	defer source_destroy(&source)
	return fmt.tprintf("%s sparse %v", golden_json(&source), tileset.sparse)
}

golden_source :: proc(t: ^testing.T, b: ^strings.Builder, source: ^Source) {
	info := source_info(source)
	kinds := source_kind_debug_names
	fmt.sbprintf(b, "  %s\n", golden_debug(source))
	fmt.sbprintf(
		b,
		"  info SourceTypeInfo {{ name: %q, layer_kind: %s, from_json: %v }}\n",
		info.name,
		kinds[info.layer_kind],
		info.from_json,
	)
	fmt.sbprintf(b, "  json %s\n", golden_json(source))
	data := source.data
	fmt.sbprintf(b, "  load %d %v\n", erased_source_load(data), erased_source_description(data) != nil)
	if geojson := source_data_recover(Geo_Json_Source_Type, source); geojson != nil {
		options := &geojson.options
		strings.write_string(b, "  options ")
		geo_json_options_debug_format(b, options.options)
		url, inline: Maybe(string)
		switch input in options.input {
		case string:
			url = input
		case ^Inline_Geo_Json:
			inline = input.err.? or_else "ok"
		}
		zooms := geo_json_source_options_zoom_range(options)
		fmt.sbprintf(
			b,
			"\n  url %s inline %s again %v zooms (%d, %d) synchronous %v\n",
			golden_maybe_string(url),
			golden_maybe_string(inline),
			geo_json_source_options_tiles_again(options),
			zooms.min,
			zooms.max,
			options.synchronous_update,
		)
	}
	options, _ := golden_tileset_options(source)
	if options == nil {
		return
	}
	if options.promote_id == nil {
		strings.write_string(b, "  promote none\n")
	} else {
		promote := &options.promote_id.promote_id
		w := mln_wire.writer_make()
		promote_id_write(promote, &w)
		bytes_, err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect(t, err == nil)
		fmt.sbprintf(
			b,
			"  promote %s %s %s ",
			golden_maybe_string(promote_id_property(promote, "roads")),
			golden_maybe_string(promote_id_property(promote, "water")),
			golden_maybe_string(promote_id_property(promote, "")),
		)
		for byte_ in bytes_ {
			fmt.sbprintf(b, "%02x", byte_)
		}
		strings.write_byte(b, '\n')
	}
	fmt.sbprintf(b, "  size %d\n", options.tile_size)
	tileset, listed := tileset_source_options_inline_tileset(options)
	fmt.sbprintf(b, "  tileset %s\n", golden_tileset(tileset) if listed else "none")
}

// The edit that `args`, the fields of an `E` line, name. Free it with
// `edit_destroy`.
golden_edit :: proc(t: ^testing.T, args: []string) -> Edit {
	corners :: proc(json_: string) -> (corners: [4]Lat_Lng) {
		json := parse_json(json_)
		defer serde_json.value_destroy(&json)
		for corner, i in json.(serde_json.Array) {
			pair := corner.(serde_json.Array)
			longitude, _ := serde_json.value_as_f64(pair[0])
			latitude, _ := serde_json.value_as_f64(pair[1])
			corners[i] = {latitude, longitude}
		}
		return
	}
	switch args[0] {
	case "geojson_url":
		return geo_json_source_type_set_url("s", args[1])
	case "synchronous":
		return geo_json_source_type_set_synchronous("s", args[1] == "true")
	case "image_url":
		return image_source_type_set_url("s", args[1])
	case "image":
		return image_source_type_set_coordinates("s", corners(args[1]))
	case "video":
		return video_source_type_set_coordinates("s", corners(args[1]))
	}
	testing.fail(t)
	return {}
}

// A source type whose parser refuses the source "refused": a strong reference.
golden_custom :: proc(t: ^testing.T) -> ^Custom_Style_Source_Type {
	parse :: proc(
		env: rawptr,
		id: string,
		options_json: string,
	) -> (
		description: Erased_Description,
		err: Maybe(string),
	) {
		if id == "refused" {
			return nil, fmt.tprintf("%s: %s", id, options_json)
		}
		return support.arc_erased_create(support.erased_make(len(options_json), nil)), nil
	}
	parser := support.arc_closure_from_proc(parse)
	custom, err := custom_style_source_type_create({"test:custom", .Geometry, true}, parser)
	testing.expect_value(t, err, Custom_Source_Error.None)
	return custom
}

// Sources of every type convert, serialize, take edits and describe themselves
// as the oracle's do.
@(test)
port__source__convert__sources_are_as_rust_makes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	read :: proc(t: ^testing.T, name: string) -> string {
		path := testkit.package_file(strings.concatenate({"testdata/style-source-02/", name}, context.temp_allocator))
		data, err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, err == nil, "%s: %v", path, err)
		return string(data)
	}
	script, golden := read(t, "sources.txt"), read(t, "sources.golden.txt")

	// What the script's commands print; log events go in it too.
	Run :: struct {
		out: strings.Builder, // Temp memory.
	}
	run := Run{strings.builder_make(context.temp_allocator)}
	b := &run.out
	subscriber := support.Subscriber {
		data = &run,
		text_logger = context.logger,
		event = proc(data: rawptr, event: ^support.Event) {
			b := &(^Run)(data).out
			fmt.sbprintf(b, "  log WARN %s %s", event.target, event.message)
			for field in event.fields {
				fmt.sbprintf(b, " %s=%v", field.name, field.value)
			}
			strings.write_byte(b, '\n')
		},
	}
	context.logger = support.subscriber_logger(&subscriber)

	custom := golden_custom(t)
	defer support.arc_release(custom)
	custom_style_source_type_debug_format(b, custom)
	strings.write_byte(b, '\n')
	registry_ := style_registry_make(
		functions_with_builtins(),
		{},
		{
			style_source_entry(Vector_Source_Type),
			style_source_entry(Raster_Source_Type),
			style_source_entry(Raster_Dem_Source_Type),
			style_source_entry(Geo_Json_Source_Type),
			style_source_entry(Image_Source_Type),
			style_source_entry(Video_Source_Type),
			erased_style_source_type_retain(&custom.erased_style_source_type),
		},
		{},
		{map_projection_mercator()},
	)
	registry := support.arc_create(registry_, style_registry_destroy)
	defer support.arc_release(registry)
	source := custom_style_source_type_create_source(custom, "first", `{"volatile":true,"a":1}`)
	defer source_destroy(&source)
	golden_source(t, b, &source)
	for line, i in strings.split_lines(strings.trim_suffix(script, "\n"), context.temp_allocator) {
		fmt.sbprintf(b, "# %d\n", i + 1)
		args := strings.split(line[2:], "\t", context.temp_allocator)
		switch line[0] {
		case 'S':
			document := parse_json(args[1])
			defer serde_json.value_destroy(&document)
			convertible := convertible_from_t(&document)
			error: Convertible_Error
			defer convertible_error_destroy(&error)
			converted, ok := convert_source(&convertible, &error, args[0], registry)
			if !ok {
				fmt.sbprintf(b, "  err %s\n", error.message)
				continue
			}
			source_destroy(&source)
			source = converted
			golden_source(t, b, &source)
		case 'J':
			options, kind := golden_tileset_options(&source)
			tileset, err := tileset_source_options_tileset_with_tilejson(options, transmute([]u8)line[2:], kind)
			if message, failed := err.?; failed {
				fmt.sbprintf(b, "  err %s\n", message)
				continue
			}
			fmt.sbprintf(b, "  %s\n", golden_tileset(tileset))
		case 'E':
			edit := golden_edit(t, args)
			defer edit_destroy(&edit)
			update := &edit.(Edit_Update_Source)
			call := Source_Update_Call {
				source = &source,
			}
			support.task_run(&update.update, &call)
			if call.err != nil {
				names := error_kind_debug_names
				fmt.sbprintf(b, "  %s err %s %s\n", update.id, names[call.err.kind], call.err.message)
				continue
			}
			updated, changed := call.updated.?
			fmt.sbprintf(b, "  %s updated %v\n", update.id, changed)
			if changed {
				fmt.sbprintf(
					b,
					"  same %v instance %v\n",
					source_ptr_eq(&updated, &source),
					updated.instance == source.instance,
				)
				source_destroy(&source)
				source = updated
				golden_source(t, b, &source)
			}
		case 'W':
			described := source_with_description(&source, support.arc_erased_create(support.erased_make(i32(7), nil)))
			source_destroy(&source)
			source = described
			golden_source(t, b, &source)
		case 'D':
			description := support.arc_erased_create(support.erased_make(i32(7), nil))
			described := source_with_description(&source, description)
			defer source_destroy(&described)
			fmt.sbprintf(
				b,
				"  same %v load %d\n  json %v %v\n",
				source_ptr_eq(&described, &source),
				erased_source_load(described.data),
				golden_json(&described) == golden_json(&source),
				erased_source_description(described.data) != nil,
			)
			clone := source_clone(&source)
			defer source_destroy(&clone)
			fmt.sbprintf(b, "  itself %v\n", source_ptr_eq(&clone, &source))
			Tuning :: struct {
				overscale: Maybe(u8),
				interval:  time.Duration,
			}
			tunings := []Tuning {
				{nil, 0},
				{u8(3), 1500 * time.Millisecond},
				{u8(5), 90 * time.Second},
				{u8(4), 2 * time.Microsecond},
				{u8(0), 1_000_000_001},
			}
			for tuning in tunings {
				common := Source_Common {
					prefetch_zoom_delta          = u8(5),
					max_overscale_factor         = tuning.overscale,
					minimum_tile_update_interval = tuning.interval,
					volatile                     = !source.common.volatile,
				}
				tuned := source_with_common(&source, common)
				defer source_destroy(&tuned)
				again := source_with_common(&source, common)
				defer source_destroy(&again)
				fmt.sbprintf(
					b,
					"  common %v %v %s\n",
					source_ptr_eq(&tuned, &source),
					source_ptr_eq(&tuned, &again),
					golden_debug(&tuned),
				)
			}
		}
	}

	expected := strings.split_lines(golden, context.temp_allocator)
	actual := strings.split_lines(strings.to_string(run.out), context.temp_allocator)
	testing.expect_value(t, len(actual), len(expected))
	step: string
	failures := 0
	for i in 0 ..< min(len(actual), len(expected)) {
		if strings.has_prefix(expected[i], "# ") {
			step = expected[i]
		}
		if actual[i] != expected[i] {
			testing.expectf(t, false, "step %s, line %d:\n%s\nnot Rust's\n%s", step, i + 1, actual[i], expected[i])
			if failures += 1; failures == 5 {
				break
			}
		}
	}
}

// A type that style JSON can't create converts no source.
@(test)
port__source__convert__a_type_that_json_cant_create_is_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	custom, err := custom_style_source_type_create({"test:custom", .Geometry, false}, nil)
	testing.expect_value(t, err, Custom_Source_Error.None)
	registry := support.arc_create(
		style_registry_make(functions_with_builtins(), {}, {&custom.erased_style_source_type}, {}, {}),
		style_registry_destroy,
	)
	defer support.arc_release(registry)
	document := parse_json(`{"type": "test:custom"}`)
	defer serde_json.value_destroy(&document)
	convertible := convertible_from_t(&document)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	source, ok := convert_source(&convertible, &error, "source", registry)
	defer source_destroy(&source)
	testing.expect(t, !ok)
	testing.expect_value(t, error.message, "invalid source type")
}
