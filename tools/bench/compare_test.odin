#+test
#+private file
package mln_tools_bench

import "core:math"
import "core:slice"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
compare__tests__matches_the_sides_scenarios_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	scenario :: proc(name: string) -> Scenario {
		return {name = name, kind = .Micro, question = "?", run = proc(_: ^Bench) {}}
	}
	a, b, c_ := scenario("micro/a"), scenario("micro/b"), scenario("micro/c")
	base := []string{"micro/c", "micro/old", "micro/a"}
	both, only_base, only_this := match_scenarios({&a, &b, &c_}, base)
	names := make([dynamic]string, context.temp_allocator)
	for scenario in both {
		append(&names, scenario.name)
	}
	testing.expect(t, slice.equal(names[:], []string{"micro/a", "micro/c"}))
	testing.expect(t, slice.equal(only_base[:], []string{"micro/old"}))
	testing.expect(t, slice.equal(only_this[:], []string{"micro/b"}))
}

// The golden `name` of testdata/compare-01, in temp memory.
golden :: proc(t: ^testing.T, name: string) -> string {
	path := support.path_join(testkit.package_file("testdata/compare-01"), name, context.temp_allocator)
	contents, err := read(path)
	testing.expect_value(t, err, nil)
	return string(contents)
}

// What `mln-bench compare --json` prints of a comparison, and what its `text`
// prints.
expect_comparison :: proc(t: ^testing.T, json_, text_: string, moved: int) {
	comparison, err := serde_json.read_document(golden(t, json_), comparison_from_json)
	if !testing.expect(t, err == nil) {
		return
	}
	written := serde_json.write_document(&comparison, comparison_to_json)
	testing.expect_value(t, written, golden(t, json_))

	// The infinite changes, which JSON has as null.
	for &scenario in comparison.scenarios {
		for &metric in scenario.metrics {
			switch metric.name {
			case "requests":
				testing.expect_value(t, metric.change, nil)
				metric.change = math.INF_F64
			case "lost":
				testing.expect_value(t, metric.change, nil)
				metric.change = math.NEG_INF_F64
			}
		}
	}
	printed := text(&comparison)
	testing.expect_value(t, printed, golden(t, text_))
	testing.expect_value(t, comparison_moved(&comparison), moved)
	again := serde_json.write_document(&comparison, comparison_to_json)
	testing.expect_value(t, again, golden(t, json_))
}

@(test)
port__compare__a_comparison_of_counts_reads_and_prints_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	expect_comparison(t, "counts.json", "counts.txt", 1)
}

@(test)
port__compare__a_comparison_of_rounds_reads_and_prints_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	expect_comparison(t, "rounds.json", "rounds.txt", 4)
}

@(test)
port__compare__samples_read_and_write_rusts_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	expected := golden(t, "samples.json")
	samples, err := serde_json.read_document(expected, samples_from_json)
	if !testing.expect(t, err == nil) {
		return
	}
	names := []string{"micro/a", "micro/a (layout probe)", "micro/b", "micro/none"}
	testing.expect(t, slice.equal(mln_style.sorted_map_keys(&samples), names))
	runs, found := mln_style.sorted_map_get(&samples, "micro/a")
	if testing.expect(t, found) && testing.expect_value(t, len(runs), 2) {
		testing.expect_value(t, run_metric(&runs[1], "instructions").value, 1.5)
	}
	written := serde_json.write_document(&samples, samples_to_json)
	testing.expect_value(t, written, expected)

	// The kept runs of a file, which is read again after each write.
	path := support.path_join(directory, "samples/x.json")
	missing := read_samples(path)
	testing.expect_value(t, mln_style.sorted_map_len(&missing), 0)
	testing.expect_value(t, write_samples(path, &samples), nil)
	kept := read_samples(path)
	kept_text := serde_json.write_document(&kept, samples_to_json)
	testing.expect_value(t, kept_text, expected)
}
