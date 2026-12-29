// Package fsst has FSST (Fast Static Symbol Tables) string compression: a
// `Compressor` is trained on a corpus with `compressor_train` and compresses
// strings with `compressor_compress`. It follows the fsst-rs crate 0.7.0
// (Apache-2.0) with the changes in patches/fsst-rs, and has no decompressor.
package mln_third_party_fsst

import "base:intrinsics"
import "base:runtime"

// Symbols are read from and written to memory as little-endian words.
#assert(ODIN_ENDIAN == .Little)

// `Symbol`s are small (up to 8-byte) segments of strings, stored in a
// `Compressor` and identified by an 8-bit code.
Symbol :: distinct u64

#assert(size_of(Symbol) == 8)

// Zero value for `Symbol`.
@(private)
SYMBOL_ZERO :: Symbol(0)

// Constructor for a `Symbol` from an 8-element byte slice.
@(private)
symbol_from_slice :: proc(slice_: [8]u8) -> Symbol {
	return Symbol(transmute(u64le)slice_)
}

// Create a new single-byte symbol
@(private)
symbol_from_u8 :: proc(value: u8) -> Symbol {
	return Symbol(u64(value))
}

// Calculate the length of the symbol in bytes. Always a value between 1 and 8.
//
// Each symbol has the capacity to hold up to 8 bytes of data, but the symbols
// can contain fewer bytes, padded with 0x00. There is a special case of a symbol
// that holds the byte 0x00. In that case, the symbol contains `0x0000000000000000`
// but we want to interpret that as a one-byte symbol containing `0x00`.
symbol_len :: proc(self: Symbol) -> int {
	// For little-endian platforms, this counts the number of *trailing* zeros
	null_bytes := int(intrinsics.count_leading_zeros(u64(self)) >> 3)

	// Special case handling of a symbol with all-zeros. This is actually
	// a 1-byte symbol containing 0x00.
	len_ := size_of(Symbol) - null_bytes
	return 1 if len_ == 0 else len_
}

// Return a new `Symbol` by logically concatenating ourselves with another
// `Symbol`.
//
// `ok` is false, and the symbol zero, when the two lengths add up to more than
// 8.
@(private)
symbol_concat :: proc(self: Symbol, other: Symbol) -> (result: Symbol, ok: bool) {
	self_len := symbol_len(self)
	if self_len + symbol_len(other) > 8 {
		return SYMBOL_ZERO, false
	}
	return Symbol((u64(other) << (8 * uint(self_len))) | u64(self)), true
}

// A packed type containing a code value, as well as metadata about the symbol referred to by
// the code.
//
// Logically, codes can range from 0-255 inclusive. This type holds both the 8-bit code as well as
// other metadata bit-packed into a `u16`.
//
// The bottom 8 bits contain EITHER a code for a symbol stored in the table, OR a raw byte.
//
// The interpretation depends on the 9th bit: when toggled off, the value stores a raw byte, and when
// toggled on, it stores a code. Thus if you examine the bottom 9 bits of the `u16`, you have an extended
// code range, where the values 0-255 are raw bytes, and the values 256-510 represent codes 0-254. 511 is
// a placeholder for the invalid code here.
//
// Bits 12-15 store the length of the symbol (values ranging from 0-8).
@(private)
Code :: distinct u16

// Code used to indicate bytes that are not in the symbol table.
//
// When compressing a string that cannot fully be expressed with the symbol table, the compressed
// output will contain an `ESCAPE` byte followed by a raw byte. At decompression time, the presence
// of `ESCAPE` indicates that the next byte should be appended directly to the result instead of
// being looked up in the symbol table.
@(private)
ESCAPE_CODE :: u8(255)

// Number of bits in the `ExtendedCode` that are used to dictate a code value.
@(private)
FSST_CODE_BITS :: 9

// First bit of the "length" portion of an extended code.
@(private)
FSST_LEN_BITS :: 12

// Maximum code value in the extended code range.
@(private)
FSST_CODE_MAX :: u16(1 << FSST_CODE_BITS)

// Maximum value for the extended code range.
//
// When truncated to u8 this is code 255, which is equivalent to `ESCAPE_CODE`.
@(private)
FSST_CODE_MASK :: u16(FSST_CODE_MAX - 1)

