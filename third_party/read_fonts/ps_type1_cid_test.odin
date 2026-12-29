#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/type1-01/.

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// font_test_data::type1::cid_font(false)
CID_FONT_BINARY :: "type1-01/cid-font-binary.cid"
// font_test_data::type1::cid_font(true)
CID_FONT_HEX :: "type1-01/cid-font-hex.cid"

// The bytes of `testdata/<rel>`, from `context.allocator`.
read_cid_font :: proc(t: ^testing.T, rel := CID_FONT_BINARY, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

@(test)
port__ps__type1__cid__tests__hex_data_length_and_termination :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		data:     string,
		length:   int,
		expected: Maybe(string),
	}
	cases := [?]Case {
		{"", 0, ""},
		{"!", 0, ""},
		{"aB 0c", 2, "\xab\x0c"},
		{"\x00\t\n\r\x0c A B", 1, "\xab"},
		{"AB!", 1, "\xab"},
		{"ABCD", 1, "\xab"},
		{"A>", 1, "\xa0"},
		{"AB C >", 2, "\xab\xc0"},
		{"A", 1, nil},
		{"A ", 1, nil},
		{"A!", 1, nil},
		{"A\x80", 1, nil},
		{"AB>CD", 2, nil},
		{"A>BC", 2, nil},
		{">AB", 1, nil},
		{"AB", max(int), nil},
	}
	for c in cases {
		out, ok := read_hex(transmute([]u8)c.data, c.length)
		defer delete(out)
		expected, has_expected := c.expected.?
		testing.expectf(
			t,
			ok == has_expected && (!ok || string(out[:]) == expected),
			"%q, %d: %v %v",
			c.data,
			c.length,
			ok,
			out,
		)
	}
}

// `data` with its first `from` made `to`. Free it with `delete`.
replace :: proc(data: []u8, from, to: string) -> []u8 {
	pos := strings.index(string(data), from)
	return slice.concatenate([][]u8{data[:pos], transmute([]u8)to, data[pos + len(from):]})
}

expect_advance_and_drawing :: proc(
	t: ^testing.T,
	font: ^Type1_Font,
	gid: font_types.Glyph_Id,
	expected: f32,
	loc := #caller_location,
) {
	advance, advance_err := type1_font_advance(font, gid, nil)
	testing.expect_value(t, advance_err, Error.None, loc = loc)
	testing.expect_value(t, advance, Maybe(f32)(expected), loc = loc)
	sink := path_null_sink_make()
	drawn, draw_err := type1_font_draw(font, gid, nil, &sink.path_sink)
	testing.expect_value(t, draw_err, Error.None, loc = loc)
	testing.expect_value(t, drawn, Maybe(f32)(expected), loc = loc)
}

