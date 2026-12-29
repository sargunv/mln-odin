package mln_engine

import "base:runtime"
import "core:strings"
import "core:sync"
// feature: sqlite-cache
@(require) import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// Passive shared engine `Context`: registry, background thread pool, glyph
// cache, font face engine, and lazily created file sources and cache database,
// without an actor thread.

// Returns the process-wide `Network_Mode` used by contexts created without a
// custom `Network_Status`.
@(require_results)
network_mode :: proc() -> Network_Mode {
	return network_controller_mode(network_controller_global())
}

// Sets the process-wide `Network_Mode` used by contexts created without a
// custom `Network_Status`.
set_network_mode :: proc(mode: Network_Mode) {
	network_controller_set_mode(network_controller_global(), mode)
}

// Returns the current effective reachability of the process-wide network
// controller.
@(require_results)
network_status :: proc() -> Status {
	return network_controller_effective_status(network_controller_global())
}

// Resources and background work shared by a `Context`'s maps.
//
// The zero value is the default. It holds no allocator: `context_options_clone`
// and `context_options_destroy` take the one of its strings.
Context_Options :: struct {
	// The directory that `asset://` URLs load from. nil uses the working
	// directory.
	asset_path:          Maybe(string), // Owned.
	// The cache database file, which holds the ambient cache and the offline
	// regions. Its directory must be writable. nil keeps the cache in
	// memory.
	cache_path:          Maybe(string), // Owned.
	// The network status that the context's network requests follow. nil
	// uses the process-wide `network_controller_global` status, which by
	// default follows OS network reachability once the context first loads
	// a resource, and until it drops.
	network_status:      ^Network_Status, // Strong.
	// The `User-Agent` header of the context's HTTP requests, when the
	// resource transform doesn't set its own. nil uses the library's default.
	user_agent:          Maybe(string), // Owned.
	// The most background workers, which the context's maps share and which
	// start on demand. 0 subtracts up to two from what the machine runs at
	// once, keeping at least half for workers, or takes four if the system
	// can't say how many that is. A browser build has no such workers.
	worker_thread_count: int,
}

// Copies the strings and shares the network status. Returns memory from
// `allocator`; free it with `context_options_destroy`.
@(require_results)
context_options_clone :: proc(self: ^Context_Options, allocator := context.allocator) -> Context_Options {
	copied: Context_Options
	if asset_path, ok := self.asset_path.?; ok {
		copied.asset_path = strings.clone(asset_path, allocator)
	}
	if cache_path, ok := self.cache_path.?; ok {
		copied.cache_path = strings.clone(cache_path, allocator)
	}
	copied.network_status = support.arc_clone(self.network_status)
	if user_agent, ok := self.user_agent.?; ok {
		copied.user_agent = strings.clone(user_agent, allocator)
	}
	copied.worker_thread_count = self.worker_thread_count
	return copied
}

// Frees the strings, which came from `allocator`, and releases the network
// status.
context_options_destroy :: proc(self: ^Context_Options, allocator := context.allocator) {
	if asset_path, ok := self.asset_path.?; ok {
		delete(asset_path, allocator)
	}
	if cache_path, ok := self.cache_path.?; ok {
		delete(cache_path, allocator)
	}
	support.arc_release(self.network_status)
	if user_agent, ok := self.user_agent.?; ok {
		delete(user_agent, allocator)
	}
	self^ = {}
}

// Equal strings and the same network status (`network_status_equal`).
@(require_results)
context_options_equal :: proc(a, b: ^Context_Options) -> bool {
	return(
		a.asset_path == b.asset_path &&
		a.cache_path == b.cache_path &&
		network_status_equal(a.network_status, b.network_status) &&
		a.user_agent == b.user_agent &&
		a.worker_thread_count == b.worker_thread_count \
	)
}

// Shared, passive state that maps created from it share: the style/layer
// registry, background worker pool, glyph cache, font face engine, and lazily
// initialized file sources and cache database.
//
// Unlike an actor runtime, `Context` owns no event-loop thread; it is a
// cheap-to-clone handle (`context_clone`) whose file sources and cache
// database spin up only when first used and shut down cleanly when the last
// handle (and last map holding it) drops. Free each handle with
// `context_destroy`. Crosses threads.
Context :: struct {
	inner: ^Context_Inner, // Strong.
}

