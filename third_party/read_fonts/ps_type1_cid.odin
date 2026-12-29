package mln_third_party_read_fonts

// The PostScript resource and binary maps of a CID-keyed Type 1 font.
//
// See Adobe Technical Note #5014, sections 5-6, and FreeType's `src/cid`.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "mln:support"

// The glyphs of a CID-keyed font.
//
// Free with `cid_data_destroy`.
@(private)
Cid_Data :: struct {
	data:   [dynamic]u8, // Owned.
	// Keep CID numbering, including holes. An invalid glyph must not prevent
	// other glyphs in the font from being used.
	glyphs: [dynamic]Maybe(Cid_Glyph), // Owned.
}

@(private)
Cid_Glyph :: struct {
	subfont: u32,
	data:    Range(int),
}

@(private)
cid_data_destroy :: proc(self: ^Cid_Data) {
	delete(self.data)
	delete(self.glyphs)
	self^ = {}
}

// Whether `data` starts as a CID-keyed font does.
@(private)
is_cid :: proc(data: []u8) -> bool {
	return strings.has_prefix(string(data), "%!PS-Adobe-3.0 Resource-CIDFont")
}

@(private = "file")
Font_Dict :: struct {
	subfont:         Type1_Subfont, // Owned.
	len_iv:          i64,
	subr_map_offset: int,
	subr_count:      int,
	sd_bytes:        int,
}

@(private = "file")
font_dict_default :: proc(allocator: runtime.Allocator) -> Font_Dict {
	return {subfont = type1_subfont_default(allocator), len_iv = 4}
}

