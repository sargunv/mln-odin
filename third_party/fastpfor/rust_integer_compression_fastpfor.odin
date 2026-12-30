package mln_third_party_fastpfor

import "base:intrinsics"
import "base:runtime"
import "core:slice"

// Values per block.
FAST_PFOR_BLOCK_N :: 256

// Overhead cost (in bits) for storing each exception's position in the block
@(private = "file")
OVERHEAD_OF_EACH_EXCEPT :: u32(8)

// Default page size in number of integers.
@(private)
DEFAULT_PAGE_SIZE :: u32(65536)

#assert(DEFAULT_PAGE_SIZE % FAST_PFOR_BLOCK_N == 0)

// Values per group in the interleaved layout.
@(private)
GROUP :: 128

// Input words per packed bit for one interleaved group.
@(private)
GROUP_WORDS_PER_BIT :: u32(GROUP / 32)

// Elements by which `grow_to` lengthens an output vector at a time: few enough (16 KiB of `u32`)
// to still be in the L1 cache when the kernels overwrite them.
@(private = "file")
GROW_STEP :: 4096

// Makes `output` at least `len` elements long, padding it with zeros `GROW_STEP` elements at a time.
//
// The encoder and decoder write into the output in place, so it must be initialized first. Zero-filling
// it in small steps just ahead of the writes is much cheaper than zero-filling it all up front: a whole
// output does not fit in the cache, so every element would be written to memory twice.
@(private = "file")
grow_to :: proc(output: ^[dynamic]$E, len_: int) {
	if len(output) >= len_ {
		return
	}
	new_len := max(len_, len(output) + GROW_STEP)
	// `resize` alone would grow the capacity to exactly `new_len`, each time.
	if new_len > cap(output) {
		reserve(output, max(new_len, 2 * cap(output)))
	}
	resize(output, new_len) // zero-fills
}

// The sum, or `Not_Enough_Data` when it overflows: `x` and `y` are positions in
// the input.
@(private = "file")
checked_add_u32 :: proc(x, y: u32) -> (sum: u32, err: Fast_PFor_Error) {
	overflow: bool
	sum, overflow = intrinsics.overflow_add(x, y)
	if overflow {
		return 0, Fast_PFor_Error_Not_Enough_Data{}
	}
	return sum, nil
}

// Block codec of Fast Patched Frame-of-Reference
// ([FastPFOR](https://github.com/lemire/FastPfor)), with the sequential layout
// (C++ `FastPFor`), `u32` values and `FAST_PFOR_BLOCK_N` (256) values per
// block.
//
// This codec only accepts whole blocks. Most users want the any-length codec
// instead, `Fast_PFor_Codec`, which adds a variable-byte tail for the values
// after the last whole block.
//
//	data: [512]u32
//	for &v, i in data do v = u32(i)
//	codec := fast_pfor_block_default()
//	defer fast_pfor_block_destroy(&codec)
//	blocks, _ := slice_to_blocks(data[:])
//	out := make([dynamic]u32)
//	defer delete(out)
//	assert(fast_pfor_block_encode_blocks(&codec, blocks, &out) == nil)
//
// Free with `fast_pfor_block_destroy`.
Fast_PFor_Block :: struct {
	// Exception values indexed by bit width difference
	exception_buffers: Exception_Buffers, // Owned.
	// Metadata buffer for encoding/decoding
	bytes_container:   [dynamic]u8, // Owned.
	// Maximum integers per page
	page_size:         u32,
	// Position trackers for exception arrays
	data_pointers:     Data_Pointers,
	// Frequency count for each bit width:
	// `freqs[i]` = count of values needing exactly i bits
	freqs:             Freqs,
	// Optimal number of bits chosen for the current block
	optimal_bits:      u8,
	// Number of exceptions that don't fit in the optimal bit width
	exception_count:   u8,
	// Maximum bit width required for any value in the block
	max_bits:          u8,
	allocator:         runtime.Allocator,
}

