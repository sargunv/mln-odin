#+build darwin, linux, freebsd, openbsd, netbsd
package mln_support_testkit

// A process that can start no thread, for a test of what the library does then.

import "core:sync"
import "core:sys/posix"
import "core:testing"

// What `threads_exhaust` took of the process. It must stay where it is.
Exhausted_Threads :: struct {
	gate:    sync.Mutex, // Held while the threads wait.
	threads: [dynamic]posix.pthread_t,
	limit:   posix.rlimit, // Linux's, from before.
}

// Linux's RLIMIT_NPROC, which has no name in core:sys/posix: how many threads
// the user may have.
@(private = "file")
RLIMIT_NPROC :: posix.Resource(6)

// Keeps this process from starting a thread until `threads_restore`; false where
// the system has no limit to reach, as `require_service` is. As it holds for the
// whole process, the test runs in a child of its own.
//
// macOS limits the threads of a process, so it takes them all. Linux limits
// those of the user, and others need them, so there it lowers the process's own
// limit, which does nothing to a process of root.
threads_exhaust :: proc(t: ^testing.T, self: ^Exhausted_Threads, loc := #caller_location) -> bool {
	when ODIN_OS == .Linux {
		got := posix.getrlimit(RLIMIT_NPROC, &self.limit)
		none := posix.rlimit {
			rlim_max = self.limit.rlim_max,
		}
		testing.expect(t, got == .OK && posix.setrlimit(RLIMIT_NPROC, &none) == .OK, "the limit of threads", loc = loc)
	}
	sync.mutex_lock(&self.gate)
	attr: posix.pthread_attr_t
	posix.pthread_attr_init(&attr)
	defer posix.pthread_attr_destroy(&attr)
	SMALLEST_STACK :: 16 * 1024
	posix.pthread_attr_setstacksize(&attr, SMALLEST_STACK)
	refused: posix.Errno
	for refused == .NONE {
		thread: posix.pthread_t
		refused = posix.pthread_create(&thread, &attr, proc "c" (gate: rawptr) -> rawptr {
				sync.mutex_lock((^sync.Mutex)(gate))
				sync.mutex_unlock((^sync.Mutex)(gate))
				return nil
			}, &self.gate)
		if refused == .NONE {
			append(&self.threads, thread)
		}
	}
	testing.expect_value(t, refused, posix.Errno.EAGAIN, loc)
	return true
}

// Lets the process start threads again.
threads_restore :: proc(self: ^Exhausted_Threads) {
	when ODIN_OS == .Linux {
		posix.setrlimit(RLIMIT_NPROC, &self.limit)
	}
	sync.mutex_unlock(&self.gate)
	for thread in self.threads {
		posix.pthread_join(thread, nil)
	}
	delete(self.threads)
	self.threads = nil
}
