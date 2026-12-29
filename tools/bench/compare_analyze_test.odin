#+test
package mln_tools_bench

import "core:fmt"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private, require_results)
tests_run :: proc(instructions, wall: f64) -> Run {
	return run_with(instructions, 1000.0, wall)
}

@(private = "file", require_results)
run_with :: proc(instructions, allocations, wall: f64) -> Run {
	count :: proc(name: string, kind: Metric_Kind, value: f64) -> Metric {
		return {name = name, kind = kind, unit = .Count, value = value}
	}
	return run_of(
		{
			count("instructions", .Count, instructions),
			count("allocations", .Count, allocations),
			count("allocations_per_tile", .Count, allocations / 10.0),
			{name = "wall", kind = .Time, unit = .Ms, value = wall},
			{name = "cpu", kind = .Time, unit = .Ms, value = wall},
			{name = "gpu", kind = .Time, unit = .Ms, value = 1.0},
		},
	)
}

// Copies `metrics`, whose names are constants.
@(private = "file", require_results)
run_of :: proc(metrics: []Metric) -> Run {
	owned := make([dynamic]Metric, 0, len(metrics))
	for metric in metrics {
		metric := metric
		metric.name = strings.clone(metric.name)
		append(&owned, metric)
	}
	return {
		scenario = "micro/test/case",
		kind = .Micro,
		harness = "h",
		environment = environment_machine(),
		metrics = owned,
	}
}

// A run whose heap held `start` bytes when measuring began and at most
// `growth` more during it.
@(private = "file", require_results)
heap_run :: proc(start, growth: f64) -> Run {
	bytes_ :: proc(name: string, kind: Metric_Kind, value: f64) -> Metric {
		return {name = name, kind = kind, unit = .Bytes, value = value}
	}
	return run_of(
		{
			bytes_("start_heap", .Context, start),
			bytes_("peak_heap", .Count, growth),
			bytes_("absolute_peak_heap", .Count, start + growth),
		},
	)
}

// The scenario that the comparisons are of.
@(private, rodata)
scenario := Scenario {
	name = "micro/test/case",
	kind = .Micro,
	question = "?",
	run = proc(_: ^Bench) {},
}

@(private = "file")
moved :: proc(t: ^testing.T, comparison: ^Scenario_Comparison, name: string, loc := #caller_location) -> Maybe(Moved) {
	for metric in comparison.metrics {
		if metric.name == name {
			return metric.moved
		}
	}
	testing.expectf(t, false, "no metric %s", name, loc = loc)
	return nil
}

// Borrows both.
@(private = "file", require_results)
base :: proc(runs: []Run, layout: ^mln_style.Sorted_Map(string, f64)) -> Base {
	return {runs = runs[:1], counts = runs, layout = layout}
}

// Adds the runs of `name` to `samples`.
@(private)
samples_insert :: proc(samples: ^Samples, name: string, runs: ..Run) {
	list := make([dynamic]Run, 0, len(runs))
	append(&list, ..runs)
	_, replaced := mln_style.sorted_map_insert(samples, strings.clone(name), list)
	assert(!replaced)
}

// `compare_scenario` without rounds against one candidate run.
@(private = "file", require_results)
compare_with :: proc(base_side: Base, candidate: Run) -> Scenario_Comparison {
	base_side := base_side
	candidate_runs := [1]Run{candidate}
	return compare_scenario(&scenario, &base_side, candidate_runs[:], nil)
}

// Expects how `name` moved in `compare_with(base_side, candidate)`.
@(private = "file")
expect_moved :: proc(
	t: ^testing.T,
	base_side: Base,
	candidate: Run,
	name: string,
	expected: Maybe(Moved),
	loc := #caller_location,
) {
	comparison := compare_with(base_side, candidate)
	testing.expect_value(t, moved(t, &comparison, name, loc), expected, loc = loc)
}

@(test)
compare__analyze__tests__a_count_moves_beyond_twice_its_noise :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	none := layout_noise_make()
	runs := [?]Run{tests_run(1000.0, 1.0), tests_run(1001.0, 1.0), tests_run(1002.0, 1.0)}
	// +0.5% of the median, 1001: over twice the noise of 2.
	comparison := compare_with(base(runs[:], &none), tests_run(1006.0, 5.0))
	testing.expect_value(t, moved(t, &comparison, "instructions"), Moved.More)
	// Times have no noise to hold against without rounds.
	testing.expect_value(t, moved(t, &comparison, "wall"), nil)
	// +0.2%: within it.
	expect_moved(t, base(runs[:], &none), tests_run(1003.0, 1.0), "instructions", nil)
	// A noise of 30 hides a change of 50.
	noisy := [?]Run{tests_run(1000.0, 1.0), tests_run(1015.0, 1.0), tests_run(1030.0, 1.0)}
	expect_moved(t, base(noisy[:], &none), tests_run(1065.0, 1.0), "instructions", nil)
	expect_moved(t, base(noisy[:], &none), tests_run(900.0, 1.0), "instructions", .Less)
}