@(test)
port__ps__type1__cid__tests__dictionaries_select_subroutines_and_transforms :: proc(t: ^testing.T) {
	testkit.begin(t)
	for rel in ([2]string{CID_FONT_BINARY, CID_FONT_HEX}) {
		data := read_cid_font(t, rel) or_continue
		defer delete(data)
		font, err := type1_font_make(data)
		if !testing.expect_value(t, err, Error.None) {
			continue
		}
		defer type1_font_destroy(&font)
		testing.expect(t, type1_font_is_cid_keyed(&font))
		testing.expect_value(t, type1_font_num_glyphs(&font), 4)
		testing.expect_value(t, testkit.maybe(type1_font_max_cid(&font)), Maybe(u32)(3))
		testing.expect_value(t, font.upem, 1000)
		testing.expect_value(t, font.name, Maybe(string)("TwoDicts"))
		testing.expect_value(t, font.family_name, Maybe(string)("Two Dicts"))
		names := type1_font_glyph_names(&font)
		_, _, has_name := type1_font_glyph_names_next(&names)
		testing.expect(t, !has_name)
		_, has_encoding := type1_font_encoding(&font)
		testing.expect(t, !has_encoding)
		testing.expect_value(t, len(font.unicode_charmap.mapping), 0)

		Case :: struct {
			id:      u32,
			advance: i32,
			bbox:    [4]i32,
		}
		for c in ([2]Case{{0, 600, {0, 0, 20, 30}}, {1, 1210, {10, 20, 115, 70}}}) {
			gid := font_types.Glyph_Id(c.id)
			testing.expect_value(t, testkit.maybe(type1_font_subfont_index(&font, gid)), Maybe(u32)(c.id))
			testing.expect_value(
				t,
				testkit.maybe(type1_font_glyph_by_cid(&font, c.id)),
				Maybe(font_types.Glyph_Id)(gid),
			)
			width, width_err := type1_font_evaluate_width(&font, gid)
			testing.expect_value(t, width_err, Error.None)
			testing.expect_value(t, width, Maybe(font_types.Fixed)(font_types.fixed_from_i32(c.advance)))
			extents, extents_err := type1_font_evaluate_extents(&font, gid)
			testing.expect_value(t, extents_err, Error.None)
			bounds, has_bounds := extents.?
			testing.expect(t, has_bounds)
			testing.expect_value(
				t,
				bounds,
				font_types.Bounding_Box(font_types.Fixed) {
					x_min = font_types.fixed_from_i32(c.bbox[0]),
					y_min = font_types.fixed_from_i32(c.bbox[1]),
					x_max = font_types.fixed_from_i32(c.bbox[2]),
					y_max = font_types.fixed_from_i32(c.bbox[3]),
				},
			)
			expect_advance_and_drawing(t, &font, gid, f32(c.advance))
			// Scaled drawing and width-only evaluation use the same FD.
			null := path_null_sink_make()
			drawn, draw_err := type1_font_draw(&font, gid, 20, &null.path_sink)
			testing.expect_value(t, draw_err, Error.None)
			advance, advance_err := type1_font_advance(&font, gid, 20)
			testing.expect_value(t, advance_err, Error.None)
			testing.expect_value(t, drawn, advance)
			sink := capture_command_sink_default()
			defer capture_command_sink_destroy(&sink)
			stated, stated_err := type1_font_evaluate_charstring(&font, gid, &sink.command_sink)
			testing.expect_value(t, stated_err, Error.None)
			testing.expect_value(t, stated, Maybe(font_types.Fixed)(font_types.fixed_from_i32(600)))
		}

		_, missing_ok := type1_font_glyph_by_cid(&font, 2)
		testing.expect(t, !missing_ok)
		_, missing_err := type1_font_evaluate_width(&font, 2)
		testing.expect(t, missing_err != .None)
		empty_width, empty_err := type1_font_evaluate_width(&font, 3)
		testing.expect_value(t, empty_err, Error.None)
		testing.expect(t, empty_width == nil)
		empty_extents, empty_extents_err := type1_font_evaluate_extents(&font, 3)
		testing.expect_value(t, empty_extents_err, Error.None)
		testing.expect(t, empty_extents == nil)
		_, past_ok := type1_font_glyph_by_cid(&font, 4)
		testing.expect(t, !past_ok)
	}
}

@(test)
port__ps__type1__cid__tests__model_uses_cids_without_names_or_charmaps :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(data)
	format, has_format := format_make(data)
	testing.expect(t, has_format)
	_, is_type1 := format.(Format_Type1)
	testing.expect(t, is_type1)
	font, font_ok := font_make(source_from_blob(Blob(data)), 0)
	if !testing.expect(t, font_ok) {
		return
	}
	defer font_destroy(&font)
	testing.expect(t, font_is_cid_keyed(&font))
	testing.expect_value(t, testkit.maybe(font_max_cid(&font)), Maybe(u32)(3))
	testing.expect_value(
		t,
		testkit.maybe(font_glyph_by_cid(&font, 1)),
		Maybe(font_types.Glyph_Id)(font_types.Glyph_Id(1)),
	)
	_, has_missing := font_glyph_by_cid(&font, 2)
	testing.expect(t, !has_missing)
	metrics := font_glyph_metrics(&font)
	testing.expect_value(t, glyph_metrics_h_advance(&metrics, 1), 1210.0)
	extents, has_extents := glyph_metrics_extents(&metrics, 1).?
	testing.expect(t, has_extents)
	testing.expect_value(t, extents, Glyph_Extents(f32){x_bearing = 10, y_bearing = 70, width = 105, height = 50})
	charmap := font_charmap(&font)
	encodings := charmap_encodings(charmap)
	_, has_encoding := charmap_encodings_next(&encodings)
	testing.expect(t, !has_encoding)
}

