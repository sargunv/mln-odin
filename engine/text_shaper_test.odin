#+test
#+private file
package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:bytes" // feature: font-face-shaper
@(require) import "core:fmt" // feature: font-face-shaper
@(require) import "core:math" // feature: system-fonts
@(require) import "core:os" // feature: font-face-shaper
@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:strings" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import skrifa "mln:third_party/skrifa" // feature: system-fonts
@(require) import unicode_segmentation "mln:third_party/unicode_segmentation" // feature: font-face-shaper

when FEATURE_FONT_FACE_SHAPER {
	@(test)
	text__shaper__tests__script_segmentation_classifies_characters :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, unicode_script('a'), [4]u8{'L', 'a', 't', 'n'})
		testing.expect_value(t, unicode_script(' '), [4]u8{'Z', 'y', 'y', 'y'})
		testing.expect_value(t, unicode_script('\u0301'), [4]u8{'Z', 'i', 'n', 'h'})
		testing.expect_value(t, unicode_script('\u0941'), [4]u8{'Z', 'i', 'n', 'h'}) // Devanagari vowel sign U (Mn)
		testing.expect_value(t, unicode_script('\u0627'), [4]u8{'A', 'r', 'a', 'b'})
		testing.expect_value(t, unicode_script('\u4E2D'), [4]u8{'H', 'a', 'n', 'i'})
		testing.expect_value(t, unicode_script('\uAC00'), [4]u8{'H', 'a', 'n', 'g'})
		testing.expect_value(t, unicode_script('\U00020000'), [4]u8{'H', 'a', 'n', 'i'}) // CJK Extension B
		testing.expect_value(t, unicode_script('\U0001F600'), [4]u8{'Z', 'y', 'y', 'y'})
	}

	@(test)
	text__shaper__tests__standalone_grapheme_fast_path_matches_uax29 :: proc(t: ^testing.T) {
		testkit.begin(t)
		clusters_in :: proc(pair: [2]rune) -> int {
			text := utf8.runes_to_string({pair[0], pair[1]}, context.temp_allocator)
			it := unicode_segmentation.graphemes(text)
			count := 0
			for _ in unicode_segmentation.graphemes_next(&it) {
				count += 1
			}
			return count
		}
		for c_ in rune(0) ..= '\u9FFF' {
			if !is_standalone_grapheme(c_) {
				continue
			}
			testing.expectf(t, clusters_in({'a', c_}) == 2, "U+%04X merged with preceding char", u32(c_))
			testing.expectf(t, clusters_in({c_, '\n'}) == 2, "U+%04X merged with following LF", u32(c_))
			free_all(context.temp_allocator)
		}
	}

	// The rest of a corpus line `glyph <code> ..`, as the shaper rasterizes the
	// glyph: its metrics, the bitmap's size and the FNV-1a hash of its pixels. In
	// temp memory.
	glyph_line :: proc(shaper: ^Shaper, id: Glyph_ID, scale := DEFAULT_COLOR_SCALE) -> string {
		glyph := shaper_rasterize_color_glyph(shaper, id, scale)
		defer glyph_destroy(&glyph)
		hash := u64(0xcbf2_9ce4_8422_2325)
		for pixel in glyph_bitmap_data(&glyph.bitmap) {
			hash = (hash ~ u64(pixel)) * 0x0100_0000_01b3
		}
		m := glyph.metrics
		size := glyph_bitmap_size(&glyph.bitmap)
		line := fmt.tprintf(
			"%d %d %d %x %x %d %dx%d %016x",
			id.code,
			m.width,
			m.height,
			transmute(u32)m.left,
			transmute(u32)m.top,
			m.advance,
			size.width,
			size.height,
			hash,
		)
		if !glyph_bitmap_is_color(&glyph.bitmap) {
			return line
		}
		return fmt.tprintf(
			"%s %x %x %x",
			line,
			transmute(u32)m.texture_scale.x,
			transmute(u32)m.texture_scale.y,
			u32(m.paint),
		)
	}

	// The rest of the corpus line `shape ..` of the line `text <text>`: each
	// glyph's code, cluster, flags and placement, its floats as bits. In temp
	// memory.
	shape_line :: proc(shaper: ^Shaper, text: string) -> string {
		fields := strings.split(text, " ", context.temp_allocator)
		direction, _ := support.parse_int(u8, fields[0])
		chars := make([dynamic]rune, context.temp_allocator)
		for hex in strings.split(fields[2], ",", context.temp_allocator) {
			c_, _ := support.parse_int_radix(u32, hex, 16)
			append(&chars, rune(c_))
		}
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		language: Maybe(string)
		if fields[1] != "-" {
			language = fields[1]
		}
		shaper_shape(shaper, chars[:], shape_direction_from_code(direction) or_else .Left_To_Right, language, &shaped)
		b := strings.builder_make(context.temp_allocator)
		for glyph, i in shaped.glyphs {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			fmt.sbprintf(
				&b,
				"%d:%d:%d:%x:%x:%x",
				glyph.id.code,
				glyph.cluster,
				transmute(u8)glyph.flags,
				transmute(u32)glyph.adjust.x_offset,
				transmute(u32)glyph.adjust.y_offset,
				transmute(u32)glyph.adjust.advance,
			)
		}
		return strings.to_string(b)
	}

	// Every line of the corpus that the oracle printed
	// (testdata/engine-text-02/README.md) comes out the same.
	@(test)
	port__text__shaper__shapes_and_rasterizes_as_rust_does :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		path := testkit.package_file("testdata/engine-text-02/shaper.txt")
		corpus, err := os.read_entire_file(path, context.allocator)
		defer delete(corpus)
		if !testing.expectf(t, err == nil, "%s: %v", path, err) {
			return
		}
		shaper: ^Shaper
		defer support.arc_release(shaper)
		font, text: string
		lines, failures := 0, 0
		rest := string(corpus)
		for line in support.lines_next(&rest) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			kind, value, _ := support.split_once(line, " ")
			got: string
			want := value
			switch kind {
			case "font":
				font = value
				fields := strings.split(value, " ", context.temp_allocator)
				data := testkit.read_crate_file(t, "", fields[0]) or_break
				defer delete(data)
				weight, _ := support.parse_f32(fields[1])
				support.arc_release(shaper)
				shaper = shaper_at_style(
					Glyph_Font(1),
					font_data_from_dynamic(slice.clone_to_dynamic(data)),
					weight,
					fields[2] == "1",
				)
				got, want = "1" if shaper_valid(shaper) else "0", fields[3]
			case "maps":
				char, code, _ := support.split_once(value, " ")
				c_, _ := support.parse_int_radix(u32, char, 16)
				glyph := shaper_glyph_of(shaper, rune(c_)) or_else {}
				got, want = fmt.tprint(glyph.code), code
			case "glyph":
				code_text, _, _ := support.split_once(value, " ")
				code, _ := support.parse_int(u16, code_text)
				got = glyph_line(shaper, Glyph_ID{code = code, font = Glyph_Font(1)})
			case "text":
				text = value
				continue
			case "shape":
				got = shape_line(shaper, text)
			case:
				testing.expectf(t, false, "%s: unknown line %q", path, line)
			}
			lines += 1
			if got != want {
				failures += 1
				if failures <= 20 {
					testing.expectf(t, false, "%s\n%s\n%s\n got %s\nwant %s", font, text, kind, got, want)
				}
			}
		}
		testing.expectf(t, lines > 900, "%s has %d lines", path, lines)
		testing.expectf(t, failures == 0, "%d of %d lines differ", failures, lines)
	}

	// Color glyphs of every kind of paint and of embedded images, in four choices
	// of palette, at two scales each (testdata/engine-text-02/README.md). Their
	// pixels are compared by the sums of their channels: the coverage of an edge
	// depends on the instructions that the processor has, in its last bits.
	@(test)
	port__text__colr__color_glyphs_draw_as_in_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		corpus, read := testkit.read_package_file(t, "testdata/engine-text-02/color.txt")
		if !read {
			return
		}
		defer delete(corpus)
		shaper: ^Shaper
		defer support.arc_release(shaper)
		font: string
		glyphs := 0
		rest := string(corpus)
		for line in support.lines_next(&rest) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			kind, value, _ := support.split_once(line, " ")
			fields := strings.split(value, " ", context.temp_allocator)
			if kind == "font" {
				font = value
				data := testkit.read_crate_file(t, "", fields[0]) or_break
				defer delete(data)
				weight, _ := support.parse_f32(fields[1])
				palette: mln_style.Font_Palette
				overrides: []mln_style.Palette_Override
				switch fields[3] {
				case "light":
					palette.kind = .Light
					overrides = {{0, {10, 200, 30, 128}}}
				case "dark":
					palette.kind = .Dark
					overrides = {{1, {1, 2, 3, 255}}, {900, {9, 9, 9, 9}}}
				case "2":
					palette.index = 2
				}
				support.arc_release(shaper)
				shaper = shaper_with_palette(
					Glyph_Font(1),
					font_data_from_dynamic(slice.clone_to_dynamic(data)),
					weight,
					fields[2] == "1",
					palette,
					overrides,
				)
				continue
			}
			scale, _ := support.parse_int(u8, fields[0])
			code, _ := support.parse_int(u16, fields[1])
			glyph := shaper_rasterize_color_glyph(shaper, {code = code, font = Glyph_Font(1)}, scale)
			defer glyph_destroy(&glyph)
			m := glyph.metrics
			size := glyph_bitmap_size(&glyph.bitmap)
			got := fmt.tprintf(
				"%d %d %d %x %x %d %dx%d %x %x %x",
				code,
				m.width,
				m.height,
				transmute(u32)m.left,
				transmute(u32)m.top,
				m.advance,
				size.width,
				size.height,
				transmute(u32)m.texture_scale.x,
				transmute(u32)m.texture_scale.y,
				u32(m.paint),
			)
			want := strings.join(fields[1:11], " ", context.temp_allocator)
			testing.expectf(t, got == want, "%s\n got %s\nwant %s", font, got, want)
			sums: [4]int
			for v, i in glyph_bitmap_data(&glyph.bitmap) {
				sums[i % 4] += int(v)
			}
			for sum, channel in sums {
				expected, _ := support.parse_int(int, fields[11 + channel])
				near := abs(sum - expected) <= 4 + int(size.width * size.height) / 64
				testing.expectf(t, near, "%s\n%s\nchannel %d: %d, not %d", font, want, channel, sum, expected)
			}
			glyphs += 1
		}
		testing.expectf(t, glyphs > 800, "%d glyphs", glyphs)
	}

	// The font file `name` of the crate's tests/fixtures; one that can't be read
	// fails the test with its path, and is empty. The caller owns it.
	font_fixture :: proc(t: ^testing.T, name: string, loc := #caller_location) -> Font_Data {
		path := strings.concatenate({"tests/fixtures/", name}, context.temp_allocator)
		data, _ := testkit.read_crate_file(t, "crates/core/engine", path, loc = loc)
		defer delete(data)
		return font_data_from_dynamic(slice.clone_to_dynamic(data))
	}

	// The scripts that `text` shapes in, a run of `direction`: those of the plans
	// a shaper of Noto Sans Khmer keeps for it. In temp memory.
	shaped_scripts :: proc(t: ^testing.T, text: string, direction: Shape_Direction) -> []string {
		shaper := shaper_create(Glyph_Font(1), font_fixture(t, "khmer.ttf"))
		defer support.arc_release(shaper)
		characters := make([dynamic]rune, context.temp_allocator)
		for c_ in text {
			append(&characters, c_)
		}
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		shaper_shape(shaper, characters[:], direction, nil, &shaped)
		scripts := make([dynamic]string, context.temp_allocator)
		for key in shaper.plans.map_ {
			script := key.script
			testing.expect_value(t, key.direction, direction)
			append(&scripts, strings.clone(string(script[:]), context.temp_allocator))
		}
		slice.sort(scripts[:])
		return scripts[:]
	}

	// Each script of a run is shaped on its own. What has no script belongs to the
	// letters before it, or to the first letters; without any, it is Arabic right to
	// left.
	@(test)
	port__text__shaper__each_script_is_shaped_on_its_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		Case :: struct {
			text:      string,
			direction: Shape_Direction,
			scripts:   []string,
		}
		cases := [?]Case {
			{"(12) ", .Right_To_Left, {"Arab"}},
			{"(12) \u05d1", .Right_To_Left, {"Hebr"}},
			{"\u0301\u05d1 1", .Right_To_Left, {"Hebr"}},
			// A character of private use, whose script is unknown.
			{"\ue000\u05d1\ue000", .Right_To_Left, {"Hebr"}},
			{"\u05d1 (1) \u0628\u064e", .Right_To_Left, {"Arab", "Hebr"}},
			{"a\u0301", .Left_To_Right, {"Latn"}},
			{"\u0301a", .Left_To_Right, {"Latn"}},
			{"a 1", .Left_To_Right, {"Latn"}},
			{"1 a \u4e2d", .Left_To_Right, {"Hani", "Latn"}},
			{"(12) ", .Left_To_Right, {"Zyyy"}},
			{"a\ue000", .Left_To_Right, {"Latn"}},
			{"\u4e2d\u30fc", .Top_To_Bottom, {"Hani"}},
		}
		for case_ in cases {
			scripts := shaped_scripts(t, case_.text, case_.direction)
			testing.expectf(t, slice.equal(scripts, case_.scripts), "%q: %v", case_.text, scripts)
		}
	}

	// A font without outlines draws the characters that have a color bitmap.
	@(test)
	port__text__shaper__a_glyph_without_an_outline_or_colors_is_not_drawn :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		data, read := testkit.read_crate_file(t, "", "third_party/read_fonts/testdata/model-bitmap-01/fonts/cbdt.ttf")
		if !read {
			return
		}
		defer delete(data)
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(data)))
		defer support.arc_release(shaper)
		if !testing.expect(t, shaper_valid(shaper)) {
			return
		}
		charmap := read_fonts.font_charmap(face_font(&shaper.face))
		colored, blank := 0, 0
		for c_ in rune(0x20) ..< rune(0x2_0000) {
			code, mapped := read_fonts.charmap_map_unicode(charmap, u32(c_))
			if !mapped {
				continue
			}
			_, drawn := shaper_glyph_of(shaper, c_)
			colors := shaper_is_color_glyph(shaper, {code = u16(code), font = Glyph_Font(1)})
			testing.expectf(t, drawn == colors, "%v", c_)
			colored += int(colors)
			blank += int(!colors)
		}
		testing.expectf(t, colored > 0, "%d glyphs with colors, %d without", colored, blank)
	}

	// Tests of text_font_face_engine.odin.

	// The coverage of what `shaper` draws for `c_`; 0 when it draws none.
	ink_of :: proc(shaper: ^Font_Face_Shaper, c_: rune) -> u64 {
		id, ok := font_face_shaper_glyph_of(shaper, c_)
		if !ok {
			return 0
		}
		glyph := font_face_shaper_rasterize(shaper, id)
		defer glyph_destroy(&glyph)
		ink: u64
		for alpha in glyph_bitmap_data(&glyph.bitmap) {
			ink += u64(alpha)
		}
		return ink
	}

	// The in-process engine is ready at once, and loads a font at the weight and
	// style it is asked for, on either thread; a file that is no font loads
	// nothing.
	@(test)
	port__text__font_face_engine__loads_a_font_at_its_weight_and_style :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		engine := default_engine()
		defer font_face_engine_release(engine)
		calls := 0
		Captures :: struct {
			t:     ^testing.T,
			calls: ^int,
		}
		font_face_engine_prepare(
			engine,
			support.task_make(Captures{t, &calls}, proc(c_: ^Captures, err: Maybe(string)) {
					testing.expect_value(c_.t, err, nil)
					c_.calls^ += 1
				}),
		)
		testing.expect_value(t, calls, 1)
		testing.expect(t, font_face_engine_supports_background_load(engine))

		// The variable fixture, its axis renamed `ital` from 0 to 1, draws heavier
		// when italic.
		variable := font_fixture(t, "cjk-vf.otf")
		defer font_data_destroy(&variable)
		italic := slice.clone_to_dynamic(font_data_as_bytes(&variable))
		defer delete(italic)
		axis := bytes.index(italic[:], []u8{'w', 'g', 'h', 't', 0x00, 0x64, 0x00, 0x00})
		if !testing.expect(t, axis >= 0, "the fixture has a wght axis") {
			return
		}
		copy(italic[axis:], []u8{'i', 't', 'a', 'l', 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0})

		Load :: proc(
			self: ^Font_Face_Engine,
			font: Glyph_Font,
			data: Font_Data,
			weight: u16,
			italic: bool,
			allocator := context.allocator,
		) -> ^Font_Face_Shaper
		for load in ([2]Load{font_face_engine_load, font_face_engine_load_background}) {
			ink_at :: proc(
				t: ^testing.T,
				engine: ^Font_Face_Engine,
				load: Load,
				font: []u8,
				weight: u16,
				italic: bool,
			) -> u64 {
				data := font_data_from_dynamic(slice.clone_to_dynamic(font))
				shaper := load(engine, Glyph_Font(5), data, weight, italic)
				defer font_face_shaper_release(shaper)
				if !testing.expect(t, shaper != nil) {
					return 0
				}
				id := font_face_shaper_glyph_of(shaper, '中') or_else {}
				testing.expect_value(t, id.font, Glyph_Font(5))
				return ink_of(shaper, '中')
			}
			thin := ink_at(t, engine, load, font_data_as_bytes(&variable), 100, false)
			regular := ink_at(t, engine, load, font_data_as_bytes(&variable), 400, false)
			black := ink_at(t, engine, load, font_data_as_bytes(&variable), 900, false)
			testing.expectf(t, 0 < thin && thin < regular && regular < black, "%d, %d, %d", thin, regular, black)
			upright, slanted :=
				ink_at(t, engine, load, italic[:], 400, false), ink_at(t, engine, load, italic[:], 400, true)
			testing.expectf(t, 0 < upright && upright < slanted, "%d, %d", upright, slanted)
			no_font := load(engine, Glyph_Font(5), font_fixture(t, "bare.cff"), 400, false)
			testing.expect(t, no_font == nil)
		}
	}

	// `shape` adds to what is there; `shape_batch` answers each run, in the
	// language it is given.
	@(test)
	port__text__font_face_engine__a_batch_shapes_each_run_in_its_language :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		engine := default_engine()
		defer font_face_engine_release(engine)
		shaper := font_face_engine_load(engine, Glyph_Font(5), font_fixture(t, "serbian-forms.ttf"), 400, false)
		defer font_face_shaper_release(shaper)
		default := font_face_shaper_glyph_of(shaper, 'б') or_else {}
		testing.expect(t, default.code != 0)
		testing.expect_value(t, testkit.maybe(font_face_shaper_glyph_of(shaper, 'я')), nil)

		appended := shaped_text_default()
		defer shaped_text_destroy(&appended)
		font_face_shaper_shape(shaper, {'б'}, .Left_To_Right, nil, &appended)
		font_face_shaper_shape(shaper, {}, .Left_To_Right, nil, &appended)
		font_face_shaper_shape(shaper, {'б', 'б'}, .Right_To_Left, "sr", &appended)
		if testing.expect_value(t, len(appended.glyphs), 3) {
			testing.expect_value(t, appended.glyphs[0].id, default)
			testing.expect(t, appended.glyphs[1].id != default && appended.glyphs[2].id == appended.glyphs[1].id)
		}

		runs := []Font_Face_Shaper_Shape_Batch_Run {
			{{'б'}, .Left_To_Right},
			{{}, .Left_To_Right},
			{{'б', 'б'}, .Top_To_Bottom},
		}
		for language in ([2]Maybe(string){nil, "sr"}) {
			batch := font_face_shaper_shape_batch(shaper, runs, language)
			defer {
				support.destroy_all(batch[:], shaped_text_destroy)
				delete(batch, context.allocator)
			}
			if !testing.expect_value(t, len(batch), len(runs)) {
				continue
			}
			for &shaped, i in batch {
				testing.expect_value(t, len(shaped.glyphs), len(runs[i].text))
				for glyph in shaped.glyphs {
					testing.expect_value(t, glyph.id == default, language == nil)
				}
			}
			// Down the line, and nowhere beside it.
			for glyph in batch[2].glyphs {
				adjust := glyph.adjust
				testing.expectf(t, adjust.advance > 0 && adjust.x_offset == 0 && adjust.y_offset == 0, "%v", adjust)
			}
		}
	}

	// Draws a pixel, at twice the size for 'd'.
	Dots :: struct {
		using arc:        support.Arc,
		font_face_shaper: Font_Face_Shaper,
	}

	@(rodata)
	dots_vtable := Font_Face_Shaper_VTable {
		rasterize = proc(self: ^Font_Face_Shaper, glyph: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
			bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, {5, 5}, allocator)
			bitmap.data[12] = 255
			return {id = glyph, bitmap = bitmap, metrics = {texture_scale = 2.0 if glyph.code == 'd' else 1.0}}
		},
	}

	// The SDF batch of an engine without its own takes a radius of 8 px, 16 for
	// a bitmap at twice the size.
	@(test)
	port__text__font_face_engine__a_batch_rasterizes_to_distance_fields :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		dots := support.arc_create(Dots{})
		dots.font_face_shaper = {
			owner  = &dots.arc,
			vtable = &dots_vtable,
		}
		shaper := &dots.font_face_shaper
		defer font_face_shaper_release(shaper)
		ids := []Glyph_ID{{code = 'd'}, {code = 'a'}, {code = 'd'}}
		batch := font_face_shaper_rasterize_sdf_batch(shaper, ids)
		defer {
			support.destroy_all(batch[:], glyph_destroy)
			delete(batch, context.allocator)
		}
		if !testing.expect_value(t, len(batch), len(ids)) {
			return
		}
		for &glyph, i in batch {
			coverage := font_face_shaper_rasterize(shaper, ids[i])
			defer glyph_destroy(&coverage)
			sdf := transform_raster_to_sdf(&coverage.bitmap.(mln_style.Alpha_Image), 16.0 if i != 1 else 8.0, 0.25)
			defer mln_style.bitmap_image_destroy(&sdf)
			testing.expect_value(t, glyph.id, ids[i])
			testing.expect_value(t, glyph.metrics, coverage.metrics)
			testing.expect(t, mln_style.bitmap_image_equal(&glyph.bitmap.(mln_style.Alpha_Image), &sdf))
		}
		testing.expect(t, !glyph_bitmap_equal(&batch[0].bitmap, &batch[1].bitmap))
	}
}

