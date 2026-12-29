#+test
#+private file
package mln_third_party_read_fonts

// The GPOS and GDEF tables are the OpenType spec's examples:
// `testdata/gpos-01/spec-<name>.bin`.
//
// The golden tests compare GDEF and the single, pair and cursive positioning of
// GPOS, in the corpus's fonts and in synthesized tables, with what the oracle
// read.

import "core:bytes"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// The spec's example `name`.
read_spec :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(fmt.tprintf("testdata/gpos-01/spec-%s.bin", name))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// Expects that `got` is there and equals `want`.
expect_some :: proc(t: ^testing.T, got: $T, ok: bool, want: T, loc := #caller_location) -> bool {
	return testing.expectf(t, ok && got == want, "expected Some(%v), got (%v, %v)", want, got, ok, loc = loc)
}

// Expects that nothing is there.
expect_none :: proc(t: ^testing.T, got: $T, ok: bool, loc := #caller_location) -> bool {
	return testing.expectf(t, !ok, "expected None, got %v", got, loc = loc)
}

bytes_equal :: proc(a: []u8, a_ok: bool, b: []u8, b_ok: bool) -> bool {
	return a_ok == b_ok && (!a_ok || bytes.equal(a, b))
}

// Class value records and lookups.

// A value record is located, not read, so two ways of arriving at the
// same record must land on the same bytes.
assert_same_record :: proc(t: ^testing.T, a, b: Value_Record, loc := #caller_location) {
	testing.expect_value(t, a.format, b.format, loc = loc)
	testing.expect(t, bytes_equal(value_record_bytes(a), value_record_bytes(b)), "bytes differ", loc = loc)
	testing.expect(t, value_record_equal(a, b), "records differ", loc = loc)
}

// `class_value_records` reads the counts and formats once and addresses
// the 2D array arithmetically; walking `class1_records` reads them per
// row. Both must reach the same records.
@(test)
port__tables__gpos__tests__pair_pos2_hoisted_matches_nested :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "pairposformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	data := Font_Data{raw}
	table, err := font_read_read(Pair_Pos_Format2, data)
	if !testing.expect_value(t, err, nil) {
		return
	}
	class1_count := pair_pos_format2_class1_count(&table)
	class2_count := pair_pos_format2_class2_count(&table)
	testing.expect(t, class1_count > 0 && class2_count > 0)

	hoisted := pair_pos_format2_class_value_records(&table)
	rows := pair_pos_format2_class1_records(&table)
	for class1 in 0 ..< class1_count {
		row, row_err := computed_array_get(&rows, int(class1))
		if !testing.expect_value(t, row_err, nil) {
			return
		}
		cells := row.class2_records
		for class2 in 0 ..< class2_count {
			cell, cell_err := computed_array_get(&cells, int(class2))
			if !testing.expect_value(t, cell_err, nil) {
				return
			}
			pair, found := class_value_records_get(hoisted, class1, class2)
			if !testing.expect(t, found) {
				return
			}
			assert_same_record(t, pair[0], cell.value_record1)
			assert_same_record(t, pair[1], cell.value_record2)
		}
	}
	_, oob1 := class_value_records_get(hoisted, class1_count, 0)
	testing.expect(t, !oob1)
	_, oob2 := class_value_records_get(hoisted, 0, class2_count)
	testing.expect(t, !oob2)
}

// The binary search must find exactly what a linear scan finds.
@(test)
port__tables__gpos__tests__pair_set_find_matches_scan :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "pairposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	data := Font_Data{raw}
	table, err := font_read_read(Pair_Pos_Format1, data)
	if !testing.expect_value(t, err, nil) {
		return
	}
	seen := 0
	for set_offset in pair_pos_format1_pair_set_offsets(&table) {
		pair_set, set_err := offset_resolve_with_args(
			font_types.big_endian_get(set_offset),
			Pair_Set,
			data,
			Pair_Set_Args{pair_pos_format1_value_format1(&table), pair_pos_format1_value_format2(&table)},
		)
		if !testing.expect_value(t, set_err, nil) {
			return
		}
		records := pair_set_pair_value_records(&pair_set)
		testing.expect(t, !computed_array_is_empty(&records))
		for i in 0 ..< records.len {
			want, want_err := computed_array_get(&records, i)
			if !testing.expect_value(t, want_err, nil) {
				return
			}
			found, found_ok := pair_set_find_pair_value_record(&pair_set, pair_value_record_second_glyph(want))
			if !testing.expect(t, found_ok) {
				return
			}
			testing.expect_value(t, pair_value_record_second_glyph(found), pair_value_record_second_glyph(want))
			assert_same_record(t, found.value_record1, want.value_record1)
			assert_same_record(t, found.value_record2, want.value_record2)
			seen += 1
		}
		_, found_ffff := pair_set_find_pair_value_record(&pair_set, font_types.Glyph_Id16(0xFFFF))
		testing.expect(t, !found_ffff)
	}
	testing.expect(t, seen > 0)
}

// Device offsets in a value record resolve against the table containing
// the record, so a located record must carry that table's data.
@(test)
port__tables__gpos__tests__value_record_resolves_devices_against_its_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "valueformattable")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Single_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	record := single_pos_format1_value_record(&table)
	testing.expect(t, record.format & VALUE_FORMAT_ANY_DEVICE_OR_VARIDX != {})
	// the offsets are measured from the start of the table, not the record,
	// which begins six bytes in
	testing.expect(t, int(record.offset) > 0)
	_, x_err, x_some := value_record_x_placement_device(record)
	testing.expect(t, x_some && x_err == nil)
	_, y_err, y_some := value_record_y_advance_device(record)
	testing.expect(t, y_some && y_err == nil)
}

@(test)
port__tables__gpos__tests__single_pos2_records_are_evenly_spaced :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "singleposformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Single_Pos_Format2, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	records := single_pos_format2_value_records(&table)
	stride := value_format_record_byte_len(single_pos_format2_value_format(&table))
	testing.expect(t, records.len > 1)
	first, first_err := computed_array_get(&records, 0)
	if !testing.expect_value(t, first_err, nil) {
		return
	}
	for i in 0 ..< records.len {
		rec, rec_err := computed_array_get(&records, i)
		if !testing.expect_value(t, rec_err, nil) {
			return
		}
		testing.expect_value(t, int(rec.offset), int(first.offset) + i * stride)
		testing.expect_value(t, rec.format, single_pos_format2_value_format(&table))
	}
	_, end_err := computed_array_get(&records, records.len)
	testing.expect(t, end_err != nil)
}

// Value records.

@(test)
port__tables__gpos__value_record__tests__sanity_check_format_const :: proc(t: ^testing.T) {
	testkit.begin(t)
	format := Value_Format{.X_Advance_Device, .Y_Advance_Device, .Y_Placement_Device, .X_Placement_Device}
	testing.expect_value(t, format, VALUE_FORMAT_ANY_DEVICE_OR_VARIDX)
	testing.expect_value(t, value_format_record_byte_len(format), 4 * 2)
}

field_order := [8]Value_Format {
	{.X_Placement},
	{.Y_Placement},
	{.X_Advance},
	{.Y_Advance},
	{.X_Placement_Device},
	{.Y_Placement_Device},
	{.X_Advance_Device},
	{.Y_Advance_Device},
}

Field_Position :: struct {
	field:  Value_Format,
	offset: int,
}

// Walks the fields in order, the way the spec describes the layout, and
// returns the position of each present field. This is the straightforward
// reading of the format that `Value_Record` replaces with a popcount.
reference_field_positions :: proc(format: Value_Format) -> []Field_Position {
	pos := 0
	out := make([dynamic]Field_Position, context.temp_allocator)
	for field in field_order {
		if field <= format {
			append(&out, Field_Position{field, pos})
			pos += 2
		}
	}
	return out[:]
}

// A value record locates its fields with a popcount over the format bits.
// That must agree with walking the fields in order, for every combination
// of bits.
@(test)
port__tables__gpos__value_record__tests__field_offsets_match_sequential_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	// pad the front so we exercise a non-zero record offset
	PAD :: 6
	padded: [PAD + 16]u8
	// give every field slot a distinct, recognizable value
	for i in 0 ..< 8 {
		v := u16(0x1100 + i)
		padded[PAD + 2 * i] = u8(v >> 8)
		padded[PAD + 2 * i + 1] = u8(v)
	}
	data := Font_Data{padded[:]}

	for bits in 0 ..= int(max(u8)) {
		format := transmute(Value_Format)u16(bits)
		record := value_record_make(data, PAD, format)

		testing.expect_value(t, record.format, format)
		testing.expect_value(t, value_record_byte_len(record), value_format_record_byte_len(format))

		expected := reference_field_positions(format)
		testing.expectf(t, len(expected) * 2 == value_record_byte_len(record), "%v", format)

		for entry in expected {
			field, offset := entry.field, entry.offset
			// the value planted at that position in the record
			want := 0x1100 + u16(offset / 2)
			got: Maybe(u16)
			if field == {.X_Placement} {
				if v, ok := value_record_x_placement(record); ok {got = u16(v)}
			} else if field == {.Y_Placement} {
				if v, ok := value_record_y_placement(record); ok {got = u16(v)}
			} else if field == {.X_Advance} {
				if v, ok := value_record_x_advance(record); ok {got = u16(v)}
			} else if field == {.Y_Advance} {
				if v, ok := value_record_y_advance(record); ok {got = u16(v)}
			} else {
				if off, ok := value_record_device_offset(record, field); ok {
					got = u16(u32(off.offset))
				}
			}
			g, present := got.?
			testing.expectf(t, present && g == want, "%v %v at %d", format, field, offset)
		}

		// absent fields must report absent, not read a neighbour
		for field in field_order[:4] {
			if !(field <= format) {
				present: bool
				if field == {.X_Placement} {
					_, present = value_record_x_placement(record)
				} else if field == {.Y_Placement} {
					_, present = value_record_y_placement(record)
				} else if field == {.X_Advance} {
					_, present = value_record_x_advance(record)
				} else {
					_, present = value_record_y_advance(record)
				}
				testing.expectf(t, !present, "%v %v", format, field)
			}
		}
		for field in field_order[4:] {
			if !(field <= format) {
				_, present := value_record_device_offset(record, field)
				testing.expectf(t, !present, "%v %v", format, field)
			}
		}
	}
}

