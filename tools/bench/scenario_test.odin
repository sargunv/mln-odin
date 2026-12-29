#+test
#+private file
package mln_tools_bench

// Each test counts what it allocates (`count_allocations`).

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

import "mln:support/testkit"

// The metric called `name`: one that isn't there fails the test, and reads as
// the zero value.
get :: proc(t: ^testing.T, metrics: []Metric, name: string, loc := #caller_location) -> Metric {
	for metric in metrics {
		if metric.name == name {
			return metric
		}
	}
	testing.expectf(t, false, "no metric %s", name, loc = loc)
	return {}
}

// `n` bytes of 1.
ones :: proc(n: int) -> []u8 {
	bytes_ := make([]u8, n)
	slice.fill(bytes_, 1)
	return bytes_
}

@(test)
scenario__tests__measures_only_inside_measure :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	setup := make([]u8, 1 << 20)
	kept := bench_measure(&bench, proc() -> []u8 {return ones(4096)})
	bench_count(&bench, "things", 3)
	delete(setup)
	metrics := bench_finish(bench)
	defer metrics_destroy(&metrics)
	testing.expect(t, get(t, metrics[:], "allocations").value >= 1.0)
	testing.expect(t, get(t, metrics[:], "allocated").value >= 4096.0)
	testing.expect_value(t, get(t, metrics[:], "things").value, 3.0)
	delete(kept)
}

@(test)
scenario__tests__the_heap_of_the_setup_counts_apart_from_the_parts :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	setup := make([]u8, 1 << 20)
	kept := bench_measure(&bench, proc() -> []u8 {return ones(1 << 16)})
	metrics := bench_finish(bench)
	defer metrics_destroy(&metrics)
	testing.expect_value(t, get(t, metrics[:], "start_heap").kind, Metric_Kind.Context)
	testing.expect(t, get(t, metrics[:], "start_heap").value >= f64(1 << 20))
	for growth in ([]string{"peak_heap", "retained_heap"}) {
		value := get(t, metrics[:], growth).value
		testing.expectf(t, value >= f64(1 << 16) && value < f64(1 << 20), "%s: %v", growth, value)
	}
	testing.expect(t, get(t, metrics[:], "absolute_peak_heap").value >= f64((1 << 20) + (1 << 16)))
	testing.expect(t, get(t, metrics[:], "absolute_end_heap").value >= f64((1 << 20) + (1 << 16)))
	delete(setup)
	delete(kept)
}

@(test)
scenario__tests__per_part_reports_how_the_parts_spread :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	for size in 1 ..= 10 {
		// Part 10 allocates ten times, the rest once.
		count := 10 if size == 10 else 1
		vecs := bench_measure(&bench, proc(env: ^int) -> [][]u8 {
				vecs := make([][]u8, env^)
				for &vec in vecs {
					vec = make([]u8, 64)
				}
				return vecs
			}, &count)
		for vec in vecs {
			delete(vec)
		}
		delete(vecs)
	}
	bench_per_part(&bench, "frame")
	metrics := bench_finish(bench)
	defer metrics_destroy(&metrics)
	testing.expect(t, get(t, metrics[:], "allocations_per_frame_max").value >= 10.0)
	testing.expect(
		t,
		get(t, metrics[:], "allocations_per_frame_p50").value < get(t, metrics[:], "allocations_per_frame_max").value,
	)
	testing.expect_value(t, get(t, metrics[:], "allocations_per_frame_max").kind, Metric_Kind.Count)
	testing.expect_value(t, get(t, metrics[:], "wall_per_frame_p90").kind, Metric_Kind.Time)
}

// A part that counted nothing, and whose GPU time took `ms` milliseconds.
part :: proc(ms: Maybe(i64)) -> Part {
	gpu: Maybe(time.Duration)
	if n, timed := ms.?; timed {
		gpu = time.Duration(n) * time.Millisecond
	}
	return Part{instructions = nil, allocations = 0, allocated = 0, wall = 0, gpu = gpu}
}

@(test)
scenario__tests__the_gpu_time_spreads_where_every_part_has_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	timed := spread_of_parts({part(1), part(3)}, "frame")
	defer metrics_destroy(&timed)
	max_ := get(t, timed[:], "gpu_per_frame_max")
	testing.expect_value(t, max_.kind, Metric_Kind.Time)
	testing.expect_value(t, max_.value, 3.0)
	untimed := spread_of_parts({part(1), part(nil)}, "frame")
	defer metrics_destroy(&untimed)
	for metric in untimed {
		testing.expect(t, !strings.has_prefix(metric.name, "gpu"), metric.name)
	}
}

