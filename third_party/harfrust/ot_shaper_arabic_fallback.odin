package mln_third_party_harfrust

// Substitution lookups made up for an Arabic font without `GSUB` joining
// features: from the font's Unicode presentation forms, or from the fixed
// glyphs of a legacy Windows-1256 font.

import "base:runtime"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

@(private = "file", rodata)
fallback_features := [7]font_types.Tag {
	{'i', 'n', 'i', 't'},
	{'m', 'e', 'd', 'i'},
	{'f', 'i', 'n', 'a'},
	{'i', 's', 'o', 'l'},
	{'r', 'l', 'i', 'g'},
	{'r', 'l', 'i', 'g'},
	{'r', 'l', 'i', 'g'},
}

@(private = "file")
Win1256_Signature_Entry :: struct {
	codepoint: u32,
	glyph:     u16,
}

// HarfBuzz uses this signature to identify legacy Windows-1256 Arabic fonts.
// These fonts encode Arabic glyphs at fixed glyph IDs rather than providing
// Unicode presentation forms, so use the matching fallback GSUB recipe below.
@(private = "file", rodata)
win1256_signature := [5]Win1256_Signature_Entry {
	{0x0627, 199}, // ALEF
	{0x0644, 225}, // LAM
	{0x0649, 236}, // ALEF MAKSURA
	{0x064A, 237}, // YEH
	{0x0652, 250}, // SUKUN
}

@(private, rodata)
win1256_init_mappings := [23][2]u16 {
	{198, 162},
	{200, 4},
	{201, 5},
	{202, 5},
	{203, 6},
	{204, 7},
	{205, 9},
	{206, 11},
	{211, 13},
	{212, 14},
	{213, 15},
	{214, 26},
	{218, 27},
	{219, 30},
	{221, 128},
	{222, 131},
	{223, 140},
	{225, 141},
	{227, 142},
	{228, 143},
	{229, 144},
	{236, 154},
	{237, 154},
}

@(private, rodata)
win1256_medi_mappings := [27][2]u16 {
	{165, 170},
	{178, 179},
	{180, 185},
	{198, 162},
	{200, 4},
	{201, 5},
	{202, 5},
	{203, 6},
	{204, 7},
	{205, 9},
	{206, 11},
	{211, 13},
	{212, 14},
	{213, 15},
	{214, 26},
	{218, 28},
	{219, 31},
	{221, 129},
	{222, 138},
	{223, 140},
	{225, 141},
	{227, 142},
	{228, 143},
	{229, 149},
	{236, 154},
	{237, 154},
	{252, 255},
}

@(private, rodata)
win1256_fina_mappings := [18][2]u16 {
	{165, 170},
	{178, 179},
	{180, 185},
	{194, 2},
	{195, 1},
	{197, 3},
	{198, 181},
	{199, 0},
	{201, 159},
	{204, 8},
	{205, 10},
	{206, 12},
	{218, 29},
	{219, 127},
	{229, 152},
	{236, 160},
	{237, 156},
	{252, 255},
}

@(private, rodata)
win1256_lam_alef_ligatures := [4]Ligature_Table_Entry(2) {
	{{225, 199}, 165},
	{{225, 195}, 178},
	{{225, 194}, 180},
	{{225, 197}, 252},
}

@(private, rodata)
win1256_shadda_ligatures := [3]Ligature_Table_Entry(2){{{248, 243}, 172}, {{248, 245}, 173}, {{248, 246}, 175}}

// The made up lookups of a font, in the order they apply. Free it with
// `fallback_plan_destroy`.
@(private)
Fallback_Plan :: struct {
	allocator: runtime.Allocator,
	lookups:   [dynamic]Fallback_Lookup, // Owned.
}

@(private)
Fallback_Lookup :: struct {
	mask:   Mask,
	lookup: Shared_Lookup, // Owned.
}

// Takes ownership of `data` on every path. Returns memory from `allocator`.
@(private = "file")
fallback_lookup_make :: proc(
	mask: Mask,
	data: [dynamic]u8,
	allocator := context.allocator,
) -> (
	self: Fallback_Lookup,
	ok: bool,
) {
	lookup := cache_synthesized_subst(data, allocator) or_return
	return Fallback_Lookup{mask = mask, lookup = lookup}, true
}

