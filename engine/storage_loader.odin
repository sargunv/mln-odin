package mln_engine

import "base:runtime"
import "core:strings"
import "core:sync"
import "mln:support"

// The type of `Sources.mbtiles`, which only builds with a cache database have.
when HAS_CACHE_DATABASE {
	@(private = "file")
	Sources_Mbtiles :: ^File_Source // Strong.
} else {
	@(private = "file")
	Sources_Mbtiles :: struct {}
}

// The type of `Sources.database` and `Loader_Builder.database`, which only
// builds with an ambient cache have.
when HAS_AMBIENT_CACHE {
	@(private = "file")
	Sources_Database :: ^Cache // Strong; nil for none.
} else {
	@(private = "file")
	Sources_Database :: struct {}
}

// The file sources a `Loader` picks from. Free it with `sources_destroy`.
//
// Held by value, its `arc` is zero. Crosses threads.
@(private = "file")
Sources :: struct {
	using arc: support.Arc,
	asset:     ^File_Source, // Strong.
	local:     ^File_Source, // Strong.
	mbtiles:   Sources_Mbtiles,
	pmtiles:   ^File_Source, // Strong; nil for none.
	database:  Sources_Database,
	network:   ^File_Source, // Strong; nil for none.
}

// The copy shares each file source, and its `arc` is zero; free it with
// `sources_destroy`.
@(private = "file", require_results)
sources_clone :: proc(self: ^Sources) -> Sources {
	copied := Sources {
		asset   = file_source_retain(self.asset),
		local   = file_source_retain(self.local),
		pmtiles = file_source_retain(self.pmtiles),
		network = file_source_retain(self.network),
	}
	when HAS_CACHE_DATABASE {
		copied.mbtiles = file_source_retain(self.mbtiles)
	}
	when HAS_AMBIENT_CACHE {
		copied.database = cache_retain(self.database)
	}
	return copied
}

@(private = "file")
sources_destroy :: proc(self: ^Sources) {
	file_source_release(self.asset)
	file_source_release(self.local)
	when HAS_CACHE_DATABASE {
		file_source_release(self.mbtiles)
	}
	file_source_release(self.pmtiles)
	when HAS_AMBIENT_CACHE {
		cache_release(self.database)
	}
	file_source_release(self.network)
}

// A request's sub-request in flight, which goes when the request is
// cancelled.
//
// The strong reference itself, shared with `support.arc_clone` and
// `support.arc_release`. Crosses threads.
@(private = "file")
Task :: ^Task_Request

@(private = "file")
Task_Request :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	request:   Maybe(Request), // guarded by mutex. Owned.
}

// Cancels the sub-request.
@(private = "file")
task_request_destroy :: proc(self: ^Task_Request) {
	if request, ok := &self.request.?; ok {
		request_destroy(request)
	}
}

// The hook of the requester's cancel, which cancels the sub-request that
// `cancelled` then holds. Takes a reference of its own to `cancelled`.
@(private = "file")
task_request_on_cancel :: proc(cancelled: Task) -> support.Job {
	return support.job_make(support.arc_clone(cancelled), proc(cancelled: ^Task) {
			task := cancelled^
			sync.mutex_lock(&task.mutex)
			taken := task.request
			task.request = nil
			sync.mutex_unlock(&task.mutex)
			if request, ok := &taken.?; ok {
				request_destroy(request)
			}
		}, proc(cancelled: ^Task) {
			support.arc_release(cancelled^)
		}, cancelled.arc.allocator)
}

// The first of the local file sources that loads `resource`, or nil.
// Borrowed: valid while `self` lives.
@(private = "file", require_results)
sources_local_for :: proc(self: ^Sources, resource: ^Resource) -> ^File_Source {
	mbtiles: ^File_Source
	when HAS_CACHE_DATABASE {
		mbtiles = self.mbtiles
	}
	for source in ([4]^File_Source{self.asset, mbtiles, self.pmtiles, self.local}) {
		if source != nil && file_source_can_request(source, resource) {
			return source
		}
	}
	return nil
}

when HAS_AMBIENT_CACHE {
	// Nil when it doesn't load `resource`. Borrowed: valid while `self` lives.
	@(private = "file", require_results)
	sources_database_for :: proc(self: ^Sources, resource: ^Resource) -> ^Cache {
		if self.database != nil && file_source_can_request((^File_Source)(self.database), resource) {
			return self.database
		}
		return nil
	}
}

// Nil when it doesn't load `resource`. Borrowed: valid while `self` lives.
@(private = "file", require_results)
sources_network_for :: proc(self: ^Sources, resource: ^Resource) -> ^File_Source {
	if self.network != nil && file_source_can_request(self.network, resource) {
		return self.network
	}
	return nil
}