// Another handle to the same context; free it with `context_destroy`.
@(require_results)
context_clone :: proc(self: ^Context) -> Context {
	return {inner = support.arc_clone(self.inner)}
}

// The last handle shuts down what the context started.
context_destroy :: proc(self: ^Context) {
	support.arc_release(self.inner)
	self^ = {}
}

// The type of `Context_Inner.database`, which only builds with a cache
// database have.
when HAS_CACHE_DATABASE {
	@(private = "file")
	Context_Inner_Database :: ^Database_File_Source
} else {
	@(private = "file")
	Context_Inner_Database :: struct {}
}

// The type of `Context_Inner.memory_cache`, which only builds with an
// in-memory ambient cache have.
when HAS_MEMORY_CACHE {
	@(private = "file")
	Context_Inner_Memory_Cache :: ^Memory_Cache
} else {
	@(private = "file")
	Context_Inner_Memory_Cache :: struct {}
}

// The type of `Context_Inner.pool_guard`, which only a page's context has.
when ODIN_OS == .JS {
	@(private = "file")
	Context_Inner_Pool_Guard :: Pump_Pool_Guard
} else {
	@(private = "file")
	Context_Inner_Pool_Guard :: struct {}
}

// What a `Context`'s handles share. What the context makes later comes from
// `arc.allocator` too, on whichever thread first uses it. A field that is made
// on first use has its `sync.Once` before it, and is zero until then.
@(private = "file")
Context_Inner :: struct {
	using arc:              support.Arc,
	registry:               ^Registry, // Strong.
	pool:                   Pool, // Owned.
	owns_pool:              bool,
	pool_guard:             Context_Inner_Pool_Guard, // Owned.
	glyph_cache:            ^Glyph_Cache, // Strong.
	font_face_engine:       ^Font_Face_Engine, // Strong.
	resource_options:       Resource_Options, // Owned: from `arc.allocator`.
	network_status:         ^Network_Status, // Strong.
	// Whether `network_status` is the global controller's, which the context
	// holds a guard on once it first needs the network.
	follows_global_network: bool,
	network_guard_once:     sync.Once,
	network_guard:          Network_Guard, // made by network_guard_once. Owned.
	user_agent:             Maybe(string), // Owned: from `arc.allocator`.
	hooks:                  ^Resource_Hooks, // Strong.
	tile_worker_instances:  int, // atomic
	online_once:            sync.Once,
	online:                 ^Online_File_Source, // made by online_once. Strong.
	network_once:           sync.Once,
	network:                ^File_Source, // made by network_once. Strong.
	database_once:          sync.Once,
	database:               Context_Inner_Database, // made by database_once. Strong.
	memory_cache_once:      sync.Once,
	memory_cache:           Context_Inner_Memory_Cache, // made by memory_cache_once. Strong.
	loader_once:            sync.Once,
	// Made by loader_once, which keeps the one that
	// `context_with_pool_and_file_source` set. Strong.
	loader:                 ^File_Source,
}

// Shuts down the database, then the online file source, each if it was made,
// then the pool if the context owns it; then frees the fields.
@(private = "file")
context_inner_destroy :: proc(self: ^Context_Inner) {
	when HAS_CACHE_DATABASE {
		if self.database != nil {
			database_file_source_shut_down(self.database)
		}
	}
	if self.online != nil {
		online_file_source_shut_down(self.online)
	}
	if self.owns_pool {
		pool_shut_down(&self.pool)
	}
	when ODIN_OS == .JS {
		pump_pool_guard_destroy(&self.pool_guard)
	}
	support.arc_release(self.registry)
	pool_destroy(&self.pool)
	support.arc_release(self.glyph_cache)
	font_face_engine_release(self.font_face_engine)
	resource_options_destroy(&self.resource_options, self.arc.allocator)
	support.arc_release(self.network_status)
	network_guard_destroy(&self.network_guard)
	if user_agent, ok := self.user_agent.?; ok {
		delete(user_agent, self.arc.allocator)
	}
	support.arc_release(self.hooks)
	support.arc_release(self.online)
	file_source_release(self.network)
	when HAS_CACHE_DATABASE {
		support.arc_release(self.database)
	}
	when HAS_MEMORY_CACHE {
		support.arc_release(self.memory_cache)
	}
	file_source_release(self.loader)
}

