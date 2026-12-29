package mln_tools_bench

// `mln-bench compare <ref>`: this checkout, uncommitted changes included,
// against a Git ref, both sides running this checkout's harness, or with
// `--own-harness` each side its own.
//
// The ref is checked out in a Git worktree under `<target>/bench-compare`,
// which the next comparison reuses, with this checkout's harness laid over it:
// `tools/bench`, and the libraries' `bench` files, the entry points that
// micro scenarios call. Both sides build with this checkout's compiler, build
// driver (build.sh) and release flags, so they differ only in the
// libraries. When the harness doesn't build against the ref, the comparison
// stops. Every run reports its harness id (`MLN_BENCH_HARNESS`), and the
// comparison refuses runs whose ids differ.
//
// With `--own-harness`, the ref builds as it is, its own harness included, with
// this checkout's compiler and release flags: for a ref whose libraries this
// checkout's harness doesn't build against, such as one from before a change to
// a `bench` file's API. The sides compare the scenarios both harnesses have, by
// name, and the report warns that their harnesses differ, so that a change can
// come from either harness.
//
// Counts: each side runs once per scenario, and the ref's runs are kept under
// `<target>/bench-compare/samples`, by commit and release flags, to measure how
// much a count moves from run to run (its noise) without running the ref again
// next time; the ref runs again only until it has `SPREAD_RUNS` of them. A
// scenario whose counts move beyond their noise runs again on this checkout,
// until it has `CONFIRM_RUNS`, and its counts come from those runs. The
// instructions a scenario retires also move with where the compiler and linker
// put its code, which any edit to the binary can change, by up to a few percent
// in some scenarios: each ref is built a second time with the harness's
// `FEATURE_LAYOUT_PROBE`, which only moves code, and the most that any stored
// probe has moved a scenario's instructions counts as their noise too. The
// report shows every metric's change and its noise, and marks a count that
// moved by over `NOISE_FACTOR` times its noise, however little: one that
// repeats exactly is marked for any change. The reader weighs what matters.
//
// Times: one run per side has no noise to hold them against, unless `--rounds`
// asks for interleaved rounds, which a rank test compares: the wall-clock time,
// and the GPU's where the device times it. Rounds run alone among the machine's
// benchmark runs (`measuring`), and not while its load is over `--max-load`.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The base's runs a count's noise needs at least.
@(private)
SPREAD_RUNS :: 3
// The base's runs kept for each scenario, the latest.
@(private = "file")
KEPT_RUNS :: 8
// This checkout's runs of a scenario whose counts moved beyond their noise
// in one.
@(private)
CONFIRM_RUNS :: 3
// How many times its noise a count must move by to be marked.
@(private)
NOISE_FACTOR :: f64(2.0)
// A time is marked when its Holm-adjusted p-value is below this.
@(private)
ALPHA :: f64(0.05)
// The times that rounds test, each on its own: the wall-clock time, and
// the GPU's, which on a GPU can change while the wall-clock time, mostly
// the CPU's work, doesn't. A scenario's other times move with them.
@(private)
TESTED_TIMES :: [2]string{"wall", "gpu"}
// The JSON format version for recorded `mln-bench baseline` snapshots.
@(private)
BASELINE_FORMAT :: u32(1)

// The runs of each scenario by its name, or `<name> (layout probe)`, sorted.
// Made by `samples_make`, never by a literal.
@(private)
Samples :: mln_style.Sorted_Map(string, [dynamic]Run)

// No runs yet. Their list grows in `allocator`.
@(private, require_results)
samples_make :: proc(allocator := context.allocator) -> Samples {
	return mln_style.sorted_map_make(string, [dynamic]Run, nil, nil, nil, allocator)
}

// The runs of `name`, an empty list at first. Borrowed: valid until an entry is
// added.
@(private, require_results)
samples_entry :: proc(samples: ^Samples, name: string) -> ^[dynamic]Run {
	if runs, ok := mln_style.sorted_map_get(samples, name); ok {
		return runs
	}
	mln_style.sorted_map_insert(samples, strings.clone(name), [dynamic]Run{})
	runs, _ := mln_style.sorted_map_get(samples, name)
	return runs
}

