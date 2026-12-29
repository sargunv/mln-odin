#+test
package mln_engine

// The map's tests, and the helpers they share.

import "core:fmt"
import "core:time"

// A pool for a test's map. Returns memory from `allocator`; free it with
// `pool_destroy`.
@(private, require_results)
map_tests_pool :: proc(allocator := context.allocator) -> Pool {
	return pool_make(4, allocator)
}

// A test's map over `file_source`, with the test registry's types, its
// clock held (`map_tests_hold_clock`). The map keeps the only handle to its
// pool, a `map_tests_pool`.
//
// Takes ownership of `file_source` (a strong reference) and of `options`, whose
// strings come from `allocator`. Returns memory from `allocator`; free it with
// `map_destroy`.
@(private, require_results)
test_map :: proc(file_source: ^File_Source, options: Map_Options, allocator := context.allocator) -> Map {
	registry_ := registry()
	pool_ := map_tests_pool(allocator)
	map_, err := map_with_file_source(file_source, options, registry_, &pool_, allocator)
	pool_destroy(&pool_)
	fmt.assertf(err == nil, "map: %v", err)
	map_tests_hold_clock(&map_)
	return map_
}

// Holds `map_`'s clock: its animations, fades and scheduled changes
// move only when the test moves the clock (`set_time`), however slowly
// the test runs. A test of how the map follows the system's clock and its
// host's frame times lets go of it with `transform_frame_clock_hold(&clock, nil)`
// on the handle `map_frame_clock` returns.
@(private)
map_tests_hold_clock :: proc(map_: ^Map) {
	clock := map_frame_clock(map_)
	defer transform_frame_clock_destroy(&clock)
	hold_clock(&clock)
}

// Moves `map_`'s held clock to `time_`, and updates the map for a frame at
// that time if an animation runs, as a host's frame at `time_` would.
@(private)
set_time :: proc(map_: ^Map, time_: time.Tick) {
	clock := map_frame_clock(map_)
	transform_frame_clock_hold(&clock, time_)
	transform_frame_clock_destroy(&clock)
	map_sample_frame(map_)
}