// Requests `res` from the network for `resource`'s requester. When a
// cache or a withheld prior copy is involved, intercepts network answers
// with a single evolving `Prior`: stores raw responses (including
// genuine 304s with merged validators) in the cache, consumes any
// withheld body once to deliver on 304, and advances prior metadata on
// every non-error response. Returns false if no network source handles
// `resource`.
//
// Borrows `task`, which can be nil, and takes a reference of its own; takes
// ownership of `responder` on every path. `self` is shared, by
// `support.arc_create`, whose allocator the request's memory is from.
@(private = "file", require_results)
sources_request_from_network :: proc(
	self: ^Sources,
	resource: ^Resource,
	res: ^Resource,
	task: Task,
	responder: Responder,
) -> bool {
	responder := responder
	allocator := self.arc.allocator
	network := sources_network_for(self, resource)
	if network == nil {
		responder_destroy(&responder)
		return false
	}
	has_database := false
	when HAS_AMBIENT_CACHE {
		has_database = self.database != nil
	}
	res_prior, has_prior := &res.prior.?
	needs_intercept := has_database || has_prior && res_prior.withheld != nil
	if !needs_intercept {
		file_source_load(network, res, responder)
		return true
	}
	task := task
	if task != nil {
		support.arc_retain(task)
	} else {
		task = support.arc_create(Task_Request{}, task_request_destroy, allocator)
		responder_on_cancel(&responder, task_request_on_cancel(task))
	}
	defer support.arc_release(task)
	Captures :: struct {
		responder: Responder, // Owned.
		sources:   support.Weak(Sources), // Weak.
		prior:     Maybe(Prior), // Owned.
		stored:    Resource, // Owned; zero without an ambient cache.
		allocator: runtime.Allocator,
	}
	captures := Captures {
		responder = responder,
		sources   = support.arc_downgrade(self),
		allocator = allocator,
	}
	if has_prior {
		captures.prior = prior_clone(res_prior, allocator)
	}
	when HAS_AMBIENT_CACHE {
		captures.stored = resource_clone(resource, allocator)
	}
	request, network_responder := request_make(support.closure_create(captures, proc(env: rawptr, response: Response) {
				captures := (^Captures)(env)
				response := response
				if response_is_error(&response) {
					responder_send(&captures.responder, response)
					return
				}
				prior, _ := &captures.prior.?
				response = merge_not_modified_validators(prior, response, captures.allocator)
				when HAS_AMBIENT_CACHE {
					if sources := support.weak_upgrade(captures.sources); sources != nil {
						if sources.database != nil {
							cache_put(sources.database, &captures.stored, &response)
						}
						support.arc_release(sources)
					}
				}
				response = resolve_network_response(&captures.prior, response, captures.allocator)
				responder_send(&captures.responder, response)
			}, proc(captures: ^Captures) {
				responder_destroy(&captures.responder)
				support.weak_release(&captures.sources)
				if prior, ok := &captures.prior.?; ok {
					prior_destroy(prior)
				}
				resource_destroy(&captures.stored)
			}, allocator), allocator)
	sync.mutex_lock(&task.mutex)
	previous := task.request
	task.request = request
	sync.mutex_unlock(&task.mutex)
	if replaced, ok := &previous.?; ok {
		request_destroy(replaced)
	}
	file_source_load(network, res, network_responder)
	return true
}

