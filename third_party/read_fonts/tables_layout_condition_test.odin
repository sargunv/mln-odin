#+test
#+private file
package mln_third_party_read_fonts

// Conditions, feature variations and device tables;
// testdata/layout-03/README.md describes the golden data. The rest of the
// layout tables is tested in tables_layout_test.odin.
//
// `index_for_coords_honors_the_condition_set` reads the GPOS FeatureVariations
// of mln-rs's cjk-vf.otf (found through the header's offset at byte
// 10), which select record 0 when the font's one axis is at least 12763 /
// 16384.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

f2 :: font_types.f2_dot14_from_f32

expect_u16s :: proc(t: ^testing.T, got: []u16, want: []u16, loc := #caller_location) -> bool {
	return testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

delta_zero :: proc(index: u32, _: ^Store_Deltas) -> (delta: f64, err: Error) {
	return 0.0, .None
}

// ---- conditions ----

delta_invalid_operation :: proc(index: u32, _: ^Store_Deltas) -> (delta: f64, err: Error) {
	return 0, .Invalid_Operation
}

@(test)
port__tables__layout__condition__tests__delta_callback_errors_survive_negation_and_no_variation_skips_callback :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	bytes := []u8{0, 5, 0, 0, 5, 0, 2, 0, 1, 0, 0, 0, 0}
	condition, err := font_read_read(Condition, Font_Data{bytes})
	testing.expect(t, err == nil)
	_, eval_err := condition_evaluate(&condition, nil, delta_invalid_operation, &Store_Deltas{})
	testing.expect_value(t, eval_err, Error.Invalid_Operation)
	bytes = []u8{0, 2, 0, 1, 255, 255, 255, 255}
	condition, err = font_read_read(Condition, Font_Data{bytes})
	testing.expect(t, err == nil)
	value, eval_err2 := condition_evaluate(&condition, nil, delta_invalid_operation, &Store_Deltas{})
	testing.expect_value(t, eval_err2, Error.None)
	testing.expect_value(t, value, true)
}

@(test)
port__tables__layout__condition__tests__condition_sets_and_lookup_records_reject_bad_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0, 1, 0, 0, 0, 6, 0, 5, 0, 0, 0}
	set, err := font_read_read(Condition_Set, Font_Data{bytes})
	testing.expect(t, err == nil)
	value, eval_err := condition_set_evaluate(&set, nil, delta_zero, &Store_Deltas{})
	testing.expect_value(t, eval_err, Error.None)
	testing.expect_value(t, value, false)
	truncated, truncated_err := font_read_read(Condition_Set, Font_Data{bytes[:2]})
	testing.expect(t, truncated_err == nil)
	_, eval_err = condition_set_evaluate(&truncated, nil, delta_zero, &Store_Deltas{})
	testing.expect_value(t, eval_err, Error.Malformed)
	record := Lookup_Condition_Record {
		condition_offset = font_types.Big_Endian(font_types.Nullable(font_types.Offset32)){raw = {0, 0, 0, 6}},
		lookup_index_list_offset = font_types.Big_Endian(font_types.Offset32){raw = {0, 0, 0, 0}},
	}
	value, eval_err = lookup_condition_record_evaluate(record, Font_Data{bytes}, nil, delta_zero, &Store_Deltas{})
	testing.expect_value(t, eval_err, Error.None)
	testing.expect_value(t, value, false)
	_, eval_err = lookup_condition_record_evaluate(record, Font_Data{bytes[:2]}, nil, delta_zero, &Store_Deltas{})
	testing.expect(t, eval_err != .None)
	null := Lookup_Condition_Record {
		condition_offset = font_types.Big_Endian(font_types.Nullable(font_types.Offset32)){raw = {0, 0, 0, 0}},
		lookup_index_list_offset = font_types.Big_Endian(font_types.Offset32){raw = {0, 0, 0, 0}},
	}
	value, eval_err = lookup_condition_record_evaluate(null, Font_Data{nil}, nil, delta_zero, &Store_Deltas{})
	testing.expect_value(t, eval_err, Error.None)
	testing.expect_value(t, value, true)
}

// The condition's value, or nil when it can't be read or its evaluation fails.
evaluate :: proc(bytes_: []u8, coords: []font_types.F2_Dot14) -> Maybe(bool) {
	condition, err := font_read_read(Condition, Font_Data{bytes_})
	if err != nil {
		return nil
	}
	value, eval_err := condition_evaluate(&condition, coords, delta_zero, &Store_Deltas{})
	if eval_err != .None {
		return nil
	}
	return value
}

// A format 1 condition. The bytes are in temp memory.
axis_range :: proc(axis: u16, min: f32, max: f32) -> []u8 {
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, 0, 1, u8(axis >> 8), u8(axis))
	min_bytes := font_types.f2_dot14_to_be_bytes(f2(min))
	max_bytes := font_types.f2_dot14_to_be_bytes(f2(max))
	append(&bytes, ..min_bytes[:])
	append(&bytes, ..max_bytes[:])
	return bytes[:]
}

@(test)
port__tables__layout__condition__tests__axis_ranges_include_the_endpoints_and_missing_axes_are_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	condition := axis_range(0, 0.25, 0.75)
	Case :: struct {
		coord:   f32,
		matches: bool,
	}
	for c in ([?]Case{{0.0, false}, {0.25, true}, {0.5, true}, {0.75, true}, {1.0, false}}) {
		testing.expectf(
			t,
			evaluate(condition, {f2(c.coord)}) == c.matches,
			"coord %v: %v",
			c.coord,
			evaluate(condition, {f2(c.coord)}),
		)
	}
	testing.expect(t, evaluate(condition, nil) == false)
	testing.expect(t, evaluate(axis_range(5, 0.0, 0.0), nil) == true)
}

