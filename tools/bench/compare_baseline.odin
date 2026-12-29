package mln_tools_bench

// Recording and reusing pre-recorded `mln-bench baseline` JSON snapshots.

import "core:fmt"
import "core:os"
import "core:strings"

import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// Recorded base runs and layout probe runs of one commit, written by
// `mln-bench baseline --out <path>` and consumed by `compare --base-samples`.
// derive(Json)
@(private)
Baseline :: struct {
	format:  u32,
	commit:  string,
	harness: string,
	samples: Samples,
}

// A selected scenario and the baseline's runs of it.
@(private)
Matched_Scenario :: struct {
	scenario: ^Scenario, // Borrowed: valid while the selected scenarios are.
	runs:     []Run, // Borrowed: valid while the baseline is.
}

// Matched scenarios and unmatched names between `selected` and a recorded
// `Baseline`.
@(private)
Baseline_Match :: struct {
	matched:   [dynamic]Matched_Scenario,
	only_base: [dynamic]string,
	only_this: [dynamic]string,
}

// Runs every scenario that `filters` select `SPREAD_RUNS` times (plus one
// layout-probe run when hardware instruction counters work), and writes a
// reusable baseline JSON to `out`. The error text lives in temp memory.
@(private, require_results)
record_baseline :: proc(filters: []string, out: string) -> (err: Maybe(string)) {
	selected := select(filters)
	if len(selected) == 0 {
		return "no scenario matches the filters"
	}
	root := git(".", {"rev-parse", "--show-toplevel"}) or_return
	if !has_harness(root) {
		return fmt.tprintf("%s has no tools/bench to baseline", root)
	}
	uncommitted := git(root, {"status", "--porcelain", "--untracked-files=no"}) or_return
	if uncommitted != "" {
		return "working tree has uncommitted changes; commit or stash them before recording a baseline"
	}
	commit := git(root, {"rev-parse", "HEAD"}) or_return
	binary := current_binary(root) or_return
	work := comparison_directory(binary) or_return

	_, has_instructions := instruction_counter()
	lock_file: ^os.File
	defer if lock_file != nil {
		os.close(lock_file)
	}
	probe: Maybe(string)
	if has_instructions {
		common.path_error(work, common.make_directories(work)) or_return
		lock_file = lock(work) or_return
		binary = keep_binary(binary, join(work, "bin/baseline")) or_return
		fmt.eprintfln("mln-bench: building layout probe for %s", short(commit))
		built_probe := build(root, root, join(work, "target"), "layout-probe") or_return
		probe = keep_binary(built_probe, join(work, "bin/baseline-probe")) or_return
	}

	machine_lock := measuring(false) or_return
	defer os.close(machine_lock)
	baseline := Baseline {
		format  = BASELINE_FORMAT,
		commit  = strings.clone(commit),
		harness = strings.clone(MLN_BENCH_HARNESS),
		samples = samples_make(),
	}
	for scenario in selected {
		runs := samples_entry(&baseline.samples, scenario.name)
		for round in 0 ..< SPREAD_RUNS {
			fmt.eprintfln("mln-bench: %s: baseline run %d of %d", scenario.name, round + 1, SPREAD_RUNS)
			run := run_in_process(binary, scenario.name, nil) or_return
			baseline.harness = run.harness
			append(runs, run)
		}
	}

	if probe_binary, ok := probe.?; ok {
		fmt.eprintln("mln-bench: running layout probe")
		for scenario in selected {
			run := run_in_process(probe_binary, scenario.name, nil) or_return
			append(samples_entry(&baseline.samples, fmt.tprintf("%s (layout probe)", scenario.name)), run)
		}
	}

	common.make_parent_directory(out) or_return
	json := serde_json.write_document(&baseline, baseline_to_json)
	common.path_error(out, os.write_entire_file(out, json, os.Permissions_Read_Write_All)) or_return
	fmt.eprintfln("mln-bench: wrote baseline to %s", out)
	return nil
}