// A codec with the default page size (65,536 values), allocating from
// `allocator`. Free with `fast_pfor_block_destroy`.
@(require_results)
fast_pfor_block_default :: proc(allocator := context.allocator) -> Fast_PFor_Block {
	// `DEFAULT_PAGE_SIZE` is a multiple of the block size, so this cannot fail.
	codec, _ := fast_pfor_block_make(DEFAULT_PAGE_SIZE, allocator)
	return codec
}

// Creates a codec with the given page size.
//
// Returns an error if `page_size` is not a multiple of the block size.
// Use `fast_pfor_block_default` for the default page size. Free the codec
// with `fast_pfor_block_destroy`.
@(require_results)
fast_pfor_block_make :: proc(
	page_size: u32,
	allocator := context.allocator,
) -> (
	codec: Fast_PFor_Block,
	err: Fast_PFor_Error,
) {
	if page_size % FAST_PFOR_BLOCK_N != 0 {
		return {}, Fast_PFor_Error_Invalid_Page_Size{page_size = page_size, block_size = FAST_PFOR_BLOCK_N}
	}
	bytes_container := make(
		[dynamic]u8,
		0,
		int(3 * page_size / FAST_PFOR_BLOCK_N + page_size), // 3 bytes a block, and a position a value.
		allocator,
	)
	return {
			bytes_container = bytes_container,
			page_size = page_size,
			exception_buffers = u32_exception_buffers_make(allocator),
			allocator = allocator,
		},
		nil
}

// Frees the codec's buffers.
fast_pfor_block_destroy :: proc(codec: ^Fast_PFor_Block) {
	for &buffer in codec.exception_buffers {
		delete(buffer)
	}
	delete(codec.bytes_container)
	codec^ = {}
}

@(private)
fast_pfor_block_compress_blocks :: proc(
	codec: ^Fast_PFor_Block,
	input: []u32,
	input_length: u32,
	input_offset: ^u32,
	output: ^[dynamic]u32,
	output_offset: ^u32,
) {
	inlength := greatest_multiple(input_length, FAST_PFOR_BLOCK_N)
	final_inpos := input_offset^ + inlength
	for input_offset^ != final_inpos {
		this_size := min(codec.page_size, final_inpos - input_offset^)
		fast_pfor_block_encode_page(codec, input, this_size, input_offset, output, output_offset)
	}
}

@(private)
fast_pfor_block_decode_headless_blocks :: proc(
	codec: ^Fast_PFor_Block,
	input: []u32,
	inlength: u32,
	input_offset: ^u32,
	output: ^[dynamic]u32,
	output_offset: ^u32,
) -> Fast_PFor_Error {
	return decode_headless_blocks(
		false,
		FAST_PFOR_BLOCK_N,
		&codec.exception_buffers,
		codec.page_size,
		input,
		inlength,
		input_offset,
		output,
		output_offset,
	)
}

// `inlength` values, page by page, in blocks of `N` values of the layout that
// `INTERLEAVED` chooses.
@(private)
decode_headless_blocks :: proc(
	$INTERLEAVED: bool,
	$N: u32,
	exception_buffers: ^[$BUCKETS][dynamic]$T,
	page_size: u32,
	input: []u32,
	inlength: u32,
	input_offset: ^u32,
	output: ^[dynamic]T,
	output_offset: ^u32,
) -> Fast_PFor_Error {
	mynvalue := greatest_multiple(inlength, N)
	final_out := output_offset^ + mynvalue
	for output_offset^ != final_out {
		this_size := min(page_size, final_out - output_offset^)
		decode_page(
			INTERLEAVED,
			N,
			exception_buffers,
			page_size,
			input,
			input_offset,
			output,
			output_offset,
			this_size,
		) or_return
	}
	return nil
}

