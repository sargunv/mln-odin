package mln_ffi_c

import "core:strings"
import "core:sync"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// `registry.h`: build immutable registries of layer types, source types,
// expression functions, and projections for runtimes, and load compiled plugin
// modules.

// Type-erased callback registrations held alive by a registry builder, built
// registry, runtime, or map so `release_user_data` runs once, after its last
// owner lets go of it.
//
// This is the strong reference itself, to a list that is only read once it is
// shared. Each item is a strong reference. Share it with `support.arc_clone`;
// let go of it with `support.arc_release`.
@(private)
Keep_Alive :: ^support.Shared_Slice(^support.Arc_Erased)

// What a builder's handle names.
@(private)
Builder_State :: struct {
	using arc:  support.Arc,
	mutex:      sync.Mutex,
	// nil: it was built, or a plugin load has it.
	builder:    Maybe(mln_engine.Registry_Builder), // guarded by mutex. Owned.
	loading:    bool, // guarded by mutex
	// Each item is Strong.
	keep_alive: [dynamic]^support.Arc_Erased, // guarded by mutex. Owned.
}

@(private = "file")
builder_state_destroy :: proc(self: ^Builder_State) {
	if builder, ok := &self.builder.?; ok {
		mln_engine.registry_builder_destroy(builder)
	}
	for registration in self.keep_alive {
		support.arc_release(registration)
	}
	delete(self.keep_alive)
}

// Always behind a reference, and read-only. Crosses threads.
@(private)
Registry_Entry :: struct {
	using arc:  support.Arc,
	registry:   ^mln_engine.Registry, // Strong.
	keep_alive: Keep_Alive, // Strong.
}

@(private)
registry_entry_destroy :: proc(self: ^Registry_Entry) {
	support.arc_release(self.registry)
	support.arc_release(self.keep_alive)
}

// Destroys one item of a `Keep_Alive`.
@(private = "file")
kept_registration_destroy :: proc(item: ^^support.Arc_Erased) {
	support.arc_release(item^)
}

@(private = "file")
builders := Handle_Table(Builder_State) {
	kind = .Registry_Builder,
}

@(private = "file")
registries := Handle_Table(Registry_Entry) {
	kind = .Registry,
}

// The list of `empty_keep_alive`, which its first call makes.
@(private = "file")
empty_list: struct {
	once:       sync.Once,
	keep_alive: Keep_Alive, // Strong. From `support.process_allocator()`, never released.
}

// Empty keep-alive list shared by the default registry. Returns a new strong
// reference.
@(private, require_results)
empty_keep_alive :: proc() -> Keep_Alive {
	sync.once_do(&empty_list.once, proc() {
		empty_list.keep_alive = support.shared_slice_create(
			[]^support.Arc_Erased{},
			kept_registration_destroy,
			support.process_allocator(),
		)
	})
	return support.arc_clone(empty_list.keep_alive)
}

// The registry of `registry`, which its first call makes.
@(private = "file")
default_registry: struct {
	once:     sync.Once,
	registry: ^mln_engine.Registry, // Strong. From `support.process_allocator()`, never released.
}

// The default registry used when `mln_runtime_options.registry` is
// `MLN_HANDLE_NULL`: the MapLibre Style Spec built-ins. Returns a new strong
// reference.
@(private, require_results)
registry :: proc() -> ^mln_engine.Registry {
	sync.once_do(
		&default_registry.once,
		proc() {
			context.allocator = support.process_allocator()
			builder := mln_engine.registry_builder_make()
			// Into an empty builder, the built-ins register cleanly.
			registered := mln_builtins.register_builtins(&builder)
			assert(registered == nil, "built-in registration failed")
			default_registry.registry = mln_engine.registry_builder_build(builder)
		},
	)
	return support.arc_clone(default_registry.registry)
}

// Resolves a live `mln_registry` handle to its `Registry_Entry`. Returns a new
// strong reference.
@(private, require_results)
registry_resolve :: proc(handle: mln_registry) -> (entry: ^Registry_Entry, err: Error) {
	return handle_table_get(&registries, u64(handle))
}

// Locks the builder that `handle` names. Returns its state, a new strong reference that `builder_unlock` takes, and the
// builder, which is borrowed until then. `state.keep_alive` takes over each strong reference that the caller appends.
//
// Fails with `MLN_STATUS_INVALID_STATE` when it was built already or is loading a plugin.
@(private)
builder_lock :: proc(
	handle: mln_registry_builder,
) -> (
	state: ^Builder_State,
	builder: ^mln_engine.Registry_Builder,
	err: Error,
) {
	state = handle_table_get(&builders, u64(handle)) or_return
	sync.mutex_lock(&state.mutex)
	if state.loading {
		builder_unlock(state)
		return nil, nil, error_invalid_state("mln_registry_builder is currently loading a plugin")
	}
	ok: bool
	builder, ok = &state.builder.?
	if !ok {
		builder_unlock(state)
		return nil, nil, error_invalid_state("mln_registry_builder has already been built")
	}
	return state, builder, nil
}

@(private)
builder_unlock :: proc(state: ^Builder_State) {
	sync.mutex_unlock(&state.mutex)
	support.arc_release(state)
}

