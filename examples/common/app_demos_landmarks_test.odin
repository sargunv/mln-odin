#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

SAMPLE_ASSETS_JSON :: `{
        "schemaVersion": 1,
        "release": "preview-test",
        "assets": [
            {
                "id": "eiffel-tower",
                "name": "Tour Eiffel",
                "anchor": [2.2945, 48.85826],
                "minZoom": 15,
                "detailZoom": 17,
                "approved": true,
                "boundsBlenderM": [[-62, -62, 0], [62, 62, 330]],
                "lods": {
                    "low": { "url": "/models/eiffel-tower/abc/low.glb" },
                    "detail": { "url": "/models/eiffel-tower/def/detail.glb" }
                },
                "replacementFootprint": {
                    "type": "Polygon",
                    "coordinates": [[
                        [2.2938, 48.8578],
                        [2.2952, 48.8578],
                        [2.2952, 48.8587],
                        [2.2938, 48.8587],
                        [2.2938, 48.8578]
                    ]]
                }
            },
            {
                "id": "golden-gate-bridge",
                "name": "Golden Gate Bridge",
                "anchor": [-122.47856, 37.81976],
                "minZoom": 13,
                "detailZoom": 16,
                "approved": false,
                "boundsBlenderM": [[-200, -1400, 0], [200, 1400, 229]],
                "lods": {
                    "low": { "url": "/models/golden-gate-bridge/abc/low.glb" },
                    "detail": { "url": "/models/golden-gate-bridge/def/detail.glb" }
                },
                "replacementFootprint": {
                    "type": "Polygon",
                    "coordinates": [[
                        [-122.49, 37.80], [-122.46, 37.80], [-122.46, 37.84], [-122.49, 37.84], [-122.49, 37.80]
                    ]]
                },
                "bridgeReplacement": {
                    "buildingFootprint": {
                        "type": "MultiPolygon",
                        "coordinates": [
                            [[[-122.4795, 37.8254], [-122.4790, 37.8254], [-122.4790, 37.8256], [-122.4795, 37.8256], [-122.4795, 37.8254]]],
                            [[[-122.4781, 37.8139], [-122.4776, 37.8139], [-122.4776, 37.8141], [-122.4781, 37.8141], [-122.4781, 37.8139]]]
                        ]
                    }
                }
            }
        ]
    }`

// Frees a list of layer specs.
specs_destroy :: proc(specs: []string) {
	for spec in specs {
		delete(spec)
	}
	delete(specs, context.allocator)
}

