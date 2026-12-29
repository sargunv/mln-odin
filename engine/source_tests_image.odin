#+test
#+private file
package mln_engine

// The world copies and tiles an image source draws in, and where its corners
// land.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(require_results)
location :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return lat_lng
}

// The locations of corners given as longitude and latitude.
@(require_results)
locations :: proc(corners: [4][2]f64) -> (locations_: [4]mln_style.Lat_Lng) {
	for corner, i in corners {
		locations_[i] = location(corner[1], corner[0])
	}
	return locations_
}

// A flat map `width` pixels wide and 256 high at `zoom`, centered at the
// equator and `lng`. Free it with `source_test_destroy`.
@(require_results)
image_view :: proc(width: u32, zoom: f64, lng: f64) -> Source_Test {
	test := source_test_make()
	err := transform_resize(&test.transform, {width, 256})
	fmt.assertf(err == nil, "the view resizes")
	source_test_look_at(&test, location(0.0, lng), zoom)
	return test
}

// A view of zoom 0 in `world`, centered at lng/lat 0, 0. Takes ownership of
// `world`. Free it with `source_test_destroy`.
@(require_results)
view_in :: proc(world: mln_style.World_Mapping) -> Source_Test {
	test := source_test_make()
	transform_set_projection(&test.transform, view_projection_planar(world))
	source_test_look_at(&test, mln_style.Lat_Lng{}, 0.0)
	return test
}

// An image source with an image on `corners`, `[lng, lat]` from the top
// left clockwise. Free it with `mln_style.source_destroy`.
@(require_results)
image_source_on :: proc(corners: [4][2]f64) -> mln_style.Source {
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{255, 0, 0, 255}),
	}
	without_image := mln_style.image_source("image", locations(corners))
	defer mln_style.source_destroy(&without_image)
	return edited(&without_image, set_image("image", image))
}

// Updates `render_source` to `source` for `test`'s view in `mode`, and the
// tiles it draws in.
refresh :: proc(
	render_source: ^Render_Image_Source,
	test: ^Source_Test,
	source: ^mln_style.Source,
	mode := Map_Mode.Static,
) {
	parameters := source_test_parameters(test, mode, nil)
	defer tile_parameters_destroy(&parameters)
	render_image_source_update(render_source, mln_style.source_clone(source), true, &parameters)
	transform := transform_parameters_make(&test.transform.state.view)
	defer transform_parameters_destroy(&transform)
	render_image_source_update_render_tiles(
		render_source,
		&Render_Tile_Parameters{transform = &transform, sort_by_y = false},
	)
}

// An image source with an image on `corners`, `[lng, lat]` from the top
// left clockwise, updated for `test`'s view. Free it with
// `render_image_source_destroy`.
@(require_results)
image_on :: proc(test: ^Source_Test, corners: [4][2]f64) -> Render_Image_Source {
	source := image_source_on(corners)
	defer mln_style.source_destroy(&source)
	render_source := render_image_source_make(mln_style.source_clone(&source), image_of(&source))
	refresh(&render_source, test, &source)
	return render_source
}

// An image source with an image from `west` to `east` and from 10° north
// to 10° south, updated for `test`'s view. Free it with
// `render_image_source_destroy`.
@(require_results)
image_between :: proc(test: ^Source_Test, west, east: f64) -> Render_Image_Source {
	return image_on(test, {{west, 10.0}, {east, 10.0}, {east, -10.0}, {west, -10.0}})
}

