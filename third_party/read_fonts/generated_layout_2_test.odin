#+test
#+private file
package mln_third_party_read_fonts

// Golden tests of generated_layout_2.odin against testdata/layout-02 (see its
// README.md). The oracle wrote what it reads from the corpus's contextual
// subtables and from synthesized ones; these tests write the same text from
// this package's tables.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Text of values.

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

u16s :: proc(s: []font_types.Big_Endian(u16)) -> string {
	l := list_make()
	for v in s {
		list_push(&l, u32(font_types.big_endian_get(v)))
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

noff16s :: proc(s: []font_types.Big_Endian(font_types.Nullable(font_types.Offset16))) -> string {
	l := list_make()
	for o in s {
		list_push(&l, u32(font_types.big_endian_get(o).offset))
	}
	return list_end(&l)
}

noff24s :: proc(s: []font_types.Big_Endian(font_types.Nullable(font_types.Offset24))) -> string {
	l := list_make()
	for o in s {
		list_push(&l, font_types.offset24_to_u32(font_types.big_endian_get(o).offset))
	}
	return list_end(&l)
}

records :: proc(s: []Sequence_Lookup_Record) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for r, i in s {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(
			&b,
			"%d:%d",
			sequence_lookup_record_sequence_index(r),
			sequence_lookup_record_lookup_list_index(r),
		)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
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

cd_text :: proc(c_: Class_Def, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	c_ := c_
	return fmt.tprintf(
		"format %d population %d min %s",
		class_def_class_format(&c_),
		class_def_population(&c_),
		rg(class_def_min_byte_range(&c_)),
	)
}

// `ok` targets as `ok`, errors as their text.
get_text :: proc(err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return "ok"
}

// Present targets as `ok`, null ones as `null`, errors as their text.
nullable_get_text :: proc(err: Read_Error, ok: bool) -> string {
	if !ok {
		return "null"
	}
	return get_text(err)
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
		item, err := array_of_offsets_iter_next(&it) or_break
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

// Each target of an array of nullable offsets, then its length and the out
// of range `get`.
dump_nullable_offsets :: proc(
	d: ^Golden_Dump,
	label: string,
	array: Array_Of_Nullable_Offsets($T, $O, $A),
	each: proc(d: ^Golden_Dump, label: string, item: ^T),
) {
	array := array
	it := array_of_nullable_offsets_iter(&array)
	k := 0
	for {
		item, err, has_item := array_of_nullable_offsets_iter_next(&it) or_break
		if !has_item {
			golden_line(d, "%s %d null", label, k)
		} else if err == nil {
			each(d, fmt.tprintf("%s %d", label, k), &item)
		} else {
			golden_line(d, "%s %d error %s", label, k, error_text(err))
		}
		k += 1
	}
	n := array_of_nullable_offsets_len(&array)
	_, end_err, end_ok := array_of_nullable_offsets_get(&array, n)
	golden_line(
		d,
		"%ss len %d empty %v get_end %s",
		label,
		n,
		array_of_nullable_offsets_is_empty(&array),
		nullable_get_text(end_err, end_ok),
	)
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

// Rules.

dump_seq_rule :: proc(d: ^Golden_Dump, label: string, r: ^Sequence_Rule) {
	golden_line(
		d,
		"%s glyph_count %d seq_lookup_count %d input %s records %s min %s bytes %d data %d ranges %s %s %s %s",
		label,
		sequence_rule_glyph_count(r),
		sequence_rule_seq_lookup_count(r),
		glyphs16(sequence_rule_input_sequence(r)),
		records(sequence_rule_seq_lookup_records(r)),
		rg(sequence_rule_min_byte_range(r)),
		len(sequence_rule_min_table_bytes(r)),
		len(sequence_rule_offset_data(r).bytes),
		rg(sequence_rule_glyph_count_byte_range(r)),
		rg(sequence_rule_seq_lookup_count_byte_range(r)),
		rg(sequence_rule_input_sequence_byte_range(r)),
		rg(sequence_rule_seq_lookup_records_byte_range(r)),
	)
}

dump_seq_rule2 :: proc(d: ^Golden_Dump, label: string, r: ^Sequence_Rule2) {
	golden_line(
		d,
		"%s glyph_count %d seq_lookup_count %d input %s records %s min %s bytes %d data %d ranges %s %s %s %s",
		label,
		sequence_rule2_glyph_count(r),
		sequence_rule2_seq_lookup_count(r),
		glyphs24(sequence_rule2_input_sequence(r)),
		records(sequence_rule2_seq_lookup_records(r)),
		rg(sequence_rule2_min_byte_range(r)),
		len(sequence_rule2_min_table_bytes(r)),
		len(sequence_rule2_offset_data(r).bytes),
		rg(sequence_rule2_glyph_count_byte_range(r)),
		rg(sequence_rule2_seq_lookup_count_byte_range(r)),
		rg(sequence_rule2_input_sequence_byte_range(r)),
		rg(sequence_rule2_seq_lookup_records_byte_range(r)),
	)
}

dump_class_seq_rule :: proc(d: ^Golden_Dump, label: string, r: ^Class_Sequence_Rule) {
	golden_line(
		d,
		"%s glyph_count %d seq_lookup_count %d input %s records %s min %s bytes %d data %d ranges %s %s %s %s",
		label,
		class_sequence_rule_glyph_count(r),
		class_sequence_rule_seq_lookup_count(r),
		u16s(class_sequence_rule_input_sequence(r)),
		records(class_sequence_rule_seq_lookup_records(r)),
		rg(class_sequence_rule_min_byte_range(r)),
		len(class_sequence_rule_min_table_bytes(r)),
		len(class_sequence_rule_offset_data(r).bytes),
		rg(class_sequence_rule_glyph_count_byte_range(r)),
		rg(class_sequence_rule_seq_lookup_count_byte_range(r)),
		rg(class_sequence_rule_input_sequence_byte_range(r)),
		rg(class_sequence_rule_seq_lookup_records_byte_range(r)),
	)
}

CHAINED_RULE_FORMAT :: "%s backtrack %d %s input %d %s lookahead %d %s seq_lookup_count %d records %s min %s bytes %d data %d ranges %s %s %s %s %s %s %s %s"

dump_chained_rule :: proc(d: ^Golden_Dump, label: string, r: ^Chained_Sequence_Rule) {
	golden_line(
		d,
		CHAINED_RULE_FORMAT,
		label,
		chained_sequence_rule_backtrack_glyph_count(r),
		glyphs16(chained_sequence_rule_backtrack_sequence(r)),
		chained_sequence_rule_input_glyph_count(r),
		glyphs16(chained_sequence_rule_input_sequence(r)),
		chained_sequence_rule_lookahead_glyph_count(r),
		glyphs16(chained_sequence_rule_lookahead_sequence(r)),
		chained_sequence_rule_seq_lookup_count(r),
		records(chained_sequence_rule_seq_lookup_records(r)),
		rg(chained_sequence_rule_min_byte_range(r)),
		len(chained_sequence_rule_min_table_bytes(r)),
		len(chained_sequence_rule_offset_data(r).bytes),
		rg(chained_sequence_rule_backtrack_glyph_count_byte_range(r)),
		rg(chained_sequence_rule_backtrack_sequence_byte_range(r)),
		rg(chained_sequence_rule_input_glyph_count_byte_range(r)),
		rg(chained_sequence_rule_input_sequence_byte_range(r)),
		rg(chained_sequence_rule_lookahead_glyph_count_byte_range(r)),
		rg(chained_sequence_rule_lookahead_sequence_byte_range(r)),
		rg(chained_sequence_rule_seq_lookup_count_byte_range(r)),
		rg(chained_sequence_rule_seq_lookup_records_byte_range(r)),
	)
}

dump_chained_rule2 :: proc(d: ^Golden_Dump, label: string, r: ^Chained_Sequence_Rule2) {
	golden_line(
		d,
		CHAINED_RULE_FORMAT,
		label,
		chained_sequence_rule2_backtrack_glyph_count(r),
		glyphs24(chained_sequence_rule2_backtrack_sequence(r)),
		chained_sequence_rule2_input_glyph_count(r),
		glyphs24(chained_sequence_rule2_input_sequence(r)),
		chained_sequence_rule2_lookahead_glyph_count(r),
		glyphs24(chained_sequence_rule2_lookahead_sequence(r)),
		chained_sequence_rule2_seq_lookup_count(r),
		records(chained_sequence_rule2_seq_lookup_records(r)),
		rg(chained_sequence_rule2_min_byte_range(r)),
		len(chained_sequence_rule2_min_table_bytes(r)),
		len(chained_sequence_rule2_offset_data(r).bytes),
		rg(chained_sequence_rule2_backtrack_glyph_count_byte_range(r)),
		rg(chained_sequence_rule2_backtrack_sequence_byte_range(r)),
		rg(chained_sequence_rule2_input_glyph_count_byte_range(r)),
		rg(chained_sequence_rule2_input_sequence_byte_range(r)),
		rg(chained_sequence_rule2_lookahead_glyph_count_byte_range(r)),
		rg(chained_sequence_rule2_lookahead_sequence_byte_range(r)),
		rg(chained_sequence_rule2_seq_lookup_count_byte_range(r)),
		rg(chained_sequence_rule2_seq_lookup_records_byte_range(r)),
	)
}

dump_chained_class_rule :: proc(d: ^Golden_Dump, label: string, r: ^Chained_Class_Sequence_Rule) {
	golden_line(
		d,
		CHAINED_RULE_FORMAT,
		label,
		chained_class_sequence_rule_backtrack_glyph_count(r),
		u16s(chained_class_sequence_rule_backtrack_sequence(r)),
		chained_class_sequence_rule_input_glyph_count(r),
		u16s(chained_class_sequence_rule_input_sequence(r)),
		chained_class_sequence_rule_lookahead_glyph_count(r),
		u16s(chained_class_sequence_rule_lookahead_sequence(r)),
		chained_class_sequence_rule_seq_lookup_count(r),
		records(chained_class_sequence_rule_seq_lookup_records(r)),
		rg(chained_class_sequence_rule_min_byte_range(r)),
		len(chained_class_sequence_rule_min_table_bytes(r)),
		len(chained_class_sequence_rule_offset_data(r).bytes),
		rg(chained_class_sequence_rule_backtrack_glyph_count_byte_range(r)),
		rg(chained_class_sequence_rule_backtrack_sequence_byte_range(r)),
		rg(chained_class_sequence_rule_input_glyph_count_byte_range(r)),
		rg(chained_class_sequence_rule_input_sequence_byte_range(r)),
		rg(chained_class_sequence_rule_lookahead_glyph_count_byte_range(r)),
		rg(chained_class_sequence_rule_lookahead_sequence_byte_range(r)),
		rg(chained_class_sequence_rule_seq_lookup_count_byte_range(r)),
		rg(chained_class_sequence_rule_seq_lookup_records_byte_range(r)),
	)
}

// Rule sets.

RULE_SET_FORMAT :: "%s count %d offsets %s min %s bytes %d data %d ranges %s %s"

dump_seq_rule_set :: proc(d: ^Golden_Dump, label: string, s: ^Sequence_Rule_Set) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		sequence_rule_set_seq_rule_count(s),
		off16s(sequence_rule_set_seq_rule_offsets(s)),
		rg(sequence_rule_set_min_byte_range(s)),
		len(sequence_rule_set_min_table_bytes(s)),
		len(sequence_rule_set_offset_data(s).bytes),
		rg(sequence_rule_set_seq_rule_count_byte_range(s)),
		rg(sequence_rule_set_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), sequence_rule_set_seq_rules(s), dump_seq_rule)
}

dump_seq_rule_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Sequence_Rule_Set2) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		sequence_rule_set2_seq_rule_count(s),
		off16s(sequence_rule_set2_seq_rule_offsets(s)),
		rg(sequence_rule_set2_min_byte_range(s)),
		len(sequence_rule_set2_min_table_bytes(s)),
		len(sequence_rule_set2_offset_data(s).bytes),
		rg(sequence_rule_set2_seq_rule_count_byte_range(s)),
		rg(sequence_rule_set2_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), sequence_rule_set2_seq_rules(s), dump_seq_rule2)
}