// Encodes a page using optimal bit width per block.
//
// For each block:
// - Determines best bit width, bitpacks regular values,
// - Stores exceptions with positions.
// - Writes header, packed data, metadata bytes, and exception values.
//
// `this_size` must be a multiple of the block size. `input_offset` advances by
// `this_size`, `output_offset` by the compressed size.
@(private)
fast_pfor_block_encode_page :: proc(
	codec: ^Fast_PFor_Block,
	input: []u32,
	this_size: u32,
	input_offset: ^u32,
	output: ^[dynamic]u32,
	output_offset: ^u32,
) {
	header_pos := int(output_offset^)
	grow_to(output, header_pos + 1)
	output_offset^ += 1
	tmp_output_offset := output_offset^

	// Data pointers to 0
	codec.data_pointers = {}
	clear(&codec.bytes_container)

	tmp_input_offset := input_offset^
	final_input_offset := tmp_input_offset + this_size - FAST_PFOR_BLOCK_N
	for tmp_input_offset <= final_input_offset {
		block := (^[FAST_PFOR_BLOCK_N]u32)(raw_data(input[tmp_input_offset:][:FAST_PFOR_BLOCK_N]))
		fast_pfor_block_best_bit_from_data(codec, block)
		append(&codec.bytes_container, codec.optimal_bits)
		append(&codec.bytes_container, codec.exception_count)
		if codec.exception_count > 0 {
			append(&codec.bytes_container, codec.max_bits)
			index := int(codec.max_bits - codec.optimal_bits)
			needed := codec.data_pointers[index] + int(codec.exception_count)
			if needed > len(codec.exception_buffers[index]) {
				// Grow to the next multiple of 32 above 2×needed, to amortize resizes.
				new_cap := (needed * 2 + 31) / 32 * 32
				resize(&codec.exception_buffers[index], new_cap)
			}
			exceptions := codec.exception_buffers[index][:]
			pointer := codec.data_pointers[index]
			for value, k in block {
				high := value >> codec.optimal_bits
				if high != 0 {
					append(&codec.bytes_container, u8(k))
					exceptions[pointer] = high
					pointer += 1
				}
			}
			codec.data_pointers[index] = pointer
		}
		block_words := u32(codec.optimal_bits) * (FAST_PFOR_BLOCK_N / 32)
		grow_to(output, int(tmp_output_offset + block_words))
		for k := u32(0); k < FAST_PFOR_BLOCK_N; k += 32 {
			fast_pack(input, int(tmp_input_offset + k), output[:], int(tmp_output_offset), codec.optimal_bits)
			tmp_output_offset += u32(codec.optimal_bits)
		}
		tmp_input_offset += FAST_PFOR_BLOCK_N
	}
	input_offset^ = tmp_input_offset
	output[header_pos] = tmp_output_offset - u32(header_pos)
	byte_size := len(codec.bytes_container)
	for (len(codec.bytes_container) & 3) != 0 {
		append(&codec.bytes_container, 0)
	}
	// Room for the metadata size, the metadata and the bitmap. Each exception array grows
	// the output for itself below.
	grow_to(output, int(tmp_output_offset) + 1 + len(codec.bytes_container) / 4 + int(FAST_PFOR_INT_BITMAP_WORDS))
	// Output should have 3 position as 4
	output[tmp_output_offset] = u32(byte_size)
	tmp_output_offset += 1
	how_many_ints := len(codec.bytes_container) / 4
	// The metadata bytes as words, in native byte order.
	copy(
		slice.reinterpret([]u8, output[tmp_output_offset:][:how_many_ints]),
		codec.bytes_container[:how_many_ints * 4],
	)
	tmp_output_offset += u32(how_many_ints)
	// Exception bitmap: one bit per bit-width bucket, written as `FAST_PFOR_INT_BITMAP_WORDS` words.
	bitmap: u32 = 0
	for k in 2 ..= int(FAST_PFOR_INT_WIDTH) {
		if codec.data_pointers[k] != 0 {
			bitmap |= u32(1) << uint(k - 1)
		}
	}
	output[tmp_output_offset] = bitmap
	tmp_output_offset += FAST_PFOR_INT_BITMAP_WORDS

	for k in 2 ..= int(FAST_PFOR_INT_WIDTH) {
		used := codec.data_pointers[k]
		if used == 0 {
			continue
		}
		// The words of whole groups of 32 values.
		words := (used + 31) / 32 * k
		// The array's count word, then its packed values.
		grow_to(output, int(tmp_output_offset) + 1 + words)
		output[tmp_output_offset] = u32(used)
		tmp_output_offset += 1
		// The last group of 32 is packed whole; zero its unused slots so stale
		// values from earlier pages or calls don't leak into the output.
		slice.zero(codec.exception_buffers[k][used:(used + 31) / 32 * 32])
		j := 0
		for j < used {
			fast_pack(codec.exception_buffers[k][:], j, output[:], int(tmp_output_offset), u8(k))
			tmp_output_offset += u32(k)
			j += 32
		}

		// Overflow adjustment
		overflow := u32(j - used)
		tmp_output_offset -= (overflow * u32(k)) / 32
	}
	output_offset^ = tmp_output_offset
}

