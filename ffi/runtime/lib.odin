// Package mln_ffi_runtime has thread-safe handles over the engine's maps, which
// mirror the C API (`mln:ffi/c`) one to one.
//
// A `Runtime` owns a thread, and the file sources, cache and offline regions of
// its maps. Each `Map` lives on its runtime's thread, and its handle sends
// commands there: they run in the order sent, across the runtime and all its
// maps, and report through a `Reply`. A map publishes a
// `mln_engine.Map_Snapshot` after each command, which any thread reads without
// waiting, and the events of the runtime and its maps reach one handler in
// batches. Attaching a `mln_engine.Map_Target` with `map_attach_target` draws a
// map's frames offscreen or onto a surface, on the runtime's thread, or on the
// host's graphics thread through its `Driver_Work`.
//
// The synchronous, single-thread core that these handles drive is
// `mln_engine.Map`; `map_with_core` runs a task on it.
//
// Sessions render with the backends of the package's features: `metal`, on by
// default, where its platform has it. A session's `mln_engine.Target_Device`
// picks its backend.
package mln_ffi_runtime

// Other platforms have no backend here: there the package only has to compile.
when ODIN_OS == .Darwin {
	#assert(HAS_ANY_BACKEND, "mln_runtime renders with at least one backend: enable `metal`, `vulkan` or `gl`")
}

// The log targets of this package's events. The C API picks the event that it
// reports one under by its target (ffi/c/logging.odin).
@(private)
LOG_TARGET_GENERAL :: "mln_runtime::general"
@(private)
LOG_TARGET_CRASH :: "mln_runtime::crash"
@(private)
LOG_TARGET_RENDER :: "mln_runtime::render"
