#+test
#+private file
package mln_tools_bench

import "core:fmt"
@(require) import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
report__tests__formats_values_for_reading :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	testing.expect_value(t, format_value(.Count, 812_345_678.0), "812 M")
	testing.expect_value(t, format_value(.Count, 12_345.0), "12.3 k")
	testing.expect_value(t, format_value(.Count, 42.0), "42")
	testing.expect_value(t, format_value(.Count, 23.456), "23.5")
	testing.expect_value(t, format_value(.Bytes, 3.5 * 1024.0 * 1024.0), "3.50 MiB")
	testing.expect_value(t, format_value(.Bytes, -2048.0), "-2.00 KiB")
	testing.expect_value(t, format_value(.Ms, 1.234), "1.23 ms")
	testing.expect_value(t, format_value(.Ms, 0.0123), "12.3 µs")
}

// The JSON of a run, which the runner's processes and stored baselines
// exchange.
RUN_JSON ::
	`{"scenario":"micro/test/case","kind":"micro","harness":"0123456789abcdef",` +
	`"environment":{"os":"macos 26.0","arch":"aarch64","cpu":"Apple M4","instruction_counter":"proc_pid_rusage",` +
	`"gpu":{"name":"Apple M4","backend":"Metal","software":false},"fixtures":null},` +
	`"metrics":[{"name":"instructions","kind":"count","unit":"count","value":1000.0},` +
	`{"name":"start_heap","kind":"context","unit":"bytes","value":0.0},` +
	`{"name":"wall","kind":"time","unit":"ms","value":1.25}]}`

@(test)
port__report__a_run_reads_and_writes_rusts_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	run, err := serde_json.read_document(string(RUN_JSON), run_from_json)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, run.scenario, "micro/test/case")
	testing.expect_value(t, run.kind, Kind.Micro)
	testing.expect_value(t, run.harness, "0123456789abcdef")
	testing.expect_value(t, run.environment.os, "macos 26.0")
	testing.expect_value(t, run.environment.instruction_counter, "proc_pid_rusage")
	testing.expect_value(t, run.environment.fixtures, nil)
	gpu, drew := run.environment.gpu.?
	testing.expect(t, drew && gpu.backend == "Metal" && !gpu.software)
	testing.expect_value(t, len(run.metrics), 3)
	wall := run_metric(&run, "wall")
	if testing.expect(t, wall != nil) {
		testing.expect_value(t, wall.kind, Metric_Kind.Time)
		testing.expect_value(t, wall.unit, Unit.Ms)
		testing.expect_value(t, wall.value, 1.25)
	}
	testing.expect(t, run_metric(&run, "gpu") == nil)

	text := serde_json.write_document(&run, run_to_json)
	testing.expect_value(t, text, RUN_JSON)
}

@(test)
port__report__a_run_without_a_field_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	text, _ := strings.replace(RUN_JSON, `"harness":"0123456789abcdef",`, "", 1, context.temp_allocator)
	_, err := serde_json.read_document(text, run_from_json)
	if !testing.expect(t, err != nil) {
		return
	}
	b := strings.builder_make(context.temp_allocator)
	serde_json.error_format(&b, err)
	testing.expectf(
		t,
		strings.has_prefix(strings.to_string(b), "missing field `harness` at line 1 column "),
		"%s",
		strings.to_string(b),
	)
}

@(test)
port__report__format_value_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	lines := strings.split_lines(
		strings.trim_suffix(read_golden(t, "harness-01/format.txt"), "\n"),
		context.temp_allocator,
	)
	testing.expect_value(t, len(lines), 2 * (41 + 96))
	for line in lines {
		bits, _ := support.parse_int_radix(u64, line[len("format "):][:16], 16)
		value := transmute(f64)bits
		text := fmt.tprintf(
			"format %016x %s|%s|%s",
			transmute(u64)value,
			format_value(.Count, value),
			format_value(.Bytes, value),
			format_value(.Ms, value),
		)
		testing.expect_value(t, text, line)
	}
}

@(test)
port__report__table_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	cells := [][]string{{"a", "12.3 µs", "x"}, {"längst", "1"}, {}, {"b", "", ""}, {"", "22", "yy", "zzz"}}
	text := table(cells)
	expect_golden(t, text, "harness-01/table.txt")
	testing.expect_value(t, table(nil), "")
}

