package mln_third_party_read_fonts

// Short lived memory.
//
// For work whose size is not known until it runs, and which is finished with
// the memory by the time it returns. Allocating for each such call can cost
// more than the work itself.

import "base:intrinsics"
import "core:slice"

// Calls `f(block, data)` with a zeroed block of `size` bytes and returns what
// it returns.
//
// The block comes from the stack where it is small enough, and from
// `context.allocator` otherwise (freed before this returns). Sizes are
// bucketed so that a small request does not pay to zero a block sized for the
// largest one. `size` must not be negative.
with_scratch :: proc(size: int, f: proc(block: []u8, data: $D) -> $R, data: D) -> R {
	Scratch_Call :: struct {
		f:      proc(block: []u8, data: D) -> R,
		data:   D,
		result: R,
	}
	call := Scratch_Call {
		f    = f,
		data = data,
	}
	with_scratch_raw(size, proc(block: []u8, data: rawptr) {
			call := (^Scratch_Call)(data)
			call.result = call.f(block, call.data)
		}, &call)
	// The block is always handed to `f`, so there is always a result.
	return call.result
}

// Calls `f` with a zeroed block of `size` bytes, through a plain proc so
// that the buckets below are compiled once rather than once per caller.
@(private = "file")
with_scratch_raw :: proc(size: int, f: proc(block: []u8, data: rawptr), data: rawptr) {
	if size <= 512 {
		on_stack(512, size, f, data)
	} else if size <= 1024 {
		on_stack(1024, size, f, data)
	} else if size <= 2048 {
		on_stack(2048, size, f, data)
	} else if size <= 4096 {
		on_stack(4096, size, f, data)
	} else if size <= 8192 {
		on_stack(8192, size, f, data)
	} else if size <= 16384 {
		on_stack(16384, size, f, data)
	} else {
		block := make([]u8, size)
		defer delete(block)
		f(block, data)
	}
}

// Not inlined, so a caller that lands in another bucket neither reserves
// this one's stack nor zeroes it.
@(private = "file")
on_stack :: #force_no_inline proc($SIZE: int, size: int, f: proc(block: []u8, data: rawptr), data: rawptr) {
	block: [SIZE]u8
	f(block[:size], data)
}

// Takes a `len_` element slice of `T` off the front of `bytes`, aligning first,
// and returns it along with what is left.
//
// For carving one block into the several typed slices a caller needs, so that
// the whole of it is one allocation rather than one each.
//
// Returns `ok = false` when the block is of insufficient size. `T` is plain
// data, for which any bytes are a value.
take_slice :: proc($T: typeid, bytes_: []u8, len_: int) -> (mine: []T, rest: []u8, ok: bool) {
	if len_ == 0 {
		return nil, bytes_, true
	}
	padding := int((~uintptr(raw_data(bytes_)) + 1) & uintptr(align_of(T) - 1))
	if padding > len(bytes_) {
		return
	}
	aligned := bytes_[padding:]
	// A count that cannot be expressed in bytes is one no block can hold.
	byte_len, overflow := intrinsics.overflow_mul(len_, size_of(T))
	if overflow || len_ < 0 {
		return
	}
	if byte_len > len(aligned) {
		return
	}
	mine_bytes, rest_bytes := aligned[:byte_len], aligned[byte_len:]
	return slice.reinterpret([]T, mine_bytes), rest_bytes, true
}
