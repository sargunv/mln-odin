package mln_tools_bench

import mln_engine "mln:engine"
// feature: bench
@(require) import "mln:support"

// The map's disk cache, as an application has one: the database file
// source, in memory, which a scenario waits for after each request so that
// its answers come at the same step on every run.

when mln_engine.HAS_CACHE_DATABASE && (ODIN_TEST || mln_engine.FEATURE_BENCH) {
	// A database file source in memory. It runs on a thread of its own, as an
	// application's does, and each load and store returns once the database has
	// done it, its answer's callbacks included, which run on its thread: how
	// much work waits for the database's thread when it wakes then never
	// changes what it does.
	//
	// `&self.cache` is the engine's `Cache` of it,
	// `(^mln_engine.File_Source)(&self.cache)` its file source, and both share
	// the one reference count. Crosses threads.
	@(private)
	Disk_Cache :: struct {
		using arc: support.Arc,
		cache:     mln_engine.Cache,
		database:  ^mln_engine.Database_File_Source, // Strong.
	}

	// An empty cache.
	//
	// Returns a strong reference to memory from `allocator`, which the
	// database's thread also uses; release it with `support.arc_release`.
	@(private, require_results)
	disk_cache_create :: proc(allocator := context.allocator) -> ^Disk_Cache {
		self := support.arc_create(
			Disk_Cache{database = mln_engine.database_file_source_create(":memory:", allocator)},
			disk_cache_destroy,
			allocator,
		)
		self.cache = {
			owner  = &self.arc,
			vtable = &disk_cache_vtable,
		}
		return self
	}

	@(private = "file")
	disk_cache_destroy :: proc(self: ^Disk_Cache) {
		support.arc_release(self.database)
	}

	@(private = "file", rodata)
	disk_cache_vtable := mln_engine.Cache_VTable {
		file_source = {
			load = disk_cache_load,
			can_request = disk_cache_can_request,
			supports_cache_only = disk_cache_supports_cache_only,
		},
		put = disk_cache_put,
	}

	// `File_Source_VTable.load` of a `Disk_Cache`. Takes ownership of
	// `responder`.
	@(private = "file")
	disk_cache_load :: proc(
		file_source: ^mln_engine.File_Source,
		resource: ^mln_engine.Resource,
		responder: mln_engine.Responder,
	) {
		self := container_of((^mln_engine.Cache)(file_source), Disk_Cache, "cache")
		mln_engine.file_source_load((^mln_engine.File_Source)(&self.database.cache), resource, responder)
		mln_engine.database_file_source_flush(self.database)
	}

	// `File_Source_VTable.can_request` of a `Disk_Cache`.
	@(private = "file")
	disk_cache_can_request :: proc(file_source: ^mln_engine.File_Source, resource: ^mln_engine.Resource) -> bool {
		self := container_of((^mln_engine.Cache)(file_source), Disk_Cache, "cache")
		return mln_engine.file_source_can_request((^mln_engine.File_Source)(&self.database.cache), resource)
	}

	// `File_Source_VTable.supports_cache_only` of a `Disk_Cache`.
	@(private = "file")
	disk_cache_supports_cache_only :: proc(file_source: ^mln_engine.File_Source) -> bool {
		self := container_of((^mln_engine.Cache)(file_source), Disk_Cache, "cache")
		return mln_engine.file_source_supports_cache_only((^mln_engine.File_Source)(&self.database.cache))
	}

	// `Cache_VTable.put` of a `Disk_Cache`.
	@(private = "file")
	disk_cache_put :: proc(cache: ^mln_engine.Cache, resource: ^mln_engine.Resource, response: ^mln_engine.Response) {
		self := container_of(cache, Disk_Cache, "cache")
		mln_engine.cache_put(&self.database.cache, resource, response)
		mln_engine.database_file_source_flush(self.database)
	}
}
