// Package mln_tools_bench is `mln-bench`, the benchmarks of mln-rs
// (upstream/tools/bench/README.md).
//
// A `Scenario` answers one question about a pipeline stage or about something a
// user waits for. It runs in a process of its own (`run_in_process`), measures
// its work through a `Bench`, and gives a `Run`, whose `Metric`s are counts,
// which repeat, and times, which don't. `compare` holds the runs of this
// checkout against those of another commit. The scenarios are in the
// `scenarios_*.odin` files, what they share in the `support*.odin` files. The
// fixtures and the views they draw are `mln:tools/bench/workload`'s.
package mln_tools_bench

// A command runs once and the process exits, so its own memory, from
// `context.allocator`, is never freed: the options, the runs it reads and
// compares, the reports. Only a scenario (`Bench` and what its `run` makes)
// frees what it allocates, as its heap is measured.

@(require) import "base:intrinsics" // feature: layout-probe

import "core:fmt"
import "core:os"
import "core:strings"

import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_bench_workload "mln:tools/bench/workload"
import common "mln:tools/common"

when FEATURE_LAYOUT_PROBE {
	// Never called: 512 arms, whose code the binary keeps, so that the code
	// after it lies at other addresses than without the feature.
	@(private = "file")
	layout_probe :: #force_no_inline proc(x: u64) -> u64 {
		#unroll for arm in 0 ..< 512 {
			if x % 512 == u64(arm) {
				// Volatile, which keeps each arm's code: a table would replace
				// it.
				kept: u64 = ---
				intrinsics.volatile_store(&kept, x * u64(2 * arm + 3))
				return intrinsics.volatile_load(&kept) + u64(arm + 1)
			}
		}
		return 0
	}
}

// The allocator that counts the process's heap, which lives as long as the
// process. `main` gives it the heap to count, then makes it
// `support.process_allocator` and its context's allocator.
@(private = "file")
heap_allocator: Counting_Allocator

@(private)
USAGE ::
	"usage:\n" +
	"  mln-bench list [--filter <s>]... [--json]\n" +
	"  mln-bench run [--filter <s>]... [--images <dir>] [--json]\n" +
	"  mln-bench baseline --out <path> [--filter <s>]...\n" +
	"  mln-bench compare <ref> [--filter <s>]... [--rounds <n>] [--max-load <n>] [--own-harness] [--base-samples <path>] [--json]\n" +
	"  mln-bench fixtures [--from <dir>]\n" +
	"\n" +
	"--filter keeps the scenarios whose names contain one of the strings.\n" +
	"run and compare run each scenario in a process of its own (mln-bench exec).\n" +
	"--images writes the last image each scenario drew to <dir>, as PNG files\n" +
	"named after the scenarios.\n" +
	"baseline records three runs of HEAD (plus a layout-probe run when instruction\n" +
	"counters work) into <path> for reuse with `compare --base-samples <path>`.\n" +
	"compare builds this checkout's harness against <ref> and compares the two\n" +
	"(upstream/tools/bench/README.md): each metric's change, and its noise, how far it\n" +
	"moves between runs, and for instructions between builds of the same code\n" +
	"laid out differently; a change over twice its noise is marked. --rounds\n" +
	"runs each side n times, and marks the wall time when a rank test finds it\n" +
	"changed. --own-harness builds the ref with its own harness instead, and\n" +
	"compares the scenarios both harnesses have. --base-samples reuses a\n" +
	"recorded baseline for matching scenarios (even from a recent commit or\n" +
	"different harness) when the OS family and architecture match, falling back\n" +
	"to building <ref> otherwise.\n" +
	"Rounds run alone among the machine's benchmark runs,\n" +
	"and not at all while its load average is over --max-load (a quarter of its\n" +
	"cores by default).\n" +
	"fixtures installs the snapshot that upstream/tools/bench/fixtures.json names, from its\n" +
	"base URL or from a directory laid out as it is."

// The subscriber of `log_to_stderr`.
@(private = "file", rodata)
stderr_subscriber := support.Subscriber {
	enabled = stderr_subscriber_enabled,
	event   = stderr_subscriber_event,
}

// Whether `level` is a warning's or an error's, of any target.
@(private = "file")
stderr_subscriber_enabled :: proc(data: rawptr, level: support.Level, target: string) -> bool {
	return level >= .Warn
}