// Reads past the end of the data must fail cleanly rather than panic or
// read a neighbouring field.
@(test)
port__tables__gpos__value_record__tests__lazy_fields_out_of_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	format := Value_Format{.X_Placement, .Y_Advance}
	// only enough room for the first of the two fields
	raw := [?]u8{0, 1, 0, 2}
	lazy := value_record_make(Font_Data{raw[:]}, 2, format)
	expect_some(t, value_record_x_placement(lazy), 2)
	expect_none(t, value_record_y_advance(lazy))

	// the largest offset there is
	huge := value_record_make(Font_Data{raw[:]}, max(int), format)
	expect_none(t, value_record_x_placement(huge))
}

// The spec's examples of GPOS subtables.

@(test)
port__tables__gpos__spec_tests__singleposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-2-singleposformat1-subtable
	raw, read_ok := read_spec(t, "singleposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Single_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, single_pos_format1_value_format(&table), Value_Format{.Y_Placement})
	expect_some(t, value_record_y_placement(single_pos_format1_value_record(&table)), -80)
	coverage, coverage_err := single_pos_format1_coverage(&table)
	if !testing.expect_value(t, coverage_err, nil) {
		return
	}
	count := 0
	it := coverage_table_iter(&coverage)
	for _ in coverage_table_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 10)
}

@(test)
port__tables__gpos__spec_tests__singleposformat2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-3-singleposformat2-subtable
	raw, read_ok := read_spec(t, "singleposformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Single_Pos_Format2, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, single_pos_format2_value_format(&table), Value_Format{.X_Placement, .X_Advance})
	testing.expect_value(t, single_pos_format2_value_count(&table), 3)
	records := single_pos_format2_value_records(&table)
	r0, r0_err := computed_array_get(&records, 0)
	testing.expect_value(t, r0_err, nil)
	expect_some(t, value_record_x_placement(r0), 50)
	r1, r1_err := computed_array_get(&records, 1)
	testing.expect_value(t, r1_err, nil)
	expect_some(t, value_record_x_advance(r1), 25)
	r2, r2_err := computed_array_get(&records, 2)
	testing.expect_value(t, r2_err, nil)
	expect_some(t, value_record_x_placement(r2), 10)

	_, r3_err := computed_array_get(&records, 3)
	testing.expect(t, r3_err != nil)
}

@(test)
port__tables__gpos__spec_tests__pairposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-4-pairposformat1-subtable
	raw, read_ok := read_spec(t, "pairposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Pair_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, pair_pos_format1_value_format1(&table), Value_Format{.X_Advance})
	testing.expect_value(t, pair_pos_format1_value_format2(&table), Value_Format{.X_Placement})
	testing.expect_value(t, pair_pos_format1_pair_set_count(&table), 2)

	sets := pair_pos_format1_pair_sets(&table)
	set1, set1_err := array_of_offsets_get(&sets, 0)
	if !testing.expect_value(t, set1_err, nil) {
		return
	}
	set2, set2_err := array_of_offsets_get(&sets, 1)
	if !testing.expect_value(t, set2_err, nil) {
		return
	}
	records1 := pair_set_pair_value_records(&set1)
	records2 := pair_set_pair_value_records(&set2)
	testing.expect_value(t, iter_count(&records1), 1)
	testing.expect_value(t, iter_count(&records2), 1)

	rec1, rec1_err := computed_array_get(&records1, 0)
	if !testing.expect_value(t, rec1_err, nil) {
		return
	}
	rec2, rec2_err := computed_array_get(&records2, 0)
	if !testing.expect_value(t, rec2_err, nil) {
		return
	}

	testing.expect_value(t, pair_value_record_second_glyph(rec1), font_types.Glyph_Id16(0x59))
	expect_some(t, value_record_x_advance(rec1.value_record1), -30)
	expect_none(t, value_record_x_placement(rec1.value_record1))
	expect_some(t, value_record_x_placement(rec1.value_record2), -20)

	testing.expect_value(t, pair_value_record_second_glyph(rec2), font_types.Glyph_Id16(0x59))
	expect_some(t, value_record_x_advance(rec2.value_record1), -40)
	expect_some(t, value_record_x_placement(rec2.value_record2), -25)
}

// How many items `array` has, read or not.
iter_count :: proc(array: ^Computed_Array($T, $A)) -> int {
	n := 0
	it := computed_array_iter(array)
	for _, _ in computed_array_iter_next(&it) {
		n += 1
	}
	return n
}

@(test)
port__tables__gpos__spec_tests__pairposformat2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-5-pairposformat2-subtable
	raw, read_ok := read_spec(t, "pairposformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Pair_Pos_Format2, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, value_format_record_byte_len(pair_pos_format2_value_format1(&table)), 2)
	testing.expect_value(t, value_format_record_byte_len(pair_pos_format2_value_format2(&table)), 0)
	testing.expect_value(t, pair_pos_format2_class1_count(&table), 2)
	class1_records := pair_pos_format2_class1_records(&table)
	testing.expect_value(t, iter_count(&class1_records), 2)

	class2, class2_err := pair_pos_format2_class_def2(&table)
	if !testing.expect_value(t, class2_err, nil) {
		return
	}
	switch &cls in class2 {
	case Class_Def_Format2:
		testing.expect_value(
			t,
			font_types.big_endian_get(class_def_format2_class_range_records(&cls)[0].start_glyph_id),
			font_types.Glyph_Id16(0x6A),
		)
	case Class_Def_Format1, Class_Def_Format3, Class_Def_Format4:
		testing.fail_now(t, "expected format2")
	}
}

@(test)
port__tables__gpos__spec_tests__cursiveposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-6-cursiveposformat1-subtable
	raw, read_ok := read_spec(t, "cursiveposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Cursive_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, cursive_pos_format1_entry_exit_count(&table), 2)
	testing.expect_value(t, len(cursive_pos_format1_entry_exit_record(&table)), 2)

	record2 := cursive_pos_format1_entry_exit_record(&table)[1]
	entry2, entry2_err, entry2_some := nullable_resolve(
		entry_exit_record_entry_anchor_offset(record2),
		Anchor_Format1,
		cursive_pos_format1_offset_data(&table),
	)
	if !testing.expect(t, entry2_some) || !testing.expect_value(t, entry2_err, nil) {
		return
	}
	testing.expect_value(t, anchor_format1_x_coordinate(&entry2), 1500)
	testing.expect_value(t, anchor_format1_y_coordinate(&entry2), 44)
}

@(test)
port__tables__gpos__spec_tests__contextualposformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-10-contextual-positioning-format-1
	raw, read_ok := read_spec(t, "contextualposformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	_, err := font_read_read(Sequence_Context_Format1, Font_Data{raw})
	testing.expect_value(t, err, nil)
}

@(test)
port__tables__gpos__spec_tests__contextualposformat2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-11-contextual-positioning-format-1
	raw, read_ok := read_spec(t, "contextualposformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	_, err := font_read_read(Sequence_Context_Format2, Font_Data{raw})
	testing.expect_value(t, err, nil)
}

@(test)
port__tables__gpos__spec_tests__contextualposformat3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-12-contextual-positioning-format-3
	raw, read_ok := read_spec(t, "contextualposformat3")
	if !read_ok {
		return
	}
	defer delete(raw)
	_, err := font_read_read(Sequence_Context_Format3, Font_Data{raw})
	testing.expect_value(t, err, nil)
}

//FIXME: we don't have a way to instantiate individual records right now?
@(test)
port__tables__gpos__spec_tests__sequencelookuprecord :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-13-sequencelookuprecord
	raw, read_ok := read_spec(t, "sequencelookuprecord")
	if !read_ok {
		return
	}
	defer delete(raw)
	record, err := font_data_read_ref_at(Font_Data{raw}, Sequence_Lookup_Record, 0)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, sequence_lookup_record_sequence_index(record^), 1)
	testing.expect_value(t, sequence_lookup_record_lookup_list_index(record^), 1)
}

@(test)
port__tables__gpos__spec_tests__valueformattable :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-14-valueformat-table-and-valuerecord
	raw, read_ok := read_spec(t, "valueformattable")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Single_Pos_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(
		t,
		single_pos_format1_value_format(&table),
		Value_Format{.X_Placement, .Y_Advance, .X_Placement_Device, .Y_Advance_Device},
	)
	record := single_pos_format1_value_record(&table)
	expect_some(t, value_record_y_advance(record), 210)
	dev, dev_err, dev_some := value_record_y_advance_device(record)
	if !testing.expect(t, dev_some) || !testing.expect_value(t, dev_err, nil) {
		return
	}
	device, is_device := dev.(Device)
	if !is_device {
		testing.fail_now(t, "not a device")
	}

	testing.expect_value(t, device_start_size(&device), 11)
	testing.expect_value(t, device_end_size(&device), 15)
	testing.expect_value(t, device_delta_format(&device), Delta_Format.Local2_Bit_Deltas)
	expect_deltas(t, device_delta_value(&device), {0x5540})
}

