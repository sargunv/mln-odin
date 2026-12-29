#+test
#+private file
package mln_third_party_read_fonts

// The golden tests build the text that the oracle writes, through this package,
// and compare it with `testdata/aat-01/` (`golden_expect`).

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
be_u16s :: proc(b: ^[dynamic]u8, values: ..u16) {
	for v in values {
		append(b, u8(v >> 8), u8(v))
	}
}

be_i16s :: proc(b: ^[dynamic]u8, values: ..i16) {
	for v in values {
		be_u16s(b, u16(v))
	}
}

be_u32s :: proc(b: ^[dynamic]u8, values: ..u32) {
	for v in values {
		append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
	}
}

be_bytes :: proc(b: ^[dynamic]u8, values: ..u8) {
	append(b, ..values)
}

// ---- aat ----

@(test)
port__tables__aat__tests__lookup_format_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		0, // format
		0,
		2,
		4,
		6,
		8,
		10,
		12,
		14,
		16, // maps all glyphs to gid * 2
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	lookup, err := font_read_read(Lookup_U16, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	for gid in u16(0) ..= 8 {
		value, value_err := typed_lookup_value(&lookup, gid)
		testing.expect_value(t, value_err, nil)
		testing.expect_value(t, value, gid * 2)
	}
	_, value_err := typed_lookup_value(&lookup, 9)
	testing.expect(t, value_err != nil)
}

// Taken from example 2 at https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html
@(test)
port__tables__aat__tests__lookup_format_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		2, // format
		6, // unit size (6 bytes)
		3, // number of units
		12, // search range
		1, // entry selector
		6, // range shift
		22,
		20,
		4, // First segment, mapping glyphs 20 through 22 to class 4
		24,
		23,
		5, // Second segment, mapping glyph 23 and 24 to class 5
		28,
		25,
		6, // Third segment, mapping glyphs 25 through 28 to class 6
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	lookup, err := font_read_read(Lookup_U16, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	Expected :: struct {
		first, last: u16,
		class:       u16,
	}
	expected := [?]Expected{{20, 22, 4}, {23, 24, 5}, {25, 28, 6}}
	for e in expected {
		for gid in e.first ..= e.last {
			value, value_err := typed_lookup_value(&lookup, gid)
			testing.expect_value(t, value_err, nil)
			testing.expect_value(t, value, e.class)
		}
	}
	for fail in ([?]u16{0, 10, 19, 29, 0xFFFF}) {
		_, value_err := typed_lookup_value(&lookup, fail)
		testing.expect(t, value_err != nil)
	}
}

@(test)
port__tables__aat__tests__lookup_format_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		4, // format
		6, // unit size (6 bytes)
		3, // number of units
		12, // search range
		1, // entry selector
		6, // range shift
		22,
		20,
		30, // First segment, mapping glyphs 20 through 22 to mapped data at offset 30
		24,
		23,
		36, // Second segment, mapping glyph 23 and 24 to mapped data at offset 36
		28,
		25,
		40, // Third segment, mapping glyphs 25 through 28 to mapped data at offset 40
		// mapped data
		3,
		2,
		1,
		100,
		150,
		8,
		6,
		7,
		9,
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	lookup, err := font_read_read(Lookup_U16, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	expected := [?][2]u16{{20, 3}, {21, 2}, {22, 1}, {23, 100}, {24, 150}, {25, 8}, {26, 6}, {27, 7}, {28, 9}}
	for e in expected {
		in_glyph, out_glyph := e[0], e[1]
		value, value_err := typed_lookup_value(&lookup, in_glyph)
		testing.expect_value(t, value_err, nil)
		testing.expect_value(t, value, out_glyph)
	}
	for fail in ([?]u16{0, 10, 19, 29, 0xFFFF}) {
		_, value_err := typed_lookup_value(&lookup, fail)
		testing.expect(t, value_err != nil)
	}
}

// Taken from example 1 at https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html
@(test)
port__tables__aat__tests__lookup_format_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		6, // format
		4, // unit size (4 bytes)
		4, // number of units
		16, // search range
		2, // entry selector
		0, // range shift
		50,
		600, // Input glyph 50 maps to glyph 600
		51,
		601, // Input glyph 51 maps to glyph 601
		201,
		602, // Input glyph 201 maps to glyph 602
		202,
		900, // Input glyph 202 maps to glyph 900
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	lookup, err := font_read_read(Lookup_U16, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	expected := [?][2]u16{{50, 600}, {51, 601}, {201, 602}, {202, 900}}
	for e in expected {
		in_glyph, out_glyph := e[0], e[1]
		value, value_err := typed_lookup_value(&lookup, in_glyph)
		testing.expect_value(t, value_err, nil)
		testing.expect_value(t, value, out_glyph)
	}
	for fail in ([?]u16{0, 10, 49, 52, 203, 0xFFFF}) {
		_, value_err := typed_lookup_value(&lookup, fail)
		testing.expect(t, value_err != nil)
	}
}

@(test)
port__tables__aat__tests__lookup_format_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		8, // format
		201, // first glyph
		7, // glyph count
		3,
		8,
		2,
		9,
		1,
		200,
		60, // glyphs 201..209 mapped to these values
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	lookup, err := font_read_read(Lookup_U16, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	expected := words[3:]
	for gid, i in u16(201) ..< 209 {
		if i >= len(expected) {
			break
		}
		value, value_err := typed_lookup_value(&lookup, gid)
		testing.expect_value(t, value_err, nil)
		testing.expect_value(t, value, expected[i])
	}
	for fail in ([?]u16{0, 10, 200, 210, 0xFFFF}) {
		_, value_err := typed_lookup_value(&lookup, fail)
		testing.expect(t, value_err != nil)
	}
}

@(test)
port__tables__aat__tests__lookup_format_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := [?]u16 {
		10, // format
		4, // unit size, use 4 byte values
		201, // first glyph
		7, // glyph count
	}
	// glyphs 201..209 mapped to these values
	mapped := [?]u32{3, 8, 2902384, 9, 1, max(u32), 60}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..words[:])
	be_u32s(&buf, ..mapped[:])
	lookup, err := font_read_read(Lookup_U32, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	for gid, i in u16(201) ..< 209 {
		if i >= len(mapped) {
			break
		}
		value, value_err := typed_lookup_value(&lookup, gid)
		testing.expect_value(t, value_err, nil)
		testing.expect_value(t, value, mapped[i])
	}
	for fail in ([?]u16{0, 10, 200, 210, 0xFFFF}) {
		_, value_err := typed_lookup_value(&lookup, fail)
		testing.expect(t, value_err != nil)
	}
}