@(test)
compare__analyze__tests__instructions_take_the_layout_noise_as_noise :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	runs := [?]Run{tests_run(1000.0, 1.0), tests_run(1000.0, 1.0), tests_run(1000.0, 1.0)}
	// +2%, where moving the code has moved the count by 3%.
	candidate := [1]Run{tests_run(1020.0, 1.0)}
	layout := layout_noise_make()
	mln_style.sorted_map_insert(&layout, "instructions", 0.03)
	noisy := base(runs[:], &layout)
	comparison := compare_scenario(&scenario, &noisy, candidate[:], nil)
	testing.expect_value(t, moved(t, &comparison, "instructions"), nil)
	none := layout_noise_make()
	quiet := base(runs[:], &none)
	quiet_comparison := compare_scenario(&scenario, &quiet, candidate[:], nil)
	testing.expect_value(t, moved(t, &quiet_comparison, "instructions"), Moved.More)
}

@(test)
compare__analyze__tests__a_count_that_repeats_moves_beyond_its_noise_with_any_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	runs := [?]Run{tests_run(1000.0, 1.0), tests_run(1000.0, 1.0), tests_run(1000.0, 1.0)}
	none := layout_noise_make()
	// One allocation more, and its mean per tile with it.
	comparison := compare_with(base(runs[:], &none), run_with(1000.0, 1001.0, 1.0))
	testing.expect_value(t, moved(t, &comparison, "allocations"), Moved.More)
	testing.expect_value(t, moved(t, &comparison, "instructions"), nil)
	testing.expect_value(t, moved(t, &comparison, "allocations_per_tile"), Moved.More)
	testing.expect(t, scenario_comparison_has_count_moved(&comparison))
}

// A commit and what its layout probe counted.
@(private = "file")
Probe :: struct {
	commit:       string,
	instructions: f64,
}

@(test)
compare__analyze__tests__layout_noise_is_the_most_any_stored_probe_moved_a_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	context.allocator = context.temp_allocator
	environment := environment_machine()
	for stored in ([]Probe{{"a", 1010.0}, {"b", 1030.0}}) {
		commit, probe := stored.commit, stored.instructions
		samples := samples_make()
		samples_insert(&samples, "micro/test/case", tests_run(1000.0, 1.0), tests_run(1000.0, 1.0))
		samples_insert(&samples, "micro/test/case (layout probe)", tests_run(probe, 1.0))
		path := support.path_join(dir, fmt.tprintf("%s.json", commit), context.temp_allocator)
		testing.expect_value(t, write_samples(path, &samples), nil)
	}
	noise := layout_noise(dir, "micro/test/case", &environment)
	instructions_noise, found := mln_style.sorted_map_get(&noise, "instructions")
	if testing.expect(t, found) {
		testkit.expect_abs_diff_eq(t, instructions_noise^, 0.03, epsilon = 1e-9)
	}
	testing.expect(t, !mln_style.sorted_map_contains_key(&noise, "allocations"))
}

@(test)
compare__analyze__tests__a_time_needs_rounds_and_a_significant_change_to_move :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	base, slower, same: [6]Run
	for i in 0 ..< 6 {
		base[i] = tests_run(1000.0, 10.0 + f64(i) * 0.01)
		slower[i] = tests_run(1000.0, 11.0 + f64(i) * 0.01)
		same[i] = tests_run(1000.0, 10.005 + f64(i) * 0.01)
	}
	none := layout_noise_make()
	all := Base {
		runs   = base[:],
		counts = base[:],
		layout = &none,
	}
	comparisons := [?]Scenario_Comparison {
		compare_scenario(&scenario, &all, slower[:], 6),
		compare_scenario(&scenario, &all, same[:], 6),
	}
	judge_times(comparisons[:])
	testing.expect_value(t, moved(t, &comparisons[0], "wall"), Moved.More)
	// Only wall and gpu are tested.
	testing.expect_value(t, moved(t, &comparisons[0], "cpu"), nil)
	testing.expect_value(t, moved(t, &comparisons[1], "wall"), nil)
}

