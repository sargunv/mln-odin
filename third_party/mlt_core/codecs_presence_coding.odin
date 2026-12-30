package mln_third_party_mlt_core

import "base:intrinsics"

// The two ways a v2 layer says which features have a value: a bitmap, or that bitmap through ORC byte RLE.

// How a bitfield is stored, numbered as a bool stream numbers its logical field.
// A presence nibble names one as its number plus 1, and a shared bitfield's coding byte holds the
// number in the logical field of an encoding byte.
@(private)
Presence_Coding :: enum u8 {
	// `ceil(N/8)` bytes, LSB-first. Bits past `N` are padding and are ignored.
	Bitmap   = 0,
	// The bitmap's `ceil(N/8)` bytes through ORC byte RLE, ending as soon as they are all produced.
	Byte_Rle = 1,
}

// One ORC byte-RLE run, as it sits in the input: the bytes of a literal, or `copies` of one byte.
@(private = "file")
Presence_Rle_Run :: struct {
	literal: []u8, // Borrowed: valid until the tile bytes are freed.
	value:   u8,
	copies:  int, // 0 for a literal.
}

@(private = "file")
presence_rle_run_len :: #force_inline proc(self: Presence_Rle_Run) -> int {
	return self.copies if self.copies != 0 else len(self.literal)
}

// Take the next run of a payload that still has `remaining` bytes to produce.
// A run that would produce more than that overflows the `count` features the payload covers.
@(private = "file")
next_run :: proc(input: []u8, remaining: int, count: u32) -> (rest: []u8, run: Presence_Rle_Run, err: Mlt_Error) {
	if len(input) == 0 {
		return nil, {}, Mlt_Error_Buffer_Underflow{1, 0}
	}
	control := input[0]
	rest = input[1:]
	if control >= 128 {
		length := 256 - int(control)
		if length > len(rest) {
			return nil, {}, Mlt_Error_Buffer_Underflow{u32(length), len(rest)}
		}
		run.literal = rest[:length]
		rest = rest[length:]
	} else {
		if len(rest) == 0 {
			return nil, {}, Mlt_Error_Buffer_Underflow{1, 0}
		}
		run.value = rest[0]
		run.copies = int(control) + 3
		rest = rest[1:]
	}
	if presence_rle_run_len(run) > remaining {
		return nil, {}, Mlt_Error_Presence_Run_Overflow(count)
	}
	return rest, run, nil
}

// Charge `budget` the bytes that building `count` bits stored in `coding` at the front of
// `input` takes: none for a bitmap, which is borrowed.
//
// Two bytes of byte RLE expand to 130 at most, so a count past that is rejected.
@(private)
presence_coding_reserve :: proc(input: []u8, count: u32, coding: Presence_Coding, budget: ^Mem_Budget) -> Mlt_Error {
	if coding == .Bitmap {
		return nil
	}
	total := (int(count) + 7) / 8
	if total > len(input) * 65 {
		return Mlt_Error_Presence_Past_Input{count, len(input)}
	}
	return mem_budget_consume(budget, u32(total))
}

// Read `count` presence bits stored in `coding`, charging what it builds to `budget`.
//
// A bitmap is borrowed from the tile bytes, and needs `ceil(count/8)` of them to be there
// at all, so the input bounds it. Byte RLE is built, and two bytes can expand to 130,
// so a count past that is rejected, and the allocation is reserved before it is made rather than trusted.
//
// Returns memory from `allocator`; free with `bit_slice_destroy`.
@(private)
presence_coding_read :: proc(
	input: []u8,
	count: u32,
	coding: Presence_Coding,
	budget: ^Mem_Budget,
	allocator := context.allocator,
) -> (
	rest: []u8,
	bits_: Bit_Slice,
	err: Mlt_Error,
) {
	n := int(count)
	total := (n + 7) / 8
	switch coding {
	case .Bitmap:
		bytes: []u8
		rest, bytes = take(input, u32(total)) or_return
		return rest, {bytes = bytes, len = n}, nil
	case .Byte_Rle:
		presence_coding_reserve(input, count, coding, budget) or_return
		plain := make([]u8, total, allocator)
		rest = input
		for at := 0; at < total; {
			run: Presence_Rle_Run
			run_err: Mlt_Error
			rest, run, run_err = next_run(rest, total - at, count)
			if run_err != nil {
				delete(plain, allocator)
				return nil, {}, run_err
			}
			copy(plain[at:], run.literal)
			for &value in plain[at:at + run.copies] {
				value = run.value
			}
			at += presence_rle_run_len(run)
		}
		return rest, {bytes = plain, len = n, owned = true, allocator = allocator}, nil
	}
	return nil, {}, nil
}

// Split off the bytes `count` bits take in `coding`, without building them.
//
// Every coding delimits itself, so this is how a reader finds where a stream's payload ends.
//
// Borrowed: `rest` and `payload` are views of `input`.
@(private)
presence_coding_split :: proc(
	input: []u8,
	count: u32,
	coding: Presence_Coding,
) -> (
	rest: []u8,
	payload: []u8,
	err: Mlt_Error,
) {
	total := (int(count) + 7) / 8
	length := total
	if coding == .Byte_Rle {
		tail := input
		for produced := 0; produced < total; {
			run: Presence_Rle_Run
			tail, run = next_run(tail, total - produced, count) or_return
			produced += presence_rle_run_len(run)
		}
		length = len(input) - len(tail)
	}
	return take(input, try_from_int(u32(length), length <= int(max(u32))) or_return)
}

// How many of `count` bits `payload` marks present, without building them.
//
// `payload` is exactly what `presence_coding_split` returned for `count` and `coding`.
@(private)
presence_coding_popcount :: proc(payload: []u8, count: u32, coding: Presence_Coding) -> (ones: u32, err: Mlt_Error) {
	n := int(count)
	total := (n + 7) / 8
	// The set bits of the byte at `at`, without those past the last.
	live_ones :: #force_inline proc(value: u8, at: int, n: int) -> u32 {
		live := uint(min(n - at * 8, 8))
		return u32(intrinsics.count_ones(value & (0xFF >> (8 - live))))
	}
	switch coding {
	case .Bitmap:
		if len(payload) < total {
			return 0, Mlt_Error_Unable_To_Take(count)
		}
		for value, at in payload[:total] {
			ones += live_ones(value, at, n)
		}
	case .Byte_Rle:
		rest := payload
		for at := 0; at < total; {
			run: Presence_Rle_Run
			rest, run = next_run(rest, total - at, count) or_return
			for value, i in run.literal {
				ones += live_ones(value, at + i, n)
			}
			for i in 0 ..< run.copies {
				ones += live_ones(run.value, at + i, n)
			}
			at += presence_rle_run_len(run)
		}
	}
	return ones, nil
}
