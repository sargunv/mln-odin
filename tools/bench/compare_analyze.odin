package mln_tools_bench

// Statistical comparison, noise thresholds, layout-probe attribution, and
// Holm-adjusted timing verdicts.

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"

// The fewest rounds with which a time can move beyond its noise when `tests`
// scenarios each test it: Holm's adjustment multiplies the smallest
// p-value by `tests`, and with n rounds per side the smallest p-value of a
// two-sided Mann-Whitney U test is 2 / C(2n, n), when the sides don't
// overlap at all. `max(int)` when 64 rounds are too few.
@(private, require_results)
min_rounds :: proc(tests: int) -> int {
	for n in 2 ..= 64 {
		orderings := f64(1.0)
		for i in 1 ..= n {
			orderings *= f64(n + i) / f64(i)
		}
		if 2.0 / orderings * f64(tests) < ALPHA {
			return n
		}
	}
	return max(int)
}

// Gives each tested time of each scenario of `comparisons` its p-value
// Holm-adjusted over all the scenarios, so that the chance of marking that
// time anywhere when it didn't change stays under `ALPHA`, and marks it
// if it moved. Each tested time is a question of its own, and adjusting
// over them all would raise the rounds a comparison needs.
@(private)
judge_times :: proc(comparisons: []Scenario_Comparison) {
	for name in TESTED_TIMES {
		tested := make([dynamic]^Metric_Comparison, context.temp_allocator)
		p_values := make([dynamic]f64, context.temp_allocator)
		for &scenario in comparisons {
			if scenario.not_comparable != nil {
				continue
			}
			for &metric in scenario.metrics {
				if metric.name == name && metric.kind == .Time && metric.p != nil {
					append(&tested, &metric)
					append(&p_values, metric.p.? or_else 1.0)
				}
			}
		}
		for p, i in holm(p_values[:]) {
			metric := tested[i]
			metric.p = p
			b, has_base := metric.base.?
			c, has_candidate := metric.candidate.?
			change, has_change := metric.change.?
			if has_base && has_candidate && has_change && p < ALPHA && change != 0.0 {
				metric.moved = .More if c > b else .Less
			}
		}
	}
}

// Updates `noise` with the largest instruction shift a layout probe in `kept`
// observed for `scenario` in `environment`. The keys it adds borrow `kept`'s
// names.
@(private)
accumulate_layout_noise :: proc(
	kept: ^Samples,
	scenario: string,
	environment: ^Environment,
	noise: ^mln_style.Sorted_Map(string, f64),
) {
	// The runs of `key` in `environment`, in temp memory.
	of :: proc(kept: ^Samples, key: string, environment: ^Environment) -> []^Run {
		found := make([dynamic]^Run, context.temp_allocator)
		if runs, ok := mln_style.sorted_map_get(kept, key); ok {
			for &run in runs {
				if run.environment == environment^ {
					append(&found, &run)
				}
			}
		}
		return found[:]
	}
	base := of(kept, scenario, environment)
	probes := of(kept, strings.concatenate({scenario, " (layout probe)"}, context.temp_allocator), environment)
	if len(probes) == 0 {
		return
	}
	probe := probes[0]
	for metric in probe.metrics {
		if !strings.has_prefix(metric.name, "instructions") {
			continue
		}
		values := make([dynamic]f64, 0, len(base), context.temp_allocator)
		for run in base {
			// Only the base's runs of the probe's harness: another harness's
			// differ by more than where the code lies.
			if run.harness != probe.harness {
				continue
			}
			if m := run_metric(run, metric.name); m != nil {
				append(&values, m.value)
			}
		}
		if len(values) == 0 {
			continue
		}
		median_ := median(values[:])
		moved := abs(relative(metric.value - median_, median_))
		if largest, ok := mln_style.sorted_map_get(noise, metric.name); ok {
			largest^ = support.max_num(largest^, moved)
		} else {
			mln_style.sorted_map_insert(noise, metric.name, support.max_num(f64(0.0), moved))
		}
	}
}

// How far moving the code moves each instruction count of `scenario` in
// `environment`: for each, the largest fraction of the base's median that
// the layout probe of any ref compared so far moved it by, from the kept
// runs in the directory `samples`. How far it moves differs from build to
// build, so one probe alone tells too little.
@(private, require_results)
layout_noise :: proc(
	samples: string,
	scenario: string,
	environment: ^Environment,
) -> mln_style.Sorted_Map(string, f64) {
	noise := layout_noise_make()
	entries, err := os.read_all_directory_by_path(samples, context.temp_allocator)
	if err != nil {
		return noise
	}
	for entry in entries {
		kept := read_samples(join(samples, entry.name))
		accumulate_layout_noise(&kept, scenario, environment, &noise)
	}
	return noise
}