@(test)
port__tables__aat__tests__extended_state_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	header := [?]u32 {
		6, // number of classes
		20, // byte offset to class table
		56, // byte offset to state array
		92, // byte offset to entry array
		0, // padding
	}
	class_table := [?]u16 {
		6, // format
		4, // unit size (4 bytes)
		5, // number of units
		16, // search range
		2, // entry selector
		0, // range shift
		50,
		4, // Input glyph 50 maps to class 4
		51,
		4, // Input glyph 51 maps to class 4
		80,
		5, // Input glyph 80 maps to class 5
		201,
		4, // Input glyph 201 maps to class 4
		202,
		4, // Input glyph 202 maps to class 4
		~u16(0),
		~u16(0),
	}
	state_array := [18]u16{0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 2, 1}
	entry_table := [12]u16{0, 0, max(u16), max(u16), 2, 0, max(u16), max(u16), 0, 0, max(u16), 0}
	buf: [dynamic]u8
	defer delete(buf)
	be_u32s(&buf, ..header[:])
	be_u16s(&buf, ..class_table[:])
	be_u16s(&buf, ..state_array[:])
	be_u16s(&buf, ..entry_table[:])
	table, err := font_read_read(Extended_State_Table(Contextual_Data), Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	// check class lookups
	classes: [3]u16
	for gid, i in ([?]u32{50, 80, 201}) {
		class, class_err := extended_state_table_class(&table, font_types.Glyph_Id(gid))
		if !testing.expect_value(t, class_err, nil) {
			return
		}
		classes[i] = class
	}
	class_50, class_80, class_201 := classes[0], classes[1], classes[2]
	testing.expect_value(t, class_50, 4)
	testing.expect_value(t, class_80, 5)
	testing.expect_value(t, class_201, 4)
	// initial state
	entry, entry_err := extended_state_table_entry(&table, 0, 4)
	if !testing.expect_value(t, entry_err, nil) {
		return
	}
	testing.expect_value(t, entry.new_state, 0)
	testing.expect_value(t, font_types.big_endian_get(entry.payload.current_index), ~u16(0))
	// entry (state 0, class 5) should transition to state 2
	entry, entry_err = extended_state_table_entry(&table, 0, 5)
	if !testing.expect_value(t, entry_err, nil) {
		return
	}
	testing.expect_value(t, entry.new_state, 2)
	// from state 2, we transition back to state 0 when class is not 5
	// this also enables an action (payload.current_index != -1)
	entry, entry_err = extended_state_table_entry(&table, 2, 4)
	if !testing.expect_value(t, entry_err, nil) {
		return
	}
	testing.expect_value(t, entry.new_state, 0)
	testing.expect_value(t, font_types.big_endian_get(entry.payload.current_index), 0)
}

Contextual_Data :: struct {
	_mark_index:   font_types.Big_Endian(u16),
	current_index: font_types.Big_Endian(u16),
}

#assert(size_of(Contextual_Data) == 4)

// Take from example at <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6kern.html>
// with class table trimmed to 4 glyphs
@(test)
port__tables__aat__tests__state_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	header := [?]u16 {
		7, // number of classes
		10, // byte offset to class table
		18, // byte offset to state array
		40, // byte offset to entry array
		64, // byte offset to value array (unused here)
	}
	class_table := [?]u16 {
		3, // first glyph
		4, // number of glyphs
	}
	classes := [?]u8{1, 2, 3, 4}
	state_array := [22]u8 {
		2,
		0,
		0,
		2,
		1,
		0,
		0,
		2,
		0,
		0,
		2,
		1,
		0,
		0,
		2,
		3,
		3,
		2,
		3,
		4,
		5,
		0, // padding
	}
	entry_table := [10]u16 {
		// The first column are offsets from the beginning of the state
		// table to some position in the state array
		18,
		0x8112,
		32,
		0x8112,
		18,
		0x0000,
		32,
		0x8114,
		18,
		0x8116,
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..header[:])
	be_u16s(&buf, ..class_table[:])
	be_bytes(&buf, ..classes[:])
	be_bytes(&buf, ..state_array[:])
	be_u16s(&buf, ..entry_table[:])
	table, err := font_read_read(State_Table(No_Payload), Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	// check class lookups
	for i in u8(0) ..< 4 {
		class, class_err := state_table_class(&table, font_types.Glyph_Id16(u16(i) + 3))
		testing.expect_value(t, class_err, nil)
		testing.expect_value(t, class, i + 1)
	}
	// (state, class) -> (new_state, flags)
	Case :: struct {
		state:     i32,
		class:     u8,
		new_state: i32,
		flags:     u16,
	}
	cases := [?]Case{{0, 4, 2, 0x8112}, {2, 1, 2, 0x8114}, {1, 3, 0, 0x0000}, {2, 5, 0, 0x8116}}
	for c in cases {
		state, class, new_state, flags := c.state, c.class, c.new_state, c.flags
		entry, entry_err := state_table_entry(&table, state, class)
		if !testing.expect_value(t, entry_err, nil) {
			continue
		}
		testing.expectf(
			t,
			entry.new_state == new_state,
			"state %d, class %d should map to new state %d (got %d)",
			state,
			class,
			new_state,
			entry.new_state,
		)
		testing.expectf(
			t,
			entry.flags == flags,
			"state %d, class %d should map to flags 0x%X (got 0x%X)",
			state,
			class,
			flags,
			entry.flags,
		)
	}
}

// A legacy ('kern'/'mort') entry whose newState byte offset points before
// the state array resolves to a negative state index (Apple's
// pre-initial-state rows) and must be returned, not rejected.
@(test)
port__tables__aat__tests__legacy_negative_new_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	header := [?]u16 {
		7, // number of classes
		10, // byte offset to class table
		18, // byte offset to state array
		40, // byte offset to entry array
		64, // byte offset to value array (unused here)
	}
	class_table := [?]u16 {
		3, // first glyph
		4, // number of glyphs
	}
	classes := [?]u8{1, 2, 3, 4}
	// odinfmt: disable
	state_array := [22]u8 {
		2, 0, 0, 2, 1, 0, 0,
		2, 0, 0, 2, 1, 0, 0,
		2, 3, 3, 2, 3, 4, 5,
		5, // state 3, class 0 -> entry index 5 (the negative entry below)
	}
	entry_table := [12]u16 {
		18, 0x8112,
		32, 0x8112,
		18, 0x0000,
		32, 0x8114,
		18, 0x8116,
		11, 0x0000, // newStateOffset 11 < stateArrayOffset 18: (11-18)/7 = -1
	}
	// odinfmt: enable
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, ..header[:])
	be_u16s(&buf, ..class_table[:])
	be_bytes(&buf, ..classes[:])
	be_bytes(&buf, ..state_array[:])
	be_u16s(&buf, ..entry_table[:])
	table, err := font_read_read(State_Table(No_Payload), Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	entry, entry_err := state_table_entry(&table, 3, 0)
	testing.expect_value(t, entry_err, nil)
	testing.expect_value(t, entry.new_state, -1)
	// The row before the state array is the class table's and the header's bytes.
	_, entry_err = state_table_entry(&table, -1, 0)
	testing.expect_value(t, entry_err, nil)
	_, entry_err = state_table_entry(&table, -3, 0)
	testing.expect_value(t, entry_err, Read_Error(Read_Error_Out_Of_Bounds{}))
}

// ---- ankr ----

@(test)
port__tables__ankr__tests__anchor_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	// lookup table (glyph_id -> offset)
	lookup := [?]u16 {
		0, // format
		0,
		8,
		24,
		32, // offsets to anchor points
	}
	lookup_size := u32(len(lookup)) * 2
	// header
	be_u32s(&buf, 0, 0x0000000C, 12 + lookup_size)
	be_u16s(&buf, ..lookup[:])
	// glyph entry data
	expected_anchor_points := [4][]Anchor_Point_Pair {
		{{-20, 20}},
		{{42, -10}, {-200, 300}, {min(i16), max(i16)}},
		{{0, 4}},
		{{0, 0}, {64, -64}},
	}
	for entry in expected_anchor_points {
		be_u32s(&buf, u32(len(entry)))
		for x in entry {
			be_i16s(&buf, x.x, x.y)
		}
	}
	ankr, err := font_read_read(Ankr, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	anchor_points: [4][dynamic]Anchor_Point_Pair
	defer for &points in anchor_points {
		delete(points)
	}
	for gid in 0 ..< 4 {
		points, points_err := ankr_anchor_points(&ankr, font_types.Glyph_Id(u32(gid)))
		if !testing.expect_value(t, points_err, nil) {
			return
		}
		for point in points {
			append(&anchor_points[gid], Anchor_Point_Pair{ankr_anchor_point_x(point), ankr_anchor_point_y(point)})
		}
	}
	equal := true
	for expected, i in expected_anchor_points {
		equal &= slice.equal(expected, anchor_points[i][:])
	}
	testing.expect(t, equal)
}

Anchor_Point_Pair :: struct {
	x, y: i16,
}

// ---- trak ----

@(test)
port__tables__trak__tests__parse_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, trak_version(&trak), font_types.MAJOR_MINOR_VERSION_1_0)
	_, horiz_err, horiz_some := trak_horiz(&trak)
	testing.expect(t, horiz_some)
	testing.expect_value(t, horiz_err, nil)
	_, _, vert_some := trak_vert(&trak)
	testing.expect(t, !vert_some)
}

