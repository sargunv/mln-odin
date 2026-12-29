#+build !darwin
package mln_sys_platform

import "core:time"

// The time on a clock that never goes back.
clock_now :: time.tick_now // lint: clock (the clock that `clock_now` of style reads)
