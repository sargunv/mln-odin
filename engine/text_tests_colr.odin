#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// The synthetic fonts use rectangles at 1000 units per em. Each bitmap
// font maps E to one or more embedded images with no outline.

when FEATURE_FONT_FACE_SHAPER {
	FONTS :: "../upstream/crates/core/engine/tests/fixtures/"

	// One strong reference to a shaper of `font`.
	shaper_of :: proc(font: []u8) -> ^Shaper {
		return shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(font)))
	}

	// The glyph of `c_`, which the font has. The caller owns it.
	color_glyph_at :: proc(font: ^Shaper, c_: rune, scale: u8) -> Glyph {
		id, mapped := shaper_glyph_of(font, c_)
		assert(mapped, "a glyph of the character")
		return shaper_atlas_glyph(font, id, scale)
	}

	// The RGBA pixels of the row `y` of a color glyph. Borrowed: valid while
	// the glyph is.
	row_of :: proc(glyph: ^Glyph, y: int) -> [][4]u8 {
		width := int(glyph_bitmap_size(&glyph.bitmap).width)
		return slice.reinterpret([][4]u8, glyph_bitmap_data(&glyph.bitmap))[y * width:][:width]
	}

	@(test)
	text__tests__colr__a_cycle_in_the_paint_graph_falls_back_to_the_outline :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// X references itself through PaintColrGlyph.
		font := shaper_of(#load(FONTS + "colr-cycle.ttf"))
		defer support.arc_release(font)
		glyph := color_glyph_at(font, 'X', DEFAULT_COLOR_SCALE)
		defer glyph_destroy(&glyph)
		testing.expect_value(t, glyph.metrics.paint, GLYPH_PAINT_OUTLINE)
		testing.expect(t, !glyph_bitmap_is_color(&glyph.bitmap))
		inked := slice.any_of_proc(glyph_bitmap_data(&glyph.bitmap), proc(a: u8) -> bool {return a > 0})
		testing.expect(t, inked)
	}

	@(test)
	text__tests__colr__a_mixed_batch_preserves_the_bitmap_format_of_each_glyph :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		engine := default_engine()
		defer font_face_engine_release(engine)
		file := #load(FONTS + "colr-mvg.ttf")
		font := font_face_engine_load(
			engine,
			Glyph_Font(1),
			font_data_from_dynamic(slice.clone_to_dynamic(file)),
			400,
			false,
		)
		defer font_face_shaper_release(font)
		if !testing.expect(t, font != nil, "the font loads") {
			return
		}
		ids: [2]Glyph_ID
		for c_, i in ([2]rune{'M', 'V'}) {
			ids[i], _ = font_face_shaper_glyph_of(font, c_)
		}
		batch := font_face_shaper_rasterize_sdf_batch(font, ids[:])
		defer delete(batch)
		testing.expect(t, !glyph_bitmap_is_color(&batch[0].bitmap))
		testing.expect(t, glyph_bitmap_is_color(&batch[1].bitmap))
		for &glyph in batch {
			glyph_destroy(&glyph)
		}
	}

	@(test)
	text__tests__colr__palette_selection_uses_background_flags_and_falls_back_to_the_first_palette :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// The first color of `palette`.
		color :: proc(palette: mln_style.Font_Palette) -> [4]u8 {
			file := #load(FONTS + "colr-palettes.ttf")
			face := face_with_palette(font_data_from_dynamic(slice.clone_to_dynamic(file)), 400.0, false, palette, nil)
			defer face_destroy(&face)
			return face_resolved_palette(&face)[0]
		}
		first, light := color({}), color({kind = .Light})
		testing.expect_value(t, first, [4]u8{255, 0, 0, 255})
		testing.expect_value(t, color({kind = .Dark}), [4]u8{0, 220, 240, 255})
		testing.expect_value(t, light, [4]u8{250, 200, 0, 255})
		testing.expect_value(t, color({index = 2}), light)
		testing.expect_value(t, color({index = 3}), first)
	}

	@(test)
	text__tests__colr__a_composite_applies_its_outer_clip_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// K clips two paints at 510 units. The edge covers 0.48 of pixel 24,
		// so its alpha is about 122. Applying the clip twice would give 59.
		font := shaper_of(#load(FONTS + "colr-clip.ttf"))
		defer support.arc_release(font)
		glyph := color_glyph_at(font, 'K', 2)
		defer glyph_destroy(&glyph)
		if testing.expect(t, glyph_bitmap_is_color(&glyph.bitmap)) {
			alpha := row_of(&glyph, 24)[24].a
			testing.expectf(t, 110 <= alpha && alpha <= 140, "%d", alpha)
		}
	}

	@(test)
	text__tests__colr__rounding_the_two_parts_of_a_gradient_preserves_total_opacity :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// B fades from foreground to blue over 875 units. At 24 px per em the
		// middle sample splits exactly in half before rounding to bytes.
		font := shaper_of(#load(FONTS + "colr-weights.ttf"))
		defer support.arc_release(font)
		for scale in ([2]u8{1, 2}) {
			glyph := color_glyph_at(font, 'B', scale)
			defer glyph_destroy(&glyph)
			testing.expect(t, glyph_bitmap_is_color(&glyph.bitmap)) or_continue
			center := 12 * int(scale)
			fixed := row_of(&glyph, center)
			// Two padding rows separate the fixed image and the foreground mask.
			foreground := row_of(&glyph, center + 2 * center + 2)
			if scale == 1 {
				testing.expect_value(t, [2]u8{fixed[10].a, foreground[10].a}, [2]u8{127, 128})
			}
			for own, x in fixed {
				testing.expect_value(t, own.rgb, [3]u8{0, 0, own.a})
				testing.expect_value(t, own.a, 255 - foreground[x].a)
			}
		}
	}

	@(test)
	text__tests__colr__raster_scale_changes_resolution_and_preserves_layout_size :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		font := shaper_of(#load(FONTS + "colr-scale.ttf"))
		defer support.arc_release(font)
		for scale in ([4]u8{1, 2, 4, 8}) {
			glyph := color_glyph_at(font, 'S', scale)
			defer glyph_destroy(&glyph)
			side := 24 * u32(scale)
			testing.expect_value(t, glyph_bitmap_size(&glyph.bitmap), mln_style.Size{side, side})
			testing.expect_value(t, glyph.metrics.texture_scale, [2]f32{f32(scale), f32(scale)})
			testing.expect_value(t, [2]u32{glyph.metrics.width, glyph.metrics.height}, [2]u32{24, 24})
		}
		// W is four em wide and would require a 768 px bitmap at 8x.
		wide := color_glyph_at(font, 'W', 8)
		defer glyph_destroy(&wide)
		width := glyph_bitmap_size(&wide.bitmap).width
		testing.expectf(t, 500 <= width && width <= GLYPH_MAX_COLOR_DIMENSION, "%d", width)
		testing.expect_value(t, wide.metrics.texture_scale.x, wide.metrics.texture_scale.y)
		testing.expect_value(t, wide.metrics.width, 96)
	}

	// E of `font`, one embedded image, has `pixels` at `scale`, all of `color`
	// at its first, and the logical size of an em.
	expect_logical_size :: proc(
		t: ^testing.T,
		font: []u8,
		scale: u8,
		pixels: [2]u32,
		color: [4]u8,
		loc := #caller_location,
	) {
		defer support.run_thread_destructors()
		shaper := shaper_of(font)
		defer support.arc_release(shaper)
		id, _ := shaper_glyph_of(shaper, 'E')
		testing.expect(t, shaper_is_color_glyph(shaper, id), loc = loc)
		glyph := shaper_atlas_glyph(shaper, id, scale)
		defer glyph_destroy(&glyph)
		if !testing.expect(t, glyph_bitmap_is_color(&glyph.bitmap), loc = loc) {
			return
		}
		testing.expect_value(t, glyph_bitmap_size(&glyph.bitmap), mln_style.Size{pixels.x, pixels.y}, loc = loc)
		testing.expect_value(t, row_of(&glyph, 0)[0], color, loc = loc)
		texture_scale := [2]f32{f32(pixels.x), f32(pixels.y)} / 24.0
		testing.expect_value(t, glyph.metrics.texture_scale, texture_scale, loc = loc)
		testing.expect_value(t, [2]u32{glyph.metrics.width, glyph.metrics.height}, [2]u32{24, 24}, loc = loc)
	}

	@(test)
	text__tests__colr__embedded_images_keep_their_logical_size__case_1_closest_sbix :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_logical_size(t, #load(FONTS + "sbix.ttf"), 2, {48, 48}, {220, 40, 40, 255})
	}

	@(test)
	text__tests__colr__embedded_images_keep_their_logical_size__case_2_large_sbix :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_logical_size(t, #load(FONTS + "sbix-large.ttf"), 1, {24, 24}, {40, 220, 40, 255})
	}

	@(test)
	text__tests__colr__embedded_images_keep_their_logical_size__case_3_anisotropic_cbdt :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_logical_size(t, #load(FONTS + "cbdt.ttf"), 1, {48, 24}, {30, 120, 240, 255})
	}

	@(test)
	text__tests__colr__embedded_images_keep_their_logical_size__case_4_large_cbdt :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_logical_size(t, #load(FONTS + "cbdt-large.ttf"), 1, {24, 24}, {30, 120, 240, 255})
	}

	@(test)
	text__tests__colr__embedded_images_keep_their_logical_size__case_5_skip_grayscale_cbdt :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_logical_size(t, #load(FONTS + "cbdt-mixed.ttf"), 1, {48, 48}, {10, 220, 90, 255})
	}
}