// First code in the symbol table that corresponds to a non-escape symbol.
@(private)
FSST_CODE_BASE :: u16(256)

// Code for an unused slot in a symbol table or index.
//
// This corresponds to the maximum code with a length of 1.
@(private)
CODE_UNUSED :: Code(FSST_CODE_MASK + (1 << 12))

// Create a new code for a symbol of given length.
@(private)
code_for_symbol :: proc(code: u8, len_: int) -> Code {
	return Code(u16(code) + (u16(len_) << FSST_LEN_BITS))
}

// Code for a new symbol during the building phase.
//
// The code is remapped from 0..254 to 256...510.
@(private)
code_for_symbol_building :: proc(code: u8, len_: int) -> Code {
	return Code(u16(code) + 256 + (u16(len_) << FSST_LEN_BITS))
}

// Create a new code corresponding for an escaped byte.
@(private)
code_for_escape :: proc(byte: u8) -> Code {
	return Code(u16(byte) + (1 << FSST_LEN_BITS))
}

@(private)
code_extended_code :: proc(self: Code) -> u16 {
	return u16(self) & 0b111_111_111
}

@(private)
code_len :: proc(self: Code) -> u16 {
	return u16(self) >> FSST_LEN_BITS
}

// A compressor that uses a symbol table to greedily compress strings.
//
// The `Compressor` is the central component of FSST. You can create a compressor either by
// default (i.e. an empty compressor), or by training it (`compressor_train`) on an input corpus
// of text.
//
// The core structure of the FSST codec, holding a mapping between `Symbol`s and `Code`s.
//
// The symbol table is trained on a corpus of data in the form of a single byte array, building up
// a mapping of 1-byte "codes" to sequences of up to 8 plaintext bytes, or "symbols".
//
// Free with `compressor_destroy`.
Compressor :: struct {
	// Table mapping codes to symbols.
	symbols:         [255]Symbol,

	// Length of each symbol, values range from 1-8.
	lengths:         [255]u8,

	// The number of entries in the symbol table that have been populated, not counting
	// the escape values.
	n_symbols:       u8,

	// Inverted index mapping 2-byte symbols to codes
	codes_two_byte:  [dynamic]Code, // Owned.

	// Limit of no suffixes.
	has_suffix_code: u8,

	// Lossy perfect hash table for looking up codes to symbols that are 3 bytes or more
	lossy_pht:       Lossy_PHT, // Owned.
	allocator:       runtime.Allocator,
}

// Using the symbol table, runs a single cycle of compression on an input word,
// writing the output into `out`.
//
// `advance_in` is the number of bytes to advance the input pointer before the
// next call, `advance_out` the number of bytes to advance `out`.
//
// `out` must hold at least two bytes: the code, and the byte an escape writes
// after it.
@(private)
compressor_compress_word :: proc(self: ^Compressor, word: u64, out: []u8) -> (advance_in: int, advance_out: int) {
	// Speculatively write the first byte of `word` at offset 1. This is necessary if it is an escape, and
	// if it isn't, it will be overwritten anyway.
	first_byte := u8(word)
	out[1] = first_byte

	// First, check the two_bytes table
	code_twobyte := self.codes_two_byte[u16(word)]

	if u8(code_twobyte) < self.has_suffix_code {
		// 2 byte code without having to worry about longer matches.
		out[0] = u8(code_twobyte)

		// Advance input by symbol length (2) and output by a single code byte
		return 2, 1
	}
	// Probe the hash table
	entry := lossy_pht_lookup(&self.lossy_pht, word)

	// Now, downshift the `word` and the `entry` to see if they align.
	ignored_bits := entry.ignored_bits
	if entry.code != CODE_UNUSED && compare_masked(word, u64(entry.symbol), ignored_bits) {
		// Advance the input by the symbol length (variable) and the output by one code byte
		out[0] = u8(entry.code)
		return int(code_len(entry.code)), 1
	}
	out[0] = u8(code_twobyte)

	// Advance the input by the symbol length (variable) and the output by either 1
	// byte (if was one-byte code) or two bytes (escape).
	advance_in = int(code_len(code_twobyte))
	// Predicated version of:
	//
	// if entry.code >= 256 {
	//      2
	// } else {
	//      1
	// }
	advance_out = 1 + int(code_extended_code(code_twobyte) >> 8)
	return advance_in, advance_out
}

