package mln_tools_bench

// The process-wide readings a measurement takes: the heap through
// `counting_allocator`, which `main` installs; the instructions every
// thread of the process retired, where the system counts them; and the
// process's CPU time.

import "base:runtime"

import "core:c/libc"
import "core:sync"
@(require) import "core:sys/posix"
@(require) import win32 "core:sys/windows"
import "core:time"

@(require) import mln_d3d12 "mln:backends/d3d12" // feature: bench
@(require) import mln_mtl "mln:backends/metal" // feature: bench
@(require) import mln_vulkan "mln:backends/vulkan" // feature: bench
@(require) import "mln:sys/darwin"

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	// `RUSAGE_INFO_V4` of `<libproc.h>`: `proc_pid_rusage` fills a
	// `darwin.rusage_info_v4`.
	@(private = "file")
	RUSAGE_INFO_V4 :: i32(4)

	@(private = "file", default_calling_convention = "c")
	foreign libsystem {
		// core:sys/darwin's, which only `_darwin.odin` files import. 0 on success.
		proc_pid_rusage :: proc(pid: posix.pid_t, flavor: i32, buffer: rawptr) -> i32 ---
	}
}

// How many allocations there have been.
@(private = "file")
allocation_count: u64 // atomic

// The bytes they asked for.
@(private = "file")
allocated_bytes: u64 // atomic

// The bytes live now.
@(private = "file")
live_bytes: i64 // atomic

// The most bytes live at once since `reset_peak`.
@(private = "file")
peak_bytes: i64 // atomic

// The C heap, counting the allocations of every thread, the bytes they ask for,
// and the most bytes live at once since `reset_peak`. A reallocation counts as
// an allocation of its new size.
//
// `main` installs it as its context's allocator and as
// `support.process_allocator`, from which every thread allocates. It calls the C
// heap itself, and not through `support.heap_allocator`, so that counting adds
// few instructions to the ones a scenario measures. A failed allocation ends the
// process. Callable from any thread.
@(private, require_results)
counting_allocator :: proc() -> runtime.Allocator { 	// lint: static-getter (its procedure is private)
	return {procedure = counting_allocator_proc}
}

// What stands in front of the bytes given out, as `free` doesn't give an
// allocator their size.
@(private = "file")
Block_Header :: struct {
	size:   int, // the bytes asked for
	offset: int, // from the start of the C heap's block to the bytes given out
}

// What the C heap aligns every block to. A header keeps it.
@(private = "file")
HEAP_ALIGNMENT :: size_of(Block_Header)

@(private = "file")
counting_allocator_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		return block_alloc(size, alignment, mode == .Alloc), nil
	case .Free:
		if old_memory != nil {
			header := block_header(old_memory)
			sync.atomic_sub_explicit(&live_bytes, i64(header.size), .Relaxed)
			libc.free(block_start(old_memory))
		}
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			return block_alloc(size, alignment, mode == .Resize), nil
		}
		return block_resize(old_memory, size, alignment, mode == .Resize), nil
	case .Query_Features:
		if set := (^runtime.Allocator_Mode_Set)(old_memory); set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	case .Free_All, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, .Mode_Not_Implemented
}

@(private = "file", require_results)
block_header :: proc(ptr: rawptr) -> ^Block_Header {
	return &([^]Block_Header)(ptr)[-1]
}

// The C heap's block that the bytes at `ptr` are in.
@(private = "file", require_results)
block_start :: proc(ptr: rawptr) -> rawptr {
	return rawptr(uintptr(ptr) - uintptr(block_header(ptr).offset))
}

@(private = "file", require_results)
block_alloc :: proc(size, alignment: int, zeroed: bool) -> []byte {
	record(i64(size))
	offset := size_of(Block_Header)
	// The bytes of a stricter alignment begin within `alignment` past the header.
	taken := offset + size if alignment <= HEAP_ALIGNMENT else offset + alignment + size
	block := libc.calloc(1, uint(taken)) if zeroed else libc.malloc(uint(taken))
	ensure(block != nil, "out of memory")
	if alignment > HEAP_ALIGNMENT {
		start := uintptr(block)
		offset = int(runtime.align_forward_uintptr(start + size_of(Block_Header), uintptr(alignment)) - start)
	}
	return block_bytes(block, offset, size)
}