// Checks whether `baseline` can satisfy a fast-path count comparison for
// `selected` scenarios on `machine`. Allows baselines from a recent commit or
// different harness by matching scenarios by name, requiring only the same
// format, OS family, and architecture.
//
// The error text lives in temp memory.
@(private, require_results)
match_baseline :: proc(
	baseline: ^Baseline,
	selected: []^Scenario,
	filters: []string,
	machine: ^Environment,
) -> (
	match: Baseline_Match,
	err: Maybe(string),
) {
	if baseline.format != BASELINE_FORMAT {
		return {}, fmt.tprintf("unsupported baseline format %d", baseline.format)
	}
	sample_env: ^Environment
	for runs in mln_style.sorted_map_values(&baseline.samples) {
		if len(runs) > 0 {
			sample_env = &runs[0].environment
			break
		}
	}
	if sample_env == nil {
		return {}, "baseline has no runs"
	}
	if environment_os_family(sample_env) != environment_os_family(machine) || sample_env.arch != machine.arch {
		return {}, fmt.tprintf("baseline is for %s %s (this machine is %s %s)", environment_os_family(sample_env), sample_env.arch, environment_os_family(machine), machine.arch)
	}

	match = Baseline_Match {
		matched   = make([dynamic]Matched_Scenario),
		only_base = make([dynamic]string),
		only_this = make([dynamic]string),
	}
	for scenario in selected {
		if runs, ok := mln_style.sorted_map_get(&baseline.samples, scenario.name); ok && len(runs) > 0 {
			append(&match.matched, Matched_Scenario{scenario, runs[:]})
		} else {
			append(&match.only_this, strings.clone(scenario.name))
		}
	}
	it := mln_style.sorted_map_iter(&baseline.samples)
	samples: for name, runs in mln_style.sorted_map_iter_next(&it) {
		if len(runs) == 0 || strings.has_suffix(name, " (layout probe)") {
			continue
		}
		filtered := len(filters) == 0
		for filter in filters {
			filtered ||= strings.contains(name, filter)
		}
		if !filtered {
			continue
		}
		for scenario in selected {
			if scenario.name == name {
				continue samples
			}
		}
		append(&match.only_base, strings.clone(name))
	}
	if len(match.matched) == 0 {
		return {}, "no selected scenario is in the baseline"
	}
	return match, nil
}

// Compares `candidate` against a pre-recorded `baseline_path` when its format,
// OS family, and architecture are compatible; otherwise not ok, and the caller
// builds `<ref>` instead.
//
// The error text lives in temp memory.
@(private, require_results)
try_compare_with_baseline :: proc(
	candidate: string,
	selected: []^Scenario,
	filters: []string,
	baseline_path: string,
	samples_dir: string,
	base_label: string,
) -> (
	comparison: Comparison,
	ok: bool,
	err: Maybe(string),
) {
	raw, read_err := common.read_text(baseline_path)
	if error, failed := read_err.?; failed {
		fmt.eprintfln("mln-bench: cached baseline %s unreadable (%s); building %s", baseline_path, error, base_label)
		return {}, false, nil
	}
	baseline, json_err := serde_json.read_document(raw, baseline_from_json)
	if json_err != nil {
		fmt.eprintfln(
			"mln-bench: cached baseline %s invalid (%s); building %s",
			baseline_path,
			serde_json.error_text(json_err),
			base_label,
		)
		return {}, false, nil
	}

	machine := environment_machine()
	match, match_err := match_baseline(&baseline, selected, filters, &machine)
	if reason, failed := match_err.?; failed {
		fmt.eprintfln("mln-bench: cached baseline unusable (%s); building %s", reason, base_label)
		return {}, false, nil
	}

	harness := MLN_BENCH_HARNESS
	fmt.eprintfln(
		"mln-bench: reusing baseline from %s (%d scenarios%s)",
		short(baseline.commit),
		len(match.matched),
		"" if baseline.harness == harness else ", harness differs",
	)
	machine_lock := measuring(false) or_return
	defer os.close(machine_lock)
	comparisons := make([dynamic]Scenario_Comparison, 0, len(match.matched))
	for matched in match.matched {
		scenario, base_counts := matched.scenario, matched.runs
		fmt.eprintfln("mln-bench: %s: this checkout", scenario.name)
		candidate_runs := make([dynamic]Run)
		append(&candidate_runs, run_in_process(candidate, scenario.name, nil) or_return)
		harness = strings.clone(candidate_runs[0].harness, context.temp_allocator)
		environment := &candidate_runs[0].environment
		layout: mln_style.Sorted_Map(string, f64)
		if environment.instruction_counter != nil {
			layout = layout_noise(samples_dir, scenario.name, environment)
			accumulate_layout_noise(&baseline.samples, scenario.name, environment, &layout)
		} else {
			layout = layout_noise_make()
		}
		base_side := Base {
			runs   = base_counts[:1],
			counts = base_counts,
			layout = &layout,
		}
		compared := compare_scenario(scenario, &base_side, candidate_runs[:], nil)
		if scenario_comparison_has_count_moved(&compared) {
			for len(candidate_runs) < CONFIRM_RUNS {
				fmt.eprintfln("mln-bench: %s: this checkout again, to confirm its changes", scenario.name)
				append(&candidate_runs, run_in_process(candidate, scenario.name, nil) or_return)
			}
			compared = compare_scenario(scenario, &base_side, candidate_runs[:], nil)
		}
		append(&comparisons, compared)
	}

	comparison = {
		base         = strings.clone(base_label),
		base_commit  = strings.clone(baseline.commit),
		harness      = strings.clone(harness),
		base_harness = strings.clone(baseline.harness),
		only_base    = match.only_base,
		only_this    = match.only_this,
		scenarios    = comparisons,
	}
	return comparison, true, nil
}