@(private)
fallback_plan_destroy :: proc(self: ^Fallback_Plan) {
	for &lookup in self.lookups {
		shared_lookup_destroy(&lookup.lookup, self.allocator)
	}
	delete(self.lookups)
	self^ = {}
}

// `ok` is false when the font needs no lookup or has no glyphs for one.
// Returns memory from `allocator`; free it with `fallback_plan_destroy`.
@(private)
fallback_plan_make :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	allocator := context.allocator,
) -> (
	self: Fallback_Plan,
	ok: bool,
) {
	self, ok = fallback_plan_make_unicode(plan, font, allocator)
	if !ok {
		return fallback_plan_make_win1256(plan, font, allocator)
	}
	return
}

@(private = "file")
fallback_plan_make_unicode :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	allocator := context.allocator,
) -> (
	self: Fallback_Plan,
	ok: bool,
) {
	lookups := make([dynamic]Fallback_Lookup, 0, len(fallback_features), allocator)

	for feature, feature_index in fallback_features {
		mask := ot_map_get_1_mask(&plan.ot_map, feature)
		if mask == 0 {
			continue
		}

		lookup: Fallback_Lookup
		made: bool
		switch feature_index {
		case 0 ..= 3:
			lookup, made = synthesize_single_lookup(font, feature_index, mask, allocator)
		case 4:
			lookup, made = synthesize_ligature_lookup(
				font,
				ligature_3_table[:],
				LOOKUP_FLAGS_IGNORE_MARKS,
				mask,
				allocator,
			)
		case 5:
			lookup, made = synthesize_ligature_lookup(
				font,
				ligature_table[:],
				LOOKUP_FLAGS_IGNORE_MARKS,
				mask,
				allocator,
			)
		case 6:
			lookup, made = synthesize_ligature_lookup(font, ligature_mark_table[:], 0, mask, allocator)
		}
		if made {
			append(&lookups, lookup)
		}
	}

	return fallback_plan_from_lookups(lookups, allocator)
}

@(private = "file")
fallback_plan_make_win1256 :: proc(
	plan: ^Shape_Plan,
	font: ^Shaper_Font,
	allocator := context.allocator,
) -> (
	self: Fallback_Plan,
	ok: bool,
) {
	if !is_win1256_font(font) {
		return {}, false
	}

	lookups := make([dynamic]Fallback_Lookup, 0, 5, allocator)
	add_direct_ligature_lookup(
		&lookups,
		ot_map_get_1_mask(&plan.ot_map, font_types.Tag{'r', 'l', 'i', 'g'}),
		win1256_lam_alef_ligatures[:],
		LOOKUP_FLAGS_IGNORE_MARKS,
	)
	add_direct_single_lookup(
		&lookups,
		ot_map_get_1_mask(&plan.ot_map, font_types.Tag{'i', 'n', 'i', 't'}),
		win1256_init_mappings[:],
	)
	add_direct_single_lookup(
		&lookups,
		ot_map_get_1_mask(&plan.ot_map, font_types.Tag{'m', 'e', 'd', 'i'}),
		win1256_medi_mappings[:],
	)
	add_direct_single_lookup(
		&lookups,
		ot_map_get_1_mask(&plan.ot_map, font_types.Tag{'f', 'i', 'n', 'a'}),
		win1256_fina_mappings[:],
	)
	add_direct_ligature_lookup(
		&lookups,
		ot_map_get_1_mask(&plan.ot_map, font_types.Tag{'r', 'l', 'i', 'g'}),
		win1256_shadda_ligatures[:],
		0,
	)

	return fallback_plan_from_lookups(lookups, allocator)
}

// The plan of `lookups`; `ok` is false when there are none. Takes ownership of
// `lookups` on every path.
@(private = "file")
fallback_plan_from_lookups :: proc(
	lookups: [dynamic]Fallback_Lookup,
	allocator: runtime.Allocator,
) -> (
	self: Fallback_Plan,
	ok: bool,
) {
	if len(lookups) == 0 {
		delete(lookups)
		return {}, false
	}
	return Fallback_Plan{allocator = allocator, lookups = lookups}, true
}

@(private)
fallback_plan_apply :: proc(self: ^Fallback_Plan, font: ^Shaper_Font, buffer: ^Buffer) {
	ctx := apply_context_make(.Gsub, shaper_font_layout(font), font.scale, buffer)
	for &lookup in self.lookups {
		apply_context_set_lookup_mask(&ctx, lookup.mask)
		apply_synthesized_subst_lookup(&ctx, &lookup.lookup.lookup)
	}
}

