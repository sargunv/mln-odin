package mln_tools_bench

// Human-readable formatting for `Comparison` reports.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

import "mln:support"

// A side of the comparison and the scenarios that only it has.
@(private)
Only_Side :: struct {
	side:  string, // Borrowed: valid for the message.
	names: []string, // Borrowed: valid for the message.
}

// The comparison, for reading.
@(private, require_results)
text :: proc(comparison: ^Comparison) -> string {
	out := strings.builder_make()
	fmt.sbprintfln(
		&out,
		"mln-bench compare: this checkout against %s (%s)",
		comparison.base,
		short(comparison.base_commit),
	)
	if comparison.base_harness == comparison.harness {
		fmt.sbprintfln(&out, "harness %s on both sides", comparison.harness)
	} else {
		fmt.sbprintfln(
			&out,
			"harness %s on the base and %s on this checkout, each side's own: a change can come from either harness",
			comparison.base_harness,
			comparison.harness,
		)
	}
	for only in ([2]Only_Side{{"the base", comparison.only_base[:]}, {"this checkout", comparison.only_this[:]}}) {
		if len(only.names) > 0 {
			names := strings.join(only.names, ", ", context.temp_allocator)
			fmt.sbprintfln(&out, "only %s's harness has, not compared: %s", only.side, names)
		}
	}
	strings.write_string(
		&out,
		"noise: a count's larger range over either side's runs, and for instructions the most a build laid out " +
		"differently moved them; a change over ",
	)
	support.write_rust_display_f64(&out, NOISE_FACTOR)
	strings.write_string(&out, "x its noise is marked more or less, except in start_heap, which the setup left\n")
	if rounds, ok := comparison.rounds.?; ok {
		times := TESTED_TIMES
		fmt.sbprintf(
			&out,
			"times: %d interleaved rounds; %s each marked when its Mann-Whitney p, Holm-adjusted over " +
			"the scenarios, is under ",
			rounds,
			strings.join(times[:], " and ", context.temp_allocator),
		)
		support.write_rust_display_f64(&out, ALPHA)
		strings.write_byte(&out, '\n')
	} else {
		strings.write_string(&out, "times: one run per side, so no noise to hold them against (--rounds <n>)\n")
	}
	if load, ok := comparison.load.?; ok {
		fmt.sbprintfln(
			&out,
			"load average: %.1f before the rounds, %.1f after, which counts the rounds' own work",
			load.before,
			load.after,
		)
	}
	environments := make([dynamic]^Environment, context.temp_allocator)
	scenarios: for &scenario in comparison.scenarios {
		for environment in environments {
			if environment^ == scenario.environment {
				continue scenarios
			}
		}
		append(&environments, &scenario.environment)
	}
	for environment in environments {
		strings.write_string(&out, "environment: ")
		environment_format(&out, environment)
		strings.write_byte(&out, '\n')
	}
	for scenario in comparison.scenarios {
		fmt.sbprintfln(
			&out,
			"\n%s (counts: %d base runs, %d of this checkout)",
			scenario.scenario,
			scenario.base_runs,
			scenario.candidate_runs,
		)
		if reason, ok := scenario.not_comparable.?; ok {
			fmt.sbprintfln(&out, "  not comparable: %s", reason)
		}
		rows := make([dynamic][]string, 0, len(scenario.metrics) + 1, context.temp_allocator)
		append(&rows, row_make("metric", "base", "this", "change", "noise", "moved"))
		for metric in scenario.metrics {
			value :: proc(unit: Unit, value: Maybe(f64)) -> string {
				value_, ok := value.?
				return format_value(unit, value_) if ok else "-"
			}
			noise := ""
			if fraction, ok := metric.noise.?; ok {
				noise = percent(fraction, false)
			} else if p, tested := metric.p.?; tested {
				noise = fmt.tprintf("p=%.3f", p)
			}
			moved := ""
			if direction, ok := metric.moved.?; ok {
				moved = "more" if direction == .More else "less"
			}
			change := ""
			if fraction, ok := metric.change.?; ok {
				change = percent(fraction, true)
			}
			append(
				&rows,
				row_make(
					metric.name,
					value(metric.unit, metric.base),
					value(metric.unit, metric.candidate),
					change,
					noise,
					moved,
				),
			)
		}
		strings.write_string(&out, table(rows[:]))
	}
	moved := comparison_moved(comparison)
	fmt.sbprintfln(&out, "\n%d change%s beyond noise", moved, "" if moved == 1 else "s")
	return strings.to_string(out)
}

// A row of `table`, in temp memory, whose cells stay the caller's.
@(private = "file", require_results)
row_make :: proc(cells: ..string) -> []string {
	return slice.clone(cells, context.temp_allocator)
}

@(private = "file", require_results)
percent :: proc(fraction: f64, signed: bool) -> string {
	if math.is_inf(fraction) {
		return strings.clone("new" if fraction > 0.0 else "gone")
	}
	value := fraction * 100.0
	digits := 2 if abs(value) < 1.0 else 1
	if signed {
		return fmt.aprintf("%+.*f%%", digits, value)
	}
	return fmt.aprintf("%.*f%%", digits, value)
}

// The first 12 characters of `commit`. Borrows it.
@(private, require_results)
short :: proc(commit: string) -> string {
	return commit[:min(len(commit), 12)]
}
