package mln_support// lint: os-token (only a browser runs the module from JavaScript)

import "base:runtime"
import "core:strings"

// Memory that passes between the module and the JavaScript that runs it, whose side
// is the class `Module` of sys/web/module.js.
//
// What JavaScript answers later, it hands to an exported procedure (`mln_js_*`)
// with the pointer that its import was given, once.

// Memory of `size` bytes that JavaScript fills and hands to an exported
// procedure or returns from an import, which frees it with `mln_js_free` or takes
// ownership of it, as memory from `process_allocator()`. Nil for a size of 0
// or less.
@(export)
mln_js_allocate :: proc "c" (size: i32) -> rawptr {
	context = thread_context(process_allocator())
	if size <= 0 {
		return nil
	}
	return raw_data(make([]u8, int(size)))
}

// Frees what `mln_js_allocate` returned. Nil is allowed.
@(export)
mln_js_free :: proc "c" (memory: rawptr) {
	context = thread_context(process_allocator())
	free(memory)
}

// A copy of `text`, which it frees: what an import returned with
// `Module.putText`. `ok` is false for nil. Returns memory from `allocator`.
@(require_results)
js_text_take :: proc(text: cstring, allocator := context.allocator) -> (taken: string, ok: bool) {
	if text == nil {
		return "", false
	}
	defer mln_js_free(rawptr(text))
	return strings.clone(string(text), allocator), true
}

// The `size` bytes at `memory`, which JavaScript hands over, as an array that
// owns them.
@(require_results)
js_bytes_take :: proc(memory: [^]u8, size: i32) -> [dynamic]u8 {
	bytes := make([dynamic]u8, process_allocator())
	if memory != nil && size > 0 {
		(^runtime.Raw_Dynamic_Array)(&bytes)^ = {memory, int(size), int(size), process_allocator()}
	}
	return bytes
}
