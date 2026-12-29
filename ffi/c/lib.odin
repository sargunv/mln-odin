// Package mln_ffi_c is mln-rs's C API, as a C library (`libmaplibre_native_c`,
// shared and static).
//
// The headers in `upstream/ffi/c/include` define the API. The `*_generated.odin` files
// come from them (tools/c_abi_gen): their types, the `proc "c"` shim that
// exports each function, and a stub for each function this package doesn't
// define, which fails with `MLN_STATUS_UNSUPPORTED`. To implement a function,
// define it in a hand-written file as `mln_x :: proc(..) -> Error` with the
// header's parameters but `out_diagnostic`, and regenerate; the shim's call
// then checks that signature. Tests of the API go in this package, and
// maplibre-native-ffi's ABI suite also runs against the library.
//
// Each header's functions live in the file of its name. The files the headers
// share hold the C-only rules: the exports' bodies (`export`), `handles`,
// struct versioning (`abi`), `buffer`s, `callback` registrations, `delivery`
// queues and `completion`s, the event batches that handlers receive (`events`),
// the headers' geometry values (`geo`), and the `parse_thread` that parses for
// callers that wait.
package mln_ffi_c

import mln_engine "mln:engine"
import "mln:support"

// An engine registry with what keeps it alive, such as registered plugin source
// callbacks.
//
// Keep it for as long as maps may instantiate plugin sources from the registry.
// Free it with `extracted_registry_destroy`.
Extracted_Registry :: distinct ^Registry_Entry // Strong.

extracted_registry_destroy :: proc(self: ^Extracted_Registry) {
	support.arc_release((^Registry_Entry)(self^))
	self^ = nil
}

// Returns a new strong reference to the engine registry; let go of it with
// `support.arc_release`.
@(require_results)
extracted_registry_registry :: proc(self: ^Extracted_Registry) -> ^mln_engine.Registry {
	return support.arc_clone(self^.registry)
}

// The engine registry of the `mln_registry` that `handle` names, with its
// plugin source callbacks for as long as the caller keeps what it gets. `ok` is
// false when `handle` names none.
//
// For test suites of this repository (`ffi/plugin_c`) that make a registry
// through the C plugin ABI and render with it in `tools/render_test`.
@(require_results)
extract_registry :: proc(handle: u64) -> (extracted: Extracted_Registry, ok: bool) {
	entry, err := registry_resolve(mln_registry(handle))
	return Extracted_Registry(entry), err == nil
}

// The log target of this package's events, which names the event that they are
// reported under (`logging_event`).
@(private)
LOG_TARGET_GENERAL :: "mln_c::general"