// Compress a string, writing its result into the target slice.
//
// When this call returns, `values` will hold the compressed bytes up to the
// returned length.
//
// `ok` is false, and nothing is promised about `values`, when `values` is too
// small for the encoded data.
@(private)
compressor_compress_into :: proc(self: ^Compressor, plaintext: []u8, values: []u8) -> (bytes_written: int, ok: bool) {
	if len(plaintext) == 0 {
		return 0, true
	}

	in_ptr := 0
	out_ptr := 0

	// `end` will point just after the end of the `plaintext` slice.
	in_end := len(plaintext)
	in_end_sub8 := in_end - 8
	// `end` will point just after the end of the `values` allocation.
	out_end := len(values)

	for in_ptr <= in_end_sub8 && out_end - out_ptr >= 2 {
		// Load a full 8-byte word of data from in_ptr.
		word := intrinsics.unaligned_load((^u64)(raw_data(plaintext[in_ptr:][:8])))
		advance_in, advance_out := compressor_compress_word(self, word, values[out_ptr:])
		in_ptr += advance_in
		out_ptr += advance_out
	}

	remaining_bytes := in_end - in_ptr
	if out_ptr >= out_end && remaining_bytes != 0 {
		return 0, false
	}

	// Load the last `remaining_byte`s of data into a final world. We then replicate the loop above,
	// but shift data out of this word rather than advancing an input pointer and potentially reading
	// unowned memory.
	bytes: [8]u8
	copy(bytes[:], plaintext[in_ptr:])
	last_word := u64(transmute(u64le)bytes)

	for in_ptr < in_end && out_end - out_ptr >= 2 {
		// Load a full 8-byte word of data from in_ptr.
		advance_in, advance_out := compressor_compress_word(self, last_word, values[out_ptr:])
		in_ptr += advance_in
		out_ptr += advance_out

		last_word = advance_8byte_word(last_word, advance_in)
	}

	if in_ptr < in_end && out_end - out_ptr == 1 {
		// compress_word writes two bytes speculatively, so use scratch space for a one-byte tail.
		scratch: [2]u8
		advance_in, advance_out := compressor_compress_word(self, last_word, scratch[:])
		if advance_out != 1 {
			return 0, false
		}

		values[out_ptr] = scratch[0]
		out_ptr += 1
		in_ptr += advance_in
	}

	if in_ptr < in_end {
		// The output buffer is too small.
		return 0, false
	}
	return out_ptr, true
}

// Use the symbol table to compress the plaintext into a sequence of codes and escapes.
//
// Returns memory from `allocator`; free it with `delete`.
compressor_compress :: proc(self: ^Compressor, plaintext: []u8, allocator := context.allocator) -> [dynamic]u8 {
	if len(plaintext) == 0 {
		return make([dynamic]u8, allocator)
	}

	buffer := make([dynamic]u8, len(plaintext) * 2, allocator)

	// The largest compressed size would be all escapes == 2*len(plaintext), so
	// this cannot run out of room.
	length, _ := compressor_compress_into(self, plaintext, buffer[:])
	resize(&buffer, length)

	return buffer
}

// Returns the populated symbols, indexed by code.
//
// Borrowed: valid until `self` is destroyed.
compressor_symbol_table :: proc(self: ^Compressor) -> []Symbol {
	return self.symbols[:self.n_symbols]
}

// Returns the populated symbol lengths, indexed by code.
//
// Borrowed: valid until `self` is destroyed.
compressor_symbol_lengths :: proc(self: ^Compressor) -> []u8 {
	return self.lengths[:self.n_symbols]
}

// Frees the compressor's tables.
compressor_destroy :: proc(self: ^Compressor) {
	delete(self.codes_two_byte)
	lossy_pht_destroy(&self.lossy_pht)
	self^ = {}
}

@(private)
advance_8byte_word :: proc(word: u64, bytes_: int) -> u64 {
	// shift the word off the low-end, because little endian means the first
	// char is stored in the LSB.
	return 0 if bytes_ == 8 else word >> (8 * uint(bytes_))
}

@(private)
compare_masked :: proc(left: u64, right: u64, ignored_bits: u16) -> bool {
	mask := max(u64) >> ignored_bits
	return (left & mask) == right
}
