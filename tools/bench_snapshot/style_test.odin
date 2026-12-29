#+test
#+private file
package mln_tools_bench_snapshot

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
style__tests__localizing_keeps_the_vector_layers_and_drops_the_others :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator

	style := serde_json.json_object(
		{"version", u64(8)},
		{
			"sources",
			serde_json.json_object(
				{
					"relief",
					serde_json.json_object(
						{"type", "raster"},
						{"tiles", serde_json.json_array("https://example.com/{z}/{x}/{y}.png")},
					),
				},
				{"openmaptiles", serde_json.json_object({"type", "vector"}, {"url", "https://example.com/planet"})},
			),
		},
		{"sprite", "https://example.com/sprite"},
		{"glyphs", "https://example.com/{fontstack}/{range}.pbf"},
		{
			"layers",
			serde_json.json_array(
				serde_json.json_object({"id", "background"}, {"type", "background"}),
				serde_json.json_object({"id", "relief"}, {"type", "raster"}, {"source", "relief"}),
				serde_json.json_object(
					{"id", "label"},
					{"type", "symbol"},
					{"source", "openmaptiles"},
					{"source-layer", "place"},
					{
						"layout",
						serde_json.json_object(
							{"text-font", serde_json.json_array("Sans", "Fallback")},
							{
								"text-field",
								serde_json.json_array(
									"coalesce",
									serde_json.json_array("get", "name:en"),
									serde_json.json_array("get", "name"),
								),
							},
						),
					},
				),
			),
		},
	)
	notes, err := localize(&style, "sprites/s")
	if !testing.expect_value(t, err, nil) {
		return
	}
	if !testing.expect_value(t, len(notes), 1) {
		return
	}
	testing.expect(t, strings.contains(notes[0], "`relief`"))
	layers, layers_ok := serde_json.value_index(style, "layers").(serde_json.Array)
	if !testing.expect(t, layers_ok) {
		return
	}
	testing.expect_value(t, len(layers), 2)
	testing.expect(
		t,
		serde_json.value_equal(
			serde_json.value_index(
				serde_json.value_index(serde_json.value_index(style, "sources"), "openmaptiles"),
				"url",
			),
			"pmtiles://asset://tiles/street.pmtiles",
		),
	)
	testing.expect(t, serde_json.value_equal(serde_json.value_index(style, "sprite"), "asset://sprites/s"))
	stacks, stacks_err := font_stacks(&style)
	if !testing.expect_value(t, stacks_err, nil) {
		return
	}
	testing.expect(t, slice.equal(stacks, []string{"Sans,Fallback"}))
	properties := label_properties(&style)
	testing.expect(t, slice.equal(properties, []string{"name", "name:en"}))
	source_layer_names := source_layers(&style)
	testing.expect(t, slice.equal(source_layer_names, []string{"place"}))
}

// The first note is the one of the published snapshot
// (upstream/tools/bench/fixtures.json).
@(test)
port__style__localizing_notes_what_it_removes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	style, parse_err := serde_json.from_str(
		`{"sources": {"ne2_shaded": {"type": "raster", "tiles": ["https://tiles.openfreemap.org/natural_earth/ne2sr/{z}/{x}/{y}.png"]}, "openmaptiles": {}, "other": {"url": "u"}},
		"sprite": "s", "layers": [{"id": "natural_earth", "source": "ne2_shaded"}, {"id": "a"}, {"id": "b", "source": "other"}, {"id": "c", "source": "other"}]}`,
	)
	testing.expect(t, parse_err == nil)
	notes, err := localize(&style, "sprites/s")
	testing.expect_value(t, err, nil)
	testing.expect(
		t,
		slice.equal(
			notes,
			[]string {
				"Removed the raster source `ne2_shaded` (https://tiles.openfreemap.org/natural_earth/ne2sr/{z}/{x}/{y}.png) and the layers that draw it (`natural_earth`): the snapshot holds vector tiles only, and the renderer decides when to rebuild a raster tile's drawables by wall-clock timestamps, so a frame with raster layers could do different work from run to run.",
				"Removed the unknown source `other` (u) and the layers that draw it (`b`, `c`): the snapshot holds vector tiles only.",
			},
		),
	)
	text := serde_json.to_string(style)
	testing.expect_value(
		t,
		text,
		`{"sources":{"openmaptiles":{"type":"vector","url":"pmtiles://asset://tiles/street.pmtiles"}},"sprite":"asset://sprites/s","layers":[{"id":"a"}],"glyphs":"asset://glyphs/{fontstack}/{range}.pbf"}`,
	)

	_, missing_err := localize(&style, "s")
	testing.expect_value(t, missing_err, nil)
	_, sources_err := localize(&serde_json.Value{}, "s")
	testing.expect_value(t, sources_err, "the style has no sources")
}

@(test)
port__style__a_text_font_must_be_a_list_of_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	style, parse_err := serde_json.from_str(
		`{"layers": [{"layout": {"text-font": ["A"]}}, {"id": "x", "layout": {"text-font": ["A", 1]}}]}`,
	)
	testing.expect(t, parse_err == nil)
	_, err := font_stacks(&style)
	testing.expect_value(t, err, `layer "x"'s text-font isn't a list of names`)
}

// The sets hold what the style reads, once each and sorted, whatever else its
// layers have.
@(test)
port__style__sets_hold_each_name_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	style, parse_err := serde_json.from_str(
		`{"layers": [
			1,
			{"source": "openmaptiles", "source-layer": "water", "layout": {"text-font": ["B", "A"], "text-field": ["concat", ["get", "ref", 1], ["has", "h"], ["get", 1], ["get"], ["x", ["get", "class"]]]}},
			{"source": "other", "source-layer": "land", "layout": {"text-font": ["A"], "text-field": "{name}"}},
			{"source": "openmaptiles", "source-layer": "place", "layout": {"text-font": [], "text-field": ["get", "class"]}},
			{"source": "openmaptiles", "source-layer": 1, "layout": {"text-font": ["B", "A"], "text-field": {"a": ["get", "b"]}}},
			{"source": "openmaptiles", "source-layer": "water"}
		]}`,
	)
	testing.expect(t, parse_err == nil)
	stacks, err := font_stacks(&style)
	testing.expect_value(t, err, nil)
	testing.expect(t, slice.equal(stacks, []string{"", "A", "B,A"}))
	properties := label_properties(&style)
	testing.expect(t, slice.equal(properties, []string{"class", "ref"}))
	names := source_layers(&style)
	testing.expect(t, slice.equal(names, []string{"place", "water"}))

	_, empty_err := font_stacks(&serde_json.Value{})
	testing.expect_value(t, empty_err, "the style has no layers")
}
