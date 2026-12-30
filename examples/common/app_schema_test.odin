#+test
#+private file
package mln_examples_common

// The JSON of the schema's types against the oracle's.

import "base:runtime"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// The JSON of what `read` reads of `input`, or its error's text. In temp memory.
round_trip :: proc(
	input: string,
	read: proc(source: serde_json.Source, allocator: runtime.Allocator) -> ($T, serde_json.Error),
	write: proc(self: ^T, s: ^serde_json.Serializer),
) -> (
	output, error: string,
) {
	value, err := serde_json.read_document(input, read, context.temp_allocator)
	if err != nil {
		return "", serde_json.error_text(err)
	}
	return serde_json.write_document(&value, write, allocator = context.temp_allocator), ""
}

@(test)
port__app__schema__reads_and_writes_the_json_that_serde_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/app/json.jsonl")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	lines := string(golden)
	count := 0
	for line in strings.split_lines_iterator(&lines) {
		member :: proc(record: serde_json.Value, key: string) -> string {
			value, _ := serde_json.value_get(record, key)
			text, _ := serde_json.value_as_str(value)
			return text
		}
		record, err := serde_json.from_str(line, context.temp_allocator)
		testing.expect(t, err == nil, line)
		input := member(record, "input")
		output, error: string
		switch member(record, "type") {
		case "ControlKind":
			output, error = round_trip(input, control_kind_from_json, control_kind_to_json)
		case "Control":
			output, error = round_trip(input, control_from_json, control_to_json)
		case "ControlValue":
			output, error = round_trip(input, control_value_from_json, control_value_to_json)
		case "AppSnapshot":
			output, error = round_trip(input, app_snapshot_from_json, app_snapshot_to_json)
		case "LiveCamera":
			output, error = round_trip(input, live_camera_from_json, live_camera_to_json)
		case:
			testing.expectf(t, false, "no such type: %s", line)
		}
		testing.expect_value(t, output, member(record, "output"))
		testing.expect_value(t, error, member(record, "error"))
		if output != member(record, "output") || error != member(record, "error") {
			testing.expectf(t, false, "of %s", line)
		}
		count += 1
	}
	testing.expect(t, count > 0)
}

@(test)
port__app__schema__a_live_camera_is_of_the_cameras_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	unset := live_camera_from_camera(&mln_engine.Camera_Options{})
	testing.expect_value(t, unset, Live_Camera{fov = 36.87})
	center, _ := mln_style.lat_lng_make(1, 2)
	set := live_camera_from_camera(
		&mln_engine.Camera_Options{center = center, zoom = 3, pitch = 4, bearing = 5, roll = 6, fov = 7},
	)
	testing.expect_value(t, set, Live_Camera{1, 2, 3, 4, 5, 6, 7})
	testing.expect_value(t, LIVE_CAMERA_DEFAULT, Live_Camera{zoom = 2, fov = 36.87})
}

// What GeoJSON, and so the goldens of the sessions, can't give a hit.
@(test)
port__app__schema__a_hit_of_what_geojson_has_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	Case :: struct {
		geometry: geo_types.Geometry(f64),
		name:     string,
	}
	cases := []Case {
		{geo_types.Line(f64){}, "Line"},
		{geo_types.Rect(f64){}, "Rect"},
		{geo_types.Triangle(f64){}, "Triangle"},
	}
	for c in cases {
		hit := query_hit_from_feature(&{geometry = c.geometry, layer = "l", id = math.inf_f64(-1)})
		testing.expect_value(t, hit.geometry, c.name)
		testing.expect_value(t, hit.id, "-inf")
	}

	properties := mln_style.sorted_map_make(string, mln_style.Feature_Value, nil, nil)
	mln_style.sorted_map_insert(&properties, "a", mln_style.Feature_Value(math.inf_f64(1)))
	mln_style.sorted_map_insert(&properties, "b", mln_style.Feature_Value(math.nan_f64()))
	mln_style.sorted_map_insert(&properties, "c", mln_style.Feature_Value(1e22))
	hit := query_hit_from_feature(&{properties = properties})
	testing.expect_value(t, hit.id, nil)
	testing.expect_value(t, hit.geometry, "Feature")
	texts := [3]string{"inf", "NaN", "10000000000000000000000"}
	for text, i in texts {
		testing.expect_value(t, hit.properties[i].value, text)
	}
}

// The name gives the title, so it takes none of the six rows.
@(test)
port__app__schema__a_popup_has_six_rows_beside_the_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	hit := Query_Hit {
		layer    = "road",
		geometry = "Line",
	}
	hit.properties = make([dynamic]Map_Popup_Row)
	for key in ([]string{"a", "b", "c", "name", "name:en", "title", "x", "y"}) {
		append(&hit.properties, Map_Popup_Row{key, strings.to_upper(key)})
	}
	position, _ := mln_style.lat_lng_make(-0.000001, 179.999996)
	popup := popup_from_hits({screen = {1, 2}, lng_lat = position}, &hit, 1)
	testing.expect_value(t, popup.title, "NAME")
	testing.expect_value(t, popup.subtitle, "Line in road (+1 more)")
	keys := make([dynamic]string)
	for row in popup.rows {
		append(&keys, row.name)
	}
	testing.expect_value(t, strings.join(keys[:], " "), "a b c name:en title x Location")
	testing.expect_value(t, popup.rows[6].value, "-0.00000, 180.00000")

	// The title without a name, then without a title in any language.
	ordered_remove(&hit.properties, 3)
	testing.expect_value(t, popup_from_hits({}, &hit, 0).title, "NAME:EN")
	ordered_remove(&hit.properties, 3)
	testing.expect_value(t, popup_from_hits({}, &hit, 0).title, "TITLE")
	ordered_remove(&hit.properties, 3)
	testing.expect_value(t, popup_from_hits({}, &hit, 0).title, "road")
}
