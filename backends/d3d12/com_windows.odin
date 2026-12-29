package mln_backends_d3d12

// References to COM objects, and the errors of their calls.

import "core:fmt"
import "core:strings"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"

// Another reference to `object`, which may be nil. Release it with `com_release`.
@(private)
com_clone :: proc(object: ^$T) -> ^T {
	if object != nil {
		(^win32.IUnknown)(object)->AddRef()
	}
	return object
}

// Releases a reference and leaves nil. Nil is allowed.
@(private)
com_release :: proc(object: ^^$T) {
	if object^ != nil {
		(^win32.IUnknown)(object^)->Release()
		object^ = nil
	}
}

// The interface `T`, whose id is `uuid`, of `object`: a new reference, or nil where
// the object has none.
@(private)
@(require_results)
com_query :: proc(object: ^$O, $T: typeid, uuid: ^win32.IID) -> ^T {
	found: ^T
	if (^win32.IUnknown)(object)->QueryInterface(uuid, (^rawptr)(&found)) < 0 {
		return nil
	}
	return found
}

// The error of `what`, whose call returned `code`; nil where it succeeded. Its text
// lives in temp memory.
@(private)
@(require_results)
call_error :: proc(what: string, code: win32.HRESULT) -> mln_gfx.Gpu_Error {
	if code >= 0 {
		return nil
	}
	return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", what, hresult_text(code)))
}

// What `err` says. In temp memory.
@(private)
@(require_results)
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}