expect_deltas :: proc(t: ^testing.T, got: []font_types.Big_Endian(u16), want: []u16, loc := #caller_location) {
	if !testing.expect_value(t, len(got), len(want), loc = loc) {
		return
	}
	for v, i in got {
		testing.expect_value(t, font_types.big_endian_get(v), want[i], loc = loc)
	}
}

@(test)
port__tables__gpos__spec_tests__anchorformat1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-15-anchorformat1-table
	raw, read_ok := read_spec(t, "anchorformat1")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Anchor_Format1, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, anchor_format1_x_coordinate(&table), 189)
	testing.expect_value(t, anchor_format1_y_coordinate(&table), -103)
}

@(test)
port__tables__gpos__spec_tests__anchorformat2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-16-anchorformat2-table
	raw, read_ok := read_spec(t, "anchorformat2")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Anchor_Format2, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, anchor_format2_x_coordinate(&table), 322)
	testing.expect_value(t, anchor_format2_anchor_point(&table), 13)
}

@(test)
port__tables__gpos__spec_tests__anchorformat3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/gpos#example-17-anchorformat3-table
	raw, read_ok := read_spec(t, "anchorformat3")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Anchor_Format3, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, anchor_format3_x_coordinate(&table), 279)
	testing.expect_value(t, anchor_format3_y_coordinate(&table), 1301)

	x_dev, x_err, x_some := anchor_format3_x_device(&table)
	if !testing.expect(t, x_some) || !testing.expect_value(t, x_err, nil) {
		return
	}
	y_dev, y_err, y_some := anchor_format3_y_device(&table)
	if !testing.expect(t, y_some) || !testing.expect_value(t, y_err, nil) {
		return
	}

	x_device, x_is_device := x_dev.(Device)
	y_device, y_is_device := y_dev.(Device)
	if !x_is_device || !y_is_device {
		testing.fail_now(t, "missing device tables")
	}

	testing.expect_value(t, device_delta_format(&x_device), Delta_Format.Local4_Bit_Deltas)
	expect_deltas(t, device_delta_value(&x_device), {0x1111, 0x2200})

	testing.expect_value(t, device_delta_format(&y_device), Delta_Format.Local4_Bit_Deltas)
	expect_deltas(t, device_delta_value(&y_device), {0x1111, 0x2200})
}

// The spec's examples of GDEF subtables.

@(test)
port__tables__gdef__tests__gdef_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "gdef-header")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Gdef, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, gdef_version(&table), font_types.MAJOR_MINOR_VERSION_1_0)
	testing.expect(t, font_types.nullable_equal_u32(gdef_mark_attach_class_def_offset(&table), 0x5a))
}

@(test)
port__tables__gdef__tests__glyph_class_def_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "glyphclassdef")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Class_Def_Format2, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, class_def_format2_class_range_count(&table), 4)
	last_record := class_def_format2_class_range_records(&table)[3]
	testing.expect_value(t, class_range_record_start_glyph_id(last_record), font_types.Glyph_Id16(0x18f))
	testing.expect_value(t, class_range_record_end_glyph_id(last_record), font_types.Glyph_Id16(0x18f))
}

@(test)
port__tables__gdef__tests__attach_list_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "attachlist")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Attach_List, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, attach_list_glyph_count(&table), 2)
	testing.expect_value(t, len(attach_list_attach_point_offsets(&table)), 2)
	points := attach_list_attach_points(&table)
	attach_point, point_err := array_of_offsets_get(&points, 1)
	if !testing.expect_value(t, point_err, nil) {
		return
	}
	testing.expect_value(t, font_types.big_endian_get(attach_point_point_indices(&attach_point)[0]), 14)
	testing.expect_value(t, font_types.big_endian_get(attach_point_point_indices(&attach_point)[1]), 23)
}

@(test)
port__tables__gdef__tests__lig_caret_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "ligcaretlist")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Lig_Caret_List, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	glyphs := lig_caret_list_lig_glyphs(&table)
	glyph1, glyph1_err := array_of_offsets_get(&glyphs, 0)
	if !testing.expect_value(t, glyph1_err, nil) {
		return
	}
	glyph2, glyph2_err := array_of_offsets_get(&glyphs, 1)
	if !testing.expect_value(t, glyph2_err, nil) {
		return
	}
	testing.expect_value(t, len(lig_glyph_caret_value_offsets(&glyph1)), 1)
	testing.expect_value(t, len(lig_glyph_caret_value_offsets(&glyph2)), 2)
	g1c0, g1c0_err := offset_resolve(
		font_types.big_endian_get(lig_glyph_caret_value_offsets(&glyph1)[0]),
		Caret_Value_Format1,
		lig_glyph_offset_data(&glyph1),
	)
	if !testing.expect_value(t, g1c0_err, nil) {
		return
	}
	testing.expect_value(t, caret_value_format1_coordinate(&g1c0), 603)

	g2c1, g2c1_err := offset_resolve(
		font_types.big_endian_get(lig_glyph_caret_value_offsets(&glyph2)[1]),
		Caret_Value_Format1,
		lig_glyph_offset_data(&glyph2),
	)
	if !testing.expect_value(t, g2c1_err, nil) {
		return
	}
	testing.expect_value(t, caret_value_format1_coordinate(&g2c1), 1206)
}

@(test)
port__tables__gdef__tests__caretvalueformat3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw, read_ok := read_spec(t, "caretvalueformat3")
	if !read_ok {
		return
	}
	defer delete(raw)
	table, err := font_read_read(Caret_Value_Format3, Font_Data{raw})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, caret_value_format3_coordinate(&table), 1206)
	dev, dev_err := caret_value_format3_device(&table)
	if !testing.expect_value(t, dev_err, nil) {
		return
	}
	device, is_device := dev.(Device)
	if !is_device {
		testing.fail_now(t, "not a device table")
	}
	testing.expect_value(t, device_start_size(&device), 12)
	testing.expect_value(t, device_end_size(&device), 17)
	testing.expect_value(t, device_delta_format(&device), Delta_Format.Local4_Bit_Deltas)
	expect_deltas(t, device_delta_value(&device), {0x1111, 0x2200})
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

opt_off16 :: proc(n: font_types.Nullable(font_types.Offset16), ok: bool) -> string {
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d", u32(n.offset))
}

opt_off32 :: proc(n: font_types.Nullable(font_types.Offset32), ok: bool) -> string {
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d", u32(n.offset))
}

opt_i16 :: proc(v: i16, ok: bool) -> string {
	if !ok {
		return "-"
	}
	return fmt.tprintf("%d", v)
}

// The context value records are read in: the GDEF item variation store and
// the locations a VariationIndex is evaluated at.
Ctx :: struct {
	ivs:     Item_Variation_Store,
	has_ivs: bool,
	coords:  [3][]font_types.F2_Dot14,
}

ctx_make :: proc(ivs: Item_Variation_Store, has_ivs: bool) -> Ctx {
	ctx := Ctx {
		ivs     = ivs,
		has_ivs = has_ivs,
	}
	axis_count := 0
	if has_ivs {
		if list, err := item_variation_store_variation_region_list(&ctx.ivs); err == nil {
			axis_count = int(variation_region_list_axis_count(&list))
		}
	}
	for v, i in ([3]i16{-0x4000, 0x2000, 0x4000}) {
		coords := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		for &c in coords {
			c = font_types.F2_Dot14(v)
		}
		ctx.coords[i] = coords
	}
	return ctx
}

dev_text :: proc(ctx: ^Ctx, value: Device_Or_Variation_Index, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "-"
	}
	if err != nil {
		return fmt.tprintf("err(%s)", error_text(err))
	}
	value := value
	switch &v in value {
	case Device:
		raw, _ := font_data_read_at(device_offset_data(&v), u16, 4)
		return fmt.tprintf(
			"dev(%d,%d,%d,%d,%d)",
			device_start_size(&v),
			device_end_size(&v),
			raw,
			len(device_delta_value(&v)),
			device_delta_for_ppem(&v, 24),
		)
	case Variation_Index:
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(
			&b,
			"var(%d,%d",
			variation_index_delta_set_outer_index(&v),
			variation_index_delta_set_inner_index(&v),
		)
		if ctx.has_ivs {
			index := Delta_Set_Index {
				outer = variation_index_delta_set_outer_index(&v),
				inner = variation_index_delta_set_inner_index(&v),
			}
			for coords in ctx.coords {
				if delta, known := item_variation_store_compute_delta(&ctx.ivs, index, coords); known {
					fmt.sbprintf(&b, ",%d", i64(delta))
				} else {
					strings.write_string(&b, ",none")
				}
			}
		}
		strings.write_byte(&b, ')')
		return strings.to_string(b)
	}
	return ""
}

// The four device fields of a value record.
vr_devs :: proc(ctx: ^Ctx, r: Value_Record) -> [4]string {
	out: [4]string
	{
		v, err, ok := value_record_x_placement_device(r)
		out[0] = dev_text(ctx, v, err, ok)
	}
	{
		v, err, ok := value_record_y_placement_device(r)
		out[1] = dev_text(ctx, v, err, ok)
	}
	{
		v, err, ok := value_record_x_advance_device(r)
		out[2] = dev_text(ctx, v, err, ok)
	}
	{
		v, err, ok := value_record_y_advance_device(r)
		out[3] = dev_text(ctx, v, err, ok)
	}
	return out
}

