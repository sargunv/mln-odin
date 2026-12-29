package mln_backends_d3d12

// How long the GPU took, for the benchmarks (`tools/bench`) to measure: the time from
// each render pass's beginning to its end, summed over every pass, from timestamp
// queries. Measured once a process calls `measure_render_passes`, on the backends made
// after. A build with the feature in which no one calls it measures nothing. Built only
// with `FEATURE_BENCH`; it isn't API.

@(require) import "core:sync" // feature: bench
@(require) import "core:time" // feature: bench
@(require) import "mln:support" // feature: bench
@(require) import "mln:sys/platform" // feature: bench
@(require) import "vendor:directx/d3d12" // feature: bench

when FEATURE_BENCH {
	// The passes one submission times at most; a pass past them goes untimed.
	@(private = "file")
	PASSES :: 1024

	// Whether the backends made now time their render passes.
	@(private = "file")
	counting: bool // atomic

	// The time of the passes the GPU has finished that nobody has taken yet.
	@(private = "file")
	pass_time: struct {
		mutex: sync.Mutex,
		// nil until a backend times its passes.
		time:  Maybe(time.Duration), // guarded by mutex
	}

	// Times the render passes of the backends made from now on, for `take_gpu_time` to
	// take after each frame.
	measure_render_passes :: proc() {
		sync.atomic_store_explicit(&counting, true, .Relaxed)
	}

	// Leaves the render passes of the backends made from now on untimed, where no one
	// would read the time and the queries would only cost work.
	leave_render_passes_untimed :: proc() {
		sync.atomic_store_explicit(&counting, false, .Relaxed)
	}

	// The time the GPU spent in the render passes it has finished since the last call,
	// once the backend has waited for them, or nil where no backend times its passes.
	@(require_results)
	take_gpu_time :: proc() -> Maybe(time.Duration) {
		sync.mutex_guard(&pass_time.mutex)
		total := pass_time.time
		if total != nil {
			pass_time.time = time.Duration(0)
		}
		return total
	}

	// A submission's queries: the beginning and end of each of its passes, and the
	// readback memory they resolve into.
	@(private = "file")
	Queries :: struct {
		heap:     ^d3d12.IQueryHeap, // Owned: one reference.
		readback: ^d3d12.IResource, // Owned: one reference.
	}

	@(private = "file")
	queries_destroy :: proc(self: ^Queries) {
		com_release(&self.heap)
		com_release(&self.readback)
	}

	// The queries of the batch being recorded, and the passes it has begun.
	@(private = "file")
	Timer_Recording :: struct {
		queries: Queries, // Owned.
		passes:  u32,
	}

	// The queries of a submission, by its serial, and how many passes it timed.
	@(private = "file")
	Timer_In_Flight :: struct {
		serial:  u64,
		queries: Queries, // Owned.
		passes:  u32,
	}

	// A backend's timestamp queries: a set for each submission in flight.
	@(private)
	Timer :: struct {
		// The nanoseconds of one tick.
		period:    f64,
		recording: Maybe(Timer_Recording),
		in_flight: [dynamic]Timer_In_Flight, // Owned.
		free:      [dynamic]Queries, // Owned.
	}

	// The timer of a backend on `device` and its `queue_`, if the process measures and the
	// queue has a timestamp frequency. Returns memory from `allocator`; free it with
	// `timer_destroy`.
	//
	// With `MLN_D3D12_STABLE_POWER=1`, it holds the GPU's clocks steady while the device
	// lives, so that its times don't move as the GPU raises and lowers its clocks between
	// runs. That needs Windows' developer mode, without which D3D12 removes the device.
	@(private)
	timer_make :: proc(
		device: ^d3d12.IDevice,
		queue_: ^d3d12.ICommandQueue,
		allocator := context.allocator,
	) -> Maybe(Timer) {
		if !sync.atomic_load_explicit(&counting, .Relaxed) {
			return nil
		}
		if value, set := platform.environment_lookup("MLN_D3D12_STABLE_POWER", context.temp_allocator);
		   set && value == "1" {
			if code := device->SetStablePowerState(true); code < 0 {
				support.log_event(
					.Error,
					LOG_TARGET_RENDER,
					"D3D12 can't hold the GPU's clocks steady",
					{"error", hresult_text(code)},
				)
			}
		}
		frequency: u64
		if queue_->GetTimestampFrequency(&frequency) < 0 || frequency == 0 {
			return nil
		}
		sync.mutex_lock(&pass_time.mutex)
		if pass_time.time == nil {
			pass_time.time = time.Duration(0)
		}
		sync.mutex_unlock(&pass_time.mutex)
		return Timer {
			period = 1e9 / f64(frequency),
			in_flight = make([dynamic]Timer_In_Flight, allocator),
			free = make([dynamic]Queries, allocator),
		}
	}

	// Writes the beginning of a pass that `list` is about to begin, taking queries for the
	// batch if it has none.
	@(private)
	timer_begin :: proc(self: ^Timer, device: ^d3d12.IDevice, list: ^d3d12.IGraphicsCommandList) {
		if self.recording == nil {
			queries, found := pop_safe(&self.free)
			if !found {
				queries, found = queries_make(device)
			}
			if !found {
				return
			}
			self.recording = Timer_Recording{queries, 0}
		}
		if recording, ok := self.recording.?; ok && recording.passes < PASSES {
			list->EndQuery(recording.queries.heap, .TIMESTAMP, 2 * recording.passes)
		}
	}

	// Writes the end of the pass that `list` ended last.
	@(private)
	timer_end :: proc(self: ^Timer, list: ^d3d12.IGraphicsCommandList) {
		if recording, ok := &self.recording.?; ok && recording.passes < PASSES {
			list->EndQuery(recording.queries.heap, .TIMESTAMP, 2 * recording.passes + 1)
			recording.passes += 1
		}
	}

	// Resolves the batch's timestamps into its readback memory at the end of `list`,
	// outside a pass, and holds them for the submit of `serial`.
	@(private)
	timer_submit :: proc(self: ^Timer, list: ^d3d12.IGraphicsCommandList, serial: u64) {
		recording, ok := self.recording.?
		if !ok {
			return
		}
		self.recording = nil
		queries, passes := recording.queries, recording.passes
		if passes > 0 {
			list->ResolveQueryData(queries.heap, .TIMESTAMP, 0, 2 * passes, queries.readback, 0)
		}
		append(&self.in_flight, Timer_In_Flight{serial, queries, passes})
	}

	// Adds up the passes of the submits up to `serial`, which have finished.
	@(private)
	timer_finished :: proc(self: ^Timer, serial: u64) {
		total: time.Duration
		kept := 0
		for submission in self.in_flight {
			if submission.serial > serial {
				self.in_flight[kept] = submission
				kept += 1
				continue
			}
			// The batch has finished, which resolved its timestamps into the mapped range.
			readback := submission.queries.readback
			range := d3d12.RANGE {
				End = d3d12.SIZE_T(2 * submission.passes) * size_of(u64),
			}
			data: rawptr
			if submission.passes > 0 && readback->Map(0, &range, &data) >= 0 {
				ticks: u64
				for pass in ([^][2]u64)(data)[:submission.passes] {
					ticks += pass[1] - pass[0] if pass[1] > pass[0] else 0
				}
				total += time.Duration(support.saturating_cast(i64, support.round(f64(ticks) * self.period)))
				no_range: d3d12.RANGE
				readback->Unmap(0, &no_range)
			}
			append(&self.free, submission.queries)
		}
		resize(&self.in_flight, kept)
		sync.mutex_guard(&pass_time.mutex)
		if sum, ok := &pass_time.time.?; ok {
			sum^ += total
		}
	}

	// Frees the queries, once the device has finished with them.
	@(private)
	timer_destroy :: proc(self: ^Timer) {
		if recording, ok := &self.recording.?; ok {
			queries_destroy(&recording.queries)
		}
		for &submission in self.in_flight {
			queries_destroy(&submission.queries)
		}
		delete(self.in_flight)
		for &queries in self.free {
			queries_destroy(&queries)
		}
		delete(self.free)
		self^ = {}
	}

	// A query heap of a submission's timestamps, and readback memory for them.
	@(private = "file")
	queries_make :: proc(device: ^d3d12.IDevice) -> (queries: Queries, ok: bool) {
		defer if !ok {
			queries_destroy(&queries)
		}
		heap_desc := d3d12.QUERY_HEAP_DESC {
			Type  = .TIMESTAMP,
			Count = 2 * PASSES,
		}
		if device->CreateQueryHeap(&heap_desc, d3d12.IQueryHeap_UUID, (^rawptr)(&queries.heap)) < 0 {
			return
		}
		properties := d3d12.HEAP_PROPERTIES {
			Type = .READBACK,
		}
		desc := buffer_desc(2 * PASSES * size_of(u64))
		code := device->CreateCommittedResource(
			&properties,
			{},
			&desc,
			{.COPY_DEST},
			nil,
			d3d12.IResource_UUID,
			(^rawptr)(&queries.readback),
		)
		return queries, code >= 0
	}
}