@(test)
compare__analyze__tests__the_gpu_time_is_tested_on_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	with_gpu :: proc(t: ^testing.T, runs: []Run, gpu: f64) {
		for &run, i in runs {
			metric := run_metric(&run, "gpu")
			if testing.expect(t, metric != nil) {
				metric.value = gpu + f64(i) * 0.01
			}
		}
	}
	base, slower: [4]Run
	for i in 0 ..< 4 {
		base[i] = tests_run(1000.0, 10.0)
		slower[i] = tests_run(1000.0, 10.0)
	}
	with_gpu(t, base[:], 1.0)
	with_gpu(t, slower[:], 2.0)
	none := layout_noise_make()
	all := Base {
		runs   = base[:],
		counts = base[:],
		layout = &none,
	}
	comparisons := [?]Scenario_Comparison{compare_scenario(&scenario, &all, slower[:], 4)}
	judge_times(comparisons[:])
	// Four rounds suffice for one scenario: the wall time's test doesn't
	// raise the gpu time's p-value.
	testing.expect_value(t, moved(t, &comparisons[0], "gpu"), Moved.More)
	testing.expect_value(t, moved(t, &comparisons[0], "wall"), nil)
}

@(test)
compare__analyze__tests__rounds_grow_with_the_scenarios_tested :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	// 2 / C(8, 4) = 0.029 for one scenario; 2 / C(14, 7) x 50 = 0.029.
	testing.expect_value(t, min_rounds(1), 4)
	testing.expect_value(t, min_rounds(2), 5)
	testing.expect_value(t, min_rounds(50), 7)
}

@(test)
compare__analyze__tests__different_cpus_still_compare_non_instruction_counts_but_not_instructions :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	none := layout_noise_make()
	base_runs := [?]Run{run_with(1000.0, 1000.0, 1.0), run_with(1000.0, 1000.0, 1.0), run_with(1000.0, 1000.0, 1.0)}
	other := run_with(2000.0, 1200.0, 1.0)
	other.environment.cpu = "another"
	comparison := compare_with(base(base_runs[:], &none), other)
	testing.expect_value(t, comparison.not_comparable, nil)
	testing.expect_value(t, moved(t, &comparison, "instructions"), nil)
	testing.expect_value(t, moved(t, &comparison, "allocations"), Moved.More)
}

@(test)
compare__analyze__tests__different_arch_or_os_family_are_not_compared :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	none := layout_noise_make()
	base_runs := [?]Run{run_with(1000.0, 1000.0, 1.0), run_with(1000.0, 1000.0, 1.0), run_with(1000.0, 1000.0, 1.0)}
	other := run_with(2000.0, 1200.0, 1.0)
	other.environment.arch = "other-arch"
	comparison := compare_with(base(base_runs[:], &none), other)
	testing.expect(t, comparison.not_comparable != nil)
	testing.expect_value(t, moved(t, &comparison, "instructions"), nil)
	testing.expect_value(t, moved(t, &comparison, "allocations"), nil)
}

@(test)
compare__analyze__tests__the_heap_moves_by_its_absolute_peak_and_its_growth_never_its_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	none := layout_noise_make()
	runs := [?]Run{heap_run(100.0, 10.0), heap_run(100.0, 10.0), heap_run(100.0, 10.0)}
	// How the two times moved.
	expect_verdict :: proc(
		t: ^testing.T,
		base_side: Base,
		candidate: Run,
		absolute_peak_heap, peak_heap: Maybe(Moved),
		loc := #caller_location,
	) {
		comparison := compare_with(base_side, candidate)
		started := false
		for start in comparison.metrics {
			if start.name == "start_heap" {
				started = true
				testing.expect(t, start.noise != nil && start.moved == nil, loc = loc)
				break
			}
		}
		testing.expect(t, started, loc = loc)
		testing.expect_value(t, moved(t, &comparison, "absolute_peak_heap", loc), absolute_peak_heap, loc = loc)
		testing.expect_value(t, moved(t, &comparison, "peak_heap", loc), peak_heap, loc = loc)
	}
	// A lower start, with the same growth: less in all, the same growth.
	expect_verdict(t, base(runs[:], &none), heap_run(50.0, 10.0), .Less, nil)
	// A lower start doesn't hide more growth.
	expect_verdict(t, base(runs[:], &none), heap_run(50.0, 30.0), .Less, .More)
	// A higher start, with the same growth: more in all.
	expect_verdict(t, base(runs[:], &none), heap_run(120.0, 10.0), .More, nil)
}

