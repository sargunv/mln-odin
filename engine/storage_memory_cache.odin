package mln_engine

// feature: memory-cache
@(require) import "base:runtime"
import "core:strings"
// feature: memory-cache
@(require) import "core:sync"
import "mln:support"

// An in-memory ambient cache for native builds without SQLite. It follows the
// rules of the SQLite ambient cache (storage_offline_database_resources.odin),
// but has no offline regions.
//
// What the cache keeps (`Cache_Key`, `Entry` and `Store`) is outside the `when`
// below: the compiler rejects a file-private declaration inside one whose name
// another file declares for the package, as `Entry` and `Store` are.

// Bytes counted per entry on top of its data, key and etag.
@(private)
ENTRY_OVERHEAD :: u64(128)

// Cache key for the in-memory cache: tiles by their `Resource_Tile_Key`,
// other resources by URL plus optional byte range.
//
// It holds no allocator, as it compares and hashes as a map key does (`Lru`):
// `cache_key_destroy` takes it.
@(private = "file")
Cache_Key :: union #no_nil {
	Cache_Key_Tile,
	// The URL of another resource, with its byte range.
	string, // Owned.
}

@(private = "file")
Cache_Key_Tile :: struct {
	url_template: string, // Owned.
	pixel_ratio:  u8,
	z:            u8,
	x:            u32,
	y:            u32,
	format:       Tile_Format,
}

// The string came from `allocator`.
@(private)
cache_key_destroy :: proc(self: ^Cache_Key, allocator := context.allocator) {
	switch key in self {
	case Cache_Key_Tile:
		delete(key.url_template, allocator)
	case string:
		delete(key, allocator)
	}
	self^ = {}
}

@(private, require_results)
cache_key_size :: proc(self: ^Cache_Key) -> u64 {
	switch key in self {
	case Cache_Key_Tile:
		return u64(len(key.url_template))
	case string:
		return u64(len(key))
	}
	return 0
}

// A cached response stored inside `Memory_Cache`. Free it with
// `entry_destroy`.
@(private = "file")
Entry :: struct {
	data:     Data, // Strong; nil for none.
	etag:     Maybe(string), // Owned.
	modified: Maybe(Timestamp),
	caching:  Caching,
}

// The etag came from `allocator`.
@(private = "file")
entry_destroy :: proc(self: ^Entry, allocator := context.allocator) {
	support.arc_release(self.data)
	if etag, ok := self.etag.?; ok {
		delete(etag, allocator)
	}
	self^ = {}
}

// Shares the data. Returns memory from `allocator`; free it with
// `response_destroy`.
@(private = "file", require_results)
entry_response :: proc(self: ^Entry, allocator := context.allocator) -> Response {
	response := response_no_content(allocator)
	if self.data != nil {
		response.body = Response_Body_Data(support.arc_clone(self.data))
	}
	if etag, ok := self.etag.?; ok {
		response.etag = strings.clone(etag, allocator)
	}
	response.modified = self.modified
	response.caching = self.caching
	return response
}

@(private = "file", require_results)
entry_size :: proc(self: ^Entry, key: ^Cache_Key) -> u64 {
	etag, _ := self.etag.?
	return(
		(u64(len(self.data.bytes)) if self.data != nil else 0) +
		cache_key_size(key) +
		u64(len(etag)) +
		ENTRY_OVERHEAD \
	)
}

// The keys and entries come from the cache's allocator, `lru.allocator`.
@(private = "file")
Store :: struct {
	lru: Lru(Cache_Key, Entry), // Owned.
}

@(private = "file")
store_destroy :: proc(self: ^Store) {
	lru_destroy(&self.lru)
}

// The copy stored for `key`; `ok` is false when there is none. Returns memory
// from `allocator`; free it with `response_destroy`.
@(private = "file")
store_get :: proc(self: ^Store, key: ^Cache_Key, allocator := context.allocator) -> (response: Response, ok: bool) {
	entry := lru_get(&self.lru, key^)
	if entry == nil {
		return {}, false
	}
	return entry_response(entry, allocator), true
}

