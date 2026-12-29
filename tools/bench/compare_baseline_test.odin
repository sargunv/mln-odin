#+test
#+private file
package mln_tools_bench

import "core:slice"
import "core:testing"

import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
compare__baseline__tests__baseline_matches_recent_commits_different_cpus_and_partial_harnesses :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	other := Scenario {
		name = "micro/other",
		kind = .Micro,
		question = "?",
		run = proc(_: ^Bench) {},
	}
	samples := samples_make()
	samples_insert(&samples, "micro/test/case", tests_run(1000.0, 1.0), tests_run(1001.0, 1.0), tests_run(1002.0, 1.0))
	samples_insert(&samples, "micro/test/case (layout probe)", tests_run(1025.0, 1.0))
	samples_insert(&samples, "micro/removed", tests_run(500.0, 1.0))
	baseline := Baseline {
		format  = BASELINE_FORMAT,
		commit  = "abc1234",
		harness = "old",
		samples = samples,
	}
	machine := environment_machine()
	machine.cpu = "different-cpu"

	matched, err := match_baseline(&baseline, {&scenario, &other}, {}, &machine)
	testing.expect_value(t, err, nil)
	if testing.expect_value(t, len(matched.matched), 1) {
		testing.expect_value(t, matched.matched[0].scenario.name, scenario.name)
		testing.expect_value(t, len(matched.matched[0].runs), 3)
	}
	testing.expect(t, slice.equal(matched.only_this[:], []string{"micro/other"}))
	testing.expect(t, slice.equal(matched.only_base[:], []string{"micro/removed"}))

	noise := layout_noise_make()
	this_machine := environment_machine()
	accumulate_layout_noise(&baseline.samples, scenario.name, &this_machine, &noise)
	instructions_noise, found := mln_style.sorted_map_get(&noise, "instructions")
	if testing.expect(t, found) {
		testing.expect(t, abs(instructions_noise^ - (f64(24.0) / f64(1001.0))) < 1e-9)
	}

	// Wrong architecture is rejected before running any scenarios.
	wrong_arch := machine
	wrong_arch.arch = "different-arch"
	_, refused_err := match_baseline(&baseline, {&scenario}, {}, &wrong_arch)
	testing.expect(t, refused_err != nil)

	// No overlapping scenarios falls back.
	_, unmatched_err := match_baseline(&baseline, {&other}, {}, &machine)
	testing.expect(t, unmatched_err != nil)
}

@(test)
port__compare_baseline__a_baseline_reads_and_writes_rusts_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	JSON :: `{"format":1,"commit":"abc1234","harness":"old","samples":{"micro/removed":[]}}`
	baseline, err := serde_json.read_document(string(JSON), baseline_from_json)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, baseline.format, 1)
	testing.expect_value(t, baseline.commit, "abc1234")
	testing.expect_value(t, baseline.harness, "old")
	testing.expect(t, mln_style.sorted_map_contains_key(&baseline.samples, "micro/removed"))
	written := serde_json.write_document(&baseline, baseline_to_json)
	testing.expect_value(t, written, JSON)
}
