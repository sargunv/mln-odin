#+test
#+private file
package mln_engine

@(require) import "core:bytes" // feature: font-face-shaper
@(require) import "core:math" // feature: font-face-shaper
@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper

// Variable fonts draw at regular weight, and device fonts at the weight a
// font stack names. The fixtures are Noto Sans CJK JP's
// variable font, whose default instance is Thin (100), subset to the glyph
// of "中" and "A", whose advance varies, by fontTools (`fonttools subset
// NotoSansCJK-VF.ttc --font-number=0 --text=中A --layout-features='*'
// --name-IDs='*'`), and its static instances
// at 400 and 100 (`fonttools varLib.instancer cjk-vf.otf wght=400`).

when FEATURE_FONT_FACE_SHAPER {
	VARIABLE :: #load("../upstream/crates/core/engine/tests/fixtures/cjk-vf.otf")
	REGULAR :: #load("../upstream/crates/core/engine/tests/fixtures/cjk-400.otf")
	THIN :: #load("../upstream/crates/core/engine/tests/fixtures/cjk-100.otf")
	KHMER :: #load("../upstream/crates/core/engine/tests/fixtures/khmer.ttf")

	// What `shape` returns. Free it with `shape_result_destroy`.
	Shape_Result :: struct {
		adjusts: [dynamic]Glyph_Adjust, // Owned.
		glyphs:  [dynamic]Glyph, // Owned.
	}

	shape_result_destroy :: proc(self: ^Shape_Result) {
		delete(self.adjusts)
		support.destroy_list(&self.glyphs, glyph_destroy)
		self^ = {}
	}

	// The positions and glyphs of "中A", shaped and rasterized.
	shape :: proc(t: ^testing.T, font: []u8) -> Shape_Result {
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(font)))
		defer support.arc_release(shaper)
		testing.expect(t, shaper_valid(shaper))
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		shaper_shape(shaper, {'中', 'A'}, .Left_To_Right, nil, &shaped)
		testing.expect_value(t, len(shaped.glyphs), 2)
		glyphs := make([dynamic]Glyph, 0, len(shaped.glyphs))
		adjusts := make([dynamic]Glyph_Adjust, 0, len(shaped.glyphs))
		for placed in shaped.glyphs {
			append(&adjusts, placed.adjust)
			append(&glyphs, shaper_rasterize_glyph(shaper, placed.id))
		}
		return {adjusts, glyphs}
	}

	// The glyph's coverage: the sum of its alpha values.
	ink :: proc(glyph: ^Glyph) -> u64 {
		sum: u64
		for alpha in glyph_bitmap_data(&glyph.bitmap) {
			sum += u64(alpha)
		}
		return sum
	}

	// The difference of `a` and `b`, whichever is larger.
	abs_diff :: proc(a, b: u64) -> u64 {
		return max(a, b) - min(a, b)
	}

	@(test)
	text__tests__weight__a_variable_font_draws_as_its_regular_instance :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		variable, regular, thin := shape(t, VARIABLE), shape(t, REGULAR), shape(t, THIN)
		defer shape_result_destroy(&variable)
		defer shape_result_destroy(&regular)
		defer shape_result_destroy(&thin)
		// "A" is wider at regular weight than at Thin. The static instance's
		// advances, like its outlines, are rounded to whole units. In temp memory.
		advances :: proc(adjusts: []Glyph_Adjust) -> []f32 {
			out := make([]f32, len(adjusts), context.temp_allocator)
			for adjust, i in adjusts {
				out[i] = adjust.advance
			}
			return out
		}
		variable_advances, regular_advances := advances(variable.adjusts[:]), advances(regular.adjusts[:])
		thin_advances := advances(thin.adjusts[:])
		for i in 0 ..< min(len(variable_advances), len(regular_advances), len(thin_advances)) {
			variable_, regular_, thin_ := variable_advances[i], regular_advances[i], thin_advances[i]
			testkit.expect_abs_diff_eq(t, variable_, regular_, epsilon = f32(1.0 / 64.0))
			testing.expectf(t, thin_ == regular_ || abs(thin_ - regular_) > 0.5, "%v vs %v", thin_, regular_)
		}
		testing.expect(t, !slice.equal(thin_advances, regular_advances))
		for i in 0 ..< min(len(variable.glyphs), len(regular.glyphs), len(thin.glyphs)) {
			testing.expect_value(t, variable.glyphs[i].metrics, regular.glyphs[i].metrics)
			variable_, regular_, thin_ := ink(&variable.glyphs[i]), ink(&regular.glyphs[i]), ink(&thin.glyphs[i])
			testing.expectf(t, abs_diff(variable_, regular_) * 100 < regular_, "%v vs %v", variable_, regular_)
			testing.expectf(t, thin_ * 3 < regular_ * 2, "%v vs %v", thin_, regular_)
		}
	}

	// The font of a fixture, which it borrows. Free it with
	// `read_fonts.font_destroy`.
	open_font :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> read_fonts.Font {
		font, ok := read_fonts.font_make(read_fonts.Blob(data), 0)
		testing.expect(t, ok, "a font", loc = loc)
		return font
	}

	// A font that owns its bytes: takes ownership of `data`. Free it with
	// `read_fonts.font_destroy`.
	open_owned_font :: proc(t: ^testing.T, data: [dynamic]u8, loc := #caller_location) -> read_fonts.Font {
		font, ok := read_fonts.font_make(read_fonts.Blob(read_fonts.blob_from_dynamic(data)), 0)
		testing.expect(t, ok, "a font", loc = loc)
		return font
	}

	// Checks the font's normalized coordinates. Takes ownership of `font`.
	expect_coords :: proc(
		t: ^testing.T,
		font: read_fonts.Font,
		want: []read_fonts.Normalized_Coord,
		loc := #caller_location,
	) {
		font := font
		defer read_fonts.font_destroy(&font)
		coords := read_fonts.font_normalized_coords(&font)
		testing.expectf(t, slice.equal(coords, want), "%v != %v", coords, want, loc = loc)
	}

	// Checks that the font has a variation location. Takes ownership of `font`.
	expect_located :: proc(t: ^testing.T, font: read_fonts.Font, loc := #caller_location) {
		font := font
		defer read_fonts.font_destroy(&font)
		testing.expect(t, len(read_fonts.font_normalized_coords(&font)) != 0, loc = loc)
	}

	@(test)
	text__tests__weight__only_a_font_off_regular_weight_gets_a_location :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_located(t, at_weight(open_font(t, VARIABLE), REGULAR_WEIGHT))
		expect_coords(t, at_weight(open_font(t, REGULAR), REGULAR_WEIGHT), {})
		expect_coords(t, at_weight(open_font(t, KHMER), REGULAR_WEIGHT), {})
	}

	// The glyph of "中" that `font` draws, loaded at `weight`. The caller frees it.
	drawn_at :: proc(t: ^testing.T, font: []u8, weight: u16) -> Glyph {
		shaper := shaper_at_weight(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(font)), f32(weight))
		defer support.arc_release(shaper)
		glyph, ok := shaper_glyph_of(shaper, '中')
		testing.expect(t, ok, "a glyph for 中")
		return shaper_rasterize_glyph(shaper, glyph)
	}

	// The ink of `drawn_at`.
	ink_at :: proc(t: ^testing.T, font: []u8, weight: u16) -> u64 {
		glyph := drawn_at(t, font, weight)
		defer glyph_destroy(&glyph)
		return ink(&glyph)
	}

	// Whether the inks of two glyphs differ by less than 1%.
	close :: proc(a, b: u64) -> bool {
		return abs_diff(a, b) * 100 < b
	}

	@(test)
	text__tests__weight__a_variable_font_loaded_at_a_weight_draws_at_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		testing.expect(t, close(ink_at(t, VARIABLE, 100), ink_at(t, THIN, 100)))
		testing.expect(t, close(ink_at(t, VARIABLE, 400), ink_at(t, REGULAR, 400)))
		// Below the axis, the font draws at its lightest; a static font draws
		// at its own weight whatever is asked for.
		testing.expect_value(t, ink_at(t, VARIABLE, 1), ink_at(t, VARIABLE, 100))
		testing.expect_value(t, ink_at(t, REGULAR, 100), ink_at(t, REGULAR, 900))
		testing.expect(t, ink_at(t, VARIABLE, 900) > ink_at(t, VARIABLE, 400))
	}

	// Where the `fvar` table of `data`, a copy of `VARIABLE`, has its sole axis;
	// `ok` is false when it isn't found.
	wght_axis :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (axis: int, ok: bool) {
		axis = bytes.index(data, []u8{'w', 'g', 'h', 't', 0x00, 0x64, 0x00, 0x00})
		return axis, testing.expect(t, axis >= 0, "the fixture has a wght axis", loc = loc)
	}

	@(test)
	text__tests__weight__an_inverted_weight_axis_keeps_the_default_instance :: proc(t: ^testing.T) {
		testkit.begin(t)
		data := slice.clone_to_dynamic(VARIABLE)
		// Set the maximum below the minimum of the fixture's sole fvar axis.
		if axis, ok := wght_axis(t, data[:]); ok {
			slice.zero(data[axis + 12:axis + 16])
		}
		expect_coords(t, at_weight(open_owned_font(t, data), REGULAR_WEIGHT), {})
	}

	// A variation to `value`, which must be finite.
	variation :: proc(t: ^testing.T, tag: [4]u8, value: f32, loc := #caller_location) -> mln_style.Font_Variation {
		variation, ok := mln_style.font_variation_make(tag, value)
		testing.expect(t, ok, "a finite value", loc = loc)
		return variation
	}

	@(test)
	text__tests__weight__platform_variations_override_requested_weight :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		WGHT :: [4]u8{'w', 'g', 'h', 't'}
		// The ink of the glyph drawn with `variations` when the weight
		// `requested` is asked for. Copies `variations`.
		draw :: proc(t: ^testing.T, variations: []mln_style.Font_Variation, requested: u16) -> u64 {
			data := font_data_with_variations(
				font_data_from_dynamic(slice.clone_to_dynamic(VARIABLE)),
				slice.clone_to_dynamic(variations),
			)
			shaper := shaper_at_weight(Glyph_Font(1), data, f32(requested))
			defer support.arc_release(shaper)
			id, ok := shaper_glyph_of(shaper, '中')
			testing.expect(t, ok, "a glyph for 中")
			glyph := shaper_rasterize_glyph(shaper, id)
			defer glyph_destroy(&glyph)
			return ink(&glyph)
		}
		thin_var := []mln_style.Font_Variation{variation(t, WGHT, 100.0)}
		regular_var := []mln_style.Font_Variation{variation(t, WGHT, 400.0)}
		testing.expect(t, close(draw(t, thin_var, 400), ink_at(t, THIN, 100)))
		testing.expect(t, close(draw(t, regular_var, 900), ink_at(t, REGULAR, 400)))
		// Setting `wght` to the font's default needs no variation location even
		// when the requested weight differs.
		font := open_font(t, VARIABLE)
		expect_coords(t, with_variations(read_fonts.font_clone(&font), REGULAR_WEIGHT, false, thin_var), {})
		// A variation on another axis leaves `wght` to the requested weight.
		width_only := []mln_style.Font_Variation{variation(t, {'w', 'd', 't', 'h'}, 100.0)}
		expect_located(t, with_variations(font, REGULAR_WEIGHT, false, width_only))
		testing.expect_value(t, testkit.maybe(mln_style.font_variation_make(WGHT, math.nan_f32())), nil)
		testing.expect_value(t, testkit.maybe(mln_style.font_variation_make(WGHT, math.inf_f32(1))), nil)
		// -0.0, which Odin folds to 0.0 as a literal.
		testing.expect_value(
			t,
			testkit.maybe(mln_style.font_variation_make(WGHT, transmute(f32)u32(0x8000_0000))),
			testkit.maybe(mln_style.font_variation_make(WGHT, 0.0)),
		)
	}

	// Replaces the fixture's sole `fvar` axis (`wght`) with `tag` over
	// `min_..=max_` (with `default` as its default coordinate), in integer 16.16
	// fixed-point. The caller frees the font.
	with_axis :: proc(
		t: ^testing.T,
		tag: [4]u8,
		min_, default, max_: i16,
		loc := #caller_location,
	) -> read_fonts.Font {
		data := slice.clone_to_dynamic(VARIABLE)
		if axis, ok := wght_axis(t, data[:], loc); ok {
			tag := tag
			copy(data[axis:axis + 4], tag[:])
			for value, i in ([3]i16{min_, default, max_}) {
				offset := axis + 4 * (i + 1)
				bytes_ := transmute([4]u8)i32be(i32(value) << 16)
				copy(data[offset:offset + 4], bytes_[:])
			}
		}
		return open_owned_font(t, data, loc)
	}

	@(test)
	text__tests__weight__italic_turns_on_the_ital_or_slnt_axis :: proc(t: ^testing.T) {
		testkit.begin(t)
		ITAL :: [4]u8{'i', 't', 'a', 'l'}
		SLNT :: [4]u8{'s', 'l', 'n', 't'}

		ital := with_axis(t, ITAL, 0, 0, 1)
		expect_coords(t, with_variations(read_fonts.font_clone(&ital), REGULAR_WEIGHT, false, {}), {})
		expect_coords(
			t,
			with_variations(read_fonts.font_clone(&ital), REGULAR_WEIGHT, true, {}),
			{font_types.f2_dot14_from_f32(1.0)},
		)
		// A platform `ital` variation overrides the requested italic flag.
		upright_var := []mln_style.Font_Variation{variation(t, ITAL, 0.0)}
		expect_coords(t, with_variations(ital, REGULAR_WEIGHT, true, upright_var), {})

		// A `slnt` axis uses CSS's -14° default, clamped to the axis range.
		slnt_ten := with_axis(t, SLNT, -10, 0, 0)
		expect_coords(t, with_variations(read_fonts.font_clone(&slnt_ten), REGULAR_WEIGHT, false, {}), {})
		expect_coords(
			t,
			with_variations(read_fonts.font_clone(&slnt_ten), REGULAR_WEIGHT, true, {}),
			{font_types.f2_dot14_from_f32(-1.0)},
		)
		slnt_twenty := with_axis(t, SLNT, -20, 0, 20)
		expect_coords(
			t,
			with_variations(slnt_twenty, REGULAR_WEIGHT, true, {}),
			{font_types.f2_dot14_from_f32(f32(-14.0) / f32(20.0))},
		)
		// A platform `slnt` variation overrides the requested italic flag.
		mild_slant := []mln_style.Font_Variation{variation(t, SLNT, -5.0)}
		expect_coords(
			t,
			with_variations(slnt_ten, REGULAR_WEIGHT, true, mild_slant),
			{font_types.f2_dot14_from_f32(-0.5)},
		)
		// A backslant-only `slnt` axis (0..=10) clamps -14° to 0° (upright) rather
		// than slanting backward.
		backslant := with_axis(t, SLNT, 0, 0, 10)
		expect_coords(t, with_variations(backslant, REGULAR_WEIGHT, true, {}), {})
		// An inverted `ital` or `slnt` axis keeps the default instance.
		expect_coords(t, with_variations(with_axis(t, ITAL, 1, 0, 0), REGULAR_WEIGHT, true, {}), {})
		expect_coords(t, with_variations(with_axis(t, SLNT, 0, 0, -10), REGULAR_WEIGHT, true, {}), {})

		// Fonts without `ital` or `slnt` stay upright rather than faking a slant.
		regular := open_font(t, REGULAR)
		expect_coords(t, with_variations(regular, REGULAR_WEIGHT, true, {}), {})
		wght_only := open_font(t, VARIABLE)
		italic := with_variations(read_fonts.font_clone(&wght_only), REGULAR_WEIGHT, true, {})
		defer read_fonts.font_destroy(&italic)
		expect_coords(
			t,
			with_variations(wght_only, REGULAR_WEIGHT, false, {}),
			read_fonts.font_normalized_coords(&italic),
		)
	}

	@(test)
	text__tests__weight__shaper_at_style_opens_valid_faces :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		shaper := shaper_at_style(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(VARIABLE)), 700.0, true)
		defer support.arc_release(shaper)
		testing.expect(t, shaper_valid(shaper))
		id, ok := shaper_glyph_of(shaper, '中')
		testing.expect(t, ok, "a glyph for 中")
		bold_italic := shaper_rasterize_glyph(shaper, id)
		defer glyph_destroy(&bold_italic)
		testing.expect_value(t, ink(&bold_italic), ink_at(t, VARIABLE, 700))
	}
}
