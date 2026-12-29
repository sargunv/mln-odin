#+test
#+private file
package mln_tools_bench

import "core:os"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// Runs each scenario of `table` with an image to write, whose own checks end
// the test if they fail, and expects that it declared the unit and count that
// `expected` gives, and that only those that draw wrote an image.
expect_scenarios_work :: proc(t: ^testing.T, table: []Scenario, expected: proc(name: string) -> (string, u64)) {
	path := support.path_join(testkit.temp_dir(t), "image.png", context.temp_allocator)
	for &scenario in table {
		bench := bench_make()
		defer bench_destroy(&bench)
		bench.image = path
		scenario.run(&bench)
		bench.image = nil
		unit, n := expected(scenario.name)
		testing.expectf(t, len(bench.parts) > 0, "%s measures nothing", scenario.name)
		per := bench.per.? or_else {}
		testing.expectf(t, per.unit == unit && per.count == n, "%s: %d per %s", scenario.name, per.count, per.unit)
		testing.expectf(t, os.exists(path) == (unit == "frame"), "%s: its image", scenario.name)
		if unit == "frame" {
			testing.expect_value(t, os.remove(path), nil)
		}
	}
}

@(test)
port__scenarios__micro__draw__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	testing.expect_value(t, len(draw_scenarios), 27)
	expect_scenarios_work(t, draw_scenarios[:], proc(name: string) -> (string, u64) {return "frame", 30})
}

@(test)
port__scenarios__micro__plugin__the_scenarios_do_rusts_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "needs a GPU and the installed fixtures (mise run bench:fixtures)") do return
	testing.expect_value(t, len(plugin_scenarios), 8)
	expect_scenarios_work(t, plugin_scenarios[:], proc(name: string) -> (string, u64) {
		switch name {
		case "micro/plugin/expression/in-process", "micro/plugin/expression/c-abi":
			return "evaluation", 86016
		case "micro/plugin/projection/in-process", "micro/plugin/projection/c-abi":
			return "coordinate", 2194920
		case "micro/plugin/layout/in-process", "micro/plugin/layout/c-abi":
			return "tile", 10
		}
		return "frame", 30
	})
}