// An image draws in each world copy of it that the view sees, with wraps in
// range however far it is from the view's world, and in no copy out of view.
@(test)
source__tests__image__an_image_draws_in_each_world_copy_the_view_sees :: proc(t: ^testing.T) {
	testkit.begin(t)
	worlds :: f64(32768.0) * f64(360.0)
	// Each row gives the copies the view sees.
	Case :: struct {
		width:      u32,
		zoom:       f64,
		lng:        f64,
		west, east: f64,
		seen:       []i16,
	}
	cases := [?]Case {
		// A view of zoom 0 480 px wide sees from -168.75° to 168.75°: both
		// ends of an image from 150° to 200°, the east one in the world copy
		// west of the image's own, through the one root tile.
		{480, 0.0, 0.0, 150.0, 200.0, {-1, 0}},
		// An image wider than the world, in its own copy and those a world
		// east and west of it.
		{480, 0.0, 0.0, -200.0, 200.0, {-1, 0, 1}},
		// A view of three world copies: one in each world, and the east end
		// of the westernmost.
		{3 * 512, 0.0, 0.0, 150.0, 200.0, {-2, -1, 0, 1}},
		// A view from about 3.75° to 26.25° sees an image from 370° to 380°
		// only in its own world (wrap 0), not in the offscreen wrap 1.
		{256, 3.0, 15.0, 370.0, 380.0, {0}},
		// The same view sees an image 32768 worlds west of it, the farthest
		// a wrap reaches, only in wrap 0.
		{256, 3.0, 15.0, f64(10.0) - worlds, f64(20.0) - worlds, {0}},
	}
	for c in cases {
		test := image_view(c.width, c.zoom, c.lng)
		defer source_test_destroy(&test)
		render_source := image_between(&test, c.west, c.east)
		defer render_image_source_destroy(&render_source)
		drawn := make([dynamic]i16)
		defer delete(drawn)
		for tile in render_source.render_tiles {
			append(&drawn, tile.id.wrap)
		}
		support.sort_unstable(drawn[:])
		testing.expectf(
			t,
			slice.equal(drawn[:], c.seen),
			"%v° to %v° in a view %v px wide at zoom %v over %v°: %v != %v",
			c.west,
			c.east,
			c.width,
			c.zoom,
			c.lng,
			drawn,
			c.seen,
		)
	}
}

// Where the corners of `render_source`'s image land in the world square,
// from the top left clockwise, and how far a corner's rounding to its
// tile's units can move it.
@(require_results)
image_corners_in_world :: proc(render_source: ^Render_Image_Source) -> (corners: [4][2]f64, tolerance: f64) {
	render_tiles := render_source.render_tiles[:]
	fmt.assertf(len(render_tiles) > 0, "a tile the image draws in")
	tile := render_tiles[0].id
	image := first_image_tile(render_source)
	tiles := support.powi(f64(2.0), i32(tile.canonical.z))
	extent := f64(mln_style.EXTENT)
	place :: proc(tile: Unwrapped_Tile_ID, tiles, extent: f64, x, y: f32) -> [2]f64 {
		return {
			(f64(tile.wrap) * tiles + f64(tile.canonical.x) + f64(x) / extent) / tiles,
			(f64(tile.canonical.y) + f64(y) / extent) / tiles,
		}
	}
	top, bottom := image.quad.coords_top, image.quad.coords_bottom
	corners = {
		place(tile, tiles, extent, top[0], top[1]),
		place(tile, tiles, extent, top[2], top[3]),
		place(tile, tiles, extent, bottom[2], bottom[3]),
		place(tile, tiles, extent, bottom[0], bottom[1]),
	}
	return corners, 0.5 / (extent * tiles)
}

// The image tile that `render_source` gives as its first tile's contents.
// Borrowed: valid until the source's next update.
@(require_results)
first_image_tile :: proc(render_source: ^Render_Image_Source) -> ^Image_Tile {
	contents := make([dynamic]Maybe(Tile_Content))
	defer delete(contents)
	render_image_source_tile_contents(render_source, &contents)
	fmt.assertf(len(contents) > 0, "an image source's tile")
	content, ok := contents[0].?
	image, is_image := content.(^Image_Tile)
	fmt.assertf(ok && is_image, "an image source's tile")
	return image
}

// An image's corners land where the map's projection puts them: lat 60 to
// 30 is a sixth to a third of the way down the identity's world square,
// and 0.29 to 0.41 of the way down Mercator's.
@(test)
source__tests__image__an_images_corners_land_where_the_maps_projection_puts_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	corners := [4][2]f64{{0.0, 60.0}, {45.0, 60.0}, {45.0, 30.0}, {0.0, 30.0}}
	mercator: mln_style.World_Mapping
	in_mercator: [4][2]f64
	corner_locations := locations(corners)
	for &lat_lng, i in corner_locations {
		p := mln_style.world_mapping_world_from_lat_lng(&mercator, &lat_lng)
		in_mercator[i] = p
	}
	in_identity := [4][2]f64 {
		{0.5, f64(1.0) / f64(6.0)},
		{0.75, f64(1.0) / f64(6.0)},
		{0.75, f64(1.0) / f64(3.0)},
		{0.5, f64(1.0) / f64(3.0)},
	}
	Case :: struct {
		world:    mln_style.World_Mapping, // Owned.
		expected: [4][2]f64,
	}
	cases := [?]Case{{mercator, in_mercator}, {identity(), in_identity}}
	defer for &c in cases {
		mln_style.world_mapping_destroy(&c.world)
	}
	for &c in cases {
		test := view_in(mln_style.world_mapping_clone(&c.world))
		defer source_test_destroy(&test)
		render_source := image_on(&test, corners)
		defer render_image_source_destroy(&render_source)
		placed, tolerance := image_corners_in_world(&render_source)
		for place, i in placed {
			for axis in 0 ..< 2 {
				testkit.expect_abs_diff_eq(t, place[axis], c.expected[i][axis], epsilon = tolerance)
			}
		}
	}
}