// An object, in the order of its names.
@(private)
samples_to_json :: proc(self: ^Samples, s: ^serde_json.Serializer) {
	serde_json.serializer_begin_object(s)
	it := mln_style.sorted_map_iter(self)
	for name, runs in mln_style.sorted_map_iter_next(&it) {
		serde_json.serializer_key(s, name)
		serde_json.serializer_list(s, runs[:], run_to_json)
	}
	serde_json.serializer_end_object(s)
}

// The last value of a name that is given twice.
@(private)
samples_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: Samples,
	err: serde_json.Error,
) {
	r := serde_json.map_reader_begin(source, "a map") or_return
	result = samples_make(allocator)
	for key, value in serde_json.map_reader_next(&r) {
		runs: [dynamic]Run
		if runs, r.err = serde_json.read_list(value, run_from_json, nil, allocator); r.err != nil {
			break
		}
		mln_style.sorted_map_insert(&result, strings.clone(key, allocator), runs)
	}
	if err = serde_json.map_reader_end(&r); err != nil {
		return {}, err
	}
	return result, nil
}

// What `compare` compares.
@(private)
Compare_Options :: struct {
	base:         string,
	filters:      [dynamic]string,
	// Interleaved rounds per side, for times; nil for one run per side.
	rounds:       Maybe(int),
	// The load average over which rounds don't run.
	max_load:     f64,
	// Whether the ref runs its own harness instead of this checkout's.
	own_harness:  bool,
	// Optional pre-recorded baseline JSON (`mln-bench baseline --out`) to
	// reuse when its harness and environment match this checkout.
	base_samples: Maybe(string),
}

// Which way a metric moved, when it moved beyond its noise. Lower is
// better for every metric.
// derive(Json)
@(private)
Moved :: enum {
	More,
	Less,
}

// derive(Json)
@(private)
Metric_Comparison :: struct {
	name:      string,
	kind:      Metric_Kind,
	unit:      Unit,
	// The median of each side's runs; nil where the side lacks the metric.
	base:      Maybe(f64),
	candidate: Maybe(f64),
	// The candidate's change from the base, as a fraction of the base.
	change:    Maybe(f64),
	// A count's noise, as a fraction of the base: the larger range of
	// either side's runs, or for instructions the most a stored layout
	// probe moved them, if that is larger.
	noise:     Maybe(f64),
	// A tested time's p-value with rounds, Holm-adjusted over every
	// scenario of the comparison.
	p:         Maybe(f64),
	// Which way the metric moved, if beyond its noise.
	moved:     Maybe(Moved),
}

// derive(Json)
@(private)
Scenario_Comparison :: struct {
	scenario:       string,
	environment:    Environment,
	// Why the scenario's changes aren't held against their noise, if they
	// aren't.
	not_comparable: Maybe(string),
	// The base's runs its counts used, and the candidate's.
	base_runs:      int,
	candidate_runs: int,
	metrics:        [dynamic]Metric_Comparison,
}

// derive(Json)
@(private)
Comparison :: struct {
	base:         string,
	base_commit:  string,
	// The harness ids of this checkout's runs and of the base's, which
	// differ only with `--own-harness`.
	harness:      string,
	base_harness: string,
	// The scenarios of the filters that only the base's harness has, and
	// that only this checkout's has, which aren't compared.
	only_base:    [dynamic]string,
	only_this:    [dynamic]string,
	rounds:       Maybe(int),
	// With rounds, where the system keeps a load average: the machine's
	// before the rounds and after them. The one after counts the rounds'
	// own work.
	load:         Maybe(Load),
	scenarios:    [dynamic]Scenario_Comparison,
}

// The machine's load average around a comparison's rounds.
// derive(Json)
@(private)
Load :: struct {
	before: f64,
	after:  f64,
}

// The base's runs of one scenario.
@(private)
Base :: struct {
	// This comparison's, for times.
	runs:   []Run, // Borrowed: valid for the scenario's comparison.
	// These and kept ones, for counts.
	counts: []Run, // Borrowed: valid for the scenario's comparison.
	// The most that a stored layout probe moved each of the scenario's
	// instruction counts, as a fraction of the base (`layout_noise`).
	layout: ^mln_style.Sorted_Map(string, f64), // Borrowed: valid for the scenario's comparison.
}

// How many metrics moved beyond their noise.
@(private, require_results)
comparison_moved :: proc(self: ^Comparison) -> int {
	moved := 0
	for scenario in self.scenarios {
		for metric in scenario.metrics {
			moved += int(metric.moved != nil)
		}
	}
	return moved
}

