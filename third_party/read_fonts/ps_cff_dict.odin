package mln_third_party_read_fonts

// Parsing for PostScript DICTs.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

// PostScript DICT operator.
//
// See "Table 9 Top DICT Operator Entries" and "Table 23 Private DICT
// Operators" at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf>
// derive(Debug)
Operator :: enum u8 {
	Version,
	Notice,
	Full_Name,
	Family_Name,
	Weight,
	Font_Bbox,
	Charstrings_Offset,
	Private_Dict_Range,
	Variation_Store_Offset,
	Copyright,
	Is_Fixed_Pitch,
	Italic_Angle,
	Underline_Position,
	Underline_Thickness,
	Paint_Type,
	Charstring_Type,
	Font_Matrix,
	Stroke_Width,
	Fd_Array_Offset,
	Fd_Select_Offset,
	Blue_Values,
	Other_Blues,
	Family_Blues,
	Family_Other_Blues,
	Subrs_Offset,
	Variation_Store_Index,
	Blue_Scale,
	Blue_Shift,
	Blue_Fuzz,
	Language_Group,
	Expansion_Factor,
	Encoding,
	Charset,
	Unique_Id,
	Xuid,
	Synthetic_Base,
	Post_Script,
	Base_Font_Name,
	Base_Font_Blend,
	Ros,
	Cid_Font_Version,
	Cid_Font_Revision,
	Cid_Font_Type,
	Cid_Count,
	Uid_Base,
	Font_Name,
	Std_Hw,
	Std_Vw,
	Default_Width_X,
	Nominal_Width_X,
	Blend,
	Stem_Snap_H,
	Stem_Snap_V,
	Force_Bold,
	Initial_Random_Seed,
}

@(private = "file")
operator_from_opcode :: proc(opcode: u8) -> (op: Operator, ok: bool) {
	switch opcode {
	// Top DICT operators
	case 0:
		return .Version, true
	case 1:
		return .Notice, true
	case 2:
		return .Full_Name, true
	case 3:
		return .Family_Name, true
	case 4:
		return .Weight, true
	case 5:
		return .Font_Bbox, true
	case 13:
		return .Unique_Id, true
	case 14:
		return .Xuid, true
	case 15:
		return .Charset, true
	case 16:
		return .Encoding, true
	case 17:
		return .Charstrings_Offset, true
	case 18:
		return .Private_Dict_Range, true
	case 24:
		return .Variation_Store_Offset, true
	// Private DICT operators
	case 6:
		return .Blue_Values, true
	case 7:
		return .Other_Blues, true
	case 8:
		return .Family_Blues, true
	case 9:
		return .Family_Other_Blues, true
	case 10:
		return .Std_Hw, true
	case 11:
		return .Std_Vw, true
	case 19:
		return .Subrs_Offset, true
	case 20:
		return .Default_Width_X, true
	case 21:
		return .Nominal_Width_X, true
	case 22:
		return .Variation_Store_Index, true
	case 23:
		return .Blend, true
	// Font DICT only uses PrivateDictRange
	}
	return
}

@(private = "file")
operator_from_extended_opcode :: proc(opcode: u8) -> (op: Operator, ok: bool) {
	switch opcode {
	// Top DICT operators
	case 0:
		return .Copyright, true
	case 1:
		return .Is_Fixed_Pitch, true
	case 2:
		return .Italic_Angle, true
	case 3:
		return .Underline_Position, true
	case 4:
		return .Underline_Thickness, true
	case 5:
		return .Paint_Type, true
	case 6:
		return .Charstring_Type, true
	case 7:
		return .Font_Matrix, true
	case 8:
		return .Stroke_Width, true
	case 20:
		return .Synthetic_Base, true
	case 21:
		return .Post_Script, true
	case 22:
		return .Base_Font_Name, true
	case 23:
		return .Base_Font_Blend, true
	case 30:
		return .Ros, true
	case 31:
		return .Cid_Font_Version, true
	case 32:
		return .Cid_Font_Revision, true
	case 33:
		return .Cid_Font_Type, true
	case 34:
		return .Cid_Count, true
	case 35:
		return .Uid_Base, true
	case 36:
		return .Fd_Array_Offset, true
	case 37:
		return .Fd_Select_Offset, true
	case 38:
		return .Font_Name, true
	// Private DICT operators
	case 9:
		return .Blue_Scale, true
	case 10:
		return .Blue_Shift, true
	case 11:
		return .Blue_Fuzz, true
	case 12:
		return .Stem_Snap_H, true
	case 13:
		return .Stem_Snap_V, true
	case 14:
		return .Force_Bold, true
	case 17:
		return .Language_Group, true
	case 18:
		return .Expansion_Factor, true
	case 19:
		return .Initial_Random_Seed, true
	}
	return
}