// The most worker threads of a context's pool on a machine that runs
// `parallelism` threads at once, which is positive.
@(private, require_results)
default_pool_threads :: proc(parallelism: int) -> int {
	// Leave room for the UI and render threads while keeping at least half
	// the CPUs available for background work on small devices.
	return parallelism - min(parallelism / 2, 2)
}

when !HAS_CACHE_DATABASE {
	// The error of a call that needs the cache database on a build without
	// one.
	@(private)
	no_database :: proc() -> mln_style.Error {
		when ODIN_OS == .JS {
			MESSAGE :: "the browser build has no cache database: the browser caches the requests"
		} else {
			MESSAGE :: "mln-rs was built without its `sqlite-cache` feature, so it has no cache database"
		}
		return mln_style.error_unsupported(MESSAGE)
	}
}

// Returns memory from `allocator`; free it with `resource_options_destroy`.
@(private = "file")
build_resource_options :: proc(
	options: ^Context_Options,
	allocator := context.allocator,
) -> (
	resource_options: Resource_Options,
	err: mln_style.Error,
) {
	// Borrowed strings until all of the options are checked.
	borrowed := RESOURCE_OPTIONS_DEFAULT
	when ODIN_PLATFORM_SUBTARGET == .Android {
		borrowed.asset_path = APP_ASSETS
	}
	if asset_path, ok := options.asset_path.?; ok {
		borrowed.asset_path = utf8_(asset_path, "asset path") or_return
	}
	when HAS_CACHE_DATABASE {
		if cache_path, ok := options.cache_path.?; ok {
			path := utf8_(cache_path, "cache path") or_return
			if error := open_or_create_file(cache_path); error != nil {
				message := strings.builder_make(context.temp_allocator)
				strings.write_string(&message, "can't open the cache database ")
				strings.write_string(&message, path)
				strings.write_string(&message, ": ")
				support.write_rust_io_error(&message, error)
				return {}, mln_style.error_invalid_argument(strings.to_string(message))
			}
			if parent, found := resolved_parent(cache_path); found {
				mln_gfx.set_fallback_directory(support.path_join(parent, "mln-rs-gpu", context.temp_allocator))
			}
			borrowed.cache_path = path
		}
	} else {
		if options.cache_path != nil {
			return {}, no_database()
		}
	}
	return resource_options_clone(&borrowed, allocator), nil
}

when HAS_CACHE_DATABASE {
	// Opens the file `path` for reading and writing, making it if there is
	// none, and closes it: nil when that works.
	@(private = "file", require_results)
	open_or_create_file :: proc(path: string) -> platform.Error {
		path_nul_error(path) or_return
		if err := platform.path_touch(path); err != platform.NO_ERROR {
			return err
		}
		return nil
	}

	// The directory of the file `path`, through its symlinks where they
	// resolve; false when `path` names none. In temp memory, or a slice of
	// `path`.
	@(private = "file", require_results)
	resolved_parent :: proc(path: string) -> (parent: string, ok: bool) {
		if resolved, err := platform.path_canonical(path, context.temp_allocator); err == platform.NO_ERROR {
			return support.path_parent(resolved)
		}
		parent, ok = support.path_parent(path)
		return parent, ok && parent != ""
	}
}

// `path`, once checked to be UTF-8. The error calls it `what`.
@(private = "file")
utf8_ :: proc(path: string, what: string) -> (text: string, err: mln_style.Error) {
	if _, ok := support.utf8_validate(transmute([]u8)path); !ok {
		displayed := support.string_from_utf8_lossy(transmute([]u8)path, context.temp_allocator)
		return "", mln_style.error_invalid_argumentf("the %s %s isn't UTF-8", what, displayed)
	}
	return path, nil
}