@(test)
scenario__tests__the_gpu_time_adds_up_from_the_first_timed_part_while_it_is_known :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	gpu_of :: proc(parts: []Maybe(i64)) -> Maybe(f64) {
		bench := bench_make()
		bench_measure(&bench, proc() {})
		clear(&bench.parts)
		for ms in parts {
			append(&bench.parts, part(ms))
		}
		metrics := bench_finish(bench)
		defer metrics_destroy(&metrics)
		for metric in metrics {
			if metric.name == "gpu" {
				return metric.value
			}
		}
		return nil
	}
	testing.expect_value(t, gpu_of({nil, i64(1), i64(2)}), 3.0)
	testing.expect_value(t, gpu_of({i64(1), nil}), nil)
	testing.expect_value(t, gpu_of({nil}), nil)
}

@(test)
scenario__tests__a_process_without_a_timed_device_has_no_gpu_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	delete(bench_measure(&bench, proc() -> []u8 {return ones(64)}))
	metrics := bench_finish(bench)
	defer metrics_destroy(&metrics)
	for metric in metrics {
		testing.expect(t, metric.name != "gpu")
	}
}

@(test)
scenario__tests__per_unit_metrics_divide_the_totals :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	delete(bench_measure(&bench, proc() -> []u8 {return ones(4000)}))
	bench_per(&bench, "tile", 4)
	metrics := bench_finish(bench)
	defer metrics_destroy(&metrics)
	testing.expect_value(
		t,
		get(t, metrics[:], "allocated_per_tile").value,
		get(t, metrics[:], "allocated").value / 4.0,
	)
	testing.expect_value(
		t,
		get(t, metrics[:], "allocations_per_tile").value,
		get(t, metrics[:], "allocations").value / 4.0,
	)
}

// A bench whose scenario crashed or stopped before `bench_finish` frees what it
// holds.
@(test)
port__scenario__an_unfinished_bench_frees_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	counting: Counting_Allocator
	context.allocator = count_allocations(t, &counting)
	bench := bench_make()
	bench_measure(&bench, proc() {})
	bench_bytes(&bench, "gpu_buffers", 3)
	bench_per(&bench, "tile", 1)
	bench.gpu = Gpu {
		name    = strings.clone("a device"),
		backend = strings.clone("Metal"),
	}
	bench.fixtures = strings.clone("a hash")
	bench_destroy(&bench)
	bench_destroy(&bench)
	testing.expect(t, bench.parts == nil && bench.own == nil && bench.gpu == nil)
}

// The oracle's `scenario::drawn`: a bench whose fields are drawn from `random`.
drawn_bench :: proc(random: ^Random) -> Bench {
	counted := random_below(random, 4) != 0
	timed := random_below(random, 3)
	bench := bench_make()
	parts := 2 + random_below(random, 14)
	for i in 0 ..< parts {
		part: Part
		if counted || random_below(random, 2) == 0 {
			part.instructions = random_next_u64(random) >> 20
		}
		part.allocations = u64(random_below(random, 50))
		part.allocated = random_next_u64(random) >> 40
		part.wall = time.Duration(random_next_u64(random) >> 34)
		if timed == 1 && i > 1 || timed == 2 && random_below(random, 9) != 0 {
			part.gpu = time.Duration(random_next_u64(random) >> 36)
		}
		append(&bench.parts, part)
	}
	bench.start_heap = i64(random_next_u64(random) >> 40)
	bench.instructions = nil
	if counted {
		bench.instructions = random_next_u64(random) >> 14
	}
	bench.allocations = random_next_u64(random) >> 44
	bench.allocated = random_next_u64(random) >> 30
	bench.peak_heap = i64(random_next_u64(random) >> 40)
	bench.end_heap = i64(random_next_u64(random) >> 40)
	bench.wall = time.Duration(random_next_u64(random) >> 30)
	bench.cpu = time.Duration(random_next_u64(random) >> 30)
	switch random_below(random, 3) {
	case 0:
		bench_per(&bench, "tile", 1 + u64(random_below(random, 100)))
	case 1:
		bench_per_part(&bench, "frame")
	}
	bench_count(&bench, "things", random_next_u64(random) >> 50)
	bench_bytes(&bench, "gpu_buffers", random_next_u64(random) >> 50)
	return bench
}

@(test)
port__scenario__finish_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	random := Random(13)
	out := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 60 {
		kinds := [Metric_Kind]string {
			.Count   = "Count",
			.Time    = "Time",
			.Context = "Context",
		}
		units := [Unit]string {
			.Count = "Count",
			.Bytes = "Bytes",
			.Ms    = "Ms",
		}
		strings.write_string(&out, "bench\n")
		metrics := bench_finish(drawn_bench(&random))
		defer metrics_destroy(&metrics)
		for metric in metrics {
			fmt.sbprintfln(
				&out,
				"%s %s %s %016x",
				metric.name,
				kinds[metric.kind],
				units[metric.unit],
				transmute(u64)metric.value,
			)
		}
	}
	expect_golden(t, strings.to_string(out), "harness-01/benches.txt")
}
