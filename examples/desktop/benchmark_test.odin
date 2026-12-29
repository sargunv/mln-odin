#+test
#+private file
package mln_examples_desktop

import "core:strings"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import "mln:support"
import "mln:support/testkit"
import mln_bench_workload "mln:tools/bench/workload"

// A benchmark of `path` whose camera has the zoom of its frame's index, and
// whose snapshot is `manifest`'s. Free it with `benchmark_destroy`.
bench :: proc(path: mln_bench_workload.Path, frames: Maybe(int), manifest: ^mln_bench_workload.Manifest) -> Benchmark {
	return {
		path = path,
		snapshot = {manifest = manifest, allocator = context.allocator},
		camera = support.closure_create(struct{}{}, proc(env: rawptr, frame: int) -> mln_engine.Camera_Options {
			return {zoom = f64(frame)}
		}),
		frames = frames,
		intervals = make([dynamic]time.Duration),
	}
}

// The index of the path's frame that `benchmark` demands with `token`.
next_frame :: proc(benchmark: ^Benchmark, token: u64) -> Maybe(int) {
	if camera, ok := benchmark_next_camera(benchmark, token); ok {
		return int(camera.zoom.?)
	}
	return nil
}

at_ms :: proc(ms: int) -> time.Tick {
	return time.Tick{i64(time.Second) + i64(ms) * i64(time.Millisecond)}
}

@(test)
port__benchmark__the_timing_begins_after_a_settled_frame_of_the_paths_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	benchmark := bench(.Street, 3, nil)
	defer benchmark_destroy(&benchmark)
	testing.expect_value(t, next_frame(&benchmark, 1), nil)
	testing.expect(t, !benchmark_rendered(&benchmark, 1, at_ms(0), false, false))
	testing.expect_value(t, next_frame(&benchmark, 2), nil)
	testing.expect(t, !benchmark_rendered(&benchmark, 2, at_ms(10), true, true))
	testing.expect_value(t, next_frame(&benchmark, 3), nil)
	testing.expect(t, !benchmark_rendered(&benchmark, 3, at_ms(20), true, false))

	testing.expect_value(t, next_frame(&benchmark, 4), 0)
	testing.expect_value(t, next_frame(&benchmark, 5), 1)
	// Frames of earlier demands, and of others than the host's, aren't timed.
	testing.expect(t, !benchmark_rendered(&benchmark, 3, at_ms(30), true, false))
	testing.expect(t, !benchmark_rendered(&benchmark, mln_engine.Demand_Origin_Paced{}, at_ms(30), true, false))
	testing.expect_value(t, benchmark.last, nil)
	// The first timed frame begins the first interval.
	testing.expect(t, !benchmark_rendered(&benchmark, 4, at_ms(40), false, false))
	testing.expect(t, !benchmark_rendered(&benchmark, 5, at_ms(47), false, true))
	testing.expect(t, !benchmark_rendered(&benchmark, 6, at_ms(60), false, false))
	testing.expect(t, benchmark_rendered(&benchmark, 7, at_ms(61), true, false))
	testing.expect_value(t, len(benchmark.intervals), 3)
	testing.expect_value(t, benchmark.intervals[0], 7 * time.Millisecond)
	testing.expect_value(t, benchmark.intervals[1], 13 * time.Millisecond)
	testing.expect_value(t, benchmark.intervals[2], 1 * time.Millisecond)
	testing.expect_value(t, benchmark.incomplete, 2)
}

@(test)
port__benchmark__without_laps_the_benchmark_never_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	benchmark := bench(.Street, nil, nil)
	defer benchmark_destroy(&benchmark)
	benchmark.measuring = true
	for i in 0 ..< 3 * mln_bench_workload.FRAMES {
		token := u64(i + 1)
		testing.expect_value(t, next_frame(&benchmark, token), i % mln_bench_workload.FRAMES)
		testing.expect(t, !benchmark_rendered(&benchmark, token, at_ms(i), true, false))
	}
}

@(test)
port__benchmark__the_globes_path_turns_back_every_other_lap :: proc(t: ^testing.T) {
	testkit.begin(t)
	FRAMES :: mln_bench_workload.FRAMES
	benchmark := bench(.Globe, nil, nil)
	defer benchmark_destroy(&benchmark)
	benchmark.measuring = true
	for i in 0 ..< 3 * FRAMES {
		expected := i % FRAMES if (i / FRAMES) % 2 == 0 else FRAMES - i % FRAMES
		testing.expect_value(t, next_frame(&benchmark, 7), expected)
	}
}

@(test)
port__benchmark__the_summary_has_the_percentiles_of_the_intervals :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest := mln_bench_workload.Manifest {
		snapshot = "2026-01-02",
	}
	benchmark := bench(.Globe, nil, &manifest)
	defer benchmark_destroy(&benchmark)
	{
		summary := benchmark_summary(&benchmark, "800x600", context.temp_allocator)
		testing.expect(
			t,
			strings.has_suffix(
				summary,
				", 800x600\n  no frames timed: the map never finished loading the path's start",
			),
			summary,
		)
	}
	for ms in ([]int{3, 10, 1, 7, 5, 9, 2, 8, 6, 4}) {
		append(&benchmark.intervals, time.Duration(ms) * time.Millisecond)
	}
	benchmark.incomplete = 3
	lines := strings.split(
		benchmark_summary(&benchmark, "800x600", context.temp_allocator),
		"\n",
		context.temp_allocator,
	)
	if !testing.expect_value(t, len(lines), 4) {
		return
	}
	testing.expect_value(
		t,
		lines[0],
		"benchmark: globe path, 10 frames timed (0.1 laps of 120), fixture snapshot 2026-01-02",
	)
	testing.expect(t, strings.has_prefix(lines[1], "  on "), lines[1])
	testing.expect_value(
		t,
		lines[2],
		"  time between frames: mean 5.50 ms (182 fps), p50 5.00 ms, p90 9.00 ms, p99 10.00 ms, max 10.00 ms",
	)
	testing.expect_value(t, lines[3], "  frames that showed something not yet loaded: 3")
}
