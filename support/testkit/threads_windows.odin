package mln_support_testkit

import "core:testing"

Exhausted_Threads :: struct {}

// See threads_unix.odin. Only memory limits a process's threads.
threads_exhaust :: proc(t: ^testing.T, self: ^Exhausted_Threads, loc := #caller_location) -> bool {
	return require_service(t, false, "a limit of threads", loc)
}

threads_restore :: proc(self: ^Exhausted_Threads) {}