@(private)
is_win1256_font :: proc(font: ^Shaper_Font) -> bool {
	for entry in win1256_signature {
		actual, ok := shaper_font_nominal_glyph(font, entry.codepoint)
		if !ok || u32(actual) != u32(entry.glyph) {
			return false
		}
	}
	return true
}

// Adds a lookup made with the allocator of `lookups`.
@(private = "file")
add_direct_single_lookup :: proc(lookups: ^[dynamic]Fallback_Lookup, mask: Mask, mappings: [][2]u16) {
	if mask == 0 {
		return
	}

	if data, ok := serialize_single_lookup(mappings, LOOKUP_FLAGS_IGNORE_MARKS, lookups.allocator); ok {
		if lookup, made := fallback_lookup_make(mask, data, lookups.allocator); made {
			append(lookups, lookup)
		}
	}
}

// Adds a lookup made with the allocator of `lookups`.
@(private = "file")
add_direct_ligature_lookup :: proc(
	lookups: ^[dynamic]Fallback_Lookup,
	mask: Mask,
	ligatures: []Ligature_Table_Entry($N),
	flags: u16,
) {
	if mask == 0 {
		return
	}

	if data, ok := serialize_ligature_lookup(ligatures, flags, lookups.allocator); ok {
		if lookup, made := fallback_lookup_make(mask, data, lookups.allocator); made {
			append(lookups, lookup)
		}
	}
}

@(private = "file")
glyph_for_codepoint :: proc(font: ^Shaper_Font, codepoint: u16) -> (glyph: u16, ok: bool) {
	glyph_id := shaper_font_nominal_glyph(font, u32(codepoint)) or_return
	return support.try_int_cast(u16, u32(glyph_id))
}

@(private = "file")
synthesize_single_lookup :: proc(
	font: ^Shaper_Font,
	feature_index: int,
	mask: Mask,
	allocator := context.allocator,
) -> (
	lookup: Fallback_Lookup,
	ok: bool,
) {
	mappings := make([dynamic][2]u16, 0, len(shaping_table), context.temp_allocator)
	for entry in shaping_table {
		form := entry.forms[feature_index]
		if form == 0 {
			continue
		}

		glyph := glyph_for_codepoint(font, entry.codepoint) or_continue
		substitute := glyph_for_codepoint(font, form) or_continue
		if glyph != substitute {
			append(&mappings, [2]u16{glyph, substitute})
		}
	}
	if len(mappings) == 0 {
		return {}, false
	}

	stable_sort_by(mappings[:], proc(a, b: [2]u16) -> slice.Ordering {return slice.cmp(a[0], b[0])})
	return fallback_lookup_make(
		mask,
		serialize_single_lookup(mappings[:], LOOKUP_FLAGS_IGNORE_MARKS, allocator) or_return,
		allocator,
	)
}

@(private = "file")
synthesize_ligature_lookup :: proc(
	font: ^Shaper_Font,
	rules: []Ligature_Table_Entry($N),
	flags: u16,
	mask: Mask,
	allocator := context.allocator,
) -> (
	lookup: Fallback_Lookup,
	ok: bool,
) {
	ligatures := make([dynamic]Ligature_Table_Entry(N), 0, len(rules), context.temp_allocator)
	next_rule: for rule in rules {
		glyphs: Ligature_Table_Entry(N)
		for codepoint, i in rule.components {
			glyphs.components[i] = glyph_for_codepoint(font, codepoint) or_continue next_rule
		}
		glyphs.ligature = glyph_for_codepoint(font, rule.ligature) or_continue
		append(&ligatures, glyphs)
	}
	if len(ligatures) == 0 {
		return {}, false
	}

	stable_sort_by(ligatures[:], proc(a, b: Ligature_Table_Entry(N)) -> slice.Ordering {
		return slice.cmp(a.components[0], b.components[0])
	})
	return fallback_lookup_make(mask, serialize_ligature_lookup(ligatures[:], flags, allocator) or_return, allocator)
}

@(private = "file")
write_u16 :: proc(data: ^[dynamic]u8, value: u16) {
	bytes := transmute([2]u8)u16be(value)
	append(data, ..bytes[:])
}