when FEATURE_PLUGINS {
	// A builder that a plugin load has checked out: what the plugin's entry point registers types with while the
	// builder isn't locked.
	@(private)
	Builder_Load :: struct {
		state:      ^Builder_State, // Strong.
		builder:    mln_engine.Registry_Builder, // Owned.
		keep_alive: [dynamic]^support.Arc_Erased, // Owned. Each item is Strong.
	}

	// Checks out the builder that `handle` names until `builder_load_end`. Until then every other use of it fails with
	// `MLN_STATUS_INVALID_STATE`.
	@(private)
	builder_load_begin :: proc(handle: mln_registry_builder) -> (load: Builder_Load, err: Error) {
		state := handle_table_get(&builders, u64(handle)) or_return
		defer if err != nil {
			support.arc_release(state)
		}
		sync.guard(&state.mutex)
		if state.loading {
			return {}, error_invalid_state("mln_registry_builder is already loading a plugin")
		}
		builder, ok := state.builder.?
		if !ok {
			return {}, error_invalid_state("mln_registry_builder has already been built")
		}
		load = {
			state      = state,
			builder    = builder,
			keep_alive = state.keep_alive,
		}
		state.builder = nil
		state.keep_alive = {}
		state.loading = true
		return load, nil
	}

	// Puts the builder back with what the load registered.
	@(private)
	builder_load_end :: proc(self: ^Builder_Load) {
		if sync.guard(&self.state.mutex) {
			self.state.builder = self.builder
			self.state.keep_alive = self.keep_alive
			self.state.loading = false
		}
		support.arc_release(self.state)
		self^ = {}
	}
}

// Why a registration was refused, in temp memory. nil maps to nil, so a caller
// writes `map_register_error(err) or_return`.
@(private, require_results)
map_register_error :: proc(err: mln_style.Register_Error) -> Error {
	if err == nil {
		return nil
	}
	if name, ok := err.(mln_style.Register_Error_Duplicate); ok {
		return error_makef(.Already_Exists, "registration '%s' already exists", string(name))
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return error_invalid_argument(strings.to_string(b))
}

@(private)
mln_registry_builder_create :: proc(include_builtins: bool, out_builder: ^mln_registry_builder) -> Error {
	out_handle(out_builder, "out_builder") or_return
	allocator := support.process_allocator()
	builder_ := mln_engine.registry_builder_make(allocator)
	defer mln_engine.registry_builder_destroy(&builder_)
	if include_builtins {
		map_register_error(mln_builtins.register_builtins(&builder_)) or_return
	}
	state := Builder_State {
		builder    = builder_,
		keep_alive = make([dynamic]^support.Arc_Erased, allocator),
	}
	builder_ = {}
	created := support.arc_create(state, builder_state_destroy, allocator)
	handle := handle_table_insert(&builders, created) or_return
	out_builder^ = mln_registry_builder(handle)
	return nil
}

@(private)
mln_registry_builder_enable_experimental_style :: proc(builder: mln_registry_builder) -> Error {
	state, builder_ := builder_lock(builder) or_return
	defer builder_unlock(state)
	mln_engine.registry_builder_enable_experimental_style(builder_)
	return nil
}

// Disposes of `builder`, as `mln_handle_dispose()` does.
@(private, require_results)
dispose_builder :: proc(builder: mln_registry_builder) -> Error {
	retired := handle_table_retire(&builders, u64(builder)) or_return
	support.arc_release(retired)
	return nil
}

@(private)
mln_registry_builder_load_plugin :: proc(builder: mln_registry_builder, plugin: ^mln_plugin_module) -> Error {
	require_non_null(plugin, "plugin") or_return
	when FEATURE_PLUGINS {
		return load_plugin(builder, plugin)
	} else {
		return error_make(.Unsupported, "plugin loading is not enabled in this build (enable the `plugins` feature)")
	}
}

@(private)
mln_registry_builder_build :: proc(builder: mln_registry_builder, out_registry: ^mln_registry) -> Error {
	// Validate `out_registry` before consuming the inner builder so an
	// invalid out-pointer leaves the builder intact.
	out_handle(out_registry, "out_registry") or_return
	entry := handle_table_get(&builders, u64(builder)) or_return
	defer support.arc_release(entry)
	sync.guard(&entry.mutex)
	if entry.loading {
		return error_invalid_state("mln_registry_builder is currently loading a plugin")
	}
	pending, ok := entry.builder.?
	if !ok {
		return error_invalid_state("mln_registry_builder has already been built")
	}
	entry.builder = nil
	allocator := support.process_allocator()
	keep_alive := support.shared_slice_from_dynamic(entry.keep_alive, kept_registration_destroy, allocator)
	entry.keep_alive = {}
	built := mln_engine.registry_builder_build(pending)
	created := support.arc_create(
		Registry_Entry{registry = built, keep_alive = keep_alive},
		registry_entry_destroy,
		allocator,
	)
	handle := handle_table_insert(&registries, created) or_return
	out_registry^ = mln_registry(handle)
	return nil
}

// Disposes of `registry_`, as `mln_handle_dispose()` does. Runtimes made
// with it keep their own reference.
@(private, require_results)
registry_dispose :: proc(registry_: mln_registry) -> Error {
	retired := handle_table_retire(&registries, u64(registry_)) or_return
	support.arc_release(retired)
	return nil
}