@(test)
port__report__runs_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	golden := read_golden(t, "harness-01/runs.txt")
	runs := make([dynamic]Run)
	out := strings.builder_make(context.temp_allocator)
	write_differences :: proc(out: ^strings.Builder, name: string, differences: []string) {
		fmt.sbprintfln(out, "%s %s", name, strings.join(differences, "; ", context.temp_allocator))
	}
	refused := 0
	for line in strings.split_lines(golden, context.temp_allocator) {
		text := strings.trim_prefix(line, "json ")
		if len(text) == len(line) {
			continue
		}
		fmt.sbprintfln(&out, "json %s", text)
		run, err := serde_json.read_document(text, run_from_json)
		if err != nil {
			strings.write_string(&out, "error ")
			serde_json.error_format(&out, err)
			strings.write_byte(&out, '\n')
			refused += 1
			continue
		}
		append(&runs, run)
		again := serde_json.write_document(&run, run_to_json)
		fmt.sbprintfln(&out, "again %s", again)
		a, b := &runs[0].environment, &run.environment
		strings.write_string(&out, "display ")
		environment_format(&out, b)
		fmt.sbprintfln(&out, "\nfamily %s", environment_os_family(b))
		fmt.sbprintfln(&out, "equal %t %t", a^ == b^, environment_same_instruction_env(a, b))
		write_differences(&out, "differences", environment_differences(a, b))
		write_differences(&out, "count_differences", environment_count_differences(b, a))
	}
	testing.expect_value(t, refused, 23)
	strings.write_string(&out, "runs\n")
	text := runs_text(runs[:])
	strings.write_string(&out, text)
	strings.write_string(&out, "no runs\n")
	strings.write_string(&out, runs_text(nil))
	expect_golden(t, strings.to_string(out), "harness-01/runs.txt")
}

// The stand-in is a shell script, which Windows doesn't run by its name.
when ODIN_OS != .Windows {
	// A stand-in for a harness binary, which checks how it is run.
	RUNNER_SCRIPT :: `#!/bin/sh
[ "$1 $4 $5" = "exec --image an image" ] || exit 9
cat > /dev/null
case $2 in
fails) exit 3 ;;
killed) kill -9 $$ ;;
aborts) kill -6 $$ ;;
garbage) echo '{"scenario":3}' > "$3" ;;
binary) printf '\377' > "$3" ;;
fine) printf '%s' '{"scenario":"fine","kind":"macro","harness":"1","environment":{"os":"o","arch":"a","cpu":"c"},"metrics":[]}' > "$3" ;;
esac
`
	// The errors are the texts that the oracle's `run_in_process` gives of the same
	// script.
	@(test)
	port__runner__a_process_reports_its_run_or_how_it_failed :: proc(t: ^testing.T) {
		testkit.begin(t)
		binary := support.path_join(testkit.temp_dir(t), "bin", context.temp_allocator)
		context.allocator = context.temp_allocator
		testing.expect_value(
			t,
			os.write_entire_file(binary, RUNNER_SCRIPT, os.Permissions_Read_Write_All + os.Permissions_Execute_All),
			nil,
		)
		run, err := run_in_process(binary, "fine", "an image")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, run.scenario, "fine")
		testing.expect_value(t, run.kind, Kind.Macro)
		testing.expect_value(t, run.environment.gpu, nil)

		Failure :: struct {
			scenario: string,
			error:    string,
		}
		for failure in ([]Failure{{"fails", "fails failed (exit status: 3)"}, {"killed", "killed failed (signal: 9 (SIGKILL))"}, {"aborts", "aborts failed (signal: 6 (SIGABRT))"}, {"garbage", "garbage's report: invalid type: integer `3`, expected a string at line 1 column 13"}, {"binary", "binary's report: stream did not contain valid UTF-8"}}) {
			_, failed := run_in_process(binary, failure.scenario, "an image")
			// Whether a signal dumps core is a setting of the system.
			dumped, _ := strings.replace(failed.? or_else "", " (core dumped)", "", 1)
			testing.expect_value(t, dumped, failure.error)
		}
		_, missing := run_in_process("/no/such binary", "fine", nil)
		testing.expect_value(t, missing, "/no/such binary: " + testkit.MISSING_FILE_TEXT)
	}
}

when ODIN_OS == .Darwin {
	@(test)
	port__environment__describes_this_machine :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = context.temp_allocator
		output :: proc(t: ^testing.T, command: []string) -> string {
			state, stdout, _, err := os.process_exec({command = command}, context.temp_allocator)
			testing.expect(t, err == nil && state.success)
			return strings.trim_space(string(stdout))
		}
		machine := environment_machine()
		testing.expect_value(
			t,
			machine.os,
			fmt.tprintf("macos %s", output(t, {"sysctl", "-n", "kern.osproductversion"})),
		)
		testing.expect_value(t, machine.cpu, output(t, {"sysctl", "-n", "machdep.cpu.brand_string"}))
		testing.expect_value(t, machine.arch, "aarch64" when ODIN_ARCH == .arm64 else "x86_64")
		testing.expect_value(t, machine.gpu, nil)
		testing.expect_value(t, machine.fixtures, nil)
	}
}