dump_class_seq_rule_set :: proc(d: ^Golden_Dump, label: string, s: ^Class_Sequence_Rule_Set) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		class_sequence_rule_set_class_seq_rule_count(s),
		off16s(class_sequence_rule_set_class_seq_rule_offsets(s)),
		rg(class_sequence_rule_set_min_byte_range(s)),
		len(class_sequence_rule_set_min_table_bytes(s)),
		len(class_sequence_rule_set_offset_data(s).bytes),
		rg(class_sequence_rule_set_class_seq_rule_count_byte_range(s)),
		rg(class_sequence_rule_set_class_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), class_sequence_rule_set_class_seq_rules(s), dump_class_seq_rule)
}

dump_class_seq_rule_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Class_Sequence_Rule_Set2) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		class_sequence_rule_set2_class_seq_rule_count(s),
		off24s(class_sequence_rule_set2_class_seq_rule_offsets(s)),
		rg(class_sequence_rule_set2_min_byte_range(s)),
		len(class_sequence_rule_set2_min_table_bytes(s)),
		len(class_sequence_rule_set2_offset_data(s).bytes),
		rg(class_sequence_rule_set2_class_seq_rule_count_byte_range(s)),
		rg(class_sequence_rule_set2_class_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), class_sequence_rule_set2_class_seq_rules(s), dump_class_seq_rule)
}