// Computes optimal bit width minimizing total storage cost.
//
// Analyzes frequency distribution to balance regular value bits against
// exception overhead. Exceptions that are a single bit wider than the packed
// width cost less, since they need no exception array.
@(private = "file")
fast_pfor_block_best_bit_from_data :: proc(codec: ^Fast_PFor_Block, block: ^[FAST_PFOR_BLOCK_N]u32) {
	// Four histograms filled in turn: neighboring values often have the same width, and
	// incrementing a single counter would make each value wait for the previous one's store.
	freqs: [4]Freqs
	for chunk := 0; chunk + 4 <= FAST_PFOR_BLOCK_N; chunk += 4 {
		for &f, i in freqs {
			f[u32_significant_bits(block[chunk + i])] += 1
		}
	}
	for &total, k in codec.freqs {
		total = freqs[0][k] + freqs[1][k] + freqs[2][k] + freqs[3][k]
	}

	codec.optimal_bits = FAST_PFOR_INT_WIDTH
	for codec.freqs[codec.optimal_bits] == 0 {
		codec.optimal_bits -= 1
	}
	codec.max_bits = codec.optimal_bits

	best_cost := u32(codec.optimal_bits) * FAST_PFOR_BLOCK_N
	num_exceptions: u32 = 0
	codec.exception_count = 0

	for bits := int(codec.optimal_bits) - 1; bits >= 0; bits -= 1 {
		num_exceptions += codec.freqs[bits + 1]
		if num_exceptions == FAST_PFOR_BLOCK_N {
			break
		}
		diff := u32(codec.max_bits - u8(bits))
		cost := num_exceptions * OVERHEAD_OF_EACH_EXCEPT + num_exceptions * diff + u32(bits) * FAST_PFOR_BLOCK_N + 8
		if diff == 1 {
			cost -= num_exceptions
		}
		if cost < best_cost {
			best_cost = cost
			codec.optimal_bits = u8(bits)
			codec.exception_count = u8(num_exceptions)
		}
	}
}

