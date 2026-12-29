package mln_tools_bench

// One scenario per thing a user waits for or feels, on a whole map over the
// fixtures.
//
// What a map needs of the engine's `bench` files is there only in the builds
// that `MLN_BENCH` turns it on in, which `mln-bench` always is (`check_build`),
// while the registry (scenarios.odin) lists every scenario in every build. So a
// scenario's `run` proc stands outside `when`, and its body is what the
// condition guards; the helpers whose signatures name such an item are guarded
// as a whole.

import "core:fmt"

import mln_engine "mln:engine"
import mln_style "mln:style"
import mln_bench_workload "mln:tools/bench/workload"

// A camera at `zoom` over the center of the street tiles.
@(private, require_results)
street_center :: proc(fixtures: ^Fixtures, zoom: f64) -> mln_engine.Camera_Options {
	return {center = mln_bench_workload.snapshot_area_center(fixtures, .Street), zoom = zoom}
}

// Gives `value`, or for an error of a proc of the snapshot ends the scenario,
// which fails it.
@(private, require_results)
macro_value :: proc(value: $T, err: Maybe(string), loc := #caller_location) -> T {
	if message, failed := err.?; failed {
		panic(message, loc)
	}
	return value
}

// The point, or the end of the scenario with `message` for one that isn't on
// the globe.
@(private, require_results)
macro_lat_lng :: proc(latitude, longitude: f64, message: string, loc := #caller_location) -> mln_style.Lat_Lng {
	point, err := mln_style.lat_lng_make(latitude, longitude)
	if err != nil {
		fmt.panicf("%s: %s", message, err.message, loc = loc)
	}
	return point
}

when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// Records the GPU that `frontend` draws on as the bench's.
	@(private)
	macro_record_gpu :: proc(bench: ^Bench, frontend: ^Frontend) {
		gpu := frontend_gpu(frontend, bench.allocator)
		if previous, ok := &bench.gpu.?; ok {
			gpu_destroy(previous, bench.allocator)
		}
		bench.gpu = gpu
	}
}
