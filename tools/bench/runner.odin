package mln_tools_bench

// Each scenario runs in a process of its own: the runner starts a binary of
// the harness with `exec <scenario> <out>`, and reads the `Run` it writes.
// No scenario inherits another's heap, threads or caches.

import "core:fmt"
import "core:os"
import "core:strings"

import mln_style "mln:style"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// Runs `scenario` in a process of `binary`, which must be a harness binary
// built from the same source to give the same scenario. With `image`, the
// scenario writes the last image it drew there, as a PNG.
//
// The error text lives in temp memory.
@(private, require_results)
run_in_process :: proc(binary: string, scenario: string, image: Maybe(string)) -> (run: Run, err: Maybe(string)) {
	out := temp_file_create() or_return
	defer _ = os.remove(out)
	command := make([dynamic]string, context.temp_allocator)
	append(&command, binary, "exec", scenario, out)
	if path, ok := image.?; ok {
		append(&command, "--image", path)
	}
	// The scenario's own output goes to stderr, so that stdout carries only
	// the report.
	status, status_err := common.command_status({command = command[:], stdout = os.stderr, stderr = os.stderr})
	common.path_error(binary, status_err) or_return
	if status != 0 {
		return {}, fmt.tprintf("%s failed (%s)", scenario, common.exit_status_text(status))
	}
	json, read_err := common.read_text(out)
	report := fmt.tprintf("%s's report", scenario)
	if message, failed := read_err.?; failed {
		return {}, fmt.tprintf("%s: %s", report, message)
	}
	json_err: serde_json.Error
	run, json_err = serde_json.read_document(json, run_from_json)
	if json_err != nil {
		return {}, fmt.tprintf("%s: %s", report, serde_json.error_text(json_err))
	}
	return run, nil
}

// Runs each of `scenarios` once in a process of `binary` and drops the
// result, so cold-start caches don't skew timed `--rounds`. The error text
// lives in temp memory.
@(private, require_results)
warm_up :: proc(binary: string, scenarios: []^Scenario) -> (err: Maybe(string)) {
	for scenario in scenarios {
		_ = run_in_process(binary, scenario.name, nil) or_return
	}
	return nil
}

// Fails unless this binary was built as the build driver builds it, with the
// libraries' hash maps seeded alike in every process. The error text is a
// constant.
@(private, require_results)
check_build :: proc() -> (err: Maybe(string)) {
	if mln_style.SEED_IS_FIXED {
		return nil
	}
	return(
		"this build lacks `-define:MLN_BENCH_FIXED_HASH=true`, without which hash maps hash differently in every " +
		"run: build it with `mise run bench --build`" \
	)
}

// Runs `scenario` in this process and writes its `Run` to `out`: what the
// runner's child process does.
//
// Everything the scenario measures through comes from `context.allocator`.
// The error text lives in temp memory.
@(private, require_results)
exec :: proc(scenario: ^Scenario, out: string, image: Maybe(string)) -> (err: Maybe(string)) {
	check_build() or_return
	// The time of the render passes, of the devices the scenario makes.
	measure_render_passes()
	bench := bench_make()
	bench.image = image
	scenario.run(&bench)
	gpu, fixtures := bench.gpu, bench.fixtures
	bench.gpu, bench.fixtures = nil, nil
	metrics := bench_finish(bench)
	run := Run {
		scenario    = strings.clone(scenario.name),
		kind        = scenario.kind,
		harness     = strings.clone(MLN_BENCH_HARNESS),
		environment = environment_machine(),
		metrics     = metrics,
	}
	run.environment.gpu = gpu
	run.environment.fixtures = fixtures
	json := serde_json.write_document(&run, run_to_json)
	return common.path_error(out, os.write_entire_file(out, json, os.Permissions_Read_Write_All))
}