vr_text :: proc(ctx: ^Ctx, r: Value_Record) -> string {
	devs := vr_devs(ctx, r)
	bytes_text := "none"
	if b, ok := value_record_bytes(r); ok {
		bytes_text = fmt.tprintf("%d", len(b))
	}
	return fmt.tprintf(
		"%d@%d %s %s %s %s %s %s %s %s bytes %s",
		transmute(u16)r.format,
		int(r.offset),
		opt_i16(value_record_x_placement(r)),
		opt_i16(value_record_y_placement(r)),
		opt_i16(value_record_x_advance(r)),
		opt_i16(value_record_y_advance(r)),
		devs[0],
		devs[1],
		devs[2],
		devs[3],
		bytes_text,
	)
}

// A value record's values only, for the cells of a class matrix.
vr_short :: proc(ctx: ^Ctx, r: Value_Record) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b,
		"%s,%s,%s,%s",
		opt_i16(value_record_x_placement(r)),
		opt_i16(value_record_y_placement(r)),
		opt_i16(value_record_x_advance(r)),
		opt_i16(value_record_y_advance(r)),
	)
	if r.format & VALUE_FORMAT_ANY_DEVICE_OR_VARIDX != {} {
		devs := vr_devs(ctx, r)
		fmt.sbprintf(&b, ";%s;%s;%s;%s", devs[0], devs[1], devs[2], devs[3])
	}
	return strings.to_string(b)
}

anchor_text :: proc(ctx: ^Ctx, a: Anchor_Table, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	a := a
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b,
		"a%d %d %d min %s",
		anchor_table_anchor_format(&a),
		anchor_table_x_coordinate(&a),
		anchor_table_y_coordinate(&a),
		rg(anchor_table_min_byte_range(&a)),
	)
	if f, ok := &a.(Anchor_Format2); ok {
		fmt.sbprintf(&b, " point %d", anchor_format2_anchor_point(f))
	}
	x, x_err, x_some := anchor_table_x_device(&a)
	y, y_err, y_some := anchor_table_y_device(&a)
	fmt.sbprintf(&b, " xdev %s ydev %s", dev_text(ctx, x, x_err, x_some), dev_text(ctx, y, y_err, y_some))
	return strings.to_string(b)
}

opt_anchor_text :: proc(ctx: ^Ctx, a: Anchor_Table, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "null"
	}
	return anchor_text(ctx, a, err)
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

class_text :: proc(c_: Class_Def, err: Read_Error) -> string {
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

opt_class_text :: proc(c_: Class_Def, err: Read_Error, ok: bool) -> string {
	if !ok {
		return "null"
	}
	return class_text(c_, err)
}

get_text :: proc(err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return "ok"
}

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

// Single positioning.

dump_value_records :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	records: Computed_Array(Value_Record, Value_Format),
) {
	records := records
	golden_line(d, "%s records len %d empty %v", label, records.len, computed_array_is_empty(&records))
	it := computed_array_iter(&records)
	i := 0
	for r, err in computed_array_iter_next(&it) {
		if err == nil {
			golden_line(d, "%s r%d %s", label, i, vr_text(ctx, r))
		} else {
			golden_line(d, "%s r%d error %s", label, i, error_text(err))
		}
		i += 1
	}
	_, end_err := computed_array_get(&records, records.len)
	golden_line(d, "%s records get_end %s", label, get_text(end_err))
}

dump_single_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Single_Pos_Format1) {
	golden_line(
		d,
		"%s f1 coverage_offset %d ranges %s %s %s %s",
		label,
		u32(single_pos_format1_coverage_offset(t)),
		rg(single_pos_format1_pos_format_byte_range(t)),
		rg(single_pos_format1_coverage_offset_byte_range(t)),
		rg(single_pos_format1_value_format_byte_range(t)),
		rg(single_pos_format1_value_record_byte_range(t)),
	)
	golden_line(d, "%s record %s", label, vr_text(ctx, single_pos_format1_value_record(t)))
}

dump_single_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Single_Pos_Format2) {
	golden_line(
		d,
		"%s f2 coverage_offset %d value_count %d ranges %s %s %s %s %s",
		label,
		u32(single_pos_format2_coverage_offset(t)),
		single_pos_format2_value_count(t),
		rg(single_pos_format2_pos_format_byte_range(t)),
		rg(single_pos_format2_coverage_offset_byte_range(t)),
		rg(single_pos_format2_value_format_byte_range(t)),
		rg(single_pos_format2_value_count_byte_range(t)),
		rg(single_pos_format2_value_records_byte_range(t)),
	)
	dump_value_records(d, ctx, label, single_pos_format2_value_records(t))
}

dump_single_f3 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Single_Pos_Format3) {
	golden_line(
		d,
		"%s f3 coverage_offset %d ranges %s %s %s %s",
		label,
		u32(single_pos_format3_coverage_offset(t)),
		rg(single_pos_format3_pos_format_byte_range(t)),
		rg(single_pos_format3_coverage_offset_byte_range(t)),
		rg(single_pos_format3_value_format_byte_range(t)),
		rg(single_pos_format3_value_record_byte_range(t)),
	)
	golden_line(d, "%s record %s", label, vr_text(ctx, single_pos_format3_value_record(t)))
}

dump_single_f4 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Single_Pos_Format4) {
	golden_line(
		d,
		"%s f4 coverage_offset %d value_count %d ranges %s %s %s %s %s",
		label,
		u32(single_pos_format4_coverage_offset(t)),
		font_types.uint24_to_u32(single_pos_format4_value_count(t)),
		rg(single_pos_format4_pos_format_byte_range(t)),
		rg(single_pos_format4_coverage_offset_byte_range(t)),
		rg(single_pos_format4_value_format_byte_range(t)),
		rg(single_pos_format4_value_count_byte_range(t)),
		rg(single_pos_format4_value_records_byte_range(t)),
	)
	dump_value_records(d, ctx, label, single_pos_format4_value_records(t))
}

dump_single :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Single_Pos) {
	golden_line(
		d,
		"%s single format %d vf %d data %d min %s bytes %d",
		label,
		single_pos_pos_format(t),
		transmute(u16)single_pos_value_format(t),
		len(single_pos_offset_data(t).bytes),
		rg(single_pos_min_byte_range(t)),
		len(single_pos_min_table_bytes(t)),
	)
	coverage: Coverage_Table
	coverage_err: Read_Error
	switch &t in t {
	case Single_Pos_Format1:
		coverage, coverage_err = single_pos_format1_coverage(&t)
	case Single_Pos_Format2:
		coverage, coverage_err = single_pos_format2_coverage(&t)
	case Single_Pos_Format3:
		coverage, coverage_err = single_pos_format3_coverage(&t)
	case Single_Pos_Format4:
		coverage, coverage_err = single_pos_format4_coverage(&t)
	}
	golden_line(d, "%s coverage %s", label, cov_text(coverage, coverage_err))
	switch &t in t {
	case Single_Pos_Format1:
		dump_single_f1(d, ctx, label, &t)
	case Single_Pos_Format2:
		dump_single_f2(d, ctx, label, &t)
	case Single_Pos_Format3:
		dump_single_f3(d, ctx, label, &t)
	case Single_Pos_Format4:
		dump_single_f4(d, ctx, label, &t)
	}
}

// Pair positioning.

dump_pair_set :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, s: ^Pair_Set) {
	records := pair_set_pair_value_records(s)
	golden_line(
		d,
		"%s count %d min %s bytes %d records %d range %s",
		label,
		pair_set_pair_value_count(s),
		rg(pair_set_min_byte_range(s)),
		len(pair_set_min_table_bytes(s)),
		records.len,
		rg(pair_set_pair_value_records_byte_range(s)),
	)
	found := 0
	it := computed_array_iter(&records)
	i := 0
	for r, err in computed_array_iter_next(&it) {
		if err == nil {
			golden_line(
				d,
				"%s r%d %d %s | %s",
				label,
				i,
				u32(pair_value_record_second_glyph(r)),
				vr_text(ctx, r.value_record1),
				vr_text(ctx, r.value_record2),
			)
			if f, f_ok := pair_set_find_pair_value_record(s, pair_value_record_second_glyph(r)); f_ok {
				if pair_value_record_second_glyph(f) == pair_value_record_second_glyph(r) {
					found += 1
				}
			}
		} else {
			golden_line(d, "%s r%d error %s", label, i, error_text(err))
		}
		i += 1
	}
	ffff := "none"
	if f, f_ok := pair_set_find_pair_value_record(s, font_types.Glyph_Id16(0xFFFF)); f_ok {
		ffff = fmt.tprintf("%d", u32(pair_value_record_second_glyph(f)))
	}
	golden_line(d, "%s find_all %d find_ffff %s", label, found, ffff)
}

dump_pair_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Pair_Pos_Format1) {
	golden_line(
		d,
		"%s f1 coverage_offset %d pair_set_count %d ranges %s %s %s %s %s %s",
		label,
		u32(pair_pos_format1_coverage_offset(t)),
		pair_pos_format1_pair_set_count(t),
		rg(pair_pos_format1_pos_format_byte_range(t)),
		rg(pair_pos_format1_coverage_offset_byte_range(t)),
		rg(pair_pos_format1_value_format1_byte_range(t)),
		rg(pair_pos_format1_value_format2_byte_range(t)),
		rg(pair_pos_format1_pair_set_count_byte_range(t)),
		rg(pair_pos_format1_pair_set_offsets_byte_range(t)),
	)
	sets := pair_pos_format1_pair_sets(t)
	it := array_of_offsets_iter(&sets)
	k := 0
	for {
		s, err, ok := array_of_offsets_iter_next(&it)
		if !ok {
			break
		}
		if err == nil {
			dump_pair_set(d, ctx, fmt.tprintf("%s set %d", label, k), &s)
		} else {
			golden_line(d, "%s set %d error %s", label, k, error_text(err))
		}
		k += 1
	}
	n := array_of_offsets_len(&sets)
	_, end_err := array_of_offsets_get(&sets, n)
	golden_line(d, "%s sets len %d get_end %s", label, n, get_text(end_err))
}

