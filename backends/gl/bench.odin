#+build !js
package mln_backends_gl

// How long the GPU took, for the benchmarks (`tools/bench`) to measure: the time GL took for
// the commands of each render pass, summed over every pass, from `GL_TIME_ELAPSED` queries.
// Measured once a process calls `measure_render_passes`, on the backends made after, where the
// context has the queries: desktop OpenGL 3.3, `ARB_timer_query`, or GL ES's
// `EXT_disjoint_timer_query`, and on a GPU: Mesa's CPU rasterizers report times that don't add
// up to the drawing they do. A build with the feature in which no one calls it measures
// nothing. Built only with `FEATURE_BENCH`; it isn't API.

@(require) import "base:runtime" // feature: bench
@(require) import "core:sync" // feature: bench
@(require) import "core:time" // feature: bench

when FEATURE_BENCH {
	// Whether the backends made now time their render passes.
	@(private = "file")
	counting: bool // atomic

	// The time of the passes the GPU has finished that nobody has taken yet.
	@(private = "file")
	pass_time: struct {
		mutex:    sync.Mutex,
		// nil until a backend times its passes.
		time:     Maybe(time.Duration), // guarded by mutex
		// Whether GL reported a disjoint operation, which leaves the time of the passes it ran
		// then unknown.
		disjoint: bool, // guarded by mutex
	}

	// Times the render passes of the backends made from now on, for `take_gpu_time` to take
	// after each frame.
	measure_render_passes :: proc() {
		sync.atomic_store_explicit(&counting, true, .Relaxed)
	}

	// Leaves the render passes of the backends made from now on untimed, where no one would
	// read the time and the queries would only cost work.
	leave_render_passes_untimed :: proc() {
		sync.atomic_store_explicit(&counting, false, .Relaxed)
	}

	// The time the GPU spent in the render passes it has finished since the last call, once the
	// backend has waited for them, or nil where no backend times its passes, and from when GL
	// first reported a disjoint operation on, such as a change of the GPU's clocks, which leaves
	// the time unknown.
	@(require_results)
	take_gpu_time :: proc() -> Maybe(time.Duration) {
		sync.mutex_guard(&pass_time.mutex)
		total := pass_time.time
		if total == nil || pass_time.disjoint {
			return nil
		}
		pass_time.time = time.Duration(0)
		return total
	}

	// A backend's time queries, one for each pass whose time hasn't come back.
	@(private)
	Timer :: struct {
		// Whether the context reports disjoint operations (GL ES).
		disjoint: bool,
		// `glGetQueryObjectui64v`, or OpenGL ES's extension's.
		read:     proc "c" (query, parameter: u32, value: [^]u64),
		// The query of the open pass; 0 for none.
		open:     u32, // Owned.
		// The queries of ended passes, in order.
		pending:  [dynamic]u32, // Owned.
		free:     [dynamic]u32, // Owned.
	}

	// The timer of a backend on `gl`, which is current, if the process measures and the context
	// has time queries, unless it draws on the CPU (`cpu_rasterizer`). Returns memory from
	// `allocator`; free it with `timer_destroy`.
	@(private)
	timer_make :: proc(gl: ^Gl, cpu_rasterizer: bool, allocator: runtime.Allocator) -> Maybe(Timer) {
		if !sync.atomic_load_explicit(&counting, .Relaxed) || cpu_rasterizer {
			return nil
		}
		disjoint := gl_has_extension(gl, "EXT_disjoint_timer_query")
		core := !gl.version.embedded && gl_version_at_least(gl.version, 3, 3)
		if !core && !disjoint && !gl_has_extension(gl, "ARB_timer_query") {
			return nil
		}
		read := gl.GetQueryObjectui64v if gl.GetQueryObjectui64v != nil else gl.GetQueryObjectui64vEXT
		if read == nil {
			return nil
		}
		sync.mutex_guard(&pass_time.mutex)
		if pass_time.time == nil {
			pass_time.time = time.Duration(0)
		}
		return Timer {
			disjoint = disjoint,
			read = read,
			pending = make([dynamic]u32, allocator),
			free = make([dynamic]u32, allocator),
		}
	}

	// Starts timing a pass, which `timer_end` stops.
	@(private)
	timer_begin :: proc(self: ^Timer, gl: ^Gl) {
		if self.open != 0 {
			return
		}
		reused: bool
		self.open, reused = pop_safe(&self.free)
		if !reused {
			self.open = gl_generate(gl.GenQueries)
		}
		if self.open != 0 {
			gl.BeginQuery(GL_TIME_ELAPSED, self.open)
		}
	}

	@(private)
	timer_end :: proc(self: ^Timer, gl: ^Gl) {
		if self.open != 0 {
			gl.EndQuery(GL_TIME_ELAPSED)
			append(&self.pending, self.open)
			self.open = 0
		}
	}

	// Adds up the passes whose times have come back, which they all have once GL has finished the
	// commands so far, as after a flush that waits or a readback.
	@(private)
	timer_collect :: proc(self: ^Timer, gl: ^Gl) {
		total: time.Duration
		// A query's result is available once those before it are.
		ready := 0
		for query in self.pending {
			available: u32
			gl.GetQueryObjectuiv(query, GL_QUERY_RESULT_AVAILABLE, &available)
			if available == 0 {
				break
			}
			nanoseconds: u64
			self.read(query, GL_QUERY_RESULT, &nanoseconds)
			total += time.Duration(nanoseconds)
			append(&self.free, query)
			ready += 1
		}
		remove_range(&self.pending, 0, ready)
		// Reading it clears it, though queries still pending may be affected too.
		disjoint := self.disjoint && gl_integer(gl, GL_GPU_DISJOINT) != 0
		sync.mutex_guard(&pass_time.mutex)
		if disjoint {
			pass_time.disjoint = true
		}
		if counted, times := &pass_time.time.?; times {
			counted^ += total
		}
	}

	// Deletes the queries, with the context current.
	@(private)
	timer_destroy :: proc(self: ^Timer, gl: ^Gl) {
		timer_end(self, gl)
		for query in self.pending {
			gl_delete(gl.DeleteQueries, query)
		}
		for query in self.free {
			gl_delete(gl.DeleteQueries, query)
		}
		delete(self.pending)
		delete(self.free)
		self^ = {}
	}
}
