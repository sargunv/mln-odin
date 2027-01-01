#+test
#+private file
package mln_tools_bench

import "core:testing"

import "mln:support/testkit"

// What `mln-bench` divides a scenario's counts by: the unit that the scenario
// declares, "" for none, and how many the measured parts did.
Expected :: struct {
	name, unit: string,
	n:          u64,
}

// Runs each scenario, whose own checks end the test if they fail, and compares
// what it did with what is expected. It does so in a process of its own, as
// `mln-bench` has for each scenario: another test's scenarios would share its
// clocks and queues, and change how many frames a map takes to load.
expect_work :: proc(t: ^testing.T, table: []Scenario, expected: []Expected, loc := #caller_location) {
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {loc.procedure}, {})
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	if !testing.expect_value(t, len(table), len(expected)) do return
	for &scenario, i in table {
		testing.expect_value(t, scenario.name, expected[i].name)
		bench := bench_make()
		defer bench_destroy(&bench)
		scenario.run(&bench)
		testing.expectf(t, len(bench.parts) > 0, "%s measures nothing", scenario.name)
		per := bench.per.? or_else {}
		testing.expectf(t, per.unit == expected[i].unit, "%s: per %s", scenario.name, per.unit)
		testing.expectf(t, per.count == expected[i].n, "%s: %d, not %d", scenario.name, per.count, expected[i].n)
	}
}

@(test)
port__scenarios__macro__load__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(
		t,
		load_scenarios[:],
		{
			{"macro/load/street", "", 0},
			{"macro/load/globe", "", 0},
			{"macro/load/geojson-identity", "", 0},
			{"macro/load/cjk", "", 0},
			{"macro/load/cjk-font-faces", "", 0},
			{"macro/load/street-4g", "frame", 198},
			{"macro/load/street-z16-4g", "frame", 89},
			{"macro/load/street-pmtiles-4g", "frame", 211},
			{"macro/load/street-slow", "frame", 940},
			{"macro/load/street-warm", "frame", 2},
			{"macro/load/street-expired", "frame", 12},
			{"macro/load/runtime", "", 0},
		},
	)
}

// The scenarios of `frame_scenarios` from `first` on that `expected` lists. They
// are several tests, those of the buildings one each, as an unoptimized build
// draws one of these for a minute and the nine others together for less, and
// `port test` ends a run in which no test finishes for four.
expect_frame_work :: proc(t: ^testing.T, first: int, expected: []Expected, loc := #caller_location) {
	expect_work(t, frame_scenarios[first:][:len(expected)], expected, loc)
}

@(test)
port__scenarios__macro__frame__the_scenarios_do_rusts_work__part_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_frame_work(
		t,
		0,
		{
			{"macro/frame/street", "frame", 120},
			{"macro/frame/overzoom", "frame", 120},
			{"macro/frame/globe", "frame", 120},
			{"macro/frame/identity", "frame", 120},
			{"macro/frame/antimeridian", "frame", 120},
			{"macro/frame/earthquakes", "frame", 120},
			{"macro/frame/terrain", "frame", 120},
			{"macro/frame/terrain-3d", "frame", 120},
			{"macro/frame/labels", "frame", 120},
		},
	)
}

@(test)
port__scenarios__macro__frame__the_scenarios_do_rusts_work__part_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_frame_work(t, 9, {{"macro/frame/buildings", "frame", 120}})
}

@(test)
port__scenarios__macro__frame__the_scenarios_do_rusts_work__part_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_frame_work(t, 10, {{"macro/frame/shadows", "frame", 120}, {"macro/frame/shadows-terrain", "frame", 120}})
}

@(test)
port__scenarios__macro__frame__the_scenarios_do_rusts_work__part_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_frame_work(t, 12, {{"macro/frame/buildings-globe", "frame", 120}})
}

@(test)
port__scenarios__macro__frame__the_scenarios_do_rusts_work__part_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_frame_work(t, 13, {{"macro/frame/buildings-vertical-perspective", "frame", 120}})
}

// Every scenario is in a part above.
@(test)
port__scenarios__macro__frame__the_parts_hold_every_scenario :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, len(frame_scenarios), 14)
}

@(test)
port__scenarios__macro__navigate__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(
		t,
		navigate_scenarios[:],
		{
			{"macro/navigate/street", "frame", 240},
			{"macro/navigate/fly", "frame", 240},
			{"macro/navigate/zoom", "frame", 120},
			{"macro/navigate/fly-4g", "frame", 240},
			{"macro/navigate/street-flaky", "frame", 371},
			{"macro/navigate/street-pmtiles-flaky", "frame", 371},
			{"macro/navigate/zoom-slow", "frame", 121},
			{"macro/navigate/terrain", "frame", 240},
		},
	)
}

@(test)
port__scenarios__macro__update__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(
		t,
		update_scenarios[:],
		{
			{"macro/update/geojson", "update", 10},
			{"macro/update/layers", "batch", 2},
			{"macro/update/paint", "edit", 6},
			{"macro/update/feature-state", "frame", 120},
			{"macro/update/images", "", 0},
		},
	)
}

@(test)
port__scenarios__macro__query__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(t, query_scenarios[:], {{"macro/query/point", "query", 120}, {"macro/query/view", "", 0}})
}

@(test)
port__scenarios__macro__tile_server__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(t, tile_server_scenarios[:], {{"macro/tile-server/street", "tile", 13}})
}

@(test)
port__scenarios__macro__download__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	expect_work(t, download_scenarios[:], {{"macro/download/bay-area", "tile", 5969}})
}