// An image a few millimetres across, which a view shows only near the
// highest zoom a map allows, draws in tiles that exist, with its corners
// where the projection puts them.
@(test)
source__tests__image__a_tiny_image_draws_in_tiles_that_exist :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := source_test_make()
	defer source_test_destroy(&test)
	limits := test.transform.state.limits
	limits.max_zoom = MAX_ZOOM
	limits_err := transform_set_limits(&test.transform, limits)
	testing.expect(t, limits_err == nil, "the limits apply")
	source_test_look_at(&test, mln_style.Lat_Lng{}, MAX_ZOOM)
	// Between 2^-34 and 2^-33 of the world wide: narrower than a tile of
	// zoom 33, and more than two pixels at the view's zoom.
	half := 180.0 * math.pow(f64(2.0), f64(-33.25))
	corners := [4][2]f64{{-half, half}, {half, half}, {half, -half}, {-half, -half}}
	render_source := image_on(&test, corners)
	defer render_image_source_destroy(&render_source)

	tiles := render_source.render_tiles[:]
	testing.expect(t, len(tiles) > 0, "the image draws in no tile")
	for tile in tiles {
		id := tile.id.canonical
		_, err := mln_style.canonical_tile_id_make_checked(id.z, id.x, id.y)
		testing.expectf(t, err == nil, "%v/%v/%v", id.z, id.x, id.y)
	}
	mercator: mln_style.World_Mapping
	placed, tolerance := image_corners_in_world(&render_source)
	corner_locations := locations(corners)
	for &lat_lng, i in corner_locations {
		expected := mln_style.world_mapping_world_from_lat_lng(&mercator, &lat_lng)
		testkit.expect_abs_diff_eq(t, placed[i][0], expected.x, epsilon = tolerance)
		testkit.expect_abs_diff_eq(t, placed[i][1], expected.y, epsilon = tolerance)
	}
}

// An image outside a registered projection's world square draws nowhere.
@(test)
source__tests__image__an_image_outside_a_registered_projections_square_draws_nowhere :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The identity's square spans lng -90 to 90.
	test := view_in(identity())
	defer source_test_destroy(&test)
	outside := image_between(&test, 100.0, 120.0)
	defer render_image_source_destroy(&outside)
	testing.expect(t, len(outside.render_tiles) == 0)
	inside := image_between(&test, 60.0, 80.0)
	defer render_image_source_destroy(&inside)
	testing.expect_value(t, len(inside.render_tiles), 1)
}

// An image source that draws nowhere holds no frame back: the style tracks
// its image's own load.
@(test)
source__tests__image__an_image_out_of_view_is_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := image_view(256, 3.0, 15.0)
	defer source_test_destroy(&test)
	out_of_view := image_between(&test, 100.0, 110.0)
	defer render_image_source_destroy(&out_of_view)
	testing.expect(t, len(out_of_view.render_tiles) == 0)
	testing.expect(t, render_image_source_is_loaded(&out_of_view))
}

// Updating an image source while disabled still replaces its stored style
// source so it does not keep a stale version.
@(test)
source__tests__image__disabled_update_still_refreshes_style_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := image_view(256, 0.0, 0.0)
	defer source_test_destroy(&test)
	corners_a := locations({{0.0, 10.0}, {10.0, 10.0}, {10.0, 0.0}, {0.0, 0.0}})
	corners_b := locations({{20.0, 10.0}, {30.0, 10.0}, {30.0, 0.0}, {20.0, 0.0}})
	source_a := mln_style.image_source("image", corners_a)
	defer mln_style.source_destroy(&source_a)
	source_b := mln_style.image_source("image", corners_b)
	defer mln_style.source_destroy(&source_b)
	render_source := render_image_source_make(mln_style.source_clone(&source_a), image_of(&source_a))
	defer render_image_source_destroy(&render_source)

	parameters := source_test_parameters(&test, .Static, nil)
	defer tile_parameters_destroy(&parameters)
	render_image_source_update(&render_source, mln_style.source_clone(&source_b), false, &parameters)
	testing.expect(t, !render_source.base.enabled)
	testing.expect(t, mln_style.source_ptr_eq(&render_source.base.style_source, &source_b))
}