// A test of text_face.odin.

when FEATURE_SYSTEM_FONTS {
	// Whether a file is a font the map draws, and which characters it draws
	// from it.
	@(test)
	port__text__face__a_font_file_draws_the_characters_it_maps :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		file, ok := font_file_make(font_fixture(t, "cjk-vf.otf"))
		if !testing.expect(t, ok, "a font") {
			return
		}
		clone := font_file_clone(&file)
		defer font_file_destroy(&clone)
		testing.expect(t, font_file_has_char(&file, '中') && !font_file_has_char(&file, 'b'))
		font_file_destroy(&file)
		testing.expect(t, font_file_has_char(&clone, 'A') && !font_file_has_char(&clone, '国'))
		b := strings.builder_make(context.temp_allocator)
		font_file_debug_format(&b, &clone)
		testing.expect_value(t, strings.to_string(b), "FontFile { .. }")
		testing.expect(t, testkit.maybe(font_file_make(font_fixture(t, "bare.cff"))) == nil)
	}
}

when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
	// A glyph that CoreText draws has the advance of the font's own metrics, to the
	// nearest pixel, and is blank without an outline.
	@(test)
	port__text__rasterize__core_text_outlines_take_the_fonts_advances :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		query := Query {
			name   = "Helvetica",
			family = "Helvetica",
			probe  = 'a',
			weight = 400,
		}
		found := core_text_candidates(&core_text, &query)
		defer font_candidates_destroy(&found)
		if !testing.expect(t, len(found) != 0 && found[0].family == "Helvetica") {
			return
		}
		font, is_core_text := &found[0].source.(Font)
		if !testing.expect(t, is_core_text, "a CoreText font") {
			return
		}
		read := shaper_create(Glyph_Font(1), font_data_from_dynamic(font_file(font)))
		defer support.arc_release(read)
		drawn := shaper_create(
			Glyph_Font(1),
			font_data_with_core_text_outlines(font_data_from_dynamic(font_file(font)), font_clone(font)),
		)
		defer support.arc_release(drawn)
		linear := skrifa.scaler_font_linear_glyph_metrics(face_scaler(&drawn.face))
		rounded_up := 0
		for c_ in " !abcfijmrtwMW" {
			id, ok := shaper_glyph_of(drawn, c_)
			if !testing.expectf(t, ok, "%v", c_) {
				continue
			}
			testing.expect_value(t, testkit.maybe(shaper_glyph_of(read, c_)), Maybe(Glyph_ID)(id))
			glyph := shaper_rasterize_glyph(drawn, id)
			defer glyph_destroy(&glyph)
			advance := read_fonts.scaled_glyph_metrics_h_advance(&linear, font_types.Glyph_Id(u32(id.code)))
			testing.expectf(t, f32(glyph.metrics.advance) == math.round(advance), "%v: %v", c_, advance)
			rounded_up += 1 if math.round(advance) > advance else 0
			inked := slice.any_of_proc(glyph_bitmap_data(&glyph.bitmap), proc(a: u8) -> bool {return a > 0})
			testing.expectf(t, inked == (c_ != ' '), "%v", c_)
		}
		testing.expect(t, rounded_up > 0, "no advance rounds up")
	}
}

when FEATURE_SYSTEM_FONTS {
	// Writes `FontFile { .. }`.
	@(private = "file")
	font_file_debug_format :: proc(b: ^strings.Builder, self: ^Font_File) {
		strings.write_string(b, "FontFile { .. }")
	}

	// Shares the font. Free the copy with `font_file_destroy`.
	@(private = "file", require_results)
	font_file_clone :: proc(self: ^Font_File) -> Font_File {
		return {face = face_clone(&self.face)}
	}
}
