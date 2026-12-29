#+test
#+private file
package mln_builtins

@(require) import "core:testing" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import mln_engine "mln:engine" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import "mln:support" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import "mln:support/testkit" // feature: layer-background, layer-fill, layer-fill-extrusion

when FEATURE_LAYER_BACKGROUND || FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION {
	// A tile's corner is exact past what an `i32` holds, at the zooms the
	// map reaches and in world copies away from the first, so that
	// neighboring tiles' patterns meet.
	@(test)
	layers__pattern__tests__a_tiles_pattern_corner_is_exact_at_every_zoom_and_world_copy :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			wrap:     i16,
			z:        u8,
			x, y:     u32,
			int_zoom: u8,
			corner:   [2]i64,
		}
		column := u32(1) << 22
		for c_ in ([]Case{{0, 2, 1, 3, 2, {512, 1536}}, {0, 2, 1, 3, 3, {1024, 3072}}, {-1, 2, 0, 0, 2, {-2048, 0}}, {0, 23, column, column + 1, 23, {1 << 31, (1 << 31) + 512}}, {0, 23, column + 1, 0, 23, {(1 << 31) + 512, 0}}, {1, 22, 0, 0, 22, {1 << 31, 0}}, {0, 25, (1 << 25) - 1, (1 << 25) - 1, 25, {(1 << 34) - 512, (1 << 34) - 512}}}) {
			tile_id := mln_engine.Unwrapped_Tile_ID{c_.wrap, mln_style.canonical_tile_id_make(c_.z, c_.x, c_.y)}
			upper, lower := pattern_pixel_coord(tile_id, c_.int_zoom)
			pixel: [2]i64
			for &value, axis in pixel {
				value = support.saturating_cast(i64, upper[axis]) * 65_536 + support.saturating_cast(i64, lower[axis])
			}
			testing.expectf(
				t,
				pixel == c_.corner,
				"%v: %v, not %v, at zoom %d",
				tile_id,
				pixel,
				c_.corner,
				c_.int_zoom,
			)
		}
	}
}