// The CID-keyed font in `data`. Returns memory from `allocator`; free with
// `type1_font_destroy`.
@(private)
cid_load :: proc(data: []u8, allocator := context.allocator) -> (font: Type1_Font, ok: bool) {
	font = type1_font_empty(allocator)
	defer if !ok {
		type1_font_destroy(&font)
	}
	parser := Type1_Parser {
		data = data,
	}
	dicts := make([dynamic]Font_Dict, allocator)
	// The font takes the subfonts at the end.
	defer {
		for &dict in dicts {
			subrs_destroy(&dict.subfont.subrs)
		}
		delete(dicts)
	}
	dict_index: Maybe(int)
	dicts_seen := 0
	cid_count := 0
	cid_map_offset := 0
	fd_bytes := 0
	gd_bytes := 0
	previous: [2]Maybe(Type1_Token)
	hex_data: [dynamic]u8 // Owned.
	defer delete(hex_data)
	binary: []u8 // Borrows `data` or `hex_data`.
	read: for {
		token := type1_parser_next_token(&parser, true) or_return
		#partial switch t in token {
		case Type1_Token_Comment:
			comment := string(t)
			// These markers delimit font dictionaries in the resource
			// format. Tokenizing comments avoids matching text in strings
			// and procedures. FreeType uses the same markers.
			if strings.has_prefix(comment, "%ADOBeginFontDict") {
				if dicts_seen >= len(dicts) {
					return
				}
				dict_index = dicts_seen
				dicts_seen += 1
			} else if strings.has_prefix(comment, "%ADOEndFontDict") {
				dict_index = nil
			}
			continue read
		case Type1_Token_Raw:
			if string(t) != "StartData" {
				break
			}
			length_token := previous[1].? or_return
			length := support.try_int_cast(int, length_token.(i64) or_return) or_return
			// StartData consumes exactly one separator. In binary data,
			// the next byte can itself be whitespace.
			if !is_whitespace(type1_parser_next_byte(&parser) or_return) {
				return
			}
			bytes := get_range(data, parser.pos, len(data)) or_return
			kind := previous[0].? or_return
			switch string(kind.(Type1_Token_Lit_String) or_return) {
			case "Hex":
				hex_data = read_hex(bytes, length, allocator) or_return
				binary = hex_data[:]
			case "Binary":
				binary = get_range(bytes, 0, length) or_return
			case:
				return
			}
			break read
		case Type1_Token_Name:
			if string(t) == "sfnts" {
				return // CIDFontType 2 is not Type 1.
			}
			if index, in_dict := dict_index.?; in_dict {
				read_font_dict_entry(&parser, string(t), &font, &dicts[index]) or_return
				break
			}
			switch string(t) {
			case "CIDFontName":
				type1_parser_replace_string(&parser, &font.name, allocator)
			case "CIDFontType":
				if (type1_parser_read_int(&parser) or_return) != 0 {
					return
				}
			case "CIDCount":
				cid_count = read_usize(&parser) or_return
			case "CIDMapOffset":
				cid_map_offset = read_usize(&parser) or_return
			case "FDBytes":
				fd_bytes = read_usize(&parser) or_return
			case "GDBytes":
				gd_bytes = read_usize(&parser) or_return
			case "FDArray":
				// Repeated declarations would invalidate the
				// dictionary indices already read.
				if len(dicts) != 0 {
					return
				}
				count := read_usize(&parser) or_return
				type1_parser_expect(&parser, raw_token("array")) or_return
				// Every dictionary needs at least its marker.
				if count == 0 || count > len(data) / 17 {
					return
				}
				reserve(&dicts, count)
				for _ in 0 ..< count {
					append(&dicts, font_dict_default(allocator))
				}
			case "FontBBox":
				b := type1_parser_read_font_bbox(&parser) or_return
				font.bbox = {
					x_min = b[0],
					y_min = b[1],
					x_max = b[2],
					y_max = b[3],
				}
			case "FullName":
				type1_parser_replace_string(&parser, &font.full_name, allocator)
			case "FamilyName":
				type1_parser_replace_string(&parser, &font.family_name, allocator)
			case "Weight":
				type1_parser_replace_string(&parser, &font.weight, allocator)
			case "version":
				type1_parser_replace_string(&parser, &font.version, allocator)
			case "Notice":
				type1_parser_replace_string(&parser, &font.notice, allocator)
			case "ItalicAngle":
				font.italic_angle = type1_parser_read_num_as_int(&parser) or_return
			case "isFixedPitch":
				font.is_fixed_pitch = type1_token_is_raw(type1_parser_next(&parser) or_return, "true")
			case "UnderlinePosition":
				font.underline_position = type1_parser_read_num_as_int(&parser) or_return
			case "UnderlineThickness":
				font.underline_thickness = type1_parser_read_num_as_int(&parser) or_return
			}
		}
		previous = {previous[1], token}
	}
	if len(dicts) == 0 || dicts_seen != len(dicts) || fd_bytes > 4 || gd_bytes < 1 || gd_bytes > 4 {
		return
	}
	// Bound both index allocations and the sentinel used to find the last
	// glyph's end before reading any entries.
	_ = support.try_int_cast(u32, cid_count) or_return
	entry_size := fd_bytes + gd_bytes
	map_ := index_range(binary, cid_map_offset, cid_count, entry_size) or_return

	// Overlapping source ranges must not amplify a small file into unbounded
	// decoded storage. Base the budget on the complete input, including font
	// dictionaries, to allow shared subroutine maps as FreeType does.
	budget := usize_checked_mul(len(data), 4) or_return
	for &dict in dicts {
		if dict.sd_bytes > 4 || (dict.subr_count != 0 && dict.sd_bytes == 0) {
			return
		}
		if dict.subr_count == 0 {
			continue
		}
		subr_map := index_range(binary, dict.subr_map_offset, dict.subr_count, dict.sd_bytes) or_return
		// Count index storage/work too: many FDs can point at the same map
		// of zero-length subroutines without consuming any charstring bytes.
		budget_spend(&budget, len(subr_map)) or_return
		subrs := &dict.subfont.subrs
		subrs.is_dense = true
		for index in 0 ..< dict.subr_count {
			start := read_offset(subr_map, index * dict.sd_bytes, dict.sd_bytes) or_return
			end := read_offset(subr_map, (index + 1) * dict.sd_bytes, dict.sd_bytes) or_return
			bytes := get_range(binary, start, end) or_return
			range := append_budgeted_charstring(&subrs.data, bytes, dict.len_iv, &budget) or_return
			append(&subrs.index, Subrs_Index{support.try_int_cast(u32, index) or_return, range})
		}
	}
	font.cid = Cid_Data {
		data   = make([dynamic]u8, allocator),
		glyphs = make([dynamic]Maybe(Cid_Glyph), 0, cid_count, allocator),
	}
	cid, _ := &font.cid.?
	for index in 0 ..< cid_count {
		pos := index * entry_size
		subfont := read_offset(map_, pos, fd_bytes) or_return
		start := read_offset(map_, pos + fd_bytes, gd_bytes) or_return
		end := read_offset(map_, pos + entry_size + fd_bytes, gd_bytes) or_return
		glyph: Maybe(Cid_Glyph)
		if bytes, has_bytes := get_range(binary, start, end); has_bytes && 0 <= subfont && subfont < len(dicts) {
			dict := &dicts[subfont]
			if len(bytes) == 0 {
				// An empty charstring is a valid empty slot, even when lenIV > 0.
				glyph = Cid_Glyph{u32(subfont), {len(cid.data), len(cid.data)}}
			} else if dict.len_iv < 0 || dict.len_iv <= i64(len(bytes)) {
				range := append_budgeted_charstring(&cid.data, bytes, dict.len_iv, &budget) or_return
				glyph = Cid_Glyph{u32(subfont), range}
			}
		}
		append(&cid.glyphs, glyph)
	}
	type1_subfonts_destroy(&font.subfonts)
	font.subfonts = make([dynamic]Type1_Subfont, 0, len(dicts), allocator)
	for &dict in dicts {
		append(&font.subfonts, dict.subfont)
		dict.subfont = {}
	}
	// There is no top level outline transform. FreeType defaults the face's
	// UPEM to 1000 if none of the dictionaries supplied a nonzero value.
	if font.upem == 0 {
		font.upem = 1000
	}
	return font, true
}