when FEATURE_MEMORY_CACHE {
	// The key that `resource` is stored under. Returns memory from `allocator`;
	// free it with `cache_key_destroy`.
	@(private, require_results)
	cache_key_of :: proc(resource: ^Resource, allocator := context.allocator) -> Cache_Key {
		if tile, ok := resource_tile_key(resource); ok {
			return Cache_Key_Tile {
				url_template = strings.clone(tile.template, allocator),
				pixel_ratio = tile.pixel_ratio,
				z = tile.z,
				x = tile.x,
				y = tile.y,
				format = tile.format,
			}
		}
		return resource_url(resource, allocator)
	}

	// Takes ownership of `key`, which came from the store's allocator.
	@(private = "file")
	store_put :: proc(self: ^Store, key: Cache_Key, response: ^Response) {
		key := key
		allocator := self.lru.allocator
		// A 304 refreshes the caching rules and updated validators of an
		// existing entry without overwriting its stored bytes.
		if response_is_not_modified(response) {
			if entry := lru_get(&self.lru, key); entry != nil {
				entry.caching = response.caching
				if response.modified != nil {
					entry.modified = response.modified
				}
				if etag, ok := response.etag.?; ok {
					if previous, had := entry.etag.?; had {
						delete(previous, allocator)
					}
					entry.etag = strings.clone(etag, allocator)
				}
			}
			cache_key_destroy(&key, allocator)
			return
		}
		entry := Entry {
			data     = support.arc_clone(response_data(response)),
			modified = response.modified,
			caching  = response.caching,
		}
		if etag, ok := response.etag.?; ok {
			entry.etag = strings.clone(etag, allocator)
		}
		size := entry_size(&entry, &key)
		lru_try_insert(&self.lru, key, entry, size)
	}

	// Each lookup shares it with the cache. Crosses threads.
	@(private = "file")
	Memory_Cache_Store :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		store:     Store, // guarded by mutex. Owned.
	}

	// In-memory ambient cache for native builds without SQLite.
	//
	// Stores network responses up to a byte limit, counted uncompressed, and
	// evicts the least recently used entries when full. Lookups run in order on
	// a serial task group of the pool. Unlike the SQLite cache, it has no file
	// and no offline regions.
	//
	// Always shared, as `memory_cache_create` returns it. `&cache.cache` and
	// `(^File_Source)(&cache.cache)` are the same object as a cache and as a
	// file source, with the same reference count. Crosses threads.
	Memory_Cache :: struct {
		using arc: support.Arc,
		cache:     Cache,
		store:     ^Memory_Cache_Store, // Strong.
		answers:   Task_Group, // Owned.
	}

	// An empty cache limited to `DEFAULT_MAX_CACHE_SIZE` bytes, answering
	// lookups on `pool`.
	//
	// Returns a strong reference to memory from `allocator`, which its lookups
	// also use, on the pool's threads; release it with `support.arc_release`.
	@(require_results)
	memory_cache_create :: proc(pool: ^Pool, allocator := context.allocator) -> ^Memory_Cache {
		store := Store {
			lru = lru_with_budget(
				Cache_Key,
				Entry,
				DEFAULT_MAX_CACHE_SIZE,
				proc(key: ^Cache_Key) {cache_key_destroy(key)},
				proc(entry: ^Entry) {entry_destroy(entry)},
				allocator,
			),
		}
		self := support.arc_create(
			Memory_Cache {
				store = support.arc_create(
					Memory_Cache_Store{store = store},
					proc(self: ^Memory_Cache_Store) {store_destroy(&self.store)},
					allocator,
				),
				answers = task_group_serial(pool, allocator),
			},
			memory_cache_destroy,
			allocator,
		)
		self.cache = {
			owner  = &self.arc,
			vtable = &memory_cache_vtable,
		}
		return self
	}

	// The lookups still queued keep the store.
	memory_cache_destroy :: proc(self: ^Memory_Cache) {
		support.arc_release(self.store)
		task_group_destroy(&self.answers)
	}

	// Sets the byte limit and evicts down to it. 0 disables the cache.
	memory_cache_set_maximum_ambient_cache_size :: proc(self: ^Memory_Cache, size: u64) {
		sync.guard(&self.store.mutex)
		lru_set_budget(&self.store.store.lru, size)
	}

	// Marks every entry stale, so it is revalidated on next use.
	memory_cache_invalidate_ambient_cache :: proc(self: ^Memory_Cache) {
		now_ := now()
		sync.guard(&self.store.mutex)
		entries := lru_values(&self.store.store.lru)
		for entry in lru_values_next(&entries) {
			expires, ok := entry.caching.expires.?
			entry.caching.expires = min(expires, now_) if ok else now_
		}
	}

	// Removes every entry.
	memory_cache_clear_ambient_cache :: proc(self: ^Memory_Cache) {
		sync.guard(&self.store.mutex)
		lru_clear(&self.store.store.lru)
	}

	@(private = "file", rodata)
	memory_cache_vtable := Cache_VTable {
		file_source = {load = memory_cache_load, can_request = memory_cache_can_request},
		put = memory_cache_put,
	}

	// `Cache_VTable.put` of a `Memory_Cache`.
	@(private = "file")
	memory_cache_put :: proc(cache: ^Cache, resource: ^Resource, response: ^Response) {
		if !is_storable(resource, response) {
			return
		}
		self := container_of(cache, Memory_Cache, "cache")
		sync.guard(&self.store.mutex)
		store := &self.store.store
		if store.lru.budget != 0 {
			store_put(store, cache_key_of(resource, store.lru.allocator), response)
		}
	}

	// `File_Source_VTable.load` of a `Memory_Cache`: answers with the cached
	// response, fresh or stale; the loader decides from its caching rules. A
	// miss answers `.Not_Found`. Takes ownership of `responder`.
	@(private = "file")
	memory_cache_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
		self := container_of((^Cache)(file_source), Memory_Cache, "cache")
		allocator := self.arc.allocator
		Captures :: struct {
			store:     ^Memory_Cache_Store, // Strong.
			resource:  Resource, // Owned.
			responder: Responder, // Owned.
			allocator: runtime.Allocator,
		}
		captures := Captures{support.arc_clone(self.store), resource_clone(resource, allocator), responder, allocator}
		task_group_spawn(
			&self.answers,
			support.job_make(
				captures,
				proc(captures: ^Captures) {
					if responder_is_cancelled(&captures.responder) {
						return
					}
					copy_: Response
					ok: bool
					if captures.resource.storage_policy != .Volatile {
						sync.guard(&captures.store.mutex)
						store := &captures.store.store
						if store.lru.budget != 0 {
							key := cache_key_of(&captures.resource, context.temp_allocator)
							copy_, ok = store_get(store, &key, captures.allocator)
						}
					}
					if !ok {
						copy_ = response_not_found("Not found in the ambient cache", captures.allocator)
					}
					// Send without holding the lock: the callback may `put` into
					// this cache.
					responder_send(&captures.responder, copy_)
				},
				proc(captures: ^Captures) {
					support.arc_release(captures.store)
					resource_destroy(&captures.resource)
					responder_destroy(&captures.responder)
				},
				allocator,
			),
		)
	}

	// `File_Source_VTable.can_request` of a `Memory_Cache`.
	@(private = "file")
	memory_cache_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
		return can_cache(resource)
	}
}