dump_chained_rule_set :: proc(d: ^Golden_Dump, label: string, s: ^Chained_Sequence_Rule_Set) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		chained_sequence_rule_set_chained_seq_rule_count(s),
		off16s(chained_sequence_rule_set_chained_seq_rule_offsets(s)),
		rg(chained_sequence_rule_set_min_byte_range(s)),
		len(chained_sequence_rule_set_min_table_bytes(s)),
		len(chained_sequence_rule_set_offset_data(s).bytes),
		rg(chained_sequence_rule_set_chained_seq_rule_count_byte_range(s)),
		rg(chained_sequence_rule_set_chained_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), chained_sequence_rule_set_chained_seq_rules(s), dump_chained_rule)
}

dump_chained_rule_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Chained_Sequence_Rule_Set2) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		chained_sequence_rule_set2_chained_seq_rule_count(s),
		off24s(chained_sequence_rule_set2_chained_seq_rule_offsets(s)),
		rg(chained_sequence_rule_set2_min_byte_range(s)),
		len(chained_sequence_rule_set2_min_table_bytes(s)),
		len(chained_sequence_rule_set2_offset_data(s).bytes),
		rg(chained_sequence_rule_set2_chained_seq_rule_count_byte_range(s)),
		rg(chained_sequence_rule_set2_chained_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(d, fmt.tprintf("%s rule", label), chained_sequence_rule_set2_chained_seq_rules(s), dump_chained_rule2)
}

dump_chained_class_rule_set :: proc(d: ^Golden_Dump, label: string, s: ^Chained_Class_Sequence_Rule_Set) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		chained_class_sequence_rule_set_chained_class_seq_rule_count(s),
		off16s(chained_class_sequence_rule_set_chained_class_seq_rule_offsets(s)),
		rg(chained_class_sequence_rule_set_min_byte_range(s)),
		len(chained_class_sequence_rule_set_min_table_bytes(s)),
		len(chained_class_sequence_rule_set_offset_data(s).bytes),
		rg(chained_class_sequence_rule_set_chained_class_seq_rule_count_byte_range(s)),
		rg(chained_class_sequence_rule_set_chained_class_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(
		d,
		fmt.tprintf("%s rule", label),
		chained_class_sequence_rule_set_chained_class_seq_rules(s),
		dump_chained_class_rule,
	)
}

dump_chained_class_rule_set2 :: proc(d: ^Golden_Dump, label: string, s: ^Chained_Class_Sequence_Rule_Set2) {
	golden_line(
		d,
		RULE_SET_FORMAT,
		label,
		chained_class_sequence_rule_set2_chained_class_seq_rule_count(s),
		off24s(chained_class_sequence_rule_set2_chained_class_seq_rule_offsets(s)),
		rg(chained_class_sequence_rule_set2_min_byte_range(s)),
		len(chained_class_sequence_rule_set2_min_table_bytes(s)),
		len(chained_class_sequence_rule_set2_offset_data(s).bytes),
		rg(chained_class_sequence_rule_set2_chained_class_seq_rule_count_byte_range(s)),
		rg(chained_class_sequence_rule_set2_chained_class_seq_rule_offsets_byte_range(s)),
	)
	dump_offsets(
		d,
		fmt.tprintf("%s rule", label),
		chained_class_sequence_rule_set2_chained_class_seq_rules(s),
		dump_chained_class_rule,
	)
}