@(private, require_results)
scenario_comparison_has_count_moved :: proc(self: ^Scenario_Comparison) -> bool {
	for metric in self.metrics {
		if metric.kind == .Count && metric.moved != nil {
			return true
		}
	}
	return false
}

// The directory a comparison works in, `<target>/bench-compare`, given the
// built harness `<target>/release/bench`. In temp memory, as the error text.
@(private, require_results)
comparison_directory :: proc(binary: string) -> (work: string, err: Maybe(string)) {
	profile, _ := os.split_path(binary)
	target, _ := os.split_path(profile)
	if target == "" {
		return "", "the binary's target directory"
	}
	return join(target, "bench-compare"), nil
}

// Builds both sides, runs the scenarios `options.filters` selects and
// compares them.
//
// The error text lives in temp memory.
@(private, require_results)
compare :: proc(options: ^Compare_Options) -> (comparison: Comparison, err: Maybe(string)) {
	selected := select(options.filters[:])
	if len(selected) == 0 {
		return {}, "no scenario matches the filters"
	}
	if rounds, ok := options.rounds.?; ok {
		needed := min_rounds(len(selected))
		if rounds < needed {
			return {}, fmt.tprintf("--rounds %d can't tell a time's change from noise among %d scenarios: that takes at least %d rounds, or fewer scenarios (--filter)", rounds, len(selected), needed)
		}
	}
	// The checkout the comparison runs in, found at run time: a path built
	// into the binary would differ between the sides' builds, and move the
	// data that their code addresses.
	root := git(".", {"rev-parse", "--show-toplevel"}) or_return
	if !has_harness(root) {
		return {}, fmt.tprintf("%s has no tools/bench to compare with", root)
	}
	own := options.own_harness
	candidate := current_binary(root) or_return
	work := comparison_directory(candidate) or_return

	if baseline_path, ok := options.base_samples.?; ok && options.rounds == nil && !own {
		reused: bool
		comparison, reused, err = try_compare_with_baseline(
			candidate,
			selected,
			options.filters[:],
			baseline_path,
			join(work, "samples"),
			options.base,
		)
		if err != nil || reused {
			return comparison, err
		}
	}

	revision := strings.concatenate({options.base, "^{commit}"}, context.temp_allocator)
	commit := git(root, {"rev-parse", "--verify", revision}) or_return
	common.path_error(work, common.make_directories(work)) or_return
	lock_file := lock(work) or_return
	defer os.close(lock_file)

	whose := "its own" if own else "this checkout's"
	fmt.eprintfln("mln-bench: building %s (%s) with %s harness", options.base, short(commit), whose)
	tree := join(work, "tree")
	prepare_tree(root, tree, commit, !own) or_return
	base_target := join(work, "target")
	built, build_err := build(root, tree, base_target, nil)
	if error, failed := build_err.?; failed {
		if own {
			return {}, fmt.tprintf("%s\n\nThe harness of %s (%s) doesn't build with this checkout's compiler and release flags.", error, options.base, short(commit))
		}
		return {}, fmt.tprintf("%s\n\nThis checkout's harness, with its libraries' bench files, doesn't build against %s (%s). Compare with each side's own harness instead (--own-harness), or commit the library code a scenario or entry point needs with it, then compare later changes with that commit (upstream/tools/bench/README.md).", error, options.base, short(commit))
	}
	// Each comparison's builds of a ref link to the same paths, so each is
	// copied out.
	base := keep_binary(built, join(work, "bin/base")) or_return
	_, has_instructions := instruction_counter()
	probe: Maybe(string)
	if !has_instructions {
		// No count for the code's place to move.
	} else if own && !has_layout_probe(tree) {
		fmt.eprintfln(
			"mln-bench: the harness of %s has no layout probe, so its instructions' noise comes from the probes of " +
			"refs compared before",
			options.base,
		)
	} else {
		fmt.eprintfln(
			"mln-bench: building %s (%s) again, with its code at other addresses",
			options.base,
			short(commit),
		)
		built_probe := build(root, tree, base_target, "layout-probe") or_return
		probe = keep_binary(built_probe, join(work, "bin/probe")) or_return
	}
	scenarios := selected
	only_base := make([dynamic]string)
	only_this := make([dynamic]string)
	if own {
		names := scenario_names(base, options.filters[:]) or_return
		scenarios, only_base, only_this = match_scenarios(selected, names)
	}
	for only in ([2]Only_Side{{options.base, only_base[:]}, {"this checkout", only_this[:]}}) {
		if len(only.names) > 0 {
			names := strings.join(only.names, ", ", context.temp_allocator)
			fmt.eprintfln("mln-bench: only %s's harness has %s, which isn't compared", only.side, names)
		}
	}
	if len(scenarios) == 0 {
		return {}, fmt.tprintf("no scenario of the filters is in both harnesses, this checkout's and %s's", options.base)
	}

	machine_lock := measuring(options.rounds != nil) or_return
	defer os.close(machine_lock)
	load_before: Maybe(f64)
	if options.rounds != nil {
		if load, measured := load_average(); measured {
			load_before = load
		}
	}
	if load, ok := load_before.?; ok && load > options.max_load {
		return {}, fmt.tprintf("the machine's load average is %.1f, over --max-load %.1f: times measured now would mislead. Run the rounds when the machine is quiet, or compare counts without --rounds", load, options.max_load)
	}

	profile := release_flags(root) or_return
	samples_path := join(join(work, "samples"), samples_name(commit, profile))
	samples := read_samples(samples_path)
	if options.rounds != nil {
		fmt.eprintln("mln-bench: warming up both sides before timed rounds")
		warm_up(base, scenarios) or_return
		warm_up(candidate, scenarios) or_return
	}

	base_harness := ""
	harness := MLN_BENCH_HARNESS
	comparisons := make([dynamic]Scenario_Comparison, 0, len(scenarios))
	for scenario, index in scenarios {
		base_runs, candidate_runs := run_sides(scenario, index, base, candidate, options.rounds) or_return
		if base_harness == "" {
			base_harness = strings.clone(base_runs[0].harness, context.temp_allocator)
			harness = strings.clone(candidate_runs[0].harness, context.temp_allocator)
			if base_harness != harness && own {
				// What the build driver's harness id covers.
				changes := git(
					root,
					{
						"diff",
						"--stat",
						commit,
						"--",
						"tools/bench",
						FIXTURES,
						"**/bench.odin",
						"**/bench_[0-9]*.odin",
						"**/bench_darwin.odin",
						"**/bench_stub.odin",
						"**/bench_test.odin",
					},
				) or_return
				fmt.eprintfln(
					"mln-bench: warning: the sides run different harnesses, so a change can come from the harness as " +
					"well as the libraries:\n %s",
					changes,
				)
			}
		}
		if probe_binary, ok := probe.?; ok {
			key := fmt.tprintf("%s (layout probe)", scenario.name)
			stored := samples_entry(&samples, key)
			probed := false
			for run in stored {
				probed ||= run.harness == base_harness
			}
			if !probed {
				fmt.eprintfln("mln-bench: %s: layout probe", scenario.name)
				run := run_in_process(probe_binary, scenario.name, nil) or_return
				clear(stored)
				append(stored, run)
			}
		}
		kept := samples_entry(&samples, scenario.name)
		environment := &base_runs[0].environment
		for i := 0; i < len(kept); {
			differences := environment_count_differences(&kept[i].environment, environment)
			if kept[i].harness == base_harness && len(differences) == 0 {
				i += 1
			} else {
				ordered_remove(kept, i)
			}
		}
		base_counts := make([dynamic]Run, 0, len(kept) + len(base_runs))
		append(&base_counts, ..kept[:])
		append(&base_counts, ..base_runs[:])
		for len(base_counts) < SPREAD_RUNS {
			fmt.eprintfln("mln-bench: %s: another base run, for the noise", scenario.name)
			append(&base_counts, run_in_process(base, scenario.name, nil) or_return)
		}
		append(kept, ..base_counts[len(kept):])
		remove_range(kept, 0, max(len(kept) - KEPT_RUNS, 0))
		write_samples(samples_path, &samples) or_return
		layout :=
			layout_noise(join(work, "samples"), scenario.name, environment) if has_instructions else layout_noise_make()
		base_side := Base {
			runs   = base_runs[:],
			counts = base_counts[:],
			layout = &layout,
		}
		compared := compare_scenario(scenario, &base_side, candidate_runs[:], options.rounds)
		if options.rounds == nil && scenario_comparison_has_count_moved(&compared) {
			for len(candidate_runs) < CONFIRM_RUNS {
				fmt.eprintfln("mln-bench: %s: this checkout again, to confirm its changes", scenario.name)
				append(&candidate_runs, run_in_process(candidate, scenario.name, nil) or_return)
			}
			compared = compare_scenario(scenario, &base_side, candidate_runs[:], options.rounds)
		}
		append(&comparisons, compared)
	}
	if options.rounds != nil {
		judge_times(comparisons[:])
	}
	comparison = {
		base         = strings.clone(options.base),
		base_commit  = strings.clone(commit),
		harness      = strings.clone(harness),
		base_harness = strings.clone(base_harness),
		only_base    = only_base,
		only_this    = only_this,
		rounds       = options.rounds,
		scenarios    = comparisons,
	}
	before, measured_before := load_before.?
	after, measured_after := load_average()
	if measured_before && measured_after {
		comparison.load = Load{before, after}
	}
	return comparison, nil
}