// Cached quad geometry updates when coordinates or projection change while
// panning across views updates visible world copies without losing placement.
@(test)
source__tests__image__cached_geometry_updates_on_coordinate_and_projection_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	test := view_in({})
	defer source_test_destroy(&test)
	corners_a := [4][2]f64{{0.0, 60.0}, {45.0, 60.0}, {45.0, 30.0}, {0.0, 30.0}}
	corners_b := [4][2]f64{{-45.0, 60.0}, {0.0, 60.0}, {0.0, 30.0}, {-45.0, 30.0}}
	source_a := image_source_on(corners_a)
	defer mln_style.source_destroy(&source_a)
	source_b := image_source_on(corners_b)
	defer mln_style.source_destroy(&source_b)
	render_source := render_image_source_make(mln_style.source_clone(&source_a), image_of(&source_a))
	defer render_image_source_destroy(&render_source)

	refresh(&render_source, &test, &source_a)
	mercator_a, tol := image_corners_in_world(&render_source)

	// Changing projection invalidates cached geometry for the same coordinates.
	transform_set_projection(&test.transform, view_projection_planar(identity()))
	refresh(&render_source, &test, &source_a)
	identity_a, identity_tol_a := image_corners_in_world(&render_source)
	expected_identity_a := [4][2]f64 {
		{0.5, f64(1.0) / f64(6.0)},
		{0.75, f64(1.0) / f64(6.0)},
		{0.75, f64(1.0) / f64(3.0)},
		{0.5, f64(1.0) / f64(3.0)},
	}
	for place, i in identity_a {
		testkit.expect_abs_diff_eq(t, place[0], expected_identity_a[i][0], epsilon = identity_tol_a)
		testkit.expect_abs_diff_eq(t, place[1], expected_identity_a[i][1], epsilon = identity_tol_a)
	}
	testing.expect(t, abs(mercator_a[0][1] - identity_a[0][1]) > tol)

	// Changing coordinates invalidates cached geometry in the same projection.
	refresh(&render_source, &test, &source_b)
	identity_b, identity_tol_b := image_corners_in_world(&render_source)
	expected_identity_b := [4][2]f64 {
		{0.25, f64(1.0) / f64(6.0)},
		{0.5, f64(1.0) / f64(6.0)},
		{0.5, f64(1.0) / f64(3.0)},
		{0.25, f64(1.0) / f64(3.0)},
	}
	for place, i in identity_b {
		testkit.expect_abs_diff_eq(t, place[0], expected_identity_b[i][0], epsilon = identity_tol_b)
		testkit.expect_abs_diff_eq(t, place[1], expected_identity_b[i][1], epsilon = identity_tol_b)
	}
}

Stub_Image :: struct {}

// A frame of a GPU image of `width` by `height` pixels: a strong reference,
// with a weak one to its image, to free with `support.weak_release`.
@(require_results)
stub_frame :: proc(width, height: u32) -> (frame: ^Shared_Image_Frame, weak: mln_gfx.Weak_Gpu_Image) {
	src := mln_gfx.gpu_image_create(Stub_Image{})
	weak = support.arc_downgrade(src)
	region := mln_gfx.Texture_Region {
		x    = 0,
		y    = 0,
		size = {width, height},
	}
	frame = shared_image_frame_create(Image_Frame_Texture{source = src, region = region})
	return frame, weak
}

@(require_results)
is_dropped :: proc(weak: ^mln_gfx.Weak_Gpu_Image) -> bool {
	image := support.weak_upgrade(weak^)
	defer support.arc_release(image)
	return image == nil
}

