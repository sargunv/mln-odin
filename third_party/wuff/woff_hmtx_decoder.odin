package mln_third_party_wuff

// Data decoded from the WOFF2 hmtx table which can be used to reconstruct
// an open type hmtx table.
@(private)
Hmtx_Data :: struct {
	num_glyphs:     u16,
	num_hmetrics:   u16,
	advance_widths: [dynamic]u16, // Owned.
	lsbs:           [dynamic]i16, // Owned.
}

// Frees `self`'s arrays.
@(private)
hmtx_data_destroy :: proc(self: ^Hmtx_Data) {
	delete(self.advance_widths)
	delete(self.lsbs)
	self^ = {}
}

// Decode a WOFF2 transformed hmtx table
//
// <http://dev.w3.org/webfonts/WOFF2/spec/Overview.html#hmtx_table_format>
//
// Returns memory from `allocator`; free it with `hmtx_data_destroy`. Nothing
// is returned on error.
@(private)
decode_hmtx_table :: proc(
	input: ^[]u8,
	num_glyphs: u16,
	num_hmetrics: u16,
	x_mins: []i16,
	allocator := context.allocator,
) -> (
	hmtx_data: Hmtx_Data,
	err: Wuff_Err,
) {
	// Decode flags
	hmtx_flags: u8 = buf_try_get_u8(input) or_return
	has_proportional_lsbs: bool = (hmtx_flags & 1) == 0
	has_monospace_lsbs: bool = (hmtx_flags & 2) == 0

	// Bits 2-7 are reserved and MUST be zero.
	if (hmtx_flags & 0xFC) != 0 {
		return {}, .Generic_Error
	}

	// you say you transformed but there is little evidence of it
	if has_proportional_lsbs && has_monospace_lsbs {
		return {}, .Generic_Error
	}

	// Always equal, *regardless* of input data, unless we've made a programming error.
	if len(x_mins) != int(num_glyphs) {
		return {}, .Generic_Error
	}

	// num_glyphs 0 is OK if there is no 'glyf' but cannot then xform 'hmtx'.
	if num_hmetrics > num_glyphs {
		return {}, .Generic_Error
	}

	// "...only one entry need be in the array, but that entry is required."
	// <https://www.microsoft.com/typography/otspec/hmtx.htm>
	if num_hmetrics < 1 {
		return {}, .Generic_Error
	}

	// Read advance widths
	advance_widths := make([dynamic]u16, 0, int(num_hmetrics), allocator)
	defer if err != nil {
		delete(advance_widths)
	}
	for _ in 0 ..< num_hmetrics {
		append(&advance_widths, buf_try_get_u16(input) or_return)
	}

	// Read lsb (proportional) and leftSideBearing (monospace) values into the same array
	lsbs := make([dynamic]i16, 0, int(num_glyphs), allocator)
	defer if err != nil {
		delete(lsbs)
	}
	for i in 0 ..< num_hmetrics {
		append(&lsbs, (buf_try_get_i16(input) or_return) if has_proportional_lsbs else x_mins[i])
	}
	for i in num_hmetrics ..< num_glyphs {
		append(&lsbs, (buf_try_get_i16(input) or_return) if has_monospace_lsbs else x_mins[i])
	}

	hmtx_data = {
		num_glyphs     = num_glyphs,
		num_hmetrics   = num_hmetrics,
		advance_widths = advance_widths,
		lsbs           = lsbs,
	}
	return hmtx_data, nil
}

// The open type hmtx table of `hmtx_data`.
//
// Returns memory from `allocator`; free it with `delete`.
@(private)
generate_hmtx_table :: proc(hmtx_data: ^Hmtx_Data, allocator := context.allocator) -> [dynamic]u8 {
	num_glyphs := int(hmtx_data.num_glyphs)
	num_hmetrics := int(hmtx_data.num_hmetrics)

	hmtx_output_size: int = 2 * num_glyphs + 2 * num_hmetrics
	hmtx_table := make([dynamic]u8, 0, hmtx_output_size, allocator)
	for i in 0 ..< num_glyphs {
		if i < num_hmetrics {
			buf_put_u16(&hmtx_table, hmtx_data.advance_widths[i])
		}
		buf_put_i16(&hmtx_table, hmtx_data.lsbs[i])
	}

	return hmtx_table
}