// Writes `event` as one line of tracing-subscriber's full format without a time
// or colors: the level right-aligned in five columns, the target, the message
// and the fields, ` WARN mln_engine::storage: tile request failed status=404`.
@(private = "file")
stderr_subscriber_event :: proc(data: rawptr, event: ^support.Event) {
	// Not temp memory, which the logging thread's caller may hold on to.
	line := strings.builder_make(support.process_allocator())
	defer strings.builder_destroy(&line)
	support.event_write_full(&line, event^)
	// One write, so lines of several threads don't mix. A line that can't be
	// written is lost.
	_, _ = os.write_string(os.stderr, strings.to_string(line))
}

// Prints warnings and errors, of the libraries and of the packages they use,
// to stderr.
@(private)
log_to_stderr :: proc() {
	// Fails only if the process has a subscriber already.
	_ = support.log_set_global(&stderr_subscriber)
}

// Exits with status 0, or with 1 after printing the error of `run`, or of an
// argument that is not UTF-8, to stderr.
@(private)
main :: proc() {
	// Before anything allocates, so that it counts every thread's.
	heap_allocator.backing = support.heap_allocator()
	counting := counting_allocator(&heap_allocator)
	ensure(support.set_process_allocator(counting), "nothing uses the process's allocator before main")
	context.allocator = counting
	// Kept in the binary, never called.
	when FEATURE_LAYOUT_PROBE {
		probe: proc(x: u64) -> u64 = layout_probe
		black_box(probe)
	}
	for arg in os.args {
		if _, valid := support.utf8_validate(transmute([]u8)arg); !valid {
			fmt.eprintfln(
				"mln-bench: an argument is not valid UTF-8: %s",
				support.string_from_utf8_lossy(transmute([]u8)arg),
			)
			os.exit(1)
		}
	}
	if len(os.args) > 1 && os.args[1] == "exec" {
		fix()
	}
	log_to_stderr()
	// Before any thread starts, so that the counters count them all.
	start_counters()
	if error, failed := run(os.args[min(1, len(os.args)):]).?; failed {
		fmt.eprintfln("mln-bench: %s", error)
		os.exit(1)
	}
}

// The options of a command, whose strings are the arguments'.
@(private)
Options :: struct {
	filters:      [dynamic]string,
	json:         bool,
	rounds:       Maybe(int),
	max_load:     Maybe(f64),
	own_harness:  bool,
	base_samples: Maybe(string),
	out:          Maybe(string),
	from:         Maybe(string),
	images:       Maybe(string),
	// exec's: the file the scenario writes its last image to.
	image:        Maybe(string),
	positional:   [dynamic]string,
}

// The options that `args` give. The error text, `USAGE` for `--help`, lives in
// temp memory.
@(private, require_results)
parse :: proc(args: []string) -> (options: Options, err: Maybe(string)) {
	args := args
	for len(args) > 0 {
		arg := args[0]
		args = args[1:]
		switch arg {
		case "--filter":
			append(&options.filters, next_value(&args, arg) or_return)
		case "--json":
			options.json = true
		case "--rounds":
			value := next_value(&args, arg) or_return
			rounds, ok := support.parse_int(uint, value)
			if !ok {
				return options, "--rounds needs a number"
			}
			// A count past `int` is as many as there can be.
			options.rounds = int(min(rounds, uint(max(int))))
		case "--max-load":
			value := next_value(&args, arg) or_return
			number, ok := support.parse_f64(value)
			if !ok {
				return options, fmt.tprintf("%s needs a number", arg)
			}
			options.max_load = number
		case "--own-harness":
			options.own_harness = true
		case "--base-samples":
			options.base_samples = next_value(&args, arg) or_return
		case "--out":
			options.out = next_value(&args, arg) or_return
		case "--from":
			options.from = next_value(&args, arg) or_return
		case "--images":
			options.images = next_value(&args, arg) or_return
		case "--image":
			options.image = next_value(&args, arg) or_return
		case "-h", "--help":
			return options, USAGE
		case:
			if strings.has_prefix(arg, "-") {
				return options, fmt.tprintf("unknown option %s\n\n%s", arg, USAGE)
			}
			append(&options.positional, arg)
		}
	}
	return options, nil
}