// With `zeroed`, the bytes past the block's old size are zero.
@(private = "file", require_results)
block_resize :: proc(ptr: rawptr, size, alignment: int, zeroed: bool) -> []byte {
	header := block_header(ptr)^
	sync.atomic_sub_explicit(&live_bytes, i64(header.size), .Relaxed)
	if alignment > HEAP_ALIGNMENT || header.offset != size_of(Block_Header) {
		// The C heap may move the block to where the bytes are aligned differently.
		bytes_ := block_alloc(size, alignment, zeroed)
		copy(bytes_, ([^]byte)(ptr)[:header.size])
		libc.free(block_start(ptr))
		return bytes_
	}
	record(i64(size))
	block := libc.realloc(block_start(ptr), uint(size_of(Block_Header) + size))
	ensure(block != nil, "out of memory")
	bytes_ := block_bytes(block, size_of(Block_Header), size)
	if zeroed && size > header.size {
		runtime.mem_zero(&bytes_[header.size], size - header.size)
	}
	return bytes_
}

// The bytes given out of `block`, their header written.
@(private = "file", require_results)
block_bytes :: proc(block: rawptr, offset, size: int) -> []byte {
	ptr := ([^]byte)(block)[offset:]
	block_header(ptr)^ = {size, offset}
	return ptr[:size]
}

@(private = "file")
record :: proc(size: i64) {
	sync.atomic_add_explicit(&allocation_count, 1, .Relaxed)
	sync.atomic_add_explicit(&allocated_bytes, u64(size), .Relaxed)
	live := sync.atomic_add_explicit(&live_bytes, size, .Relaxed) + size
	// Keeps the greater of the two.
	peak_ := sync.atomic_load_explicit(&peak_bytes, .Relaxed)
	for peak_ < live {
		seen, stored := sync.atomic_compare_exchange_weak_explicit(&peak_bytes, peak_, live, .Relaxed, .Relaxed)
		if stored {
			break
		}
		peak_ = seen
	}
}

// What the heap has seen so far.
@(private)
Heap :: struct {
	allocations: u64,
	allocated:   u64,
	live:        i64,
}

@(private, require_results)
heap :: proc() -> Heap {
	return {
		allocations = sync.atomic_load_explicit(&allocation_count, .Relaxed),
		allocated = sync.atomic_load_explicit(&allocated_bytes, .Relaxed),
		live = sync.atomic_load_explicit(&live_bytes, .Relaxed),
	}
}

// Starts the peak over from the bytes live now.
@(private)
reset_peak :: proc() {
	sync.atomic_store_explicit(&peak_bytes, sync.atomic_load_explicit(&live_bytes, .Relaxed), .Relaxed)
}

// The most heap bytes live at once since `reset_peak`.
@(private, require_results)
peak :: proc() -> i64 {
	return sync.atomic_load_explicit(&peak_bytes, .Relaxed)
}

when ODIN_OS == .Windows {
	// A FILETIME counts 100 ns intervals.
	@(private = "file", require_results)
	filetime_ticks :: proc(filetime: win32.FILETIME) -> i64 {
		return i64(filetime.dwHighDateTime) << 32 | i64(filetime.dwLowDateTime)
	}
}

// The CPU time of every thread of the process so far. Windows adds to it a clock
// tick at a time (15.625 ms by default).
@(private, require_results)
process_cpu :: proc() -> time.Duration {
	when ODIN_OS == .Windows {
		creation, exit, kernel, user: win32.FILETIME
		got := win32.GetProcessTimes(win32.GetCurrentProcess(), &creation, &exit, &kernel, &user)
		ensure(bool(got), "GetProcessTimes")
		return time.Duration(100 * (filetime_ticks(kernel) + filetime_ticks(user)))
	} else {
		time_: posix.timespec
		status := posix.clock_gettime(.PROCESS_CPUTIME_ID, &time_)
		ensure(status == .OK, "clock_gettime(CLOCK_PROCESS_CPUTIME_ID)")
		return time.Duration(i64(time_.tv_sec) * i64(time.Second) + i64(time_.tv_nsec))
	}
}

