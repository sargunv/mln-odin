#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// The presence of `rows`, a byte each, as bits. Free it with `bit_slice_destroy`.
presence_bits :: proc(rows: []bool) -> Bit_Slice {
	bytes := make([]u8, (len(rows) + 7) / 8)
	for present, i in rows {
		bytes[i >> 3] |= u8(present) << uint(i & 7)
	}
	return Bit_Slice{bytes = bytes, len = len(rows), owned = true, allocator = context.allocator}
}

decode_table :: proc(corpus: string, lengths: []u32, presence: []bool = nil) -> (table: String_Table, err: Mlt_Error) {
	d := decoder_default()
	defer decoder_destroy(&d)
	if presence == nil {
		return string_table_decode(corpus, false, lengths, nil, &d)
	}
	set := presence_bits(presence)
	defer bit_slice_destroy(&set)
	return string_table_decode(corpus, false, lengths, &set, &d)
}

// `codes`' rows over `table`, which frees neither.
row_codes :: proc(table: ^String_Table, codes: []u32, presence: []bool = nil) -> (rows: [dynamic]u32, err: Mlt_Error) {
	d := decoder_default()
	defer decoder_destroy(&d)
	owned := slice.clone_to_dynamic(codes)
	if presence == nil {
		return string_table_row_codes(table, owned, nil, &d)
	}
	set := presence_bits(presence)
	defer bit_slice_destroy(&set)
	return string_table_row_codes(table, owned, &set, &d)
}

expect_entries :: proc(t: ^testing.T, table: ^String_Table, expected: []string) {
	testing.expect_value(t, string_table_len(table), len(expected))
	for want, i in expected {
		got, ok := string_table_get(table, i)
		testing.expectf(t, ok && got == want, "entry %d: %q (%v), expected %q", i, got, ok, want)
	}
}

@(test)
port__decoder__property__string_table__tests__entries_follow_the_lengths :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("abbccc", {1, 2, 0, 3})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	expect_entries(t, &table, {"a", "bb", "", "ccc"})
	_, past := string_table_get(&table, 4)
	testing.expect(t, !past, "past the last entry")
}

@(test)
port__decoder__property__string_table__tests__multibyte_entries_read_back_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("µ€µ", {2, 5})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	expect_entries(t, &table, {"µ", "€µ"})
}

@(test)
port__decoder__property__string_table__tests__an_unset_presence_bit_adds_an_empty_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("ab", {1, 1}, {false, true, false, false, true})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	expect_entries(t, &table, {"", "a", "", "", "b"})
}

@(test)
port__decoder__property__string_table__tests__an_end_past_the_corpus_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := decode_table("ab", {1, 5})
	e, ok := err.(Mlt_Error_String_Past_Corpus)
	testing.expectf(t, ok && e == Mlt_Error_String_Past_Corpus{1, 6, 2}, "%v", err)
}

@(test)
port__decoder__property__string_table__tests__an_end_inside_a_character_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := decode_table("µ", {1, 1})
	e, ok := err.(Mlt_Error_String_Splits_Char)
	testing.expectf(t, ok && e == Mlt_Error_String_Splits_Char{0, 1}, "%v", err)
}

@(test)
port__decoder__property__string_table__tests__an_end_past_u32_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := decode_table("a", {1, max(u32)})
	_, ok := err.(Mlt_Error_Integer_Overflow)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__decoder__property__string_table__tests__presence_with_too_few_lengths_reports_the_set_bits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	_, err := decode_table("ab", {1, 1}, {true, false, true, true})
	e, ok := err.(Mlt_Error_Presence_Value_Count_Mismatch)
	testing.expectf(t, ok && e == Mlt_Error_Presence_Value_Count_Mismatch{3, 2}, "%v", err)
}

@(test)
port__decoder__property__string_table__tests__presence_with_too_many_lengths_reports_the_set_bits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	_, err := decode_table("ab", {1, 1}, {true, false})
	e, ok := err.(Mlt_Error_Presence_Value_Count_Mismatch)
	testing.expectf(t, ok && e == Mlt_Error_Presence_Value_Count_Mismatch{1, 2}, "%v", err)
}

@(test)
port__decoder__property__string_table__tests__row_codes_fill_unset_rows_with_the_null_code :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("ab", {1, 1})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	rows, rows_err := row_codes(&table, {1, 0}, {true, false, true})
	defer delete(rows)
	testing.expectf(t, rows_err == nil, "valid codes: %v", rows_err)
	testing.expectf(t, slice.equal(rows[:], []u32{1, PARSED_STRINGS_NULL_CODE, 0}), "%v", rows)
}

@(test)
port__decoder__property__string_table__tests__a_code_past_the_table_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("a", {1})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	_, rows_err := row_codes(&table, {0, 1})
	e, ok := rows_err.(Mlt_Error_Dict_Index_Out_Of_Bounds)
	testing.expectf(t, ok && e == Mlt_Error_Dict_Index_Out_Of_Bounds{1, 1}, "%v", rows_err)
}

@(test)
port__decoder__property__string_table__tests__row_codes_with_too_few_codes_report_the_set_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	table, err := decode_table("a", {1})
	defer string_table_destroy(&table)
	testing.expectf(t, err == nil, "valid: %v", err)
	_, rows_err := row_codes(&table, {0}, {true, true})
	e, ok := rows_err.(Mlt_Error_Presence_Value_Count_Mismatch)
	testing.expectf(t, ok && e == Mlt_Error_Presence_Value_Count_Mismatch{2, 1}, "%v", rows_err)
}
