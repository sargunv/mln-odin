#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
image__premultiply__tests__unpremultiplying_saturates_and_leaves_transparent_colors :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {3, 1},
		data = slice.clone_to_dynamic([]u8{128, 127, 127, 128, 10, 20, 30, 0, 200, 0, 0, 100}),
	}
	rgba := unpremultiply(image)
	defer mln_style.bitmap_image_destroy(&rgba)
	// (255 * 128 + 64) / 128 = 255, (255 * 127 + 64) / 128 = 253
	testing.expect(t, slice.equal(rgba.data[0:4], []u8{255, 253, 253, 128}))
	// a == 0 leaves the color untouched.
	testing.expect(t, slice.equal(rgba.data[4:8], []u8{10, 20, 30, 0}))
	// (255 * 200 + 50) / 100 = 510 saturates to 255.
	testing.expect(t, slice.equal(rgba.data[8:12], []u8{255, 0, 0, 100}))
}

// Premultiplying and unpremultiplying every (value, alpha) pair matches
// the rounded integer formulas: (c * a + 127) / 255 and
// (255 * c + a / 2) / a.
@(test)
image__premultiply__tests__every_value_and_alpha_follows_the_rounded_formulas :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := make([dynamic]u8, 0, 256 * 256 * 4)
	for a in 0 ..= 255 {
		for c in 0 ..= 255 {
			append(&data, u8(c), u8(c), u8(c), u8(a))
		}
	}
	pre := premultiply(mln_style.Bitmap_Image(mln_style.Unassociated){size = {256, 256}, data = data})
	defer mln_style.bitmap_image_destroy(&pre)
	for i in 0 ..< len(pre.data) / 4 {
		px := pre.data[i * 4:][:4]
		a, c := i32(i / 256), i32(i % 256)
		testing.expect_value(t, i32(px[0]), (c * a + 127) / 255)
	}
	un := unpremultiply(mln_style.bitmap_image_clone(&pre))
	defer mln_style.bitmap_image_destroy(&un)
	for i in 0 ..< min(len(un.data), len(pre.data)) / 4 {
		px, pre_px := un.data[i * 4:][:4], pre.data[i * 4:][:4]
		a, c := i32(pre_px[3]), i32(pre_px[0])
		expected := u8((255 * c + a / 2) / a) if a != 0 else u8(c)
		testing.expect_value(t, px[0], expected)
	}
}