// Takes the value of the option `arg` off `args`. The error text lives in temp
// memory.
@(private = "file", require_results)
next_value :: proc(args: ^[]string, arg: string) -> (value: string, err: Maybe(string)) {
	if len(args) == 0 {
		return "", fmt.tprintf("%s needs a value", arg)
	}
	value = args[0]
	args^ = args[1:]
	return value, nil
}

// Runs the command that `args`, the process's arguments after its name, give.
// The error text lives in temp memory.
@(private, require_results)
run :: proc(args: []string) -> (err: Maybe(string)) {
	options := parse(args) or_return
	positional := options.positional[:]
	command := positional[0] if len(positional) > 0 else ""
	switch {
	case command == "list" && len(positional) == 1:
		selected := select(options.filters[:])
		if options.json {
			b := strings.builder_make()
			s := serde_json.Serializer {
				b = &b,
			}
			serde_json.serializer_begin_array(&s)
			for scenario in selected {
				serde_json.serializer_element(&s)
				scenario_to_json(scenario, &s)
			}
			serde_json.serializer_end_array(&s)
			fmt.println(strings.to_string(b))
		} else {
			for scenario in selected {
				fmt.printfln("%s\n  %s", scenario.name, scenario.question)
			}
		}
	case command == "run" && len(positional) == 1:
		selected := select(options.filters[:])
		if len(selected) == 0 {
			return "no scenario matches the filters"
		}
		when !ODIN_DISABLE_ASSERT {
			fmt.eprintln("mln-bench: this build isn't optimized; `mise run bench` builds the benchmark profile")
		}
		check_build() or_return
		binary, binary_err := os.get_executable_path(context.allocator)
		if binary_err != nil {
			return common.io_error_text(binary_err)
		}
		images, has_images := options.images.?
		if has_images {
			common.path_error(images, common.make_directories(images)) or_return
		}
		machine_lock := measuring(false) or_return
		defer os.close(machine_lock)
		runs := make([dynamic]Run)
		for scenario in selected {
			fmt.eprintfln("mln-bench: %s", scenario.name)
			image: Maybe(string)
			if has_images {
				name, _ := strings.replace_all(scenario.name, "/", "-", context.temp_allocator)
				image = join(images, fmt.tprintf("%s.png", name))
			}
			append(&runs, run_in_process(binary, scenario.name, image) or_return)
		}
		if options.json {
			fmt.println(serde_json.write_document_list(runs[:], run_to_json, pretty = true))
		} else {
			report := runs_text(runs[:])
			fmt.print(report)
		}
	case command == "baseline" && len(positional) == 1:
		out, ok := options.out.?
		if !ok {
			return "baseline needs --out <path>"
		}
		return record_baseline(options.filters[:], out)
	case command == "compare" && len(positional) == 2:
		compare_options := Compare_Options {
			base         = positional[1],
			filters      = options.filters,
			rounds       = options.rounds,
			max_load     = options.max_load.? or_else default_max_load(),
			own_harness  = options.own_harness,
			base_samples = options.base_samples,
		}
		comparison := compare(&compare_options) or_return
		if options.json {
			fmt.println(serde_json.write_document(&comparison, comparison_to_json, pretty = true))
		} else {
			report := text(&comparison)
			fmt.print(report)
		}
	case command == "fixtures" && len(positional) == 1:
		origin: Fixtures_Origin = Fixtures_Origin_Url{}
		if dir, ok := options.from.?; ok {
			origin = Fixtures_Origin_Directory(dir)
		}
		manifest := mln_bench_workload.manifest_current()
		dir := install(manifest, mln_bench_workload.cache_root(context.temp_allocator) or_return, &origin) or_return
		// stderr, so that the JSON of a run that installs the fixtures
		// first stays alone on stdout.
		fmt.eprintfln("mln-bench: snapshot %s is installed in %s", manifest.snapshot, dir)
	case command == "exec" && len(positional) == 3:
		scenario := find(positional[1])
		if scenario == nil {
			return fmt.tprintf("no scenario %s", positional[1])
		}
		return exec(scenario, positional[2], options.image)
	case:
		return USAGE
	}
	return nil
}
