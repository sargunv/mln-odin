#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"
import mln_wire "mln:wire"

MAPBOX :: mln_style.Raster_Encoding_Mapbox{}
TERRARIUM :: mln_style.Raster_Encoding_Terrarium{}

// An image with alpha 1 and pseudo-random other channels (any values
// do). Free it with `mln_style.bitmap_image_destroy`.
fake_image :: proc(size: mln_style.Size) -> mln_style.Premultiplied_Image {
	img := mln_style.bitmap_image_make(mln_style.Premultiplied, size)
	state: u32 = 12345
	for i in 0 ..< mln_style.bitmap_image_bytes(&img) {
		state = state * 1_103_515_245 + 12345
		img.data[i] = 1 if (i + 1) % 4 == 0 else u8((state >> 16) % 255)
	}
	return img
}

// The DEM of `image`; ends the test if there is none. Takes ownership of
// `image`; free the DEM with `dem_data_destroy`.
dem_of :: proc(
	t: ^testing.T,
	image: mln_style.Premultiplied_Image,
	encoding: mln_style.Raster_Encoding,
	loc := #caller_location,
) -> DEM_Data {
	image := image
	defer mln_style.bitmap_image_destroy(&image)
	dem, err := dem_data_make(&image, encoding)
	if err != nil {
		testing.fail_now(t, "dem_data_make failed", loc)
	}
	return dem
}

@(test)
tile__dem_data__tests__a_square_dem_of_either_encoding_gets_a_two_pixel_border :: proc(t: ^testing.T) {
	testkit.begin(t)
	for encoding in ([]mln_style.Raster_Encoding{MAPBOX, TERRARIUM}) {
		demdata := dem_of(t, fake_image({16, 16}), encoding)
		defer dem_data_destroy(&demdata)
		testing.expect_value(t, [2]i32{demdata.dim, demdata.stride}, [2]i32{16, 20})
		testing.expect_value(t, mln_style.bitmap_image_bytes(&demdata.image.premultiplied_image), 20 * 20 * 4)
	}
	image := fake_image({16, 8})
	defer mln_style.bitmap_image_destroy(&image)
	dem, err := dem_data_make(&image, MAPBOX)
	defer dem_data_destroy(&dem)
	testing.expect_value(t, err, "raster-dem tiles must be square.")
}

@(test)
tile__dem_data__tests__custom_encoding_decodes_with_its_factors :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	copy(image.data[:], []u8{10, 20, 30, 255})
	encoding := mln_style.Raster_Encoding_Custom {
		red_factor   = 100.0,
		green_factor = 10.0,
		blue_factor  = 0.5,
		base_shift   = 1000.0,
	}
	demdata := dem_of(t, image, encoding)
	defer dem_data_destroy(&demdata)

	// 10 * 100 + 20 * 10 + 30 * 0.5 - 1000
	testing.expect_value(t, dem_data_get(&demdata, 0, 0), 215.0)
}

// Checks the range of `dem`.
expect_range :: proc(t: ^testing.T, dem: ^DEM_Data, want: [2]f32, message: string, loc := #caller_location) {
	low, high := dem_data_range(dem)
	testing.expectf(t, [2]f32{low, high} == want, "%s: got %v, want %v", message, [2]f32{low, high}, want, loc = loc)
}