@(private = "file")
patch_u16 :: proc(data: []u8, offset: int, value: u16) {
	bytes := transmute([2]u8)u16be(value)
	copy(data[offset:offset + 2], bytes[:]) // the caller wrote those bytes
}

// The bytes of a `GSUB` lookup that replaces each mapping's first glyph with
// its second; the mappings are in the order of their first glyphs. Returns
// memory from `allocator`.
@(private)
serialize_single_lookup :: proc(
	mappings: [][2]u16,
	flags: u16,
	allocator := context.allocator,
) -> (
	data: [dynamic]u8,
	ok: bool,
) {
	count := support.try_int_cast(u16, len(mappings)) or_return
	coverage_offset := support.try_int_cast(u16, 6 + len(mappings) * 2) or_return
	data = make([dynamic]u8, 0, 12 + len(mappings) * 4, allocator)

	// Lookup table: type 1 (single substitution), one subtable at offset 8.
	write_u16(&data, 1)
	write_u16(&data, flags)
	write_u16(&data, 1)
	write_u16(&data, 8)

	// SingleSubstFormat2 and its coverage table.
	write_u16(&data, 2)
	write_u16(&data, coverage_offset)
	write_u16(&data, count)
	for mapping in mappings {
		write_u16(&data, mapping[1])
	}
	write_u16(&data, 1)
	write_u16(&data, count)
	for mapping in mappings {
		write_u16(&data, mapping[0])
	}

	return data, true
}

// The bytes of a `GSUB` lookup that forms the ligatures, which are in the
// order of their first components. Returns memory from `allocator`.
@(private)
serialize_ligature_lookup :: proc(
	ligatures: []Ligature_Table_Entry($N),
	flags: u16,
	allocator := context.allocator,
) -> (
	data: [dynamic]u8,
	ok: bool,
) {
	LOOKUP_SIZE :: 8

	set_starts := make([dynamic]int, context.temp_allocator)
	for ligature, index in ligatures {
		if index == 0 || ligature.components[0] != ligatures[index - 1].components[0] {
			append(&set_starts, index)
		}
	}
	set_count := support.try_int_cast(u16, len(set_starts)) or_return
	component_count := support.try_int_cast(u16, N) or_return
	bytes := make([dynamic]u8, allocator)
	defer if !ok {
		delete(bytes)
	}

	// Lookup table: type 4 (ligature substitution), one subtable at offset 8.
	write_u16(&bytes, 4)
	write_u16(&bytes, flags)
	write_u16(&bytes, 1)
	write_u16(&bytes, LOOKUP_SIZE)

	// LigatureSubstFormat1 header. Fill offsets once their targets are written.
	write_u16(&bytes, 1)
	coverage_offset_position := len(bytes)
	write_u16(&bytes, 0)
	write_u16(&bytes, set_count)
	set_offsets_position := len(bytes)
	for _ in set_starts {
		write_u16(&bytes, 0)
	}

	coverage_offset := support.try_int_cast(u16, len(bytes) - LOOKUP_SIZE) or_return
	patch_u16(bytes[:], coverage_offset_position, coverage_offset)
	write_u16(&bytes, 1)
	write_u16(&bytes, set_count)
	for set_start in set_starts {
		write_u16(&bytes, ligatures[set_start].components[0])
	}

	for set_start, set_index in set_starts {
		set_end := set_starts[set_index + 1] if set_index + 1 < len(set_starts) else len(ligatures)
		set_start_in_data := len(bytes)
		set_offset := support.try_int_cast(u16, set_start_in_data - LOOKUP_SIZE) or_return
		patch_u16(bytes[:], set_offsets_position + set_index * 2, set_offset)

		ligature_count := support.try_int_cast(u16, set_end - set_start) or_return
		write_u16(&bytes, ligature_count)
		ligature_offsets_position := len(bytes)
		for _ in set_start ..< set_end {
			write_u16(&bytes, 0)
		}

		for &ligature, ligature_index in ligatures[set_start:set_end] {
			ligature_offset := support.try_int_cast(u16, len(bytes) - set_start_in_data) or_return
			patch_u16(bytes[:], ligature_offsets_position + ligature_index * 2, ligature_offset)
			write_u16(&bytes, ligature.ligature)
			write_u16(&bytes, component_count)
			for component in ligature.components[1:] {
				write_u16(&bytes, component)
			}
		}
	}

	return bytes, true
}