when HAS_AMBIENT_CACHE {
	// Loads `resource` from the cache, then from the network. A usable
	// cached copy goes to the requester at once, and the network revalidates
	// it at low priority once it is stale. A copy that must revalidate first
	// waits for the network, and the requester gets it on a 304.
	//
	// Takes ownership of `responder`. `self` is shared, by
	// `support.arc_create`, whose allocator the request's memory is from.
	@(private = "file")
	sources_request_cached :: proc(self: ^Sources, database: ^Cache, resource: ^Resource, responder: Responder) {
		responder := responder
		allocator := self.arc.allocator
		task := support.arc_create(Task_Request{}, task_request_destroy, allocator)
		defer support.arc_release(task)
		responder_on_cancel(&responder, task_request_on_cancel(task))

		Captures :: struct {
			sources:       support.Weak(Sources), // Weak.
			resource_copy: Resource, // Owned.
			chain:         Task, // Strong.
			responder:     Responder, // Owned.
			allocator:     runtime.Allocator,
		}
		captures := Captures {
			support.arc_downgrade(self),
			resource_clone(resource, allocator),
			support.arc_clone(task),
			responder,
			allocator,
		}
		request, database_responder := request_make(
			support.closure_create(
				captures,
				proc(env: rawptr, response: Response) {
					captures := (^Captures)(env)
					response := response
					sources := support.weak_upgrade(captures.sources)
					if sources == nil {
						response_destroy(&response)
						return
					}
					defer support.arc_release(sources)
					res := resource_clone(&captures.resource_copy, captures.allocator)
					defer resource_destroy(&res)
					// The network's prior copy replaces the requester's.
					set_prior :: proc(res: ^Resource, prior: Prior) {
						if previous, ok := &res.prior.?; ok {
							prior_destroy(previous)
						}
						res.prior = prior
					}
					delivered: bool
					switch decision in evaluate_cached(response, now(), captures.allocator) {
					case Cache_Decision_Use_And_Revalidate:
						set_prior(&res, decision.prior)
						resource_set_priority(&res, .Low)
						responder_send(&captures.responder, decision.response)
						delivered = true
					case Cache_Decision_Withhold_And_Revalidate:
						set_prior(&res, decision.prior)
					case Cache_Decision_Miss:
					}

					if responder_is_cancelled(&captures.responder) {
						return
					}
					requested := sources_request_from_network(
						sources,
						&captures.resource_copy,
						&res,
						captures.chain,
						responder_clone(&captures.responder),
					)
					if !requested && !delivered {
						responder_send(
							&captures.responder,
							response_not_found("Not found in offline database", captures.allocator),
						)
					}
				},
				proc(captures: ^Captures) {
					support.weak_release(&captures.sources)
					resource_destroy(&captures.resource_copy)
					support.arc_release(captures.chain)
					responder_destroy(&captures.responder)
				},
				allocator,
			),
			allocator,
		)
		sync.mutex_lock(&task.mutex)
		task.request = request
		sync.mutex_unlock(&task.mutex)
		file_source_load((^File_Source)(database), resource, database_responder)
	}
}

// The resource loader: one file source over the asset, file, MBTiles and
// PMTiles file sources, and the cache database and network, if it has them.
//
// A request goes to the first local file source that loads its URL.
// Failing that, it goes to the database, and on to the network unless it's
// cache-only: the network revalidates a cached copy as its caching rules
// say, the database stores raw network responses (including 304 renewals),
// and `Loader` resolves any withheld `Prior.withheld` copy once on a 304
// before delivering to the requester. A cache-only request gets the stored
// copy whatever its freshness; its caching rules say how it may be used.
//
// Always shared, as its constructors return it. `&loader.file_source` is the
// same object, with the same reference count. Crosses threads.
Loader :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	sources:     ^Sources, // Strong.
}

// A loader for `options`: assets from its asset path, a cache database
// at its cache path (with the `sqlite-cache` feature; with only the
// `memory-cache` feature, a `Memory_Cache`, which has no path), and
// an `Online_File_Source` for the network, with a `Network_Status` of
// its own, which stays online. It reads files and archives on `pool`.
//
// Copies what it keeps of `options` and takes a handle of its own to `pool`.
// Returns a strong reference to memory from `allocator`, which its file
// sources also use, on any thread; release it with `support.arc_release`.
@(require_results)
loader_create :: proc(options: ^Resource_Options, pool: ^Pool, allocator := context.allocator) -> ^Loader {
	status := support.arc_create(network_status_make(allocator), network_status_destroy, allocator)
	network := online_file_source_create(status, allocator)
	builder_ := loader_builder(pool, allocator)
	builder_ = loader_builder_asset_path(builder_, options.asset_path)
	builder_ = loader_builder_network(builder_, &network.file_source)
	when HAS_CACHE_DATABASE {
		builder_ = loader_builder_database(builder_, &database_file_source_create(options.cache_path, allocator).cache)
	}
	when HAS_MEMORY_CACHE {
		builder_ = loader_builder_database(builder_, &memory_cache_create(pool, allocator).cache)
	}
	return loader_builder_build(builder_)
}

// A builder for a loader with neither a database nor a network, which
// reads files and archives on `pool`.
//
// Takes a handle of its own to `pool`. Returns memory from `allocator`, which
// the loader and its file sources also use, on any thread; end it with
// `loader_builder_build`, or free it with `loader_builder_destroy`.
@(require_results)
loader_builder :: proc(pool: ^Pool, allocator := context.allocator) -> Loader_Builder {
	return {asset_path = strings.clone(".", allocator), pool = pool_clone(pool), allocator = allocator}
}

loader_destroy :: proc(self: ^Loader) {
	support.arc_release(self.sources)
}

// Builds a `Loader` from the file sources it's given.
//
// A value that each setter takes and returns:
// `builder_ = loader_builder_network(builder_, network)`.
Loader_Builder :: struct {
	asset_path: string, // Owned.
	database:   Sources_Database,
	network:    ^File_Source, // Strong; nil for none.
	pool:       Pool, // Owned.
	allocator:  runtime.Allocator,
}

// For a builder that builds nothing.
loader_builder_destroy :: proc(self: ^Loader_Builder) {
	delete(self.asset_path, self.allocator)
	when HAS_AMBIENT_CACHE {
		cache_release(self.database)
	}
	file_source_release(self.network)
	pool_destroy(&self.pool)
	self^ = {}
}