// The metrics that the golden's runs draw from: `(name, kind, unit, center)`.
// The oracle draws the same, in the same order as the procs below.
@(private = "file", rodata)
drawn_metrics := [8]Metric {
	{name = "instructions", kind = .Count, unit = .Count, value = 1e6},
	{name = "instructions_per_tile", kind = .Count, unit = .Count, value = 1000.0},
	{name = "allocations", kind = .Count, unit = .Count, value = 100.0},
	{name = "start_heap", kind = .Context, unit = .Bytes, value = 4096.0},
	{name = "wall", kind = .Time, unit = .Ms, value = 10.0},
	{name = "cpu", kind = .Time, unit = .Ms, value = 9.0},
	{name = "gpu", kind = .Time, unit = .Ms, value = 2.0},
	{name = "zero", kind = .Count, unit = .Count, value = 0.0},
}

// An environment, one of its fields another's one time in two when `odd`.
@(private = "file", require_results)
draw_environment :: proc(random: ^Random, odd: bool) -> Environment {
	field := random_below(random, 14) if odd else 14
	environment := Environment {
		os   = "macos 26.0" if field != 0 else "macos 27.0",
		arch = "aarch64" if field != 1 else "x86_64",
		cpu  = "Apple M4" if field != 2 else "Apple M5",
	}
	if field == 6 {
		environment.os = "linux 6.1"
	}
	if field != 3 {
		environment.instruction_counter = "proc_pid_rusage"
	}
	if field != 4 {
		environment.gpu = Gpu {
			name    = "Apple M4" if field != 5 else "Apple M5",
			backend = "Metal",
		}
	}
	return environment
}

// `count` runs whose metrics are most of `drawn_metrics`, from a random one on,
// moved by `shift` and by up to 2% more.
@(private = "file", require_results)
draw_runs :: proc(random: ^Random, count: int, odd: bool, shift: f64) -> [dynamic]Run {
	runs := make([dynamic]Run, 0, count)
	for _ in 0 ..< count {
		environment := draw_environment(random, odd)
		harness := "other" if random_below(random, 6) == 0 else "h"
		from := random_below(random, len(drawn_metrics))
		metrics: [dynamic; len(drawn_metrics)]Metric
		for i in 0 ..< len(drawn_metrics) {
			metric := drawn_metrics[(from + i) % len(drawn_metrics)]
			if random_below(random, 8) == 0 {
				continue
			}
			if metric.value == 0.0 {
				metric.value = f64(random_below(random, 3)) - 1.0
			} else {
				metric.value *= shift
				if random_below(random, 3) != 0 {
					metric.value *= random_range(random, 0.98, 1.02)
				}
			}
			append(&metrics, metric)
		}
		run := run_of(metrics[:])
		run.harness = harness
		run.environment = environment
		append(&runs, run)
	}
	return runs
}

@(private = "file")
write_bits :: proc(b: ^strings.Builder, value: Maybe(f64)) {
	if number, ok := value.?; ok {
		fmt.sbprintf(b, " %x", transmute(u64)number)
	} else {
		strings.write_string(b, " -")
	}
}

// What `match_baseline` finds of a drawn baseline, as a line of the golden.
@(private = "file")
write_match :: proc(b: ^strings.Builder, seed: u64) {
	random := Random(seed)
	baseline := Baseline {
		format  = 2 if random_below(&random, 8) == 0 else 1,
		samples = samples_make(),
	}
	odd := random_below(&random, 4) == 0
	names := [?]string{"macro/c", "macro/c (layout probe)", "macro/e", "micro/a", "micro/a (layout probe)", "micro/b"}
	for name in names {
		if random_below(&random, 3) != 0 {
			count := random_below(&random, 3)
			_, _ = mln_style.sorted_map_insert(
				&baseline.samples,
				strings.clone(name),
				draw_runs(&random, count, odd, 1.0),
			)
		}
	}
	scenarios := [?]Scenario{scenario, scenario, scenario, scenario}
	selected := make([dynamic]^Scenario, context.temp_allocator)
	for name, i in ([?]string{"micro/a", "micro/b", "macro/c", "macro/d"}) {
		scenarios[i].name = name
		if random_below(&random, 3) != 0 {
			append(&selected, &scenarios[i])
		}
	}
	filters := make([dynamic]string, context.temp_allocator)
	for filter in ([?]string{"micro/", "c", "nothing", "(layout"}) {
		if random_below(&random, 4) == 0 {
			append(&filters, filter)
		}
	}
	machine := draw_environment(&random, odd)
	match, err := match_baseline(&baseline, selected[:], filters[:], &machine)
	if error, failed := err.?; failed {
		fmt.sbprintfln(b, "error: %s", error)
		return
	}
	matched := make([dynamic]string, context.temp_allocator)
	for one in match.matched {
		append(&matched, fmt.tprintf("%s=%d", one.scenario.name, len(one.runs)))
	}
	fmt.sbprintfln(
		b,
		"matched: %s; base: %s; this: %s",
		strings.join(matched[:], ",", context.temp_allocator),
		strings.join(match.only_base[:], ",", context.temp_allocator),
		strings.join(match.only_this[:], ",", context.temp_allocator),
	)
}

