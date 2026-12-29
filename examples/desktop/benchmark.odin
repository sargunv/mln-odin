package mln_examples_desktop

// The benchmark mode (`--benchmark`): the camera path of a Frame scenario of
// the benchmarks (tools/bench, mln_bench_workload), drawn in the window over
// the benchmarks' fixture snapshot, lap after lap, then a summary of the
// frames' times on standard output.
//
// The headless scenario measures a frame's work; this measures what a user
// sees of it: the frames a window presents, with the backend's surface and
// the display's compositor in the way. The map loads the path's start, then
// each frame jumps the camera to the path's next point. Frames come as fast
// as the surface takes them, with nothing on the network, no cache database
// and no system fonts, so that two runs on one machine draw the same frames.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import "mln:support"
import mln_bench_workload "mln:tools/bench/workload"

// The system, as the summary names it.
@(private = "file")
OS :: "macos" when ODIN_OS == .Darwin else "linux" when ODIN_OS == .Linux else "unknown"
// The processor, as the summary names it.
@(private = "file")
ARCH :: "aarch64" when ODIN_ARCH == .arm64 else "x86_64" when ODIN_ARCH == .amd64 else "unknown"

// What the benchmark mode draws, and the frames it has timed.
//
// Free it with `benchmark_destroy`.
@(private)
Benchmark :: struct {
	path:        mln_bench_workload.Path,
	snapshot:    mln_bench_workload.Snapshot, // Owned.
	// The camera of the path's frame with this index.
	camera:      support.Closure(proc(env: rawptr, frame: int) -> mln_engine.Camera_Options), // Owned.
	// The frames to time: every lap's, or nil to draw until the window
	// closes.
	frames:      Maybe(int),
	// Whether the map has drawn the path's start loaded and settled, and
	// frames are timed.
	measuring:   bool,
	// The path's frames demanded since the timing began.
	demanded:    int,
	// The token of the first demand of a timed frame.
	first_token: Maybe(u64),
	// When the last timed frame came.
	last:        Maybe(time.Tick),
	// The time between each timed frame and the one before it.
	intervals:   [dynamic]time.Duration, // Owned.
	// Timed frames that showed something not yet loaded.
	incomplete:  int,
}

@(private)
benchmark_destroy :: proc(self: ^Benchmark) {
	mln_bench_workload.snapshot_destroy(&self.snapshot)
	support.closure_destroy(&self.camera)
	delete(self.intervals)
	self^ = {}
}

// `laps` of `path` over the installed snapshot, or laps until the
// window closes for 0. Fails when the snapshot isn't installed.
//
// Returns memory from `allocator`; free it with `benchmark_destroy`. The error
// text lives in temp memory.
@(private, require_results)
benchmark_make :: proc(
	path: mln_bench_workload.Path,
	laps: int,
	allocator := context.allocator,
) -> (
	benchmark: Benchmark,
	err: Maybe(string),
) {
	snapshot := mln_bench_workload.snapshot_find(allocator) or_return
	camera := support.closure_create(
		mln_bench_workload.path_camera(path, &snapshot),
		proc(env: rawptr, frame: int) -> mln_engine.Camera_Options {
			return mln_bench_workload.path_camera_call((^mln_bench_workload.Path_Camera)(env)^, frame)
		},
		allocator = allocator,
	)
	frames: Maybe(int)
	if laps > 0 {
		frames = laps * mln_bench_workload.FRAMES
	}
	benchmark = {
		path      = path,
		snapshot  = snapshot,
		camera    = camera,
		frames    = frames,
		intervals = make([dynamic]time.Duration, allocator),
	}
	return benchmark, nil
}

// The asset path that resolves the style's `asset://` URLs. Borrowed: valid
// until the benchmark is destroyed.
@(private, require_results)
benchmark_asset_path :: proc(self: ^Benchmark) -> string {
	return self.snapshot.dir
}

// The style the path is drawn over, as JSON.
//
// Fails as `mln_bench_workload.path_style` does. Returns memory from
// `allocator`; the error text lives in temp memory.
@(private, require_results)
benchmark_style :: proc(self: ^Benchmark, allocator := context.allocator) -> (style: string, err: Maybe(string)) {
	return mln_bench_workload.path_style(self.path, &self.snapshot, allocator)
}