@(test)
source__tests__image__dynamic_image_source_refreshes_texture_in_place_without_changing_tile_identity :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	test := view_in({})
	defer source_test_destroy(&test)
	corners := locations({{0.0, 60.0}, {45.0, 60.0}, {45.0, 30.0}, {0.0, 30.0}})
	source := mln_style.image_source("overlay", corners)
	defer mln_style.source_destroy(&source)
	render_source := render_image_source_make(mln_style.source_clone(&source), image_of(&source))
	defer render_image_source_destroy(&render_source)

	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)

	upload :: proc(render_source: ^Render_Image_Source, gpu: ^Fake_Gpu, context_: ^Draw_Context) {
		status := render_image_source_upload(render_source, &gpu.gpu, context_)
		upload_status_destroy(&status)
	}

	frame1, weak1 := stub_frame(4, 4)
	defer support.weak_release(&weak1)
	testing.expect(t, render_image_source_set_frame(&render_source, frame1))
	testing.expect(t, !render_image_source_set_frame(&render_source, frame1), "same frame must not mark dirty again")
	refresh(&render_source, &test, &source, .Continuous)
	upload(&render_source, &gpu, &context_)

	tile1 := first_image_tile(&render_source)
	id1, stamp1 := tile1.id, image_tile_stamp(tile1)
	texture1 := image_tile_dynamic_texture(tile1)
	if !testing.expect(t, texture1 != nil, "expected an uploaded dynamic image tile") {
		support.arc_release(frame1)
		return
	}
	tex1 := store_shared_clone(texture1)
	defer store_shared_destroy(&tex1)

	// Publishing a second GPU frame keeps the same tile identity, stamp, and
	// texture handle, and drops the superseded GPU frame immediately.
	frame2, weak2 := stub_frame(8, 8)
	defer support.weak_release(&weak2)
	support.arc_release(frame1)
	testing.expect(t, render_image_source_set_frame(&render_source, frame2))
	testing.expect(t, is_dropped(&weak1), "superseded GPU frame must drop immediately")
	refresh(&render_source, &test, &source, .Continuous)
	upload(&render_source, &gpu, &context_)

	tile2 := first_image_tile(&render_source)
	id2, stamp2 := tile2.id, image_tile_stamp(tile2)
	texture2 := image_tile_dynamic_texture(tile2)
	if !testing.expect(t, texture2 != nil, "expected an uploaded dynamic image tile") {
		support.arc_release(frame2)
		return
	}
	tex2 := store_shared_clone(texture2)
	defer store_shared_destroy(&tex2)
	testing.expect_value(t, id2, id1)
	testing.expect_value(t, stamp2, stamp1)
	testing.expect_value(t, tex2.holder.key, tex1.holder.key)

	// Clearing the frame drops the GPU image immediately without needing `update()`.
	support.arc_release(frame2)
	testing.expect(t, render_image_source_set_frame(&render_source, nil))
	testing.expect(t, is_dropped(&weak2), "set_frame(None) must release the dynamic GPU image immediately")

	// An oversized first frame reports one failure without creating a texture,
	// and a later valid frame advances the tile stamp so cached empty draws rebuild.
	fresh := render_image_source_make(mln_style.source_clone(&source), image_of(&source))
	defer render_image_source_destroy(&fresh)
	oversized, weak_oversized := stub_frame(mln_gfx.gpu_caps(&gpu.gpu).max_texture_size + 1, 4)
	support.weak_release(&weak_oversized)
	defer support.arc_release(oversized)
	testing.expect(t, render_image_source_set_frame(&fresh, oversized))
	refresh(&fresh, &test, &source, .Continuous)
	upload(&fresh, &gpu, &context_)
	testing.expect(t, resources_device_take_failure(&context_.device) != nil)
	upload(&fresh, &gpu, &context_)
	testing.expect(t, resources_device_take_failure(&context_.device) == nil)
	empty_tile := first_image_tile(&fresh)
	testing.expect(t, image_tile_dynamic_texture(empty_tile) == nil)
	empty_stamp := image_tile_stamp(empty_tile)
	valid, weak_valid := stub_frame(4, 4)
	support.weak_release(&weak_valid)
	defer support.arc_release(valid)
	testing.expect(t, render_image_source_set_frame(&fresh, valid))
	parameters := source_test_parameters(&test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)
	render_image_source_update(&fresh, mln_style.source_clone(&source), true, &parameters)
	upload(&fresh, &gpu, &context_)
	ready_tile := first_image_tile(&fresh)
	testing.expect(t, image_tile_dynamic_texture(ready_tile) != nil)
	ready_stamp := image_tile_stamp(ready_tile)
	testing.expect(t, empty_stamp != ready_stamp)
}