@(test)
port__tables__trak__tests__parse_tracks :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	if !testing.expect(t, horiz_some) || !testing.expect_value(t, horiz_err, nil) {
		return
	}
	track_table := track_data_track_table(&horiz)
	Track :: struct {
		track:      font_types.Fixed,
		name_index: font_types.Name_Id,
		offset:     u16,
	}
	expected_tracks := [?]Track {
		{font_types.fixed_from_i32(-1), font_types.Name_Id(256), 52},
		{font_types.fixed_from_i32(0), font_types.Name_Id(258), 60},
		{font_types.fixed_from_i32(1), font_types.Name_Id(257), 56},
	}
	tracks := make([dynamic]Track, 0, len(track_table))
	defer delete(tracks)
	for track in track_table {
		append(
			&tracks,
			Track {
				track_table_entry_track(track),
				track_table_entry_name_index(track),
				track_table_entry_offset(track),
			},
		)
	}
	testing.expect(t, slice.equal(tracks[:], expected_tracks[:]))
	expected_per_size_tracking_values := [?][2]i16{{-15, -7}, {0, 0}, {50, 20}}
	for track, i in track_table {
		if i >= len(expected_per_size_tracking_values) {
			break
		}
		expected_values := expected_per_size_tracking_values[i]
		values := per_size_values_list(track, trak_offset_data(&trak), track_data_n_sizes(&horiz))
		defer delete(values, context.allocator)
		testing.expect(t, slice.equal(values, expected_values[:]))
	}
}

@(test)
port__tables__trak__tests__parse_per_size_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	if !testing.expect(t, horiz_some) || !testing.expect_value(t, horiz_err, nil) {
		return
	}
	track_table := track_data_track_table(&horiz)
	expected_per_size_tracking_values := [?][2]i16{{-15, -7}, {0, 0}, {50, 20}}
	for track, i in track_table {
		if i >= len(expected_per_size_tracking_values) {
			break
		}
		expected_values := expected_per_size_tracking_values[i]
		values := per_size_values_list(track, trak_offset_data(&trak), track_data_n_sizes(&horiz))
		defer delete(values, context.allocator)
		testing.expect(t, slice.equal(values, expected_values[:]))
	}
}

@(test)
port__tables__trak__tests__parse_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	if !testing.expect(t, horiz_some) || !testing.expect_value(t, horiz_err, nil) {
		return
	}
	sizes := track_data_size_table(&horiz, trak_offset_data(&trak))
	if !testing.expect(t, raw_data(sizes) != nil) {
		return
	}
	size_table := make([dynamic]font_types.Fixed, 0, len(sizes))
	defer delete(size_table)
	for v in sizes {
		append(&size_table, font_types.big_endian_get(v))
	}
	expected_sizes := [?]font_types.Fixed{font_types.fixed_from_i32(12), font_types.fixed_from_i32(24)}
	testing.expect(t, slice.equal(size_table[:], expected_sizes[:]))
}

@(test)
port__tables__trak__tests__insufficient_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	// drop the last byte from the final per size value entry
	pop(&table_data)
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	if !testing.expect(t, horiz_some) || !testing.expect_value(t, horiz_err, nil) {
		return
	}
	track_table := track_data_track_table(&horiz)
	// The values for the second track will fail to parse
	expected_per_size_tracking_values := [?]Maybe([2]i16){[2]i16{-15, -7}, nil, [2]i16{50, 20}}
	for track, i in track_table {
		if i >= len(expected_per_size_tracking_values) {
			break
		}
		expected_values := expected_per_size_tracking_values[i]
		raw := track_table_entry_per_size_values(track, trak_offset_data(&trak), track_data_n_sizes(&horiz))
		expected, expected_some := expected_values.?
		testing.expect_value(t, raw_data(raw) != nil, expected_some)
		if raw_data(raw) == nil || !expected_some {
			continue
		}
		values := per_size_values_list(track, trak_offset_data(&trak), track_data_n_sizes(&horiz))
		defer delete(values, context.allocator)
		testing.expect(t, slice.equal(values, expected[:]))
	}
}