// The camera at the path's start.
@(private, require_results)
benchmark_start :: proc(self: ^Benchmark) -> mln_engine.Camera_Options {
	return self.camera.call(self.camera.env, 0)
}

@(private, require_results)
benchmark_name :: proc(self: ^Benchmark) -> string {
	return mln_bench_workload.path_name(self.path)
}

// The camera of the next frame to demand, with the demand's `token`,
// once the timing has begun.
@(private, require_results)
benchmark_next_camera :: proc(self: ^Benchmark, token: u64) -> (camera: mln_engine.Camera_Options, ok: bool) {
	if !self.measuring {
		return {}, false
	}
	if self.first_token == nil {
		self.first_token = token
	}
	lap := self.demanded / mln_bench_workload.FRAMES
	frame := self.demanded % mln_bench_workload.FRAMES
	// The street path ends where it starts; the globe's turns back.
	if self.path == .Globe && lap % 2 == 1 {
		frame = mln_bench_workload.FRAMES - frame
	}
	self.demanded += 1
	return self.camera.call(self.camera.env, frame), true
}

// Takes a rendered frame of the demand of `origin`, which came `at`, showed
// everything loaded if `complete`, and left transitions running, such as
// symbols fading in, if `animating`. The timing begins after the first
// frame of the path's start that is complete with nothing to animate.
// Returns whether the benchmark has timed all its frames.
@(private, require_results)
benchmark_rendered :: proc(
	self: ^Benchmark,
	origin: mln_engine.Demand_Origin,
	at: time.Tick,
	complete: bool,
	animating: bool,
) -> bool {
	token, from_host := origin.(u64)
	first, has_first := self.first_token.?
	timed := from_host && has_first && token >= first
	if !timed {
		self.measuring |= complete && !animating
		return false
	}
	last, has_last := self.last.?
	self.last = at
	if has_last {
		append(&self.intervals, time.tick_diff(last, at))
		if !complete {
			self.incomplete += 1
		}
	}
	frames, limited := self.frames.?
	return limited && len(self.intervals) >= frames
}

// What the benchmark timed, with `window`, a description of the window
// and its backend. Returns memory from `allocator`.
@(private, require_results)
benchmark_summary :: proc(self: ^Benchmark, window: string, allocator := context.allocator) -> string {
	laps := f64(len(self.intervals)) / f64(mln_bench_workload.FRAMES)
	b := strings.builder_make(allocator)
	fmt.sbprintf(
		&b,
		"benchmark: %s path, %d frames timed (%.1f laps of %d), fixture snapshot %s\n",
		mln_bench_workload.path_name(self.path),
		len(self.intervals),
		laps,
		mln_bench_workload.FRAMES,
		self.snapshot.manifest.snapshot,
	)
	fmt.sbprintf(&b, "  on %s %s, %s\n", OS, ARCH, window)
	if len(self.intervals) == 0 {
		strings.write_string(&b, "  no frames timed: the map never finished loading the path's start")
		return strings.to_string(b)
	}
	sorted := slice.clone(self.intervals[:], context.temp_allocator)
	support.sort_unstable(sorted)
	total: time.Duration
	for interval in sorted {
		total += interval
	}
	mean := total / time.Duration(len(sorted))
	ms :: proc(duration: time.Duration) -> f64 {
		return time.duration_seconds(duration) * 1000
	}
	percentile :: proc(sorted: []time.Duration, p: f64) -> time.Duration {
		return sorted[clamp(support.saturating_cast(int, math.ceil(p * f64(len(sorted)))), 1, len(sorted)) - 1]
	}
	fmt.sbprintf(
		&b,
		"  time between frames: mean %.2f ms (%.0f fps), p50 %.2f ms, p90 %.2f ms, p99 %.2f ms, max %.2f ms\n",
		ms(mean),
		f64(len(sorted)) / time.duration_seconds(total),
		ms(percentile(sorted, 0.5)),
		ms(percentile(sorted, 0.9)),
		ms(percentile(sorted, 0.99)),
		ms(sorted[len(sorted) - 1]),
	)
	fmt.sbprintf(&b, "  frames that showed something not yet loaded: %d", self.incomplete)
	return strings.to_string(b)
}