// Has the devices made from now on measure their render passes: the time
// that `gpu_time` reads.
@(private)
measure_render_passes :: proc() {
	when MLN_BENCH_MTL {
		mln_mtl.measure_render_passes()
	}
	when MLN_BENCH_D3D12 {
		mln_d3d12.measure_render_passes()
	}
	when MLN_BENCH_VULKAN {
		mln_vulkan.measure_render_passes()
	}
}

// Leaves the render passes of the devices made from now on untimed, for a
// scenario that no GPU time would describe, so that it doesn't pay for the
// timestamps.
@(private)
leave_gpu_untimed :: proc() {
	when MLN_BENCH_MTL {
		mln_mtl.leave_render_passes_untimed()
	}
	when MLN_BENCH_D3D12 {
		mln_d3d12.leave_render_passes_untimed()
	}
	when MLN_BENCH_VULKAN {
		mln_vulkan.leave_render_passes_untimed()
	}
}

@(private = "file")
gpu_time_total: struct {
	mutex:   sync.Mutex,
	// The time so far.
	total:   Maybe(time.Duration), // guarded by mutex
	// Whether the backend lost track of the time.
	unknown: bool, // guarded by mutex
}

// The time the GPU has spent in the render passes of the process's frames so
// far, from timestamp queries, and not ok until a device that has them is made:
// those of the Metal, Direct3D 12 and Vulkan backends, where the libraries time
// them (`MLN_BENCH_MTL`, `MLN_BENCH_D3D12`, `MLN_BENCH_VULKAN`).
// A frame counts once the GPU has finished it and the backend has waited for
// it, which waiting for a frame does: a frame's time comes in the reading after
// that wait. Not ok either once a backend that timed its passes has lost track
// of their time.
@(private, require_results)
gpu_time :: proc() -> (elapsed: time.Duration, ok: bool) {
	total := &gpu_time_total
	sync.mutex_lock(&total.mutex)
	defer sync.mutex_unlock(&total.mutex)
	when MLN_BENCH_MTL || MLN_BENCH_D3D12 || MLN_BENCH_VULKAN {
		// A process draws with one of the backends that are built.
		pass_time: Maybe(time.Duration)
		when MLN_BENCH_MTL {
			pass_time = mln_mtl.take_gpu_time()
		}
		when MLN_BENCH_D3D12 {
			pass_time = mln_d3d12.take_gpu_time()
		}
		when MLN_BENCH_VULKAN {
			if pass_time == nil {
				pass_time = mln_vulkan.take_gpu_time()
			}
		}
		if taken, timed := pass_time.?; timed {
			total.total = (total.total.? or_else 0) + taken
		} else if total.total != nil {
			// A backend that timed its passes gives no time once it lost
			// track of it.
			total.unknown = true
		}
	}
	if total.unknown {
		return 0, false
	}
	return total.total.?
}

// How the process counts instructions; not ok where it can't: the
// system has no counters for it, or doesn't let it read them. A constant.
@(private, require_results)
instruction_counter :: proc() -> (name: string, ok: bool) {
	when ODIN_OS == .Darwin {
		if _, counted := instructions(); counted {
			return "proc_pid_rusage", true
		}
	}
	return "", false
}

// Opens the counters where they count only the threads started after them,
// so `main` calls it before any thread starts. macOS's count every thread:
// there it does nothing.
@(private)
start_counters :: proc() {}

// The instructions every thread of the process has retired so far, user
// and kernel space; not ok where the system doesn't count them.
@(private, require_results)
instructions :: proc() -> (count: u64, ok: bool) {
	when ODIN_OS == .Darwin {
		info: darwin.rusage_info_v4
		status := proc_pid_rusage(posix.getpid(), RUSAGE_INFO_V4, &info)
		// Where the hardware or a virtual machine has no counters, they read
		// zero; a running process has always retired instructions.
		if status == 0 && info.ri_instructions > 0 {
			return info.ri_instructions, true
		}
	}
	return 0, false
}