// Reads the value of `name`, an entry of a font dictionary.
@(private = "file")
read_font_dict_entry :: proc(parser_: ^Type1_Parser, name: string, font: ^Type1_Font, dict: ^Font_Dict) -> bool {
	switch name {
	case "FontMatrix":
		scaled, changes_upem := type1_parser_read_font_matrix_with_scale(parser_) or_return
		dict.subfont.matrix_ = scaled.matrix_
		// Like FreeType, a non-default matrix updates the
		// face UPEM; subsequent default matrices leave it.
		if changes_upem {
			font.upem = i32(u16(scaled.scale))
		}
	case "lenIV":
		dict.len_iv = type1_parser_read_int(parser_) or_return
	case "SubrMapOffset":
		dict.subr_map_offset = read_usize(parser_) or_return
	case "SubrCount":
		dict.subr_count = read_usize(parser_) or_return
	case "SDBytes":
		dict.sd_bytes = read_usize(parser_) or_return
	case "FontType":
		return (type1_parser_read_int(parser_) or_return) == 1
	}
	return true
}

// A non-negative integer.
@(private = "file")
read_usize :: proc(parser_: ^Type1_Parser) -> (value: int, ok: bool) {
	n := type1_parser_read_int(parser_) or_return
	if n < 0 {
		return
	}
	return support.try_int_cast(int, n)
}

// `ok` is false where `a * b` is past what an `int` holds.
@(private = "file")
usize_checked_mul :: proc "contextless" (a, b: int) -> (product: int, ok: bool) {
	overflow: bool
	product, overflow = intrinsics.overflow_mul(a, b)
	return product, !overflow
}

// The bytes at `start` of an index with `count` entries of `entry_size` bytes
// and a sentinel after them.
@(private = "file")
index_range :: proc(binary: []u8, start, count, entry_size: int) -> (bytes_: []u8, ok: bool) {
	if count == max(int) {
		return
	}
	size := usize_checked_mul(count + 1, entry_size) or_return
	end, overflow := intrinsics.overflow_add(start, size)
	if overflow {
		return
	}
	return get_range(binary, start, end)
}

// The big-endian number in the `width` bytes at `start`. One that an `int` does
// not hold is negative.
@(private = "file")
read_offset :: proc(data: []u8, start, width: int) -> (offset: int, ok: bool) {
	bytes := get_range(data, start, start + width) or_return
	value: u32
	for byte in bytes {
		value = (value << 8) | u32(byte)
	}
	return int(value), true
}

// Takes `count` off `budget`; `ok` is false when it does not have as much.
@(private = "file")
budget_spend :: proc(budget: ^int, count: int) -> bool {
	if count > budget^ {
		return false
	}
	budget^ -= count
	return true
}

@(private = "file")
append_budgeted_charstring :: proc(
	out: ^[dynamic]u8,
	bytes_: []u8,
	len_iv: i64,
	budget: ^int,
) -> (
	range: Range(int),
	ok: bool,
) {
	budget_spend(budget, len(bytes_)) or_return
	start := len(out)
	// Empty subroutine slots have no encryption padding, even when lenIV > 0.
	if len(bytes_) != 0 {
		if len_iv > i64(len(bytes_)) {
			return
		}
		append_charstring(out, bytes_, len_iv)
	}
	return {start, len(out)}, true
}

// The `length` bytes that hex digits at the start of `data` state. Returns
// memory from `allocator`.
@(private)
read_hex :: proc(data: []u8, length: int, allocator := context.allocator) -> (out: [dynamic]u8, ok: bool) {
	// Each output byte needs two digits, except a final padded nibble.
	if length > len(data) / 2 + len(data) % 2 {
		return
	}
	// Validate only the requested bytes. Unlike eexec, CID data rejects
	// invalid digits and requires '>' to pad a final nibble.
	end := 0
	digits := 0
	for digits / 2 < length {
		if end >= len(data) {
			return
		}
		byte := data[end]
		end += 1
		if byte == '>' {
			break
		}
		if is_whitespace(byte) {
			continue
		}
		if !is_ascii_hexdigit(byte) {
			return
		}
		digits += 1
	}
	out = make([dynamic]u8, 0, length, allocator)
	it := decode_hex(data[:end])
	for byte in decode_hex_next(&it) {
		append(&out, byte)
	}
	if len(out) != length {
		delete(out)
		return nil, false
	}
	return out, true
}