// The part that `scenario_names` reads of an entry of `mln-bench list --json`.
// derive(Json)
@(private)
Listed :: struct {
	name: string,
}

// What `mln-bench list --json` prints.
@(private)
dynamic_listed_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	result: [dynamic]Listed,
	err: serde_json.Error,
) {
	return serde_json.read_list(source, listed_from_json, nil, allocator)
}

// The names of the scenarios that `filters` select in the harness `binary`.
//
// The error text lives in temp memory.
@(private = "file", require_results)
scenario_names :: proc(binary: string, filters: []string) -> (names: []string, err: Maybe(string)) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, binary, "list", "--json")
	for filter in filters {
		append(&command, "--filter", filter)
	}
	status, output, output_err := common.command_output({command = command[:], stderr = os.stderr})
	common.path_error(binary, output_err) or_return
	if status != 0 {
		return nil, fmt.tprintf("%s list failed (%s)", binary, common.exit_status_text(status))
	}
	listed, json_err := serde_json.read_document(string(output), dynamic_listed_from_json)
	if json_err != nil {
		return nil, fmt.tprintf("%s list: %s", binary, serde_json.error_text(json_err))
	}
	list := make([dynamic]string, 0, len(listed))
	for entry in listed {
		append(&list, strings.clone(entry.name))
	}
	return list[:], nil
}

