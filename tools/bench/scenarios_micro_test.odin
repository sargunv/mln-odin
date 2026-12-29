#+test
#+private file
package mln_tools_bench

import "core:testing"

import "mln:support/testkit"

@(test)
scenarios__micro__tests__asset_urls_name_snapshot_paths :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyphs := asset_path("asset://glyphs/Noto%20Sans%20Regular/0-255.pbf")
	defer delete(glyphs)
	testing.expect_value(t, glyphs, "glyphs/Noto Sans Regular/0-255.pbf")
	sprite := asset_path("asset://sprites/ofm_f384/ofm")
	defer delete(sprite)
	testing.expect_value(t, sprite, "sprites/ofm_f384/ofm")
}

// The branches of `percent_decode` that the test above doesn't reach: an escape
// at the end, one cut short, one that isn't hex, and one whose number has a
// sign, which is allowed.
@(test)
port__scenarios__micro__escapes_that_are_not_two_hex_digits_stay :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		url, path: string,
	}
	cases := [?]Case {
		{"asset://", ""},
		{"asset://a%20", "a "},
		{"asset://%C3%a9", "é"},
		{"asset://a20b", "a20b"},
		{"asset://a%2", "a%2"},
		{"asset://a%", "a%"},
		{"asset://a%zz%2g", "a%zz%2g"},
		{"asset://%%20", "% "},
		{"asset://%2520", "%20"},
		{"asset://é%", "é%"},
		{"asset://%+5", "\x05"},
	}
	for c in cases {
		path := asset_path(c.url)
		defer delete(path)
		testing.expect_value(t, path, c.path)
	}
}

// What `mln-bench run` divides a scenario's counts by: the unit that the
// scenario declares, and how many the measured parts did. The numbers are the
// oracle's.
Expected :: struct {
	name, unit: string,
	n:          u64,
}

// Runs each scenario, whose own checks end the test if they fail, and compares
// what it did with what is expected.
expect_work :: proc(t: ^testing.T, scenarios: []Expected) {
	tables := [?][]Scenario {
		style_scenarios[:],
		expression_scenarios[:],
		decode_scenarios[:],
		geojson_scenarios[:],
		text_scenarios[:],
		layout_scenarios[:],
		symbols_scenarios[:],
		feature_state_scenarios[:],
		worker_codec_scenarios[:],
		queue_scenarios[:],
	}
	for expected in scenarios {
		found := false
		for table in tables {
			for &scenario in table {
				if scenario.name != expected.name {
					continue
				}
				found = true
				bench := bench_make()
				defer bench_destroy(&bench)
				scenario.run(&bench)
				testing.expectf(t, len(bench.parts) > 0, "%s measures nothing", expected.name)
				per := bench.per.? or_else {}
				testing.expectf(t, per.unit == expected.unit, "%s: per %s", expected.name, per.unit)
				testing.expectf(t, per.count == expected.n, "%s: %d, not %d", expected.name, per.count, expected.n)
			}
		}
		testing.expectf(t, found, "no scenario %s", expected.name)
	}
}

@(test)
port__scenarios__micro__queue__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_work(
		t,
		{
			{"micro/queue/commands/small", "command", 65536},
			{"micro/queue/commands/large", "command", 65536},
			{"micro/queue/timers/small", "timer", 131072},
			{"micro/queue/timers/large", "timer", 131072},
		},
	)
}

@(test)
port__scenarios__micro__the_scenarios_over_the_snapshot_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs the installed fixtures (mise run bench:fixtures)") do return
	expect_work(
		t,
		{
			{"micro/style/parse/small", "parse", 20},
			{"micro/style/edit/small", "edit", 139},
			{"micro/style/edit/large", "edit", 139},
			{"micro/expression/parse/liberty", "expression", 11700},
			{"micro/expression/evaluate/liberty", "evaluation", 798196},
			{"micro/decode/mvt/sparse", "tile", 100},
			{"micro/decode/mlt/sparse", "tile", 100},
			{"micro/decode/webp/terrain", "image", 6},
			{"micro/decode/png/sprite", "image", 2},
			{"micro/geojson/parse/small", "kb", 1536},
			{"micro/geojson/cut/small", "kb", 1536},
			{"micro/text/glyph-ranges/small", "kb", 18880},
			{"micro/text/glyph-sdf/sparse", "glyph", 1428},
			{"micro/text/font-shape/sparse", "label", 10340},
			{"micro/text/shape/sparse", "label", 5180},
			{"micro/layout/fill/sparse", "tile", 100},
			{"micro/layout/fill-rounded/sparse", "tile", 100},
			{"micro/layout/line/sparse", "tile", 100},
			{"micro/layout/fill-extrusion/sparse", "tile", 100},
			{"micro/layout/fill-extrusion/roofs", "tile", 10},
		},
	)
}

@(test)
port__scenarios__micro__the_scenarios_of_symbols_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs the installed fixtures (mise run bench:fixtures)") do return
	expect_work(
		t,
		{
			{"micro/layout/symbol/sparse", "tile", 100},
			{"micro/layout/sort-key/sparse", "tile", 100},
			{"micro/layout/cut/sparse", "tile", 1600},
			{"micro/symbols/index/sparse", "tile", 100},
			{"micro/symbols/place/sparse", "tile", 400},
			{"micro/feature-state/apply/sparse", "tile", 100},
			{"micro/worker-codec/tile/sparse", "tile", 100},
		},
	)
}