// No noise yet of any metric.
@(private, require_results)
layout_noise_make :: proc() -> mln_style.Sorted_Map(string, f64) {
	return mln_style.sorted_map_make(string, f64, nil, nil, nil)
}

// The comparison of one scenario's runs: `base_side`'s and `candidate_runs`,
// this comparison's, which must not be empty. With rounds, the tested time gets
// its p-value unadjusted, and `judge_times` judges it.
@(private, require_results)
compare_scenario :: proc(
	scenario: ^Scenario,
	base_side: ^Base,
	candidate_runs: []Run,
	rounds: Maybe(int),
) -> Scenario_Comparison {
	base_runs, base_counts := base_side.runs, base_side.counts
	environment := &candidate_runs[0].environment
	judged := [2][]Run{base_counts, candidate_runs}
	not_comparable: Maybe(string)
	different: for runs in judged {
		for &run in runs {
			differences := environment_differences if rounds != nil else environment_count_differences
			diffs := differences(environment, &run.environment)
			if len(diffs) > 0 {
				not_comparable = fmt.aprintf(
					"the sides ran in different environments (%s)",
					strings.join(diffs[:], "; ", context.temp_allocator),
				)
				break different
			}
		}
	}
	instructions_comparable := true
	for runs in judged {
		for &run in runs {
			instructions_comparable &&= environment_same_instruction_env(environment, &run.environment)
		}
	}
	// In temp memory.
	values :: proc(runs: []Run, name: string) -> []f64 {
		found := make([dynamic]f64, 0, len(runs), context.temp_allocator)
		for &run in runs {
			if metric := run_metric(&run, name); metric != nil {
				append(&found, metric.value)
			}
		}
		return found[:]
	}
	// Every metric either side reported, in the candidate's order: the first of
	// each name, whose value doesn't count.
	names := make([dynamic]^Metric, context.temp_allocator)
	for runs in ([2][]Run{candidate_runs, base_runs}) {
		for run in runs {
			reported: for &metric in run.metrics {
				for name in names {
					if name.name == metric.name {
						continue reported
					}
				}
				append(&names, &metric)
			}
		}
	}
	metrics := make([dynamic]Metric_Comparison, 0, len(names))
	for reported in names {
		name, kind := reported.name, reported.kind
		base := values(base_runs if kind == .Time else base_counts, name)
		candidate := values(candidate_runs, name)
		comparison := Metric_Comparison {
			name = strings.clone(name),
			kind = kind,
			unit = reported.unit,
		}
		if len(base) > 0 {
			comparison.base = median(base)
		}
		if len(candidate) > 0 {
			comparison.candidate = median(candidate)
		}
		b, has_base := comparison.base.?
		c, has_candidate := comparison.candidate.?
		if has_base && has_candidate {
			comparison.change = relative(c - b, b)
		}
		if has_base &&
		   has_candidate &&
		   kind != .Time &&
		   (!strings.has_prefix(name, "instructions") || instructions_comparable) {
			spread := support.max_num(range(base), range(candidate))
			if moved, ok := mln_style.sorted_map_get(base_side.layout, name); ok {
				spread = support.max_num(spread, moved^ * abs(b))
			}
			comparison.noise = relative(spread, b)
			if kind == .Count && abs(c - b) > NOISE_FACTOR * spread {
				comparison.moved = .More if c > b else .Less
			}
		}
		tested_times := TESTED_TIMES
		if rounds != nil &&
		   kind == .Time &&
		   slice.contains(tested_times[:], name) &&
		   len(base) > 0 &&
		   len(candidate) > 0 {
			comparison.p = mann_whitney(base, candidate)
		}
		append(&metrics, comparison)
	}
	if not_comparable != nil {
		for &metric in metrics {
			metric.moved = nil
		}
	}
	return {
		scenario = strings.clone(scenario.name),
		environment = environment^,
		not_comparable = not_comparable,
		base_runs = len(base_counts),
		candidate_runs = len(candidate_runs),
		metrics = metrics,
	}
}

// `delta` as a fraction of `base`: 0 for no change, infinite for a change
// from zero.
@(private = "file", require_results)
relative :: proc(delta, base: f64) -> f64 {
	if delta == 0.0 {
		return 0.0
	} else if base == 0.0 {
		return math.copy_sign(math.INF_F64, delta)
	}
	return delta / abs(base)
}
