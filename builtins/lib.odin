// Package mln_builtins is what a map starts with: the style specification's
// layer types (layers_*.odin) and source types (sources_*.odin).
//
// `register_builtins` fills a `mln_engine.Registry_Builder` with them, the
// specification's expression functions and the built-in projections, and
// `registry` shares one registry of them all. The `map_*` procs add GeoJSON and
// image sources to a `mln_engine.Map` and change them, the `cluster_*` procs
// query a clustered source, and `Coalesced_Geo_Json` keeps the builds of
// GeoJSON data on other threads to the newest data of each source.
//
// The contracts that the types implement, the map and its placement, tiles and
// text shaping are `mln_engine`'s, and styles, expressions and the types'
// properties `mln_style`'s.
package mln_builtins

import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// The log targets of the layer types' events, which name the event that `mln_c`
// reports them under (ffi/c/logging.odin).
//
// Only the line layer logs under general.
@(private)
LOG_TARGET_GENERAL :: "mln_builtins::general"
// Only video sources and the line layer log under render.
@(private)
LOG_TARGET_RENDER :: "mln_builtins::render"
// Only the fill layer logs under style.
@(private)
LOG_TARGET_STYLE :: "mln_builtins::style"

// Adds the style specification's expression functions, layer types and
// source types, and built-in projections (`mercator`, `vertical-perspective`,
// `identity`) (`mln_engine.register_builtin_projections`). Fails for a name
// that an earlier call took, or a role that an earlier function has. The
// error lives in temp memory.
//
// An app that draws only some layer types can register those instead, each
// with its file's own proc (`fill_register`, ...), and only the source types
// it uses (`mln_engine.registry_builder_add_source_type`). Only the types it
// registers are linked into the app, and a style's layers of other types are
// left out of the map, with a warning.
register_builtins :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	mln_style.register_builtin_functions(&builder.functions) or_return
	mln_engine.register_builtin_projections(builder) or_return
	register_layer_types(builder) or_return
	return register_source_types(builder)
}

// The registry that `registry` shares, made by its first call from
// `support.process_allocator()` and never released.
@(private = "file")
shared_registry: struct {
	once:     sync.Once,
	registry: ^mln_engine.Registry, // Strong.
}

// The built-in registrations: what `register_builtins` adds. Every call
// returns the same value, built on the first: a registry never changes, so
// sharing it is a cache, and an app with registrations of its own still
// builds its registry with a `mln_engine.Registry_Builder`.
//
// A new strong reference; release it with `support.arc_release`.
@(require_results)
registry :: proc() -> ^mln_engine.Registry {
	sync.once_do(&shared_registry.once, proc() {
		context.allocator = support.process_allocator()
		builder := mln_engine.registry_builder_make()
		registered := register_builtins(&builder)
		assert(registered == nil, "the built-ins register into an empty builder")
		shared_registry.registry = mln_engine.registry_builder_build(builder)
	})
	return support.arc_clone(shared_registry.registry)
}
