#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// The expected pixels are libjpeg-turbo's (`djpeg -pnm`).

// The file at `path` in crates/core/engine; fails the test when it can't be
// read. Free it with `delete`.
read :: proc(t: ^testing.T, path: string) -> []u8 {
	data, ok := testkit.read_crate_file(t, "crates/core/engine", path)
	if !ok {
		testing.fail_now(t)
	}
	return data
}

tile :: proc(t: ^testing.T) -> []u8 {
	return read(t, "testdata/test/fixtures/image/tile.jpeg")
}

// The fixture, with its Adobe marker's color transform set to
// `transform` (0: CMYK, 2: YCCK).
adobe :: proc(t: ^testing.T, transform: u8) -> []u8 {
	data := read(t, "tests/fixtures/ycck.jpeg")
	adobe_ := strings.index(string(data), "Adobe")
	if adobe_ < 0 {
		testing.fail_now(t, "the fixture has no Adobe marker")
	}
	data[adobe_ + 11] = transform
	return data
}

// `adobe(t, transform)` with a second Adobe marker right before the scan, after
// the frame header, where transform 1 makes the four components YCbCr of which
// the last is ignored.
adobe_after_frame :: proc(t: ^testing.T, transform: u8) -> []u8 {
	data := adobe(t, transform)
	defer delete(data)
	marker := strings.index(string(data), "Adobe") - 4
	scan := strings.index(string(data), "\xff\xda\x00\x0e")
	if marker < 0 || scan < 0 {
		testing.fail_now(t, "the fixture has no Adobe marker or scan")
	}
	return slice.concatenate([][]u8{data[:scan], data[marker:][:16], data[scan:]})
}

// `decode_jpeg(data).unwrap()`. Takes ownership of `data`; free the image
// with `mln_style.bitmap_image_destroy`.
decoded :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> mln_style.Premultiplied_Image {
	defer delete(data)
	image, err := decode_jpeg(data)
	if err != nil {
		testing.fail_now(t, "the JPEG doesn't decode", loc)
	}
	return image
}

@(test)
image__jpeg_reader__tests__opaque :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := decoded(t, tile(t))
	defer mln_style.bitmap_image_destroy(&image)
	opaque := true
	for i in 0 ..< len(image.data) / 4 {
		opaque &= image.data[i * 4 + 3] == 255
	}
	testing.expect(t, opaque)
}

@(test)
image__jpeg_reader__tests__grayscale_is_replicated :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := decoded(t, read(t, "tests/fixtures/gray.jpeg"))
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect(t, slice.equal(image.data[:4], []u8{111, 111, 111, 255}))
	replicated := true
	for i in 0 ..< len(image.data) / 4 {
		p := image.data[i * 4:][:4]
		replicated &= p[0] == p[1] && p[1] == p[2]
	}
	testing.expect(t, replicated)
}

// The fixture's first pixel stores C' = 5, M' = 139, Y' = 130 and
// K' = 115 (inverted, as Adobe stores CMYK), so R = 5 * 115 / 255 = 2,
// G = 139 * 115 / 255 = 63 and B = 130 * 115 / 255 = 59.
@(test)
image__jpeg_reader__tests__cmyk_converts_to_rgb :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := decoded(t, adobe(t, 0))
	defer mln_style.bitmap_image_destroy(&image)
	testing.expectf(t, slice.equal(image.data[:4], []u8{2, 63, 59, 255}), "%v", image.data[:4])
}

// As YCCK, the first pixel's YCC is the RGB (8, 0, 24), so C' = 247,
// M' = 255, Y' = 231 and K' = 115.
@(test)
image__jpeg_reader__tests__ycck_converts_to_rgb :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := decoded(t, adobe(t, 2))
	defer mln_style.bitmap_image_destroy(&image)
	testing.expectf(t, slice.equal(image.data[:4], []u8{111, 115, 104, 255}), "%v", image.data[:4])
}

@(test)
image__jpeg_reader__tests__malformed :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := tile(t)
	defer delete(data)
	for bytes_ in ([][]u8{data[:2], data[:len(data) / 2], {0xff, 0xd8, 0xff, 0xc0, 0x00, 0x02}}) {
		image, err := decode_jpeg(bytes_)
		defer mln_style.bitmap_image_destroy(&image)
		if testing.expectf(t, err != nil, "%d bytes fail to decode", len(bytes_)) {
			testing.expect(t, strings.has_prefix(err.message, "invalid JPEG: "), err.message)
		}
	}
}

@(test)
image__jpeg_reader__tests__corrupt_never_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := adobe(t, 2)
	defer delete(data)
	for len_ in 0 ..< len(data) {
		image, _ := decode_jpeg(data[:len_])
		mln_style.bitmap_image_destroy(&image)
		free_all(context.temp_allocator)
	}
	seed := u64(0x2545_f491_4f6c_dd1d)
	for _ in 0 ..< 2000 {
		corrupt := slice.clone(data)
		defer delete(corrupt)
		for _ in 0 ..< 3 {
			seed ~= seed << 13
			seed ~= seed >> 7
			seed ~= seed << 17
			at := 2 + int(seed % u64(len(corrupt) - 2))
			corrupt[at] = u8(seed >> 32)
		}
		image, _ := decode_jpeg(corrupt)
		mln_style.bitmap_image_destroy(&image)
		free_all(context.temp_allocator)
	}
}

// The three fixtures decode to the pixels that zune-jpeg 0.5.15 decodes, up to
// the rounding of the two decoders' inverse transforms and upsamplers. The
// goldens are `engine_image_oracle jpeg-golden`'s (testdata/image/README.md).
@(test)
port__image__jpeg_reader__files_decode_as_zune_jpeg_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		golden: string,
		data:   []u8, // Owned.
		bound:  int, // The largest difference of a channel.
	}
	cases := [?]Case {
		{"tile", tile(t), 4},
		{"gray", read(t, "tests/fixtures/gray.jpeg"), 1},
		{"cmyk", adobe(t, 0), 1},
		{"ycck", adobe(t, 2), 1},
		{"ycbcr", adobe_after_frame(t, 1), 2},
	}
	for c in cases {
		defer delete(c.data)
		image, err := decode_jpeg_straight(c.data)
		defer mln_style.bitmap_image_destroy(&image)
		testing.expectf(t, err == nil, "%s decodes", c.golden)
		golden_data, ok := testkit.read_package_file(t, fmt.tprintf("testdata/image/jpeg_%s.png", c.golden))
		if !ok {
			continue
		}
		defer delete(golden_data)
		golden, golden_err := decode_png_straight(golden_data)
		defer mln_style.bitmap_image_destroy(&golden)
		testing.expectf(t, golden_err == nil, "the golden of %s decodes", c.golden)
		if !testing.expectf(t, image.size == golden.size, "%s: %v", c.golden, image.size) {
			continue
		}
		largest := 0
		for value, i in image.data {
			largest = max(largest, abs(int(value) - int(golden.data[i])))
		}
		testing.expectf(t, largest <= c.bound, "%s: a channel differs by %d", c.golden, largest)
	}
}