// Either a PostScript DICT operator or a (numeric) operand.
Token :: union #no_nil {
	// An operator parsed from a DICT.
	Operator,
	// An opcode that is not a known operator.
	//
	// Reported rather than refused: a DICT containing one is still a DICT, and
	// what to do about it is the caller's decision. FreeType ignores unknown
	// operators and clears the stack, which is what `entries` does; refusing
	// here would leave a caller no way to do the same through the raw view.
	Token_Invalid_Operator,
	// As `Token_Invalid_Operator`, for the two-byte form.
	//
	// Carries the extended opcode only; the byte before it is always the
	// escape.
	Token_Invalid_Two_Byte_Operator,
	// A number parsed from a DICT. If the source was in
	// binary coded decimal format, then the second field
	// contains the parsed components.
	Token_Operand,
}

Token_Invalid_Operator :: distinct u8

Token_Invalid_Two_Byte_Operator :: distinct u8

Token_Operand :: struct {
	number:     Number,
	components: Maybe(Bcd_Components),
}

// An operand without the components of a binary coded decimal.
token_from_number :: proc(value: Number) -> Token {
	return Token_Operand{number = value}
}

// Iterator over the raw operands and operators of DICT data; iterate with
// `tokens_iter_next`.
Tokens_Iter :: struct {
	cursor: Cursor,
}

// Given a byte slice containing DICT data, returns an iterator yielding
// raw operands and operators.
//
// This does not perform any additional processing such as type conversion,
// delta decoding or blending. The iterator borrows `dict_data`.
tokens :: proc(dict_data: []u8) -> Tokens_Iter {
	return {cursor = font_data_cursor(Font_Data{dict_data})}
}

// `ok` is false at the end of the data; otherwise the token, or the error that
// reading it met.
tokens_iter_next :: proc(it: ^Tokens_Iter) -> (token: Token, err: Error, ok: bool) {
	if cursor_remaining_bytes(&it.cursor) == 0 {
		return
	}
	token, err = parse_token(&it.cursor)
	return token, err, true
}

// Escape opcode for accessing extensions.
@(private = "file")
ESCAPE :: u8(12)

@(private = "file")
parse_token :: proc(cursor: ^Cursor) -> (token: Token, err: Error) {
	b0, read_err := cursor_read(cursor, u8)
	error_from_read_error(read_err) or_return
	if b0 == ESCAPE {
		b1, read_err1 := cursor_read(cursor, u8)
		error_from_read_error(read_err1) or_return
		if op, ok := operator_from_extended_opcode(b1); ok {
			return op, .None
		}
		return Token_Invalid_Two_Byte_Operator(b1), .None
	}
	// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-3-operand-encoding>
	switch b0 {
	case 28, 29, 32 ..= 254:
		return token_from_number(parse_int(cursor, b0) or_return), .None
	case 30:
		components := bcd_components_parse(cursor) or_return
		return Token_Operand{bcd_components_value(&components, false), components}, .None
	}
	if op, ok := operator_from_opcode(b0); ok {
		return op, .None
	}
	return Token_Invalid_Operator(b0), .None
}

