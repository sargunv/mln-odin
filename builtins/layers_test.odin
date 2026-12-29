#+test
#+private file
package mln_builtins

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

tile :: proc(wrap: i16, z: u8, x, y: u32) -> mln_engine.Unwrapped_Tile_ID {
	return mln_engine.Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
}

@(test)
layers__tests__tiles_are_disjoint_handles_uniform_mixed_wrap_and_overlap_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, tiles_are_disjoint({}))
	testing.expect(t, tiles_are_disjoint({tile(0, 14, 10, 20)}))
	testing.expect(t, tiles_are_disjoint({tile(0, 14, 10, 20), tile(0, 14, 11, 20), tile(0, 14, 10, 21)}))
	testing.expect(t, !tiles_are_disjoint({tile(0, 14, 10, 20), tile(0, 14, 10, 20)}))
	testing.expect(t, tiles_are_disjoint({tile(0, 0, 0, 0), tile(1, 0, 0, 0)}))
	testing.expect(t, tiles_are_disjoint({tile(0, 13, 5, 10), tile(0, 14, 12, 20), tile(0, 14, 13, 20)}))
	// A tile overlaps its descendants, but not those in another world copy.
	testing.expect(t, !tiles_are_disjoint({tile(0, 13, 5, 10), tile(0, 14, 10, 20)}))
	testing.expect(t, !tiles_are_disjoint({tile(0, 12, 2, 5), tile(0, 14, 11, 23)}))
	testing.expect(t, tiles_are_disjoint({tile(0, 13, 5, 10), tile(1, 14, 10, 20)}))
}

// Features order by their keys, NaN before every number and 0 as -0, and a
// later feature goes before an earlier one with an equal key.
@(test)
port__layers__sort_by_sort_key_puts_nans_first_and_reverses_ties :: proc(t: ^testing.T) {
	testkit.begin(t)
	Keyed :: struct {
		key: f32,
		id:  int,
	}
	nan := math.nan_f32()
	negative_zero := transmute(f32)u32(0x8000_0000)
	features := [?]Keyed{{1, 0}, {nan, 1}, {0, 2}, {negative_zero, 3}, {1, 4}, {-1, 5}, {nan, 6}}
	sort_by_sort_key(features[:], proc(feature: ^Keyed) -> f32 {return feature.key})
	ids: [len(features)]int
	for feature, i in features {
		ids[i] = feature.id
	}
	testing.expect_value(t, ids, [len(features)]int{6, 1, 5, 3, 2, 4, 0})
}

// An image is opaque if it has texels and each has a full alpha.
@(test)
port__layers__opaque_image_reads_every_texels_alpha :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1})
	defer mln_style.bitmap_image_destroy(&image)
	copy(image.data[:], []u8{0, 0, 0, 255, 9, 9, 9, 255})
	testing.expect(t, opaque_image(&image))
	image.data[7] = 254
	testing.expect(t, !opaque_image(&image))
	empty: mln_style.Premultiplied_Image
	testing.expect(t, !opaque_image(&empty))
}

// Only an opaque 2D draw writes depth and replaces what is under it.
@(test)
port__layers__opaque_2d_writes_depth_only_where_it_is_opaque :: proc(t: ^testing.T) {
	testkit.begin(t)
	color_mode, draw := opaque_2d(true, 7)
	testing.expect(t, color_mode == mln_gfx.COLOR_MODE_UNBLENDED)
	testing.expect_value(t, draw.order, 7)
	testing.expect(t, draw.opaque)
	testing.expect(t, draw.depth == mln_engine.Depth(mln_engine.Depth_Layer{sub_layer = .L0, mask = .Read_Write}))
	color_mode, draw = opaque_2d(false, -3)
	testing.expect(t, color_mode == mln_gfx.COLOR_MODE_ALPHA_BLENDED)
	testing.expect_value(t, draw.order, -3)
	testing.expect(t, !draw.opaque)
	testing.expect(t, draw.depth == mln_engine.Depth(mln_engine.Depth_Layer{sub_layer = .L0, mask = .Read_Only}))
}

