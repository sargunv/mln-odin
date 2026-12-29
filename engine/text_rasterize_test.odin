#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper
@(require) import ab_glyph_rasterizer "mln:third_party/ab_glyph_rasterizer" // feature: font-face-shaper

when FEATURE_FONT_FACE_SHAPER {
	// `segments`' coverage as bytes, as `rasterize_glyph` computes it. In temp
	// memory.
	render :: proc(segments: []Segment, left, top: f32, width, rows: int, oversample: bool) -> []u8 {
		Env :: struct {
			coverage: []f32,
			width:    int,
			scale:    int,
		}
		scale := 4 if oversample else 1
		rasterizer := ab_glyph_rasterizer.rasterizer_make(0, 0)
		defer ab_glyph_rasterizer.rasterizer_destroy(&rasterizer)
		draw_outline(&rasterizer, segments, left, top, width, rows, scale)
		coverage := make([]f32, width * rows, context.temp_allocator)
		env := Env{coverage, width, scale}
		ab_glyph_rasterizer.rasterizer_for_each_pixel_2d(&rasterizer, proc(x, y: u32, alpha: f32, env: ^Env) {
				env.coverage[int(y) / env.scale * env.width + int(x) / env.scale] += support.min_num(alpha, 1.0)
			}, &env)
		samples: f32 = 16.0 if oversample else 1.0
		rounding: f32 = 0.5 if oversample else 1.0 / 64.0
		bitmap := make([]u8, len(coverage), context.temp_allocator)
		for c, i in coverage {
			bitmap[i] = support.saturating_cast(u8, support.min_num(c / samples * 256.0 + rounding, 255.0))
		}
		return bitmap
	}

	square :: proc(x0, y0, x1, y1: f32) -> [4]Segment {
		a, b := ab_glyph_rasterizer.Point{x0, y0}, ab_glyph_rasterizer.Point{x0, y1}
		c, d := ab_glyph_rasterizer.Point{x1, y1}, ab_glyph_rasterizer.Point{x1, y0}
		return {Segment_Line{a, b}, Segment_Line{b, c}, Segment_Line{c, d}, Segment_Line{d, a}}
	}

	@(test)
	text__rasterize__tests__glyph_dimensions_are_bounded_after_rounding_outwards :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Left, top, width and height.
		bounds :: proc(x, y: f32) -> [4]i64 {
			outline := Outline {
				bounds = [4]f32{-0.5, -0.5, x, y},
			}
			left, top, width, height := outline_bitmap_box(&outline)
			return {i64(left), i64(top), i64(width), i64(height)}
		}
		testing.expect_value(t, bounds(254.0, 254.0), [4]i64{-1, 254, 255, 255})
		testing.expect_value(t, bounds(254.5, 10.0), [4]i64{0, 0, 0, 0})
		testing.expect_value(t, bounds(10.0, 254.5), [4]i64{0, 0, 0, 0})
		testing.expect_value(t, bounds(32000.0, 32000.0), [4]i64{0, 0, 0, 0})
	}

	@(test)
	text__rasterize__tests__full_pixels :: proc(t: ^testing.T) {
		testkit.begin(t)
		segments := square(1.0, 1.0, 3.0, 3.0)
		bitmap := render(segments[:], 0.0, 4.0, 4, 4, false)
		testing.expectf(
			t,
			slice.equal(bitmap, []u8{0, 0, 0, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 0, 0, 0}),
			"%v",
			bitmap,
		)
	}

	@(test)
	text__rasterize__tests__half_a_pixel :: proc(t: ^testing.T) {
		testkit.begin(t)
		segments := square(0.0, 0.0, 0.5, 1.0)
		bitmap := render(segments[:], 0.0, 1.0, 1, 1, false)
		testing.expectf(t, slice.equal(bitmap, []u8{128}), "%v", bitmap)
	}

	// The area a bitmap covers, in pixels.
	area :: proc(bitmap: []u8) -> f32 {
		sum: f32
		for c in bitmap {
			sum += f32(c)
		}
		return sum / 256.0
	}

	// Curves, flattened into lines inside them, cover all but a few
	// percent of their area.
	@(test)
	text__rasterize__tests__curves_cover_their_area :: proc(t: ^testing.T) {
		testkit.begin(t)
		a, b := ab_glyph_rasterizer.Point{0.0, 0.0}, ab_glyph_rasterizer.Point{4.0, 0.0}
		// A parabolic segment 4 px wide and 2 px high: 16/3 px².
		quad := [2]Segment{Segment_Quad{a, ab_glyph_rasterizer.Point{2.0, 4.0}, b}, Segment_Line{b, a}}
		covered := area(render(quad[:], 0.0, 2.0, 4, 2, false)) / (f32(16.0) / f32(3.0))
		testing.expectf(t, 0.97 <= covered && covered <= 1.0, "%v", covered)
		// Under the cubic (0,0) (0,4) (4,4) (4,0): 9.6 px².
		cubic := [2]Segment {
			Segment_Cubic{a, ab_glyph_rasterizer.Point{0.0, 4.0}, ab_glyph_rasterizer.Point{4.0, 4.0}, b},
			Segment_Line{b, a},
		}
		covered = area(render(cubic[:], 0.0, 3.0, 4, 3, false)) / 9.6
		testing.expectf(t, 0.96 <= covered && covered <= 1.0, "%v", covered)
	}

	@(test)
	text__rasterize__tests__oversampling_counts_overlapping_contours_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Two halves of one pixel, overlapping on its second quarter: three
		// quarters of it covered.
		first, second := square(0.0, 0.0, 0.5, 1.0), square(0.25, 0.0, 0.75, 1.0)
		segments := slice.concatenate([][]Segment{first[:], second[:]}, context.temp_allocator)
		oversampled := render(segments, 0.0, 1.0, 1, 1, true)
		testing.expectf(t, slice.equal(oversampled, []u8{192}), "%v", oversampled)
		bitmap := render(segments, 0.0, 1.0, 1, 1, false)
		testing.expectf(t, slice.equal(bitmap, []u8{255}), "%v", bitmap)
	}

	// The rest of `outline_bitmap_box`: the bounds round outwards, both of their
	// limits hold, and no outline has no box.
	@(test)
	port__text__rasterize__a_box_has_both_limits_of_its_range :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			bounds: Maybe([4]f32),
			box:    [4]i64,
		}
		cases := [?]Case {
			{nil, {0, 0, 0, 0}},
			{[4]f32{0.25, -2.5, 3.5, 4.25}, {0, 5, 4, 8}},
			{[4]f32{-32768, -32768, -32700, -32700}, {-32768, -32700, 68, 68}},
			{[4]f32{-32768.5, 0, -32700, 1}, {0, 0, 0, 0}},
			{[4]f32{0, -32768.5, 1, -32700}, {0, 0, 0, 0}},
			{[4]f32{32700, 32700, 32767, 32767}, {32700, 32767, 67, 67}},
			{[4]f32{32700, 0, 32767.5, 1}, {0, 0, 0, 0}},
			{[4]f32{0, 32700, 1, 32767.5}, {0, 0, 0, 0}},
		}
		for case_ in cases {
			outline := Outline {
				bounds = case_.bounds,
			}
			left, top, width, height := outline_bitmap_box(&outline)
			testing.expect_value(t, [4]i64{i64(left), i64(top), i64(width), i64(height)}, case_.box)
		}
	}

	// A contour closes with a line to its start, unless it is there, also where
	// the font only starts the next one, and the control points count in the
	// bounds.
	@(test)
	port__text__rasterize__an_outline_closes_its_contours :: proc(t: ^testing.T) {
		testkit.begin(t)
		outline := outline_default()
		defer outline_destroy(&outline)
		sink := &outline.path_sink
		sink.vtable.move_to(sink, 1, 1)
		sink.vtable.line_to(sink, 3, 1)
		sink.vtable.quad_to(sink, 9, 2, 3, 3)
		sink.vtable.move_to(sink, 0, 0)
		sink.vtable.curve_to(sink, -1, -7, 2, 8, 2, 0)
		sink.vtable.line_to(sink, 0, 0)
		sink.vtable.close(sink)
		sink.vtable.close(sink)
		want := []Segment {
			Segment_Line{{1, 1}, {3, 1}},
			Segment_Quad{{3, 1}, {9, 2}, {3, 3}},
			Segment_Line{{3, 3}, {1, 1}},
			Segment_Cubic{{0, 0}, {-1, -7}, {2, 8}, {2, 0}},
			Segment_Line{{2, 0}, {0, 0}},
		}
		if testing.expect_value(t, len(outline.segments), len(want)) {
			for segment, i in want {
				testing.expect_value(t, outline.segments[i], segment)
			}
		}
		testing.expect_value(t, outline.bounds, Maybe([4]f32)([4]f32{-1, -7, 9, 8}))
	}

	// A curve that strays from its chord by no more than the tolerance is the
	// chord, and covers nothing beside it.
	@(test)
	port__text__rasterize__curves_flatten_within_their_tolerance :: proc(t: ^testing.T) {
		testkit.begin(t)
		a, b := ab_glyph_rasterizer.Point{0, 0}, ab_glyph_rasterizer.Point{6, 0}
		covers :: proc(curve: Segment, a, b: ab_glyph_rasterizer.Point) -> bool {
			segments := [?]Segment{curve, Segment_Line{b, a}}
			return slice.any_of_proc(render(segments[:], 0, 1, 6, 1, false), proc(c_: u8) -> bool {return c_ > 0})
		}
		// The second difference is 2 y, and halves past a quarter.
		testing.expect(t, !covers(Segment_Quad{a, {3, 0.124}, b}, a, b))
		testing.expect(t, covers(Segment_Quad{a, {3, 0.126}, b}, a, b))
		// Each control point is 3 y off, and halves past a half.
		testing.expect(t, !covers(Segment_Cubic{a, {2, 0.166}, {4, 0.166}, b}, a, b))
		testing.expect(t, covers(Segment_Cubic{a, {2, 0.168}, {4, 0}, b}, a, b))
		testing.expect(t, covers(Segment_Cubic{a, {2, 0}, {4, 0.168}, b}, a, b))
	}
}