dump_pair_f3 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Pair_Pos_Format3) {
	golden_line(
		d,
		"%s f3 coverage_offset %d pair_set_count %d ranges %s %s %s %s %s %s",
		label,
		u32(pair_pos_format3_coverage_offset(t)),
		font_types.uint24_to_u32(pair_pos_format3_pair_set_count(t)),
		rg(pair_pos_format3_pos_format_byte_range(t)),
		rg(pair_pos_format3_coverage_offset_byte_range(t)),
		rg(pair_pos_format3_value_format1_byte_range(t)),
		rg(pair_pos_format3_value_format2_byte_range(t)),
		rg(pair_pos_format3_pair_set_count_byte_range(t)),
		rg(pair_pos_format3_pair_set_offsets_byte_range(t)),
	)
	sets := pair_pos_format3_pair_sets(t)
	it := array_of_offsets_iter(&sets)
	k := 0
	for {
		s, err, ok := array_of_offsets_iter_next(&it)
		if !ok {
			break
		}
		defer k += 1
		if err != nil {
			golden_line(d, "%s set %d error %s", label, k, error_text(err))
			continue
		}
		records := pair_set2_pair_value_records(&s)
		golden_line(
			d,
			"%s set %d count %d min %s bytes %d records %d range %s",
			label,
			k,
			font_types.uint24_to_u32(pair_set2_pair_value_count(&s)),
			rg(pair_set2_min_byte_range(&s)),
			len(pair_set2_min_table_bytes(&s)),
			records.len,
			rg(pair_set2_pair_value_records_byte_range(&s)),
		)
		rit := computed_array_iter(&records)
		i := 0
		for r, r_err in computed_array_iter_next(&rit) {
			if r_err == nil {
				golden_line(
					d,
					"%s set %d r%d %d %s | %s",
					label,
					k,
					i,
					font_types.glyph_id24_to_u32(pair_value_record2_second_glyph(r)),
					vr_text(ctx, r.value_record1),
					vr_text(ctx, r.value_record2),
				)
			} else {
				golden_line(d, "%s set %d r%d error %s", label, k, i, error_text(r_err))
			}
			i += 1
		}
	}
	n := array_of_offsets_len(&sets)
	_, end_err := array_of_offsets_get(&sets, n)
	golden_line(d, "%s sets len %d get_end %s", label, n, get_text(end_err))
}

// A record of all-zero bytes.
is_zero_record :: proc(r: Value_Record) -> bool {
	for x in value_record_bytes(r) or_return {
		if x != 0 {
			return false
		}
	}
	return true
}

// The class matrix: each row's cells whose records are not all zero, then
// the count of cells whose `class_value_records` record differs.
dump_class_rows :: proc(
	d: ^Golden_Dump,
	ctx: ^Ctx,
	label: string,
	rows: Computed_Array(Class1_Record, Class1_Record_Args),
	hoisted: Class_Value_Records,
) {
	rows := rows
	golden_line(d, "%s rows len %d", label, rows.len)
	mismatches := 0
	it := computed_array_iter(&rows)
	i := 0
	for row, row_err in computed_array_iter_next(&it) {
		defer i += 1
		if row_err != nil {
			golden_line(d, "%s row %d error %s", label, i, error_text(row_err))
			continue
		}
		cells := row.class2_records
		line := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&line, "%s row %d cells %d", label, i, cells.len)
		cit := computed_array_iter(&cells)
		j := 0
		for cell, cell_err in computed_array_iter_next(&cit) {
			defer j += 1
			if cell_err != nil {
				fmt.sbprintf(&line, " %d:error %s", j, error_text(cell_err))
				continue
			}
			vr1 := cell.value_record1
			vr2 := cell.value_record2
			if !(is_zero_record(vr1) && is_zero_record(vr2)) {
				fmt.sbprintf(&line, " %d:%s/%s", j, vr_short(ctx, vr1), vr_short(ctx, vr2))
			}
			pair, found := class_value_records_get(hoisted, u16(i), u16(j))
			if !(found && value_record_equal(pair[0], vr1) && value_record_equal(pair[1], vr2)) {
				mismatches += 1
			}
		}
		golden_line(d, "%s", strings.to_string(line))
	}
	_, oob1 := class_value_records_get(hoisted, hoisted.class1_count, 0)
	_, oob2 := class_value_records_get(hoisted, 0, hoisted.class2_count)
	golden_line(
		d,
		"%s hoisted class1_count %d class2_count %d mismatches %d oob %v %v",
		label,
		hoisted.class1_count,
		hoisted.class2_count,
		mismatches,
		!oob1,
		!oob2,
	)
}

refs_text :: proc(refs: [2]Value_Record, ok: bool) -> string {
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d %d", int(refs[0].offset), int(refs[1].offset))
}

dump_pair_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Pair_Pos_Format2) {
	golden_line(
		d,
		"%s f2 coverage_offset %d class_def1_offset %d class_def2_offset %d class1_count %d class2_count %d ranges %s %s %s %s %s %s %s %s %s",
		label,
		u32(pair_pos_format2_coverage_offset(t)),
		u32(pair_pos_format2_class_def1_offset(t)),
		u32(pair_pos_format2_class_def2_offset(t)),
		pair_pos_format2_class1_count(t),
		pair_pos_format2_class2_count(t),
		rg(pair_pos_format2_pos_format_byte_range(t)),
		rg(pair_pos_format2_coverage_offset_byte_range(t)),
		rg(pair_pos_format2_value_format1_byte_range(t)),
		rg(pair_pos_format2_value_format2_byte_range(t)),
		rg(pair_pos_format2_class_def1_offset_byte_range(t)),
		rg(pair_pos_format2_class_def2_offset_byte_range(t)),
		rg(pair_pos_format2_class1_count_byte_range(t)),
		rg(pair_pos_format2_class2_count_byte_range(t)),
		rg(pair_pos_format2_class1_records_byte_range(t)),
	)
	{
		c, err := pair_pos_format2_class_def1(t)
		golden_line(d, "%s class_def1 %s", label, class_text(c, err))
	}
	{
		c, err := pair_pos_format2_class_def2(t)
		golden_line(d, "%s class_def2 %s", label, class_text(c, err))
	}
	refs, refs_ok := pair_pos_format2_value_record_refs(t, 0, 0)
	golden_line(d, "%s refs00 %s", label, refs_text(refs, refs_ok))
	dump_class_rows(d, ctx, label, pair_pos_format2_class1_records(t), pair_pos_format2_class_value_records(t))
}

dump_pair_f4 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Pair_Pos_Format4) {
	golden_line(
		d,
		"%s f4 coverage_offset %d class_def1_offset %d class_def2_offset %d class1_count %d class2_count %d ranges %s %s %s %s %s %s %s %s %s",
		label,
		u32(pair_pos_format4_coverage_offset(t)),
		u32(pair_pos_format4_class_def1_offset(t)),
		u32(pair_pos_format4_class_def2_offset(t)),
		pair_pos_format4_class1_count(t),
		pair_pos_format4_class2_count(t),
		rg(pair_pos_format4_pos_format_byte_range(t)),
		rg(pair_pos_format4_coverage_offset_byte_range(t)),
		rg(pair_pos_format4_value_format1_byte_range(t)),
		rg(pair_pos_format4_value_format2_byte_range(t)),
		rg(pair_pos_format4_class_def1_offset_byte_range(t)),
		rg(pair_pos_format4_class_def2_offset_byte_range(t)),
		rg(pair_pos_format4_class1_count_byte_range(t)),
		rg(pair_pos_format4_class2_count_byte_range(t)),
		rg(pair_pos_format4_class1_records_byte_range(t)),
	)
	{
		c, err := pair_pos_format4_class_def1(t)
		golden_line(d, "%s class_def1 %s", label, class_text(c, err))
	}
	{
		c, err := pair_pos_format4_class_def2(t)
		golden_line(d, "%s class_def2 %s", label, class_text(c, err))
	}
	refs, refs_ok := pair_pos_format4_value_record_refs(t, 0, 0)
	golden_line(d, "%s refs00 %s", label, refs_text(refs, refs_ok))
	dump_class_rows(d, ctx, label, pair_pos_format4_class1_records(t), pair_pos_format4_class_value_records(t))
}

