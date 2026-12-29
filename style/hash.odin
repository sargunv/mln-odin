package mln_style

import "core:hash/xxhash"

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
	// XXH3 doesn't take a nil slice.
	return xxhash.XXH3_64(bytes_) if len(bytes_) > 0 else 0
}
