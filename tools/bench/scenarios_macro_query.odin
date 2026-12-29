package mln_tools_bench

// Queries for the features a loaded map drew, as an application asks for
// what lies under the pointer or in an area of the screen. Each scenario
// loads Liberty over Union Square, among downtown San Francisco's dense
// labels, and measures only the queries.

// feature: bench
@(require) import "base:runtime"

import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"

@(private, rodata)
query_scenarios := [?]Scenario {
	{
		name = "macro/query/point",
		kind = .Macro,
		question = "What does finding the features drawn under the pointer cost, on a city's map dense with labels?",
		run = point,
	},
	{
		name = "macro/query/view",
		kind = .Macro,
		question = "What does finding every feature drawn in the view cost, on a city's map dense with labels?",
		run = view,
	},
}

// The question: what does a query at one point of the screen cost, as an
// application makes to show what the pointer hovers or a tap picks? One
// measured unit is one query, at each of 120 points spread over the view:
// finding the symbols drawn there and the other features whose geometry
// covers it, from every layer, and building their features. It also
// reports the features the queries found.
@(private = "file")
point :: proc(bench: ^Bench) {
	QUERIES :: 120

	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		map_ := open(bench)
		defer headless_map_destroy(&map_)
		random := Random(1)
		features := 0
		for _ in 0 ..< QUERIES {
			x := random_range(&random, 0.0, f64(mln_bench_workload.VIEW.width))
			y := random_range(&random, 0.0, f64(mln_bench_workload.VIEW.height))
			features += measure_query(bench, &map_, [2]f64{x, y})
		}
		bench_per_part(bench, "query")
		bench_count(bench, "features", u64(features))
	}
}

// The question: what does a query of the whole view cost, as an
// application makes to list what the map shows, such as the places in
// view? It finds every feature drawn in the view, symbols and the rest,
// so it shows how a query's cost grows with what it finds. One query is
// measured; it also reports the features it found.
@(private = "file")
view :: proc(bench: ^Bench) {
	when ODIN_TEST || mln_engine.FEATURE_BENCH {
		map_ := open(bench)
		defer headless_map_destroy(&map_)
		geometry := mln_engine.Rendered_Query_Geometry_Box {
			min = {0.0, 0.0},
			max = {f64(mln_bench_workload.VIEW.width), f64(mln_bench_workload.VIEW.height)},
		}
		features := measure_query(bench, &map_, geometry)
		bench_count(bench, "features", u64(features))
	}
}

when ODIN_TEST || mln_engine.FEATURE_BENCH {
	// Liberty over the street tiles at Union Square, zoom 16, loaded and
	// drawn with nothing left to load or fade. Writes the frame the queries
	// read as the image.
	//
	// Returns memory from `allocator`; free it with `headless_map_destroy`.
	@(private = "file", require_results)
	open :: proc(bench: ^Bench, allocator := context.allocator) -> Headless_Map {
		// No query draws.
		leave_gpu_untimed()
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		camera := mln_engine.Camera_Options {
			center = macro_lat_lng(37.7880, -122.4075, "Union Square"),
			zoom   = 16.0,
		}
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		defer delete(style)
		map_ := headless_map_open(bench, &fixtures, mln_bench_workload.VIEW, .Continuous, style, &camera, allocator)
		headless_map_settle(&map_)
		if path, ok := bench.image.?; ok {
			headless_map_save_image(&map_, path)
		}
		return map_
	}

	// How many features one measured query of `geometry` found.
	@(private = "file")
	measure_query :: proc(bench: ^Bench, map_: ^Headless_Map, geometry: mln_engine.Rendered_Query_Geometry) -> int {
		Env :: struct {
			map_:     ^Headless_Map, // Borrowed: valid for the call.
			geometry: mln_engine.Rendered_Query_Geometry, // Owns nothing: a point or a box.
		}
		env := Env {
			map_     = map_,
			geometry = geometry,
		}
		return bench_measure(
			bench,
			proc(env: ^Env) -> int {
				// What the query leaves in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				features := headless_map_query_rendered_features(env.map_, &env.geometry)
				defer {
					support.destroy_all(features[:], mln_engine.tile_feature_destroy)
					delete(features, context.allocator)
				}
				return len(features)
			},
			&env,
		)
	}
}
