#+test
#+private file
package mln_third_party_read_fonts

// The GSUB tables are the OpenType spec's examples 2 to 6, built here: the
// examples' fields and glyph IDs, each subtable's parts laid out one after
// another.
//
// The golden tests compare the rest of the GSUB table, in the corpus's fonts
// and in synthesized tables, with what the oracle read.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// The spec's examples.

// Example 2: SingleSubstFormat1 subtable (delta 192, coverage [0x3c 0x40
// 0x4b]).
singlesubstformat1_table := [?]u8 {
	0x00,
	0x01,
	0x00,
	0x06,
	0x00,
	0xC0,
	0x00,
	0x01,
	0x00,
	0x03,
	0x00,
	0x3C,
	0x00,
	0x40,
	0x00,
	0x4B,
}

// Example 3: SingleSubstFormat2 subtable (four substitutes, the coverage at
// 14).
singlesubstformat2_table := [?]u8 {
	0x00,
	0x02,
	0x00,
	0x0E,
	0x00,
	0x04,
	0x01,
	0x31,
	0x01,
	0x35,
	0x01,
	0x3E,
	0x01,
	0x43,
	0x00,
	0x01,
	0x00,
	0x04,
	0x00,
	0x3C,
	0x00,
	0x40,
	0x00,
	0x4B,
	0x00,
	0x4F,
}

// Example 4: MultipleSubstFormat1 subtable (the coverage at 8, one sequence
// at 14).
multiplesubstformat1_table := [?]u8 {
	0x00,
	0x01,
	0x00,
	0x08,
	0x00,
	0x01,
	0x00,
	0x0E,
	0x00,
	0x01,
	0x00,
	0x01,
	0x00,
	0xF1,
	0x00,
	0x03,
	0x00,
	0x1A,
	0x00,
	0x1A,
	0x00,
	0x1D,
}

// Example 5: AlternateSubstFormat1 subtable (the coverage at 8, one
// alternate set at 14).
alternatesubstformat1_table := [?]u8 {
	0x00,
	0x01,
	0x00,
	0x08,
	0x00,
	0x01,
	0x00,
	0x0E,
	0x00,
	0x01,
	0x00,
	0x01,
	0x00,
	0x3A,
	0x00,
	0x02,
	0x00,
	0xC9,
	0x00,
	0xCA,
}

// Example 6: LigatureSubstFormat1 subtable (the coverage at 10, ligature
// sets at 18 and 30, each of one ligature right after it).
ligaturesubstformat1_table := [?]u8 {
	0x00,
	0x01,
	0x00,
	0x0A,
	0x00,
	0x02,
	0x00,
	0x12,
	0x00,
	0x1E,
	0x00,
	0x01,
	0x00,
	0x02,
	0x00,
	0x19,
	0x00,
	0x1A,
	0x00,
	0x01,
	0x00,
	0x04,
	0x01,
	0x5B,
	0x00,
	0x03,
	0x00,
	0x28,
	0x00,
	0x17,
	0x00,
	0x01,
	0x00,
	0x04,
	0x00,
	0xF1,
	0x00,
	0x03,
	0x00,
	0x1A,
	0x00,
	0x1D,
}

expect_glyphs16 :: proc(
	t: ^testing.T,
	got: []font_types.Big_Endian(font_types.Glyph_Id16),
	want: []u16,
	loc := #caller_location,
) {
	if !testing.expect_value(t, len(got), len(want), loc = loc) {
		return
	}
	for g, i in got {
		testing.expect_value(t, font_types.big_endian_get(g), font_types.Glyph_Id16(want[i]), loc = loc)
	}
}