@(test)
port__ps__type1__cid__tests__empty_encrypted_subroutines_do_not_reject_live_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	original, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(original)
	// The next offset is also 52, adding an unused empty subroutine.
	data := replace(original, "/SubrCount 1", "/SubrCount 2")
	defer delete(data)
	font, err := type1_font_make(data)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	empty, has_empty := subrs_get(&font.subfonts[0].subrs, 1)
	testing.expect(t, has_empty)
	testing.expect_value(t, len(empty), 0)
	expect_advance_and_drawing(t, &font, 0, 600)
	expect_advance_and_drawing(t, &font, 1, 1210)
}

@(test)
port__ps__type1__cid__tests__shared_subroutine_maps_fit_the_resource_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	be_u16 :: proc(b: ^[dynamic]u8, value: u16) {
		append(b, u8(value >> 8), u8(value))
	}
	// Five FDs share 100 one-byte return subroutines. The binary block
	// is 390 bytes, but loading charges 1580 bytes for maps and bodies.
	binary: [dynamic]u8
	defer delete(binary)
	for cid in u16(0) ..= 5 {
		append(&binary, u8(cid))
		be_u16(&binary, 320 + cid * 14)
	}
	for index in u16(0) ..= 100 {
		be_u16(&binary, 220 + index)
	}
	for _ in 0 ..< 100 {
		append(&binary, 11)
	}
	for _ in 0 ..< 5 {
		// 0 600 hsbw 0 0 rmoveto 99 callsubr 20 30 rlineto closepath endchar
		append(&binary, 139, 248, 236, 13, 139, 139, 21, 238, 10, 159, 169, 5, 9, 14)
	}
	testing.expect_value(t, len(binary), 390)
	data: [dynamic]u8
	defer delete(data)
	append(
		&data,
		"%!PS-Adobe-3.0 Resource-CIDFont\n/CIDFontType 0 def\n/CIDCount 5 def\n/CIDMapOffset 0 def /FDBytes 1 def /GDBytes 2 def\n/FDArray 5 array\n",
	)
	for _ in 0 ..< 5 {
		append(
			&data,
			"%ADOBeginFontDict\n/FontType 1 def /lenIV -1 def /SubrMapOffset 18 def /SDBytes 2 def /SubrCount 100 def\n%ADOEndFontDict\n",
		)
	}
	append(&data, "(Binary) 390 StartData ")
	append(&data, ..binary[:])
	font, err := type1_font_make(data[:])
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	for cid in u32(0) ..< 5 {
		gid := font_types.Glyph_Id(cid)
		expect_advance_and_drawing(t, &font, gid, 600)
		sink := capture_command_sink_default()
		defer capture_command_sink_destroy(&sink)
		_, eval_err := type1_font_evaluate_charstring(&font, gid, &sink.command_sink)
		testing.expect_value(t, eval_err, Error.None)
		testing.expect(t, len(sink.commands) != 0)
	}
}

@(test)
port__ps__type1__cid__tests__malformed_maps_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(data)
	replacements := [?][2]string {
		{"/FDBytes 1", "/FDBytes 5"},
		{"/GDBytes 4", "/GDBytes 0"},
		{"/CIDCount 4", "/CIDCount 4294967295"},
		{"/CIDMapOffset 0", "/CIDMapOffset 4294967295"},
		{"/SubrMapOffset 25", "/SubrMapOffset 4294967295"},
		{"/SubrCount 1", "/SubrCount 4294967295"},
		{"/SDBytes 4", "/SDBytes 0"},
		{"/SDBytes 4", "/SDBytes 5"},
		{"/FDArray 2", "/FDArray 4294967295"},
		{"/lenIV 4", "/lenIV 1000"},
		{"/CIDFontType 0", "/CIDFontType 2"},
	}
	for r in replacements {
		changed := replace(data, r[0], r[1])
		defer delete(changed)
		font, err := type1_font_make(changed)
		testing.expectf(t, err != .None, "%s", r[1])
		if err == .None {
			type1_font_destroy(&font)
		}
	}
	// Every truncated prefix must be safe to parse, even inside binary data.
	for end in 0 ..< len(data) {
		if font, err := type1_font_make(data[:end]); err == .None {
			type1_font_destroy(&font)
		}
	}
}