// Creates a passive `Context` whose maps parse, lay out, and render with
// `registry`.
//
// Fails with `Error_Kind.Invalid_Argument` when `cache_path` cannot be opened
// or created, when `asset_path` or `cache_path` is not UTF-8, or when
// `user_agent` is not a valid HTTP `User-Agent` header value; fails with
// `Error_Kind.Unsupported` when `cache_path` is set on a build without
// `sqlite-cache`.
//
// Takes ownership of `registry` (a strong reference) on every path, and
// copies what it keeps of `options`. Returns memory from `allocator`, which
// the context's threads also use; free it with `context_destroy`.
context_with_registry :: proc(
	options: ^Context_Options,
	registry: ^Registry,
	allocator := context.allocator,
) -> (
	context_: Context,
	err: mln_style.Error,
) {
	return context_build(options, registry, allocator)
}

// Takes ownership of `registry` (a strong reference) on every path.
@(private = "file")
context_build :: proc(
	options: ^Context_Options,
	registry: ^Registry,
	allocator: runtime.Allocator,
) -> (
	context_: Context,
	err: mln_style.Error,
) {
	registry := registry
	// A failure releases the registry that no context took.
	defer support.arc_release(registry)
	resource_options := build_resource_options(options, allocator) or_return
	defer resource_options_destroy(&resource_options, allocator)
	user_agent: Maybe(string)
	if value, ok := options.user_agent.?; ok {
		online_file_source_validate_user_agent(value) or_return
		user_agent = strings.clone(value, allocator)
	}
	status, follows_global_network := options.network_status, false
	if status == nil {
		status, follows_global_network = network_controller_global().status, true
	}
	pool: Pool
	pool_guard: Context_Inner_Pool_Guard
	when ODIN_OS == .JS {
		// The page's one thread runs it, in the pump's slices.
		pool = pool_local(allocator)
		pool_set_waker(&pool, pump_waker())
		pool_guard = pump_add_pool(&pool)
	} else {
		threads := options.worker_thread_count
		if threads <= 0 {
			parallelism := platform.processor_count()
			threads = default_pool_threads(parallelism) if parallelism > 0 else 4
		}
		pool = pool_make(threads, allocator)
	}
	inner := Context_Inner {
		registry               = registry,
		pool                   = pool,
		owns_pool              = true,
		pool_guard             = pool_guard,
		glyph_cache            = support.arc_create(glyph_cache_default(allocator), glyph_cache_destroy, allocator),
		font_face_engine       = default_engine(allocator),
		resource_options       = resource_options,
		network_status         = support.arc_clone(status),
		follows_global_network = follows_global_network,
		user_agent             = user_agent,
		hooks                  = support.arc_create(Resource_Hooks{}, resource_hooks_destroy, allocator),
	}
	registry = nil
	resource_options = {}
	return {inner = support.arc_create(inner, context_inner_destroy, allocator)}, nil
}

// Creates a passive `Context` backed by a caller-supplied `Pool` and
// `File_Source`.
//
// Useful for deterministic tests, benchmarks, and render tests: does not
// touch the process-wide OS network monitor, and dropping the context does
// not shut down the caller's pool.
//
// Takes ownership of `registry` and `file_source` (a strong reference each)
// and of `pool`, a handle of the caller's. Returns memory from `allocator`,
// which what the context makes later also uses; free it with
// `context_destroy`.
@(require_results)
context_with_pool_and_file_source :: proc(
	registry: ^Registry,
	pool: Pool,
	file_source: ^File_Source,
	allocator := context.allocator,
) -> Context {
	resource_options := RESOURCE_OPTIONS_DEFAULT
	inner := Context_Inner {
		registry         = registry,
		pool             = pool,
		glyph_cache      = support.arc_create(glyph_cache_default(allocator), glyph_cache_destroy, allocator),
		font_face_engine = default_engine(allocator),
		resource_options = resource_options_clone(&resource_options, allocator),
		network_status   = support.arc_create(network_status_make(allocator), network_status_destroy, allocator),
		hooks            = support.arc_create(Resource_Hooks{}, resource_hooks_destroy, allocator),
		loader           = file_source,
	}
	return {inner = support.arc_create(inner, context_inner_destroy, allocator)}
}