dump_pair :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Pair_Pos) {
	golden_line(
		d,
		"%s pair format %d vf1 %d vf2 %d data %d min %s bytes %d",
		label,
		pair_pos_pos_format(t),
		transmute(u16)pair_pos_value_format1(t),
		transmute(u16)pair_pos_value_format2(t),
		len(pair_pos_offset_data(t).bytes),
		rg(pair_pos_min_byte_range(t)),
		len(pair_pos_min_table_bytes(t)),
	)
	coverage: Coverage_Table
	coverage_err: Read_Error
	switch &t in t {
	case Pair_Pos_Format1:
		coverage, coverage_err = pair_pos_format1_coverage(&t)
	case Pair_Pos_Format2:
		coverage, coverage_err = pair_pos_format2_coverage(&t)
	case Pair_Pos_Format3:
		coverage, coverage_err = pair_pos_format3_coverage(&t)
	case Pair_Pos_Format4:
		coverage, coverage_err = pair_pos_format4_coverage(&t)
	}
	golden_line(d, "%s coverage %s", label, cov_text(coverage, coverage_err))
	switch &t in t {
	case Pair_Pos_Format1:
		dump_pair_f1(d, ctx, label, &t)
	case Pair_Pos_Format2:
		dump_pair_f2(d, ctx, label, &t)
	case Pair_Pos_Format3:
		dump_pair_f3(d, ctx, label, &t)
	case Pair_Pos_Format4:
		dump_pair_f4(d, ctx, label, &t)
	}
}

// Cursive positioning.

dump_cursive_f1 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Cursive_Pos_Format1) {
	golden_line(
		d,
		"%s f1 coverage_offset %d entry_exit_count %d ranges %s %s %s %s",
		label,
		u32(cursive_pos_format1_coverage_offset(t)),
		cursive_pos_format1_entry_exit_count(t),
		rg(cursive_pos_format1_pos_format_byte_range(t)),
		rg(cursive_pos_format1_coverage_offset_byte_range(t)),
		rg(cursive_pos_format1_entry_exit_count_byte_range(t)),
		rg(cursive_pos_format1_entry_exit_record_byte_range(t)),
	)
	data := cursive_pos_format1_offset_data(t)
	for r, i in cursive_pos_format1_entry_exit_record(t) {
		entry, entry_err, entry_some := entry_exit_record_entry_anchor(r, data)
		exit, exit_err, exit_some := entry_exit_record_exit_anchor(r, data)
		golden_line(
			d,
			"%s e%d %d %d entry %s exit %s",
			label,
			i,
			u32(entry_exit_record_entry_anchor_offset(r).offset),
			u32(entry_exit_record_exit_anchor_offset(r).offset),
			opt_anchor_text(ctx, entry, entry_err, entry_some),
			opt_anchor_text(ctx, exit, exit_err, exit_some),
		)
	}
}

dump_cursive_f2 :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Cursive_Pos_Format2) {
	golden_line(
		d,
		"%s f2 coverage_offset %d entry_exit_count %d ranges %s %s %s %s",
		label,
		u32(cursive_pos_format2_coverage_offset(t)),
		font_types.uint24_to_u32(cursive_pos_format2_entry_exit_count(t)),
		rg(cursive_pos_format2_pos_format_byte_range(t)),
		rg(cursive_pos_format2_coverage_offset_byte_range(t)),
		rg(cursive_pos_format2_entry_exit_count_byte_range(t)),
		rg(cursive_pos_format2_entry_exit_record_byte_range(t)),
	)
	data := cursive_pos_format2_offset_data(t)
	for r, i in cursive_pos_format2_entry_exit_record(t) {
		entry, entry_err, entry_some := entry_exit_record2_entry_anchor(r, data)
		exit, exit_err, exit_some := entry_exit_record2_exit_anchor(r, data)
		golden_line(
			d,
			"%s e%d %d %d entry %s exit %s",
			label,
			i,
			font_types.offset24_to_u32(entry_exit_record2_entry_anchor_offset(r).offset),
			font_types.offset24_to_u32(entry_exit_record2_exit_anchor_offset(r).offset),
			opt_anchor_text(ctx, entry, entry_err, entry_some),
			opt_anchor_text(ctx, exit, exit_err, exit_some),
		)
	}
}

dump_cursive :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, t: ^Cursive_Pos) {
	golden_line(
		d,
		"%s cursive format %d data %d min %s bytes %d",
		label,
		cursive_pos_pos_format(t),
		len(cursive_pos_offset_data(t).bytes),
		rg(cursive_pos_min_byte_range(t)),
		len(cursive_pos_min_table_bytes(t)),
	)
	coverage: Coverage_Table
	coverage_err: Read_Error
	switch &t in t {
	case Cursive_Pos_Format1:
		coverage, coverage_err = cursive_pos_format1_coverage(&t)
	case Cursive_Pos_Format2:
		coverage, coverage_err = cursive_pos_format2_coverage(&t)
	}
	golden_line(d, "%s coverage %s", label, cov_text(coverage, coverage_err))
	switch &t in t {
	case Cursive_Pos_Format1:
		dump_cursive_f1(d, ctx, label, &t)
	case Cursive_Pos_Format2:
		dump_cursive_f2(d, ctx, label, &t)
	}
}

// Lookups.

// Dumps the subtable of lookup type `kind` in `data`.
dump_subtable :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, kind: u16, data: Font_Data) {
	switch kind {
	case 1:
		t, err := font_read_read(Single_Pos, data)
		if err == nil {
			dump_single(d, ctx, label, &t)
		} else {
			golden_line(d, "%s error %s", label, error_text(err))
		}
	case 2:
		t, err := font_read_read(Pair_Pos, data)
		if err == nil {
			dump_pair(d, ctx, label, &t)
		} else {
			golden_line(d, "%s error %s", label, error_text(err))
		}
	case 3:
		t, err := font_read_read(Cursive_Pos, data)
		if err == nil {
			dump_cursive(d, ctx, label, &t)
		} else {
			golden_line(d, "%s error %s", label, error_text(err))
		}
	}
}

lookup_variant :: proc(lk: ^Position_Lookup) -> string {
	switch _ in lk {
	case Position_Lookup_Single:
		return "single"
	case Position_Lookup_Pair:
		return "pair"
	case Position_Lookup_Cursive:
		return "cursive"
	case Position_Lookup_Mark_To_Base:
		return "mark_to_base"
	case Position_Lookup_Mark_To_Lig:
		return "mark_to_lig"
	case Position_Lookup_Mark_To_Mark:
		return "mark_to_mark"
	case Position_Lookup_Contextual:
		return "contextual"
	case Position_Lookup_Chain_Contextual:
		return "chain_contextual"
	case Position_Lookup_Extension:
		return "extension"
	}
	return ""
}

dump_lookup :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, lk: ^Position_Lookup) {
	mfs := "none"
	if v, ok := position_lookup_mark_filtering_set(lk); ok {
		mfs = fmt.tprintf("%d", v)
	}
	golden_line(
		d,
		"%s %s type %d flag %d mark_filtering_set %s",
		label,
		lookup_variant(lk),
		position_lookup_lookup_type(lk),
		u16(position_lookup_lookup_flag(lk)),
		mfs,
	)
	// The lookup's subtable offsets and data, as `Lookup<()>` reads them.
	inner := position_lookup_of_unit_type(lk)
	offsets := layout_lookup_subtable_offsets(&inner)
	data := layout_lookup_offset_data(&inner)
	golden_line(d, "%s subtables %d", label, len(offsets))
	kind := position_lookup_lookup_type(lk)
	for off, k in offsets {
		sub := fmt.tprintf("%s sub %d", label, k)
		target, err := offset_resolve(font_types.big_endian_get(off), Font_Data, data)
		if err != nil {
			golden_line(d, "%s error %s", sub, error_text(err))
			continue
		}
		if kind != 9 {
			dump_subtable(d, ctx, sub, kind, target)
			continue
		}
		// An extension subtable: format, lookup type and 32-bit offset.
		format, format_err := font_data_read_at(target, u16, 0)
		ext_kind, ext_kind_err := font_data_read_at(target, u16, 2)
		ext_off, ext_off_err := font_data_read_at(target, u32, 4)
		if format_err != nil || ext_kind_err != nil || ext_off_err != nil {
			golden_line(d, "%s ext truncated", sub)
			continue
		}
		golden_line(d, "%s ext format %d type %d offset %d", sub, format, ext_kind, ext_off)
		ext_target, ext_err := offset_resolve(font_types.Offset32(ext_off), Font_Data, target)
		if ext_err == nil {
			dump_subtable(d, ctx, sub, ext_kind, ext_target)
		} else {
			golden_line(d, "%s ext error %s", sub, error_text(ext_err))
		}
	}
}

// The GPOS header.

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

