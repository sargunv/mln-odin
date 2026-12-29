package mln_style

import "mln:support"

// The keys of the maps and sets include layer IDs, source IDs and feature
// properties from styles and tiles off the network, so the hashing has to
// resist keys crafted to collide. They are `map[K]V`, whose hashing the runtime
// seeds by the address of the map's memory.

// The hasher of the maps and sets. It holds nothing: they use the runtime's
// own.
Random_State :: struct {}

// Whether this is a build for the benchmarks, whose hashing takes a fixed seed.
SEED_IS_FIXED :: MLN_BENCH_FIXED_HASH

// A hash of `bytes_` that is the same for the same bytes throughout the
// process, to tell whether data changed without keeping a copy of it.
@(require_results)
hash_bytes :: proc(bytes_: []u8) -> u64 {
	h := support.hasher_make()
	support.hasher_write_u64(&h, u64(len(bytes_)))
	support.hasher_write_bytes(&h, bytes_)
	return support.hasher_finish(&h)
}