// PostScript DICT Operator with its associated operands.
//
// An offset may be negative, which every check treats as out of bounds.
Entry :: union #no_nil {
	Entry_Version,
	Entry_Notice,
	Entry_Full_Name,
	Entry_Family_Name,
	Entry_Weight,
	[4]font_types.Fixed, // FontBbox
	Entry_Charstrings_Offset,
	Range(int), // PrivateDictRange
	Entry_Variation_Store_Offset,
	Entry_Copyright,
	Entry_Is_Fixed_Pitch,
	Entry_Italic_Angle,
	Entry_Underline_Position,
	Entry_Underline_Thickness,
	Entry_Paint_Type,
	Entry_Charstring_Type,
	Scaled_Font_Matrix, // FontMatrix
	Entry_Stroke_Width,
	Entry_Fd_Array_Offset,
	Entry_Fd_Select_Offset,
	Entry_Blue_Values,
	Entry_Other_Blues,
	Entry_Family_Blues,
	Entry_Family_Other_Blues,
	Entry_Subrs_Offset,
	u16, // VariationStoreIndex
	Entry_Blue_Scale,
	Entry_Blue_Shift,
	Entry_Blue_Fuzz,
	Entry_Language_Group,
	Entry_Expansion_Factor,
	Entry_Encoding,
	Entry_Charset,
	Entry_Unique_Id,
	Entry_Xuid,
	Entry_Synthetic_Base,
	Entry_Post_Script,
	Entry_Base_Font_Name,
	Entry_Base_Font_Blend,
	Entry_Ros,
	Entry_Cid_Font_Version,
	Entry_Cid_Font_Revision,
	Entry_Cid_Font_Type,
	u32, // CidCount
	Entry_Uid_Base,
	Entry_Font_Name,
	Entry_Std_Hw,
	Entry_Std_Vw,
	Entry_Default_Width_X,
	Entry_Nominal_Width_X,
	Entry_Stem_Snap_H,
	Entry_Stem_Snap_V,
	Entry_Force_Bold,
	Entry_Initial_Random_Seed,
}

Entry_Version :: distinct Sid
Entry_Notice :: distinct Sid
Entry_Full_Name :: distinct Sid
Entry_Family_Name :: distinct Sid
Entry_Weight :: distinct Sid
Entry_Charstrings_Offset :: distinct int
Entry_Variation_Store_Offset :: distinct int
Entry_Copyright :: distinct Sid
Entry_Is_Fixed_Pitch :: distinct bool
Entry_Italic_Angle :: distinct font_types.Fixed
Entry_Underline_Position :: distinct font_types.Fixed
Entry_Underline_Thickness :: distinct font_types.Fixed
Entry_Paint_Type :: distinct i32
Entry_Charstring_Type :: distinct i32
Entry_Stroke_Width :: distinct font_types.Fixed
Entry_Fd_Array_Offset :: distinct int
Entry_Fd_Select_Offset :: distinct int
Entry_Blue_Values :: distinct Blues
Entry_Other_Blues :: distinct Blues
Entry_Family_Blues :: distinct Blues
Entry_Family_Other_Blues :: distinct Blues
Entry_Subrs_Offset :: distinct int
Entry_Blue_Scale :: distinct font_types.Fixed
Entry_Blue_Shift :: distinct font_types.Fixed
Entry_Blue_Fuzz :: distinct font_types.Fixed
Entry_Language_Group :: distinct i32
Entry_Expansion_Factor :: distinct font_types.Fixed
Entry_Encoding :: distinct int
Entry_Charset :: distinct int
Entry_Unique_Id :: distinct i32
Entry_Xuid :: struct {}
Entry_Synthetic_Base :: distinct i32
Entry_Post_Script :: distinct Sid
Entry_Base_Font_Name :: distinct Sid
Entry_Base_Font_Blend :: struct {}
Entry_Ros :: struct {
	registry:   Sid,
	ordering:   Sid,
	supplement: font_types.Fixed,
}
Entry_Cid_Font_Version :: distinct font_types.Fixed
Entry_Cid_Font_Revision :: distinct font_types.Fixed
Entry_Cid_Font_Type :: distinct i32
Entry_Uid_Base :: distinct i32
Entry_Font_Name :: distinct Sid
Entry_Std_Hw :: distinct font_types.Fixed
Entry_Std_Vw :: distinct font_types.Fixed
Entry_Default_Width_X :: distinct font_types.Fixed
Entry_Nominal_Width_X :: distinct font_types.Fixed
Entry_Stem_Snap_H :: distinct Stem_Snaps
Entry_Stem_Snap_V :: distinct Stem_Snaps
Entry_Force_Bold :: distinct bool
Entry_Initial_Random_Seed :: distinct i32

// Iterator over the entries of DICT data; iterate with
// `entries_iter_next`.
//
// It borrows the DICT data, and the blend state's store and coordinates.
Entries_Iter :: struct {
	dict_data:           []u8,
	blend_state:         Maybe(Blend_State),
	unhinted_private:    bool,
	stack:               Stack,
	last_bcd_components: Maybe(Bcd_Components),
	cursor:              Cursor,
	cursor_pos:          int,
}