@(test)
port__tables__layout__condition__tests__variable_values_keep_fractional_deltas_and_use_a_strict_positive_test :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	bytes := []u8 {
		0,
		1,
		0,
		0,
		0,
		12,
		0,
		1,
		0,
		0,
		0,
		22, // ItemVariationStore.
		0,
		1,
		0,
		1,
		0,
		0,
		0x40,
		0,
		0x40,
		0, // One axis and one region.
		0,
		1,
		0,
		1,
		0,
		1,
		0,
		0,
		0,
		1, // One delta of 1.
	}
	store, store_err := font_read_read(Item_Variation_Store, Font_Data{bytes})
	testing.expect(t, store_err == nil)
	condition, err := font_read_read(Condition, Font_Data{[]u8{0, 2, 0, 0, 0, 0, 0, 0}})
	testing.expect(t, err == nil)
	Case :: struct {
		coord:   f32,
		matches: bool,
	}
	for c in ([?]Case{{-1.0, false}, {0.0, false}, {0.5, true}, {1.0, true}}) {
		coords := []font_types.F2_Dot14{f2(c.coord)}
		deltas := store_deltas(&store, coords)
		value, eval_err := condition_evaluate(&condition, coords, store_deltas_call, &deltas)
		testing.expectf(t, eval_err == .None && value == c.matches, "coord %v: %v %v", c.coord, value, eval_err)
	}
	for default_value in ([?]i16{-1, 0, 1}) {
		v := u16(default_value)
		value_bytes := []u8{0, 2, u8(v >> 8), u8(v), 0xFF, 0xFF, 0xFF, 0xFF}
		testing.expectf(
			t,
			evaluate(value_bytes, nil) == (default_value > 0),
			"default %d: %v",
			default_value,
			evaluate(value_bytes, nil),
		)
	}
}

@(test)
port__tables__layout__condition__tests__compound_conditions_and_null_children :: proc(t: ^testing.T) {
	testkit.begin(t)
	condition := make([dynamic]u8, context.temp_allocator)
	append(&condition, 0, 3, 2, 0, 0, 9, 0, 0, 17)
	append(&condition, ..axis_range(0, 0.25, 0.75))
	append(&condition, ..axis_range(1, -1.0, -0.25))
	testing.expect(t, evaluate(condition[:], {f2(0.5), f2(-0.5)}) == true)
	testing.expect(t, evaluate(condition[:], {f2(0.5)}) == false)
	condition[1] = 4
	testing.expect(t, evaluate(condition[:], {f2(0.5)}) == true)
	testing.expect(t, evaluate(condition[:], nil) == false)

	negated := make([dynamic]u8, context.temp_allocator)
	append(&negated, 0, 5, 0, 0, 5)
	append(&negated, ..condition[:])
	testing.expect(t, evaluate(negated[:], nil) == true)
	testing.expect(t, evaluate(negated[:], {f2(0.5)}) == false)
	testing.expect(t, evaluate({0, 3, 1, 0, 0, 0}, nil) == true)
	testing.expect(t, evaluate({0, 4, 1, 0, 0, 0}, nil) == true)
	testing.expect(t, evaluate({0, 5, 0, 0, 0}, nil) == false)
	testing.expect(t, evaluate({0, 3, 0}, nil) == true)
	testing.expect(t, evaluate({0, 4, 0}, nil) == false)
}

@(test)
port__tables__layout__condition__tests__malformed_and_expensive_conditions_fail_closed :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, evaluate({0, 3, 1}, nil) == nil)
	testing.expect(t, evaluate({0, 5, 0xFF, 0xFF, 0xFF}, nil) == nil)
	deep := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< MAX_RECURSION_DEPTH {
		append(&deep, 0, 5, 0, 0, 5)
	}
	append(&deep, ..axis_range(0, 0.0, 0.0))
	testing.expect(t, evaluate(deep[:], nil) == nil)
	repeated := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 17 {
		append(&repeated, 0, 3, 2, 0, 0, 9, 0, 0, 9)
	}
	append(&repeated, ..axis_range(0, 0.0, 0.0))
	testing.expect(t, evaluate(repeated[:], nil) == nil)
}

@(test)
port__tables__layout__condition__tests__feature_variations_select_the_first_matching_record_at_default_too :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	bytes := make([dynamic]u8, context.temp_allocator)
	append(&bytes, 0, 1, 0, 0, 0, 0, 0, 2)
	append(&bytes, 0, 0, 0, 24, 0, 0, 0, 0)
	append(&bytes, 0, 0, 0, 0, 0, 0, 0, 0)
	append(&bytes, 0, 1, 0, 0, 0, 6)
	append(&bytes, 0, 5, 0, 0, 5)
	append(&bytes, ..axis_range(0, 0.25, 0.75))
	variations, err := font_read_read(Feature_Variations, Font_Data{bytes[:]})
	testing.expect(t, err == nil)
	testing.expect(t, feature_variations_index_for_coords(&variations, nil) == 0)
	testing.expect(t, feature_variations_index_for_coords(&variations, {f2(0.5)}) == 1)
}

@(test)
port__tables__layout__condition__tests__unknown_condition_formats_are_false :: proc(t: ^testing.T) {
	testkit.begin(t)
	// OR of an unknown format and a range holding at the default location.
	bytes := []u8 {
		0,
		4,
		2,
		0,
		0,
		9,
		0,
		0,
		11, // OR with two children
		0,
		99, // unknown format
		0,
		1,
		0,
		0,
		0xC0,
		0,
		0x40,
		0, // axis 0 in [-1, 1]
	}
	testing.expect(t, evaluate(bytes, nil) == true)
	// NOT of an unknown format.
	testing.expect(t, evaluate({0, 5, 0, 0, 5, 0, 99}, nil) == true)
}

// ---- feature variations ----

// The conditional lookups of a feature, found through the raw records; `ok` is
// false when the table has none for it.
feature_lookups :: proc(
	table: ^Feature_Variations,
	feature_index: u16,
) -> (
	value: Feature_Lookups,
	err: Read_Error,
	ok: bool,
) {
	records := feature_variations_lookup_variation_records(table) or_return
	for record in records {
		if lookup_variation_record_feature_index(record) == feature_index {
			value, err = lookup_variation_record_feature_lookups(record, feature_variations_offset_data(table))
			return value, err, true
		}
	}
	return {}, nil, false
}

// A version 1.1 FeatureVariations table whose feature 2 has two
// condition records: lookups 7 and 8 when axis 0 is at least 0.5, and
// lookup 9 always (a null condition). The bytes are in temp memory.
lookup_variation_table :: proc(t: ^testing.T, flags: u16) -> []u8 {
	bytes := make([dynamic]u8, context.temp_allocator)
	// FeatureVariations 1.1: no feature variation records, one lookup
	// variation record.
	append(&bytes, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1)
	// LookupVariationRecord: feature 2, FeatureLookups at offset 18.
	append(&bytes, 0, 2, 0, 0, 0, 18)
	testing.expect_value(t, len(bytes), 18)
	// FeatureLookups 1.0: flags, two condition records.
	append(&bytes, 0, 1, 0, 0)
	append(&bytes, u8(flags >> 8), u8(flags))
	append(&bytes, 0, 0, 0, 2)
	// Record 1: condition at 26, lookup list at 34 (relative to
	// FeatureLookups). Record 2: null condition, lookup list at 40.
	append(&bytes, 0, 0, 0, 26, 0, 0, 0, 34)
	append(&bytes, 0, 0, 0, 0, 0, 0, 0, 40)
	testing.expect_value(t, len(bytes) - 18, 26)
	// ConditionFormat1: axis 0, min 0.5, max 1.0.
	append(&bytes, 0, 1, 0, 0, 0x20, 0, 0x40, 0)
	testing.expect_value(t, len(bytes) - 18, 34)
	// LookupIndexList [7, 8], then [9].
	append(&bytes, 0, 2, 0, 7, 0, 8)
	append(&bytes, 0, 1, 0, 9)
	return bytes[:]
}