// The range is of the tile's own pixels, not its border, which a
// neighbour's lower or higher edge fills.
@(test)
tile__dem_data__tests__range_of_the_interior :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Terrarium heights 0, 1, 2, 3 m (r 128, g = height).
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
	defer mln_style.bitmap_image_destroy(&image)
	for i in 0 ..< len(image.data) / 4 {
		texel := [4]u8{128, u8(i), 0, 255}
		copy(image.data[i * 4:], texel[:])
	}
	dem := dem_of(t, mln_style.bitmap_image_clone(&image), TERRARIUM)
	defer dem_data_destroy(&dem)
	testing.expectf(t, dem.range == nil, "decoded only when read")
	expect_range(t, &dem, {0.0, 3.0}, "the interior")

	testing.expect_value(t, dem_data_height_limit(&dem), 3.0)
	deep_image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
	for i in 0 ..< 4 {
		texel := [4]u8{0, 0, 0, 255}
		copy(deep_image.data[i * 4:], texel[:])
	}
	deep := dem_of(t, deep_image, TERRARIUM)
	defer dem_data_destroy(&deep)
	shared := dem_data_clone(&dem)
	defer dem_data_destroy(&shared)
	dem_data_backfill_border(&dem, &deep, -1, 0)
	expect_range(t, &dem, {0.0, 3.0}, "the interior")
	fresh := dem_of(t, mln_style.bitmap_image_clone(&image), TERRARIUM)
	defer dem_data_destroy(&fresh)
	dem_data_backfill_border(&fresh, &deep, -1, 0)
	expect_range(t, &fresh, {0.0, 3.0}, "a range read after a backfill")
	testing.expect_value(t, dem_data_get(&dem, -1, 0), -32768.0)
	testing.expect_value(t, dem_data_height_limit(&dem), 32768.0)
	testing.expectf(t, dem_data_get(&shared, -1, 0) == 0.0, "a backfill copies a shared image")

	empty := dem_of(t, mln_style.bitmap_image_default(mln_style.Premultiplied), MAPBOX)
	defer dem_data_destroy(&empty)
	expect_range(t, &empty, {0.0, 0.0}, "no pixels")
}

// Until a neighbour fills it, the border repeats the nearest pixel.
@(test)
tile__dem_data__tests__the_border_starts_as_the_nearest_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem1 := dem_of(t, fake_image({4, 4}), MAPBOX)
	defer dem_data_destroy(&dem1)

	for x in i32(-2) ..< 6 {
		for y in i32(-2) ..< 6 {
			got := dem_data_get(&dem1, x, y)
			want := dem_data_get(&dem1, clamp(x, 0, 3), clamp(y, 0, 3))
			testing.expectf(t, got == want, "at (%v, %v): got %v, want %v", x, y, got, want)
		}
	}
}

@(test)
tile__dem_data__tests__a_neighbour_fills_the_border_on_its_side_with_its_facing_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem := dem_of(t, fake_image({4, 4}), MAPBOX)
	defer dem_data_destroy(&dem)
	neighbour := dem_of(t, fake_image({4, 4}), MAPBOX)
	defer dem_data_destroy(&neighbour)
	// The pixels of columns `xs` and rows `ys` (each from its first to before
	// its second), row by row, in temp memory.
	strip :: proc(xs, ys: [2]i32) -> [][2]i32 {
		pixels := make([dynamic][2]i32, context.temp_allocator)
		for y in ys[0] ..< ys[1] {
			for x in xs[0] ..< xs[1] {
				append(&pixels, [2]i32{x, y})
			}
		}
		return pixels[:]
	}
	Case :: struct {
		dx, dy: i8,
		border: [][2]i32,
		facing: [][2]i32,
	}
	cases := []Case {
		{-1, 0, strip({-2, 0}, {0, 4}), strip({2, 4}, {0, 4})},
		{0, -1, strip({0, 4}, {-2, 0}), strip({0, 4}, {2, 4})},
		{1, 0, strip({4, 6}, {0, 4}), strip({0, 2}, {0, 4})},
		{0, 1, strip({0, 4}, {4, 6}), strip({0, 4}, {0, 2})},
		{-1, 1, strip({-2, 0}, {4, 6}), strip({2, 4}, {0, 2})},
		{1, 1, strip({4, 6}, {4, 6}), strip({0, 2}, {0, 2})},
		{-1, -1, strip({-2, 0}, {-2, 0}), strip({2, 4}, {2, 4})},
		{1, -1, strip({4, 6}, {-2, 0}), strip({0, 2}, {2, 4})},
	}
	for c in cases {
		dem_data_backfill_border(&dem, &neighbour, c.dx, c.dy)
		for i in 0 ..< min(len(c.border), len(c.facing)) {
			p, f := c.border[i], c.facing[i]
			got := dem_data_get(&dem, p.x, p.y)
			want := dem_data_get(&neighbour, f.x, f.y)
			testing.expectf(t, got == want, "(%v, %v) at (%v, %v): got %v, want %v", c.dx, c.dy, p.x, p.y, got, want)
		}
	}
}

