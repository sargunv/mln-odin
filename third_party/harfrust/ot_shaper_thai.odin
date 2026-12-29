package mln_third_party_harfrust

// The shaper of Thai and Lao: it decomposes SARA AM, and shapes Thai with the
// private-use glyphs of old fonts when the font has no Thai GSUB.

import "core:slice"

@(private, rodata)
thai_shaper := Ot_Shaper {
	preprocess_text          = preprocess_text,
	normalization_preference = .Auto,
	zero_width_marks         = .By_Gdef_Late,
}

@(private = "file")
Consonant :: enum u8 {
	NC = 0,
	AC,
	RC,
	DC,
	Not_Consonant,
}

@(private = "file")
get_consonant_type :: proc(u: u32) -> Consonant {
	switch u {
	case 0x0E1B, 0x0E1D, 0x0E1F:
		return .AC
	case 0x0E0D, 0x0E10:
		return .RC
	case 0x0E0E, 0x0E0F:
		return .DC
	}
	if 0x0E01 <= u && u <= 0x0E2E {
		return .NC
	}
	return .Not_Consonant
}

@(private = "file")
Mark :: enum u8 {
	AV,
	BV,
	T,
	Not_Mark,
}

@(private = "file")
get_mark_type :: proc(u: u32) -> Mark {
	switch u {
	case 0x0E31, 0x0E34 ..= 0x0E37, 0x0E47, 0x0E4D ..= 0x0E4E:
		return .AV
	case 0x0E38 ..= 0x0E3A:
		return .BV
	case 0x0E48 ..= 0x0E4C:
		return .T
	}
	return .Not_Mark
}

@(private = "file")
Action :: enum u8 {
	NOP,
	// Shift combining-mark down.
	SD,
	// Shift combining-mark left.
	SL,
	// Shift combining-mark down-left.
	SDL,
	// Remove descender from base.
	RD,
}

@(private = "file")
Pua_Mapping :: struct {
	u:       u16,
	win_pua: u16,
	mac_pua: u16,
}

@(private = "file", rodata)
sd_mappings := [9]Pua_Mapping {
	{0x0E48, 0xF70A, 0xF88B}, // MAI EK
	{0x0E49, 0xF70B, 0xF88E}, // MAI THO
	{0x0E4A, 0xF70C, 0xF891}, // MAI TRI
	{0x0E4B, 0xF70D, 0xF894}, // MAI CHATTAWA
	{0x0E4C, 0xF70E, 0xF897}, // THANTHAKHAT
	{0x0E38, 0xF718, 0xF89B}, // SARA U
	{0x0E39, 0xF719, 0xF89C}, // SARA UU
	{0x0E3A, 0xF71A, 0xF89D}, // PHINTHU
	{0x0000, 0x0000, 0x0000},
}

@(private = "file", rodata)
sdl_mappings := [6]Pua_Mapping {
	{0x0E48, 0xF705, 0xF88C}, // MAI EK
	{0x0E49, 0xF706, 0xF88F}, // MAI THO
	{0x0E4A, 0xF707, 0xF892}, // MAI TRI
	{0x0E4B, 0xF708, 0xF895}, // MAI CHATTAWA
	{0x0E4C, 0xF709, 0xF898}, // THANTHAKHAT
	{0x0000, 0x0000, 0x0000},
}

@(private = "file", rodata)
sl_mappings := [13]Pua_Mapping {
	{0x0E48, 0xF713, 0xF88A}, // MAI EK
	{0x0E49, 0xF714, 0xF88D}, // MAI THO
	{0x0E4A, 0xF715, 0xF890}, // MAI TRI
	{0x0E4B, 0xF716, 0xF893}, // MAI CHATTAWA
	{0x0E4C, 0xF717, 0xF896}, // THANTHAKHAT
	{0x0E31, 0xF710, 0xF884}, // MAI HAN-AKAT
	{0x0E34, 0xF701, 0xF885}, // SARA I
	{0x0E35, 0xF702, 0xF886}, // SARA II
	{0x0E36, 0xF703, 0xF887}, // SARA UE
	{0x0E37, 0xF704, 0xF888}, // SARA UEE
	{0x0E47, 0xF712, 0xF889}, // MAITAIKHU
	{0x0E4D, 0xF711, 0xF899}, // NIKHAHIT
	{0x0000, 0x0000, 0x0000},
}

@(private = "file", rodata)
rd_mappings := [3]Pua_Mapping {
	{0x0E0D, 0xF70F, 0xF89A}, // YO YING
	{0x0E10, 0xF700, 0xF89E}, // THO THAN
	{0x0000, 0x0000, 0x0000},
}