// Sequence contexts.

dump_seq_f1 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format1) {
	golden_line(
		d,
		"  f1 format %d coverage_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s",
		sequence_context_format1_format(t),
		u32(sequence_context_format1_coverage_offset(t)),
		sequence_context_format1_seq_rule_set_count(t),
		noff16s(sequence_context_format1_seq_rule_set_offsets(t)),
		rg(sequence_context_format1_min_byte_range(t)),
		len(sequence_context_format1_min_table_bytes(t)),
		len(sequence_context_format1_offset_data(t).bytes),
		rg(sequence_context_format1_format_byte_range(t)),
		rg(sequence_context_format1_coverage_offset_byte_range(t)),
		rg(sequence_context_format1_seq_rule_set_count_byte_range(t)),
		rg(sequence_context_format1_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(sequence_context_format1_coverage(t)))
	dump_nullable_offsets(d, "  rule_set", sequence_context_format1_seq_rule_sets(t), dump_seq_rule_set)
}

dump_seq_f2 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format2) {
	golden_line(
		d,
		"  f2 format %d coverage_offset %d class_def_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s %s",
		sequence_context_format2_format(t),
		u32(sequence_context_format2_coverage_offset(t)),
		u32(sequence_context_format2_class_def_offset(t)),
		sequence_context_format2_class_seq_rule_set_count(t),
		noff16s(sequence_context_format2_class_seq_rule_set_offsets(t)),
		rg(sequence_context_format2_min_byte_range(t)),
		len(sequence_context_format2_min_table_bytes(t)),
		len(sequence_context_format2_offset_data(t).bytes),
		rg(sequence_context_format2_format_byte_range(t)),
		rg(sequence_context_format2_coverage_offset_byte_range(t)),
		rg(sequence_context_format2_class_def_offset_byte_range(t)),
		rg(sequence_context_format2_class_seq_rule_set_count_byte_range(t)),
		rg(sequence_context_format2_class_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(sequence_context_format2_coverage(t)))
	golden_line(d, "  class_def %s", cd_text(sequence_context_format2_class_def(t)))
	dump_nullable_offsets(d, "  rule_set", sequence_context_format2_class_seq_rule_sets(t), dump_class_seq_rule_set)
}

dump_seq_f3 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format3) {
	golden_line(
		d,
		"  f3 format %d glyph_count %d seq_lookup_count %d coverage_offsets %s records %s min %s bytes %d data %d ranges %s %s %s %s %s",
		sequence_context_format3_format(t),
		sequence_context_format3_glyph_count(t),
		sequence_context_format3_seq_lookup_count(t),
		off16s(sequence_context_format3_coverage_offsets(t)),
		records(sequence_context_format3_seq_lookup_records(t)),
		rg(sequence_context_format3_min_byte_range(t)),
		len(sequence_context_format3_min_table_bytes(t)),
		len(sequence_context_format3_offset_data(t).bytes),
		rg(sequence_context_format3_format_byte_range(t)),
		rg(sequence_context_format3_glyph_count_byte_range(t)),
		rg(sequence_context_format3_seq_lookup_count_byte_range(t)),
		rg(sequence_context_format3_coverage_offsets_byte_range(t)),
		rg(sequence_context_format3_seq_lookup_records_byte_range(t)),
	)
	dump_coverages(d, "  coverage", sequence_context_format3_coverages(t))
}

