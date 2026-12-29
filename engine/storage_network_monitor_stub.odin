#+build !darwin
#+build !js
#+build !windows
#+build !linux, linux:android
package mln_engine

// The network monitor of a platform without one.

import "base:runtime"
import "mln:support"

// Monitors nothing: releases `callback`, which it takes ownership of, and
// returns nil.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	support.arc_release(callback)
	return nil
}
