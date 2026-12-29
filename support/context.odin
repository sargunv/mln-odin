package mln_support

import "base:runtime"
import "core:c/libc"
import "core:strconv"
import "core:sync"

@(private = "file")
process_once: sync.Once
@(private = "file")
process_value: runtime.Allocator // written once, under process_once

// The allocator of what lives as long as the process: lazy globals, registries,
// interned tables and threads that outlive any caller. A test's tracking
// allocator is never charged for them. Fixed at its first use: what
// `set_process_allocator` installed before then, else `heap_allocator()`.
// Callable from any thread, before `context` is set.
process_allocator :: proc "contextless" () -> runtime.Allocator {
	sync.once_do(&process_once, proc "contextless" () {
		process_value = heap_allocator()
	})
	return process_value
}

// Makes `a` the process allocator, for a program that counts allocations, say.
// Only a program's `main` calls it, before anything uses the library. Returns
// false, changing nothing, once `process_allocator` has been read or another
// allocator installed. `a` should abort on allocation failure (wrap its backing
// with `abort_on_oom`) and must outlive every library thread.
set_process_allocator :: proc "contextless" (a: runtime.Allocator) -> (installed: bool) {
	Request :: struct {
		allocator: runtime.Allocator,
		installed: bool,
	}
	request := Request {
		allocator = a,
	}
	sync.once_do(&process_once, proc "contextless" (data: rawptr) {
			r := (^Request)(data)
			process_value = r.allocator
			r.installed = true
		}, &request)
	return request.installed
}

// The heap behind every root allocator: allocation failure aborts (oom.odin).
@(private = "file")
heap_root := Abort_On_Oom {
	backing = runtime.Allocator{procedure = runtime.heap_allocator_proc},
}

// The process heap wrapped by `abort_on_oom`: the root allocator of ffi/c's
// entry context, of program mains and of `process_allocator` by default.
// Callable from any thread, before `context` is set.
heap_allocator :: proc "contextless" () -> runtime.Allocator {
	return abort_on_oom(&heap_root)
}

// The context of every thread the library starts and of every foreign
// callback (`proc "c"`, Objective-C method or block, CF or dispatch callback,
// pthread-key destructor): `allocator` is the owner's stored allocator,
// failures (asserts, bounds and type-assertion checks, stubs) go through
// `crash`, and the temp allocator is this thread's, reset by the caller at
// its task boundaries.
thread_context :: proc "contextless" (allocator: runtime.Allocator) -> runtime.Context {
	c := runtime.default_context()
	c.allocator = allocator
	c.assertion_failure_proc = crash
	return c
}

// Reports a crash to the host before the process aborts: ffi/c installs the
// bridge that logs `MLN_LOG_EVENT_CRASH`. `prefix` is the failure's kind (an
// assert's, a bounds check's, `CRASH_PREFIX_OUT_OF_MEMORY`), `message` its
// text. It runs on the crashing thread, at most once per thread, and must not
// allocate from the allocator that failed.
Crash_Hook :: #type proc "contextless" (prefix, message: string, loc: runtime.Source_Code_Location)

@(private = "file")
crash_hook: Crash_Hook // atomic

@(private = "file", thread_local)
crashing: bool // this thread is in `crash`; a crash inside the hook skips it

// Installs the crash hook (nil removes it) and returns the previous one.
set_crash_hook :: proc "contextless" (hook: Crash_Hook) -> (previous: Crash_Hook) {
	return sync.atomic_exchange_explicit(&crash_hook, hook, .Acq_Rel)
}

// `context.assertion_failure_proc` of library code: a bug is reported and ends
// the process. Writes `<file>(<line>:<column>) <prefix>: <message>` to stderr
// in one write (the platform's log), calls the crash hook unless this thread is
// already inside it, then `abort()`s. Never returns; allocates nothing.
crash :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	line: Crash_Text
	crash_text_string(&line, loc.file_path)
	crash_text_string(&line, "(")
	crash_text_int(&line, int(loc.line))
	crash_text_string(&line, ":")
	crash_text_int(&line, int(loc.column))
	crash_text_string(&line, ") ")
	crash_text_string(&line, prefix)
	if len(message) > 0 {
		crash_text_string(&line, ": ")
		crash_text_string(&line, message)
	}
	line.buf[min(line.n, len(line.buf) - 1)] = '\n'
	line.n = min(line.n + 1, len(line.buf))
	// lint: stderr (platform log)
	runtime.print_string(string(line.buf[:line.n]))
	if !crashing {
		crashing = true
		if hook := sync.atomic_load_explicit(&crash_hook, .Acquire); hook != nil {
			hook(prefix, message, loc)
		}
	}
	libc.abort()
}

// A fixed buffer for crash text, which can't allocate; text past its end is
// cut off (`fmt.bprintf` would leave out the whole message that doesn't fit).
@(private)
Crash_Text :: struct {
	buf: [2048]u8,
	n:   int, // bytes used
}

@(private)
crash_text_string :: proc "contextless" (t: ^Crash_Text, s: string) {
	t.n += copy(t.buf[t.n:], s)
}

@(private)
crash_text_int :: proc(t: ^Crash_Text, v: int) {
	digits: [20]u8 // the longest, `min(i64)`, fills it
	crash_text_string(t, strconv.write_int(digits[:], i64(v), 10))
}
