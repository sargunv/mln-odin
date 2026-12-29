package mln_tools_bench

// The process-wide readings a measurement takes: the heap through
// `Counting_Allocator`, which `main` installs; the instructions every
// thread of the process retired, where the system counts them; and the
// process's CPU time.

import "base:runtime"

import "core:sync"
import "core:sys/posix"
import "core:time"

@(require) import mln_mtl "mln:backends/metal" // feature: bench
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

// The allocator `backing`, counting the allocations of every thread, the bytes
// they ask for, and the most bytes live at once since `reset_peak`. A
// reallocation counts as an allocation of its new size.
//
// `main` installs `counting_allocator` as its context's allocator and as
// `support.process_allocator`, from which every thread allocates. The counts
// are the process's, whichever `Counting_Allocator` made them. A block keeps
// its size in front of it, as `free` doesn't give the allocator one.
//
// It must outlive its blocks, and stay in place. Crosses threads, if `backing`
// does.
@(private)
Counting_Allocator :: struct {
	backing: runtime.Allocator,
}

// The counting allocator as a context's allocator. Borrows `self`: valid while
// it lives and stays in place.
@(private, require_results)
counting_allocator :: proc(self: ^Counting_Allocator) -> runtime.Allocator {
	return {procedure = counting_allocator_proc, data = self}
}

// The procedure of `counting_allocator`, whose `data` is the
// `Counting_Allocator`: each mode is one of the procs below, or `backing`'s own.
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
	self := (^Counting_Allocator)(data)
	bytes_: []byte
	switch mode {
	case .Alloc:
		bytes_ = counting_allocator_alloc_zeroed(self, size, alignment, loc)
	case .Alloc_Non_Zeroed:
		bytes_ = counting_allocator_alloc(self, size, alignment, loc)
	case .Free:
		counting_allocator_dealloc(self, old_memory, loc)
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			bytes_ =
				counting_allocator_alloc_zeroed(self, size, alignment, loc) if mode == .Resize else counting_allocator_alloc(self, size, alignment, loc)
		} else {
			bytes_ = counting_allocator_realloc(self, old_memory, size, alignment, mode == .Resize, loc)
		}
	case .Query_Features:
		if set := (^runtime.Allocator_Mode_Set)(old_memory); set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		}
		return nil, nil
	case .Free_All, .Query_Info:
		// Freeing all would leave the counts wrong, and `backing` doesn't know the
		// blocks by the addresses given out.
		return nil, .Mode_Not_Implemented
	}
	if raw_data(bytes_) == nil {
		return nil, .Out_Of_Memory
	}
	return bytes_, nil
}

// What a block's size and place take in front of it.
@(private = "file")
Block_Header :: struct {
	size:   int, // the bytes asked for
	offset: int, // from the start of `backing`'s block to the bytes given out
}

// Where a block of `alignment` keeps its bytes, past its header.
@(private = "file", require_results)
block_offset :: proc(alignment: int) -> int {
	return max(alignment, size_of(Block_Header))
}

@(private = "file", require_results)
block_header :: proc(ptr: rawptr) -> ^Block_Header {
	return &([^]Block_Header)(ptr)[-1]
}

// The bytes given out of `block`, which `backing` just made, its header
// written; nil when it failed.
@(private = "file", require_results)
block_bytes :: proc(block: []byte, err: runtime.Allocator_Error, offset, size: int) -> []byte {
	if err != nil || raw_data(block) == nil {
		return nil
	}
	ptr := raw_data(block)[offset:]
	block_header(ptr)^ = {size, offset}
	return ptr[:size]
}

// A block of `backing`'s: `mode` is `.Alloc_Non_Zeroed` or `.Alloc`.
@(private = "file", require_results)
block_alloc :: proc(
	self: ^Counting_Allocator,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	loc: runtime.Source_Code_Location,
) -> []byte {
	offset := block_offset(alignment)
	alignment_ := max(alignment, align_of(Block_Header))
	block, err := self.backing.procedure(self.backing.data, mode, offset + size, alignment_, nil, 0, loc)
	return block_bytes(block, err, offset, size)
}

