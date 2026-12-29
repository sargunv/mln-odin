package mln_engine

import "core:strings"

// Where a `Loader` keeps its cache and finds its assets.
//
// It holds no allocator: `RESOURCE_OPTIONS_DEFAULT` owns nothing, and
// `resource_options_clone`'s copy is freed with `resource_options_destroy`.
Resource_Options :: struct {
	// The path of the database that caches resources. The default,
	// `":memory:"`, keeps the cache in memory.
	cache_path: string,
	// The directory that `asset://` URLs load from.
	asset_path: string,
}

// Copies the strings. Returns memory from `allocator`; free it with
// `resource_options_destroy`.
@(require_results)
resource_options_clone :: proc(self: ^Resource_Options, allocator := context.allocator) -> Resource_Options {
	return {
		cache_path = strings.clone(self.cache_path, allocator),
		asset_path = strings.clone(self.asset_path, allocator),
	}
}

// The strings came from `allocator`. Not for `RESOURCE_OPTIONS_DEFAULT`'s
// value, whose strings are constants.
resource_options_destroy :: proc(self: ^Resource_Options, allocator := context.allocator) {
	delete(self.cache_path, allocator)
	delete(self.asset_path, allocator)
	self^ = {}
}

@(require_results)
resource_options_equal :: proc(a, b: ^Resource_Options) -> bool {
	return a.cache_path == b.cache_path && a.asset_path == b.asset_path
}

// A cache in memory, and assets from the working directory. Its strings are
// constants: it owns nothing.
RESOURCE_OPTIONS_DEFAULT :: Resource_Options {
	cache_path = ":memory:",
	asset_path = ".",
}