no_delta :: delta_zero

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_replace_feature_lookups_by_location :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	bytes := lookup_variation_table(t, 0)
	table, err := font_read_read(Feature_Variations, Font_Data{bytes})
	testing.expect(t, err == nil)
	variations, ok := feature_variations_lookup_variations(&table)
	testing.expect(t, ok)
	lookups := make([dynamic]u16, context.temp_allocator)
	append(&lookups, 1, 2)
	testing.expect(t, lookup_variations_apply(&variations, 2, {f2(0.75)}, &lookups, no_delta, &Store_Deltas{}))
	expect_u16s(t, lookups[:], {7, 8, 9})
	clear(&lookups)
	append(&lookups, 1, 2)
	testing.expect(t, lookup_variations_apply(&variations, 2, {f2(0.25)}, &lookups, no_delta, &Store_Deltas{}))
	expect_u16s(t, lookups[:], {9})
	clear(&lookups)
	append(&lookups, 1, 2)
	testing.expect(t, !lookup_variations_apply(&variations, 3, {f2(0.75)}, &lookups, no_delta, &Store_Deltas{}))
	expect_u16s(t, lookups[:], {1, 2})
	clear(&lookups)
	append(&lookups, 1)
	testing.expect(t, lookup_variations_add_all(&variations, 2, &lookups))
	expect_u16s(t, lookups[:], {1, 7, 8, 9})
}

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_can_add_to_default_lookups :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := lookup_variation_table(t, transmute(u16)Feature_Lookups_Flags{.Add_Default_Lookups})
	table, err := font_read_read(Feature_Variations, Font_Data{bytes})
	testing.expect(t, err == nil)
	lookups := make([dynamic]u16, context.temp_allocator)
	append(&lookups, 1, 2)
	variations, ok := feature_variations_lookup_variations(&table)
	testing.expect(t, ok)
	testing.expect(t, lookup_variations_apply(&variations, 2, {f2(0.75)}, &lookups, no_delta, &Store_Deltas{}))
	expect_u16s(t, lookups[:], {1, 2, 7, 8, 9})
}

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_add_a_shared_list_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := make([dynamic]u8, context.temp_allocator)
	// FeatureVariations 1.1 with one lookup variation record for
	// feature 2, whose FeatureLookups table is at 18.
	append(&bytes, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2, 0, 0, 0, 18)
	// FeatureLookups 1.0: three unconditional records sharing the list
	// at 34.
	append(&bytes, 0, 1, 0, 0, 0, 0, 0, 0, 0, 3)
	for _ in 0 ..< 3 {
		append(&bytes, 0, 0, 0, 0, 0, 0, 0, 34)
	}
	append(&bytes, 0, 2, 0, 7, 0, 8)
	table, err := font_read_read(Feature_Variations, Font_Data{bytes[:]})
	testing.expect(t, err == nil)
	variations, ok := feature_variations_lookup_variations(&table)
	testing.expect(t, ok)
	lookups := make([dynamic]u16, context.temp_allocator)
	testing.expect(t, lookup_variations_add_all(&variations, 2, &lookups))
	expect_u16s(t, lookups[:], {7, 8})
	clear(&lookups)
	testing.expect(t, lookup_variations_apply(&variations, 2, nil, &lookups, no_delta, &Store_Deltas{}))
	expect_u16s(t, lookups[:], {7, 8})
}

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_absent_or_unsorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Version 1.0 has none.
	v1_0 := []u8{0, 1, 0, 0, 0, 0, 0, 0}
	table, err := font_read_read(Feature_Variations, Font_Data{v1_0})
	testing.expect(t, err == nil)
	_, ok := feature_variations_lookup_variations(&table)
	testing.expect(t, !ok)
	// Version 1.1 without records has none.
	v1_1 := []u8{0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0}
	table, err = font_read_read(Feature_Variations, Font_Data{v1_1})
	testing.expect(t, err == nil)
	_, ok = feature_variations_lookup_variations(&table)
	testing.expect(t, !ok)
	// Records out of order are ignored.
	unsorted := []u8{0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 3, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0}
	table, err = font_read_read(Feature_Variations, Font_Data{unsorted})
	testing.expect(t, err == nil)
	_, ok = feature_variations_lookup_variations(&table)
	testing.expect(t, !ok)
}

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_versioned_empty_arrays :: proc(t: ^testing.T) {
	testkit.begin(t)
	v1_0 := []u8{0, 1, 0, 0, 0, 0, 0, 0}
	table, err := font_read_read(Feature_Variations, Font_Data{v1_0})
	testing.expect(t, err == nil)
	testing.expect_value(t, feature_variations_version(&table), font_types.MAJOR_MINOR_VERSION_1_0)
	testing.expect(t, testkit.maybe(feature_variations_lookup_variation_record_count(&table)) == nil)
	_, ok := feature_variations_lookup_variation_records(&table)
	testing.expect(t, !ok)
	_, _, found := feature_lookups(&table, 0)
	testing.expect(t, !found)

	v1_1 := []u8{0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0}
	table, err = font_read_read(Feature_Variations, Font_Data{v1_1})
	testing.expect(t, err == nil)
	testing.expect_value(t, feature_variations_version(&table), font_types.MAJOR_MINOR_VERSION_1_1)
	testing.expect(t, testkit.maybe(feature_variations_lookup_variation_record_count(&table)) == 0)
	records: []Lookup_Variation_Record
	records, ok = feature_variations_lookup_variation_records(&table)
	testing.expect(t, ok)
	testing.expect_value(t, len(records), 0)
	_, _, found = feature_lookups(&table, 0)
	testing.expect(t, !found)
}

