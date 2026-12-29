#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "core:c/libc"
// feature: bench
@(require) import "core:math"
@(require) import "core:math/linalg"
// feature: bench
@(require) import "core:testing"
// feature: bench
@(require) import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import "mln:support/testkit"
// feature: bench

// Labels along lines over terrain: their glyphs draw where placement
// stands their collision circles.

// The ground comes from `mln_engine.bench_ground`, which exists with the
// `bench` feature.
when mln_engine.FEATURE_BENCH {
	// A DEM tile: 16 pixels a side, rising 7 m a pixel eastward and 3 m
	// southward from 100 m, in Terrarium. Free it with
	// `mln_style.bitmap_image_destroy`.
	terrarium_slope :: proc() -> mln_style.Premultiplied_Image {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
		for i in 0 ..< len(image.data) / 4 {
			x, y := u16(i % 16), u16(i / 16)
			height := 100 + 7 * x + 3 * y + 32768
			image.data[4 * i + 0] = u8(height >> 8)
			image.data[4 * i + 1] = u8(height & 0xff)
			image.data[4 * i + 2] = 0
			image.data[4 * i + 3] = 255
		}
		return image
	}

	// Ridges across a DEM tile: 16 px a side, at 100 m but for three columns
	// of every eight, 60 m higher. Free it with
	// `mln_style.bitmap_image_destroy`.
	terrarium_ridges :: proc() -> mln_style.Premultiplied_Image {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
		for i in 0 ..< len(image.data) / 4 {
			column := i % 16 % 8
			ridge := u16(60) if 3 <= column && column < 6 else u16(0)
			height := 100 + ridge + 32768
			image.data[4 * i + 0] = u8(height >> 8)
			image.data[4 * i + 1] = u8(height & 0xff)
			image.data[4 * i + 2] = 0
			image.data[4 * i + 3] = 255
		}
		return image
	}

	// A label along a line pitched with the map, over steep ground, draws each
	// glyph on its path, and placement stands each of its collision circles on
	// the same path: every glyph draws inside a circle, where the label
	// collides and a query finds it.
	@(test)
	layers__symbol__placement__terrain_labels_test__a_pitched_line_label_draws_its_glyphs_where_its_circles_collide :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		assert_glyphs_draw_in_circles(t, terrarium_slope, .Map)
	}

	// A label along a line, aligned with the viewport or pitched with the map,
	// over ridges between its line's vertices, lays its glyphs out on its path,
	// straight from vertex to vertex, and its collision circles stand on the
	// same path rather than on the ridges: every glyph draws inside a circle.
	@(test)
	layers__symbol__placement__terrain_labels_test__a_line_label_over_ridges_draws_its_glyphs_where_its_circles_collide :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		assert_glyphs_draw_in_circles(t, terrarium_ridges, .Viewport)
		assert_glyphs_draw_in_circles(t, terrarium_ridges, .Map)
	}

	// Places a 480 px label along a line across a tile, over the ground of
	// `dem` raised 100 times, aligned with the viewport or pitched with the map
	// (`pitch`), and checks that each glyph draws inside one of its
	// placed collision circles.
	assert_glyphs_draw_in_circles :: proc(
		t: ^testing.T,
		dem: proc() -> mln_style.Premultiplied_Image,
		pitch: Alignment,
	) {
		// A 1024 px view at zoom 10.5 over 45° N, 10° E, pitched 60°, and the
		// terrain tile under its center, which reads a quarter of its parent's
		// DEM tile.
		state := mln_engine.transform_state_default()
		defer mln_engine.transform_state_destroy(&state)
		mln_engine.transform_state_set_size(&state, {1024, 1024})
		center, center_err := mln_style.unwrapped_lat_lng_make(45.0, 10.0)
		if center_err != nil {
			testing.fail_now(t, center_err.message)
		}
		mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 10.5)
		mln_engine.transform_state_set_pitch(&state, math.to_radians(f64(60)))
		view := mln_engine.view_clone(&state.view)
		defer mln_engine.view_destroy(&view)
		tile := mln_engine.overscaled_tile_id_make(10, 0, mln_style.canonical_tile_id_make(10, 540, 368))
		dem_tile := mln_engine.overscaled_tile_id_make(9, 0, mln_style.canonical_tile_id_make(9, 270, 184))
		image := dem()
		defer mln_style.bitmap_image_destroy(&image)
		ground, ground_err := mln_engine.bench_ground(
			tile,
			dem_tile,
			&image,
			mln_style.Raster_Encoding_Terrarium{},
			100.0,
		)
		if message, failed := ground_err.?; failed {
			testing.fail_now(t, message)
		}
		defer support.arc_release(ground)
		unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile)
		zoom := f32(mln_engine.view_zoom(&view))
		layout: mln_style.Symbol_Layout_Properties(.Possibly_Evaluated)
		heights := symbol_heights_make(ground, unwrapped, &layout)
		projector := mln_engine.tile_projector_make(&view, unwrapped)

		// An east-west line across the tile's middle, up the DEM's slope, and a
		// 24 px label of 41 glyphs, 480 px long, at its middle.
		y := f32(i16(mln_style.EXTENT)) / 2.0
		anchor: [2]f32 = f32(mln_style.EXTENT) / 2.0
		line := [][2]i16 {
			{200, support.saturating_cast(i16, y)},
			{i16(mln_style.EXTENT) - 200, support.saturating_cast(i16, y)},
		}
		glyph_offsets := make([dynamic]f32, context.temp_allocator)
		for i in -20 ..= 20 {
			append(&glyph_offsets, f32(i) * 12.0)
		}
		pools: Placed_Symbol_Pools
		defer placed_symbol_pools_destroy(&pools)
		tile_distances := make([dynamic]f32, context.temp_allocator)
		for p in line {
			append(&tile_distances, linalg.distance(([2]f32)(p), anchor))
		}
		symbol := Placed_Symbol {
			anchor_point   = anchor,
			segment        = 0,
			lower_size     = 24.0,
			upper_size     = 24.0,
			line_offset    = {0.0, 0.0},
			writing_modes  = .Horizontal,
			line           = pool_range_extend(&pools.lines, line),
			tile_distances = pool_range_extend(&pools.tile_distances, tile_distances[:]),
			glyph_offsets  = pool_range_extend(&pools.glyph_offsets, glyph_offsets[:]),
			glyph_span     = {glyph_offsets[0], glyph_offsets[len(glyph_offsets) - 1]},
			start_index    = 0,
			angle          = 0.0,
			height_offset  = 0.0,
		}

		// The glyphs as they draw, in the viewport.
		alignment := Line_Label_Alignment {
			glyphs = {pitch = pitch, rotation = .Map},
			keep_upright = false,
		}
		size := Symbol_Size_Binder(
			Symbol_Size_Binder_Constant {
				layout_size = 24.0,
				covering_ranges = nil,
				expression = nil,
				default_value = 16.0,
				canonical = nil,
			},
		)
		vertices: [dynamic]Symbol_Dynamic_Layout_Vertex
		defer delete(vertices)
		scratch := line_placer_scratch_default()
		defer line_placer_scratch_destroy(&scratch)
		reproject_line_labels(
			&vertices,
			{symbol},
			{},
			&pools,
			&Line_Label_Projection {
				projector = &projector,
				heights = heights,
				size_binder = &size,
				translation = {},
				alignment = alignment,
			},
			&scratch,
			nil,
		)
		pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(unwrapped, 1.0, zoom)
		label_plane := label_plane_projector_make(&projector, heights, alignment.glyphs, pixels_to_tile_units, {})
		index := mln_engine.collision_index_make(&view, .Static)
		defer mln_engine.collision_index_destroy(&index)
		padding := index.viewport_padding
		view_size := mln_engine.view_size(&view)
		viewport := [2]f32{f32(view_size.width), f32(view_size.height)}
		glyphs := make([dynamic][2]f32, context.temp_allocator)
		for i := 0; i < len(vertices); i += 4 {
			vertex := vertices[i].a1
			clip := label_plane_projector_to_clip_space(&label_plane, {vertex[0], vertex[1]}, vertex[3])
			append(&glyphs, (clip * [2]f32{0.5, -0.5} + 0.5) * viewport + padding)
		}
		if !testing.expectf(
			t,
			len(glyph_offsets) == len(glyphs),
			"every glyph draws: %v of %v",
			len(glyphs),
			len(glyph_offsets),
		) {
			return
		}
		span := linalg.distance(glyphs[0], glyphs[len(glyphs) - 1])
		testing.expectf(t, span > 300.0, "the label spans %v px", span)

		// Its collision circles, a radius apart along the line, as placement
		// places them.
		radius := f32(12.0 * 16.0)
		count := support.saturating_cast(int, (f32(mln_style.EXTENT) - 400.0) / radius)
		circles := make([dynamic]Collision_Box, 0, count, context.temp_allocator)
		for i in 0 ..< count {
			x := 200.0 + f32(i) * radius
			append(
				&circles,
				Collision_Box {
					anchor = {x, y},
					x1 = -radius,
					y1 = -radius,
					x2 = radius,
					y2 = radius,
					signed_distance_from_anchor = x - anchor.x,
				},
			)
		}
		pixel_ratio := f32(
			mln_style.TILE_SIZE_D * f64(mln_engine.overscaled_tile_id_overscale_factor(tile)) / f64(mln_style.EXTENT),
		)
		part := Part_Collision {
			tile_projector  = &projector,
			label_plane     = &label_plane,
			heights         = heights,
			translation     = {},
			pixel_ratio     = pixel_ratio,
			scale           = f32(libc.exp2(f64(zoom) - f64(tile.overscaled_z))),
			pitch_factor    = f32(
				math.cos(mln_engine.view_pitch(&view)) * mln_engine.view_camera_to_center_distance(&view),
			),
			overlap_mode    = .Always,
			alignment       = alignment.glyphs,
			keep_upright    = false,
			avoid_edges     = nil,
			collision_group = mln_engine.COLLISION_GROUP_ALL,
			every_circle    = false,
		}
		feature := Collision_Feature {
			boxes = {},
			indexed_feature = {
				index = 0,
				source_layer_name = support.shared_string_create(""),
				bucket_leader_id = support.shared_string_create(""),
				sort_index = 0,
				bucket_instance_id = 0,
				collision_group_id = 0,
				overlap_mode = .Always,
				stands_at = nil,
			},
			line_collision = Line_Collision_Prebuilt{},
		}
		defer collision_feature_destroy(&feature)
		run := Label_Run {
			symbol          = &symbol,
			vertical_symbol = nil,
			pools           = &pools,
			font_size       = 24.0,
		}
		shapes: [dynamic]Maybe(mln_engine.Shape)
		defer delete(shapes)
		place_feature(&index, &part, &feature, circles[:], &run, nil, &shapes, &scratch)
		placed := make([dynamic]mln_engine.Shape_Circle, context.temp_allocator)
		for s in shapes {
			shape := s.? or_continue
			if circle, ok := shape.(mln_engine.Shape_Circle); ok {
				append(&placed, circle)
			}
		}
		testing.expectf(t, len(placed) > 4, "the label's circles: %v", placed)
		pitched := "pitched with the map" if pitch == .Map else "aligned with the viewport"
		for glyph, i in glyphs {
			nearest := math.INF_F32
			for circle in placed {
				nearest = support.min_num(nearest, linalg.distance(circle.center, glyph) - circle.radius)
			}
			testing.expectf(
				t,
				nearest <= 0.0,
				"%s: glyph %v at %v is %v px outside every circle: %v",
				pitched,
				i,
				glyph,
				nearest,
				placed,
			)
		}
	}
}