// Given a byte slice containing DICT data, returns an iterator yielding
// each operator with its associated operands.
//
// This performs appropriate type conversions, decodes deltas and applies
// blending.
//
// If processing a Private DICT from a CFF2 table and an item variation
// store is present, then `blend_state` must be provided.
entries :: proc(dict_data: []u8, blend_state: Maybe(Blend_State)) -> Entries_Iter {
	return entries_impl(dict_data, blend_state, false)
}

// Reads only the fields needed by an unhinted Private DICT subfont, sharing
// tokenization, blend state, and special operand handling with the full reader.
@(private)
unhinted_private_entries :: proc(dict_data: []u8, blend_state: Maybe(Blend_State)) -> Entries_Iter {
	return entries_impl(dict_data, blend_state, true)
}

@(private = "file")
entries_impl :: proc(dict_data: []u8, blend_state: Maybe(Blend_State), unhinted_private: bool) -> Entries_Iter {
	return {
		dict_data = dict_data,
		blend_state = blend_state,
		unhinted_private = unhinted_private,
		cursor = font_data_cursor(Font_Data{dict_data}),
	}
}

// `ok` is false at the end; otherwise the entry, or the error that reading it
// met.
entries_iter_next :: proc(it: ^Entries_Iter) -> (entry: Entry, err: Error, ok: bool) {
	for cursor_remaining_bytes(&it.cursor) != 0 {
		// Operands go straight onto the stack rather than through a `Token`:
		// this loop is the hot part of subfont construction, and a token
		// carries binary coded decimal state that only one operator reads.
		b0, read_err := cursor_read(&it.cursor, u8)
		if read_err != nil {
			return entry, error_from_read_error(read_err), true
		}
		op: Operator
		switch b0 {
		// See <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-3-operand-encoding>
		case 28, 29, 32 ..= 254:
			it.last_bcd_components = nil
			number, parse_err := parse_int(&it.cursor, b0)
			if parse_err == .None {
				parse_err = stack_push(&it.stack, number)
			}
			if parse_err != .None {
				return entry, parse_err, true
			}
			continue
		case 30:
			components, parse_err := bcd_components_parse(&it.cursor)
			if parse_err != .None {
				return entry, parse_err, true
			}
			parse_err = stack_push(&it.stack, bcd_components_value(&components, false))
			it.last_bcd_components = components
			if parse_err != .None {
				return entry, parse_err, true
			}
			continue
		case:
			found: bool
			if b0 == ESCAPE {
				b1, read_err1 := cursor_read(&it.cursor, u8)
				if read_err1 != nil {
					return entry, error_from_read_error(read_err1), true
				}
				op, found = operator_from_extended_opcode(b1)
			} else {
				op, found = operator_from_opcode(b0)
			}
			if !found {
				// Some buggy fonts have invalid dict operators. Clear
				// the stack and attempt to continue.
				// FreeType only processes known fields:
				// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/cff/cffparse.c#L1328>
				// And then clears the stack regardless:
				// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/cff/cffparse.c#L1469>
				stack_clear(&it.stack)
				continue
			}
		}
		if op == .Blend || op == .Variation_Store_Index {
			state, has_state := &it.blend_state.?
			if !has_state {
				return entry, .Missing_Resource, true
			}
			if op == .Variation_Store_Index {
				ix, ix_err := stack_get_i32(&it.stack, 0)
				if ix_err == .None {
					ix_err = blend_state_set_store_index(state, u16(ix))
				}
				if ix_err != .None {
					return entry, ix_err, true
				}
			}
			if op == .Blend {
				if blend_err := stack_apply_blend(&it.stack, state); blend_err != .None {
					return entry, blend_err, true
				}
				continue
			}
		}
		keep :=
			!it.unhinted_private ||
			(op == .Subrs_Offset || op == .Variation_Store_Index || op == .Default_Width_X || op == .Nominal_Width_X)
		if op == .Blue_Scale {
			// FreeType parses BlueScale using a scaling factor of
			// 1000, presumably to capture more precision in the
			// fractional part. We do the same.
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/master/src/cff/cfftoken.h?ref_type=heads#L87>
			if bcd_components, has_bcd := it.last_bcd_components.?; has_bcd {
				it.last_bcd_components = nil
				// If the most recent numeric value was parsed as a
				// binary coded decimal then recompute the value using
				// the desired scaling and replace it on the stack
				if _, pop_err := stack_pop_fixed(&it.stack); pop_err != .None {
					return
				}
				if stack_push(&it.stack, bcd_components_value(&bcd_components, true)) != .None {
					return
				}
			}
		}
		if op == .Font_Matrix {
			// FontMatrix is also parsed specially... *sigh*
			// Redo the entire thing with special scaling factors
			// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/f1cd6dbfa0c98f352b698448f40ac27e8fb3832e/src/cff/cffparse.c#L623>
			// Dump the current values
			stack_clear(&it.stack)
			it.last_bcd_components = nil
			// Now reparse with dynamic scaling
			cursor := font_data_cursor(Font_Data{it.dict_data})
			cursor_advance_by(&cursor, it.cursor_pos)
			if matrix_, parsed := scaled_font_matrix_parse(&cursor); parsed && keep {
				return matrix_, .None, true
			}
			continue
		}
		it.last_bcd_components = nil
		entry_err: Error
		if keep {
			entry, entry_err = parse_entry(op, &it.stack)
		}
		stack_clear(&it.stack)
		pos, pos_err := cursor_position(&it.cursor)
		it.cursor_pos = pos if pos_err == nil else 0
		if keep {
			return entry, entry_err, true
		}
	}
	return
}