@(private = "file")
block_free :: proc(self: ^Counting_Allocator, ptr: rawptr, header: Block_Header, loc: runtime.Source_Code_Location) {
	block := rawptr(uintptr(ptr) - uintptr(header.offset))
	self.backing.procedure(self.backing.data, .Free, 0, 0, block, header.offset + header.size, loc)
}

// nil when `backing` has no memory, as from the two below that allocate.
@(private = "file", require_results)
counting_allocator_alloc :: proc(
	self: ^Counting_Allocator,
	size, alignment: int,
	loc: runtime.Source_Code_Location,
) -> []byte {
	record(i64(size))
	return block_alloc(self, .Alloc_Non_Zeroed, size, alignment, loc)
}

@(private = "file", require_results)
counting_allocator_alloc_zeroed :: proc(
	self: ^Counting_Allocator,
	size, alignment: int,
	loc: runtime.Source_Code_Location,
) -> []byte {
	record(i64(size))
	return block_alloc(self, .Alloc, size, alignment, loc)
}

@(private = "file")
counting_allocator_dealloc :: proc(self: ^Counting_Allocator, ptr: rawptr, loc: runtime.Source_Code_Location) {
	if ptr == nil {
		return
	}
	header := block_header(ptr)^
	sync.atomic_sub_explicit(&live_bytes, i64(header.size), .Relaxed)
	block_free(self, ptr, header, loc)
}

// With `zeroed`, the bytes past the block's old size are zero, as Odin's
// `.Resize` asks.
@(private = "file", require_results)
counting_allocator_realloc :: proc(
	self: ^Counting_Allocator,
	ptr: rawptr,
	new_size, alignment: int,
	zeroed: bool,
	loc: runtime.Source_Code_Location,
) -> []byte {
	header := block_header(ptr)^
	sync.atomic_sub_explicit(&live_bytes, i64(header.size), .Relaxed)
	record(i64(new_size))
	offset := block_offset(alignment)
	if offset != header.offset {
		// A stricter or looser alignment moves the block.
		bytes_ := block_alloc(self, .Alloc if zeroed else .Alloc_Non_Zeroed, new_size, alignment, loc)
		if raw_data(bytes_) != nil {
			copy(bytes_, ([^]byte)(ptr)[:header.size])
			block_free(self, ptr, header, loc)
		}
		return bytes_
	}
	block, err := self.backing.procedure(
		self.backing.data,
		.Resize if zeroed else .Resize_Non_Zeroed,
		offset + new_size,
		max(alignment, align_of(Block_Header)),
		rawptr(uintptr(ptr) - uintptr(offset)),
		offset + header.size,
		loc,
	)
	return block_bytes(block, err, offset, new_size)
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

// The CPU time of every thread of the process so far.
@(private, require_results)
process_cpu :: proc() -> time.Duration {
	time_: posix.timespec
	status := posix.clock_gettime(.PROCESS_CPUTIME_ID, &time_)
	ensure(status == .OK, "clock_gettime(CLOCK_PROCESS_CPUTIME_ID)")
	return time.Duration(i64(time_.tv_sec) * i64(time.Second) + i64(time_.tv_nsec))
}

// Has the devices made from now on measure their render passes: the time
// that `gpu_time` reads.
@(private)
measure_render_passes :: proc() {
	when MLN_BENCH_MTL {
		mln_mtl.measure_render_passes()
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
// those of the Metal backend, where the libraries time them (`MLN_BENCH_MTL`).
// A frame counts once the GPU has finished it and the backend has waited for
// it, which waiting for a frame does: a frame's time comes in the reading after
// that wait. Not ok either once a backend that timed its passes has lost track
// of their time.
@(private, require_results)
gpu_time :: proc() -> (elapsed: time.Duration, ok: bool) {
	total := &gpu_time_total
	sync.mutex_lock(&total.mutex)
	defer sync.mutex_unlock(&total.mutex)
	when MLN_BENCH_MTL {
		if taken, timed := mln_mtl.take_gpu_time().?; timed {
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