@(test)
port__tables__layout__feature_variations__tests__lookup_variations_truncated_arrays_and_invalid_offsets :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	bytes := []u8{0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 3, 0xff, 0xff, 0xff, 0xff}
	for len_ in 8 ..< len(bytes) {
		table, err := font_read_read(Feature_Variations, Font_Data{bytes[:len_]})
		testing.expect(t, err == nil)
		_, ok := feature_variations_lookup_variation_records(&table)
		testing.expectf(t, !ok, "len %d", len_)
		_, _, found := feature_lookups(&table, 3)
		testing.expectf(t, !found, "len %d", len_)
	}
	table, err := font_read_read(Feature_Variations, Font_Data{bytes})
	testing.expect(t, err == nil)
	records, ok := feature_variations_lookup_variation_records(&table)
	testing.expect(t, ok)
	testing.expect_value(t, len(records), 1)
	_, lookups_err, found := feature_lookups(&table, 3)
	testing.expect(t, found)
	_, out_of_bounds := lookups_err.(Read_Error_Out_Of_Bounds)
	testing.expectf(t, out_of_bounds, "%v", lookups_err)
	_, _, found = feature_lookups(&table, 2)
	testing.expect(t, !found)
	_, _, found = feature_lookups(&table, 4)
	testing.expect(t, !found)
}

// ---- layout ----

packed :: proc(raw: u16, format: Delta_Format, n: int) -> []i8 {
	decoded, count := iter_packed_values(raw, format, n)
	return slice.clone(decoded[:count], context.temp_allocator)
}

expect_i8s :: proc(t: ^testing.T, got: []i8, want: []i8, loc := #caller_location) -> bool {
	return testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

@(test)
port__tables__layout__tests__delta_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	// these examples come from the spec
	expect_i8s(t, packed(0x123f, .Local4_Bit_Deltas, 4), {1, 2, 3, -1})

	expect_i8s(t, packed(0x5540, .Local2_Bit_Deltas, 5), {1, 1, 1, 1, 1})
}

@(test)
port__tables__layout__tests__delta_decode_negative_not_in_last_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A negative delta must decode correctly regardless of its position
	// within the word, not only in the least significant slot.
	// 8-bit: bytes 0xf4, 0x01 -> -12, 1
	expect_i8s(t, packed(0xf401, .Local8_Bit_Deltas, 2), {-12, 1})
	// 4-bit: nibbles 0x8, 0x1, 0x2, 0x3 -> -8, 1, 2, 3
	expect_i8s(t, packed(0x8123, .Local4_Bit_Deltas, 4), {-8, 1, 2, 3})
	// 2-bit: 10 01 01 01 -> -2, 1, 1, 1
	expect_i8s(t, packed(0x9540, .Local2_Bit_Deltas, 4), {-2, 1, 1, 1})
	// the smallest 8-bit value in a leading slot must not overflow
	expect_i8s(t, packed(0x8000, .Local8_Bit_Deltas, 2), {-128, 0})
}

@(test)
port__tables__layout__tests__delta_decode_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	// manually generated with write-fonts
	bytes := []u8{0, 7, 0, 13, 0, 3, 1, 244, 30, 245, 101, 8, 42, 0}
	device, err := font_read_read(Device, Font_Data{bytes})
	testing.expect(t, err == nil)
	values := make([dynamic]i8, context.temp_allocator)
	it := device_iter(&device)
	for v in device_iter_next(&it) {
		append(&values, v)
	}
	expect_i8s(t, values[:], {1, -12, 30, -11, 101, 8, 42})
}

@(test)
port__tables__layout__tests__device_decode_does_not_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// manually generated with write-fonts
	bytes := []u8{0, 0xA, 0, 1, 0, 1}
	// The number of deltas must not overflow.
	device, err := font_read_read(Device, Font_Data{bytes})
	testing.expect(t, err == nil)
	it := device_iter(&device)
	count := 0
	for _ in device_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 0)
}

@(test)
port__tables__layout__tests__index_for_coords_honors_the_condition_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	entry: Golden_Entry
	for e in golden_corpus {
		if e.name == "cjk-vf.otf" {
			entry = e
		}
	}
	data, read_ok := golden_read(t, entry)
	if !read_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expect(t, font_err == nil) {
		return
	}
	gpos, found := font_ref_table_data(&font, tag_make("GPOS"))
	if !testing.expect(t, found) {
		return
	}
	offset, offset_err := font_data_read_at(gpos, u32, 10)
	testing.expect(t, offset_err == nil)
	feature_vars, err := offset_resolve(font_types.Offset32(offset), Feature_Variations, gpos)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect(t, feature_variations_index_for_coords(&feature_vars, {f2(1.0)}) == 0)
	testing.expect(t, feature_variations_index_for_coords(&feature_vars, {f2(0.5)}) == nil)
	// A short slice reads as the default location: an axis it omits
	// takes its default value.
	testing.expect(t, feature_variations_index_for_coords(&feature_vars, nil) == nil)
}

tag_make :: proc(s: string) -> font_types.Tag {
	return font_types.Tag{s[0], s[1], s[2], s[3]}
}

// ---- golden tests: the text of the oracle (testdata/layout-03/README.md) ----

err_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

opt_text :: proc(v: Maybe(u32)) -> string {
	if value, ok := v.?; ok {
		return fmt.tprintf("Some(%d)", value)
	}
	return "None"
}