@(private = "file")
parse_entry :: proc(op: Operator, stack: ^Stack) -> (entry: Entry, err: Error) {
	switch op {
	case .Version:
		return Entry_Version(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Notice:
		return Entry_Notice(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Full_Name:
		return Entry_Full_Name(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Family_Name:
		return Entry_Family_Name(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Weight:
		return Entry_Weight(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Font_Bbox:
		return [4]font_types.Fixed {
				stack_get_fixed(stack, 0) or_return,
				stack_get_fixed(stack, 1) or_return,
				stack_get_fixed(stack, 2) or_return,
				stack_get_fixed(stack, 3) or_return,
			},
			.None
	case .Charstrings_Offset:
		return Entry_Charstrings_Offset(stack_pop_i32(stack) or_return), .None
	case .Private_Dict_Range:
		len := stack_get_i32(stack, 0) or_return
		start := stack_get_i32(stack, 1) or_return
		// The operands are taken as unsigned: a range from a negative start to
		// a positive end overflows.
		end, overflow := intrinsics.overflow_add(u64(int(start)), u64(int(len)))
		if overflow {
			return entry, .Malformed
		}
		return Range(int){int(start), int(end)}, .None
	case .Variation_Store_Offset:
		return Entry_Variation_Store_Offset(stack_pop_i32(stack) or_return), .None
	case .Copyright:
		return Entry_Copyright(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Is_Fixed_Pitch:
		return Entry_Is_Fixed_Pitch((stack_pop_i32(stack) or_return) != 0), .None
	case .Italic_Angle:
		return Entry_Italic_Angle(stack_pop_fixed(stack) or_return), .None
	case .Underline_Position:
		return Entry_Underline_Position(stack_pop_fixed(stack) or_return), .None
	case .Underline_Thickness:
		return Entry_Underline_Thickness(stack_pop_fixed(stack) or_return), .None
	case .Paint_Type:
		return Entry_Paint_Type(stack_pop_i32(stack) or_return), .None
	case .Charstring_Type:
		return Entry_Charstring_Type(stack_pop_i32(stack) or_return), .None
	case .Font_Matrix:
		// `entries_iter_next` handles FontMatrix.
		return entry, .Invalid_Operation
	case .Stroke_Width:
		return Entry_Stroke_Width(stack_pop_fixed(stack) or_return), .None
	case .Fd_Array_Offset:
		return Entry_Fd_Array_Offset(stack_pop_i32(stack) or_return), .None
	case .Fd_Select_Offset:
		return Entry_Fd_Select_Offset(stack_pop_i32(stack) or_return), .None
	case .Blue_Values:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Blue_Values(blues_from_stack(stack)), .None
	case .Other_Blues:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Other_Blues(blues_from_stack(stack)), .None
	case .Family_Blues:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Family_Blues(blues_from_stack(stack)), .None
	case .Family_Other_Blues:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Family_Other_Blues(blues_from_stack(stack)), .None
	case .Subrs_Offset:
		return Entry_Subrs_Offset(stack_pop_i32(stack) or_return), .None
	case .Variation_Store_Index:
		return u16(stack_pop_i32(stack) or_return), .None
	case .Blue_Scale:
		return Entry_Blue_Scale(stack_pop_fixed(stack) or_return), .None
	case .Blue_Shift:
		return Entry_Blue_Shift(stack_pop_fixed(stack) or_return), .None
	case .Blue_Fuzz:
		return Entry_Blue_Fuzz(stack_pop_fixed(stack) or_return), .None
	case .Language_Group:
		return Entry_Language_Group(stack_pop_i32(stack) or_return), .None
	case .Expansion_Factor:
		return Entry_Expansion_Factor(stack_pop_fixed(stack) or_return), .None
	case .Encoding:
		return Entry_Encoding(stack_pop_i32(stack) or_return), .None
	case .Charset:
		return Entry_Charset(stack_pop_i32(stack) or_return), .None
	case .Unique_Id:
		return Entry_Unique_Id(stack_pop_i32(stack) or_return), .None
	case .Xuid:
		return Entry_Xuid{}, .None
	case .Synthetic_Base:
		return Entry_Synthetic_Base(stack_pop_i32(stack) or_return), .None
	case .Post_Script:
		return Entry_Post_Script(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Base_Font_Name:
		return Entry_Base_Font_Name(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Base_Font_Blend:
		return Entry_Base_Font_Blend{}, .None
	case .Ros:
		return Entry_Ros {
				registry = Sid(u16(stack_get_i32(stack, 0) or_return)),
				ordering = Sid(u16(stack_get_i32(stack, 1) or_return)),
				supplement = stack_get_fixed(stack, 2) or_return,
			},
			.None
	case .Cid_Font_Version:
		return Entry_Cid_Font_Version(stack_pop_fixed(stack) or_return), .None
	case .Cid_Font_Revision:
		return Entry_Cid_Font_Revision(stack_pop_fixed(stack) or_return), .None
	case .Cid_Font_Type:
		return Entry_Cid_Font_Type(stack_pop_i32(stack) or_return), .None
	case .Cid_Count:
		return u32(stack_pop_i32(stack) or_return), .None
	case .Uid_Base:
		return Entry_Uid_Base(stack_pop_i32(stack) or_return), .None
	case .Font_Name:
		return Entry_Font_Name(Sid(u16(stack_pop_i32(stack) or_return))), .None
	case .Std_Hw:
		return Entry_Std_Hw(stack_pop_fixed(stack) or_return), .None
	case .Std_Vw:
		return Entry_Std_Vw(stack_pop_fixed(stack) or_return), .None
	case .Default_Width_X:
		return Entry_Default_Width_X(stack_pop_fixed(stack) or_return), .None
	case .Nominal_Width_X:
		return Entry_Nominal_Width_X(stack_pop_fixed(stack) or_return), .None
	case .Stem_Snap_H:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Stem_Snap_H(stem_snaps_from_stack(stack)), .None
	case .Stem_Snap_V:
		stack_apply_delta_prefix_sum(stack)
		return Entry_Stem_Snap_V(stem_snaps_from_stack(stack)), .None
	case .Force_Bold:
		return Entry_Force_Bold((stack_pop_i32(stack) or_return) != 0), .None
	case .Initial_Random_Seed:
		return Entry_Initial_Random_Seed(stack_pop_i32(stack) or_return), .None
	case .Blend:
		// `entries_iter_next` handles Blend.
		return entry, .Invalid_Operation
	}
	return
}

@(private = "file")
blues_from_stack :: proc(stack: ^Stack) -> Blues {
	values: [MAX_BLUE_VALUES * 2]font_types.Fixed
	return blues_make(collect_fixed_values(stack, values[:]))
}

@(private = "file")
stem_snaps_from_stack :: proc(stack: ^Stack) -> Stem_Snaps {
	values: [MAX_STEM_SNAPS]font_types.Fixed
	return stem_snaps_make(collect_fixed_values(stack, values[:]))
}

// The first `len(buf)` of the stack's values as fixed point.
@(private = "file")
collect_fixed_values :: proc(stack: ^Stack, buf: []font_types.Fixed) -> []font_types.Fixed {
	it := stack_fixed_values(stack)
	n := 0
	for n < len(buf) {
		value := stack_fixed_values_iter_next(&it) or_break
		buf[n] = value
		n += 1
	}
	return buf[:n]
}