// Loads `asset://` URLs from the directory `path`, rather than the
// working directory. Takes ownership of `self` and returns it; copies `path`.
@(require_results)
loader_builder_asset_path :: proc(self: Loader_Builder, path: string) -> Loader_Builder {
	self := self
	delete(self.asset_path, self.allocator)
	self.asset_path = strings.clone(path, self.allocator)
	return self
}

when HAS_AMBIENT_CACHE {
	// Caches responses in `database`, and answers cache-only requests from
	// it. Takes ownership of `self`, which it returns, and of `database`, a
	// strong reference, and releases the one it replaces.
	@(require_results)
	loader_builder_database :: proc(self: Loader_Builder, database: ^Cache) -> Loader_Builder {
		self := self
		cache_release(self.database)
		self.database = database
		return self
	}
}

// Loads the requests that no local file source loads through `network`.
// Takes ownership of `self`, which it returns, and of `network`, a strong
// reference, and releases the one it replaces.
@(require_results)
loader_builder_network :: proc(self: Loader_Builder, network: ^File_Source) -> Loader_Builder {
	self := self
	file_source_release(self.network)
	self.network = network
	return self
}

// Takes ownership of `self`. Returns a strong reference to memory from the
// builder's allocator; release it with `support.arc_release`.
@(require_results)
loader_builder_build :: proc(self: Loader_Builder) -> ^Loader {
	self := self
	allocator := self.allocator
	// Takes ownership of `sources`.
	new_loader :: proc(sources: Sources, allocator: runtime.Allocator) -> ^Loader {
		loader := support.arc_create(
			Loader{sources = support.arc_create(sources, sources_destroy, allocator)},
			loader_destroy,
			allocator,
		)
		loader.file_source = {
			owner  = &loader.arc,
			vtable = &loader_vtable,
		}
		return loader
	}
	pool := self.pool
	self.pool = {}
	sources := Sources {
		asset   = &asset_file_source_create(self.asset_path, pool_clone(&pool), allocator).file_source,
		local   = &local_file_source_create(pool_clone(&pool), allocator).file_source,
		network = self.network,
	}
	self.network = nil
	when HAS_CACHE_DATABASE {
		sources.mbtiles = &mb_tiles_file_source_create(pool_clone(&pool), allocator).file_source
	}
	when HAS_AMBIENT_CACHE {
		sources.database = self.database
		self.database = nil
	}
	when FEATURE_PMTILES {
		// PMTiles archives load through the same file sources, but a PMTiles
		// archive inside another isn't one.
		archives := new_loader(sources_clone(&sources), allocator)
		sources.pmtiles = &pm_tiles_file_source_create(&archives.file_source, pool, allocator).file_source
	} else {
		pool_destroy(&pool)
	}
	loader_builder_destroy(&self)
	return new_loader(sources, allocator)
}

@(private = "file", rodata)
loader_vtable := File_Source_VTable {
	load                = loader_load,
	can_request         = loader_can_request,
	supports_cache_only = loader_supports_cache_only,
}

// `File_Source_VTable.supports_cache_only` of a `Loader`.
@(private = "file")
loader_supports_cache_only :: proc(file_source: ^File_Source) -> bool {
	when HAS_AMBIENT_CACHE {
		self := container_of(file_source, Loader, "file_source")
		return self.sources.database != nil
	} else {
		return false
	}
}

// `File_Source_VTable.load` of a `Loader`. Takes ownership of `responder`.
@(private = "file")
loader_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	self := container_of(file_source, Loader, "file_source")
	responder := responder
	sources := self.sources
	if local := sources_local_for(sources, resource); local != nil {
		file_source_load(local, resource, responder)
		return
	}
	when HAS_AMBIENT_CACHE {
		if database := sources_database_for(sources, resource); database != nil {
			if resource.loading_method == .Cache_Only {
				file_source_load((^File_Source)(database), resource, responder)
			} else {
				sources_request_cached(sources, database, resource, responder)
			}
			return
		}
	}
	if !sources_request_from_network(sources, resource, resource, nil, responder_clone(&responder)) {
		error := resource_error_make(.Other, "Unsupported resource request.")
		responder_send(&responder, response_error(error, self.arc.allocator))
	}
	responder_destroy(&responder)
}

// `File_Source_VTable.can_request` of a `Loader`.
@(private = "file")
loader_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	self := container_of(file_source, Loader, "file_source")
	if sources_local_for(self.sources, resource) != nil || sources_network_for(self.sources, resource) != nil {
		return true
	}
	when HAS_AMBIENT_CACHE {
		if sources_database_for(self.sources, resource) != nil {
			return true
		}
	}
	return false
}
