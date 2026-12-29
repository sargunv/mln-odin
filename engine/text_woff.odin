package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:compress/deflate" // feature: font-face-shaper
@(require) import "core:encoding/endian" // feature: font-face-shaper
@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:strings" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import wuff "mln:third_party/wuff" // feature: font-face-shaper

// Decodes WOFF and WOFF2 font files to the SFNT (TrueType or OpenType) font
// they hold, before a face reads it. third_party/wuff decodes both; WOFF's
// zlib streams inflate through core:compress/deflate.

when FEATURE_FONT_FACE_SHAPER {
	// Why a WOFF or WOFF2 file didn't decode; `.None` when it did.
	@(private)
	Woff_Error :: enum u8 {
		None,
		// The WOFF file is malformed (its decoder gives no detail).
		Invalid_Woff,
		// The WOFF2 file is malformed (its decoder gives no detail).
		Invalid_Woff2,
	}

	// Writes nothing for `.None`.
	@(private)
	woff_error_format :: proc(b: ^strings.Builder, err: Woff_Error) {
		switch err {
		case .None:
		case .Invalid_Woff:
			strings.write_string(b, "invalid WOFF file")
		case .Invalid_Woff2:
			strings.write_string(b, "invalid WOFF2 file")
		}
	}

	when ODIN_TEST {
		// Whether `data` starts with the WOFF or WOFF2 signature.
		@(private, require_results)
		is_woff :: proc(data: []u8) -> bool {
			return len(data) >= 4 && (string(data[:4]) == "wOFF" || string(data[:4]) == "wOF2")
		}
	}

	// `data` as an SFNT font: decoded when it is a WOFF or WOFF2 file, with the
	// same face, else `data` itself, uncopied and unchecked.
	//
	// Takes ownership of `data`, also when it fails. A decoded font comes from
	// `allocator`; free the result with `font_data_destroy`.
	@(private, require_results)
	to_sfnt :: proc(data: Font_Data, allocator := context.allocator) -> (sfnt: Font_Data, err: Woff_Error) {
		data := data
		bytes_ := font_data_as_bytes(&data)
		signature := string(bytes_[:4]) if len(bytes_) >= 4 else ""
		decoded: [dynamic]u8
		switch signature {
		case "wOFF":
			decoded, err = decode_woff(bytes_, allocator)
		case "wOF2":
			decoded, err = decode_woff2(bytes_, allocator)
		case:
			return data, .None
		}
		defer font_data_destroy(&data)
		if err != .None {
			return {}, err
		}
		sfnt = font_data_with_face_index(font_data_from_dynamic(decoded, allocator), data.face_index)
		sfnt = font_data_with_variations(sfnt, slice.clone_to_dynamic(data.variations[:], allocator))
		return sfnt, .None
	}

	// Decodes a WOFF2 file. A collection decodes to a TrueType collection. Returns
	// memory from `allocator`; free it with `delete`.
	@(private, require_results)
	decode_woff2 :: proc(data: []u8, allocator := context.allocator) -> (sfnt: [dynamic]u8, err: Woff_Error) {
		decoded, wuff_err := wuff.decompress_woff2(data, allocator)
		if wuff_err != nil {
			return nil, .Invalid_Woff2
		}
		return decoded, .None
	}

	// Decodes a WOFF file: its tables, uncompressed, behind an SFNT header and
	// table directory. The checksums and the metadata aren't checked. Returns
	// memory from `allocator`; free it with `delete`.
	@(private, require_results)
	decode_woff :: proc(data: []u8, allocator := context.allocator) -> (sfnt: [dynamic]u8, err: Woff_Error) {
		if !tables_are_disjoint(data) {
			return nil, .Invalid_Woff
		}
		decoded, wuff_err := wuff.decompress_woff1_with_custom_z(data, inflate, allocator)
		if wuff_err != nil {
			return nil, .Invalid_Woff
		}
		return decoded, .None
	}

	// Whether the table directory of WOFF file `data` reads, with no two
	// tables' data overlapping. wuff checks that each table's data is in the
	// file but not this, and with it the decoded font is no larger than the
	// file's tables inflate to: tables sharing one zlib stream could otherwise
	// repeat it into a huge font.
	@(private = "file", require_results)
	tables_are_disjoint :: proc(data: []u8) -> bool {
		read_u32 :: proc(data: []u8, at: int) -> (value: u64, ok: bool) {
			if at > len(data) - 4 {
				return 0, false
			}
			return u64(endian.unchecked_get_u32be(data[at:at + 4])), true
		}
		if len(data) < 14 {
			return false
		}
		// Where each table's data start and end.
		ranges := make([][2]u64, int(endian.unchecked_get_u16be(data[12:14])), context.temp_allocator)
		for &range, i in ranges {
			entry := 44 + i * 20
			offset := read_u32(data, entry + 4) or_return
			length := read_u32(data, entry + 8) or_return
			range = {offset, offset + length}
		}
		support.sort_unstable_by(ranges, proc(a, b: [2]u64) -> bool {
			return a[0] < b[0] || a[0] == b[0] && a[1] < b[1]
		})
		for i in 1 ..< len(ranges) {
			if ranges[i - 1][1] > ranges[i][0] {
				return false
			}
		}
		return true
	}

	// Deflate's largest ratio of output to input, from the zlib manual.
	@(private = "file")
	MAX_DEFLATE_RATIO :: 1032

	// Inflates a WOFF table's zlib stream, which must hold exactly `length`
	// bytes. A `length` beyond what the stream can inflate to fails before
	// anything is allocated, so a small file can't claim a huge font.
	//
	// The `wuff.Decompress_Proc` that `decode_woff` passes. `ok` is false for a
	// stream that doesn't hold `length` bytes. Returns memory from `allocator`;
	// free it with `delete`.
	@(private = "file")
	inflate :: proc(compressed: []u8, length: int, allocator: runtime.Allocator) -> (table: [dynamic]u8, ok: bool) {
		// Room for `length` bytes; `ok` is false if there is no memory for
		// them.
		try_reserve_exact :: proc(length: int, allocator: runtime.Allocator) -> (table: [dynamic]u8, ok: bool) {
			support.fallible_scope()
			err: runtime.Allocator_Error
			table, err = make([dynamic]u8, 0, length, allocator)
			return table, err == nil
		}
		if length > support.saturating_mul(len(compressed), MAX_DEFLATE_RATIO) {
			return nil, false // table longer than its zlib stream can inflate to
		}
		table = try_reserve_exact(length, allocator) or_return
		// `length` bounds the output, which fits in `table`, and is required of it.
		if err := deflate.decompress_zlib_from_bytes(&table, compressed, length, allocator = allocator); err != nil {
			delete(table)
			return nil, false // zlib stream not of the table's length
		}
		return table, true
	}
}
