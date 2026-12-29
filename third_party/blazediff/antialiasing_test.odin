#+test
#+private file
package mln_third_party_blazediff

import "core:testing"
import "mln:support/testkit"

filled :: proc(width, height: u32, pixel: u32) -> Image {
	img := image_make(width, height)
	pixels := words(img.data[:])
	for &p in pixels {
		p = pixel
	}
	return img
}

@(test)
port__antialiasing__tests__test_solid_region_not_antialiased :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An image with a solid region: the entire image white.
	img := filled(10, 10, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img)

	// Center pixel should NOT be antialiased (all neighbors identical)
	testing.expect(t, !is_antialiased(&img, &img, 5, 5))
}

@(test)
port__antialiasing__tests__test_edge_pixel_handling :: proc(t: ^testing.T) {
	testkit.begin(t)
	img := filled(10, 10, pack_pixel(255, 255, 255, 255))
	defer image_destroy(&img)

	// Edge pixels should not crash
	testing.expect(t, !is_antialiased(&img, &img, 0, 0))
	testing.expect(t, !is_antialiased(&img, &img, 9, 9))
	testing.expect(t, !is_antialiased(&img, &img, 0, 9))
	testing.expect(t, !is_antialiased(&img, &img, 9, 0))
}

@(test)
port__antialiasing__tests__test_gradient_detection :: proc(t: ^testing.T) {
	testkit.begin(t)
	img := image_make(10, 10)
	defer image_destroy(&img)

	// A simple gradient
	pixels := words(img.data[:])
	for y in 0 ..< 10 {
		for x in 0 ..< 10 {
			gray := u8((x + y) * 12)
			pixels[y * 10 + x] = pack_pixel(gray, gray, gray, 255)
		}
	}

	// A gradient pixel might be detected as AA depending on the pattern.
	// This is mainly a smoke test to ensure the algorithm runs.
	_ = is_antialiased(&img, &img, 5, 5)
}