// A neighbour of another size leaves the border as it is.
@(test)
tile__dem_data__tests__backfill_border_of_another_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem := dem_of(t, fake_image({4, 4}), MAPBOX)
	defer dem_data_destroy(&dem)
	border := dem_data_get(&dem, -1, -1)
	larger := dem_of(t, fake_image({8, 8}), MAPBOX)
	defer dem_data_destroy(&larger)
	empty := dem_of(t, mln_style.bitmap_image_default(mln_style.Premultiplied), MAPBOX)
	defer dem_data_destroy(&empty)
	for d in ([][2]i8{{-1, -1}, {0, 1}, {1, 0}}) {
		dem_data_backfill_border(&dem, &larger, d.x, d.y)
		dem_data_backfill_border(&dem, &empty, d.x, d.y)
	}
	testing.expect_value(t, dem_data_get(&dem, -1, -1), border)
	copy_of_empty := dem_data_clone(&empty)
	defer dem_data_destroy(&copy_of_empty)
	dem_data_backfill_border(&empty, &copy_of_empty, -1, -1)
}

// A DEM reads back with its members and pixels and a new image id, and one
// whose sizes don't fit one another doesn't.
@(test)
port__tile__dem_data__only_a_dem_that_new_makes_reads_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem := dem_of(t, fake_image({4, 4}), TERRARIUM)
	defer dem_data_destroy(&dem)

	read_back :: proc(t: ^testing.T, dem: ^DEM_Data) -> (back: DEM_Data, ok: bool, error: Maybe(string)) {
		w := mln_wire.writer_make()
		dem_data_write(dem, &w)
		bytes_, err := mln_wire.writer_finish(w)
		defer delete(bytes_)
		testing.expect_value(t, err, nil)
		r := mln_wire.Reader {
			bytes = bytes_[:],
		}
		back, ok = dem_data_read(DEM_Data, &r)
		return back, ok, r.error
	}

	back, ok, _ := read_back(t, &dem)
	defer dem_data_destroy(&back)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, [2]i32{back.dim, back.stride}, [2]i32{4, 8})
	testing.expect_value(t, back.encoding, dem.encoding)
	testing.expect(t, slice.equal(back.image.premultiplied_image.data[:], dem.image.premultiplied_image.data[:]))
	testing.expect(t, back.image_id != dem.image_id)

	Case :: struct {
		dim, stride:   i32,
		width, height: u32,
	}
	// Without its border, of less than no pixels, of another shape with as many
	// bytes, and of a side that no image has.
	for c in ([]Case{{3, 8, 8, 8}, {-1, 3, 3, 3}, {4, 8, 4, 16}, {-6, -2, 0, 0}}) {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {c.width, c.height})
		odd := DEM_Data {
			dim      = c.dim,
			stride   = c.stride,
			encoding = TERRARIUM,
			image    = mln_style.shared_premultiplied_image_create(image),
		}
		defer dem_data_destroy(&odd)
		bad, bad_ok, error := read_back(t, &odd)
		defer dem_data_destroy(&bad)
		testing.expectf(t, !bad_ok, "%v", c)
		testing.expect_value(t, error, "DEM data that `new` can't make")
	}
}

// A copy shares the image and keeps the range that was read.
@(test)
port__tile__dem_data__a_copy_keeps_the_range_that_was_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	defer mln_style.bitmap_image_destroy(&image)
	copy(image.data[:], []u8{128, 7, 0, 255})
	dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
	defer dem_data_destroy(&dem)
	testing.expect(t, err == nil)
	unread := dem_data_clone(&dem)
	defer dem_data_destroy(&unread)
	testing.expect(t, unread.range == nil)
	low, high := dem_data_range(&dem)
	testing.expect_value(t, [2]f32{low, high}, [2]f32{7, 7})
	read := dem_data_clone(&dem)
	defer dem_data_destroy(&read)
	testing.expect_value(t, read.range, [2]f32{7, 7})
	testing.expect_value(t, read.image_id, dem.image_id)
	testing.expect(t, read.image == dem.image)
	low, high = dem_data_range(&unread)
	testing.expect_value(t, [2]f32{low, high}, [2]f32{7, 7})
	testing.expect(t, slice.equal(dem.image.premultiplied_image.data[:4], []u8{128, 7, 0, 255}))
}