dump_gpos :: proc(d: ^Golden_Dump, ctx: ^Ctx, g: ^Gpos) {
	v := gpos_version(g)
	golden_line(
		d,
		"version %d.%d script_list_offset %d feature_list_offset %d lookup_list_offset %d",
		v.major,
		v.minor,
		u32(gpos_script_list_offset(g).offset),
		u32(gpos_feature_list_offset(g).offset),
		u32(gpos_lookup_list_offset(g).offset),
	)
	golden_line(
		d,
		"feature_variations_offset %s script_list2_offset %s feature_list2_offset %s lookup_list2_offset %s",
		opt_off32(gpos_feature_variations_offset(g)),
		opt_off32(gpos_script_list2_offset(g)),
		opt_off32(gpos_feature_list2_offset(g)),
		opt_off32(gpos_lookup_list2_offset(g)),
	)
	golden_line(
		d,
		"ranges %s %s %s %s %s %s %s %s min %s bytes %d data %d",
		rg(gpos_version_byte_range(g)),
		rg(gpos_script_list_offset_byte_range(g)),
		rg(gpos_feature_list_offset_byte_range(g)),
		rg(gpos_lookup_list_offset_byte_range(g)),
		rg(gpos_feature_variations_offset_byte_range(g)),
		rg(gpos_script_list2_offset_byte_range(g)),
		rg(gpos_feature_list2_offset_byte_range(g)),
		rg(gpos_lookup_list2_offset_byte_range(g)),
		rg(gpos_min_byte_range(g)),
		len(gpos_min_table_bytes(g)),
		len(gpos_offset_data(g).bytes),
	)
	{
		s, err := gpos_script_list(g)
		o, o_err, o_some := gpos_original_script_list(g)
		e, e_err, e_some := gpos_script_list2(g)
		golden_line(
			d,
			"script_list %s original %s extended %s",
			count_text(s, err, script_list_script_count),
			opt_count_text(o, o_err, o_some, script_list_script_count),
			opt_count_text(e, e_err, e_some, script_list_script_count),
		)
	}
	{
		f, err := gpos_feature_list(g)
		o, o_err, o_some := gpos_original_feature_list(g)
		e, e_err, e_some := gpos_feature_list2(g)
		golden_line(
			d,
			"feature_list %s original %s extended %s",
			count_text(f, err, feature_list_feature_count),
			opt_count_text(o, o_err, o_some, feature_list_feature_count),
			opt_count_text(e, e_err, e_some, feature_list_feature_count),
		)
	}
	{
		fv, err, ok := gpos_feature_variations(g)
		golden_line(
			d,
			"feature_variations %s",
			opt_count_text(fv, err, ok, feature_variations_feature_variation_record_count),
		)
	}
	{
		o, o_err, o_some := gpos_original_lookup_list(g)
		e, e_err, e_some := gpos_lookup_list2(g)
		golden_line(
			d,
			"lookup_list original %s extended %s",
			opt_count_text(o, o_err, o_some, lookup_list_lookup_count),
			opt_count_text(e, e_err, e_some, lookup_list2_lookup_count),
		)
	}
	list, list_err := gpos_lookup_list(g)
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
	lookups := selected_lookup_list_lookups(&list, Position_Lookup)
	it := layout_offset_array_iter(&lookups)
	i := 0
	for {
		lk, err, ok := layout_offset_array_iter_next(&it)
		if !ok {
			break
		}
		if err == nil {
			dump_lookup(d, ctx, fmt.tprintf("lookup %d", i), &lk)
		} else {
			golden_line(d, "lookup %d error %s", i, error_text(err))
		}
		i += 1
	}
	n := layout_offset_array_len(&lookups)
	_, end_err := layout_offset_array_get(&lookups, n)
	golden_line(d, "lookups len %d get_end %s", n, get_text(end_err))
}

// The GDEF table.

dump_attach_list :: proc(d: ^Golden_Dump, label: string, a: Attach_List, err: Read_Error, ok: bool) {
	if !ok {
		golden_line(d, "%s null", label)
		return
	}
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	a := a
	coverage, coverage_err := attach_list_coverage(&a)
	golden_line(
		d,
		"%s coverage_offset %d glyph_count %d min %s bytes %d coverage %s",
		label,
		u32(attach_list_coverage_offset(&a)),
		attach_list_glyph_count(&a),
		rg(attach_list_min_byte_range(&a)),
		len(attach_list_min_table_bytes(&a)),
		cov_text(coverage, coverage_err),
	)
	points := attach_list_attach_points(&a)
	it := array_of_offsets_iter(&points)
	k := 0
	for {
		p, p_err, more := array_of_offsets_iter_next(&it)
		if !more {
			break
		}
		if p_err == nil {
			items := strings.builder_make(context.temp_allocator)
			for v, idx in attach_point_point_indices(&p) {
				if idx > 0 {
					strings.write_byte(&items, ' ')
				}
				fmt.sbprintf(&items, "%d", font_types.big_endian_get(v))
			}
			golden_line(
				d,
				"%s point %d count %d min %s [%s]",
				label,
				k,
				attach_point_point_count(&p),
				rg(attach_point_min_byte_range(&p)),
				strings.to_string(items),
			)
		} else {
			golden_line(d, "%s point %d error %s", label, k, error_text(p_err))
		}
		k += 1
	}
	n := array_of_offsets_len(&points)
	_, end_err := array_of_offsets_get(&points, n)
	golden_line(d, "%s points len %d get_end %s", label, n, get_text(end_err))
}

caret_text :: proc(ctx: ^Ctx, c_: Caret_Value, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	c_ := c_
	body: string
	switch &f in c_ {
	case Caret_Value_Format1:
		body = fmt.tprintf("c1 %d", caret_value_format1_coordinate(&f))
	case Caret_Value_Format2:
		body = fmt.tprintf("c2 %d", caret_value_format2_caret_value_point_index(&f))
	case Caret_Value_Format3:
		dev, dev_err := caret_value_format3_device(&f)
		body = fmt.tprintf(
			"c3 %d %d %s",
			caret_value_format3_coordinate(&f),
			u32(caret_value_format3_device_offset(&f)),
			dev_text(ctx, dev, dev_err, true),
		)
	}
	return fmt.tprintf(
		"%s format %d min %s",
		body,
		caret_value_caret_value_format(&c_),
		rg(caret_value_min_byte_range(&c_)),
	)
}

dump_lig_glyph :: proc(d: ^Golden_Dump, ctx: ^Ctx, label: string, g: ^Lig_Glyph) {
	carets := lig_glyph_caret_values(g)
	items := strings.builder_make(context.temp_allocator)
	it := array_of_offsets_iter(&carets)
	k := 0
	for c, err in array_of_offsets_iter_next(&it) {
		if k > 0 {
			strings.write_string(&items, "; ")
		}
		strings.write_string(&items, caret_text(ctx, c, err))
		k += 1
	}
	_, end_err := array_of_offsets_get(&carets, array_of_offsets_len(&carets))
	golden_line(
		d,
		"%s caret_count %d min %s [%s] get_end %s",
		label,
		lig_glyph_caret_count(g),
		rg(lig_glyph_min_byte_range(g)),
		strings.to_string(items),
		get_text(end_err),
	)
}

dump_mark_glyph_sets :: proc(d: ^Golden_Dump, label: string, m: Mark_Glyph_Sets, err: Read_Error, ok: bool) {
	if !ok {
		golden_line(d, "%s null", label)
		return
	}
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	m := m
	golden_line(
		d,
		"%s format %d count %d min %s bytes %d",
		label,
		mark_glyph_sets_format(&m),
		mark_glyph_sets_mark_glyph_set_count(&m),
		rg(mark_glyph_sets_min_byte_range(&m)),
		len(mark_glyph_sets_min_table_bytes(&m)),
	)
	coverages := mark_glyph_sets_coverages(&m)
	it := array_of_offsets_iter(&coverages)
	k := 0
	for c, c_err in array_of_offsets_iter_next(&it) {
		golden_line(d, "%s set %d %s", label, k, cov_text(c, c_err))
		k += 1
	}
	n := array_of_offsets_len(&coverages)
	_, end_err := array_of_offsets_get(&coverages, n)
	golden_line(d, "%s sets len %d get_end %s", label, n, get_text(end_err))
}

lig_caret_list2_count :: proc(l: ^Lig_Caret_List2) -> u32 {
	return font_types.uint24_to_u32(lig_caret_list2_lig_glyph_count(l))
}

