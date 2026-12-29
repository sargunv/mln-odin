package mln_ffi_c

import "base:runtime"
import "core:sync"
import "mln:support"

// What every status-returning C entry point shares: what turns an `Error` into
// an `mln_status` and a diagnostic, the scopes in which a thread may not call
// back into the library, and the context of an entry point.
//
// exports_generated.odin holds a shim for every header function. The shim
// installs the library's log subscriber first, if it isn't yet. It fails with
// `MLN_STATUS_INVALID_STATE`, without running the body, inside a
// `Forbid_Reentry` scope. The body is the hand-written proc of the function's
// name: it returns an `Error`, and starts with a `require_non_null` for each
// pointer that it can't do without. Then the shim writes the error's message to
// `out_diagnostic`, or clears it on success, and returns the status (`finish`).
// A panic ends the process.

// Fails with "<name> must not be null". `name` is the C parameter's name.
@(private, require_results)
require_non_null :: proc(pointer: rawptr, name: string) -> Error {
	if pointer == nil {
		return error_invalid_argumentf("%s must not be null", name)
	}
	return nil
}

// Writes `result`'s diagnostic, an empty one on success, and returns its
// status.
//
// `out_diagnostic` is as `write` takes it.
@(private, require_results)
finish :: proc(out_diagnostic: ^mln_diagnostic, result: Error) -> mln_status {
	if result == nil {
		write(out_diagnostic, "")
		return .OK
	}
	write(out_diagnostic, result.message)
	return error_status(result)
}

@(private = "file", thread_local)
reentry_refusal: Maybe(string) // Borrowed: a constant, or valid until the scope ends.

// A scope around a host callback that must not call back into the library,
// because the thread holds something that the call could need again, such as
// a lock that isn't reentrant. Until it ends, every status-returning entry
// point on this thread fails with `MLN_STATUS_INVALID_STATE` and its
// diagnostic.
//
// The scope belongs to the thread that entered it.
@(private)
Forbid_Reentry :: struct {
	previous: Maybe(string),
}

// Enters the scope, which ends with the caller's block:
//
//     forbid_reentry_enter(REENTRY)
//     callback(user_data)
//
// `diagnostic` is borrowed: a constant.
@(private, deferred_out = forbid_reentry_destroy)
forbid_reentry_enter :: proc(diagnostic: string) -> Forbid_Reentry {
	slot := &reentry_refusal
	previous := slot^
	slot^ = diagnostic
	return Forbid_Reentry{previous = previous}
}

// Ends the scope. `forbid_reentry_enter` defers it.
@(private)
forbid_reentry_destroy :: proc(self: Forbid_Reentry) {
	reentry_refusal = self.previous
}

// The failure of a call inside a `Forbid_Reentry` scope, if any.
@(private, require_results)
refusal :: proc() -> Error {
	diagnostic_, forbidden := reentry_refusal.?
	return error_invalid_state(diagnostic_) if forbidden else nil
}

// What a `proc "c"` of the library needs before it can run Odin code.

// The context of every entry point. Odin passes the context implicitly to
// every Odin proc, and a `proc "c"` called from C has none, so each export
// makes this one before calling Odin code. It needs no setup on the calling
// thread, so a thread the host created works as well as one of the library's.
// Its `temp_allocator` is the thread's scratch arena, which `scratch_guard`
// rewinds when the export returns.
@(private, require_results)
entry_context :: proc "contextless" () -> runtime.Context {
	c := library_context()
	context = c
	if arena := thread_scratch(); arena != nil {
		c.temp_allocator = runtime.arena_allocator(arena)
	}
	return c
}

// The library's context without a scratch arena, for a thread that the
// library starts and for a callback on one that the system starts:
// allocations come from the process allocator, and a bug ends the process
// through `support.crash`, whose hook tells the host.
@(private, require_results)
library_context :: proc "contextless" () -> runtime.Context {
	ensure_runtime()
	return support.thread_context(support.process_allocator())
}

// The startup of the Odin runtime: global variables whose values need code,
// and `@(init)` procs. A dylib runs it from its -init entry point. A static
// library has no hook of its own, so its first entry point runs it.
@(private = "file")
startup_once: sync.Once

@(private = "file")
ensure_runtime :: proc "contextless" () {
	when ODIN_BUILD_MODE == .Static || ODIN_BUILD_MODE == .Object {
		sync.once_do(&startup_once, proc "contextless" () {
			context = runtime.default_context()
			runtime._startup_runtime()
		})
	}
}

// Each thread's scratch arena: the context's `temp_allocator` in an entry
// point, emptied as each call ends. A thread destructor frees it, on threads
// the host created too; a call that comes later on that thread, from another
// destructor, makes a new one. The destructor also has the thread's exit free
// the temp arenas that core:os keeps for each thread that calls it.
@(private = "file")
SCRATCH_BLOCK_SIZE :: 16 * 1024

@(private = "file", thread_local)
scratch: ^runtime.Arena // Owned; nil until the thread's first call.

// The calling thread's scratch arena, or nil when it can't have one: an entry
// point then uses the runtime's own temp allocator.
@(private = "file", require_results)
thread_scratch :: proc() -> ^runtime.Arena {
	if scratch != nil {
		return scratch
	}
	arena := new(runtime.Arena, support.heap_allocator())
	if runtime.arena_init(arena, SCRATCH_BLOCK_SIZE, support.heap_allocator()) != nil {
		free(arena, support.heap_allocator())
		return nil
	}
	scratch = arena
	support.thread_destructor_register({
		run = proc(_: rawptr) {
			runtime.arena_destroy(scratch)
			free(scratch, support.heap_allocator())
			scratch = nil
		},
	})
	return arena
}

// Rewinds the scratch arena when the calling scope ends. Use it as a
// statement at the top of an entry point.
@(private, deferred_out = scratch_end)
scratch_guard :: proc() -> runtime.Arena_Temp {
	if context.temp_allocator.procedure == runtime.arena_allocator_proc {
		return runtime.arena_temp_begin((^runtime.Arena)(context.temp_allocator.data))
	}
	return {}
}

@(private = "file")
scratch_end :: proc(temp: runtime.Arena_Temp) {
	if temp.arena != nil {
		runtime.arena_temp_end(temp)
	}
}
