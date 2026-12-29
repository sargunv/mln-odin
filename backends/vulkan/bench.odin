package mln_backends_vulkan

// How long the GPU took, for the benchmarks (`tools/bench`) to measure: the time from
// each render pass's beginning to its end, summed over every pass, from timestamp
// queries. Measured once a process calls `measure_render_passes`, on the backends made
// after, where the device's queue writes timestamps. A build with the feature in which
// no one calls it measures nothing. Built only with `FEATURE_BENCH`; it isn't API.

@(require) import "core:sync" // feature: bench
@(require) import "core:time" // feature: bench
@(require) import "mln:support" // feature: bench
@(require) import vk "vendor:vulkan" // feature: bench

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

	// The pool of the batch being recorded, and the passes it has begun.
	@(private = "file")
	Timer_Recording :: struct {
		pool:   vk.QueryPool, // Owned.
		passes: u32,
	}

	// The pool of a submission, by its serial, and how many passes it timed.
	@(private = "file")
	Timer_In_Flight :: struct {
		serial: u64,
		pool:   vk.QueryPool, // Owned.
		passes: u32,
	}

	// A backend's timestamp queries: a pool for each submission in flight, with the
	// beginning and end of each of its render passes.
	@(private)
	Timer :: struct {
		// The nanoseconds of one tick.
		period:    f64,
		// The bits of a timestamp that count.
		mask:      u64,
		recording: Maybe(Timer_Recording),
		in_flight: [dynamic]Timer_In_Flight, // Owned.
		free:      [dynamic]vk.QueryPool, // Owned.
		// The timestamps read back last, whose memory the next read reuses. Owned.
		values:    [dynamic]u64,
	}

	// The timer of a backend on `device`, if the process measures and the device's queue
	// writes timestamps. Returns memory from `allocator`; free it with `timer_destroy`.
	@(private)
	timer_make :: proc(device: ^Device, allocator := context.allocator) -> Maybe(Timer) {
		if !sync.atomic_load_explicit(&counting, .Relaxed) {
			return nil
		}
		shared := device.shared
		count: u32
		shared.instance.GetPhysicalDeviceQueueFamilyProperties(shared.physical_device, &count, nil)
		families := make([]vk.QueueFamilyProperties, int(count), context.temp_allocator)
		shared.instance.GetPhysicalDeviceQueueFamilyProperties(shared.physical_device, &count, raw_data(families))
		if shared.queue_family_index >= count {
			return nil
		}
		bits := families[shared.queue_family_index].timestampValidBits
		period := shared.properties.limits.timestampPeriod
		if bits == 0 || period <= 0 {
			return nil
		}
		sync.mutex_lock(&pass_time.mutex)
		if pass_time.time == nil {
			pass_time.time = time.Duration(0)
		}
		sync.mutex_unlock(&pass_time.mutex)
		return Timer {
			period = f64(period),
			mask = max(u64) if bits >= 64 else (u64(1) << bits) - 1,
			in_flight = make([dynamic]Timer_In_Flight, allocator),
			free = make([dynamic]vk.QueryPool, allocator),
			values = make([dynamic]u64, allocator),
		}
	}

	// Readies the pool of the batch being recorded in `command_buffer`, which is outside a
	// pass, taking one if the batch has none.
	@(private)
	timer_prepare :: proc(self: ^Timer, device: ^Vulkan_Device, command_buffer: vk.CommandBuffer) {
		if self.recording != nil {
			return
		}
		pool, reused := pop_safe(&self.free)
		if !reused {
			info := vk.QueryPoolCreateInfo {
				sType      = .QUERY_POOL_CREATE_INFO,
				queryType  = .TIMESTAMP,
				queryCount = 2 * PASSES,
			}
			if device.CreateQueryPool(device.handle, &info, nil, &pool) != .SUCCESS {
				return
			}
		}
		// Its last submission has finished.
		device.CmdResetQueryPool(command_buffer, pool, 0, 2 * PASSES)
		self.recording = Timer_Recording{pool, 0}
	}

	// Writes the beginning of the pass that `command_buffer` began last, after
	// `timer_prepare` while it was outside the pass.
	@(private)
	timer_begin :: proc(self: ^Timer, device: ^Vulkan_Device, command_buffer: vk.CommandBuffer) {
		if recording, ok := self.recording.?; ok && recording.passes < PASSES {
			device.CmdWriteTimestamp(command_buffer, {.TOP_OF_PIPE}, recording.pool, 2 * recording.passes)
		}
	}

	// Writes the end of the pass that `command_buffer` ended last.
	@(private)
	timer_end :: proc(self: ^Timer, device: ^Vulkan_Device, command_buffer: vk.CommandBuffer) {
		if recording, ok := &self.recording.?; ok && recording.passes < PASSES {
			device.CmdWriteTimestamp(command_buffer, {.BOTTOM_OF_PIPE}, recording.pool, 2 * recording.passes + 1)
			recording.passes += 1
		}
	}

	// Takes the batch's pool, which the submit of `serial` holds.
	@(private)
	timer_submitted :: proc(self: ^Timer, serial: u64) {
		if recording, ok := self.recording.?; ok {
			self.recording = nil
			append(&self.in_flight, Timer_In_Flight{serial, recording.pool, recording.passes})
		}
	}

	// Adds up the passes of the submits up to `serial`, which have finished.
	@(private)
	timer_finished :: proc(self: ^Timer, device: ^Vulkan_Device, serial: u64) {
		total: time.Duration
		kept := 0
		for submission in self.in_flight {
			if submission.serial > serial {
				self.in_flight[kept] = submission
				kept += 1
				continue
			}
			resize(&self.values, 2 * int(submission.passes))
			// The submission wrote both timestamps of each pass it counts.
			read := vk.Result.NOT_READY
			if submission.passes > 0 {
				read = device.GetQueryPoolResults(
					device.handle,
					submission.pool,
					0,
					2 * submission.passes,
					len(self.values) * size_of(u64),
					raw_data(self.values),
					size_of(u64),
					{._64},
				)
			}
			if read == .SUCCESS {
				ticks: u64
				for pass := 0; pass < len(self.values); pass += 2 {
					ticks += (self.values[pass + 1] - self.values[pass]) & self.mask
				}
				total += time.Duration(support.saturating_cast(i64, support.round(f64(ticks) * self.period)))
			}
			append(&self.free, submission.pool)
		}
		resize(&self.in_flight, kept)
		sync.mutex_guard(&pass_time.mutex)
		if sum, ok := &pass_time.time.?; ok {
			sum^ += total
		}
	}

	// Destroys the pools, once the device has finished with them.
	@(private)
	timer_destroy :: proc(self: ^Timer, device: ^Vulkan_Device) {
		if recording, ok := self.recording.?; ok {
			device.DestroyQueryPool(device.handle, recording.pool, nil)
		}
		for submission in self.in_flight {
			device.DestroyQueryPool(device.handle, submission.pool, nil)
		}
		delete(self.in_flight)
		for pool in self.free {
			device.DestroyQueryPool(device.handle, pool, nil)
		}
		delete(self.free)
		delete(self.values)
		self^ = {}
	}
}