dump_gdef :: proc(d: ^Golden_Dump, ctx: ^Ctx, g: ^Gdef) {
	v := gdef_version(g)
	golden_line(
		d,
		"gdef version %d.%d offsets %d %d %d %d versioned %s %s %s %s %s %s %s",
		v.major,
		v.minor,
		u32(gdef_glyph_class_def_offset(g).offset),
		u32(gdef_attach_list_offset(g).offset),
		u32(gdef_lig_caret_list_offset(g).offset),
		u32(gdef_mark_attach_class_def_offset(g).offset),
		opt_off16(gdef_mark_glyph_sets_def_offset(g)),
		opt_off32(gdef_item_var_store_offset(g)),
		opt_off32(gdef_glyph_class_def2_offset(g)),
		opt_off32(gdef_attach_list2_offset(g)),
		opt_off32(gdef_lig_caret_list2_offset(g)),
		opt_off32(gdef_mark_attach_class_def2_offset(g)),
		opt_off32(gdef_mark_glyph_sets_def2_offset(g)),
	)
	golden_line(
		d,
		"gdef ranges %s %s %s %s %s %s %s %s %s %s %s %s min %s bytes %d data %d",
		rg(gdef_version_byte_range(g)),
		rg(gdef_glyph_class_def_offset_byte_range(g)),
		rg(gdef_attach_list_offset_byte_range(g)),
		rg(gdef_lig_caret_list_offset_byte_range(g)),
		rg(gdef_mark_attach_class_def_offset_byte_range(g)),
		rg(gdef_mark_glyph_sets_def_offset_byte_range(g)),
		rg(gdef_item_var_store_offset_byte_range(g)),
		rg(gdef_glyph_class_def2_offset_byte_range(g)),
		rg(gdef_attach_list2_offset_byte_range(g)),
		rg(gdef_lig_caret_list2_offset_byte_range(g)),
		rg(gdef_mark_attach_class_def2_offset_byte_range(g)),
		rg(gdef_mark_glyph_sets_def2_offset_byte_range(g)),
		rg(gdef_min_byte_range(g)),
		len(gdef_min_table_bytes(g)),
		len(gdef_offset_data(g).bytes),
	)
	{
		c, err, ok := gdef_glyph_class_def(g)
		o, o_err, o_some := gdef_original_glyph_class_def(g)
		e, e_err, e_some := gdef_glyph_class_def2(g)
		golden_line(
			d,
			"glyph_class_def %s original %s extended %s",
			opt_class_text(c, err, ok),
			opt_class_text(o, o_err, o_some),
			opt_class_text(e, e_err, e_some),
		)
	}
	if classes, err, found := gdef_glyph_class_def(g); found && err == nil {
		items := strings.builder_make(context.temp_allocator)
		it := class_def_iter(&classes)
		n := 0
		for n < 24 {
			gid, class, ok := class_def_iter_next(&it)
			if !ok {
				break
			}
			if n > 0 {
				strings.write_byte(&items, ' ')
			}
			fmt.sbprintf(&items, "%d:%s", u32(gid), glyph_class_def_debug_names[glyph_class_def_make(u16(class))])
			n += 1
		}
		golden_line(d, "glyph_classes [%s]", strings.to_string(items))
	}
	mark_class, mark_class_err, mark_class_some := gdef_mark_attach_class_def(g)
	mark_original, mark_original_err, mark_original_some := gdef_original_mark_attach_class_def(g)
	mark_extended, mark_extended_err, mark_extended_some := gdef_mark_attach_class_def2(g)
	golden_line(
		d,
		"mark_attach_class_def %s original %s extended %s",
		opt_class_text(mark_class, mark_class_err, mark_class_some),
		opt_class_text(mark_original, mark_original_err, mark_original_some),
		opt_class_text(mark_extended, mark_extended_err, mark_extended_some),
	)
	{
		a, err, ok := gdef_attach_list(g)
		dump_attach_list(d, "attach_list", a, err, ok)
	}
	{
		a, err, ok := gdef_original_attach_list(g)
		dump_attach_list(d, "original_attach_list", a, err, ok)
	}
	{
		a, err, ok := gdef_attach_list2(g)
		dump_attach_list(d, "attach_list2", a, err, ok)
	}
	if list, err, found := gdef_lig_caret_list(g); !found {
		golden_line(d, "lig_caret_list null")
	} else if err != nil {
		golden_line(d, "lig_caret_list error %s", error_text(err))
	} else {
		_, extended := list.(Lig_Caret_List2)
		coverage, coverage_err := selected_lig_caret_list_coverage(&list)
		golden_line(
			d,
			"lig_caret_list %s count %d coverage %s",
			"extended" if extended else "original",
			selected_lig_caret_list_lig_glyph_count(&list),
			cov_text(coverage, coverage_err),
		)
		glyphs := selected_lig_caret_list_lig_glyphs(&list)
		it := layout_offset_array_iter(&glyphs)
		k := 0
		for {
			lg, lg_err, ok := layout_offset_array_iter_next(&it)
			if !ok {
				break
			}
			if lg_err == nil {
				dump_lig_glyph(d, ctx, fmt.tprintf("lig_glyph %d", k), &lg)
			} else {
				golden_line(d, "lig_glyph %d error %s", k, error_text(lg_err))
			}
			k += 1
		}
		n := layout_offset_array_len(&glyphs)
		_, end_err := layout_offset_array_get(&glyphs, n)
		golden_line(d, "lig_glyphs len %d get_end %s", n, get_text(end_err))
	}
	lig_original, lig_original_err, lig_original_some := gdef_original_lig_caret_list(g)
	lig_extended, lig_extended_err, lig_extended_some := gdef_lig_caret_list2(g)
	golden_line(
		d,
		"original_lig_caret_list %s lig_caret_list2 %s",
		opt_count_text(lig_original, lig_original_err, lig_original_some, lig_caret_list_lig_glyph_count),
		opt_count_text(lig_extended, lig_extended_err, lig_extended_some, lig_caret_list2_count),
	)
	{
		m, err, ok := gdef_mark_glyph_sets_def(g)
		dump_mark_glyph_sets(d, "mark_glyph_sets", m, err, ok)
	}
	{
		m, err, ok := gdef_original_mark_glyph_sets_def(g)
		dump_mark_glyph_sets(d, "original_mark_glyph_sets", m, err, ok)
	}
	{
		m, err, ok := gdef_mark_glyph_sets_def2(g)
		dump_mark_glyph_sets(d, "mark_glyph_sets2", m, err, ok)
	}
	ivs_text := "null"
	if s, err, ok := gdef_item_var_store(g); ok {
		if err == nil {
			ivs_text = fmt.tprintf("count %d", item_variation_store_item_variation_data_count(&s))
		} else {
			ivs_text = fmt.tprintf("error %s", error_text(err))
		}
	}
	golden_line(d, "item_var_store %s", ivs_text)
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
		ivs: Item_Variation_Store
		has_ivs := false
		if gdef, found := font_ref_table_data(&font, GDEF_TAG); !found {
			golden_line(d, "GDEF missing")
		} else {
			golden_line(d, "GDEF len %d", len(gdef.bytes))
			g, g_err := font_read_read(Gdef, gdef)
			if g_err == nil {
				no_ivs := ctx_make({}, false)
				dump_gdef(d, &no_ivs, &g)
				s, s_err, s_some := gdef_item_var_store(&g)
				if s_some && s_err == nil {
					ivs, has_ivs = s, true
				}
			} else {
				golden_line(d, "gdef error %s", error_text(g_err))
			}
		}
		ctx := ctx_make(ivs, has_ivs)
		if gpos, found := font_ref_table_data(&font, GPOS_TAG); !found {
			golden_line(d, "GPOS missing")
		} else {
			golden_line(d, "GPOS len %d", len(gpos.bytes))
			g, g_err := font_read_read(Gpos, gpos)
			if g_err == nil {
				dump_gpos(d, &ctx, &g)
			} else {
				golden_line(d, "gpos error %s", error_text(g_err))
			}
		}
	}
}

@(test)
port__tables__gpos__gpos_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("gpos-01/%s.gpos.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

// Synthesized tables.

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

// Dumps a synthesized case of `kind`.
dump_case :: proc(d: ^Golden_Dump, kind: string, data: Font_Data) {
	ctx := ctx_make({}, false)
	switch kind {
	case "single":
		dump_subtable(d, &ctx, "t", 1, data)
	case "pair":
		dump_subtable(d, &ctx, "t", 2, data)
	case "cursive":
		dump_subtable(d, &ctx, "t", 3, data)
	case "anchor":
		a, err := font_read_read(Anchor_Table, data)
		golden_line(d, "t %s", anchor_text(&ctx, a, err))
	case "gdef":
		g, err := font_read_read(Gdef, data)
		if err == nil {
			dump_gdef(d, &ctx, &g)
		} else {
			golden_line(d, "gdef error %s", error_text(err))
		}
	case "gpos":
		g, err := font_read_read(Gpos, data)
		if err == nil {
			dump_gpos(d, &ctx, &g)
		} else {
			golden_line(d, "gpos error %s", error_text(err))
		}
	}
}

// The value records' table: four values, device offsets 16, 0, 16 and
// 0x7000, then a device table of format 1 for ppem 23..25 (deltas 1, -1, 1).
mixed_value_record_bytes := [24]u8 {
	0x00,
	0x01,
	0xFF,
	0xFE,
	0x00,
	0x03,
	0xFF,
	0xFC,
	0x00,
	0x10,
	0x00,
	0x00,
	0x00,
	0x10,
	0x70,
	0x00,
	0x00,
	0x17,
	0x00,
	0x19,
	0x00,
	0x01,
	0x74,
	0x00,
}

Value_Record_Case :: struct {
	off:  uint,
	bits: u16,
}

synth :: proc(d: ^Golden_Dump, cases: []Synth_Case) {
	for bits in ([?]u16{0, 1, 2, 0x05, 0x99, 0xF0, 0xFF, 0x100, 0x8001, 0xFFFF}) {
		from := "none"
		if f, ok := value_format_from_bits(bits); ok {
			from = fmt.tprintf("%d", transmute(u16)f)
		}
		t := value_format_from_bits_truncate(bits)
		debug := strings.builder_make(context.temp_allocator)
		value_format_debug_format(&debug, t)
		golden_line(
			d,
			"value_format %d from_bits %s truncate %d len %d debug %s",
			bits,
			from,
			transmute(u16)t,
			value_format_record_byte_len(t),
			strings.to_string(debug),
		)
	}
	for raw in u16(0) ..< 7 {
		golden_line(d, "glyph_class_def %d %s", raw, glyph_class_def_debug_names[glyph_class_def_make(raw)])
	}
	// value records: every field and the record's Debug.
	record_cases := [?]Value_Record_Case {
		{0, 0xFF},
		{0, 0x0F},
		{2, 0x05},
		{0, 0x00},
		{24, 0x01},
		{6, 0xF0},
		// the largest offset there is
		{max(uint), 0x01},
	}
	for c in record_cases {
		// an offset past `int`'s range reads as the largest one
		r := value_record_make(
			Font_Data{mixed_value_record_bytes[:]},
			int(min(c.off, uint(max(int)))),
			value_format_from_bits_truncate(c.bits),
		)
		no_ivs := ctx_make({}, false)
		debug := strings.builder_make(context.temp_allocator)
		value_record_debug_format(&debug, r)
		golden_line(
			d,
			"value_record %d %d %s empty %v debug %s",
			c.off,
			c.bits,
			vr_text(&no_ivs, r),
			value_record_is_empty(r),
			strings.to_string(debug),
		)
	}
	for c in cases {
		golden_line(d, "case %s %s %s", c.kind, c.name, hex_text(c.bytes))
		dump_case(d, c.kind, Font_Data{c.bytes})
	}
}

@(test)
port__tables__gpos__synthesized_gpos_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/gpos-01/synth.txt")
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
	golden_expect(t, "gpos-01/synth.txt", strings.to_string(d.text))
}
