package mln_backends_metal

// How long the GPU took, for the benchmarks (`tools/bench`) to measure: the
// time from each render pass's vertex stage starting to its fragment stage
// ending, summed over every pass, from timestamps that a counter sample
// buffer takes at the passes' stage boundaries. Measured once a process
// calls `measure_render_passes`, on the backends made after, where the
// device samples timestamps there, as Apple GPUs do. A build with the
// feature in which no one calls it measures nothing. Built only with
// `FEATURE_BENCH`; it isn't API.

@(require) import "base:intrinsics" // feature: bench
@(require) import "base:runtime" // feature: bench
@(require) import "core:sync" // feature: bench
@(require) import NS "core:sys/darwin/Foundation" // feature: bench
@(require) import "core:time" // feature: bench
@(require) import "mln:support" // feature: bench
@(require) import MTL "vendor:darwin/Metal" // feature: bench

when FEATURE_BENCH {
	// The passes one command buffer times at most; a pass past them goes
	// untimed.
	@(private = "file")
	PASSES :: 1024

	// What a sample that the GPU didn't take resolves to.
	@(private = "file")
	ERROR_VALUE :: max(u64)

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

	// Whether a pass ended before it began, which leaves the time unknown.
	@(private = "file")
	unknown: bool // atomic

	// Times the render passes of the backends made from now on, for
	// `take_gpu_time` to take after each frame.
	measure_render_passes :: proc() {
		sync.atomic_store_explicit(&counting, true, .Relaxed)
	}

	// Leaves the render passes of the backends made from now on
	// untimed, where no one would read the time and the samples would only
	// cost work.
	leave_render_passes_untimed :: proc() {
		sync.atomic_store_explicit(&counting, false, .Relaxed)
	}

	// The time the GPU spent in the render passes it has finished
	// since the last call, once the backend has waited for them, or nil where
	// no backend times its passes, and from the first pass that ended before
	// it began on, which leaves the time unknown.
	@(require_results)
	take_gpu_time :: proc() -> Maybe(time.Duration) {
		sync.mutex_lock(&pass_time.mutex)
		defer sync.mutex_unlock(&pass_time.mutex)
		if sync.atomic_load_explicit(&unknown, .Relaxed) {
			return nil
		}
		total := pass_time.time
		if total != nil {
			pass_time.time = time.Duration(0)
		}
		return total
	}

	// A counter sample buffer. Strong (+1).
	@(private = "file")
	Sample_Buffer :: ^MTL.CounterSampleBuffer

	// The timestamps of the CPU and the GPU, taken together.
	@(private = "file")
	Timer_Calibration :: struct {
		cpu: MTL.Timestamp,
		gpu: MTL.Timestamp,
	}

	// A sample buffer, and the passes it has begun.
	@(private = "file")
	Timer_Recording :: struct {
		samples: Sample_Buffer, // Strong (+1).
		passes:  int,
	}

	// A command buffer's number, its sample buffer, and how many passes it timed.
	@(private = "file")
	Timer_In_Flight :: struct {
		number:  u64,
		samples: Sample_Buffer, // Strong (+1).
		passes:  int,
	}

	// A backend's sample buffers: one for each command buffer in flight, with
	// the beginning and end of each of its render passes.
	@(private)
	Timer :: struct {
		device:      ^MTL.Device, // Strong (+1).
		timestamps:  ^MTL.CounterSet, // Strong (+1).
		// The CPU's and the GPU's timestamps when the timer was made, from
		// which a GPU tick's nanoseconds follow.
		calibration: Timer_Calibration,
		// The sample buffer of the command buffer being encoded, and the
		// passes it has begun.
		recording:   Maybe(Timer_Recording),
		// The sample buffers of committed command buffers, by number, and how
		// many passes each timed.
		in_flight:   [dynamic]Timer_In_Flight, // Owned.
		free:        [dynamic]Sample_Buffer, // Owned.
		allocator:   runtime.Allocator,
	}

	// The timer of a backend on `device`, if the process measures and the
	// device samples timestamps at the stages' boundaries. Returns memory
	// from `allocator`; free with `timer_destroy`.
	@(private)
	timer_make :: proc(device: ^MTL.Device, allocator := context.allocator) -> Maybe(Timer) {
		if !sync.atomic_load_explicit(&counting, .Relaxed) || !device->supportsCounterSampling(.AtStageBoundary) {
			return nil
		}
		name := MTL.CommonCounterSetTimestamp
		sets := device->counterSets()
		if sets == nil {
			return nil
		}
		timestamps: ^MTL.CounterSet
		for i in 0 ..< sets->count() {
			set := (^MTL.CounterSet)(sets->objectAtIndex(i))
			if set->name()->isEqualToString(name) {
				timestamps = set
				break
			}
		}
		if timestamps == nil {
			return nil
		}
		sync.mutex_lock(&pass_time.mutex)
		if pass_time.time == nil {
			pass_time.time = time.Duration(0)
		}
		sync.mutex_unlock(&pass_time.mutex)
		cpu, gpu := sample_timestamps(device)
		return Timer {
			device = device->retain(),
			timestamps = timestamps->retain(),
			calibration = {cpu, gpu},
			in_flight = make([dynamic]Timer_In_Flight, allocator),
			free = make([dynamic]Sample_Buffer, allocator),
			allocator = allocator,
		}
	}

	// Has the pass of `descriptor` sample its beginning and end, into the
	// sample buffer of the command buffer being encoded.
	@(private)
	timer_time :: proc(self: ^Timer, descriptor: ^MTL.RenderPassDescriptor) {
		if self.recording == nil {
			buffer, popped := pop_safe(&self.free)
			if !popped {
				buffer_descriptor := MTL.CounterSampleBufferDescriptor.alloc()->init()
				defer buffer_descriptor->release()
				buffer_descriptor->setCounterSet(self.timestamps)
				buffer_descriptor->setStorageMode(.Shared)
				// Two samples a pass, of 8 bytes each, fit in the 32 KiB that Metal
				// allows a sample buffer.
				buffer_descriptor->setSampleCount(NS.UInteger(2 * PASSES))
				made, err := self.device->newCounterSampleBufferWithDescriptor(buffer_descriptor)
				if err != nil || made == nil {
					return
				}
				buffer = made
			}
			self.recording = Timer_Recording{buffer, 0}
		}
		recording, recorded := &self.recording.?
		if !recorded || recording.passes >= PASSES {
			return
		}
		// Index 0 is in the attachment array's bounds, and the sample indexes in
		// the buffer's; each is written once in the command buffer. The other
		// stage boundaries keep their default, `MTLCounterDontSample`.
		attachment := descriptor->sampleBufferAttachments()->objectAtIndexedSubscript(0)
		attachment->setSampleBuffer(recording.samples)
		attachment->setStartOfVertexSampleIndex(NS.UInteger(2 * recording.passes))
		attachment->setEndOfFragmentSampleIndex(NS.UInteger(2 * recording.passes + 1))
		recording.passes += 1
	}

	// Notes that the command buffer being encoded was committed as number
	// `number`.
	@(private)
	timer_committed :: proc(self: ^Timer, number: u64) {
		if recording, ok := self.recording.?; ok {
			self.recording = nil
			append(&self.in_flight, Timer_In_Flight{number, recording.samples, recording.passes})
		}
	}

	// Adds up the passes of the command buffers up to number `finished`,
	// which have completed.
	@(private)
	timer_finished :: proc(self: ^Timer, finished: u64) {
		done := 0
		for entry in self.in_flight {
			if entry.number > finished {
				break
			}
			done += 1
		}
		if done == 0 {
			return
		}
		ticks: u64
		for entry in self.in_flight[:done] {
			buffer, passes := entry.samples, entry.passes
			// The range is in the buffer's bounds, and the command buffer that
			// sampled into it has completed.
			data := buffer->resolveCounterRange(NS._NSRange{location = 0, length = NS.UInteger(2 * passes)})
			if data != nil {
				// Metal resolves each timestamp sample to a u64.
				bytes := ([^]u8)(data->bytes())[:data->length()]
				for pass := 0; pass + 16 <= len(bytes); pass += 16 {
					start := intrinsics.unaligned_load((^u64)(&bytes[pass]))
					end := intrinsics.unaligned_load((^u64)(&bytes[pass + 8]))
					// A pass without draws has no vertex stage to sample.
					sampled :: proc(timestamp: u64) -> bool {
						return timestamp != ERROR_VALUE && timestamp != 0
					}
					if sampled(start) && sampled(end) {
						if end >= start {
							ticks += end - start
						} else {
							sync.atomic_store_explicit(&unknown, true, .Relaxed)
						}
					}
				}
			}
			append(&self.free, buffer)
		}
		remove_range(&self.in_flight, 0, done)
		cpu_then, gpu_then := self.calibration.cpu, self.calibration.gpu
		cpu, gpu := sample_timestamps(self.device)
		// The CPU's timestamps are in nanoseconds, and the GPU's in ticks of its
		// own.
		nanoseconds_per_tick := gpu > gpu_then ? f64(cpu - cpu_then) / f64(gpu - gpu_then) : 1.0
		nanoseconds := support.saturating_cast(u64, f64(ticks) * nanoseconds_per_tick)
		sync.mutex_lock(&pass_time.mutex)
		if total, ok := &pass_time.time.?; ok {
			total^ += time.Duration(nanoseconds)
		}
		sync.mutex_unlock(&pass_time.mutex)
	}

	@(private)
	timer_destroy :: proc(self: ^Timer) {
		self.device->release()
		self.timestamps->release()
		if recording, ok := self.recording.?; ok {
			recording.samples->release()
		}
		for entry in self.in_flight {
			entry.samples->release()
		}
		delete(self.in_flight)
		for buffer in self.free {
			buffer->release()
		}
		delete(self.free)
		self^ = {}
	}

	// The CPU's and the GPU's timestamps, sampled as close together as Metal
	// can.
	@(private = "file")
	sample_timestamps :: proc(device: ^MTL.Device) -> (cpu: MTL.Timestamp, gpu: MTL.Timestamp) {
		device->sampleTimestamps(&cpu, &gpu)
		return
	}
}
