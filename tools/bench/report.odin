package mln_tools_bench

// A scenario's run as its process reports it, and how numbers print.
//
// The JSON of a `Run` crosses processes and stays on disk (`mln-bench compare`
// keeps runs, `mln-bench baseline` records them).
import "core:fmt"
import "core:math"
import "core:strings"

import "mln:support"

// What one process reports for one scenario.
// derive(Json)
@(private)
Run :: struct {
	scenario:    string,
	kind:        Kind,
	// The harness id of the binary that ran it (`MLN_BENCH_HARNESS`).
	harness:     string,
	environment: Environment,
	metrics:     [dynamic]Metric,
}

// The metric called `name`; nil when the run has none. Borrowed: valid until
// the run's metrics change.
@(private, require_results)
run_metric :: proc(self: ^Run, name: string) -> ^Metric {
	for &metric in self.metrics {
		if metric.name == name {
			return &metric
		}
	}
	return nil
}

// `value` in `unit`, scaled for reading: `12.3 M`, `4.5 MiB`, `6.78 ms`.
@(private, require_results)
format_value :: proc(unit: Unit, value: f64) -> string {
	sign := "-" if value < 0.0 else ""
	magnitude := abs(value)
	switch unit {
	case .Count:
		scaled: f64
		suffix: string
		switch {
		case magnitude >= 1e9:
			scaled, suffix = magnitude / 1e9, "G"
		case magnitude >= 1e6:
			scaled, suffix = magnitude / 1e6, "M"
		case magnitude >= 1e4:
			scaled, suffix = magnitude / 1e3, "k"
		case magnitude - math.trunc(magnitude) == 0.0 || magnitude >= 1000.0:
			return fmt.aprintf("%s%.0f", sign, magnitude)
		case:
			return fmt.aprintf("%s%s", sign, three_digits(magnitude))
		}
		return fmt.aprintf("%s%s %s", sign, three_digits(scaled), suffix)
	case .Bytes:
		scaled: f64
		suffix: string
		switch {
		case magnitude >= 1024.0 * 1024.0 * 1024.0:
			scaled, suffix = magnitude / (1024.0 * 1024.0 * 1024.0), "GiB"
		case magnitude >= 1024.0 * 1024.0:
			scaled, suffix = magnitude / (1024.0 * 1024.0), "MiB"
		case magnitude >= 1024.0:
			scaled, suffix = magnitude / 1024.0, "KiB"
		case:
			return fmt.aprintf("%s%.0f B", sign, magnitude)
		}
		return fmt.aprintf("%s%s %s", sign, three_digits(scaled), suffix)
	case .Ms:
		// Microseconds below one millisecond, such as a frame's GPU time.
		if magnitude > 0.0 && magnitude < 1.0 {
			return fmt.aprintf("%s%s µs", sign, three_digits(magnitude * 1000.0))
		}
		return fmt.aprintf("%s%s ms", sign, three_digits(magnitude))
	}
	return ""
}

// Three significant digits, or the whole number when it has more.
@(private = "file", require_results)
three_digits :: proc(value: f64) -> string {
	if value >= 100.0 {
		return fmt.aprintf("%.0f", value)
	} else if value >= 10.0 {
		return fmt.aprintf("%.1f", value)
	}
	return fmt.aprintf("%.2f", value)
}

// A plain-text table: the first column left-aligned, the others right.
@(private, require_results)
table :: proc(rows: [][]string) -> string {
	columns := 0
	for row in rows {
		columns = max(columns, len(row))
	}
	widths := make([]int, columns, context.temp_allocator)
	for row in rows {
		for cell, column in row {
			widths[column] = max(widths[column], strings.rune_count(cell))
		}
	}
	out := strings.builder_make()
	line := strings.builder_make(context.temp_allocator)
	for row in rows {
		strings.builder_reset(&line)
		strings.write_string(&line, "  ")
		for cell, column in row {
			if column == 0 {
				fmt.sbprintf(&line, "%-*s", widths[0], cell)
			} else {
				fmt.sbprintf(&line, "  %*s", widths[column], cell)
			}
		}
		strings.write_string(&out, support.trim_end(strings.to_string(line)))
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out)
}

// `mln-bench run`'s report of `runs`, for reading.
@(private, require_results)
runs_text :: proc(runs: []Run) -> string {
	out := strings.builder_make()
	if len(runs) > 0 {
		// Borrows the first run's strings.
		machine := runs[0].environment
		machine.gpu = nil
		machine.fixtures = nil
		strings.write_string(&out, "machine: ")
		environment_format(&out, &machine)
		strings.write_string(&out, "\n\n")
	}
	for &run in runs {
		fmt.sbprintfln(&out, "%s", run.scenario)
		if gpu, ok := run.environment.gpu.?; ok {
			software := ", CPU rasterizer" if gpu.software else ""
			fmt.sbprintfln(&out, "  gpu: %s (%s%s)", gpu.name, gpu.backend, software)
		}
		rows := make([][]string, len(run.metrics), context.temp_allocator)
		for metric, i in run.metrics {
			rows[i] = make([]string, 2, context.temp_allocator)
			rows[i][0] = metric.name
			rows[i][1] = format_value(metric.unit, metric.value)
		}
		strings.write_string(&out, table(rows))
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out)
}