@(test)
port__tables__trak__tests__bad_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	table_data := example_track_table()
	defer delete(table_data)
	// modify offset of first track table entry to be OOB
	table_data[26] = 255
	trak, err := font_read_read(Trak, Font_Data{table_data[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	if !testing.expect(t, horiz_some) || !testing.expect_value(t, horiz_err, nil) {
		return
	}
	track_table := track_data_track_table(&horiz)
	values := track_table_entry_per_size_values(track_table[0], trak_offset_data(&trak), track_data_n_sizes(&horiz))
	testing.expect(t, raw_data(values) == nil)
}

// The track's values, one for each size; empty if they can't be read. Free with
// `delete`.
per_size_values_list :: proc(track: Track_Table_Entry, offset_data: Font_Data, n_sizes: u16) -> []i16 {
	raw := track_table_entry_per_size_values(track, offset_data, n_sizes)
	values := make([dynamic]i16, 0, len(raw))
	for v in raw {
		append(&values, font_types.big_endian_get(v))
	}
	return values[:]
}

// From <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6trak.html>
// Free with `delete`.
example_track_table :: proc() -> [dynamic]u8 {
	buf: [dynamic]u8
	// header
	be_u16s(&buf, 1, 0) // MajorMinor::VERSION_1_0
	be_u16s(&buf, 0, 12, 0, 0)
	// TrackData
	be_u16s(&buf, 3, 2)
	be_u32s(&buf, 44)
	// Three sorted TrackTableEntry records
	be_u32s(&buf, 0xFFFF0000)
	be_u16s(&buf, 256, 52)
	be_u32s(&buf, 0x00000000)
	be_u16s(&buf, 258, 60)
	be_u32s(&buf, 0x00010000)
	be_u16s(&buf, 257, 56)
	// Size subtable
	be_u32s(&buf, 0x000C0000)
	be_u32s(&buf, 0x00180000)
	// Per-size tracking data values
	be_i16s(&buf, -15, -7, 50, 20, 0, 0)
	return buf
}

// ---- feat ----

@(test)
port__tables__feat__tests__feat_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	feat_data := build_feat_example()
	defer delete(feat_data, context.allocator)
	feat, err := font_read_read(Feat, Font_Data{feat_data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	names := feat_names(&feat)
	Name_Fields :: struct {
		feature:       u16,
		n_settings:    u16,
		flags:         u16,
		name:          font_types.Name_Id,
		exclusive:     bool,
		default_index: u16,
	}
	expected_name_fields := [?]Name_Fields {
		// (feature, n_settings, flags, name, exclusive, default_index)
		{0, 1, 0, font_types.Name_Id(260), false, 0},
		{1, 1, 0, font_types.Name_Id(256), false, 0},
		{3, 3, 0x8000, font_types.Name_Id(262), true, 0},
		{6, 2, 0xC001, font_types.Name_Id(258), true, 1},
	}
	name_fields := make([dynamic]Name_Fields, 0, len(names))
	defer delete(name_fields)
	for name in names {
		append(
			&name_fields,
			Name_Fields {
				feature_name_feature(name),
				feature_name_n_settings(name),
				feature_name_feature_flags(name),
				feature_name_name_index(name),
				feature_name_is_exclusive(name),
				feature_name_default_setting_index(name),
			},
		)
	}
	testing.expect(t, slice.equal(name_fields[:], expected_name_fields[:]))
	Setting :: struct {
		setting: u16,
		name:    font_types.Name_Id,
	}
	expected_setting_names := [4][]Setting {
		{{0, font_types.Name_Id(261)}},
		{{2, font_types.Name_Id(257)}},
		{{0, font_types.Name_Id(268)}, {3, font_types.Name_Id(264)}, {4, font_types.Name_Id(265)}},
		{{0, font_types.Name_Id(259)}, {1, font_types.Name_Id(260)}},
	}
	setting_names := make([dynamic][dynamic]Setting, 0, len(names))
	defer {
		for s in setting_names {
			delete(s)
		}
		delete(setting_names)
	}
	for name in names {
		settings, settings_err := feature_name_setting_table(name, feat_offset_data(&feat))
		if !testing.expect_value(t, settings_err, nil) {
			return
		}
		list: [dynamic]Setting
		for setting in setting_name_array_settings(&settings) {
			append(&list, Setting{setting_name_setting(setting), setting_name_name_index(setting)})
		}
		append(&setting_names, list)
	}
	equal := len(expected_setting_names) == len(setting_names)
	for expected, i in expected_setting_names {
		if i >= len(setting_names) {
			break
		}
		equal &= slice.equal(expected, setting_names[i][:])
	}
	testing.expect(t, equal)
}

@(test)
port__tables__feat__tests__feat_find :: proc(t: ^testing.T) {
	testkit.begin(t)
	feat_data := build_feat_example()
	defer delete(feat_data, context.allocator)
	feat, err := font_read_read(Feat, Font_Data{feat_data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	// List of available feature types
	valid_features := [?]u16{0, 1, 3, 6}
	for i in u16(0) ..< 10 {
		is_valid := slice.contains(valid_features[:], i)
		name, found := feat_find(&feat, i)
		if is_valid {
			testing.expect(t, found)
			testing.expect_value(t, feature_name_feature(name), i)
		} else {
			testing.expect(t, !found)
		}
	}
}

// Free with `delete`.
build_feat_example :: proc() -> []u8 {
	// Example taken from bottom of <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6feat.html>
	buf: [dynamic]u8
	// header
	be_u32s(&buf, 0x00010000)
	be_u16s(&buf, 4, 0, 0, 0)
	// feature name array
	be_u16s(&buf, 0, 1)
	be_u32s(&buf, 60)
	be_u16s(&buf, 0, 260)
	be_u16s(&buf, 1, 1)
	be_u32s(&buf, 64)
	be_u16s(&buf, 0, 256)
	be_u16s(&buf, 3, 3)
	be_u32s(&buf, 68)
	be_u16s(&buf, 0x8000, 262)
	be_u16s(&buf, 6, 2)
	be_u32s(&buf, 80)
	be_u16s(&buf, 0xC001, 258)
	// The setting name array
	be_u16s(&buf, 0, 261, 2, 257, 0, 268, 3, 264, 4, 265, 0, 259, 1, 260)
	return buf[:]
}

// ---- ltag ----

@(test)
port__tables__ltag__tests__tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Second sample at <https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ltag.html>
	buf: [dynamic]u8
	defer delete(buf)
	// header
	be_u32s(&buf, 1, 0, 3)
	// tag records
	be_u16s(&buf, 24, 2, 26, 2, 28, 2)
	// string data
	be_bytes(&buf, ..transmute([]u8)string("enspsr"))
	Tag_Index :: struct {
		index: u32,
		tag:   string,
	}
	expected_tags := [?]Tag_Index{{0, "en"}, {1, "sp"}, {2, "sr"}}
	ltag, err := font_read_read(Ltag, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	tags: [dynamic]Tag_Index
	defer delete(tags)
	it := ltag_tag_indices(&ltag)
	for index, tag in ltag_tag_indices_next(&it) {
		append(&tags, Tag_Index{index, tag})
	}
	testing.expect(t, slice.equal(tags[:], expected_tags[:]))
	expect_index :: proc(t: ^testing.T, ltag: ^Ltag, tag: string, expected: Maybe(u32), loc := #caller_location) {
		index, ok := ltag_index_for_tag(ltag, tag)
		got: Maybe(u32)
		if ok {
			got = index
		}
		testing.expect_value(t, got, expected, loc = loc)
	}
	expect_index(t, &ltag, "en", 0)
	expect_index(t, &ltag, "sp", 1)
	expect_index(t, &ltag, "sr", 2)
	expect_index(t, &ltag, "ar", nil)
	expect_index(t, &ltag, "hi", nil)
}

// ---- golden tests ----

// The macOS AAT fonts (the oracle's `aat_fonts`), dumped after the
// shared corpus; used only when their SHA-256 matches.
@(rodata)
aat_fonts := [?]Golden_Entry {
	{
		name = "system-geezapro.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/GeezaPro.ttc",
		sha256 = "42e4302bb33db1869a17f1af1e7e9bd6d1b594c0292c683b51d4db0ea5d1206a",
	},
	{
		name = "system-hoefler-text.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Hoefler Text.ttc",
		sha256 = "5060530623e8d6e7fa4f163a37a36ab479871678a04b74941980737b0f12545a",
	},
	{
		name = "system-kailasa.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Kailasa.ttc",
		sha256 = "82117708dc723729581ead21ef1557ea8b33a8ef6e17c844422fa749d4293152",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
	{
		name = "system-myanmar-mn.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Myanmar MN.ttc",
		sha256 = "21ede5e945023da6c6e411781fe20945011ac62dc1e0c1ec25cf3f515d6ebb83",
	},
}

@(test)
port__tables__aat__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		golden_aat_check_entry(t, entry)
	}
}

@(test)
port__tables__aat__aat_fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in aat_fonts {
		golden_aat_check_entry(t, entry)
	}
}

@(test)
port__tables__aat__synth_cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/aat-01/synth-cases.bin")
	bin, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(bin)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := bin
	for len(rest) > 0 {
		name_len := int(rest[0])
		name := string(rest[1:1 + name_len])
		rest = rest[1 + name_len:]
		kind_len := int(rest[0])
		kind := string(rest[1:1 + kind_len])
		rest = rest[1 + kind_len:]
		data_len, _ := endian.get_u32(rest[:4], .Big)
		data := rest[4:4 + int(data_len)]
		rest = rest[4 + int(data_len):]
		golden_line(&d, "case %s %s %d", name, kind, len(data))
		golden_aat_dump_case(&d, kind, data)
	}
	golden_expect(t, "aat-01/synth-cases.aat.txt", strings.to_string(d.text))
}

golden_aat_check_entry :: proc(t: ^testing.T, entry: Golden_Entry) {
	data, ok := golden_read(t, entry)
	if !ok {
		return
	}
	defer delete(data)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	golden_aat_dump_file(&d, data)
	golden_expect(t, fmt.tprintf("aat-01/%s.aat.txt", entry.name), strings.to_string(d.text))
}

// `error <Display>`, in temp memory.
golden_aat_err_text :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "error ")
	read_error_format(&b, e)
	return strings.to_string(b)
}

// `!<Display>`, in temp memory.
golden_aat_bang_text :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '!')
	read_error_format(&b, e)
	return strings.to_string(b)
}

golden_aat_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	if len(bytes_) == 0 {
		strings.write_string(b, "-")
		return
	}
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

// Run-length lines over consecutive keys whose results are equal: a value
// (shown in decimal) or an error. The oracle compares the texts, which are
// equal exactly when these are.
Value_Runs :: struct {
	d:      ^Golden_Dump,
	indent: string,
	start:  u32,
	last:   u32,
	have:   bool,
	ok:     bool,
	value:  u64,
	err:    Read_Error,
}

value_runs_push :: proc(r: ^Value_Runs, key: u32, value: u64, err: Read_Error) {
	ok := err == nil
	if r.have {
		same := r.ok == ok && (r.value == value if ok else golden_aat_same_error(r.err, err))
		if same && key == r.last + 1 {
			r.last = key
			return
		}
		value_runs_flush(r)
	}
	r.start = key
	r.last = key
	r.have = true
	r.ok = ok
	r.value = value
	r.err = err
}

value_runs_flush :: proc(r: ^Value_Runs) {
	if !r.have {
		return
	}
	r.have = false
	text := fmt.tprintf("%d", r.value) if r.ok else golden_aat_err_text(r.err)
	if r.start == r.last {
		golden_line(r.d, "%s%d: %s", r.indent, r.start, text)
	} else {
		golden_line(r.d, "%s%d..=%d: %s", r.indent, r.start, r.last, text)
	}
}

