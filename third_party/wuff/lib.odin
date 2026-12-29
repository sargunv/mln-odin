// Package wuff decodes WOFF and WOFF2 files into the OpenType and TrueType
// fonts they hold. It has the code of the wuff crate 0.2.10 (MIT).
//
// `decompress_woff2` decodes a WOFF2 file, and
// `decompress_woff2_with_custom_brotli` does with the caller's Brotli
// decompressor. `decompress_woff1_with_custom_z` decodes a WOFF file, whose
// zlib decompressor is always the caller's.
package mln_third_party_wuff

import "base:intrinsics"
import "base:runtime"
import "core:encoding/endian"

@(private)
HEAD :: Tag{'h', 'e', 'a', 'd'}
@(private)
HHEA :: Tag{'h', 'h', 'e', 'a'}
@(private)
HMTX :: Tag{'h', 'm', 't', 'x'}
@(private)
GLYF :: Tag{'g', 'l', 'y', 'f'}
@(private)
LOCA :: Tag{'l', 'o', 'c', 'a'}

@(private)
Point :: struct {
	x:        i32,
	y:        i32,
	on_curve: bool,
}

// The decompressor that a decoder calls for a compressed block: zlib for WOFF1
// (`decompress_woff1_with_custom_z`) and Brotli for WOFF2
// (`decompress_woff2_with_custom_brotli`). It decompresses `compressed_data`,
// whose decompressed size the file states as `size`, into memory from
// `allocator`, which the decoder frees. `ok` is false when it cannot.
Decompress_Proc :: #type proc(
	compressed_data: []u8,
	size: int,
	allocator: runtime.Allocator,
) -> (
	data: [dynamic]u8,
	ok: bool,
)

// Round a value up to the nearest multiple of 4. Don't round the value in the
// case that rounding up overflows.
@(private)
round4 :: proc "contextless" (value: $T) -> T where intrinsics.type_is_integer(T) {
	value_plus_3, overflow := intrinsics.overflow_add(value, 3)
	if overflow {
		return value
	}
	return value_plus_3 & ~T(3)
}

// The checksum of a font table: the sum of its big-endian u32s, which wraps
@(private)
compute_checksum :: proc "contextless" (buf: []u8) -> u32 {
	checksum: u32 = 0
	whole := len(buf) - len(buf) % 4
	for i := 0; i < whole; i += 4 {
		checksum += endian.unchecked_get_u32be(buf[i:])
	}

	// Treat sizes not aligned on 4 as if it were padded to 4 with 0's.
	for byte_, i in buf[whole:] {
		checksum += u32(byte_) << uint(24 - 8 * i)
	}

	return checksum
}

// Writes an OpenType table directory
//
// <https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-directory>
@(private)
write_table_directory_header :: proc(output: ^[dynamic]u8, flavor: Tag, num_tables: u16) {
	max_pow2: u16 = 0
	for u32(1) << (max_pow2 + 1) <= u32(num_tables) {
		max_pow2 += 1
	}
	entry_selector := max_pow2
	search_range: u16 = (u16(1) << max_pow2) << 4
	range_shift := u16((u32(num_tables) << 4) - u32(search_range))

	buf_put_u32(output, u32(transmute(u32be)flavor)) // sfnt version
	buf_put_u16(output, num_tables) // num_tables
	buf_put_u16(output, search_range) // searchRange
	buf_put_u16(output, entry_selector) // entrySelector
	buf_put_u16(output, range_shift) // rangeShift
}

// The decoders read through a `^[]u8` cursor, which each read advances past the
// bytes it took. A read that finds too few bytes returns `.Generic_Error` and
// leaves the cursor where it was.

@(private)
buf_try_get_u8 :: proc "contextless" (buf: ^[]u8) -> (value: u8, err: Wuff_Err) {
	if len(buf^) < 1 {
		return 0, .Generic_Error
	}
	value = buf[0]
	buf^ = buf[1:]
	return value, nil
}

// Big-endian.
@(private)
buf_try_get_u16 :: proc "contextless" (buf: ^[]u8) -> (value: u16, err: Wuff_Err) {
	if len(buf^) < 2 {
		return 0, .Generic_Error
	}
	value = endian.unchecked_get_u16be(buf^)
	buf^ = buf[2:]
	return value, nil
}

// Big-endian.
@(private)
buf_try_get_i16 :: proc "contextless" (buf: ^[]u8) -> (value: i16, err: Wuff_Err) {
	return i16(buf_try_get_u16(buf) or_return), nil
}

// Big-endian.
@(private)
buf_try_get_u32 :: proc "contextless" (buf: ^[]u8) -> (value: u32, err: Wuff_Err) {
	if len(buf^) < 4 {
		return 0, .Generic_Error
	}
	value = endian.unchecked_get_u32be(buf^)
	buf^ = buf[4:]
	return value, nil
}

// Fills `dst` from the cursor; when fewer than `len(dst)` bytes remain, copies
// nothing.
@(private)
buf_try_copy_to_slice :: proc "contextless" (buf: ^[]u8, dst: []u8) -> (err: Wuff_Err) {
	if len(buf^) < len(dst) {
		return .Generic_Error
	}
	copy(dst, buf^)
	buf^ = buf[len(dst):]
	return nil
}

// Skips `cnt` bytes. The caller has checked that as many remain: too few fail
// the bounds check.
@(private)
buf_advance :: proc(buf: ^[]u8, cnt: int) {
	buf^ = buf[cnt:]
}

// The decoders write big-endian: `buf_put_*` append to a `^[dynamic]u8`, and
// `slice_put_u32` writes over a `^[]u8` cursor.

@(private)
buf_put_u16 :: proc(out: ^[dynamic]u8, n: u16) {
	bytes := transmute([2]u8)u16be(n)
	append(out, ..bytes[:])
}

@(private)
buf_put_i16 :: proc(out: ^[dynamic]u8, n: i16) {
	buf_put_u16(out, u16(n))
}

@(private)
buf_put_u32 :: proc(out: ^[dynamic]u8, n: u32) {
	bytes := transmute([4]u8)u32be(n)
	append(out, ..bytes[:])
}

// Writes the first 4 bytes of `dst` and advances past them. The caller has
// checked that there are 4: too few fail the bounds check.
@(private)
slice_put_u32 :: proc(dst: ^[]u8, n: u32) {
	endian.unchecked_put_u32be(dst[:4], n)
	dst^ = dst[4:]
}