@(test)
port__ps__type1__cid__tests__tokens_in_comments_strings_and_procedures_are_not_dictionary_fields :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	original, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(original)
	data := replace(
		original,
		"/CIDCount 4",
		"% StartData /CIDCount 999\n( StartData %ADOBeginFontDict ) pop\n{ /CIDCount 999 /FDArray 900 array StartData } pop\n/CIDCount 4",
	)
	defer delete(data)
	font, err := type1_font_make(data)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, type1_font_num_glyphs(&font), 4)
}

@(test)
port__ps__type1__cid__tests__negative_cid_advances_are_preserved_when_drawing :: proc(t: ^testing.T) {
	testkit.begin(t)
	original, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(original)
	// Change the unencrypted glyph's width from 600 to -600. Its FD
	// doubles x and translates by 10, so the resulting advance is -1190.
	data := replace(original, "\x8b\xf8\xec\x0d", "\x8b\xfc\xec\x0d")
	defer delete(data)
	font, err := type1_font_make(data)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	expect_advance_and_drawing(t, &font, 1, -1190)
	model, model_ok := font_make(source_from_blob(Blob(data)), 0)
	if !testing.expect(t, model_ok) {
		return
	}
	defer font_destroy(&model)
	metrics := font_glyph_metrics(&model)
	testing.expect_value(t, glyph_metrics_h_advance(&metrics, 1), -1190.0)
	testing.expect_value(t, font_types.f48_dot16_to_f32(glyph_metrics_h_advance_exact(&metrics, 1)), -1190.0)
}

@(test)
port__ps__type1__cid__tests__matrix_procedures_and_cid_upem :: proc(t: ^testing.T) {
	testkit.begin(t)
	original, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(original)
	{
		data := replace(original, "[0.001 0 0 0.001 0 0]", "{0.002 0 0 0.002 0 0}")
		defer delete(data)
		font, err := type1_font_make(data)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer type1_font_destroy(&font)
		// The non-default matrix supplies the face UPEM. The second FD's
		// default yy does not reset it, but each FD has its own normalized matrix.
		testing.expect_value(t, font.upem, 500)
		expect_advance_and_drawing(t, &font, font_types.GLYPH_ID_NOTDEF, 600)
	}
	{
		// A non-default yy can still round to 1000 UPEM. It must replace
		// the previous FD's UPEM rather than being mistaken for a default.
		first := replace(original, "[0.001 0 0 0.001 0 0]", "{0.002 0 0 0.002 0 0}")
		defer delete(first)
		data := replace(first, "0.0005 0.001 0.01", "0.0005 0.0010001 0.01")
		defer delete(data)
		font, err := type1_font_make(data)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		defer type1_font_destroy(&font)
		testing.expect_value(t, font.upem, 1000)
	}
}

@(test)
port__ps__type1__cid__tests__recursive_subroutines_fail_only_the_affected_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	original, data_ok := read_cid_font(t)
	if !data_ok {
		return
	}
	defer delete(original)
	// Replace FD 1's unencrypted subroutine zero with a call to itself.
	data := replace(original, "\xb3\x8b\x05\x8b\xbd\x05\x0b", "\x8b\x0a\x0b\x8b\x8b\x8b\x8b")
	defer delete(data)
	font, err := type1_font_make(data)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	sink := path_null_sink_make()
	_, notdef_err := type1_font_draw(&font, font_types.GLYPH_ID_NOTDEF, nil, &sink.path_sink)
	testing.expect_value(t, notdef_err, Error.None)
	_, recursive_err := type1_font_draw(&font, 1, nil, &sink.path_sink)
	testing.expect(t, recursive_err != .None)
}