// The style, layer, source, and projection registry shared by maps of this
// context. Borrowed: valid while the context lives; a keeper retains it.
@(require_results)
context_registry :: proc(self: ^Context) -> ^Registry {
	return self.inner.registry
}

// The background worker pool shared by maps and renderers of this context.
// Borrowed: valid while the context lives; a keeper clones it.
@(require_results)
context_pool :: proc(self: ^Context) -> ^Pool {
	return &self.inner.pool
}

// The composite `File_Source` that maps of this context load resources
// through, initialized on first use: a new strong reference, freed with
// `file_source_release`.
@(require_results)
context_file_source :: proc(self: ^Context) -> ^File_Source {
	return file_source_retain(context_loader(self))
}

// Creates a single-owner `Map` sharing this context.
//
// Fails with `Error_Kind.Invalid_Argument` for an empty size, a pixel ratio
// that is not finite and positive, or invalid `fallback_font_faces` JSON.
//
// Takes ownership of `options`, whose strings come from `allocator`, on every
// path. Returns memory from `allocator`; free it with `map_destroy`.
context_create_map :: proc(
	self: ^Context,
	options: Map_Options,
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	options := options
	defer map_options_destroy(&options, allocator)
	return map_with_context(context_clone(self), &options, allocator)
}

// Serves network requests that `provider` handles through it, and the rest
// as usual. Replaces any previous provider, dropping the replaced one
// outside internal locks.
//
// Takes ownership of `provider`, a box that its vtable's `destroy` frees.
context_set_resource_provider :: proc(self: ^Context, provider: ^Resource_Provider) {
	previous := resource_hooks_set_provider(self.inner.hooks, provider)
	resource_provider_destroy(previous)
}

// Removes the custom resource provider so the library loads every request
// itself.
context_clear_resource_provider :: proc(self: ^Context) {
	previous := resource_hooks_set_provider(self.inner.hooks, nil)
	resource_provider_destroy(previous)
}

// Changes network requests before each attempt to send them: `transform`
// answers with the URL to load instead and the HTTP headers to add,
// without the names the library manages, or fails the request. Replaces
// any previous transform.
//
// Takes ownership of `transform`, which runs on the online file source's
// thread and owns the `finished` it is given.
context_set_resource_transform :: proc(
	self: ^Context,
	transform: support.Closure(proc(env: rawptr, kind: Kind, url: string, finished: Finished_Callback)),
) {
	Captures :: struct {
		transform: support.Closure(proc(env: rawptr, kind: Kind, url: string, finished: Finished_Callback)), // Owned.
		allocator: runtime.Allocator,
	}
	allocator := self.inner.arc.allocator
	sanitizing := support.arc_closure_create(
		Captures{transform, allocator},
		proc(env: rawptr, kind: Kind, url: string, finished: Finished_Callback) {
			captures := (^Captures)(env)
			sanitized := support.task_make(finished, proc(finished: ^Finished_Callback, result: Transform_Result) {
					result := result
					if result.err == nil {
						transformed := &result.value
						transformed.headers = sanitize_headers(transformed.headers, transformed.allocator)
					}
					support.task_run(finished, result)
				}, proc(finished: ^Finished_Callback) {
					support.task_discard(finished)
				}, captures.allocator)
			captures.transform.call(captures.transform.env, kind, url, sanitized)
		},
		proc(env: ^Captures) {
			support.closure_destroy(&env.transform)
		},
		allocator,
	)
	context_replace_resource_transform(self, sanitizing)
}

// Stops changing network requests.
context_clear_resource_transform :: proc(self: ^Context) {
	context_replace_resource_transform(self, nil)
}

