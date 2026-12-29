package mln_engine// lint: os-token (only a browser has the console and the page's event loop)

import "base:runtime"
import "core:strings"
import "core:time"

import "mln:support"

// The browser build: what a WebAssembly module needs to run the engine in a
// page or a Web Worker. It is built for js_wasm64p32, and each instance has its
// own memory and one thread.
//
// - web_pump_js.odin: the module's work on the event loop of its thread. Its
//   queues and pools wake it, and it runs them in slices of a few milliseconds,
//   each a task of its own, so that input, worker replies and animation frames
//   get in between.
// - web.js: the JavaScript that the module imports as `mln_web`. sys/web/module.js
//   instantiates a module with it.
//
// Each instance's `main` calls `web_start` before anything else.

foreign import mln_web "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_web {
	// Writes a line to the console, at `level`.
	console_write :: proc(level: support.Level, text: [^]u8, size: i32) ---
	// Leaves the message of a panic in the global `mlnPanic`.
	panic_set :: proc(text: [^]u8, size: i32) ---
}

// Has the library's events and panics reach JavaScript: events of the level
// `Info` and above go to the console, and the message of a panic, which the
// console has too, to the global `mlnPanic`. A panic traps, and nothing may
// call into the instance after that. The panics are those of code whose context
// is `support.thread_context`'s.
web_start :: proc() {
	support.log_set_global(&console_subscriber)
	support.set_crash_hook(proc "contextless" (prefix, message: string, loc: runtime.Source_Code_Location) {
		text: [512]u8
		n := copy(text[:], prefix)
		if len(message) > 0 {
			n += copy(text[n:], ": ")
			n += copy(text[n:], message)
		}
		panic_set(raw_data(text[:]), i32(n))
	})
}

// Not written after start.
@(private = "file")
console_subscriber := support.Subscriber {
	enabled = proc(data: rawptr, level: support.Level, target: string) -> bool {
		return level >= .Info
	},
	event = proc(data: rawptr, event: ^support.Event) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		line := strings.builder_make(context.temp_allocator)
		strings.write_byte(&line, '[')
		strings.write_string(&line, event.target)
		strings.write_string(&line, "] ")
		support.event_write_line(&line, event^)
		console_write(event.level, raw_data(line.buf), i32(len(line.buf)))
	},
}

// The browser's network loading, whose requests follow `network`: its core's
// queue runs in the pump's slices until the source is destroyed, and in a slice
// of its own once a retry or a revalidation is due. Takes ownership of
// `network`, one strong reference. Returns a strong reference to memory from
// `allocator`; release it with `support.arc_release`.
@(private, require_results)
pump_online :: proc(network: ^Network_Status, allocator := context.allocator) -> ^Online_File_Source {
	Captures :: struct {
		queue: Online_Queue, // Owned.
		core:  Online_Core, // Owned.
	}
	online, queue_, core := online_file_source_local(network, allocator)
	queue_set_waker(&queue_, pump_waker())
	step := pump_add(support.closure_create(Captures{queue_, core}, proc(env: rawptr, deadline: time.Tick) -> bool {
				self := (^Captures)(env)
				pump_run_queue(&self.queue, &self.core, deadline)
				if queue_is_stopped(&self.queue) && !queue_has_pending(&self.queue) {
					queue_close(&self.queue)
					return false
				}
				pump_wake_for_timed(&self.queue)
				return true
			}, proc(self: ^Captures) {
				online_core_destroy(&self.core)
				queue_destroy(&self.queue)
			}, allocator))
	pump_step_detach(&step)
	return online
}

// Memory of `size` bytes that JavaScript fills and hands to an exported
// procedure, which frees it with `mln_js_free` or takes ownership of it, as memory
// from `support.process_allocator()`. Nil for a size of 0 or less.
@(export, private = "file")
mln_js_allocate :: proc "c" (size: i32) -> rawptr {
	context = support.thread_context(support.process_allocator())
	if size <= 0 {
		return nil
	}
	return raw_data(make([]u8, int(size)))
}

// Frees what `mln_js_allocate` returned. Nil is allowed.
@(export)
mln_js_free :: proc "c" (memory: rawptr) {
	context = support.thread_context(support.process_allocator())
	free(memory)
}