coords_text :: proc(coords: []font_types.F2_Dot14) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for c, i in coords {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", i16(c))
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

list_text :: proc(values: []u16) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for v, i in values {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", v)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

be_list_text :: proc(values: []font_types.Big_Endian(u16)) -> string {
	plain := make([]u16, len(values), context.temp_allocator)
	for v, i in values {
		plain[i] = font_types.big_endian_get(v)
	}
	return list_text(plain)
}

// The names that the oracle prints.
error_debug_names := [Error]string {
	.None                = "",
	.Malformed           = "Malformed",
	.Missing_Resource    = "MissingResource",
	.Invalid_Operation   = "InvalidOperation",
	.Limit_Exceeded      = "LimitExceeded",
	.Insufficient_Memory = "InsufficientMemory",
}

// The text that the oracle prints for an evaluation.
eval_text :: proc(value: bool, err: Error) -> string {
	if err != .None {
		return fmt.tprintf("Err(%s)", error_debug_names[err])
	}
	return fmt.tprintf("Ok(%v)", value)
}

// The synthetic delta function: an error for index 0xDEAD, else a delta
// computed from the index's low byte.
delta_synth :: proc(index: u32, _: ^Store_Deltas) -> (delta: f64, err: Error) {
	if index == 0xDEAD {
		return 0, .Invalid_Operation
	}
	return f64(index & 0xFF) * 0.25 - 4.0, .None
}

// A variation store of one axis, one region peaking at 1.0, and one delta set
// (0, 0) of delta 1.
synth_store := [32]u8 {
	0,
	1,
	0,
	0,
	0,
	12,
	0,
	1,
	0,
	0,
	0,
	22, // ItemVariationStore.
	0,
	1,
	0,
	1,
	0,
	0,
	0x40,
	0,
	0x40,
	0, // One axis and one region.
	0,
	1,
	0,
	1,
	0,
	1,
	0,
	0,
	0,
	1, // One delta of 1.
}

// Values each axis takes in the grid, as F2Dot14 bits.
GRID_VALUES :: [9]i16{-16384, -8192, -1, 1, 4096, 8192, 12288, 16383, 16384}

// The coordinates every evaluation visits for `n` axes: none, all zero,
// each of the first four axes at each grid value (the others zero), and
// all at -1 and at 1. In temp memory.
coords_grid :: proc(n: int) -> [][]font_types.F2_Dot14 {
	out := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	append(&out, []font_types.F2_Dot14{})
	append(&out, make([]font_types.F2_Dot14, n, context.temp_allocator))
	for axis in 0 ..< min(n, 4) {
		for v in GRID_VALUES {
			c := make([]font_types.F2_Dot14, n, context.temp_allocator)
			c[axis] = font_types.F2_Dot14(v)
			append(&out, c)
		}
	}
	if n > 0 {
		ones := make([]font_types.F2_Dot14, n, context.temp_allocator)
		minus_ones := make([]font_types.F2_Dot14, n, context.temp_allocator)
		for i in 0 ..< n {
			ones[i] = font_types.F2_Dot14(16384)
			minus_ones[i] = font_types.F2_Dot14(-16384)
		}
		append(&out, ones)
		append(&out, minus_ones)
	}
	return out[:]
}

// What is evaluated with each delta function: a condition, a condition set
// or a lookup condition record.
Evaluated :: union {
	^Condition,
	^Condition_Set,
	Evaluated_Record,
}

Evaluated_Record :: struct {
	record: Lookup_Condition_Record,
	data:   Font_Data,
}

evaluated_eval :: proc(
	e: Evaluated,
	coords: []font_types.F2_Dot14,
	delta: proc(index: u32, data: ^Store_Deltas) -> (delta: f64, err: Error),
	data: ^Store_Deltas,
) -> string {
	switch v in e {
	case ^Condition:
		return eval_text(condition_evaluate(v, coords, delta, data))
	case ^Condition_Set:
		return eval_text(condition_set_evaluate(v, coords, delta, data))
	case Evaluated_Record:
		return eval_text(lookup_condition_record_evaluate(v.record, v.data, coords, delta, data))
	}
	return ""
}

// Evaluations with the three delta functions.
three_text :: proc(store: ^Item_Variation_Store, coords: []font_types.F2_Dot14, e: Evaluated) -> string {
	deltas := store_deltas(store, coords)
	return fmt.tprintf(
		"zero %s synth %s store %s",
		evaluated_eval(e, coords, delta_zero, &deltas),
		evaluated_eval(e, coords, delta_synth, &deltas),
		evaluated_eval(e, coords, store_deltas_call, &deltas),
	)
}

// ---- Device and VariationIndex ----

dump_device_case :: proc(d: ^Golden_Dump, bytes_: []u8) {
	data := Font_Data{bytes_}
	if dovi, err := font_read_read(Device_Or_Variation_Index, data); err != nil {
		golden_line(d, " dovi error %s", err_text(err))
	} else {
		switch &v in dovi {
		case Device:
			r := device_min_byte_range(&v)
			golden_line(d, " dovi Device min %d..%d", r.start, r.end)
		case Variation_Index:
			r := variation_index_min_byte_range(&v)
			golden_line(d, " dovi VariationIndex min %d..%d", r.start, r.end)
		}
	}
	if dev, err := font_read_read(Device, data); err != nil {
		golden_line(d, " device error %s", err_text(err))
	} else {
		r := device_min_byte_range(&dev)
		golden_line(
			d,
			" device start %d end %d format %s min %d..%d min_bytes %d words %s",
			device_start_size(&dev),
			device_end_size(&dev),
			delta_format_debug_names[device_delta_format(&dev)],
			r.start,
			r.end,
			len(device_min_table_bytes(&dev)),
			be_list_text(device_delta_value(&dev)),
		)
		values := strings.builder_make(context.temp_allocator)
		it := device_iter(&dev)
		n := 0
		for n < 1000 {
			v := device_iter_next(&it) or_break
			if n > 0 {
				strings.write_byte(&values, ',')
			}
			fmt.sbprintf(&values, "%d", v)
			n += 1
		}
		golden_line(d, " device iter %d [%s]", n, strings.to_string(values))
		ppems := make([dynamic]u16, context.temp_allocator)
		for p in 0 ..= 70 {
			append(&ppems, u16(p))
		}
		start, end := device_start_size(&dev), device_end_size(&dev)
		for p in ([?]u16{start - 1, start, end, end + 1, max(u16)}) {
			if !slice.contains(ppems[:], p) {
				append(&ppems, p)
			}
		}
		parts := strings.builder_make(context.temp_allocator)
		first := true
		for p in ppems {
			v := device_delta_for_ppem(&dev, p)
			if v == 0 {
				continue
			}
			if !first {
				strings.write_byte(&parts, ' ')
			}
			first = false
			fmt.sbprintf(&parts, "%d=%d", p, v)
		}
		golden_line(d, " device ppem [%s]", strings.to_string(parts))
	}
	if vi, err := font_read_read(Variation_Index, data); err != nil {
		golden_line(d, " variation_index error %s", err_text(err))
	} else {
		r := variation_index_min_byte_range(&vi)
		index := delta_set_index_from_variation_index(vi)
		golden_line(
			d,
			" variation_index outer %d inner %d format %s min %d..%d delta_set %d:%d",
			variation_index_delta_set_outer_index(&vi),
			variation_index_delta_set_inner_index(&vi),
			delta_format_debug_names[variation_index_delta_format(&vi)],
			r.start,
			r.end,
			index.outer,
			index.inner,
		)
	}
}

// ---- conditions ----

offsets24_text :: proc(offsets: []font_types.Big_Endian(font_types.Offset24)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for o, i in offsets {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "%d", font_types.offset24_to_u32(font_types.big_endian_get(o)))
	}
	return strings.to_string(b)
}

condition_text :: proc(c_: ^Condition) -> string {
	r := condition_min_byte_range(c_)
	head := fmt.tprintf(
		"format %d min %d..%d min_bytes %d",
		condition_format(c_),
		r.start,
		r.end,
		len(condition_min_table_bytes(c_)),
	)
	switch &c_ in c_ {
	case Condition_Format1:
		return fmt.tprintf(
			"%s axis %d min %d max %d",
			head,
			condition_format1_axis_index(&c_),
			i16(condition_format1_filter_range_min_value(&c_)),
			i16(condition_format1_filter_range_max_value(&c_)),
		)
	case Condition_Format2:
		return fmt.tprintf(
			"%s default %d var_index 0x%08x",
			head,
			condition_format2_default_value(&c_),
			condition_format2_var_index(&c_),
		)
	case Condition_Format3:
		return fmt.tprintf(
			"%s count %d offsets [%s]",
			head,
			condition_format3_condition_count(&c_),
			offsets24_text(condition_format3_condition_offsets(&c_)),
		)
	case Condition_Format4:
		return fmt.tprintf(
			"%s count %d offsets [%s]",
			head,
			condition_format4_condition_count(&c_),
			offsets24_text(condition_format4_condition_offsets(&c_)),
		)
	case Condition_Format5:
		return fmt.tprintf("%s offset %d", head, font_types.offset24_to_u32(condition_format5_condition_offset(&c_)))
	}
	return head
}

Condition_Result :: struct {
	value: Condition,
	err:   Read_Error,
}

// A condition and its children, `depth` levels down.
dump_condition :: proc(d: ^Golden_Dump, indent: string, c_: ^Condition, depth: int) {
	golden_line(d, "%scondition %s", indent, condition_text(c_))
	if depth == 0 {
		return
	}
	child_indent := fmt.tprintf("%s ", indent)
	children := make([dynamic]Condition_Result, context.temp_allocator)
	switch &c_ in c_ {
	case Condition_Format3:
		conditions := condition_format3_conditions(&c_)
		it := array_of_offsets_iter(&conditions)
		for value, err in array_of_offsets_iter_next(&it) {
			append(&children, Condition_Result{value, err})
		}
	case Condition_Format4:
		conditions := condition_format4_conditions(&c_)
		it := array_of_offsets_iter(&conditions)
		for value, err in array_of_offsets_iter_next(&it) {
			append(&children, Condition_Result{value, err})
		}
	case Condition_Format5:
		value, err := condition_format5_condition(&c_)
		append(&children, Condition_Result{value, err})
	case Condition_Format1, Condition_Format2:
	}
	for &child, i in children {
		if child.err != nil {
			golden_line(d, "%schild %d error %s", child_indent, i, err_text(child.err))
		} else {
			golden_line(d, "%schild %d", child_indent, i)
			dump_condition(d, child_indent, &child.value, depth - 1)
		}
	}
}

dump_condition_case :: proc(d: ^Golden_Dump, bytes_: []u8, store: ^Item_Variation_Store) {
	c, err := font_read_read(Condition, Font_Data{bytes_})
	if err != nil {
		golden_line(d, " condition error %s", err_text(err))
		return
	}
	dump_condition(d, " ", &c, 2)
	for coords in coords_grid(2) {
		golden_line(d, " at %s %s", coords_text(coords), three_text(store, coords, &c))
	}
}

dump_condition_set :: proc(d: ^Golden_Dump, indent: string, set: ^Condition_Set) {
	r := condition_set_min_byte_range(set)
	offs := strings.builder_make(context.temp_allocator)
	for o, i in condition_set_condition_offsets(set) {
		if i > 0 {
			strings.write_byte(&offs, ',')
		}
		fmt.sbprintf(&offs, "%d", u32(font_types.big_endian_get(o)))
	}
	golden_line(
		d,
		"%scondition_set count %d min %d..%d min_bytes %d offsets [%s]",
		indent,
		condition_set_condition_count(set),
		r.start,
		r.end,
		len(condition_set_min_table_bytes(set)),
		strings.to_string(offs),
	)
	child_indent := fmt.tprintf("%s ", indent)
	conditions := condition_set_conditions(set)
	it := array_of_offsets_iter(&conditions)
	for i := 0;; i += 1 {
		c, err := array_of_offsets_iter_next(&it) or_break
		if err != nil {
			golden_line(d, "%smember %d error %s", child_indent, i, err_text(err))
		} else {
			golden_line(d, "%smember %d", child_indent, i)
			dump_condition(d, child_indent, &c, 1)
		}
	}
}

dump_condition_set_case :: proc(d: ^Golden_Dump, bytes_: []u8, store: ^Item_Variation_Store) {
	set, err := font_read_read(Condition_Set, Font_Data{bytes_})
	if err != nil {
		golden_line(d, " condition_set error %s", err_text(err))
		return
	}
	dump_condition_set(d, " ", &set)
	for coords in coords_grid(2) {
		golden_line(d, " at %s %s", coords_text(coords), three_text(store, coords, &set))
	}
}

// ---- FeatureVariations ----

// Feature indices whose lookup variations are applied: 0 to 4, and every
// lookup variation record's. In temp memory.
feature_indices :: proc(fv: ^Feature_Variations) -> []u16 {
	out := make([dynamic]u16, context.temp_allocator)
	append(&out, 0, 1, 2, 3, 4)
	if records, ok := feature_variations_lookup_variation_records(fv); ok {
		for r in records {
			index := lookup_variation_record_feature_index(r)
			if !slice.contains(out[:], index) {
				append(&out, index)
			}
		}
	}
	return out[:]
}

lookups_100_101 :: proc() -> [dynamic]u16 {
	lookups := make([dynamic]u16, context.temp_allocator)
	append(&lookups, 100, 101)
	return lookups
}

dump_feature_variations :: proc(d: ^Golden_Dump, fv: ^Feature_Variations, axes: int, store: ^Item_Variation_Store) {
	data := feature_variations_offset_data(fv)
	r := feature_variations_min_byte_range(fv)
	version := feature_variations_version(fv)
	golden_line(
		d,
		" fv version %d.%d records %d min %d..%d min_bytes %d lookup_variation_record_count %s",
		version.major,
		version.minor,
		feature_variations_feature_variation_record_count(fv),
		r.start,
		r.end,
		len(feature_variations_min_table_bytes(fv)),
		opt_text(testkit.maybe(feature_variations_lookup_variation_record_count(fv))),
	)
	for rec, i in feature_variations_feature_variation_records(fv) {
		golden_line(
			d,
			" record %d condition_set %d substitution %d",
			i,
			u32(feature_variation_record_condition_set_offset(rec).offset),
			u32(feature_variation_record_feature_table_substitution_offset(rec).offset),
		)
		if set, err, found := feature_variation_record_condition_set(rec, data); !found {
			golden_line(d, "  condition_set null")
		} else if err != nil {
			golden_line(d, "  condition_set error %s", err_text(err))
		} else {
			dump_condition_set(d, "  ", &set)
		}
		if fts, err, found := feature_variation_record_feature_table_substitution(rec, data); !found {
			golden_line(d, "  substitution null")
		} else if err != nil {
			golden_line(d, "  substitution error %s", err_text(err))
		} else {
			fr := feature_table_substitution_min_byte_range(&fts)
			v := feature_table_substitution_version(&fts)
			golden_line(
				d,
				"  substitution version %d.%d count %d min %d..%d min_bytes %d",
				v.major,
				v.minor,
				feature_table_substitution_substitution_count(&fts),
				fr.start,
				fr.end,
				len(feature_table_substitution_min_table_bytes(&fts)),
			)
			for sub, k in feature_table_substitution_substitutions(&fts) {
				alt: string
				if f, alt_err := feature_table_substitution_record_alternate_feature(
					sub,
					feature_table_substitution_offset_data(&fts),
				); alt_err != nil {
					alt = fmt.tprintf("error %s", err_text(alt_err))
				} else {
					alt = fmt.tprintf(
						"params %d lookups %d %s",
						u32(layout_feature_feature_params_offset(&f).offset),
						layout_feature_lookup_index_count(&f),
						be_list_text(layout_feature_lookup_list_indices(&f)),
					)
				}
				golden_line(
					d,
					"   sub %d feature %d offset %d %s",
					k,
					feature_table_substitution_record_feature_index(sub),
					u32(feature_table_substitution_record_alternate_feature_offset(sub)),
					alt,
				)
			}
		}
	}
	if records, ok := feature_variations_lookup_variation_records(fv); !ok {
		golden_line(d, " lookup_variation_records None")
	} else {
		golden_line(d, " lookup_variation_records Some(%d)", len(records))
		for lvr, i in records {
			golden_line(
				d,
				"  lvr %d feature %d offset %d",
				i,
				lookup_variation_record_feature_index(lvr),
				u32(lookup_variation_record_feature_lookups_offset(lvr)),
			)
			fl, fl_err := lookup_variation_record_feature_lookups(lvr, data)
			if fl_err != nil {
				golden_line(d, "   feature_lookups error %s", err_text(fl_err))
				continue
			}
			fr := feature_lookups_min_byte_range(&fl)
			v := feature_lookups_version(&fl)
			flags := strings.builder_make(context.temp_allocator)
			feature_lookups_flags_debug_format(&flags, feature_lookups_flags(&fl))
			golden_line(
				d,
				"   feature_lookups version %d.%d flags %s bits %d count %d min %d..%d min_bytes %d",
				v.major,
				v.minor,
				strings.to_string(flags),
				transmute(u16)feature_lookups_flags(&fl),
				feature_lookups_lookup_condition_count(&fl),
				fr.start,
				fr.end,
				len(feature_lookups_min_table_bytes(&fl)),
			)
			fl_data := feature_lookups_offset_data(&fl)
			for rec, k in feature_lookups_lookup_condition_records(&fl) {
				golden_line(
					d,
					"    lcr %d condition %d list %d",
					k,
					u32(lookup_condition_record_condition_offset(rec).offset),
					u32(lookup_condition_record_lookup_index_list_offset(rec)),
				)
				if c, err, found := lookup_condition_record_condition(rec, fl_data); !found {
					golden_line(d, "     condition null")
				} else if err != nil {
					golden_line(d, "     condition error %s", err_text(err))
				} else {
					dump_condition(d, "     ", &c, 1)
				}
				if list, err := lookup_condition_record_lookup_index_list(rec, fl_data); err != nil {
					golden_line(d, "     list error %s", err_text(err))
				} else {
					lr := lookup_index_list_min_byte_range(&list)
					golden_line(
						d,
						"     list count %d min %d..%d %s",
						lookup_index_list_lookup_index_count(&list),
						lr.start,
						lr.end,
						be_list_text(lookup_index_list_lookup_indices(&list)),
					)
				}
				for coords in coords_grid(axes) {
					golden_line(
						d,
						"     at %s %s",
						coords_text(coords),
						three_text(store, coords, Evaluated_Record{rec, fl_data}),
					)
				}
			}
		}
	}
	variations, has_variations := feature_variations_lookup_variations(fv)
	golden_line(d, " lookup_variations %s", "Some" if has_variations else "None")
	features := feature_indices(fv)
	if has_variations {
		for f in features {
			lookups := lookups_100_101()
			added := lookup_variations_add_all(&variations, f, &lookups)
			golden_line(d, " add_all %d %v %s", f, added, list_text(lookups[:]))
		}
	}
	for coords in coords_grid(axes) {
		deltas := store_deltas(store, coords)
		golden_line(
			d,
			" at %s index %s zero %s synth %s store %s",
			coords_text(coords),
			opt_text(feature_variations_index_for_coords(fv, coords)),
			opt_text(feature_variations_index_for_coords_with_delta(fv, coords, delta_zero, &deltas)),
			opt_text(feature_variations_index_for_coords_with_delta(fv, coords, delta_synth, &deltas)),
			opt_text(feature_variations_index_for_coords_with_delta(fv, coords, store_deltas_call, &deltas)),
		)
		if has_variations {
			for f in features {
				parts := strings.builder_make(context.temp_allocator)
				Which :: struct {
					name:  string,
					delta: proc(index: u32, data: ^Store_Deltas) -> (delta: f64, err: Error),
				}
				whiches := [3]Which{{"zero", delta_zero}, {"synth", delta_synth}, {"store", store_deltas_call}}
				for w, i in whiches {
					lookups := lookups_100_101()
					applied := lookup_variations_apply(&variations, f, coords, &lookups, w.delta, &deltas)
					if i > 0 {
						strings.write_byte(&parts, ' ')
					}
					fmt.sbprintf(&parts, "%s %v %s", w.name, applied, list_text(lookups[:]))
				}
				golden_line(d, "  apply %d %s", f, strings.to_string(parts))
			}
		}
	}
}

dump_feature_variations_case :: proc(d: ^Golden_Dump, bytes_: []u8, store: ^Item_Variation_Store) {
	fv, err := font_read_read(Feature_Variations, Font_Data{bytes_})
	if err != nil {
		golden_line(d, " fv error %s", err_text(err))
		return
	}
	dump_feature_variations(d, &fv, 2, store)
}

// ---- the font dump ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	it := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err := font_ref_fonts_next(&it) or_break
		if err != nil {
			golden_line(d, "font %d error %s", i, err_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		// fvar's axisCount, at byte 8 of its header.
		axes: Maybe(u32)
		if fvar, found := font_ref_table_data(&font, tag_make("fvar")); found {
			if count, count_err := font_data_read_at(fvar, u16, 8); count_err == nil {
				axes = u32(count)
			}
		}
		golden_line(d, "axes %s", opt_text(axes))
		store, has_store := gdef_store(d, &font)
		for table in ([?]string{"GSUB", "GPOS"}) {
			dump_layout(d, &font, table, int(axes.? or_else 0), &store if has_store else nil)
		}
	}
}

// GDEF's item variation store (version 1.3, a 32-bit offset at byte 14).
gdef_store :: proc(d: ^Golden_Dump, font: ^Font_Ref) -> (store: Item_Variation_Store, ok: bool) {
	data, found := font_ref_table_data(font, tag_make("GDEF"))
	if !found {
		golden_line(d, "gdef missing")
		return
	}
	version, version_err := font_data_read_at(data, u32, 0)
	if version_err != nil {
		golden_line(d, "gdef error %s", err_text(version_err))
		return
	}
	if version < 0x0001_0003 {
		golden_line(d, "gdef version 0x%08x no store", version)
		return
	}
	off, off_err := font_data_read_at(data, u32, 14)
	if off_err != nil {
		golden_line(d, "gdef store error %s", err_text(off_err))
		return
	}
	if off == 0 {
		golden_line(d, "gdef store null")
		return
	}
	err: Read_Error
	store, err = offset_resolve(font_types.Offset32(off), Item_Variation_Store, data)
	if err != nil {
		golden_line(d, "gdef store error %s", err_text(err))
		return {}, false
	}
	golden_line(d, "gdef store %d", off)
	return store, true
}

dump_layout :: proc(d: ^Golden_Dump, font: ^Font_Ref, table: string, axes: int, store: ^Item_Variation_Store) {
	data, found := font_ref_table_data(font, tag_make(table))
	if !found {
		golden_line(d, "%s missing", table)
		return
	}
	version, version_err := font_data_read_at(data, u32, 0)
	if version_err != nil {
		golden_line(d, "%s error %s", table, err_text(version_err))
		return
	}
	if version < 0x0001_0001 {
		golden_line(d, "%s version 0x%08x no feature variations", table, version)
		return
	}
	off, off_err := font_data_read_at(data, u32, 10)
	if off_err != nil {
		golden_line(d, "%s feature_variations error %s", table, err_text(off_err))
		return
	}
	if off == 0 {
		golden_line(d, "%s feature_variations null", table)
		return
	}
	fv, err := offset_resolve(font_types.Offset32(off), Feature_Variations, data)
	if err != nil {
		golden_line(d, "%s feature_variations error %s", table, err_text(err))
		return
	}
	golden_line(d, "%s feature_variations %d", table, off)
	dump_feature_variations(d, &fv, axes, store)
}

@(test)
port__tables__layout__feature_variations_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("layout-03/%s.layout-var.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

// ---- synthesized tables ----

Synth_Case :: struct {
	kind:  string,
	name:  string,
	bytes: []u8,
}

// The order the oracle writes its case kinds in, with their counts.
SYNTH_KINDS :: [4]string{"device", "condition", "condition_set", "feature_variations"}
SYNTH_COUNTS :: [4]int{16, 32, 9, 38}

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

@(test)
port__tables__layout__synthesized_variation_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/layout-03/synth.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(golden)
	cases := make([dynamic]Synth_Case)
	defer {
		for c in cases {
			delete(c.bytes)
		}
		delete(cases)
	}
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "case ") {
			continue
		}
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "bad case line: %s", line) {
			return
		}
		bytes, hex_err := hex.decode(transmute([]u8)fields[3])
		if !testing.expectf(t, hex_err == nil, "bad case hex: %s", line) {
			return
		}
		append(&cases, Synth_Case{kind = fields[1], name = fields[2], bytes = bytes})
	}

	store, store_err := font_read_read(Item_Variation_Store, Font_Data{synth_store[:]})
	if !testing.expect(t, store_err == nil, "the synthetic store") {
		return
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	golden_line(&d, "store %s", hex_text(synth_store[:]))
	kinds, counts := SYNTH_KINDS, SYNTH_COUNTS
	for kind, k in kinds {
		n := 0
		for c in cases {
			if c.kind != kind {
				continue
			}
			n += 1
			golden_line(&d, "case %s %s %s", c.kind, c.name, hex_text(c.bytes))
			switch kind {
			case "device":
				dump_device_case(&d, c.bytes)
			case "condition":
				dump_condition_case(&d, c.bytes, &store)
			case "condition_set":
				dump_condition_set_case(&d, c.bytes, &store)
			case "feature_variations":
				dump_feature_variations_case(&d, c.bytes, &store)
			}
		}
		testing.expectf(t, n == counts[k], "%s: %d cases", kind, n)
		switch kind {
		case "device":
			dev := device_default()
			it := device_iter(&dev)
			count := 0
			for _ in device_iter_next(&it) {
				count += 1
			}
			golden_line(
				&d,
				"default device start %d end %d format %s iter %d",
				device_start_size(&dev),
				device_end_size(&dev),
				delta_format_debug_names[device_delta_format(&dev)],
				count,
			)
			vi := variation_index_default()
			golden_line(
				&d,
				"default variation_index outer %d inner %d format %s",
				variation_index_delta_set_outer_index(&vi),
				variation_index_delta_set_inner_index(&vi),
				delta_format_debug_names[variation_index_delta_format(&vi)],
			)
		case "condition":
			c := condition_default()
			golden_line(&d, "default condition %s", condition_text(&c))
			golden_line(
				&d,
				"default condition at [] %s",
				eval_text(condition_evaluate(&c, nil, delta_zero, &Store_Deltas{})),
			)
		case "feature_variations":
			fv := feature_variations_default()
			golden_line(
				&d,
				"default feature_variations records %d index %s",
				feature_variations_feature_variation_record_count(&fv),
				opt_text(feature_variations_index_for_coords(&fv, nil)),
			)
		}
		free_all(context.temp_allocator)
	}
	golden_expect(t, "layout-03/synth.txt", strings.to_string(d.text))
}