// Takes ownership of `transform`, a strong reference; nil for none.
@(private = "file")
context_replace_resource_transform :: proc(self: ^Context, transform: Resource_Transform) {
	online := context_online(self)
	hooks := self.inner.hooks
	sync.rw_mutex_lock(&hooks.transform_mutex)
	online_file_source_set_resource_transform(online, support.arc_clone(transform))
	previous := hooks.transform
	hooks.transform = transform
	sync.rw_mutex_unlock(&hooks.transform_mutex)
	support.arc_release(previous)
}

// A new strong reference to the resource transform, freed with
// `support.arc_release`; nil without one.
@(private, require_results)
context_resource_transform :: proc(self: ^Context) -> Resource_Transform {
	hooks := self.inner.hooks
	sync.rw_mutex_shared_guard(&hooks.transform_mutex)
	return support.arc_clone(hooks.transform)
}

// Runs a maintenance action on the ambient cache or cache database.
//
// Fails with `Error_Kind.Unsupported` when there is no cache (neither
// `sqlite-cache` nor `memory-cache`).
context_run_cache_database_operation :: proc(
	self: ^Context,
	operation: Cache_Database_Operation,
) -> (
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		database := context_database(self)
		call := db_call_make(struct {}, database) or_return
		database_file_source_maintain(database, operation, call.reply)
		_, err = db_call_wait(call)
		return err
	} else when HAS_MEMORY_CACHE {
		cache := context_memory_cache(self)
		switch operation {
		case .Clear, .Reset:
			memory_cache_clear_ambient_cache(cache)
		case .Invalidate:
			memory_cache_invalidate_ambient_cache(cache)
		case .Pack:
		}
		return nil
	} else {
		return no_database()
	}
}

// Limits the ambient cache to `size` bytes.
//
// Fails with `Error_Kind.Unsupported` when there is no cache.
context_set_maximum_ambient_cache_size :: proc(self: ^Context, size: u64) -> (err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		database := context_database(self)
		call := db_call_make(struct {}, database) or_return
		database_file_source_set_maximum_ambient_cache_size(database, size, call.reply)
		_, err = db_call_wait(call)
		return err
	} else when HAS_MEMORY_CACHE {
		memory_cache_set_maximum_ambient_cache_size(context_memory_cache(self), size)
		return nil
	} else {
		return no_database()
	}
}

// Direct synchronous handle to the offline regions in this context's cache
// database. It borrows the context.
//
// Fails with `Error_Kind.Unsupported` on builds without `sqlite-cache`.
context_offline :: proc(self: ^Context) -> (offline: Offline, err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		return {database = context_database(self)}, nil
	} else {
		return {}, no_database()
	}
}

when FEATURE_TESTING {
	// Configures how many worker instances behind the worker codec newly
	// attached renderers run tile jobs in (`0` uses the context's `Pool`). Only
	// in test builds.
	context_set_tile_worker_instances :: proc(self: ^Context, count: int) {
		sync.atomic_store_explicit(&self.inner.tile_worker_instances, count, .Seq_Cst)
	}
}

when HAS_CACHE_DATABASE {
	// The cache database backing this context, for asynchronous FFI callers
	// that submit database operations without blocking a runtime queue.
	// Borrowed: valid while the context lives; a keeper retains it. For
	// ffi/runtime.
	@(require_results)
	context_cache_database :: proc(self: ^Context) -> ^Database_File_Source {
		return context_database(self)
	}
}

@(private, require_results)
context_tile_worker_instances :: proc(self: ^Context) -> int {
	return sync.atomic_load_explicit(&self.inner.tile_worker_instances, .Seq_Cst)
}

// Builds a `Renderer_Factory` carrying this context's shared caches, registry,
// pool, and tile-worker settings; free it with `renderer_factory_destroy`.
// Takes ownership of `local_glyphs`. For ffi/runtime.
@(require_results)
context_renderer_factory :: proc(self: ^Context, local_glyphs: Local_Glyphs) -> Renderer_Factory {
	return {
		glyph_cache = support.arc_clone(self.inner.glyph_cache),
		font_face_engine = font_face_engine_retain(self.inner.font_face_engine),
		registry = support.arc_clone(self.inner.registry),
		local_glyphs = local_glyphs,
		pool = pool_clone(&self.inner.pool),
		tile_worker_instances = context_tile_worker_instances(self),
	}
}