// The comparisons of three scenarios' drawn runs, judged together, as lines of
// the golden.
@(private = "file")
write_analysis :: proc(b: ^strings.Builder, seed: u64) {
	random := Random(seed)
	rounds: Maybe(int)
	if random_below(&random, 2) == 1 {
		rounds = 6
	}
	draw_count :: proc(random: ^Random, rounds: Maybe(int)) -> int {
		return 4 + random_below(random, 5) if rounds != nil else 1 + random_below(random, 4)
	}
	comparisons: [3]Scenario_Comparison
	for &comparison in comparisons {
		odd := random_below(&random, 3) == 0
		shift := 1.0 if random_below(&random, 2) == 0 else random_range(&random, 0.94, 1.06)
		candidate := draw_runs(&random, draw_count(&random, rounds), odd, shift)
		counts := draw_runs(&random, draw_count(&random, rounds), odd, 1.0)
		base_runs := len(counts) if rounds != nil else 1 + random_below(&random, len(counts))
		layout := layout_noise_make()
		// Drawn once: a range's end is evaluated at each iteration.
		probed := random_below(&random, 4)
		for _ in 0 ..< probed {
			kept := samples_make()
			count := random_below(&random, 4)
			_, _ = mln_style.sorted_map_insert(&kept, scenario.name, draw_runs(&random, count, odd, 1.0))
			probe_shift := random_range(&random, 0.97, 1.03)
			count = random_below(&random, 3)
			_, _ = mln_style.sorted_map_insert(
				&kept,
				strings.concatenate({scenario.name, " (layout probe)"}),
				draw_runs(&random, count, odd, probe_shift),
			)
			accumulate_layout_noise(&kept, scenario.name, &candidate[0].environment, &layout)
		}
		it := mln_style.sorted_map_iter(&layout)
		for name, moved in mln_style.sorted_map_iter_next(&it) {
			fmt.sbprintf(b, "layout %s", name)
			write_bits(b, moved^)
			strings.write_byte(b, '\n')
		}
		base_side := Base {
			runs   = counts[:base_runs],
			counts = counts[:],
			layout = &layout,
		}
		comparison = compare_scenario(&scenario, &base_side, candidate[:], rounds)
	}
	judge_times(comparisons[:])
	for comparison in comparisons {
		fmt.sbprintfln(
			b,
			"%d: %d base, %d candidate, %s",
			seed,
			comparison.base_runs,
			comparison.candidate_runs,
			comparison.not_comparable.? or_else "comparable",
		)
		for metric in comparison.metrics {
			strings.write_string(b, metric.name)
			write_bits(b, metric.base)
			write_bits(b, metric.candidate)
			write_bits(b, metric.change)
			write_bits(b, metric.noise)
			write_bits(b, metric.p)
			if direction, ok := metric.moved.?; ok {
				strings.write_string(b, " more" if direction == .More else " less")
			}
			strings.write_byte(b, '\n')
		}
	}
}

// The golden analysis.txt of testdata/compare-01: the fewest rounds of each power
// of two of scenarios, what matching baselines finds, and the comparisons of runs
// of any number, environment and harness, with metrics that either side lacks,
// that start at zero, and that a layout probe moved.
@(test)
port__compare_analyze__random_runs_compare_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	path := support.path_join(testkit.package_file("testdata/compare-01"), "analysis.txt", context.temp_allocator)
	expected, err := read(path)
	testing.expect_value(t, err, nil)
	b := strings.builder_make()
	for power in uint(0) ..< 63 {
		fmt.sbprintln(&b, min_rounds(1 << power))
	}
	for seed in u64(0) ..< 32 {
		write_match(&b, seed)
	}
	for seed in u64(0) ..< 20 {
		write_analysis(&b, seed)
	}
	actual_lines, expected_lines := strings.to_string(b), string(expected)
	for line := 1;; line += 1 {
		actual_line, more := strings.split_lines_iterator(&actual_lines)
		expected_line, more_expected := strings.split_lines_iterator(&expected_lines)
		if !more && !more_expected {
			break
		}
		if !testing.expectf(t, actual_line == expected_line, "line %d: %s, not %s", line, actual_line, expected_line) {
			break
		}
	}
}