// The scenarios of `selected`, this checkout's, that the base's harness has
// too, by name, in this checkout's order; then the names of those only the
// base has, and of those only this checkout has.
@(private, require_results)
match_scenarios :: proc(
	selected: []^Scenario,
	base: []string,
) -> (
	both: []^Scenario,
	only_base, only_this: [dynamic]string,
) {
	list := make([dynamic]^Scenario)
	only_base = make([dynamic]string)
	only_this = make([dynamic]string)
	for scenario in selected {
		if slice.contains(base, scenario.name) {
			append(&list, scenario)
		} else {
			append(&only_this, strings.clone(scenario.name))
		}
	}
	names: for name in base {
		for scenario in selected {
			if scenario.name == name {
				continue names
			}
		}
		append(&only_base, strings.clone(name))
	}
	return list[:], only_base, only_this
}

// Runs `scenario` on both sides: once each, or `rounds` times each in
// ABBA order, so that drift in the machine's load hits both alike. With
// one run each, the side that goes first alternates between scenarios.
//
// The error text lives in temp memory.
@(private = "file", require_results)
run_sides :: proc(
	scenario: ^Scenario,
	index: int,
	base, candidate: string,
	rounds: Maybe(int),
) -> (
	base_runs, candidate_runs: [dynamic]Run,
	err: Maybe(string),
) {
	base_runs = make([dynamic]Run)
	candidate_runs = make([dynamic]Run)
	rounds_count := rounds.? or_else 1
	for round in 0 ..< rounds_count {
		base_first := round % 4 == 0 || round % 4 == 3 if rounds != nil else index % 2 == 0
		for is_base in ([2]bool{base_first, !base_first}) {
			side := "base" if is_base else "this checkout"
			fmt.eprintfln("mln-bench: %s: %s, round %d of %d", scenario.name, side, round + 1, rounds_count)
			run := run_in_process(base if is_base else candidate, scenario.name, nil) or_return
			append(&base_runs if is_base else &candidate_runs, run)
		}
	}
	return base_runs, candidate_runs, nil
}