// The composite file source, made on first use. Borrowed: valid while the
// context lives.
@(private = "file", require_results)
context_loader :: proc(self: ^Context) -> ^File_Source {
	sync.once_do(&self.inner.loader_once, proc(data: rawptr) {
			self := (^Context)(data)
			if self.inner.loader != nil {
				return
			}
			builder := loader_builder(&self.inner.pool, self.inner.arc.allocator)
			builder = loader_builder_asset_path(builder, self.inner.resource_options.asset_path)
			builder = loader_builder_network(builder, file_source_retain(context_network(self)))
			when HAS_CACHE_DATABASE {
				builder = loader_builder_database(builder, cache_retain(&context_database(self).cache))
			}
			when HAS_MEMORY_CACHE {
				builder = loader_builder_database(builder, cache_retain(&context_memory_cache(self).cache))
			}
			self.inner.loader = &loader_builder_build(builder).file_source
		}, self)
	return self.inner.loader
}

// The online file source, made on first use, with the guard that keeps the
// global controller's monitor active when the context follows it. Borrowed:
// valid while the context lives.
@(private = "file", require_results)
context_online :: proc(self: ^Context) -> ^Online_File_Source {
	sync.once_do(
		&self.inner.online_once,
		proc(data: rawptr) {
			inner := (^Context_Inner)(data)
			if inner.follows_global_network {
				sync.once_do(&inner.network_guard_once, proc(data: rawptr) {
						(^Context_Inner)(data).network_guard = network_controller_acquire(network_controller_global())
					}, inner)
			}
			allocator := inner.arc.allocator
			when ODIN_OS == .JS {
				// The browser sends its own `User-Agent`.
				inner.online = pump_online(support.arc_clone(inner.network_status), allocator)
			} else {
				if user_agent, ok := inner.user_agent.?; ok {
					// Validated in `context_build`.
					online, err := online_file_source_with_user_agent(
						support.arc_clone(inner.network_status),
						user_agent,
						allocator,
					)
					if err == nil {
						inner.online = online
						return
					}
				}
				inner.online = online_file_source_create(support.arc_clone(inner.network_status), allocator)
			}
		},
		self.inner,
	)
	return self.inner.online
}

// The online file source behind the host's resource provider, made on first
// use. Borrowed: valid while the context lives.
@(private = "file", require_results)
context_network :: proc(self: ^Context) -> ^File_Source {
	sync.once_do(&self.inner.network_once, proc(data: rawptr) {
			self := (^Context)(data)
			provider := provider_file_source_create(
				support.arc_clone(context_online(self)),
				support.arc_clone(self.inner.hooks),
				self.inner.arc.allocator,
			)
			self.inner.network = &provider.file_source
		}, self)
	return self.inner.network
}

when HAS_CACHE_DATABASE {
	// The cache database, opened on first use. Borrowed: valid while the
	// context lives.
	@(private = "file", require_results)
	context_database :: proc(self: ^Context) -> ^Database_File_Source {
		sync.once_do(&self.inner.database_once, proc(data: rawptr) {
				self := (^Context)(data)
				self.inner.database = database_file_source_with_offline(
					self.inner.resource_options.cache_path,
					file_source_retain(context_network(self)),
					support.arc_clone(self.inner.registry),
					self.inner.arc.allocator,
				)
			}, self)
		return self.inner.database
	}
}

when HAS_MEMORY_CACHE {
	// The in-memory ambient cache, made on first use. Borrowed: valid while
	// the context lives.
	@(private = "file", require_results)
	context_memory_cache :: proc(self: ^Context) -> ^Memory_Cache {
		sync.once_do(&self.inner.memory_cache_once, proc(data: rawptr) {
				inner := (^Context_Inner)(data)
				inner.memory_cache = memory_cache_create(&inner.pool, inner.arc.allocator)
			}, self.inner)
		return self.inner.memory_cache
	}
}