// Decodes a compressed page.
//
// Reads header to locate exception data, loads exceptions by bit width, unpacks
// regular values per block, patches in exceptions by position.
//
// `INTERLEAVED` selects the layout: the interleaved one packs its blocks, and
// each exception array but its last values, in groups of `GROUP` values.
//
// `this_size` is the expected decompressed integer count. `input_offset`
// advances by the words read, `output_offset` by `this_size`.
@(private = "file")
decode_page :: proc(
	$INTERLEAVED: bool,
	$N: u32,
	exception_buffers: ^[$BUCKETS][dynamic]$T,
	page_size: u32,
	input: []u32,
	input_offset: ^u32,
	output: ^[dynamic]T,
	output_offset: ^u32,
	this_size: u32,
) -> Fast_PFor_Error where BUCKETS ==
	size_of(T) * 8 + 1 {
	WIDTH :: u8(size_of(T) * 8)
	if len(input) > int(max(u32)) {
		return Fast_PFor_Error_Invalid_Input_Length(len(input))
	}
	n := u32(len(input))

	init_pos := input_offset^
	where_meta := get_val(input, int(init_pos)) or_return
	// The offset counts from its own word, so 0 would make that word its own metadata size.
	if where_meta == 0 {
		return Fast_PFor_Error_Not_Enough_Data{}
	}
	input_offset^ += 1
	meta_size_pos := checked_add_u32(init_pos, where_meta) or_return
	bytesize := get_val(input, int(meta_size_pos)) or_return
	inexcept := checked_add_u32(meta_size_pos, 1) or_return
	// The metadata bytes, which the encoder copied into the words in native
	// byte order.
	input_bytes := slice.reinterpret([]u8, input)
	// Blocks read their metadata from these `bytesize` bytes only, not from the bitmap after them.
	meta_start, meta_start_overflow := intrinsics.overflow_mul(int(inexcept), 4)
	if meta_start_overflow {
		return Fast_PFor_Error_Not_Enough_Data{}
	}
	meta_end, meta_end_overflow := intrinsics.overflow_add(meta_start, int(bytesize))
	if meta_end_overflow || meta_end > len(input_bytes) {
		return Fast_PFor_Error_Not_Enough_Data{}
	}
	meta := input_bytes[meta_start:meta_end]
	byte_pos := 0
	length := bytesize / 4 + (1 if bytesize % 4 != 0 else 0) // div_ceil
	inexcept = checked_add_u32(inexcept, length) or_return

	bitmap := T(get_val(input, int(inexcept)) or_return)
	when T == u64 {
		high_pos := checked_add_u32(inexcept, 1) or_return
		bitmap |= u64(get_val(input, int(high_pos)) or_return) << 32
	}
	inexcept = checked_add_u32(inexcept, u32(WIDTH) / 32) or_return

	exception_counts: [BUCKETS]int
	for k in u32(2) ..= u32(WIDTH) {
		if bitmap & (T(1) << (k - 1)) == 0 {
			continue
		}
		size := get_val(input, int(inexcept)) or_return
		inexcept = checked_add_u32(inexcept, 1) or_return
		// Reject adversarial inputs: exceptions can't exceed the page size.
		if size > page_size {
			return Fast_PFor_Error_Not_Enough_Data{}
		}
		exception_counts[k] = int(size)
		// Ensure the buffer is large enough for `size` values, rounded up
		// to the next group of 32 for the bitunpacking calls.
		rounded_up := (int(size) + 31) / 32 * 32
		if len(exception_buffers[k]) < rounded_up {
			resize(&exception_buffers[k], rounded_up)
		}
		j: u32 = 0
		when INTERLEAVED {
			// Whole interleaved groups first, then the 32-value groups below handle the rest.
			for size - j >= GROUP {
				words := GROUP_WORDS_PER_BIT * k
				group_end, group_end_overflow := intrinsics.overflow_add(inexcept, words)
				if group_end_overflow || group_end > n {
					return Fast_PFor_Error_Not_Enough_Data{}
				}
				unpack_group(input, int(inexcept), exception_buffers[k][:], int(j), u8(k))
				inexcept = group_end
				j += GROUP
			}
		}
		// Process full groups directly from input
		for {
			j32, j32_overflow := intrinsics.overflow_add(j, 32)
			if j32_overflow || j32 > size {
				break
			}
			ie, ie_overflow := intrinsics.overflow_add(inexcept, k)
			if ie_overflow || ie > n {
				break
			}
			unpack_32(input, int(inexcept), exception_buffers[k][:], int(j), u8(k))
			inexcept = ie
			j = j32
		}
		// Handle the final partial group using a stack buffer
		if j < size {
			product := (size - j) * k // At most 31 * 32.
			words_needed := product / 32 + (1 if product % 32 != 0 else 0) // div_ceil
			avail := n - min(inexcept, n)
			if avail < words_needed {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			copy_len := int(words_needed)
			tail_buf: [64]u32
			if copy_len == 0 {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			start := int(inexcept)
			if start + copy_len > len(input) {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			copy(tail_buf[:copy_len], input[start:start + copy_len])
			unpack_32(tail_buf[:], 0, exception_buffers[k][:], int(j), u8(k))
			inexcept += k
			j += 32
		}
		overflow := j - size
		inexcept -= (overflow * k) / 32
	}

	data_pointers: [BUCKETS]int
	tmp_output_offset := output_offset^
	tmp_input_offset := input_offset^

	run_end := this_size / N
	for _ in 0 ..< run_end {
		bits := get_val(meta, byte_pos) or_return
		if bits > WIDTH {
			return Fast_PFor_Error_Not_Enough_Data{}
		}
		byte_pos += 1
		num_exceptions := get_val(meta, byte_pos) or_return
		byte_pos += 1

		block_start := int(tmp_output_offset)
		grow_to(output, block_start + int(N))
		block := output[block_start:block_start + int(N)]
		group := int(GROUP) when INTERLEAVED else 32
		words_per_group := GROUP_WORDS_PER_BIT * u32(bits) when INTERLEAVED else u32(bits)
		block_words := int(words_per_group) * (int(N) / group)
		in_start := int(tmp_input_offset)
		// A block must not run into the metadata size word.
		in_end, in_end_overflow := intrinsics.overflow_add(in_start, block_words)
		if in_end_overflow || in_end > int(meta_size_pos) {
			return Fast_PFor_Error_Not_Enough_Data{}
		}
		for k := 0; k < int(N); k += group {
			in_pos := in_start + k / group * int(words_per_group)
			when INTERLEAVED {
				unpack_group(input, in_pos, block, k, bits)
			} else {
				unpack_32(input, in_pos, block, k, bits)
			}
		}
		tmp_input_offset += u32(block_words) // safe: checked against meta_size_pos above

		if num_exceptions > 0 {
			maxbits := get_val(meta, byte_pos) or_return
			byte_pos += 1
			if maxbits < bits {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			index := maxbits - bits
			if maxbits > WIDTH || index == 0 || index > WIDTH {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			count := int(num_exceptions)
			if byte_pos + count > len(meta) {
				return Fast_PFor_Error_Not_Enough_Data{}
			}
			positions := meta[byte_pos:byte_pos + count]
			byte_pos += count
			if index == 1 {
				for pos in positions {
					if int(pos) >= len(block) {
						return Fast_PFor_Error_Not_Enough_Data{}
					}
					block[pos] |= T(1) << bits
				}
			} else {
				first := data_pointers[index]
				end := first + count
				// Reject exceptions beyond the array's declared size, even if a previous
				// call left a longer buffer behind.
				if end > exception_counts[index] {
					return Fast_PFor_Error_Not_Enough_Data{}
				}
				values := exception_buffers[index][first:end]
				for pos, i in positions {
					if int(pos) >= len(block) {
						return Fast_PFor_Error_Not_Enough_Data{}
					}
					block[pos] |= values[i] << bits
				}
				data_pointers[index] = end
			}
		}
		tmp_output_offset += N
	}
	// The packed blocks end at the metadata size word, with no words left between.
	if tmp_input_offset < meta_size_pos {
		return Fast_PFor_Error_Not_Enough_Data{}
	}
	// Drop the zeros `grow_to` added past the last block.
	if int(tmp_output_offset) < len(output) {
		resize(output, int(tmp_output_offset))
	}
	output_offset^ = tmp_output_offset
	input_offset^ = inexcept
	return nil
}

// Compress a slice of complete, fixed-size blocks, appending the words to
// `out`.
//
// No remainder is possible — the caller must split the input first using
// `slice_to_blocks` and handle any remainder separately.
fast_pfor_block_encode_blocks :: proc(
	codec: ^Fast_PFor_Block,
	blocks: [][FAST_PFOR_BLOCK_N]u32,
	out: ^[dynamic]u32,
) -> Fast_PFor_Error {
	n_values := u32(len(blocks) * FAST_PFOR_BLOCK_N)
	if len(blocks) == 0 {
		append(out, n_values)
		return nil
	}
	flat := slice.reinterpret([]u32, blocks)

	// The encoder grows `out` as it writes, so only reserve room: compressed data is
	// usually smaller than its input.
	reserve(out, len(out) + 1 + len(flat) + 1024)
	append(out, n_values)
	if len(out) > int(max(u32)) {
		return Fast_PFor_Error_Output_Buffer_Too_Small{}
	}
	start := u32(len(out))
	in_off: u32 = 0
	out_off := start
	fast_pfor_block_compress_blocks(codec, flat, n_values, &in_off, out, &out_off)
	if int(out_off) < len(out) {
		resize(out, int(out_off)) // truncate
	}
	return nil
}

// Decompress blocks from `input`, using the length stored in the header,
// appending the values to `out`.
//
// Returns the number of input `u32` words consumed, so the caller (e.g.
// `Fast_PFor_Codec`) can locate the tail without parsing the block format.
//
// When `expected_len` is set:
// - Rejects it if it exceeds `max_decompressed_len(len(input))`
// - Validates that the header value equals it (must be a multiple of
//   `FAST_PFOR_BLOCK_N`).
//
// When `expected_len` is nil:
// - Validates the header value against
//   `max_decompressed_len(len(input))`
//
// Either way, malicious or corrupted data cannot trigger a large allocation.
fast_pfor_block_decode_blocks :: proc(
	codec: ^Fast_PFor_Block,
	input: []u32,
	expected_len: Maybe(u32),
	out: ^[dynamic]u32,
) -> (
	consumed: int,
	err: Fast_PFor_Error,
) {
	return decode_blocks(false, FAST_PFOR_BLOCK_N, &codec.exception_buffers, codec.page_size, input, expected_len, out)
}

// `fast_pfor_block_decode_blocks` for blocks of `N` values of the layout that
// `INTERLEAVED` chooses.
@(private)
decode_blocks :: proc(
	$INTERLEAVED: bool,
	$N: u32,
	exception_buffers: ^[$BUCKETS][dynamic]$T,
	page_size: u32,
	input: []u32,
	expected_len: Maybe(u32),
	out: ^[dynamic]T,
) -> (
	consumed: int,
	err: Fast_PFor_Error,
) {
	if len(input) == 0 {
		return 0, Fast_PFor_Error_Not_Enough_Data{}
	}
	block_n_values, rest := input[0], input[1:]
	if block_n_values % N != 0 {
		return 0, Fast_PFor_Error_Not_Enough_Data{}
	}
	if expected, ok := expected_len.?; ok {
		check_expected_count(int(expected), len(input)) or_return
		if block_n_values != expected {
			return 0, Fast_PFor_Error_Decoded_Count_Mismatch{actual = int(block_n_values), expected = int(expected)}
		}
	} else if int(block_n_values) > max_decompressed_len(len(input)) {
		return 0, Fast_PFor_Error_Not_Enough_Data{}
	}
	n_blocks := int(block_n_values) / int(N)
	if n_blocks == 0 {
		return 1, nil
	}
	// The decoder grows `out` as it writes, so only reserve room.
	reserve(out, len(out) + n_blocks * int(N))
	start := len(out)
	if start + n_blocks * int(N) > int(max(u32)) {
		return 0, Fast_PFor_Error_Output_Buffer_Too_Small{}
	}
	in_off: u32 = 0
	out_off := u32(start)

	decode_headless_blocks(
		INTERLEAVED,
		N,
		exception_buffers,
		page_size,
		rest,
		block_n_values,
		&in_off,
		out,
		&out_off,
	) or_return

	// `decode_headless_blocks` only succeeds once it has filled every block.
	assert(len(out) == start + n_blocks * int(N))
	// +1 for the header word (block_n_values) that precedes `rest`.
	return 1 + int(in_off), nil
}