// Whether two errors print the same text.
golden_aat_same_error :: proc(a, b: Read_Error) -> bool {
	return a == b || golden_aat_err_text(a) == golden_aat_err_text(b)
}

// Run-length lines over consecutive keys whose texts are equal.
Text_Runs :: struct {
	d:      ^Golden_Dump,
	indent: string,
	start:  u32,
	last:   u32,
	have:   bool,
	text:   strings.Builder,
}

text_runs_push :: proc(r: ^Text_Runs, key: u32, text: string) {
	if r.have {
		if strings.to_string(r.text) == text && key == r.last + 1 {
			r.last = key
			return
		}
		text_runs_flush(r)
	}
	r.start = key
	r.last = key
	r.have = true
	strings.builder_reset(&r.text)
	strings.write_string(&r.text, text)
}

text_runs_flush :: proc(r: ^Text_Runs) {
	if !r.have {
		return
	}
	r.have = false
	if r.start == r.last {
		golden_line(r.d, "%s%d: %s", r.indent, r.start, strings.to_string(r.text))
	} else {
		golden_line(r.d, "%s%d..=%d: %s", r.indent, r.start, r.last, strings.to_string(r.text))
	}
}

golden_aat_value_name :: proc($T: typeid) -> string {
	when T == u16 {
		return "u16"
	} else when T == u32 {
		return "u32"
	} else {
		return "gid"
	}
}

golden_aat_dump_lookup :: proc(d: ^Golden_Dump, indent: string, lookup: ^Typed_Lookup($T)) {
	l := &lookup.lookup
	r := aat_lookup_min_byte_range(l)
	golden_line(
		d,
		"%slookup %s format=%d min_byte_range=%d..%d min_table_bytes=%d offset_data=%d",
		indent,
		golden_aat_value_name(T),
		aat_lookup_format(l),
		r.start,
		r.end,
		len(aat_lookup_min_table_bytes(l)),
		len(aat_lookup_offset_data(l).bytes),
	)
	switch &t in l^ {
	case Lookup0:
		values, err := lookup0_values(&t, T)
		values_text := fmt.tprintf("%d", len(values)) if err == nil else golden_aat_err_text(err)
		golden_line(d, "%s  values_data=%d values=%s", indent, len(lookup0_values_data(&t)), values_text)
	case Lookup2:
		segments, err := lookup2_segments(&t, T)
		segments_text := fmt.tprintf("%d", len(segments)) if err == nil else golden_aat_err_text(err)
		golden_line(
			d,
			"%s  unit_size=%d n_units=%d search_range=%d entry_selector=%d range_shift=%d segments_data=%d segments=%s",
			indent,
			lookup2_unit_size(&t),
			lookup2_n_units(&t),
			lookup2_search_range(&t),
			lookup2_entry_selector(&t),
			lookup2_range_shift(&t),
			len(lookup2_segments_data(&t)),
			segments_text,
		)
	case Lookup4:
		golden_line(
			d,
			"%s  unit_size=%d n_units=%d search_range=%d entry_selector=%d range_shift=%d segments=%d",
			indent,
			lookup4_unit_size(&t),
			lookup4_n_units(&t),
			lookup4_search_range(&t),
			lookup4_entry_selector(&t),
			lookup4_range_shift(&t),
			len(lookup4_segments(&t)),
		)
		for s, i in lookup4_segments(&t) {
			b := strings.builder_make(context.temp_allocator)
			values, err := lookup4_segment_values(&t, T, i)
			if err == nil {
				for x, j in values {
					if j > 0 {
						strings.write_byte(&b, ',')
					}
					fmt.sbprintf(&b, "%d", font_types.big_endian_get(x))
				}
			} else {
				strings.write_string(&b, golden_aat_err_text(err))
			}
			golden_line(
				d,
				"%s  segment %d: %d..=%d @%d %s",
				indent,
				i,
				lookup_segment4_first_glyph(s),
				lookup_segment4_last_glyph(s),
				lookup_segment4_value_offset(s),
				strings.to_string(b),
			)
		}
		n := len(lookup4_segments(&t))
		values, err := lookup4_segment_values(&t, T, n)
		if err == nil {
			golden_line(d, "%s  segment %d: %d", indent, n, len(values))
		} else {
			golden_line(d, "%s  segment %d: %s", indent, n, golden_aat_err_text(err))
		}
	case Lookup6:
		entries, err := lookup6_entries(&t, T)
		entries_text := fmt.tprintf("%d", len(entries)) if err == nil else golden_aat_err_text(err)
		golden_line(
			d,
			"%s  unit_size=%d n_units=%d search_range=%d entry_selector=%d range_shift=%d entries_data=%d entries=%s",
			indent,
			lookup6_unit_size(&t),
			lookup6_n_units(&t),
			lookup6_search_range(&t),
			lookup6_entry_selector(&t),
			lookup6_range_shift(&t),
			len(lookup6_entries_data(&t)),
			entries_text,
		)
	case Lookup8:
		golden_line(
			d,
			"%s  first_glyph=%d glyph_count=%d value_array=%d",
			indent,
			lookup8_first_glyph(&t),
			lookup8_glyph_count(&t),
			len(lookup8_value_array(&t)),
		)
	case Lookup10:
		golden_line(
			d,
			"%s  unit_size=%d first_glyph=%d glyph_count=%d values_data=%d",
			indent,
			lookup10_unit_size(&t),
			lookup10_first_glyph(&t),
			lookup10_glyph_count(&t),
			len(lookup10_values_data(&t)),
		)
	}
	runs := Value_Runs {
		d      = d,
		indent = "    ",
	}
	for gid in u32(0) ..= 0xFFFF {
		value, err := typed_lookup_value(lookup, u16(gid))
		value_runs_push(&runs, gid, u64(value), err)
	}
	value_runs_flush(&runs)
}

golden_aat_dump_lookup_bytes :: proc(d: ^Golden_Dump, $T: typeid, indent: string, data: []u8) {
	lookup, err := font_read_read(Typed_Lookup(T), Font_Data{data})
	if err == nil {
		golden_aat_dump_lookup(d, indent, &lookup)
	} else {
		golden_line(d, "%slookup %s %s", indent, golden_aat_value_name(T), golden_aat_err_text(err))
	}
}

// The oracle's two- and four-byte payloads.
Golden_P2 :: struct {
	raw: [2]u8,
}

Golden_P4 :: struct {
	raw: [4]u8,
}

golden_aat_payload_bytes :: proc(payload: ^$P) -> []u8 {
	when size_of(P) == 0 {
		return nil
	} else {
		return ([^]u8)(payload)[:size_of(P)]
	}
}

golden_aat_entry_text :: proc(b: ^strings.Builder, entry: ^State_Entry($P), err: Read_Error) {
	if err != nil {
		strings.write_byte(b, '!')
		read_error_format(b, err)
		return
	}
	fmt.sbprintf(b, "%d/%x/", entry.new_state, entry.flags)
	golden_aat_hex(b, golden_aat_payload_bytes(&entry.payload))
}

golden_aat_entry_string :: proc(entry: State_Entry($P), err: Read_Error) -> string {
	entry := entry
	b := strings.builder_make(context.temp_allocator)
	golden_aat_entry_text(&b, &entry, err)
	return strings.to_string(b)
}

// The most states a dump visits.
MAX_STATES :: 128

// The glyphs whose class an extended state table's dump shows.
CLASS_PROBES :: [8]u32{0, 1, 2, 50, 0xFFFE, 0xFFFF, 0x10000, 0x12345}