@(test)
port__tables__gsub__tests__singlesubstformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-2-singlesubstformat1-subtable
	table, err := font_read_read(Single_Subst_Format1, Font_Data{singlesubstformat1_table[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, single_subst_format1_delta_glyph_id(&table), 192)
}

@(test)
port__tables__gsub__tests__singlesubstformat2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-3-singlesubstformat2-subtable
	table, err := font_read_read(Single_Subst_Format2, Font_Data{singlesubstformat2_table[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	expect_glyphs16(t, single_subst_format2_substitute_glyph_ids(&table), {305, 309, 318, 323})
}

@(test)
port__tables__gsub__tests__multiplesubstformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-4-multiplesubstformat1-subtable
	table, err := font_read_read(Multiple_Subst_Format1, Font_Data{multiplesubstformat1_table[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	sequences := multiple_subst_format1_sequences(&table)
	testing.expect_value(t, array_of_offsets_len(&sequences), 1)
	seq0, seq0_err := array_of_offsets_get(&sequences, 0)
	if !testing.expect_value(t, seq0_err, nil) {
		return
	}
	expect_glyphs16(t, sequence_substitute_glyph_ids(&seq0), {26, 26, 29})
}

@(test)
port__tables__gsub__tests__alternatesubstformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-5-alternatesubstformat-1-subtable
	table, err := font_read_read(Alternate_Subst_Format1, Font_Data{alternatesubstformat1_table[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	alternate_sets := alternate_subst_format1_alternate_sets(&table)
	testing.expect_value(t, array_of_offsets_len(&alternate_sets), 1)
	altset0, altset0_err := array_of_offsets_get(&alternate_sets, 0)
	if !testing.expect_value(t, altset0_err, nil) {
		return
	}
	expect_glyphs16(t, alternate_set_alternate_glyph_ids(&altset0), {0xc9, 0xca})
}

@(test)
port__tables__gsub__tests__ligaturesubstformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-6-ligaturesubstformat1-subtable
	table, err := font_read_read(Ligature_Subst_Format1, Font_Data{ligaturesubstformat1_table[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	ligature_sets := ligature_subst_format1_ligature_sets(&table)
	testing.expect_value(t, array_of_offsets_len(&ligature_sets), 2)
	ligset0, ligset0_err := array_of_offsets_get(&ligature_sets, 0)
	if !testing.expect_value(t, ligset0_err, nil) {
		return
	}

	ligatures0 := ligature_set_ligatures(&ligset0)
	testing.expect_value(t, array_of_offsets_len(&ligatures0), 1)
	lig0, lig0_err := array_of_offsets_get(&ligatures0, 0)
	if !testing.expect_value(t, lig0_err, nil) {
		return
	}
	testing.expect_value(t, ligature_ligature_glyph(&lig0), font_types.Glyph_Id16(347))
	expect_glyphs16(t, ligature_component_glyph_ids(&lig0), {0x28, 0x17})

	ligset1, ligset1_err := array_of_offsets_get(&ligature_sets, 1)
	if !testing.expect_value(t, ligset1_err, nil) {
		return
	}
	ligatures1 := ligature_set_ligatures(&ligset1)
	lig1, lig1_err := array_of_offsets_get(&ligatures1, 0)
	if !testing.expect_value(t, lig1_err, nil) {
		return
	}
	testing.expect_value(t, ligature_ligature_glyph(&lig1), font_types.Glyph_Id16(0xf1))
	expect_glyphs16(t, ligature_component_glyph_ids(&lig1), {0x1a, 0x1d})
}

//TODO:
// - https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-7-contextual-substitution-format-1
// - https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-8-contextual-substitution-format-2
// - https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-9-contextual-substitution-format-3
// - https://learn.microsoft.com/en-us/typography/opentype/spec/gsub#example-10-reversechainsinglesubstformat1-subtable

@(test)
port__tables__gsub__tests__major_version_2_reads_original_lists :: proc(t: ^testing.T) {
	testkit.begin(t)
	// GSUB 2.0 has no extended offsets; its lists are empty here.
	bytes := [?]u8{0, 2, 0, 0, 0, 10, 0, 12, 0, 14, 0, 0, 0, 0, 0, 0}
	gsub, err := font_read_read(Gsub, Font_Data{bytes[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	script_list, script_err := gsub_script_list(&gsub)
	if !testing.expect_value(t, script_err, nil) {
		return
	}
	testing.expect_value(t, script_list_script_count(&script_list), 0)
	feature_list, feature_err := gsub_feature_list(&gsub)
	if !testing.expect_value(t, feature_err, nil) {
		return
	}
	testing.expect_value(t, feature_list_feature_count(&feature_list), 0)
	lookup_list, lookup_err := gsub_lookup_list(&gsub)
	if !testing.expect_value(t, lookup_err, nil) {
		return
	}
	testing.expect_value(t, selected_lookup_list_lookup_count(&lookup_list), 0)
}

// Golden tests: text of values.

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

rg :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

// `[a b c]`.
List :: struct {
	b:     strings.Builder,
	first: bool,
}

list_make :: proc() -> List {
	l := List {
		b     = strings.builder_make(context.temp_allocator),
		first = true,
	}
	strings.write_byte(&l.b, '[')
	return l
}

list_push :: proc(l: ^List, v: u32) {
	if !l.first {
		strings.write_byte(&l.b, ' ')
	}
	l.first = false
	fmt.sbprintf(&l.b, "%d", v)
}

list_end :: proc(l: ^List) -> string {
	strings.write_byte(&l.b, ']')
	return strings.to_string(l.b)
}

glyphs16 :: proc(s: []font_types.Big_Endian(font_types.Glyph_Id16)) -> string {
	l := list_make()
	for g in s {
		list_push(&l, u32(font_types.big_endian_get(g)))
	}
	return list_end(&l)
}

glyphs24 :: proc(s: []font_types.Big_Endian(font_types.Glyph_Id24)) -> string {
	l := list_make()
	for g in s {
		list_push(&l, font_types.glyph_id24_to_u32(font_types.big_endian_get(g)))
	}
	return list_end(&l)
}

off16s :: proc(s: []font_types.Big_Endian(font_types.Offset16)) -> string {
	l := list_make()
	for o in s {
		list_push(&l, u32(font_types.big_endian_get(o)))
	}
	return list_end(&l)
}

off24s :: proc(s: []font_types.Big_Endian(font_types.Offset24)) -> string {
	l := list_make()
	for o in s {
		list_push(&l, font_types.offset24_to_u32(font_types.big_endian_get(o)))
	}
	return list_end(&l)
}

opt_off32 :: proc(n: font_types.Nullable(font_types.Offset32), ok: bool) -> string {
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d", u32(n.offset))
}

opt_u16 :: proc(v: u16, ok: bool) -> string {
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d", v)
}

cov_text :: proc(c_: Coverage_Table, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	c_ := c_
	return fmt.tprintf(
		"format %d population %d min %s",
		coverage_table_coverage_format(&c_),
		coverage_table_population(&c_),
		rg(coverage_table_min_byte_range(&c_)),
	)
}

// `ok` targets as `ok`, errors as their text.
get_text :: proc(err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return "ok"
}

// A subtable's coverage: its summary, then the covered glyphs.
dump_cov :: proc(d: ^Golden_Dump, label: string, c_: Coverage_Table, err: Read_Error) {
	golden_line(d, "%s coverage %s", label, cov_text(c_, err))
	if err == nil {
		c_ := c_
		l := list_make()
		it := coverage_table_iter(&c_)
		for g in coverage_table_iter_next(&it) {
			list_push(&l, u32(g))
		}
		golden_line(d, "%s covered %s", label, list_end(&l))
	}
}

// Each target of an array of offsets, then its length and the out of range
// `get`.
dump_offsets :: proc(
	d: ^Golden_Dump,
	label: string,
	array: Array_Of_Offsets($T, $O, $A),
	each: proc(d: ^Golden_Dump, label: string, item: ^T),
) {
	array := array
	it := array_of_offsets_iter(&array)
	k := 0
	for {
		item, err, ok := array_of_offsets_iter_next(&it)
		if !ok {
			break
		}
		if err == nil {
			each(d, fmt.tprintf("%s %d", label, k), &item)
		} else {
			golden_line(d, "%s %d error %s", label, k, error_text(err))
		}
		k += 1
	}
	n := array_of_offsets_len(&array)
	_, end_err := array_of_offsets_get(&array, n)
	golden_line(d, "%ss len %d empty %v get_end %s", label, n, array_of_offsets_is_empty(&array), get_text(end_err))
}

dump_coverages :: proc(d: ^Golden_Dump, label: string, array: Array_Of_Offsets(Coverage_Table, $O, $A)) {
	array := array
	it := array_of_offsets_iter(&array)
	k := 0
	for item, err in array_of_offsets_iter_next(&it) {
		golden_line(d, "%s %d %s", label, k, cov_text(item, err))
		k += 1
	}
	n := array_of_offsets_len(&array)
	_, end_err := array_of_offsets_get(&array, n)
	golden_line(d, "%ss len %d empty %v get_end %s", label, n, array_of_offsets_is_empty(&array), get_text(end_err))
}

// Single substitution.

dump_single_f1 :: proc(d: ^Golden_Dump, label: string, t: ^Single_Subst_Format1) {
	golden_line(
		d,
		"%s single1 format %d coverage_offset %d delta %d ranges %s %s %s min %s bytes %d",
		label,
		single_subst_format1_subst_format(t),
		u32(single_subst_format1_coverage_offset(t)),
		single_subst_format1_delta_glyph_id(t),
		rg(single_subst_format1_subst_format_byte_range(t)),
		rg(single_subst_format1_coverage_offset_byte_range(t)),
		rg(single_subst_format1_delta_glyph_id_byte_range(t)),
		rg(single_subst_format1_min_byte_range(t)),
		len(single_subst_format1_min_table_bytes(t)),
	)
	dump_cov(d, label, single_subst_format1_coverage(t))
}

dump_single_f2 :: proc(d: ^Golden_Dump, label: string, t: ^Single_Subst_Format2) {
	golden_line(
		d,
		"%s single2 format %d coverage_offset %d glyph_count %d ranges %s %s %s %s min %s bytes %d",
		label,
		single_subst_format2_subst_format(t),
		u32(single_subst_format2_coverage_offset(t)),
		single_subst_format2_glyph_count(t),
		rg(single_subst_format2_subst_format_byte_range(t)),
		rg(single_subst_format2_coverage_offset_byte_range(t)),
		rg(single_subst_format2_glyph_count_byte_range(t)),
		rg(single_subst_format2_substitute_glyph_ids_byte_range(t)),
		rg(single_subst_format2_min_byte_range(t)),
		len(single_subst_format2_min_table_bytes(t)),
	)
	golden_line(d, "%s substitutes %s", label, glyphs16(single_subst_format2_substitute_glyph_ids(t)))
	dump_cov(d, label, single_subst_format2_coverage(t))
}

dump_single_f3 :: proc(d: ^Golden_Dump, label: string, t: ^Single_Subst_Format3) {
	golden_line(
		d,
		"%s single3 format %d coverage_offset %d delta %d ranges %s %s %s min %s bytes %d",
		label,
		single_subst_format3_subst_format(t),
		u32(single_subst_format3_coverage_offset(t)),
		font_types.int24_to_i32(single_subst_format3_delta_glyph_id(t)),
		rg(single_subst_format3_subst_format_byte_range(t)),
		rg(single_subst_format3_coverage_offset_byte_range(t)),
		rg(single_subst_format3_delta_glyph_id_byte_range(t)),
		rg(single_subst_format3_min_byte_range(t)),
		len(single_subst_format3_min_table_bytes(t)),
	)
	dump_cov(d, label, single_subst_format3_coverage(t))
}

dump_single_f4 :: proc(d: ^Golden_Dump, label: string, t: ^Single_Subst_Format4) {
	golden_line(
		d,
		"%s single4 format %d coverage_offset %d glyph_count %d ranges %s %s %s %s min %s bytes %d",
		label,
		single_subst_format4_subst_format(t),
		u32(single_subst_format4_coverage_offset(t)),
		font_types.uint24_to_u32(single_subst_format4_glyph_count(t)),
		rg(single_subst_format4_subst_format_byte_range(t)),
		rg(single_subst_format4_coverage_offset_byte_range(t)),
		rg(single_subst_format4_glyph_count_byte_range(t)),
		rg(single_subst_format4_substitute_glyph_ids_byte_range(t)),
		rg(single_subst_format4_min_byte_range(t)),
		len(single_subst_format4_min_table_bytes(t)),
	)
	golden_line(d, "%s substitutes %s", label, glyphs24(single_subst_format4_substitute_glyph_ids(t)))
	dump_cov(d, label, single_subst_format4_coverage(t))
}

dump_single :: proc(d: ^Golden_Dump, label: string, t: ^Single_Subst) {
	golden_line(
		d,
		"%s single format %d data %d min %s bytes %d",
		label,
		single_subst_subst_format(t),
		len(single_subst_offset_data(t).bytes),
		rg(single_subst_min_byte_range(t)),
		len(single_subst_min_table_bytes(t)),
	)
	switch &t in t {
	case Single_Subst_Format1:
		dump_single_f1(d, label, &t)
	case Single_Subst_Format2:
		dump_single_f2(d, label, &t)
	case Single_Subst_Format3:
		dump_single_f3(d, label, &t)
	case Single_Subst_Format4:
		dump_single_f4(d, label, &t)
	}
}

// Multiple substitution.

dump_sequence :: proc(d: ^Golden_Dump, label: string, s: ^Sequence) {
	golden_line(
		d,
		"%s sequence glyph_count %d substitutes %s ranges %s %s min %s bytes %d",
		label,
		sequence_glyph_count(s),
		glyphs16(sequence_substitute_glyph_ids(s)),
		rg(sequence_glyph_count_byte_range(s)),
		rg(sequence_substitute_glyph_ids_byte_range(s)),
		rg(sequence_min_byte_range(s)),
		len(sequence_min_table_bytes(s)),
	)
}

dump_sequence2 :: proc(d: ^Golden_Dump, label: string, s: ^Sequence2) {
	golden_line(
		d,
		"%s sequence2 glyph_count %d substitutes %s ranges %s %s min %s bytes %d",
		label,
		sequence2_glyph_count(s),
		glyphs24(sequence2_substitute_glyph_ids(s)),
		rg(sequence2_glyph_count_byte_range(s)),
		rg(sequence2_substitute_glyph_ids_byte_range(s)),
		rg(sequence2_min_byte_range(s)),
		len(sequence2_min_table_bytes(s)),
	)
}

dump_multiple_f1 :: proc(d: ^Golden_Dump, label: string, t: ^Multiple_Subst_Format1) {
	golden_line(
		d,
		"%s multiple1 format %d coverage_offset %d sequence_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		multiple_subst_format1_subst_format(t),
		u32(multiple_subst_format1_coverage_offset(t)),
		multiple_subst_format1_sequence_count(t),
		off16s(multiple_subst_format1_sequence_offsets(t)),
		rg(multiple_subst_format1_subst_format_byte_range(t)),
		rg(multiple_subst_format1_coverage_offset_byte_range(t)),
		rg(multiple_subst_format1_sequence_count_byte_range(t)),
		rg(multiple_subst_format1_sequence_offsets_byte_range(t)),
		rg(multiple_subst_format1_min_byte_range(t)),
		len(multiple_subst_format1_min_table_bytes(t)),
	)
	dump_cov(d, label, multiple_subst_format1_coverage(t))
	dump_offsets(d, fmt.tprintf("%s sequence", label), multiple_subst_format1_sequences(t), dump_sequence)
}

dump_multiple_f2 :: proc(d: ^Golden_Dump, label: string, t: ^Multiple_Subst_Format2) {
	golden_line(
		d,
		"%s multiple2 format %d coverage_offset %d sequence_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		multiple_subst_format2_subst_format(t),
		u32(multiple_subst_format2_coverage_offset(t)),
		font_types.uint24_to_u32(multiple_subst_format2_sequence_count(t)),
		off24s(multiple_subst_format2_sequence_offsets(t)),
		rg(multiple_subst_format2_subst_format_byte_range(t)),
		rg(multiple_subst_format2_coverage_offset_byte_range(t)),
		rg(multiple_subst_format2_sequence_count_byte_range(t)),
		rg(multiple_subst_format2_sequence_offsets_byte_range(t)),
		rg(multiple_subst_format2_min_byte_range(t)),
		len(multiple_subst_format2_min_table_bytes(t)),
	)
	dump_cov(d, label, multiple_subst_format2_coverage(t))
	dump_offsets(d, fmt.tprintf("%s sequence", label), multiple_subst_format2_sequences(t), dump_sequence2)
}

dump_multiple :: proc(d: ^Golden_Dump, label: string, t: ^Multiple_Subst) {
	golden_line(
		d,
		"%s multiple format %d data %d min %s bytes %d coverage %s",
		label,
		multiple_subst_subst_format(t),
		len(multiple_subst_offset_data(t).bytes),
		rg(multiple_subst_min_byte_range(t)),
		len(multiple_subst_min_table_bytes(t)),
		cov_text(multiple_subst_coverage(t)),
	)
	switch &t in t {
	case Multiple_Subst_Format1:
		dump_multiple_f1(d, label, &t)
	case Multiple_Subst_Format2:
		dump_multiple_f2(d, label, &t)
	}
}

// Alternate substitution.

dump_alternate_set :: proc(d: ^Golden_Dump, label: string, s: ^Alternate_Set) {
	golden_line(
		d,
		"%s alternate_set glyph_count %d alternates %s ranges %s %s min %s bytes %d",
		label,
		alternate_set_glyph_count(s),
		glyphs16(alternate_set_alternate_glyph_ids(s)),
		rg(alternate_set_glyph_count_byte_range(s)),
		rg(alternate_set_alternate_glyph_ids_byte_range(s)),
		rg(alternate_set_min_byte_range(s)),
		len(alternate_set_min_table_bytes(s)),
	)
}

dump_alternate_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Alternate_Set2) {
	golden_line(
		d,
		"%s alternate_set2 glyph_count %d alternates %s ranges %s %s min %s bytes %d",
		label,
		alternate_set2_glyph_count(s),
		glyphs24(alternate_set2_alternate_glyph_ids(s)),
		rg(alternate_set2_glyph_count_byte_range(s)),
		rg(alternate_set2_alternate_glyph_ids_byte_range(s)),
		rg(alternate_set2_min_byte_range(s)),
		len(alternate_set2_min_table_bytes(s)),
	)
}

dump_alternate_f1 :: proc(d: ^Golden_Dump, label: string, t: ^Alternate_Subst_Format1) {
	golden_line(
		d,
		"%s alternate1 format %d coverage_offset %d alternate_set_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		alternate_subst_format1_subst_format(t),
		u32(alternate_subst_format1_coverage_offset(t)),
		alternate_subst_format1_alternate_set_count(t),
		off16s(alternate_subst_format1_alternate_set_offsets(t)),
		rg(alternate_subst_format1_subst_format_byte_range(t)),
		rg(alternate_subst_format1_coverage_offset_byte_range(t)),
		rg(alternate_subst_format1_alternate_set_count_byte_range(t)),
		rg(alternate_subst_format1_alternate_set_offsets_byte_range(t)),
		rg(alternate_subst_format1_min_byte_range(t)),
		len(alternate_subst_format1_min_table_bytes(t)),
	)
	dump_cov(d, label, alternate_subst_format1_coverage(t))
	dump_offsets(
		d,
		fmt.tprintf("%s alternate_set", label),
		alternate_subst_format1_alternate_sets(t),
		dump_alternate_set,
	)
}

dump_alternate_f2 :: proc(d: ^Golden_Dump, label: string, t: ^Alternate_Subst_Format2) {
	golden_line(
		d,
		"%s alternate2 format %d coverage_offset %d alternate_set_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		alternate_subst_format2_subst_format(t),
		u32(alternate_subst_format2_coverage_offset(t)),
		font_types.uint24_to_u32(alternate_subst_format2_alternate_set_count(t)),
		off24s(alternate_subst_format2_alternate_set_offsets(t)),
		rg(alternate_subst_format2_subst_format_byte_range(t)),
		rg(alternate_subst_format2_coverage_offset_byte_range(t)),
		rg(alternate_subst_format2_alternate_set_count_byte_range(t)),
		rg(alternate_subst_format2_alternate_set_offsets_byte_range(t)),
		rg(alternate_subst_format2_min_byte_range(t)),
		len(alternate_subst_format2_min_table_bytes(t)),
	)
	dump_cov(d, label, alternate_subst_format2_coverage(t))
	dump_offsets(
		d,
		fmt.tprintf("%s alternate_set", label),
		alternate_subst_format2_alternate_sets(t),
		dump_alternate_set2,
	)
}

dump_alternate :: proc(d: ^Golden_Dump, label: string, t: ^Alternate_Subst) {
	golden_line(
		d,
		"%s alternate format %d data %d min %s bytes %d",
		label,
		alternate_subst_subst_format(t),
		len(alternate_subst_offset_data(t).bytes),
		rg(alternate_subst_min_byte_range(t)),
		len(alternate_subst_min_table_bytes(t)),
	)
	switch &t in t {
	case Alternate_Subst_Format1:
		dump_alternate_f1(d, label, &t)
	case Alternate_Subst_Format2:
		dump_alternate_f2(d, label, &t)
	}
}

// Ligature substitution.

dump_ligature :: proc(d: ^Golden_Dump, label: string, l: ^Ligature) {
	golden_line(
		d,
		"%s ligature glyph %d component_count %d components %s ranges %s %s %s min %s bytes %d",
		label,
		u32(ligature_ligature_glyph(l)),
		ligature_component_count(l),
		glyphs16(ligature_component_glyph_ids(l)),
		rg(ligature_ligature_glyph_byte_range(l)),
		rg(ligature_component_count_byte_range(l)),
		rg(ligature_component_glyph_ids_byte_range(l)),
		rg(ligature_min_byte_range(l)),
		len(ligature_min_table_bytes(l)),
	)
}

dump_ligature2 :: proc(d: ^Golden_Dump, label: string, l: ^Ligature2) {
	golden_line(
		d,
		"%s ligature2 glyph %d component_count %d components %s ranges %s %s %s min %s bytes %d",
		label,
		font_types.glyph_id24_to_u32(ligature2_ligature_glyph(l)),
		ligature2_component_count(l),
		glyphs24(ligature2_component_glyph_ids(l)),
		rg(ligature2_ligature_glyph_byte_range(l)),
		rg(ligature2_component_count_byte_range(l)),
		rg(ligature2_component_glyph_ids_byte_range(l)),
		rg(ligature2_min_byte_range(l)),
		len(ligature2_min_table_bytes(l)),
	)
}

dump_ligature_set :: proc(d: ^Golden_Dump, label: string, s: ^Ligature_Set) {
	golden_line(
		d,
		"%s ligature_set ligature_count %d offsets %s ranges %s %s min %s bytes %d",
		label,
		ligature_set_ligature_count(s),
		off16s(ligature_set_ligature_offsets(s)),
		rg(ligature_set_ligature_count_byte_range(s)),
		rg(ligature_set_ligature_offsets_byte_range(s)),
		rg(ligature_set_min_byte_range(s)),
		len(ligature_set_min_table_bytes(s)),
	)
	dump_offsets(d, fmt.tprintf("%s ligature", label), ligature_set_ligatures(s), dump_ligature)
}

dump_ligature_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Ligature_Set2) {
	golden_line(
		d,
		"%s ligature_set2 ligature_count %d offsets %s ranges %s %s min %s bytes %d",
		label,
		ligature_set2_ligature_count(s),
		off24s(ligature_set2_ligature_offsets(s)),
		rg(ligature_set2_ligature_count_byte_range(s)),
		rg(ligature_set2_ligature_offsets_byte_range(s)),
		rg(ligature_set2_min_byte_range(s)),
		len(ligature_set2_min_table_bytes(s)),
	)
	dump_offsets(d, fmt.tprintf("%s ligature", label), ligature_set2_ligatures(s), dump_ligature2)
}

dump_ligature_f1 :: proc(d: ^Golden_Dump, label: string, t: ^Ligature_Subst_Format1) {
	golden_line(
		d,
		"%s ligature1 format %d coverage_offset %d ligature_set_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		ligature_subst_format1_subst_format(t),
		u32(ligature_subst_format1_coverage_offset(t)),
		ligature_subst_format1_ligature_set_count(t),
		off16s(ligature_subst_format1_ligature_set_offsets(t)),
		rg(ligature_subst_format1_subst_format_byte_range(t)),
		rg(ligature_subst_format1_coverage_offset_byte_range(t)),
		rg(ligature_subst_format1_ligature_set_count_byte_range(t)),
		rg(ligature_subst_format1_ligature_set_offsets_byte_range(t)),
		rg(ligature_subst_format1_min_byte_range(t)),
		len(ligature_subst_format1_min_table_bytes(t)),
	)
	dump_cov(d, label, ligature_subst_format1_coverage(t))
	dump_offsets(d, fmt.tprintf("%s ligature_set", label), ligature_subst_format1_ligature_sets(t), dump_ligature_set)
}

dump_ligature_f2 :: proc(d: ^Golden_Dump, label: string, t: ^Ligature_Subst_Format2) {
	golden_line(
		d,
		"%s ligature2 format %d coverage_offset %d ligature_set_count %d offsets %s ranges %s %s %s %s min %s bytes %d",
		label,
		ligature_subst_format2_subst_format(t),
		u32(ligature_subst_format2_coverage_offset(t)),
		font_types.uint24_to_u32(ligature_subst_format2_ligature_set_count(t)),
		off24s(ligature_subst_format2_ligature_set_offsets(t)),
		rg(ligature_subst_format2_subst_format_byte_range(t)),
		rg(ligature_subst_format2_coverage_offset_byte_range(t)),
		rg(ligature_subst_format2_ligature_set_count_byte_range(t)),
		rg(ligature_subst_format2_ligature_set_offsets_byte_range(t)),
		rg(ligature_subst_format2_min_byte_range(t)),
		len(ligature_subst_format2_min_table_bytes(t)),
	)
	dump_cov(d, label, ligature_subst_format2_coverage(t))
	dump_offsets(d, fmt.tprintf("%s ligature_set", label), ligature_subst_format2_ligature_sets(t), dump_ligature_set2)
}

dump_ligature_subst :: proc(d: ^Golden_Dump, label: string, t: ^Ligature_Subst) {
	golden_line(
		d,
		"%s ligature format %d data %d min %s bytes %d",
		label,
		ligature_subst_subst_format(t),
		len(ligature_subst_offset_data(t).bytes),
		rg(ligature_subst_min_byte_range(t)),
		len(ligature_subst_min_table_bytes(t)),
	)
	switch &t in t {
	case Ligature_Subst_Format1:
		dump_ligature_f1(d, label, &t)
	case Ligature_Subst_Format2:
		dump_ligature_f2(d, label, &t)
	}
}

// Contextual substitution.

dump_context :: proc(d: ^Golden_Dump, label: string, t: ^Substitution_Sequence_Context) {
	golden_line(
		d,
		"%s context format %d min %s bytes %d",
		label,
		sequence_context_format(t),
		rg(sequence_context_min_byte_range(t)),
		len(sequence_context_min_table_bytes(t)),
	)
}

dump_chain :: proc(d: ^Golden_Dump, label: string, t: ^Substitution_Chain_Context) {
	golden_line(
		d,
		"%s chain format %d min %s bytes %d",
		label,
		chained_sequence_context_format(t),
		rg(chained_sequence_context_min_byte_range(t)),
		len(chained_sequence_context_min_table_bytes(t)),
	)
}

// Reverse chaining substitution.

dump_reverse_f1 :: proc(d: ^Golden_Dump, label: string, t: ^Reverse_Chain_Single_Subst_Format1) {
	golden_line(
		d,
		"%s reverse1 format %d coverage_offset %d backtrack %d %s lookahead %d %s glyph_count %d substitutes %s",
		label,
		reverse_chain_single_subst_format1_subst_format(t),
		u32(reverse_chain_single_subst_format1_coverage_offset(t)),
		reverse_chain_single_subst_format1_backtrack_glyph_count(t),
		off16s(reverse_chain_single_subst_format1_backtrack_coverage_offsets(t)),
		reverse_chain_single_subst_format1_lookahead_glyph_count(t),
		off16s(reverse_chain_single_subst_format1_lookahead_coverage_offsets(t)),
		reverse_chain_single_subst_format1_glyph_count(t),
		glyphs16(reverse_chain_single_subst_format1_substitute_glyph_ids(t)),
	)
	golden_line(
		d,
		"%s ranges %s %s %s %s %s %s %s %s min %s bytes %d",
		label,
		rg(reverse_chain_single_subst_format1_subst_format_byte_range(t)),
		rg(reverse_chain_single_subst_format1_coverage_offset_byte_range(t)),
		rg(reverse_chain_single_subst_format1_backtrack_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format1_backtrack_coverage_offsets_byte_range(t)),
		rg(reverse_chain_single_subst_format1_lookahead_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format1_lookahead_coverage_offsets_byte_range(t)),
		rg(reverse_chain_single_subst_format1_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format1_substitute_glyph_ids_byte_range(t)),
		rg(reverse_chain_single_subst_format1_min_byte_range(t)),
		len(reverse_chain_single_subst_format1_min_table_bytes(t)),
	)
	dump_cov(d, label, reverse_chain_single_subst_format1_coverage(t))
	dump_coverages(
		d,
		fmt.tprintf("%s backtrack_coverage", label),
		reverse_chain_single_subst_format1_backtrack_coverages(t),
	)
	dump_coverages(
		d,
		fmt.tprintf("%s lookahead_coverage", label),
		reverse_chain_single_subst_format1_lookahead_coverages(t),
	)
}

dump_reverse_f2 :: proc(d: ^Golden_Dump, label: string, t: ^Reverse_Chain_Single_Subst_Format2) {
	golden_line(
		d,
		"%s reverse2 format %d coverage_offset %d backtrack %d %s lookahead %d %s glyph_count %d substitutes %s",
		label,
		reverse_chain_single_subst_format2_subst_format(t),
		u32(reverse_chain_single_subst_format2_coverage_offset(t)),
		reverse_chain_single_subst_format2_backtrack_glyph_count(t),
		off24s(reverse_chain_single_subst_format2_backtrack_coverage_offsets(t)),
		reverse_chain_single_subst_format2_lookahead_glyph_count(t),
		off24s(reverse_chain_single_subst_format2_lookahead_coverage_offsets(t)),
		font_types.uint24_to_u32(reverse_chain_single_subst_format2_glyph_count(t)),
		glyphs24(reverse_chain_single_subst_format2_substitute_glyph_ids(t)),
	)
	golden_line(
		d,
		"%s ranges %s %s %s %s %s %s %s %s min %s bytes %d",
		label,
		rg(reverse_chain_single_subst_format2_subst_format_byte_range(t)),
		rg(reverse_chain_single_subst_format2_coverage_offset_byte_range(t)),
		rg(reverse_chain_single_subst_format2_backtrack_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format2_backtrack_coverage_offsets_byte_range(t)),
		rg(reverse_chain_single_subst_format2_lookahead_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format2_lookahead_coverage_offsets_byte_range(t)),
		rg(reverse_chain_single_subst_format2_glyph_count_byte_range(t)),
		rg(reverse_chain_single_subst_format2_substitute_glyph_ids_byte_range(t)),
		rg(reverse_chain_single_subst_format2_min_byte_range(t)),
		len(reverse_chain_single_subst_format2_min_table_bytes(t)),
	)
	dump_cov(d, label, reverse_chain_single_subst_format2_coverage(t))
	dump_coverages(
		d,
		fmt.tprintf("%s backtrack_coverage", label),
		reverse_chain_single_subst_format2_backtrack_coverages(t),
	)
	dump_coverages(
		d,
		fmt.tprintf("%s lookahead_coverage", label),
		reverse_chain_single_subst_format2_lookahead_coverages(t),
	)
}

dump_reverse :: proc(d: ^Golden_Dump, label: string, t: ^Reverse_Chain_Single_Subst) {
	golden_line(
		d,
		"%s reverse format %d data %d backtrack %d lookahead %d min %s bytes %d",
		label,
		reverse_chain_single_subst_subst_format(t),
		len(reverse_chain_single_subst_offset_data(t).bytes),
		reverse_chain_single_subst_backtrack_glyph_count(t),
		reverse_chain_single_subst_lookahead_glyph_count(t),
		rg(reverse_chain_single_subst_min_byte_range(t)),
		len(reverse_chain_single_subst_min_table_bytes(t)),
	)
	switch &t in t {
	case Reverse_Chain_Single_Subst_Format1:
		dump_reverse_f1(d, label, &t)
	case Reverse_Chain_Single_Subst_Format2:
		dump_reverse_f2(d, label, &t)
	}
}

// Extensions and lookups.

// An extension subtable's fields, and what its offset resolves to.
dump_ext_fields :: proc(d: ^Golden_Dump, label: string, kind: string, e: ^Extension_Subst_Format1($T)) {
	_, extension_err := extension_subst_format1_extension(e)
	golden_line(
		d,
		"%s %s format %d type %d offset %d ranges %s %s %s min %s bytes %d extension %s",
		label,
		kind,
		extension_subst_format1_subst_format(e),
		extension_subst_format1_extension_lookup_type(e),
		u32(extension_subst_format1_extension_offset(e)),
		rg(extension_subst_format1_subst_format_byte_range(e)),
		rg(extension_subst_format1_extension_lookup_type_byte_range(e)),
		rg(extension_subst_format1_extension_offset_byte_range(e)),
		rg(extension_subst_format1_min_byte_range(e)),
		len(extension_subst_format1_min_table_bytes(e)),
		get_text(extension_err),
	)
}

dump_extension_subtable :: proc(d: ^Golden_Dump, label: string, e: ^Extension_Subtable) {
	switch &e in e {
	case Extension_Subst_Format1(Single_Subst):
		dump_ext_fields(d, label, "single", &e)
	case Extension_Subst_Format1(Multiple_Subst):
		dump_ext_fields(d, label, "multiple", &e)
	case Extension_Subst_Format1(Alternate_Subst):
		dump_ext_fields(d, label, "alternate", &e)
	case Extension_Subst_Format1(Ligature_Subst):
		dump_ext_fields(d, label, "ligature", &e)
	case Extension_Subst_Format1(Substitution_Sequence_Context):
		dump_ext_fields(d, label, "contextual", &e)
	case Extension_Subst_Format1(Substitution_Chain_Context):
		dump_ext_fields(d, label, "chain_contextual", &e)
	case Extension_Subst_Format1(Reverse_Chain_Single_Subst):
		dump_ext_fields(d, label, "reverse", &e)
	}
}

// Each subtable of a lookup, then its length, emptiness and the out of
// range `get`.
dump_subtables :: proc(
	d: ^Golden_Dump,
	kind: string,
	subtables: ^Subtables($T, $Ext),
	each: proc(d: ^Golden_Dump, label: string, item: ^T),
) {
	_, ext := subtables.(Array_Of_Offsets(Ext, font_types.Offset16, struct {}))
	golden_line(
		d,
		" subtables %s len %d empty %v ext %v",
		kind,
		subtables_len(subtables),
		subtables_is_empty(subtables),
		ext,
	)
	it := subtables_iter(subtables)
	k := 0
	for {
		st, err, ok := subtables_iter_next(&it)
		if !ok {
			break
		}
		if err == nil {
			each(d, fmt.tprintf(" subtable %d", k), &st)
		} else {
			golden_line(d, " subtable %d error %s", k, error_text(err))
		}
		k += 1
	}
	_, end_err := subtables_get(subtables, subtables_len(subtables))
	golden_line(d, " subtables get_end %s", get_text(end_err))
}

lookup_variant :: proc(lk: ^Substitution_Lookup) -> string {
	switch _ in lk {
	case Substitution_Lookup_Single:
		return "single"
	case Substitution_Lookup_Multiple:
		return "multiple"
	case Substitution_Lookup_Alternate:
		return "alternate"
	case Substitution_Lookup_Ligature:
		return "ligature"
	case Substitution_Lookup_Contextual:
		return "contextual"
	case Substitution_Lookup_Chain_Contextual:
		return "chain_contextual"
	case Substitution_Lookup_Extension:
		return "extension"
	case Substitution_Lookup_Reverse:
		return "reverse"
	}
	return ""
}

dump_lookup :: proc(d: ^Golden_Dump, label: string, lk: ^Substitution_Lookup) {
	golden_line(
		d,
		"%s %s type %d flag %d mark_filtering_set %s",
		label,
		lookup_variant(lk),
		substitution_lookup_lookup_type(lk),
		u16(substitution_lookup_lookup_flag(lk)),
		opt_u16(substitution_lookup_mark_filtering_set(lk)),
	)
	subtables, err := substitution_lookup_subtables(lk)
	if err != nil {
		golden_line(d, " subtables error %s", error_text(err))
	} else {
		switch &s in subtables {
		case Substitution_Subtables_Single:
			dump_subtables(d, "single", &s, dump_single)
		case Substitution_Subtables_Multiple:
			dump_subtables(d, "multiple", &s, dump_multiple)
		case Substitution_Subtables_Alternate:
			dump_subtables(d, "alternate", &s, dump_alternate)
		case Substitution_Subtables_Ligature:
			dump_subtables(d, "ligature", &s, dump_ligature_subst)
		case Substitution_Subtables_Contextual:
			dump_subtables(d, "contextual", &s, dump_context)
		case Substitution_Subtables_Chain_Contextual:
			dump_subtables(d, "chain_contextual", &s, dump_chain)
		case Substitution_Subtables_Reverse:
			dump_subtables(d, "reverse", &s, dump_reverse)
		case Substitution_Subtables_Empty_Extension:
			golden_line(d, " subtables empty_extension")
		}
	}
	if inner, ok := lk.(Substitution_Lookup_Extension); ok {
		dump_offsets(
			d,
			" ext",
			layout_lookup_subtables(cast(^Layout_Lookup)&inner, Extension_Subtable),
			dump_extension_subtable,
		)
	}
}

// The GSUB header.

// The table's count (`count` reads it) if it was read, else the error.
count_text :: proc(table: $T, err: Read_Error, count: proc(self: ^T) -> $C) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	table := table
	return fmt.tprintf("count %d", count(&table))
}

// `count_text`, or `null` for an absent table.
opt_count_text :: proc(table: $T, err: Read_Error, ok: bool, count: proc(self: ^T) -> $C) -> string {
	if !ok {
		return "null"
	}
	return count_text(table, err, count)
}

dump_gsub :: proc(d: ^Golden_Dump, g: ^Gsub) {
	v := gsub_version(g)
	golden_line(
		d,
		"version %d.%d script_list_offset %d feature_list_offset %d lookup_list_offset %d",
		v.major,
		v.minor,
		u32(gsub_script_list_offset(g).offset),
		u32(gsub_feature_list_offset(g).offset),
		u32(gsub_lookup_list_offset(g).offset),
	)
	golden_line(
		d,
		"feature_variations_offset %s script_list2_offset %s feature_list2_offset %s lookup_list2_offset %s",
		opt_off32(gsub_feature_variations_offset(g)),
		opt_off32(gsub_script_list2_offset(g)),
		opt_off32(gsub_feature_list2_offset(g)),
		opt_off32(gsub_lookup_list2_offset(g)),
	)
	golden_line(
		d,
		"ranges %s %s %s %s %s %s %s %s min %s bytes %d data %d",
		rg(gsub_version_byte_range(g)),
		rg(gsub_script_list_offset_byte_range(g)),
		rg(gsub_feature_list_offset_byte_range(g)),
		rg(gsub_lookup_list_offset_byte_range(g)),
		rg(gsub_feature_variations_offset_byte_range(g)),
		rg(gsub_script_list2_offset_byte_range(g)),
		rg(gsub_feature_list2_offset_byte_range(g)),
		rg(gsub_lookup_list2_offset_byte_range(g)),
		rg(gsub_min_byte_range(g)),
		len(gsub_min_table_bytes(g)),
		len(gsub_offset_data(g).bytes),
	)
	{
		s, err := gsub_script_list(g)
		o, o_err, o_some := gsub_original_script_list(g)
		e, e_err, e_some := gsub_script_list2(g)
		golden_line(
			d,
			"script_list %s original %s extended %s",
			count_text(s, err, script_list_script_count),
			opt_count_text(o, o_err, o_some, script_list_script_count),
			opt_count_text(e, e_err, e_some, script_list_script_count),
		)
	}
	{
		f, err := gsub_feature_list(g)
		o, o_err, o_some := gsub_original_feature_list(g)
		e, e_err, e_some := gsub_feature_list2(g)
		golden_line(
			d,
			"feature_list %s original %s extended %s",
			count_text(f, err, feature_list_feature_count),
			opt_count_text(o, o_err, o_some, feature_list_feature_count),
			opt_count_text(e, e_err, e_some, feature_list_feature_count),
		)
	}
	{
		fv, err, ok := gsub_feature_variations(g)
		golden_line(
			d,
			"feature_variations %s",
			opt_count_text(fv, err, ok, feature_variations_feature_variation_record_count),
		)
	}
	{
		o, o_err, o_some := gsub_original_lookup_list(g)
		e, e_err, e_some := gsub_lookup_list2(g)
		golden_line(
			d,
			"lookup_list original %s extended %s",
			opt_count_text(o, o_err, o_some, lookup_list_lookup_count),
			opt_count_text(e, e_err, e_some, lookup_list2_lookup_count),
		)
	}
	list, list_err := gsub_lookup_list(g)
	if list_err != nil {
		golden_line(d, "lookup_list error %s", error_text(list_err))
		return
	}
	_, extended := list.(Lookup_List2)
	golden_line(
		d,
		"lookup_list %s count %d data %d",
		"extended" if extended else "original",
		selected_lookup_list_lookup_count(&list),
		len(selected_lookup_list_offset_data(&list).bytes),
	)
	lookups := selected_lookup_list_lookups(&list, Substitution_Lookup)
	it := layout_offset_array_iter(&lookups)
	i := 0
	for {
		lk, err, ok := layout_offset_array_iter_next(&it)
		if !ok {
			break
		}
		if err == nil {
			dump_lookup(d, fmt.tprintf("lookup %d", i), &lk)
		} else {
			golden_line(d, "lookup %d error %s", i, error_text(err))
		}
		i += 1
	}
	n := layout_offset_array_len(&lookups)
	_, end_err := layout_offset_array_get(&lookups, n)
	golden_line(d, "lookups len %d empty %v get_end %s", n, layout_offset_array_is_empty(&lookups), get_text(end_err))
}

dump_gsub_data :: proc(d: ^Golden_Dump, data: Font_Data) {
	g, err := font_read_read(Gsub, data)
	if err != nil {
		golden_line(d, "gsub error %s", error_text(err))
		return
	}
	dump_gsub(d, &g)
}

// The font dump.

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	it := font_ref_fonts(data)
	i := 0
	for {
		font, err, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		defer i += 1
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		gsub, found := font_ref_table_data(&font, GSUB_TAG)
		if !found {
			golden_line(d, "GSUB missing")
			continue
		}
		golden_line(d, "GSUB len %d", len(gsub.bytes))
		dump_gsub_data(d, gsub)
	}
}

@(test)
port__tables__gsub__gsub_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("gsub-01/%s.gsub.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

// Synthesized tables.

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

// The bytes of the golden's `case <kind> <name> <hex>` lines, in order: the
// oracle's synthesized tables, read back rather than built a second time.
Synth_Case :: struct {
	kind:  string,
	name:  string,
	bytes: []u8,
}

synth_cases :: proc(t: ^testing.T, golden: string) -> (cases: []Synth_Case, ok: bool) {
	cases_list := make([dynamic]Synth_Case, context.temp_allocator)
	rest := golden
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "case ") {
			continue
		}
		// An empty table's line ends in the space before its (empty) hex.
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "bad case line: %s", line) {
			return cases_list[:], false
		}
		bytes, hex_err := hex.decode(transmute([]u8)fields[3], context.temp_allocator)
		if !testing.expectf(t, hex_err == nil, "bad case hex: %s", line) {
			return cases_list[:], false
		}
		append(&cases_list, Synth_Case{kind = fields[1], name = fields[2], bytes = bytes})
	}
	return cases_list[:], true
}

synth :: proc(d: ^Golden_Dump, cases: []Synth_Case) {
	golden_line(
		d,
		"min_size gsub %d single %d %d %d %d multiple %d %d sequence %d %d alternate %d %d alternate_set %d %d ligature_subst %d %d ligature_set %d %d ligature %d %d extension %d reverse %d %d",
		GSUB_MIN_SIZE,
		SINGLE_SUBST_FORMAT1_MIN_SIZE,
		SINGLE_SUBST_FORMAT2_MIN_SIZE,
		SINGLE_SUBST_FORMAT3_MIN_SIZE,
		SINGLE_SUBST_FORMAT4_MIN_SIZE,
		MULTIPLE_SUBST_FORMAT1_MIN_SIZE,
		MULTIPLE_SUBST_FORMAT2_MIN_SIZE,
		SEQUENCE_MIN_SIZE,
		SEQUENCE2_MIN_SIZE,
		ALTERNATE_SUBST_FORMAT1_MIN_SIZE,
		ALTERNATE_SUBST_FORMAT2_MIN_SIZE,
		ALTERNATE_SET_MIN_SIZE,
		ALTERNATE_SET2_MIN_SIZE,
		LIGATURE_SUBST_FORMAT1_MIN_SIZE,
		LIGATURE_SUBST_FORMAT2_MIN_SIZE,
		LIGATURE_SET_MIN_SIZE,
		LIGATURE_SET2_MIN_SIZE,
		LIGATURE_MIN_SIZE,
		LIGATURE2_MIN_SIZE,
		EXTENSION_SUBST_FORMAT1_MIN_SIZE,
		REVERSE_CHAIN_SINGLE_SUBST_FORMAT1_MIN_SIZE,
		REVERSE_CHAIN_SINGLE_SUBST_FORMAT2_MIN_SIZE,
	)
	golden_line(d, "default gsub")
	default_gsub := gsub_default()
	dump_gsub(d, &default_gsub)
	default_lookup := substitution_lookup_default()
	dump_lookup(d, "default lookup", &default_lookup)
	default_single := single_subst_default()
	dump_single(d, "default single", &default_single)
	default_single1 := single_subst_format1_default()
	dump_single_f1(d, "default single1", &default_single1)
	default_multiple := multiple_subst_default()
	dump_multiple(d, "default multiple", &default_multiple)
	default_multiple1 := multiple_subst_format1_default()
	dump_multiple_f1(d, "default multiple1", &default_multiple1)
	default_sequence := sequence_default()
	dump_sequence(d, "default sequence", &default_sequence)
	default_sequence2 := sequence2_default()
	dump_sequence2(d, "default sequence2", &default_sequence2)
	default_alternate := alternate_subst_default()
	dump_alternate(d, "default alternate", &default_alternate)
	default_alternate1 := alternate_subst_format1_default()
	dump_alternate_f1(d, "default alternate1", &default_alternate1)
	default_alternate_set := alternate_set_default()
	dump_alternate_set(d, "default alternate_set", &default_alternate_set)
	default_alternate_set2 := alternate_set2_default()
	dump_alternate_set2(d, "default alternate_set2", &default_alternate_set2)
	default_ligature_subst := ligature_subst_default()
	dump_ligature_subst(d, "default ligature_subst", &default_ligature_subst)
	default_ligature1 := ligature_subst_format1_default()
	dump_ligature_f1(d, "default ligature1", &default_ligature1)
	default_ligature_set := ligature_set_default()
	dump_ligature_set(d, "default ligature_set", &default_ligature_set)
	default_ligature_set2 := ligature_set2_default()
	dump_ligature_set2(d, "default ligature_set2", &default_ligature_set2)
	default_ligature := ligature_default()
	dump_ligature(d, "default ligature", &default_ligature)
	default_ligature2 := ligature2_default()
	dump_ligature2(d, "default ligature2", &default_ligature2)
	default_extension := extension_subtable_default()
	dump_extension_subtable(d, "default extension", &default_extension)
	default_extension1 := extension_subst_format1_default(Reverse_Chain_Single_Subst)
	dump_ext_fields(d, "default extension1", "reverse", &default_extension1)
	default_reverse := reverse_chain_single_subst_default()
	dump_reverse(d, "default reverse", &default_reverse)
	default_reverse1 := reverse_chain_single_subst_format1_default()
	dump_reverse_f1(d, "default reverse1", &default_reverse1)

	for c in cases {
		golden_line(d, "case %s %s %s", c.kind, c.name, hex_text(c.bytes))
		data := Font_Data{c.bytes}
		switch c.kind {
		case "gsub":
			dump_gsub_data(d, data)
		case "lookup":
			lk, err := font_read_read(Substitution_Lookup, data)
			if err != nil {
				golden_line(d, "lookup error %s", error_text(err))
			} else {
				dump_lookup(d, "lookup", &lk)
			}
		case "extension":
			e, err := font_read_read(Extension_Subtable, data)
			if err != nil {
				golden_line(d, "extension error %s", error_text(err))
			} else {
				dump_extension_subtable(d, "extension", &e)
			}
		}
	}
}

@(test)
port__tables__gsub__synthesized_gsub_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/gsub-01/synth.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(golden)
	cases, ok := synth_cases(t, string(golden))
	if !ok {
		return
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	synth(&d, cases)
	golden_expect(t, "gsub-01/synth.txt", strings.to_string(d.text))
}
