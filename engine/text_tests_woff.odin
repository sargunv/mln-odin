#+test
#+private file
package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:encoding/endian" // feature: font-face-shaper
@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:strings" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import mln_wire "mln:wire" // feature: font-face-shaper

// Font faces from WOFF and WOFF2 files. The fixtures are one font in three
// formats: the render suite's Noto Sans Khmer, subset to the glyphs of
// "ខ្មែរ" with its layout tables, saved as TrueType, WOFF and WOFF2 by
// fontTools (`fonttools subset --text=ខ្មែរ --layout-features='*'
// --name-IDs='*' [--flavor=woff|woff2]`).

when FEATURE_FONT_FACE_SHAPER {
	TTF :: #load("../upstream/crates/core/engine/tests/fixtures/khmer.ttf")
	WOFF :: #load("../upstream/crates/core/engine/tests/fixtures/khmer.woff")
	WOFF2 :: #load("../upstream/crates/core/engine/tests/fixtures/khmer.woff2")

	// "ខ្មែរ": a subscript consonant and a split vowel, which the font's GSUB
	// and GPOS rearrange and position.
	KHMER :: "ខ្មែរ"

	// What `shape` returns. Free it with `shape_result_destroy`.
	Shape_Result :: struct {
		ids:     [dynamic]Glyph_ID, // Owned.
		adjusts: [dynamic]Glyph_Adjust, // Owned.
		glyphs:  [dynamic]Glyph, // Owned.
	}

	shape_result_destroy :: proc(self: ^Shape_Result) {
		delete(self.ids)
		delete(self.adjusts)
		support.destroy_list(&self.glyphs, glyph_destroy)
		self^ = {}
	}

	shape_result_equal :: proc(a, b: ^Shape_Result) -> bool {
		if !slice.equal(a.ids[:], b.ids[:]) ||
		   !slice.equal(a.adjusts[:], b.adjusts[:]) ||
		   len(a.glyphs) != len(b.glyphs) {
			return false
		}
		for &glyph, i in a.glyphs {
			if !glyph_equal(&glyph, &b.glyphs[i]) {
				return false
			}
		}
		return true
	}

	shape :: proc(t: ^testing.T, font: []u8) -> Shape_Result {
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(font)))
		defer support.arc_release(shaper)
		testing.expect(t, shaper_valid(shaper))
		text := utf8.string_to_runes(KHMER, context.temp_allocator)
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		shaper_shape(shaper, text, .Left_To_Right, nil, &shaped)
		glyphs := make([dynamic]Glyph, 0, len(shaped.glyphs))
		for id in shaped.glyphs {
			append(&glyphs, shaper_rasterize_glyph(shaper, id))
		}
		return {slice.clone_to_dynamic(shaped.glyphs[:]), slice.clone_to_dynamic(shaped.adjusts[:]), glyphs}
	}

	@(test)
	text__tests__woff__woff_and_woff2_shape_and_rasterize_as_the_ttf :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		ttf := shape(t, TTF)
		defer shape_result_destroy(&ttf)
		// Shaping reorders and substitutes: not one glyph per code point.
		testing.expect(t, len(ttf.ids) != utf8.rune_count_in_string(KHMER))
		inked := false
		for &glyph in ttf.glyphs {
			inked ||= glyph_bitmap_size(&glyph.bitmap).width > 0
		}
		testing.expect(t, inked)
		woff := shape(t, WOFF)
		defer shape_result_destroy(&woff)
		testing.expectf(t, shape_result_equal(&woff, &ttf), "%v != %v", woff, ttf)
		woff2 := shape(t, WOFF2)
		defer shape_result_destroy(&woff2)
		testing.expectf(t, shape_result_equal(&woff2, &ttf), "%v != %v", woff2, ttf)
	}

	// A table of `tables`, by its tag.
	Tables_Result :: struct {
		tag:   [4]u8,
		bytes: []u8, // Borrowed: valid while the font is.
	}

	// The tables of an SFNT font, by tag. In temp memory.
	tables :: proc(sfnt: []u8) -> []Tables_Result {
		out := make([]Tables_Result, int(endian.unchecked_get_u16be(sfnt[4:6])), context.temp_allocator)
		for &table, i in out {
			entry := 12 + i * 16
			offset := int(endian.unchecked_get_u32be(sfnt[entry + 8:entry + 12]))
			length := int(endian.unchecked_get_u32be(sfnt[entry + 12:entry + 16]))
			copy(table.tag[:], sfnt[entry:entry + 4])
			table.bytes = sfnt[offset:offset + length]
		}
		return out
	}

	@(test)
	text__tests__woff__woff_decodes_to_the_ttf_tables :: proc(t: ^testing.T) {
		testkit.begin(t)
		sfnt, err := decode_woff(WOFF)
		defer delete(sfnt)
		if !testing.expect_value(t, err, Woff_Error.None) {
			return
		}
		ttf: []u8 = TTF
		testing.expect(t, slice.equal(sfnt[:4], ttf[:4]))
		decoded, original := tables(sfnt[:]), tables(ttf)
		if testing.expect_value(t, len(decoded), len(original)) {
			for table, i in decoded {
				testing.expect_value(t, table.tag, original[i].tag)
				testing.expectf(t, slice.equal(table.bytes, original[i].bytes), "table %d differs", i)
			}
		}
		testing.expect_value(t, len(sfnt) % 4, 0)
	}

	@(test)
	text__tests__woff__woff2_decodes_to_a_font :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		sfnt, err := decode_woff2(WOFF2)
		if !testing.expect_value(t, err, Woff_Error.None) {
			return
		}
		// Takes ownership of `face`.
		glyph :: proc(face: Face) -> Maybe(font_types.Glyph_Id) {
			face := face
			defer face_destroy(&face)
			font := face_font(&face)
			if font == nil {
				return nil
			}
			id, ok := read_fonts.charmap_map_unicode(read_fonts.font_charmap(font), u32('ខ'))
			return id if ok else nil
		}
		decoded := glyph(face_make(font_data_from_dynamic(sfnt), REGULAR_WEIGHT, false))
		testing.expect(t, decoded != nil)
		ttf := glyph(face_make(font_data_from_dynamic(slice.clone_to_dynamic(TTF)), REGULAR_WEIGHT, false))
		testing.expect_value(t, decoded, ttf)
	}

	@(test)
	text__tests__woff__to_sfnt_keeps_other_data_uncopied :: proc(t: ^testing.T) {
		testkit.begin(t)
		data := font_data_from_shared_bytes(mln_wire.shared_bytes_create(slice.clone_to_dynamic(TTF)))
		defer font_data_destroy(&data)
		sfnt, err := to_sfnt(font_data_clone(&data))
		defer font_data_destroy(&sfnt)
		testing.expect_value(t, err, Woff_Error.None)
		decoded, original := font_data_as_bytes(&sfnt), font_data_as_bytes(&data)
		testing.expect(t, raw_data(decoded) == raw_data(original) && len(decoded) == len(original))
		garbage := font_data_from_dynamic(slice.clone_to_dynamic(transmute([]u8)string("not a font")))
		defer font_data_destroy(&garbage)
		kept, garbage_err := to_sfnt(font_data_clone(&garbage))
		defer font_data_destroy(&kept)
		testing.expect_value(t, garbage_err, Woff_Error.None)
		testing.expect(t, font_data_equal(&kept, &garbage))
		testing.expect(t, is_woff(WOFF) && is_woff(WOFF2) && !is_woff(TTF))
	}

	@(test)
	text__tests__woff__face_opens_woff_and_woff2 :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		for font in ([2][]u8{WOFF, WOFF2}) {
			face := face_make(font_data_from_dynamic(slice.clone_to_dynamic(font)), REGULAR_WEIGHT, false)
			defer face_destroy(&face)
			opened := face_font(&face)
			if !testing.expect(t, opened != nil, "a valid face reads the font's bytes") {
				continue
			}
			data, ok := read_fonts.font_source(opened).(read_fonts.Blob)
			if !testing.expect(t, ok, "a valid face reads the font's bytes") {
				continue
			}
			testing.expect(t, !is_woff(read_fonts.blob_bytes(data)))
		}
	}

	set_u32 :: proc(data: []u8, at: int, value: u32) {
		endian.unchecked_put_u32be(data[at:at + 4], value)
	}

	// Checks that `decode` fails with `want`.
	expect_error :: proc(t: ^testing.T, decode: Decoder, data: []u8, want: Woff_Error, loc := #caller_location) {
		sfnt, err := decode(data, context.allocator)
		defer delete(sfnt)
		testing.expect_value(t, err, want, loc)
	}

	@(test)
	text__tests__woff__malformed_woff_is_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		woff: []u8 = WOFF
		wrong_length := slice.clone_to_dynamic(woff)
		defer delete(wrong_length)
		append(&wrong_length, 0)
		expect_error(t, decode_woff, wrong_length[:], .Invalid_Woff)

		// The first table entry's original length, beyond what its data can
		// inflate to, with the font's size to match.
		huge := slice.clone_to_dynamic(woff)
		defer delete(huge)
		set_u32(huge[:], 44 + 12, 0x7FFF_FFF0)
		set_u32(huge[:], 16, 0xFFFF_FFFC)
		expect_error(t, decode_woff, huge[:], .Invalid_Woff)

		// A compressed table's zlib stream, corrupted.
		corrupt := slice.clone_to_dynamic(woff)
		directory := 44
		table_count := int(endian.unchecked_get_u16be(woff[12:14]))
		compressed := -1
		for i in 0 ..< table_count {
			entry := directory + i * 20
			if !slice.equal(woff[entry + 8:entry + 12], woff[entry + 12:entry + 16]) {
				compressed = entry
				break
			}
		}
		if !testing.expect(t, compressed >= 0, "the fixture has a compressed table") {
			delete(corrupt)
			return
		}
		offset := int(endian.unchecked_get_u32be(woff[compressed + 4:compressed + 8]))
		corrupt[offset] ~= 0xFF
		expect_error(t, decode_woff, corrupt[:], .Invalid_Woff)

		// Every other table entry pointing at that table's zlib stream.
		repeated := slice.clone_to_dynamic(woff)
		defer delete(repeated)
		for i in 0 ..< table_count {
			entry := directory + i * 20
			copy(repeated[entry + 4:entry + 16], woff[compressed + 4:compressed + 16])
		}
		expect_error(t, decode_woff, repeated[:], .Invalid_Woff)

		expect_error(t, decode_woff, TTF, .Invalid_Woff)
		expect_error(t, decode_woff2, transmute([]u8)string("wOF2"), .Invalid_Woff2)
		sfnt, err := to_sfnt(font_data_from_dynamic(slice.clone_to_dynamic(transmute([]u8)string("wOFF"))))
		defer font_data_destroy(&sfnt)
		testing.expect_value(t, err, Woff_Error.Invalid_Woff)
		face := face_make(font_data_from_dynamic(corrupt), REGULAR_WEIGHT, false)
		defer face_destroy(&face)
		testing.expect(t, !face_is_valid(&face))
	}

	// A decoder from a font file to its sfnt.
	Decoder :: #type proc(data: []u8, allocator: runtime.Allocator) -> (sfnt: [dynamic]u8, err: Woff_Error)

	// Every truncation of the fixtures fails, and every one-byte change
	// decodes or fails, without a panic.
	@(test)
	text__tests__woff__damaged_files_never_panic :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		Decoders_Decoder :: struct {
			font:   []u8,
			decode: Decoder,
		}
		decoders := [2]Decoders_Decoder{{WOFF, decode_woff}, {WOFF2, decode_woff2}}
		for decoder in decoders {
			font := decoder.font
			for len_ in 0 ..< len(font) {
				sfnt, err := decoder.decode(font[:len_], context.allocator)
				delete(sfnt)
				testing.expectf(t, err != .None, "truncated to %d", len_)
				free_all(context.temp_allocator)
			}
			for at in 0 ..< len(font) {
				for flip in ([3]u8{0x01, 0x80, 0xFF}) {
					damaged := slice.clone_to_dynamic(font)
					damaged[at] ~= flip
					sfnt, err := to_sfnt(font_data_from_dynamic(damaged))
					if err == .None {
						face := face_make(sfnt, REGULAR_WEIGHT, false)
						face_destroy(&face)
					} else {
						font_data_destroy(&sfnt)
					}
					free_all(context.temp_allocator)
				}
			}
		}
	}

	// A decoded font has the face index and the variations of the file's data.
	@(test)
	port__text__woff__a_decoded_font_keeps_its_face_and_variations :: proc(t: ^testing.T) {
		testkit.begin(t)
		heavy, ok := mln_style.font_variation_make({'w', 'g', 'h', 't'}, 900)
		testing.expect(t, ok)
		for font in ([2][]u8{WOFF, WOFF2}) {
			data := font_data_with_variations(
				font_data_with_face_index(font_data_from_dynamic(slice.clone_to_dynamic(font)), 3),
				slice.clone_to_dynamic([]mln_style.Font_Variation{heavy}),
			)
			sfnt, err := to_sfnt(data)
			defer font_data_destroy(&sfnt)
			testing.expect_value(t, err, Woff_Error.None)
			testing.expect(t, !is_woff(font_data_as_bytes(&sfnt)))
			testing.expect_value(t, sfnt.face_index, 3)
			testing.expect(t, slice.equal(sfnt.variations[:], []mln_style.Font_Variation{heavy}))
		}
		b := strings.builder_make(context.temp_allocator)
		woff_error_format(&b, .None)
		testing.expect_value(t, strings.to_string(b), "")
		woff_error_format(&b, .Invalid_Woff)
		woff_error_format(&b, .Invalid_Woff2)
		testing.expect_value(t, strings.to_string(b), "invalid WOFF fileinvalid WOFF2 file")
	}

	// A table's zlib stream holds exactly the table's original length.
	@(test)
	port__text__woff__a_table_of_another_length_is_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		woff: []u8 = WOFF
		checked := 0
		for i in 0 ..< int(endian.unchecked_get_u16be(woff[12:14])) {
			entry := 44 + i * 20
			compressed := endian.unchecked_get_u32be(woff[entry + 8:entry + 12])
			length := endian.unchecked_get_u32be(woff[entry + 12:entry + 16])
			if compressed == length {
				continue
			}
			// Another length that pads to the same size, so that the font's own
			// size still matches.
			for other in ([2]u32{length - 1, length + 1}) {
				if (other + 3) / 4 != (length + 3) / 4 || compressed >= other {
					continue
				}
				changed := slice.clone_to_dynamic(woff)
				defer delete(changed)
				set_u32(changed[:], entry + 12, other)
				expect_error(t, decode_woff, changed[:], .Invalid_Woff)
				checked += 1
			}
		}
		testing.expectf(t, checked > 1, "%d lengths", checked)
	}
}
