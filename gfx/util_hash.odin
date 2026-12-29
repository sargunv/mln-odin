package mln_gfx

// The combination of hashes that the cache keys of gfx and the backends use
// (pipelines, shader names). No value needs to stay the same between builds.

// Combines an already-hashed `v` into `seed`, as boost does.
hash_combine :: proc(seed: ^u64, v: u64) {
	seed^ ~= v + 0x9e37_79b9 + (seed^ << 6) + (seed^ >> 2) // The sum wraps.
}

// Folds `hash_combine` over `values`, from seed 0.
@(require_results)
hash_ :: proc(values: []u64) -> u64 {
	seed: u64 = 0
	for v in values {
		hash_combine(&seed, v)
	}
	return seed
}

// The hasher of the maps of gfx and the backends: a marker without a value,
// since a `map` hashes its keys with the runtime's hasher.
Random_State :: struct {}