// The shader clips tiles where the backend asks for it, but not on the globe.
@(test)
port__layers__shader_tile_clip_is_for_flat_tiles_of_a_backend_that_asks :: proc(t: ^testing.T) {
	testkit.begin(t)
	clips := mln_gfx.Caps {
		shader_tile_clip = true,
	}
	testing.expect(t, shader_tile_clip(&clips, .Mercator))
	testing.expect(t, !shader_tile_clip(&clips, .Globe))
	stencils: mln_gfx.Caps
	testing.expect(t, !shader_tile_clip(&stencils, .Mercator))
	testing.expect(t, slice.equal(tile_clip_defines[:], []string{"TILE_CLIP"}))
}

// An edge is a boundary edge if it runs along either axis outside the tile;
// the tile's own border isn't outside.
@(test)
port__layers__is_boundary_edge_finds_edges_along_the_outside_of_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	EXTENT :: i16(mln_style.EXTENT)
	testing.expect(t, is_boundary_edge({-1, 0}, {-1, 5}))
	testing.expect(t, is_boundary_edge({EXTENT + 1, 0}, {EXTENT + 1, 5}))
	testing.expect(t, is_boundary_edge({0, -1}, {5, -1}))
	testing.expect(t, is_boundary_edge({0, EXTENT + 1}, {5, EXTENT + 1}))
	testing.expect(t, !is_boundary_edge({0, 0}, {0, 5}))
	testing.expect(t, !is_boundary_edge({EXTENT, 0}, {EXTENT, 5}))
	testing.expect(t, !is_boundary_edge({0, 0}, {5, 0}))
	testing.expect(t, !is_boundary_edge({0, EXTENT}, {5, EXTENT}))
	testing.expect(t, !is_boundary_edge({-1, 0}, {EXTENT + 1, 5}))
	testing.expect(t, !is_boundary_edge({-1, 0}, {-2, 5}))
}

expect_ratio :: proc(t: ^testing.T, actual, expected, tolerance: f64, loc := #caller_location) {
	testing.expectf(t, abs(actual / expected - 1.0) <= tolerance, "%v, not %v", actual, expected, loc = loc)
}

// The equator's length spans a world's tiles, and a meter spans more units
// away from the equator, by `1 / cos(latitude)`, which is `cosh(pi / 2)` at the
// middle of the tiles of zoom 1.
@(test)
port__layers__mercator_tile_units_per_meter_grow_with_zoom_and_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	EQUATOR :: 2.0 * f64(math.PI) * f64(6_378_137.0)
	COSH_HALF_PI :: f64(2.509_178_478_658_056_8)
	units :: proc(z: u8, x, y: u32) -> f64 {
		return mercator_tile_units_per_meter(mln_style.canonical_tile_id_make(z, x, y))
	}
	expect_ratio(t, units(0, 0, 0), 8192.0 / EQUATOR, 1e-14)
	expect_ratio(t, units(1, 0, 0), 2.0 * 8192.0 / EQUATOR * COSH_HALF_PI, 1e-14)
	expect_ratio(t, units(1, 1, 1), 2.0 * 8192.0 / EQUATOR * COSH_HALF_PI, 1e-14)
}

// On a plane whose units are degrees, a meter east spans more units than one
// north away from the equator, and the scale is their geometric mean.
@(test)
port__layers__tile_units_per_ground_meter_average_the_two_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	METERS_PER_DEGREE :: f64(math.PI) * mln_style.MEAN_EARTH_RADIUS_M / 180.0
	crs := mln_style.crs_identity()
	delete(crs.name, crs.name_allocator)
	crs.name = strings.clone("test:equirectangular", crs.name_allocator)
	crs.meters_per_unit = METERS_PER_DEGREE
	crs.distance_metric = mln_style.DISTANCE_METRIC_EARTH
	world := mln_style.world_mapping_make(support.arc_create(crs, mln_style.crs_destroy))
	defer mln_style.world_mapping_destroy(&world)
	// The world is 180 degrees wide, so the tile's middle is at 45 degrees north.
	expect_ratio(
		t,
		tile_units_per_ground_meter(&world, mln_style.canonical_tile_id_make(1, 0, 0)),
		2.0 * 8192.0 / (180.0 * METERS_PER_DEGREE) / math.sqrt(math.cos(f64(math.PI) / 4.0)),
		1e-6,
	)
}
