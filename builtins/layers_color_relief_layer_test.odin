#+test
#+private file
package mln_builtins

@(require) import "core:fmt" // feature: layer-color-relief
@(require) import "core:slice" // feature: layer-color-relief
@(require) import "core:strings" // feature: layer-color-relief
@(require) import "core:testing" // feature: layer-color-relief
@(require) import mln_engine "mln:engine" // feature: layer-color-relief
@(require) import mln_gfx "mln:gfx" // feature: layer-color-relief
@(require) import mln_style "mln:style" // feature: layer-color-relief
@(require) import "mln:support" // feature: layer-color-relief
@(require) import "mln:support/testkit" // feature: layer-color-relief
@(require) import serde_json "mln:third_party/serde_json" // feature: layer-color-relief

when FEATURE_LAYER_COLOR_RELIEF {
	// The slots that the layer binds are the program's.
	@(test)
	port__layers__color_relief__layer__const_asserts :: proc(t: ^testing.T) {
		testkit.begin(t)
		program := &programs_color_relief
		slot, ok := mln_gfx.program_texture_slot(program, "color_stops")
		testing.expect(t, ok)
		testing.expect_value(t, COLOR_STOPS_SLOT, slot)
		slot, ok = mln_gfx.program_texture_slot(program, "elevation_stops")
		testing.expect(t, ok)
		testing.expect_value(t, ELEVATION_STOPS_SLOT, slot)
		slot, ok = mln_gfx.program_texture_slot(program, "image")
		testing.expect(t, ok)
		testing.expect_value(t, COLOR_RELIEF_IMAGE_SLOT, slot)
	}

	// A bordered DEM image 8 texels a side, of distinct heights, whose
	// two-pixel border texels have `border` for green. The caller frees it with
	// `mln_style.bitmap_image_destroy`.
	dem_image :: proc(border: u8) -> mln_style.Premultiplied_Image {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{8, 8})
		for &texel, i in slice.reinterpret([][4]u8, image.data[:]) {
			x, y := i % 8, i / 8
			edge := x < 2 || y < 2 || x >= 6 || y >= 6
			// The low byte.
			texel = {1, border if edge else u8(i), u8((i * 7) & 0xff), 255}
		}
		return image
	}

	@(test)
	layers__color_relief__layer__tests__a_dems_border_holds_every_texel_a_backfill_changes :: proc(t: ^testing.T) {
		testkit.begin(t)
		unpack := mln_engine.dem_unpack_of(mln_style.Raster_Encoding_Mapbox{})
		backfilled := dem_image(200)
		defer mln_style.bitmap_image_destroy(&backfilled)
		// The heights before the backfill, with the border's written over
		// them.
		before := dem_image(10)
		defer mln_style.bitmap_image_destroy(&before)
		heights := half_heights(unpack, slice.reinterpret([][4]u8, before.data[:]))
		defer delete(heights)
		strips := border(unpack, &backfilled)
		defer {
			support.destroy_all(strips[:], strip_destroy)
			delete(strips, context.allocator)
		}
		for strip in strips {
			for height, i in strip.heights {
				row, column := u32(i) / strip.size.width, u32(i) % strip.size.width
				if row >= strip.size.height {
					break
				}
				heights[(strip.y + row) * 8 + strip.x + column] = height
			}
		}
		expected := half_heights(unpack, slice.reinterpret([][4]u8, backfilled.data[:]))
		defer delete(expected)
		testing.expectf(t, slice.equal(heights[:], expected[:]), "%v != %v", heights, expected)
	}

	// A DEM's border is its first and last two rows and, where rows are left
	// between them, their first and last two texels; an image too small for it
	// has none.
	@(test)
	port__layers__color_relief__layer__the_borders_strips_cover_it_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		unpack := mln_engine.dem_unpack_of(mln_style.Raster_Encoding_Mapbox{})
		// Each strip's x, y, width and height.
		expect_strips :: proc(
			t: ^testing.T,
			unpack: mln_engine.Dem_Unpack,
			width, height: u32,
			expected: [][4]u32,
			loc := #caller_location,
		) {
			image := mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{width, height})
			defer mln_style.bitmap_image_destroy(&image)
			strips := border(unpack, &image)
			defer {
				support.destroy_all(strips[:], strip_destroy)
				delete(strips, context.allocator)
			}
			testing.expect_value(t, len(strips), len(expected), loc)
			for strip, i in strips[:min(len(strips), len(expected))] {
				testing.expect_value(
					t,
					[4]u32{strip.x, strip.y, strip.size.width, strip.size.height},
					expected[i],
					loc,
				)
				testing.expect_value(t, len(strip.heights), int(strip.size.width * strip.size.height), loc)
			}
		}
		expect_strips(t, unpack, 6, 7, {{0, 0, 6, 2}, {0, 5, 6, 2}, {0, 2, 2, 3}, {4, 2, 2, 3}})
		expect_strips(t, unpack, 6, 4, {{0, 0, 6, 2}, {0, 2, 6, 2}})
		expect_strips(t, unpack, 3, 8, {})
		expect_strips(t, unpack, 8, 3, {})
	}

	// A height decodes by its DEM's encoding, and one that a half float can't
	// hold is the nearest that it can.
	@(test)
	port__layers__color_relief__layer__heights_clamp_to_a_half_float :: proc(t: ^testing.T) {
		testkit.begin(t)
		// `(r * 65536 + g * 256 + b) / 10 - 10000`.
		mapbox := half_heights(
			mln_engine.dem_unpack_of(mln_style.Raster_Encoding_Mapbox{}),
			{{1, 134, 160, 255}, {1, 138, 136, 0}, {255, 255, 255, 255}},
		)
		defer delete(mapbox)
		testing.expectf(t, slice.equal(mapbox[:], []f16{0, 100, 65504}), "%v", mapbox)
		// `r * 256 + g + b / 256 - 32768`.
		terrarium := half_heights(
			mln_engine.dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
			{{128, 3, 128, 255}, {0, 0, 0, 255}},
		)
		defer delete(terrarium)
		testing.expectf(t, slice.equal(terrarium[:], []f16{3.5, -32768}), "%v", terrarium)
	}

	// The values of a layer whose `color-relief-color` is the expression `json_`.
	// The caller frees their ramp, with
	// `mln_style.color_ramp_property_value_destroy`.
	ramp_values :: proc(
		t: ^testing.T,
		json_: string,
		loc := #caller_location,
	) -> mln_engine.Layer_Values(mln_style.Color_Relief) {
		value, json_err := serde_json.from_str(json_)
		defer serde_json.value_destroy(&value)
		if json_err != nil {
			testing.fail_now(t, "the ramp isn't JSON", loc)
		}
		functions := mln_style.functions_with_builtins()
		defer support.arc_release(functions)
		info := mln_style.Property_Info {
			name      = "color-relief-color",
			scope     = .Paint,
			elevation = true,
		}
		convertible := mln_style.convertible_from_t(&value)
		ramp, err := mln_style.color_ramp_property_value_convert(
			mln_style.Color_Ramp_Property_Value,
			&convertible,
			&info,
			functions,
		)
		if failure, failed := err.?; failed {
			testing.fail_now(t, failure.message, loc)
		}
		values: mln_engine.Layer_Values(mln_style.Color_Relief)
		values.transitioning.color_relief_color = {
			value = ramp,
		}
		return values
	}

	@(test)
	layers__color_relief__layer__tests__uniform_grid_detects_evenly_spaced_elevations :: proc(t: ^testing.T) {
		testkit.begin(t)
		fallback: [256]f32
		for &elevation, i in fallback {
			elevation = -500.0 + (f32(i) / 255.0) * 9500.0
		}
		min_elevation, inv_step, ok := uniform_grid(fallback[:])
		testing.expect(t, ok, "fallback ramp is uniform")
		testing.expect_value(t, min_elevation, -500.0)
		testing.expect(t, abs(inv_step - 255.0 / 9500.0) < 1e-6)

		expect_none :: proc(t: ^testing.T, elevations: []f32, loc := #caller_location) {
			_, _, uniform := uniform_grid(elevations)
			testing.expect(t, !uniform, loc = loc)
		}
		expect_none(t, {0.0, 100.0, 500.0})
		expect_none(t, {100.0})
		expect_none(t, {100.0, 100.0})
	}

	// An interpolated ramp keeps its own stops, each with the premultiplied color
	// there; the layer is opaque if every one is and so is the layer.
	@(test)
	port__layers__color_relief__layer__an_interpolated_ramp_keeps_its_stops :: proc(t: ^testing.T) {
		testkit.begin(t)
		type := &render_color_relief_layer_type
		values := ramp_values(
			t,
			`["interpolate", ["linear"], ["elevation"], -100, "red", 0, "rgba(255, 255, 255, 0.5)", 2500.5, "blue"]`,
		)
		defer mln_style.color_ramp_property_value_destroy(&values.transitioning.color_relief_color.value)
		layer := type.new(&values, context.allocator)
		defer type.destroy(&layer)
		testing.expect_value(t, layer.color_ramp_size, 3)
		testing.expect(t, layer.color_ramp_changed)
		testing.expect_value(t, layer.ramp_mode, RAMP_MODE_UBO)
		testing.expect_value(t, layer.ubo_elevations[0], [4]f32{-100, 0, 2500.5, 0})
		testing.expect_value(t, layer.ubo_colors[0], [4]f32{1, 0, 0, 1})
		testing.expect_value(t, layer.ubo_colors[1], [4]f32{0.5, 0.5, 0.5, 0.5})
		testing.expect_value(t, layer.ubo_colors[2], [4]f32{0, 0, 1, 1})
		testing.expect_value(t, layer.ubo_colors[3], [4]f32{})

		// Its colors aren't all opaque; those of the ramp it changes to are.
		opaque := ramp_values(t, `["interpolate", ["linear"], ["elevation"], 0, "red", 10, "blue"]`)
		defer mln_style.color_ramp_property_value_destroy(&opaque.transitioning.color_relief_color.value)
		evaluated := mln_engine.Evaluated_Layer(mln_style.Color_Relief) {
			paint = {color_relief_opacity = 1.0},
		}
		parameters := mln_style.property_evaluation_parameters_make(0.0)
		evaluation := type.evaluate(&layer, {&values, &parameters, &evaluated})
		testing.expect(t, evaluation.draws && !evaluation.opaque && !evaluation.drapes_by_zoom)
		testing.expect_value(t, layer.color_ramp_size, 3)
		parameters.layer_changed = true
		evaluation = type.evaluate(&layer, {&opaque, &parameters, &evaluated})
		testing.expect(t, evaluation.draws && evaluation.opaque && !evaluation.drapes_by_zoom)
		testing.expect_value(t, layer.color_ramp_size, 2)
		testing.expect_value(t, layer.ubo_elevations[0], [4]f32{0, 10, 0, 0})
		testing.expect_value(t, layer.ubo_colors[2], [4]f32{})
		evaluated.paint.color_relief_opacity = 0.5
		evaluation = type.evaluate(&layer, {&opaque, &parameters, &evaluated})
		testing.expect(t, evaluation.draws && !evaluation.opaque)
		evaluated.paint.color_relief_opacity = 0.0
		evaluation = type.evaluate(&layer, {&opaque, &parameters, &evaluated})
		testing.expect(t, !evaluation.draws)
	}

	// A ramp of another form is sampled evenly from 500 m under the sea to 9000 m
	// over it, and a layer without a ramp keeps the empty one it starts with.
	@(test)
	port__layers__color_relief__layer__another_ramp_is_sampled_over_the_earths_heights :: proc(t: ^testing.T) {
		testkit.begin(t)
		type := &render_color_relief_layer_type
		values := ramp_values(t, `["step", ["elevation"], "red", 4250, "blue"]`)
		defer mln_style.color_ramp_property_value_destroy(&values.transitioning.color_relief_color.value)
		layer := type.new(&values, context.allocator)
		defer type.destroy(&layer)
		testing.expect_value(t, layer.color_ramp_size, 256)
		testing.expect_value(t, layer.ramp_mode, RAMP_MODE_UNIFORM_TEXTURE)
		testing.expect_value(t, layer.ramp_min_elevation, -500)
		testing.expect(t, abs(layer.ramp_inv_step * 1900 - 51) < 1e-3)
		testing.expect(t, layer.ramp_opaque)
		colors := slice.reinterpret([][4]u8, layer.color_stops.data[:])
		// The 128th sample, at 4268.6 m, is the first past the step.
		testing.expect_value(t, colors[127], [4]u8{255, 0, 0, 255})
		testing.expect_value(t, colors[128], [4]u8{0, 0, 255, 255})

		undefined: mln_engine.Layer_Values(mln_style.Color_Relief)
		blank := type.new(&undefined, context.allocator)
		defer type.destroy(&blank)
		testing.expect_value(t, blank.color_ramp_size, 0)
		testing.expect_value(t, blank.ramp_mode, RAMP_MODE_UBO)
		testing.expect(t, blank.color_ramp_changed && !blank.ramp_opaque)
	}

	// Up to 64 stops are in the block. More are in textures, their elevations too
	// unless they are evenly spaced.
	@(test)
	port__layers__color_relief__layer__a_ramp_is_looked_up_by_its_stops :: proc(t: ^testing.T) {
		testkit.begin(t)
		type := &render_color_relief_layer_type
		ramp_of :: proc(stops: int, last: int) -> string {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, `["interpolate", ["linear"], ["elevation"]`)
			for i in 0 ..< stops {
				elevation := last if i == stops - 1 else 10 * i
				fmt.sbprintf(&b, `, %d, "%s"`, elevation, "red" if i % 2 == 0 else "rgba(0, 0, 255, 0.5)")
			}
			strings.write_string(&b, "]")
			return strings.to_string(b)
		}
		Case :: struct {
			stops, last:             int,
			mode:                    u32,
			min_elevation, inv_step: f32,
		}
		cases := [?]Case {
			{64, 630, RAMP_MODE_UBO, 0, 0},
			{65, 640, RAMP_MODE_UNIFORM_TEXTURE, 0, 0.1},
			{65, 9000, RAMP_MODE_TEXTURE_SEARCH, 0, 0},
		}
		for c in cases {
			values := ramp_values(t, ramp_of(c.stops, c.last))
			defer mln_style.color_ramp_property_value_destroy(&values.transitioning.color_relief_color.value)
			layer := type.new(&values, context.allocator)
			defer type.destroy(&layer)
			testing.expect_value(t, layer.ramp_mode, c.mode)
			testing.expect_value(t, layer.color_ramp_size, u32(c.stops))
			testing.expect_value(t, layer.ramp_min_elevation, c.min_elevation)
			testing.expect_value(t, layer.ramp_inv_step, c.inv_step)
			testing.expect(t, !layer.ramp_opaque)
			if c.mode == RAMP_MODE_UBO {
				testing.expect_value(t, layer.ubo_elevations[15], [4]f32{600, 610, 620, 630})
				testing.expect_value(t, layer.ubo_colors[63], [4]f32{0, 0, 0.5, 0.5})
				continue
			}
			colors := slice.reinterpret([][4]u8, layer.color_stops.data[:])
			testing.expect_value(t, len(colors), c.stops)
			testing.expect_value(t, colors[63], [4]u8{0, 0, 127, 127})
			testing.expect_value(t, colors[64], [4]u8{255, 0, 0, 255})
			if c.mode == RAMP_MODE_TEXTURE_SEARCH {
				stops := slice.reinterpret([][4]f32, layer.elevation_stops_data[:])
				testing.expect_value(t, len(stops), c.stops)
				testing.expect_value(t, stops[63], [4]f32{630, 0, 0, 1})
				testing.expect_value(t, stops[64], [4]f32{9000, 0, 0, 1})
			}
		}
	}
}