@(test)
app__demos__landmarks__tests__parses_assets_and_builds_liberty_layers_with_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	loaded, err := parse_assets_channel(SAMPLE_ASSETS_JSON, "Open Landmarks; © OpenStreetMap contributors")
	defer loaded_channel_destroy(&loaded)
	if message, failed := err.?; failed {
		testing.fail_now(t, message)
	}
	if !testing.expect_value(t, len(loaded.assets), 2) {
		return
	}
	testing.expect_value(t, loaded.assets[0].city, "Paris")
	testing.expect_value(t, loaded.assets[0].height_m, 330)
	testing.expect_value(
		t,
		loaded.assets[0].low_url,
		"https://open-landmarks.benmaps.fr/models/eiffel-tower/abc/low.glb",
	)
	// Bridge uses the two tower bases from bridgeReplacement.buildingFootprint, not the wide strait box.
	testing.expect_value(t, len(loaded.assets[1].footprints), 2)

	reg := registry()
	defer support.arc_release(reg)
	source, source_err := serde_json.from_str(loaded.source_json)
	defer serde_json.value_destroy(&source)
	testing.expect(t, source_err == nil, "source json")
	clip_source, clip_source_err := serde_json.from_str(loaded.clip_source_json)
	defer serde_json.value_destroy(&clip_source)
	testing.expect(t, clip_source_err == nil, "clip source json")
	testing.expect(t, serde_json.value_equal(serde_json.value_index(clip_source, "tolerance"), u64(0)))
	clip_data := serde_json.value_index(clip_source, "data")
	clip_features, ok := serde_json.value_index(clip_data, "features").(serde_json.Array)
	testing.expect(t, ok)
	testing.expect_value(t, len(clip_features), 2)

	base := serde_json.json_object(
		{"version", u64(8)},
		{
			"sources",
			serde_json.json_object(
				{
					"openmaptiles",
					serde_json.json_object(
						{"type", "vector"},
						{"tiles", serde_json.json_array("https://example.com/{z}/{x}/{y}.mvt")},
					),
				},
				{SOURCE_ID, serde_json.value_take(&source)},
				{CLIP_SOURCE_ID, serde_json.value_take(&clip_source)},
			),
		},
		{
			"layers",
			serde_json.json_array(
				serde_json.json_object(
					{"id", "building"},
					{"type", "fill"},
					{"source", "openmaptiles"},
					{"source-layer", "building"},
					{"minzoom", u64(13)},
				),
				serde_json.json_object(
					{"id", "building-3d"},
					{"type", "fill-extrusion"},
					{"source", "openmaptiles"},
					{"source-layer", "building"},
					{"minzoom", u64(14)},
					{"filter", serde_json.json_array("!", serde_json.json_array("has", "hide_3d"))},
				),
			),
		},
	)
	defer serde_json.value_destroy(&base)
	base_json := serde_json.to_string(base)
	defer delete(base_json)
	style, style_err := mln_style.style_from_json(reg.style, base_json)
	defer mln_style.style_destroy(&style)
	if style_err != nil {
		testing.fail_now(t, style_err.message)
	}
	demo := landmarks_make()
	defer landmarks_destroy(&demo)
	layer_specs := landmarks_layer_specs(&demo)
	defer specs_destroy(layer_specs)
	for layer_json in layer_specs {
		layer_err := mln_style.style_add_layer_json(&style, layer_json, nil)
		testing.expectf(t, layer_err == nil, "glTF layer parses: %s", layer_json)
	}
	building_layers := LIBERTY_BUILDING_LAYERS
	clip_specs := clip_layer_specs(demo.detail_mode, building_layers[:])
	defer specs_destroy(clip_specs)
	for clip_json in clip_specs {
		clip_err := mln_style.style_add_layer_json(&style, clip_json, nil)
		testing.expectf(t, clip_err == nil, "clip layer parses: %s", clip_json)
	}
	testing.expect(t, mln_style.style_layer(&style, LAYER_CLIP_MAJOR) != nil)
	testing.expect(t, mln_style.style_layer(&style, LAYER_CLIP_STD) != nil)
}

@(test)
app__demos__landmarks__tests__offset_ring_expands_outward_regardless_of_winding :: proc(t: ^testing.T) {
	testkit.begin(t)
	ccw := [?][2]f64{{2.2940, 48.8580}, {2.2950, 48.8580}, {2.2950, 48.8585}, {2.2940, 48.8585}, {2.2940, 48.8580}}
	cw := ccw
	slice.reverse(cw[:])

	for ring in ([2][][2]f64{ccw[:], cw[:]}) {
		expanded := offset_ring(ring, CLIP_MARGIN_M)
		defer delete(expanded)
		if !testing.expect(t, len(expanded) > 0) {
			return
		}
		testing.expect_value(t, expanded[0], expanded[len(expanded) - 1])
		low := [2]f64{math.INF_F64, math.INF_F64}
		high := [2]f64{math.NEG_INF_F64, math.NEG_INF_F64}
		for p in expanded {
			low = {support.min_num(low.x, p.x), support.min_num(low.y, p.y)}
			high = {support.max_num(high.x, p.x), support.max_num(high.y, p.y)}
		}
		testing.expect(t, low.x < 2.2940)
		testing.expect(t, high.x > 2.2950)
		testing.expect(t, low.y < 48.8580)
		testing.expect(t, high.y > 48.8585)
	}
}

@(test)
port__app__demos__landmarks__assets_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases, cases_err := os.read_entire_file(
		testkit.package_file("testdata/app_demos/landmarks_assets_cases.txt"),
		context.temp_allocator,
	)
	testing.expect(t, cases_err == nil, "landmarks_assets_cases.txt")
	golden, golden_err := os.read_entire_file(
		testkit.package_file("testdata/app_demos/landmarks_assets.txt"),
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