@(private = "file")
pua_shape :: proc(u: u32, action: Action, font: ^Shaper_Font) -> u32 {
	mappings: []Pua_Mapping
	switch action {
	case .NOP:
		return u
	case .SD:
		mappings = sd_mappings[:]
	case .SL:
		mappings = sl_mappings[:]
	case .SDL:
		mappings = sdl_mappings[:]
	case .RD:
		mappings = rd_mappings[:]
	}

	for m in mappings {
		if u32(m.u) != u {
			continue
		}
		if shaper_font_has_glyph(font, u32(m.win_pua)) {
			return u32(m.win_pua)
		}
		if shaper_font_has_glyph(font, u32(m.mac_pua)) {
			return u32(m.mac_pua)
		}
		break
	}

	return u
}

@(private = "file")
Above_State :: enum u8 {
	// Cluster above looks like:
	T0, //  ⣤
	T1, //     ⣼
	T2, //        ⣾
	T3, //           ⣿
}

@(private = "file", rodata)
above_start_state := [Consonant]Above_State {
	.NC            = .T0,
	.AC            = .T1,
	.RC            = .T0,
	.DC            = .T0,
	.Not_Consonant = .T3,
}

@(private = "file")
Above_State_Machine_Edge :: struct {
	action:     Action,
	next_state: Above_State,
}

// Indexed by the state, then by a `Mark` that is not `.Not_Mark`.
@(private = "file", rodata)
above_state_machine := [Above_State][3]Above_State_Machine_Edge {
	//         AV           BV           T
	.T0 = {{.NOP, .T3}, {.NOP, .T0}, {.SD, .T3}},
	.T1 = {{.SL, .T2}, {.NOP, .T1}, {.SDL, .T2}},
	.T2 = {{.NOP, .T3}, {.NOP, .T2}, {.SL, .T3}},
	.T3 = {{.NOP, .T3}, {.NOP, .T3}, {.NOP, .T3}},
}

@(private = "file")
Below_State :: enum u8 {
	// No descender.
	B0,
	// Removable descender.
	B1,
	// Strict descender.
	B2,
}

@(private = "file", rodata)
below_start_state := [Consonant]Below_State {
	.NC            = .B0,
	.AC            = .B0,
	.RC            = .B1,
	.DC            = .B2,
	.Not_Consonant = .B2,
}

@(private = "file")
Below_State_Machine_Edge :: struct {
	action:     Action,
	next_state: Below_State,
}

// Indexed by the state, then by a `Mark` that is not `.Not_Mark`.
@(private = "file", rodata)
below_state_machine := [Below_State][3]Below_State_Machine_Edge {
	//         AV           BV           T
	.B0 = {{.NOP, .B0}, {.NOP, .B2}, {.NOP, .B0}},
	.B1 = {{.NOP, .B1}, {.RD, .B2}, {.NOP, .B1}},
	.B2 = {{.NOP, .B2}, {.SD, .B2}, {.NOP, .B2}},
}

// `ok` is false when an index fell outside the buffer.
@(private = "file")
do_pua_shaping :: proc(font: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool) {
	above_state := above_start_state[.Not_Consonant]
	below_state := below_start_state[.Not_Consonant]
	base := 0

	for i in 0 ..< buffer.len {
		if i >= len(buffer.info) {
			return false
		}
		glyph := buffer.info[i].glyph_id
		mt := get_mark_type(glyph)

		if mt == .Not_Mark {
			ct := get_consonant_type(glyph)
			above_state = above_start_state[ct]
			below_state = below_start_state[ct]
			base = i
			continue
		}

		above_edge := above_state_machine[above_state][int(mt)]
		below_edge := below_state_machine[below_state][int(mt)]
		above_state = above_edge.next_state
		below_state = below_edge.next_state

		// At least one of the above/below actions is NOP.
		action := above_edge.action if above_edge.action != .NOP else below_edge.action

		buffer_unsafe_to_break(buffer, base, i)
		target := base if action == .RD else i
		if target >= len(buffer.info) {
			return false
		}
		info := &buffer.info[target]
		info.glyph_id = pua_shape(info.glyph_id, action, font)
	}
	return true
}