// Dumps an extended state table; returns the largest u16 in its entries'
// payloads other than 0xFFFF (the contextual subtables' lookup indices).
golden_aat_dump_stx :: proc(
	d: ^Golden_Dump,
	$P: typeid,
	indent: string,
	bytes_: []u8,
) -> (
	max_index: u16,
	has_max: bool,
) {
	data := Font_Data{bytes_}
	parts, parts_err := state_table_parts_read(data)
	if parts_err == nil {
		golden_line(
			d,
			"%sparts n_classes=%d class_table_offset=%d state_array_offset=%d entry_table_offset=%d",
			indent,
			parts.n_classes,
			parts.class_table_offset,
			parts.state_array_offset,
			parts.entry_table_offset,
		)
	} else {
		golden_line(d, "%sparts %s", indent, golden_aat_err_text(parts_err))
	}
	table, err := font_read_read(Extended_State_Table(P), data)
	if err != nil {
		golden_line(d, "%sstx %s", indent, golden_aat_err_text(err))
		return
	}
	n_states := min(golden_aat_table_state_words(data) / max(table.n_classes, 1), MAX_STATES)
	golden_line(d, "%sstx payload=%d n_classes=%d states=%d", indent, size_of(P), table.n_classes, n_states)
	golden_aat_dump_lookup(d, "  ", &table.class_table)
	// `class` is the class table's value but for the probes below.
	classes := strings.builder_make(context.temp_allocator)
	for gid in CLASS_PROBES {
		class, class_err := extended_state_table_class(&table, font_types.Glyph_Id(gid))
		if class_err == nil {
			fmt.sbprintf(&classes, " %d:%d", gid, class)
		} else {
			fmt.sbprintf(&classes, " %d:%s", gid, golden_aat_bang_text(class_err))
		}
	}
	golden_line(d, "%sclasses%s", indent, strings.to_string(classes))
	n_classes := min(table.n_classes, 1024)
	line := strings.builder_make()
	defer strings.builder_destroy(&line)
	for state in 0 ..= n_states {
		strings.builder_reset(&line)
		for class in 0 ..= n_classes {
			entry, entry_err := extended_state_table_entry(&table, i32(state), u16(class))
			if entry_err == nil {
				payload := golden_aat_payload_bytes(&entry.payload)
				for i := 0; i + 2 <= len(payload); i += 2 {
					v := u16(payload[i]) << 8 | u16(payload[i + 1])
					if v != 0xFFFF {
						max_index = max(max_index, v) if has_max else v
						has_max = true
					}
				}
			}
			if class > 0 {
				strings.write_byte(&line, ' ')
			}
			golden_aat_entry_text(&line, &entry, entry_err)
		}
		golden_line(d, "%s  state %d: %s", indent, state, strings.to_string(line))
	}
	// The same table, rebuilt from its parts.
	if parts_err == nil {
		rebuilt, rebuilt_err := extended_state_table_from_parts(P, data, &parts)
		if rebuilt_err == nil {
			same := rebuilt.n_classes == table.n_classes
			for state in 0 ..= n_states {
				for class in 0 ..= n_classes {
					a, a_err := extended_state_table_entry(&rebuilt, i32(state), u16(class))
					b, b_err := extended_state_table_entry(&table, i32(state), u16(class))
					same &= golden_aat_entry_string(a, a_err) == golden_aat_entry_string(b, b_err)
				}
			}
			golden_line(d, "%sfrom_parts same=%v", indent, same)
		} else {
			golden_line(d, "%sfrom_parts %s", indent, golden_aat_err_text(rebuilt_err))
		}
	}
	return
}

// The number of 16-bit words of an extended state table's state array, as
// its reader sees them.
golden_aat_table_state_words :: proc(data: Font_Data) -> int {
	offset, err := font_data_read_at(data, u32, 8)
	if err != nil {
		return 0
	}
	return usize_saturating_sub(len(data.bytes), int(offset)) / 2
}

golden_aat_dump_state :: proc(d: ^Golden_Dump, $P: typeid, indent: string, bytes_: []u8) {
	data := Font_Data{bytes_}
	parts, parts_err := legacy_state_table_parts_read(data)
	if parts_err == nil {
		golden_line(
			d,
			"%sparts n_classes=%d class_table_offset=%d state_array_offset=%d entry_table_offset=%d",
			indent,
			parts.n_classes,
			parts.class_table_offset,
			parts.state_array_offset,
			parts.entry_table_offset,
		)
	} else {
		golden_line(d, "%sparts %s", indent, golden_aat_err_text(parts_err))
	}
	table, err := font_read_read(State_Table(P), data)
	if err != nil {
		golden_line(d, "%sstate %s", indent, golden_aat_err_text(err))
		return
	}
	first, classes := table.class_first_glyph, table.class_array
	state_offset := int(parts.state_array_offset) if parts_err == nil else 0
	n_states := min(usize_saturating_sub(len(data.bytes), state_offset) / table.n_classes, MAX_STATES)
	classes_text := strings.builder_make(context.temp_allocator)
	golden_aat_hex(&classes_text, classes)
	golden_line(
		d,
		"%sstate payload=%d n_classes=%d first_glyph=%d classes=%s states=%d",
		indent,
		size_of(P),
		table.n_classes,
		first,
		strings.to_string(classes_text),
		n_states,
	)
	{
		runs := Value_Runs {
			d      = d,
			indent = "    ",
		}
		for gid in u32(0) ..= 0xFFFF {
			class, class_err := state_table_class(&table, font_types.Glyph_Id16(u16(gid)))
			value_runs_push(&runs, gid, u64(class), class_err)
		}
		value_runs_flush(&runs)
	}
	n_classes := min(table.n_classes, 255)
	line := strings.builder_make()
	defer strings.builder_destroy(&line)
	for state in 0 ..= n_states {
		strings.builder_reset(&line)
		for class in 0 ..= n_classes {
			if class > 0 {
				strings.write_byte(&line, ' ')
			}
			entry, entry_err := state_table_entry(&table, i32(state), u8(class))
			golden_aat_entry_text(&line, &entry, entry_err)
		}
		golden_line(d, "%s  state %d: %s", indent, state, strings.to_string(line))
	}
	len_ := len(data.bytes)
	values := strings.builder_make(context.temp_allocator)
	for offset in ([6]int{0, 1, 2, usize_saturating_sub(len_, 2), usize_saturating_sub(len_, 1), len_}) {
		v, v_err := state_table_read_value(&table, u16, offset)
		if v_err == nil {
			fmt.sbprintf(&values, " %d:%d", offset, v)
		} else {
			fmt.sbprintf(&values, " %d:%s", offset, golden_aat_bang_text(v_err))
		}
	}
	golden_line(d, "%sread_value%s", indent, strings.to_string(values))
	if parts_err == nil {
		rebuilt, rebuilt_err := state_table_from_parts(P, data, &parts)
		if rebuilt_err == nil {
			rebuilt_first, rebuilt_classes := rebuilt.class_first_glyph, rebuilt.class_array
			same :=
				rebuilt.n_classes == table.n_classes && rebuilt_first == first && slice.equal(rebuilt_classes, classes)
			for state in 0 ..= n_states {
				for class in 0 ..= n_classes {
					a, a_err := state_table_entry(&rebuilt, i32(state), u8(class))
					b, b_err := state_table_entry(&table, i32(state), u8(class))
					same &= golden_aat_entry_string(a, a_err) == golden_aat_entry_string(b, b_err)
				}
			}
			golden_line(d, "%sfrom_parts same=%v", indent, same)
		} else {
			golden_line(d, "%sfrom_parts %s", indent, golden_aat_err_text(rebuilt_err))
		}
	}
}

golden_aat_dump_entry :: proc(d: ^Golden_Dump, $P: typeid, bytes_: []u8) {
	entry, err := font_read_read(State_Entry(P), Font_Data{bytes_})
	golden_line(d, "entry payload=%d %s", size_of(P), golden_aat_entry_string(entry, err))
}

