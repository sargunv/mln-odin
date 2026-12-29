#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// An encoded image decodes as the image it was, up to the rounding of
// unpremultiplying and premultiplying it again.
@(test)
image__png_writer__tests__an_encoded_png_decodes_to_its_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	every_alpha := make([dynamic]u8)
	for y in u32(0) ..< 3 {
		for x in u32(0) ..< 256 {
			a := u8(x)
			c := min(u8((x * (y + 1)) % 256), a)
			append(&every_alpha, c, c / 2, 0, a)
		}
	}
	images := [?]mln_style.Premultiplied_Image {
		mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {1, 1},
			data = slice.clone_to_dynamic([]u8{128, 0, 0, 255}),
		},
		mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {1, 1},
			data = slice.clone_to_dynamic([]u8{128, 0, 0, 128}),
		},
		mln_style.Bitmap_Image(mln_style.Premultiplied){size = {256, 3}, data = every_alpha},
	}
	defer for &image in images {
		mln_style.bitmap_image_destroy(&image)
	}
	for &image in images {
		png_ := encode_png(&image)
		defer delete(png_)
		testing.expect(t, slice.equal(png_[:8], []u8{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}))
		decoded, err := decode_image(png_[:])
		defer mln_style.bitmap_image_destroy(&decoded)
		testing.expectf(t, err == nil, "%v decodes", image.size)
		expected := premultiply(unpremultiply(mln_style.bitmap_image_clone(&image)))
		defer mln_style.bitmap_image_destroy(&expected)
		testing.expectf(t, mln_style.bitmap_image_equal(&decoded, &expected), "%v", image.size)
	}
}

@(test)
image__png_writer__tests__a_truncated_png_fails_to_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in ([]string{"\x89PNG", "\x89PNGxxxxxxxx"}) {
		_, err := decode_png(transmute([]u8)data)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, "invalid PNG: no PNG signature")
		}
	}
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	defer mln_style.bitmap_image_destroy(&image)
	png_ := encode_png(&image)
	defer delete(png_)
	_, err := decode_png(png_[:40])
	if testing.expect(t, err != nil) {
		testing.expect(t, strings.has_prefix(err.message, "invalid PNG: "), err.message)
	}
}