// Moves Nikhahit, just output at `end - 2`, ahead of the above-base marks
// before it, and returns where it lands. `ok` is false when an index fell
// outside the buffer.
@(private = "file")
move_nikhahit :: proc(buffer: ^Buffer, end: int) -> (start: int, ok: bool) {
	is_above_base_mark :: #force_inline proc(glyph_id: u32) -> bool {
		u := glyph_id &~ 0x0080
		switch u {
		case 0x0E34 ..= 0x0E37, 0x0E47 ..= 0x0E4E, 0x0E31, 0x0E3B:
			return true
		}
		return false
	}

	nikhahit := end - 2
	if nikhahit < 0 || nikhahit >= len(buffer_out_info(buffer)) {
		return 0, false
	}
	// Make Nikhahit be recognized as a ccc=0 mark when zeroing widths.
	glyph_info_set_general_category(&buffer_out_info(buffer)[nikhahit], GENERAL_CATEGORY_NON_SPACING_MARK)

	start = nikhahit
	for start > 0 && is_above_base_mark(buffer_out_info(buffer)[start - 1].glyph_id) {
		start -= 1
	}
	if start < nikhahit {
		buffer_merge_out_clusters(buffer, start, end)
		slice.rotate_right(buffer_out_info(buffer)[start:nikhahit + 1], 1)
	}
	return start, true
}

// TODO: more tests
//
// `ok` is false when an index fell outside the buffer.
@(private = "file")
preprocess_text :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) -> (ok: bool) {
	// This function implements the shaping logic documented here:
	//
	//   https://linux.thai.net/~thep/th-otf/shaping.html
	//
	// The first shaping rule listed there is needed even if the font has Thai
	// OpenType tables.  The rest do fallback positioning based on PUA codepoints.
	// We implement that only if there exist no Thai GSUB in the font.

	// The following is NOT specified in the MS OT Thai spec, however, it seems
	// to be what Uniscribe and other engines implement.  According to Eric Muller:
	//
	// When you have a SARA AM, decompose it in NIKHAHIT + SARA AA, *and* move the
	// NIKHAHIT backwards over any above-base marks (0E31, 0E34-0E37, 0E47-0E4E).
	//
	// <0E14, 0E4B, 0E33> -> <0E14, 0E4D, 0E4B, 0E32>
	//
	// This reordering is legit only when the NIKHAHIT comes from a SARA AM, not
	// when it's there to start with. The string <0E14, 0E4B, 0E4D> is probably
	// not what a user wanted, but the rendering is nevertheless nikhahit above
	// chattawa.
	//
	// Same for Lao.
	//
	// Note:
	//
	// Uniscribe also does some below-marks reordering.  Namely, it positions U+0E3A
	// after U+0E38 and U+0E39.  We do that by modifying the ccc for U+0E3A.
	// See unicode->modified_combining_class ().  Lao does NOT have a U+0E3A
	// equivalent.

	// Here are the characters of significance:
	//
	//              Thai    Lao
	// SARA AM:     U+0E33  U+0EB3
	// SARA AA:     U+0E32  U+0EB2
	// Nikhahit:    U+0E4D  U+0ECD
	//
	// Testing shows that Uniscribe reorder the following marks:
	// Thai:	<0E31,0E34..0E37,0E47..0E4E>
	// Lao:     <0EB1,0EB4..0EB7,0EBB,0EC8..0ECD>
	//
	// Note how the Lao versions are the same as Thai + 0x80.

	// We only get one script at a time, so a script-agnostic implementation
	// is adequate here.

	buffer_clear_output(buffer)
	buffer.idx = 0
	for buffer.idx < buffer.len {
		cur := buffer_cur(buffer, 0)
		if cur == nil {
			return false
		}
		u := cur.glyph_id
		if (u &~ 0x0080) != 0x0E33 {
			buffer_next_glyph(buffer)
			continue
		}

		// Is SARA AM. Decompose and reorder.
		buffer_output_glyph(buffer, u - 0x0E33 + 0x0E4D) // Nikhahit
		if out_info := buffer_out_info(buffer); 0 < buffer.out_len && buffer.out_len <= len(out_info) {
			info := out_info[buffer.out_len - 1] // a copy: only the scratch flags change
			glyph_info_set_continuation(&info, &buffer.scratch_flags)
		}
		buffer_replace_glyph(buffer, u - 1) // SARA AA

		end := buffer.out_len
		start := move_nikhahit(buffer, end) or_else end - 2

		// Since we decomposed, and NIKHAHIT is combining, merge clusters with the
		// previous cluster.
		if start != 0 {
			buffer_merge_out_grapheme_clusters(buffer, start - 1, end)
		}
	}

	buffer_sync(buffer)

	// If font has Thai GSUB, we are done.
	if plan.script == SCRIPT_THAI && !plan.ot_map.found_script[.Gsub] {
		if !do_pua_shaping(font, buffer) {
			buffer_index_failed(buffer)
		}
	}
	return true
}