dump_seq_f4 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format4) {
	golden_line(
		d,
		"  f4 format %d coverage_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s",
		sequence_context_format4_format(t),
		u32(sequence_context_format4_coverage_offset(t)),
		font_types.uint24_to_u32(sequence_context_format4_seq_rule_set_count(t)),
		noff24s(sequence_context_format4_seq_rule_set_offsets(t)),
		rg(sequence_context_format4_min_byte_range(t)),
		len(sequence_context_format4_min_table_bytes(t)),
		len(sequence_context_format4_offset_data(t).bytes),
		rg(sequence_context_format4_format_byte_range(t)),
		rg(sequence_context_format4_coverage_offset_byte_range(t)),
		rg(sequence_context_format4_seq_rule_set_count_byte_range(t)),
		rg(sequence_context_format4_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(sequence_context_format4_coverage(t)))
	dump_nullable_offsets(d, "  rule_set", sequence_context_format4_seq_rule_sets(t), dump_seq_rule_set2)
}

dump_seq_f5 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format5) {
	golden_line(
		d,
		"  f5 format %d coverage_offset %d class_def_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s %s",
		sequence_context_format5_format(t),
		u32(sequence_context_format5_coverage_offset(t)),
		u32(sequence_context_format5_class_def_offset(t)),
		font_types.uint24_to_u32(sequence_context_format5_class_seq_rule_set_count(t)),
		noff24s(sequence_context_format5_class_seq_rule_set_offsets(t)),
		rg(sequence_context_format5_min_byte_range(t)),
		len(sequence_context_format5_min_table_bytes(t)),
		len(sequence_context_format5_offset_data(t).bytes),
		rg(sequence_context_format5_format_byte_range(t)),
		rg(sequence_context_format5_coverage_offset_byte_range(t)),
		rg(sequence_context_format5_class_def_offset_byte_range(t)),
		rg(sequence_context_format5_class_seq_rule_set_count_byte_range(t)),
		rg(sequence_context_format5_class_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(sequence_context_format5_coverage(t)))
	golden_line(d, "  class_def %s", cd_text(sequence_context_format5_class_def(t)))
	dump_nullable_offsets(d, "  rule_set", sequence_context_format5_class_seq_rule_sets(t), dump_class_seq_rule_set2)
}

dump_seq_f6 :: proc(d: ^Golden_Dump, t: ^Sequence_Context_Format6) {
	golden_line(
		d,
		"  f6 format %d glyph_count %d seq_lookup_count %d coverage_offsets %s records %s min %s bytes %d data %d ranges %s %s %s %s %s",
		sequence_context_format6_format(t),
		sequence_context_format6_glyph_count(t),
		sequence_context_format6_seq_lookup_count(t),
		off24s(sequence_context_format6_coverage_offsets(t)),
		records(sequence_context_format6_seq_lookup_records(t)),
		rg(sequence_context_format6_min_byte_range(t)),
		len(sequence_context_format6_min_table_bytes(t)),
		len(sequence_context_format6_offset_data(t).bytes),
		rg(sequence_context_format6_format_byte_range(t)),
		rg(sequence_context_format6_glyph_count_byte_range(t)),
		rg(sequence_context_format6_seq_lookup_count_byte_range(t)),
		rg(sequence_context_format6_coverage_offsets_byte_range(t)),
		rg(sequence_context_format6_seq_lookup_records_byte_range(t)),
	)
	dump_coverages(d, "  coverage", sequence_context_format6_coverages(t))
}

dump_sequence_context :: proc(d: ^Golden_Dump, c_: ^Sequence_Context) {
	golden_line(
		d,
		"  context format %d min %s bytes %d data %d",
		sequence_context_format(c_),
		rg(sequence_context_min_byte_range(c_)),
		len(sequence_context_min_table_bytes(c_)),
		len(sequence_context_offset_data(c_).bytes),
	)
	switch &t in c_ {
	case Sequence_Context_Format1:
		dump_seq_f1(d, &t)
	case Sequence_Context_Format2:
		dump_seq_f2(d, &t)
	case Sequence_Context_Format3:
		dump_seq_f3(d, &t)
	case Sequence_Context_Format4:
		dump_seq_f4(d, &t)
	case Sequence_Context_Format5:
		dump_seq_f5(d, &t)
	case Sequence_Context_Format6:
		dump_seq_f6(d, &t)
	}
}

dump_context :: proc(d: ^Golden_Dump, data: Font_Data) {
	c, err := font_read_read(Sequence_Context, data)
	if err != nil {
		golden_line(d, "  context error %s", error_text(err))
		return
	}
	dump_sequence_context(d, &c)
}

// Chained sequence contexts.

dump_chain_f1 :: proc(d: ^Golden_Dump, t: ^Chained_Sequence_Context_Format1) {
	golden_line(
		d,
		"  c1 format %d coverage_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s",
		chained_sequence_context_format1_format(t),
		u32(chained_sequence_context_format1_coverage_offset(t)),
		chained_sequence_context_format1_chained_seq_rule_set_count(t),
		noff16s(chained_sequence_context_format1_chained_seq_rule_set_offsets(t)),
		rg(chained_sequence_context_format1_min_byte_range(t)),
		len(chained_sequence_context_format1_min_table_bytes(t)),
		len(chained_sequence_context_format1_offset_data(t).bytes),
		rg(chained_sequence_context_format1_format_byte_range(t)),
		rg(chained_sequence_context_format1_coverage_offset_byte_range(t)),
		rg(chained_sequence_context_format1_chained_seq_rule_set_count_byte_range(t)),
		rg(chained_sequence_context_format1_chained_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(chained_sequence_context_format1_coverage(t)))
	dump_nullable_offsets(
		d,
		"  rule_set",
		chained_sequence_context_format1_chained_seq_rule_sets(t),
		dump_chained_rule_set,
	)
}

dump_chain_f2 :: proc(d: ^Golden_Dump, t: ^Chained_Sequence_Context_Format2) {
	golden_line(
		d,
		"  c2 format %d coverage_offset %d class_def_offsets %d %d %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s %s %s %s",
		chained_sequence_context_format2_format(t),
		u32(chained_sequence_context_format2_coverage_offset(t)),
		u32(chained_sequence_context_format2_backtrack_class_def_offset(t)),
		u32(chained_sequence_context_format2_input_class_def_offset(t)),
		u32(chained_sequence_context_format2_lookahead_class_def_offset(t)),
		chained_sequence_context_format2_chained_class_seq_rule_set_count(t),
		noff16s(chained_sequence_context_format2_chained_class_seq_rule_set_offsets(t)),
		rg(chained_sequence_context_format2_min_byte_range(t)),
		len(chained_sequence_context_format2_min_table_bytes(t)),
		len(chained_sequence_context_format2_offset_data(t).bytes),
		rg(chained_sequence_context_format2_format_byte_range(t)),
		rg(chained_sequence_context_format2_coverage_offset_byte_range(t)),
		rg(chained_sequence_context_format2_backtrack_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format2_input_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format2_lookahead_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format2_chained_class_seq_rule_set_count_byte_range(t)),
		rg(chained_sequence_context_format2_chained_class_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(chained_sequence_context_format2_coverage(t)))
	golden_line(d, "  backtrack_class_def %s", cd_text(chained_sequence_context_format2_backtrack_class_def(t)))
	golden_line(d, "  input_class_def %s", cd_text(chained_sequence_context_format2_input_class_def(t)))
	golden_line(d, "  lookahead_class_def %s", cd_text(chained_sequence_context_format2_lookahead_class_def(t)))
	dump_nullable_offsets(
		d,
		"  rule_set",
		chained_sequence_context_format2_chained_class_seq_rule_sets(t),
		dump_chained_class_rule_set,
	)
}

dump_chain_f3 :: proc(d: ^Golden_Dump, t: ^Chained_Sequence_Context_Format3) {
	golden_line(
		d,
		"  c3 format %d backtrack %d %s input %d %s lookahead %d %s seq_lookup_count %d records %s min %s bytes %d data %d ranges %s %s %s %s %s %s %s %s %s",
		chained_sequence_context_format3_format(t),
		chained_sequence_context_format3_backtrack_glyph_count(t),
		off16s(chained_sequence_context_format3_backtrack_coverage_offsets(t)),
		chained_sequence_context_format3_input_glyph_count(t),
		off16s(chained_sequence_context_format3_input_coverage_offsets(t)),
		chained_sequence_context_format3_lookahead_glyph_count(t),
		off16s(chained_sequence_context_format3_lookahead_coverage_offsets(t)),
		chained_sequence_context_format3_seq_lookup_count(t),
		records(chained_sequence_context_format3_seq_lookup_records(t)),
		rg(chained_sequence_context_format3_min_byte_range(t)),
		len(chained_sequence_context_format3_min_table_bytes(t)),
		len(chained_sequence_context_format3_offset_data(t).bytes),
		rg(chained_sequence_context_format3_format_byte_range(t)),
		rg(chained_sequence_context_format3_backtrack_glyph_count_byte_range(t)),
		rg(chained_sequence_context_format3_backtrack_coverage_offsets_byte_range(t)),
		rg(chained_sequence_context_format3_input_glyph_count_byte_range(t)),
		rg(chained_sequence_context_format3_input_coverage_offsets_byte_range(t)),
		rg(chained_sequence_context_format3_lookahead_glyph_count_byte_range(t)),
		rg(chained_sequence_context_format3_lookahead_coverage_offsets_byte_range(t)),
		rg(chained_sequence_context_format3_seq_lookup_count_byte_range(t)),
		rg(chained_sequence_context_format3_seq_lookup_records_byte_range(t)),
	)
	dump_coverages(d, "  backtrack_coverage", chained_sequence_context_format3_backtrack_coverages(t))
	dump_coverages(d, "  input_coverage", chained_sequence_context_format3_input_coverages(t))
	dump_coverages(d, "  lookahead_coverage", chained_sequence_context_format3_lookahead_coverages(t))
}

dump_chain_f4 :: proc(d: ^Golden_Dump, t: ^Chained_Sequence_Context_Format4) {
	golden_line(
		d,
		"  c4 format %d coverage_offset %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s",
		chained_sequence_context_format4_format(t),
		u32(chained_sequence_context_format4_coverage_offset(t)),
		font_types.uint24_to_u32(chained_sequence_context_format4_chained_seq_rule_set_count(t)),
		noff24s(chained_sequence_context_format4_chained_seq_rule_set_offsets(t)),
		rg(chained_sequence_context_format4_min_byte_range(t)),
		len(chained_sequence_context_format4_min_table_bytes(t)),
		len(chained_sequence_context_format4_offset_data(t).bytes),
		rg(chained_sequence_context_format4_format_byte_range(t)),
		rg(chained_sequence_context_format4_coverage_offset_byte_range(t)),
		rg(chained_sequence_context_format4_chained_seq_rule_set_count_byte_range(t)),
		rg(chained_sequence_context_format4_chained_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(chained_sequence_context_format4_coverage(t)))
	dump_nullable_offsets(
		d,
		"  rule_set",
		chained_sequence_context_format4_chained_seq_rule_sets(t),
		dump_chained_rule_set2,
	)
}

dump_chain_f5 :: proc(d: ^Golden_Dump, t: ^Chained_Sequence_Context_Format5) {
	golden_line(
		d,
		"  c5 format %d coverage_offset %d class_def_offsets %d %d %d count %d offsets %s min %s bytes %d data %d ranges %s %s %s %s %s %s %s",
		chained_sequence_context_format5_format(t),
		u32(chained_sequence_context_format5_coverage_offset(t)),
		u32(chained_sequence_context_format5_backtrack_class_def_offset(t)),
		u32(chained_sequence_context_format5_input_class_def_offset(t)),
		u32(chained_sequence_context_format5_lookahead_class_def_offset(t)),
		chained_sequence_context_format5_chained_class_seq_rule_set_count(t),
		noff24s(chained_sequence_context_format5_chained_class_seq_rule_set_offsets(t)),
		rg(chained_sequence_context_format5_min_byte_range(t)),
		len(chained_sequence_context_format5_min_table_bytes(t)),
		len(chained_sequence_context_format5_offset_data(t).bytes),
		rg(chained_sequence_context_format5_format_byte_range(t)),
		rg(chained_sequence_context_format5_coverage_offset_byte_range(t)),
		rg(chained_sequence_context_format5_backtrack_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format5_input_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format5_lookahead_class_def_offset_byte_range(t)),
		rg(chained_sequence_context_format5_chained_class_seq_rule_set_count_byte_range(t)),
		rg(chained_sequence_context_format5_chained_class_seq_rule_set_offsets_byte_range(t)),
	)
	golden_line(d, "  coverage %s", cov_text(chained_sequence_context_format5_coverage(t)))
	golden_line(d, "  backtrack_class_def %s", cd_text(chained_sequence_context_format5_backtrack_class_def(t)))
	golden_line(d, "  input_class_def %s", cd_text(chained_sequence_context_format5_input_class_def(t)))
	golden_line(d, "  lookahead_class_def %s", cd_text(chained_sequence_context_format5_lookahead_class_def(t)))
	dump_nullable_offsets(
		d,
		"  rule_set",
		chained_sequence_context_format5_chained_class_seq_rule_sets(t),
		dump_chained_class_rule_set2,
	)
}

dump_chained_sequence_context :: proc(d: ^Golden_Dump, c_: ^Chained_Sequence_Context) {
	golden_line(
		d,
		"  chain format %d min %s bytes %d data %d",
		chained_sequence_context_format(c_),
		rg(chained_sequence_context_min_byte_range(c_)),
		len(chained_sequence_context_min_table_bytes(c_)),
		len(chained_sequence_context_offset_data(c_).bytes),
	)
	switch &t in c_ {
	case Chained_Sequence_Context_Format1:
		dump_chain_f1(d, &t)
	case Chained_Sequence_Context_Format2:
		dump_chain_f2(d, &t)
	case Chained_Sequence_Context_Format3:
		dump_chain_f3(d, &t)
	case Chained_Sequence_Context_Format4:
		dump_chain_f4(d, &t)
	case Chained_Sequence_Context_Format5:
		dump_chain_f5(d, &t)
	}
}

dump_chain :: proc(d: ^Golden_Dump, data: Font_Data) {
	c, err := font_read_read(Chained_Sequence_Context, data)
	if err != nil {
		golden_line(d, "  chain error %s", error_text(err))
		return
	}
	dump_chained_sequence_context(d, &c)
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	it := font_ref_fonts(data)
	i := 0
	for {
		font, err := font_ref_fonts_next(&it) or_break
		defer i += 1
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		dump_layout(d, &font, "GSUB", 5, 6, 7)
		dump_layout(d, &font, "GPOS", 7, 8, 9)
	}
}

// The contextual (`context_`), chained contextual (`chain`) and extension
// (`ext`) subtables of a GSUB or GPOS lookup list.
dump_layout :: proc(d: ^Golden_Dump, font: ^Font_Ref, table: string, context_, chain, ext: u16) {
	data, found := font_ref_table_data(font, font_types.Tag{table[0], table[1], table[2], table[3]})
	if !found {
		golden_line(d, "%s missing", table)
		return
	}
	golden_line(d, "%s len %d", table, len(data.bytes))
	lookup_list: Lookup_List
	off, err := font_data_read_at(data, u16, 8)
	if err == nil {
		lookup_list, err = offset_resolve(font_types.Offset16(off), Lookup_List, data)
	}
	if err != nil {
		golden_line(d, "lookup_list error %s", error_text(err))
		return
	}
	lookups := lookup_list_lookups(&lookup_list, Layout_Lookup)
	lookups_it := array_of_offsets_iter(&lookups)
	i := 0
	for {
		lk, lk_err := array_of_offsets_iter_next(&lookups_it) or_break
		defer i += 1
		if lk_err != nil {
			golden_line(d, "lookup %d error %s", i, error_text(lk_err))
			continue
		}
		lookup_type := layout_lookup_lookup_type(&lk)
		if lookup_type != context_ && lookup_type != chain && lookup_type != ext {
			continue
		}
		golden_line(d, "lookup %d type %d subtables %d", i, lookup_type, layout_lookup_sub_table_count(&lk))
		subtables := layout_lookup_subtables(&lk, Font_Data)
		subtables_it := array_of_offsets_iter(&subtables)
		k := 0
		for {
			st, st_err := array_of_offsets_iter_next(&subtables_it) or_break
			defer k += 1
			if st_err != nil {
				golden_line(d, " subtable %d error %s", k, error_text(st_err))
				continue
			}
			kind := lookup_type
			if lookup_type == ext {
				ext_kind, ext_err := font_data_read_at(st, u16, 2)
				ext_off: u32
				if ext_err == nil {
					ext_off, ext_err = font_data_read_at(st, u32, 4)
				}
				target: Font_Data
				if ext_err == nil {
					target, ext_err = offset_resolve(font_types.Offset32(ext_off), Font_Data, st)
				}
				if ext_err != nil {
					golden_line(d, " subtable %d extension error %s", k, error_text(ext_err))
					continue
				}
				kind = ext_kind
				st = target
			}
			if kind == context_ {
				golden_line(d, " subtable %d context len %d", k, len(st.bytes))
				dump_context(d, st)
			} else if kind == chain {
				golden_line(d, " subtable %d chain len %d", k, len(st.bytes))
				dump_chain(d, st)
			}
		}
	}
}

@(test)
port__tables__layout__contexts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("layout-02/%s.context.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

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
		fields := strings.split(line, " ", context.temp_allocator)
		c: Synth_Case
		hex_field: string
		switch {
		case len(fields) == 3 && fields[1] == "records":
			c = Synth_Case {
				kind = fields[1],
			}
			hex_field = fields[2]
		case len(fields) == 4:
			c = Synth_Case {
				kind = fields[1],
				name = fields[2],
			}
			hex_field = fields[3]
		case:
			testing.expectf(t, false, "bad case line: %s", line)
			return cases_list[:], false
		}
		bytes, hex_err := hex.decode(transmute([]u8)hex_field, context.temp_allocator)
		if !testing.expectf(t, hex_err == nil, "bad case hex: %s", line) {
			return cases_list[:], false
		}
		c.bytes = bytes
		append(&cases_list, c)
	}
	return cases_list[:], true
}

synth :: proc(d: ^Golden_Dump, cases: []Synth_Case) {
	golden_line(
		d,
		"min_size seq %d %d %d %d %d %d rule_set %d %d rule %d %d class_rule_set %d %d class_rule %d",
		SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE,
		SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE,
		SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE,
		SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE,
		SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE,
		SEQUENCE_CONTEXT_FORMAT6_MIN_SIZE,
		SEQUENCE_RULE_SET_MIN_SIZE,
		SEQUENCE_RULE_SET2_MIN_SIZE,
		SEQUENCE_RULE_MIN_SIZE,
		SEQUENCE_RULE2_MIN_SIZE,
		CLASS_SEQUENCE_RULE_SET_MIN_SIZE,
		CLASS_SEQUENCE_RULE_SET2_MIN_SIZE,
		CLASS_SEQUENCE_RULE_MIN_SIZE,
	)
	golden_line(
		d,
		"min_size chain %d %d %d %d %d rule_set %d %d rule %d %d class_rule_set %d %d class_rule %d",
		CHAINED_SEQUENCE_CONTEXT_FORMAT1_MIN_SIZE,
		CHAINED_SEQUENCE_CONTEXT_FORMAT2_MIN_SIZE,
		CHAINED_SEQUENCE_CONTEXT_FORMAT3_MIN_SIZE,
		CHAINED_SEQUENCE_CONTEXT_FORMAT4_MIN_SIZE,
		CHAINED_SEQUENCE_CONTEXT_FORMAT5_MIN_SIZE,
		CHAINED_SEQUENCE_RULE_SET_MIN_SIZE,
		CHAINED_SEQUENCE_RULE_SET2_MIN_SIZE,
		CHAINED_SEQUENCE_RULE_MIN_SIZE,
		CHAINED_SEQUENCE_RULE2_MIN_SIZE,
		CHAINED_CLASS_SEQUENCE_RULE_SET_MIN_SIZE,
		CHAINED_CLASS_SEQUENCE_RULE_SET2_MIN_SIZE,
		CHAINED_CLASS_SEQUENCE_RULE_MIN_SIZE,
	)

	golden_line(d, "default context")
	default_context := sequence_context_default()
	dump_sequence_context(d, &default_context)
	golden_line(d, "default chain")
	default_chain := chained_sequence_context_default()
	dump_chained_sequence_context(d, &default_chain)
	seq_rule_set := sequence_rule_set_default()
	dump_seq_rule_set(d, "default seq_rule_set", &seq_rule_set)
	seq_rule := sequence_rule_default()
	dump_seq_rule(d, "default seq_rule", &seq_rule)
	class_seq_rule_set := class_sequence_rule_set_default()
	dump_class_seq_rule_set(d, "default class_seq_rule_set", &class_seq_rule_set)
	class_seq_rule := class_sequence_rule_default()
	dump_class_seq_rule(d, "default class_seq_rule", &class_seq_rule)
	chained_seq_rule_set := chained_sequence_rule_set_default()
	dump_chained_rule_set(d, "default chained_seq_rule_set", &chained_seq_rule_set)
	chained_seq_rule := chained_sequence_rule_default()
	dump_chained_rule(d, "default chained_seq_rule", &chained_seq_rule)
	chained_class_seq_rule_set := chained_class_sequence_rule_set_default()
	dump_chained_class_rule_set(d, "default chained_class_seq_rule_set", &chained_class_seq_rule_set)
	chained_class_seq_rule := chained_class_sequence_rule_default()
	dump_chained_class_rule(d, "default chained_class_seq_rule", &chained_class_seq_rule)
	seq_rule_set2 := sequence_rule_set2_default()
	dump_seq_rule_set2(d, "default seq_rule_set2", &seq_rule_set2)
	seq_rule2 := sequence_rule2_default()
	dump_seq_rule2(d, "default seq_rule2", &seq_rule2)
	class_seq_rule_set2 := class_sequence_rule_set2_default()
	dump_class_seq_rule_set2(d, "default class_seq_rule_set2", &class_seq_rule_set2)
	chained_seq_rule_set2 := chained_sequence_rule_set2_default()
	dump_chained_rule_set2(d, "default chained_seq_rule_set2", &chained_seq_rule_set2)
	chained_seq_rule2 := chained_sequence_rule2_default()
	dump_chained_rule2(d, "default chained_seq_rule2", &chained_seq_rule2)
	chained_class_seq_rule_set2 := chained_class_sequence_rule_set2_default()
	dump_chained_class_rule_set2(d, "default chained_class_seq_rule_set2", &chained_class_seq_rule_set2)

	for c in cases {
		switch c.kind {
		case "records":
			// The order of records: sequence index, then lookup list index.
			golden_line(d, "case records %s", hex_text(c.bytes))
			recs, err := font_data_read_array(Font_Data{c.bytes}, Sequence_Lookup_Record, Range(int){0, len(c.bytes)})
			if err != nil {
				golden_line(d, " records error %s", error_text(err))
				continue
			}
			for a, i in recs {
				for b, j in recs {
					golden_line(d, " record_cmp %d %d %v eq %v", i, j, sequence_lookup_record_cmp(a, b), a == b)
				}
			}
		case "context":
			golden_line(d, "case context %s %s", c.name, hex_text(c.bytes))
			dump_context(d, Font_Data{c.bytes})
		case "chain":
			golden_line(d, "case chain %s %s", c.name, hex_text(c.bytes))
			dump_chain(d, Font_Data{c.bytes})
		}
	}
}

@(test)
port__tables__layout__synthesized_contexts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/layout-02/synth.txt")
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
	golden_expect(t, "layout-02/synth.txt", strings.to_string(d.text))
}
