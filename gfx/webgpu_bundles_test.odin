#+test
#+private file
package mln_gfx

import "core:slice"
import "core:testing"
import "mln:support/testkit"

Cache :: Webgpu_Bundle_Cache(u8, int)
Formats :: Webgpu_Bundle_Formats(u8)

RGBA8 :: Formats {
	color = 1,
}

// A run of two draws with `pipeline`, whose indices start at `first_index`.
run :: proc(pipeline: Pipeline_Id, first_index: u32) -> [2]Webgpu_Bundle_Draw {
	draw := Webgpu_Bundle_Draw {
		pipeline       = pipeline,
		first_index    = first_index,
		index_count    = 3,
		instance_count = 1,
	}
	next := draw
	next.global_index = 1
	return {draw, next}
}

// The dropped bundles, in the order they went. Used by one test at a time: a
// test's thread has its own.
@(thread_local)
dropped: [dynamic]int

cache_make :: proc() -> Cache {
	dropped = make([dynamic]int, context.temp_allocator)
	return webgpu_bundle_cache_make(u8, int, proc(bundle: ^int) {append(&dropped, bundle^)})
}

// Looks a run up as a frame does, recording `bundle` where it is promoted.
frame :: proc(cache: ^Cache, draws: []Webgpu_Bundle_Draw, bundle: int, formats := RGBA8) -> Webgpu_Bundle_Lookup {
	lookup, cached, hash := webgpu_bundle_cache_lookup(cache, formats, draws)
	#partial switch lookup {
	case .Hit:
		assert(cached^ == bundle)
	case .Promote:
		assert(webgpu_bundle_cache_insert(cache, hash, formats, draws, bundle)^ == bundle)
	}
	return lookup
}

@(test)
port__webgpu__bundles__a_run_is_recorded_once_it_repeats :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := cache_make()
	defer webgpu_bundle_cache_destroy(&cache)
	draws := run({slot = {idx = 1, gen = 1}, map_ = 1}, 0)
	other := run({slot = {idx = 1, gen = 1}, map_ = 1}, 6)
	testing.expect_value(t, frame(&cache, draws[:], 7), Webgpu_Bundle_Lookup.First_Sight)
	testing.expect_value(t, frame(&cache, draws[:], 7), Webgpu_Bundle_Lookup.Promote)
	testing.expect_value(t, frame(&cache, draws[:], 7), Webgpu_Bundle_Lookup.Hit)
	// Other draws, fewer of them and other formats are other runs.
	testing.expect_value(t, frame(&cache, other[:], 8), Webgpu_Bundle_Lookup.First_Sight)
	testing.expect_value(t, frame(&cache, draws[:1], 8), Webgpu_Bundle_Lookup.First_Sight)
	depth := Formats{RGBA8.color, u8(2)}
	testing.expect_value(t, frame(&cache, draws[:], 8, depth), Webgpu_Bundle_Lookup.First_Sight)
	testing.expect_value(t, cache.live, 1)

	webgpu_bundle_cache_clear(&cache)
	testing.expect(t, slice.equal(dropped[:], []int{7}))
	testing.expect_value(t, frame(&cache, draws[:], 7), Webgpu_Bundle_Lookup.First_Sight)
}

@(test)
port__webgpu__bundles__destroying_what_a_bundle_draws_with_drops_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := cache_make()
	defer webgpu_bundle_cache_destroy(&cache)
	shared := Pipeline_Id {
		slot = {idx = 1, gen = 1},
		map_ = 1,
	}
	own := Pipeline_Id {
		slot = {idx = 2, gen = 1},
		map_ = 1,
	}
	first, second, third := run(shared, 0), run(shared, 6), run(own, 0)
	for _ in 0 ..< 2 {
		frame(&cache, first[:], 1)
		frame(&cache, second[:], 2)
		frame(&cache, third[:], 3)
	}
	testing.expect_value(t, cache.live, 3)
	webgpu_bundle_cache_evict_resource(&cache, Texture_Id(shared))
	testing.expect_value(t, len(dropped), 0)
	webgpu_bundle_cache_evict_resource(&cache, shared)
	slice.sort(dropped[:])
	testing.expect(t, slice.equal(dropped[:], []int{1, 2}))
	testing.expect_value(t, frame(&cache, third[:], 3), Webgpu_Bundle_Lookup.Hit)
	// The run has repeated, so the next bundle needs no second sight.
	testing.expect_value(t, frame(&cache, first[:], 4), Webgpu_Bundle_Lookup.Promote)
}

@(test)
port__webgpu__bundles__the_least_recently_used_bundle_goes_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := cache_make()
	defer webgpu_bundle_cache_destroy(&cache)
	pipeline := Pipeline_Id {
		slot = {idx = 1, gen = 1},
		map_ = 1,
	}
	oldest := run(pipeline, 0)
	for i in 0 ..< 256 {
		draws := run(pipeline, u32(i))
		frame(&cache, draws[:], i)
		frame(&cache, draws[:], i)
	}
	testing.expect_value(t, frame(&cache, oldest[:], 0), Webgpu_Bundle_Lookup.Hit)
	draws := run(pipeline, 1000)
	frame(&cache, draws[:], 1000)
	frame(&cache, draws[:], 1000)
	testing.expect(t, slice.equal(dropped[:], []int{1}))
	testing.expect_value(t, cache.live, 256)
	testing.expect_value(t, frame(&cache, oldest[:], 0), Webgpu_Bundle_Lookup.Hit)
}
