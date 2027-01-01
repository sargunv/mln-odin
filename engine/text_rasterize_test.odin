#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper
@(require) import ab_glyph_rasterizer "mln:third_party/ab_glyph_rasterizer" // feature: font-face-shaper

when FEATURE_FONT_FACE_SHAPER {
	// The field of `segments` in 48 x 48 texels, in the texels' units. In temp memory.
	field_of :: proc(segments: []Segment) -> []u8 {
		field := distance_field_default(context.temp_allocator)
		distance_field_reset(&field, {48, 48})
		// y down, as the field has it.
		distance_field_add(&field, segments, {density = 1.0})
		bitmap := distance_field_finish(&field, {48, 48}, context.temp_allocator)
		return bitmap.data[:]
	}

	// A square whose y goes down from 0 as `distance_field_add` takes it.
	square :: proc(x0, y0, x1, y1: f32) -> [4]Segment {
		a, b := ab_glyph_rasterizer.Point{x0, -y0}, ab_glyph_rasterizer.Point{x0, -y1}
		c, d := ab_glyph_rasterizer.Point{x1, -y1}, ab_glyph_rasterizer.Point{x1, -y0}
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
	text__rasterize__tests__distances_follow_the_subpixel_boundary_and_its_corners :: proc(t: ^testing.T) {
		testkit.begin(t)
		segments := square(14.25, 14.5, 32.0, 32.0)
		image := field_of(segments[:])
		encoded :: proc(d: f32) -> u8 {
			return support.saturating_cast(u8, support.round(255.0 * (0.75 + d / (8.0 * 32.0 / 24.0))))
		}
		Case :: struct {
			x, y:  int,
			value: u8,
		}
		cases := [?]Case {
			{14, 20, encoded(0.25)},
			{13, 20, encoded(-0.75)},
			{13, 13, encoded(-1.25)},
			{20, 14, encoded(0.0)},
			{0, 20, 0},
			{20, 20, 255},
		}
		for c in cases {
			testing.expect_value(t, image[48 * c.y + c.x], c.value)
		}
	}

	@(test)
	text__rasterize__tests__filled_contours_have_no_internal_edges :: proc(t: ^testing.T) {
		testkit.begin(t)
		first, second := square(8.0, 8.0, 26.0, 40.0), square(22.0, 8.0, 40.0, 40.0)
		segments := slice.concatenate([][]Segment{first[:], second[:]}, context.temp_allocator)
		row := field_of(segments)[24 * 48 + 16:24 * 48 + 32]
		testing.expectf(t, slice.all_of(row, 255), "%v", row)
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
			field := distance_field_default(context.temp_allocator)
			distance_field_reset(&field, {6, 1})
			distance_field_add(&field, segments[:], {top = 1.0, density = 1.0})
			found := false
			ab_glyph_rasterizer.rasterizer_for_each_pixel(
				&field.coverage,
				proc(_: int, alpha: f32, found: ^bool) {
					// At least one of 256 levels.
					found^ ||= alpha * 256.0 + 1.0 / 64.0 >= 1.0
				},
				&found,
			)
			return found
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
