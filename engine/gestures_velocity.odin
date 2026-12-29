package mln_engine


// Release velocities: the motion over the last 100 ms, divided by the time
// it took. An average can't point against the motion it averages, and it
// can't read a short flick as faster than it moved, which a least-squares
// fit does when the pointer brakes or speeds up just before the release.
//
// A release more than 40 ms after the last move has no velocity: the
// pointer held still.

// How far back the motion counts, in milliseconds.
@(private = "file")
HORIZON_MS :: f64(100.0)
// A release this long after the last move means the pointer stopped.
@(private = "file")
STOPPED_MS :: f64(40.0)

// One value's samples over time.
//
// Made with `velocity_tracker_default`; free it with
// `velocity_tracker_destroy`.
@(private)
Velocity_Tracker :: struct {
	// (time in milliseconds, value), oldest first: the samples of the last
	// `HORIZON_MS`, and the one before them, where the window starts.
	samples: [dynamic][2]f64, // Owned.
}

// A tracker without samples. Returns memory from `allocator`; free it with
// `velocity_tracker_destroy`.
@(private, require_results)
velocity_tracker_default :: proc(allocator := context.allocator) -> Velocity_Tracker {
	return {samples = make([dynamic][2]f64, allocator)}
}

@(private)
velocity_tracker_destroy :: proc(self: ^Velocity_Tracker) {
	delete(self.samples)
	self^ = {}
}

@(private)
velocity_tracker_reset :: proc(self: ^Velocity_Tracker) {
	clear(&self.samples)
}

@(private)
velocity_tracker_is_empty :: proc(self: ^Velocity_Tracker) -> bool {
	return len(self.samples) == 0
}

// Adds the value at `time_`. A sample at the newest one's time
// replaces it; one before it starts over.
@(private)
velocity_tracker_add :: proc(self: ^Velocity_Tracker, time_: f64, value: f64) {
	if count := len(self.samples); count > 0 {
		last := self.samples[count - 1][0]
		if time_ < last {
			clear(&self.samples)
		} else if time_ == last {
			pop(&self.samples)
		}
	}
	append(&self.samples, [2]f64{time_, value})
	velocity_tracker_trim(self, time_)
}

// Drops the samples before the window that ends at `time_`, but keeps
// where it starts.
@(private = "file")
velocity_tracker_trim :: proc(self: ^Velocity_Tracker, time_: f64) {
	keep := 0
	#reverse for sample, i in self.samples {
		if sample[0] <= time_ - HORIZON_MS {
			keep = i
			break
		}
	}
	remove_range(&self.samples, 0, keep)
}

// The value's rate of change per second at a release at `now`: its
// change since the window that ends at `now` starts, over the time
// since then. The time is what the samples span, which may be more than
// the window, so that sparse samples don't read up to a sample's worth
// fast.
@(private)
velocity_tracker_velocity :: proc(self: ^Velocity_Tracker, now: f64) -> f64 {
	if len(self.samples) == 0 {
		return 0.0
	}
	last := self.samples[len(self.samples) - 1]
	newest, end := last[0], last[1]
	if now - newest > STOPPED_MS {
		return 0.0
	}
	start := self.samples[0]
	#reverse for sample in self.samples {
		if sample[0] <= now - HORIZON_MS {
			start = sample
			break
		}
	}
	seconds := (now - start[0]) / 1000.0
	return (end - start[1]) / seconds if seconds > 0.0 else 0.0
}
