#+test
#+private file
package mln_builtins

@(require) import "core:testing" // feature: layer-background
@(require) import mln_engine "mln:engine" // feature: layer-background
@(require) import mln_gfx "mln:gfx" // feature: layer-background
@(require) import mln_style "mln:style" // feature: layer-background
@(require) import "mln:support/testkit" // feature: layer-background

when FEATURE_LAYER_BACKGROUND {
	// The slot that the layer binds is the program's.
	@(test)
	port__layers__background__layer__const_asserts :: proc(t: ^testing.T) {
		testkit.begin(t)
		slot, ok := mln_gfx.program_texture_slot(&programs_background_pattern, "image")
		testing.expect(t, ok)
		testing.expect_value(t, BACKGROUND_PATTERN_IMAGE_SLOT, slot)
	}

	@(test)
	layers__background__layer__tests__background_reuses_mercator_quad_and_caches_globe_grids_by_shape :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		with_resources(
			t,
			proc(t: ^testing.T, res: ^mln_engine.Resources) {
				geometry := background_geometry_default()
				defer background_geometry_destroy(&geometry)
				a := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(4, 1, 2), .Mercator)
				a_vb := mln_engine.vertex_buffer_clone(&a.vertices)
				defer mln_engine.vertex_buffer_destroy(&a_vb)
				a_ib := mln_engine.store_shared_clone(&a.indexes)
				defer mln_engine.store_shared_destroy(&a_ib)
				b := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(10, 50, 80), .Mercator)
				testing.expect(t, mln_engine.vertex_buffer_equal(&a_vb, &b.vertices))
				testing.expect(t, mln_engine.store_shared_equal(&a_ib, &b.indexes))

				// Two interior globe tiles at the same zoom share one grid buffer pair.
				g1 := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(3, 1, 3), .Globe)
				g1_vb := mln_engine.vertex_buffer_clone(&g1.vertices)
				defer mln_engine.vertex_buffer_destroy(&g1_vb)
				g1_ib := mln_engine.store_shared_clone(&g1.indexes)
				defer mln_engine.store_shared_destroy(&g1_ib)
				g2 := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(3, 5, 4), .Globe)
				testing.expect(t, mln_engine.vertex_buffer_equal(&g1_vb, &g2.vertices))
				testing.expect(t, mln_engine.store_shared_equal(&g1_ib, &g2.indexes))

				// Pole tiles get distinct grids from interior tiles and each other.
				north := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(3, 0, 0), .Globe)
				north_vb := mln_engine.vertex_buffer_clone(&north.vertices)
				defer mln_engine.vertex_buffer_destroy(&north_vb)
				south := background_geometry_get(&geometry, res, mln_style.canonical_tile_id_make(3, 0, 7), .Globe)
				testing.expect(t, !mln_engine.vertex_buffer_equal(&g1_vb, &north_vb))
				testing.expect(t, !mln_engine.vertex_buffer_equal(&g1_vb, &south.vertices))
				testing.expect(t, !mln_engine.vertex_buffer_equal(&north_vb, &south.vertices))

				// Returning to Mercator drops cached globe grids.
				background_geometry_prepare(&geometry, .Mercator)
				testing.expect(t, mln_style.sorted_map_is_empty(&geometry.globe_meshes))
			},
		)
	}

	// What the layer says it draws with these paint values, with a pattern set or
	// not.
	evaluation_of :: proc(color: mln_style.Color, opacity: f32, pattern: bool) -> mln_engine.Evaluation {
		type := &render_background_layer_type
		evaluated := mln_engine.Evaluated_Layer(mln_style.Background) {
			paint = {background_color = color, background_opacity = opacity},
		}
		values: mln_engine.Layer_Values(mln_style.Background)
		if pattern {
			values.transitioning.background_pattern = {
				value = mln_style.Property_Value(mln_style.Expression_Image)(
				mln_style.Expression_Image{image_id = "dots"},
				),
			}
		}
		layer: Render_Background_Layer
		return type.evaluate(&layer, {values = &values, evaluated = &evaluated})
	}

	// An opaque color draws in the opaque pass, and any color that shows is one
	// solid color, scaled by the opacity. A pattern is neither, and draws a drape
	// by the zoom. A layer without opacity draws nothing.
	@(test)
	port__layers__background__layer__evaluates_to_what_it_covers :: proc(t: ^testing.T) {
		testkit.begin(t)
		red := mln_style.color_rgba(1.0, 0.0, 0.0, 1.0)
		faint := mln_style.color_rgba(0.25, 0.0, 0.5, 0.5)

		evaluation := evaluation_of(red, 1.0, false)
		testing.expect(t, evaluation.draws && evaluation.opaque && !evaluation.drapes_by_zoom)
		testing.expect_value(t, evaluation.solid, red)

		evaluation = evaluation_of(red, 0.5, false)
		testing.expect(t, evaluation.draws && !evaluation.opaque && !evaluation.drapes_by_zoom)
		testing.expect_value(t, evaluation.solid, mln_style.Color{1.0, 0.0, 0.0, 0.5})

		evaluation = evaluation_of(faint, 1.0, false)
		testing.expect(t, evaluation.draws && !evaluation.opaque && !evaluation.drapes_by_zoom)
		testing.expect_value(t, evaluation.solid, faint)

		evaluation = evaluation_of(red, 1.0, true)
		testing.expect(t, evaluation.draws && !evaluation.opaque && evaluation.drapes_by_zoom)
		testing.expect(t, evaluation.solid == nil)

		for pattern in ([2]bool{false, true}) {
			evaluation = evaluation_of(red, 0.0, pattern)
			testing.expect(t, !evaluation.draws && !evaluation.opaque && !evaluation.drapes_by_zoom)
			testing.expect(t, evaluation.solid == nil)
		}
	}

	// A tile's draw stays while the layer draws in the passes it was made for
	// and, whatever its name, a pattern or none; and only a pattern crossfades.
	@(test)
	port__layers__background__layer__keeps_a_tile_of_its_passes_and_pattern :: proc(t: ^testing.T) {
		testkit.begin(t)
		type := &render_background_layer_type
		evaluated: mln_engine.Evaluated_Layer(mln_style.Background)
		evaluated.render_passes = mln_engine.PASSES_ALL
		values := mln_engine.Layer_Values(mln_style.Background) {
			evaluated = &evaluated,
		}
		cx := mln_engine.Tile_Cx(mln_style.Background) {
			values = &values,
		}
		layer: Render_Background_Layer
		tile := Background_Tile {
			built_for = {mln_engine.PASSES_ALL, false},
		}
		testing.expect(t, type.keeps(&layer, &cx, &tile))
		testing.expect(t, !type.crossfades(&values))
		evaluated.render_passes = {.Translucent}
		testing.expect(t, !type.keeps(&layer, &cx, &tile))
		evaluated.render_passes = mln_engine.PASSES_ALL
		values.transitioning.background_pattern = {
			value = mln_style.Property_Value(mln_style.Expression_Image)(
			mln_style.Expression_Image{image_id = "dots"},
			),
		}
		testing.expect(t, !type.keeps(&layer, &cx, &tile))
		testing.expect(t, type.crossfades(&values))
		tile.built_for = {mln_engine.PASSES_ALL, true}
		testing.expect(t, type.keeps(&layer, &cx, &tile))
	}
}