golden_aat_dump_ankr :: proc(d: ^Golden_Dump, bytes_: []u8, probes: []u32) {
	ankr, err := font_read_read(Ankr, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "ankr %s", golden_aat_err_text(err))
		return
	}
	r := ankr_min_byte_range(&ankr)
	golden_line(
		d,
		"ankr version=%d flags=%d lookup_table_offset=%d glyph_data_table_offset=%d min_byte_range=%d..%d",
		ankr_version(&ankr),
		ankr_flags(&ankr),
		u32(ankr_lookup_table_offset(&ankr)),
		ankr_glyph_data_table_offset(&ankr),
		r.start,
		r.end,
	)
	lookup, lookup_err := ankr_lookup_table(&ankr)
	if lookup_err == nil {
		golden_aat_dump_lookup(d, "  ", &lookup)
	} else {
		golden_line(d, "  lookup_table %s", golden_aat_err_text(lookup_err))
	}
	golden_line(d, "  anchor_points")
	runs := Text_Runs {
		d      = d,
		indent = "    ",
		text   = strings.builder_make(),
	}
	defer strings.builder_destroy(&runs.text)
	text := strings.builder_make()
	defer strings.builder_destroy(&text)
	for gid in probes {
		strings.builder_reset(&text)
		points, points_err := ankr_anchor_points(&ankr, font_types.Glyph_Id(gid))
		if points_err == nil {
			for p in points {
				fmt.sbprintf(&text, "(%d,%d)", ankr_anchor_point_x(p), ankr_anchor_point_y(p))
			}
		} else {
			strings.write_string(&text, golden_aat_err_text(points_err))
		}
		if strings.builder_len(text) == 0 {
			strings.write_string(&text, "-")
		}
		text_runs_push(&runs, gid, strings.to_string(text))
	}
	text_runs_flush(&runs)
}

golden_aat_dump_track_data :: proc(
	d: ^Golden_Dump,
	name: string,
	trak: ^Trak,
	track_data: Track_Data,
	err: Read_Error,
	ok: bool,
) {
	td := track_data
	if !ok {
		golden_line(d, "  %s none", name)
		return
	}
	if err != nil {
		golden_line(d, "  %s %s", name, golden_aat_err_text(err))
		return
	}
	r := track_data_min_byte_range(&td)
	sizes := strings.builder_make(context.temp_allocator)
	size_table := track_data_size_table(&td, trak_offset_data(trak))
	if raw_data(size_table) != nil {
		for v, i in size_table {
			if i > 0 {
				strings.write_byte(&sizes, ',')
			}
			fmt.sbprintf(&sizes, "%08x", u32(i32(font_types.big_endian_get(v))))
		}
	} else {
		strings.write_string(&sizes, "none")
	}
	golden_line(
		d,
		"  %s n_tracks=%d n_sizes=%d size_table_offset=%d min_byte_range=%d..%d tracks=%d sizes=[%s]",
		name,
		track_data_n_tracks(&td),
		track_data_n_sizes(&td),
		track_data_size_table_offset(&td),
		r.start,
		r.end,
		len(track_data_track_table(&td)),
		strings.to_string(sizes),
	)
	values_text :: proc(entry: Track_Table_Entry, trak: ^Trak, n: u16) -> string {
		values := track_table_entry_per_size_values(entry, trak_offset_data(trak), n)
		if raw_data(values) == nil {
			return "none"
		}
		b := strings.builder_make(context.temp_allocator)
		strings.write_byte(&b, '[')
		for x, i in values {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			fmt.sbprintf(&b, "%d", font_types.big_endian_get(x))
		}
		strings.write_byte(&b, ']')
		return strings.to_string(b)
	}
	for entry in track_data_track_table(&td) {
		golden_line(
			d,
			"    track %08x name_index=%d offset=%d values=%s values+1=%s",
			u32(i32(track_table_entry_track(entry))),
			u16(track_table_entry_name_index(entry)),
			track_table_entry_offset(entry),
			values_text(entry, trak, track_data_n_sizes(&td)),
			values_text(entry, trak, track_data_n_sizes(&td) + 1),
		)
	}
}

golden_aat_dump_trak :: proc(d: ^Golden_Dump, bytes_: []u8) {
	trak, err := font_read_read(Trak, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "trak %s", golden_aat_err_text(err))
		return
	}
	r := trak_min_byte_range(&trak)
	version := trak_version(&trak)
	golden_line(
		d,
		"trak version=%d.%d format=%d horiz_offset=%d vert_offset=%d min_byte_range=%d..%d min_table_bytes=%d",
		version.major,
		version.minor,
		trak_format(&trak),
		u32(trak_horiz_offset(&trak).offset),
		u32(trak_vert_offset(&trak).offset),
		r.start,
		r.end,
		len(trak_min_table_bytes(&trak)),
	)
	horiz, horiz_err, horiz_some := trak_horiz(&trak)
	golden_aat_dump_track_data(d, "horiz", &trak, horiz, horiz_err, horiz_some)
	vert, vert_err, vert_some := trak_vert(&trak)
	golden_aat_dump_track_data(d, "vert", &trak, vert, vert_err, vert_some)
}

golden_aat_dump_feat :: proc(d: ^Golden_Dump, bytes_: []u8) {
	feat, err := font_read_read(Feat, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "feat %s", golden_aat_err_text(err))
		return
	}
	r := feat_min_byte_range(&feat)
	version := feat_version(&feat)
	golden_line(
		d,
		"feat version=%d.%d feature_name_count=%d min_byte_range=%d..%d names=%d",
		version.major,
		version.minor,
		feat_feature_name_count(&feat),
		r.start,
		r.end,
		len(feat_names(&feat)),
	)
	max_feature := u16(0)
	for name in feat_names(&feat) {
		max_feature = max(max_feature, feature_name_feature(name))
		settings_text := strings.builder_make(context.temp_allocator)
		settings, settings_err := feature_name_setting_table(name, feat_offset_data(&feat))
		if settings_err == nil {
			sr := setting_name_array_min_byte_range(&settings)
			fmt.sbprintf(&settings_text, "%d..%d [", sr.start, sr.end)
			for s, i in setting_name_array_settings(&settings) {
				if i > 0 {
					strings.write_byte(&settings_text, ',')
				}
				fmt.sbprintf(&settings_text, "%d:%d", setting_name_setting(s), u16(setting_name_name_index(s)))
			}
			strings.write_byte(&settings_text, ']')
		} else {
			strings.write_string(&settings_text, golden_aat_err_text(settings_err))
		}
		golden_line(
			d,
			"  name feature=%d n_settings=%d setting_table_offset=%d flags=%x name_index=%d exclusive=%v default=%d settings=%s",
			feature_name_feature(name),
			feature_name_n_settings(name),
			u32(feature_name_setting_table_offset(name)),
			feature_name_feature_flags(name),
			u16(feature_name_name_index(name)),
			feature_name_is_exclusive(name),
			feature_name_default_setting_index(name),
			strings.to_string(settings_text),
		)
	}
	line := strings.builder_make(context.temp_allocator)
	last := max_feature + 1 if max_feature < max(u16) else max_feature
	for f in 0 ..= u32(last) {
		strings.write_byte(&line, ' ')
		name, found := feat_find(&feat, u16(f))
		if found {
			fmt.sbprintf(&line, "%d", u16(feature_name_name_index(name)))
		} else {
			strings.write_byte(&line, '-')
		}
	}
	golden_line(d, "  find%s", strings.to_string(line))
}

golden_aat_dump_ltag :: proc(d: ^Golden_Dump, bytes_: []u8) {
	ltag, err := font_read_read(Ltag, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "ltag %s", golden_aat_err_text(err))
		return
	}
	r := ltag_min_byte_range(&ltag)
	golden_line(
		d,
		"ltag version=%d flags=%d num_tags=%d min_byte_range=%d..%d tag_ranges=%d",
		ltag_version(&ltag),
		ltag_flags(&ltag),
		ltag_num_tags(&ltag),
		r.start,
		r.end,
		len(ltag_tag_ranges(&ltag)),
	)
	it := ltag_tag_indices(&ltag)
	for i, s in ltag_tag_indices_next(&it) {
		index, found := ltag_index_for_tag(&ltag, s)
		found_text := fmt.tprintf("%d", index) if found else "none"
		golden_line(d, "  tag %d %d '%s' index_for_tag=%s", i, len(s), s, found_text)
	}
	for probe in ([2]string{"", "zz"}) {
		index, found := ltag_index_for_tag(&ltag, probe)
		found_text := fmt.tprintf("%d", index) if found else "none"
		golden_line(d, "  index_for_tag '%s'=%s", probe, found_text)
	}
}

