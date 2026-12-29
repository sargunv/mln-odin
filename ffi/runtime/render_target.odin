package mln_ffi_runtime

import "core:fmt"
import "core:strings"
import "mln:support"

// A callback that tells the host about something it should act on, such as
// frame results to drain. It runs on a library thread and must not block.
//
// A strong reference, nil: none; share one with `support.arc_clone`, let go of
// it with `support.arc_release`.
Wake :: ^support.Arc_Closure(proc(env: rawptr))

// Calls `wake`, then releases it. Takes ownership of the reference.
@(private)
run_wake :: proc(wake: Wake) {
	wake.closure.call(wake.closure.env)
	support.arc_release(wake)
}

// The thread that runs a render session's graphics work.
//
// derive(Debug)
Driver :: enum {
	// The runtime's thread.
	Core_Worker,
	// The host's graphics thread, which runs the work through the session's
	// `Driver_Work`.
	Caller_Thread,
}

// How a session attaches to its map. Free one that reaches no attach with
// `attach_options_destroy`.
Attach_Options :: struct {
	driver:           Driver,
	// Runs when frame results wait for `map_drain_frame_results`, and not
	// again until a drain takes them.
	frame_wake:       Wake, // Strong; nil: none.
	// Runs when the map has something new to draw, and not again until the
	// host demands a frame, or while the map has no target. A map without
	// one can have a frame pacer demand its frames instead
	// (`map_set_frame_pacer`).
	redraw_wake:      Wake, // Strong; nil: none.
	// Runs when a `Driver.Caller_Thread` session has work for
	// `driver_work_service`, and not again until a service starts.
	driver_work_wake: Wake, // Strong; nil: none.
}

// Shares the wakes. Free it with `attach_options_destroy`.
@(require_results)
attach_options_clone :: proc(self: ^Attach_Options) -> Attach_Options {
	return {
		driver = self.driver,
		frame_wake = support.arc_clone(self.frame_wake),
		redraw_wake = support.arc_clone(self.redraw_wake),
		driver_work_wake = support.arc_clone(self.driver_work_wake),
	}
}

attach_options_destroy :: proc(self: ^Attach_Options) {
	options := self^
	self^ = {}
	support.arc_release(options.frame_wake)
	support.arc_release(options.redraw_wake)
	support.arc_release(options.driver_work_wake)
}

// Writes the driver, and whether each wake is set.
attach_options_debug_format :: proc(b: ^strings.Builder, self: ^Attach_Options) {
	fmt.sbprintf(
		b,
		"AttachOptions {{ driver: %s, frame_wake: %t, redraw_wake: %t, driver_work_wake: %t }}",
		driver_debug_names[self.driver],
		self.frame_wake != nil,
		self.redraw_wake != nil,
		self.driver_work_wake != nil,
	)
}
