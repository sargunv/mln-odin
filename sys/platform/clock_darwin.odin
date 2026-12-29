package mln_sys_platform

import "core:sys/posix"
import "core:time"

// The time on a clock that never goes back, and that stands still while the
// system sleeps, as `CLOCK_MONOTONIC_RAW`, which `time.tick_now` reads, doesn't.
clock_now :: proc "contextless" () -> time.Tick {
	// macOS's `CLOCK_UPTIME_RAW` (<time.h>), which core:sys/posix doesn't name.
	CLOCK_UPTIME_RAW :: posix.Clock(8)
	now: posix.timespec
	posix.clock_gettime(CLOCK_UPTIME_RAW, &now)
	return time.Tick{_nsec = i64(now.tv_sec) * 1e9 + i64(now.tv_nsec)}
}