golden_aat_dump_morx :: proc(d: ^Golden_Dump, bytes_: []u8) {
	fd := Font_Data{bytes_}
	version, version_err := font_data_read_at(fd, u16, 0)
	n_chains, n_chains_err := font_data_read_at(fd, u32, 4)
	if version_err != nil || n_chains_err != nil {
		golden_line(d, "morx short")
		return
	}
	golden_line(d, "morx version=%d n_chains=%d", version, n_chains)
	chain_start := 8
	for chain in 0 ..< min(n_chains, 64) {
		default_flags, e0 := font_data_read_at(fd, u32, chain_start)
		chain_len, e1 := font_data_read_at(fd, u32, chain_start + 4)
		n_features, e2 := font_data_read_at(fd, u32, chain_start + 8)
		n_subtables, e3 := font_data_read_at(fd, u32, chain_start + 12)
		if e0 != nil || e1 != nil || e2 != nil || e3 != nil {
			golden_line(d, "chain %d short", chain)
			return
		}
		golden_line(
			d,
			"chain %d default_flags=%x length=%d features=%d subtables=%d",
			chain,
			default_flags,
			chain_len,
			n_features,
			n_subtables,
		)
		sub_start := chain_start + 16 + int(n_features) * 12
		for sub in 0 ..< min(n_subtables, 256) {
			length, f0 := font_data_read_at(fd, u32, sub_start)
			coverage, f1 := font_data_read_at(fd, u32, sub_start + 4)
			flags, f2 := font_data_read_at(fd, u32, sub_start + 8)
			if f0 != nil || f1 != nil || f2 != nil {
				golden_line(d, " subtable %d short", sub)
				return
			}
			len_ := int(length)
			kind := coverage & 0xFF
			golden_line(d, " subtable %d length=%d coverage=%x type=%d flags=%x", sub, len_, coverage, kind, flags)
			if len_ < 12 || sub_start + len_ > len(bytes_) {
				golden_line(d, " bad length")
				return
			}
			body := bytes_[sub_start + 12:sub_start + len_]
			switch kind {
			case 0:
				golden_aat_dump_stx(d, No_Payload, "  ", body)
			case 1:
				max_index, has_max := golden_aat_dump_stx(d, Golden_P4, "  ", body)
				bd := Font_Data{body}
				table_offset, table_err := font_data_read_at(bd, u32, 16)
				if table_err == nil && has_max {
					for index in 0 ..= min(int(max_index), 255) {
						pos := int(table_offset) + index * 4
						offset, offset_err := font_data_read_at(bd, u32, pos)
						if offset_err == nil {
							golden_line(d, "  substitution %d offset=%d", index, offset)
							sub_data, sub_ok := font_data_split_off(bd, int(table_offset) + int(offset))
							if sub_ok {
								golden_aat_dump_lookup_bytes(d, font_types.Glyph_Id16, "  ", sub_data.bytes)
							} else {
								golden_line(d, "  substitution out of bounds")
							}
						} else {
							golden_line(d, "  substitution %d %s", index, golden_aat_err_text(offset_err))
						}
					}
				}
			case 2:
				golden_aat_dump_stx(d, Golden_P2, "  ", body)
			case 4:
				golden_aat_dump_lookup_bytes(d, font_types.Glyph_Id16, "  ", body)
			case 5:
				golden_aat_dump_stx(d, Golden_P4, "  ", body)
			case:
			}
			sub_start += len_
		}
		chain_start += int(chain_len)
		if chain_len == 0 {
			return
		}
	}
}

// The tables a font's dump shows, in order.
AAT_TAGS :: [5]string{"ankr", "trak", "feat", "ltag", "morx"}

golden_aat_dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	Seen :: struct {
		font:   int,
		start:  int,
		length: int,
	}
	seen: [dynamic]Seen
	defer delete(seen)
	it := font_ref_fonts(data)
	i := -1
	for {
		font, font_err, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		i += 1
		if font_err != nil {
			golden_line(d, "font %d %s", i, golden_aat_err_text(font_err))
			continue
		}
		num_glyphs := u16(0)
		if maxp, maxp_ok := font_ref_data_for_tag(&font, font_types.Tag{'m', 'a', 'x', 'p'}); maxp_ok {
			if n, n_err := font_data_read_at(maxp, u16, 4); n_err == nil {
				num_glyphs = n
			}
		}
		golden_line(d, "font %d num_glyphs=%d", i, num_glyphs)
		for tag_text in AAT_TAGS {
			tag := font_types.Tag{tag_text[0], tag_text[1], tag_text[2], tag_text[3]}
			table, table_ok := font_ref_table_data(&font, tag)
			if !table_ok {
				golden_line(d, "%s missing", tag_text)
				continue
			}
			bytes := table.bytes
			start := int(uintptr(raw_data(bytes)) - uintptr(raw_data(data)))
			found := -1
			for s in seen {
				if s.start == start && s.length == len(bytes) {
					found = s.font
					break
				}
			}
			if found >= 0 {
				golden_line(d, "%s same as font %d", tag_text, found)
				continue
			}
			append(&seen, Seen{i, start, len(bytes)})
			golden_line(d, "%s length=%d", tag_text, len(bytes))
			switch tag_text {
			case "ankr":
				probes := make([dynamic]u32, 0, int(num_glyphs) + 4)
				defer delete(probes)
				for gid in 0 ..< u32(num_glyphs) + 2 {
					append(&probes, gid)
				}
				append(&probes, 0xFFFF, 0x10000)
				golden_aat_dump_ankr(d, bytes, probes[:])
			case "trak":
				golden_aat_dump_trak(d, bytes)
			case "feat":
				golden_aat_dump_feat(d, bytes)
			case "ltag":
				golden_aat_dump_ltag(d, bytes)
			case:
				golden_aat_dump_morx(d, bytes)
			}
		}
	}
}

golden_aat_dump_case :: proc(d: ^Golden_Dump, kind: string, data: []u8) {
	switch kind {
	case "lookup-u16":
		golden_aat_dump_lookup_bytes(d, u16, "", data)
	case "lookup-u32":
		golden_aat_dump_lookup_bytes(d, u32, "", data)
	case "lookup-gid":
		golden_aat_dump_lookup_bytes(d, font_types.Glyph_Id16, "", data)
	case "stx-0":
		golden_aat_dump_stx(d, No_Payload, "", data)
	case "stx-2":
		golden_aat_dump_stx(d, Golden_P2, "", data)
	case "stx-4":
		golden_aat_dump_stx(d, Golden_P4, "", data)
	case "state-0":
		golden_aat_dump_state(d, No_Payload, "", data)
	case "state-2":
		golden_aat_dump_state(d, Golden_P2, "", data)
	case "entry-0":
		golden_aat_dump_entry(d, No_Payload, data)
	case "entry-2":
		golden_aat_dump_entry(d, Golden_P2, data)
	case "entry-4":
		golden_aat_dump_entry(d, Golden_P4, data)
	case "ankr":
		probes: [dynamic]u32
		defer delete(probes)
		for gid in u32(0) ..< 16 {
			append(&probes, gid)
		}
		append(&probes, 0xFFFF, 0x10000)
		golden_aat_dump_ankr(d, data, probes[:])
	case "trak":
		golden_aat_dump_trak(d, data)
	case "feat":
		golden_aat_dump_feat(d, data)
	case "ltag":
		golden_aat_dump_ltag(d, data)
	case:
		golden_line(d, "unknown kind %s", kind)
	}
}
