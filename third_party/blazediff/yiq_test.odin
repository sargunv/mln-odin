#+test
#+private file
package mln_third_party_blazediff

import "core:testing"
import "mln:support/testkit"

@(test)
port__blazediff_shared__yiq__tests__test_unpack_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixel: u32 = 0xFF804020 // ABGR = 255, 128, 64, 32 -> R=32, G=64, B=128, A=255
	r, g, b, a := unpack_pixel(pixel)
	testing.expect_value(t, r, 0x20)
	testing.expect_value(t, g, 0x40)
	testing.expect_value(t, b, 0x80)
	testing.expect_value(t, a, 0xFF)
}

@(test)
port__blazediff_shared__yiq__tests__test_pack_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixel := pack_pixel(32, 64, 128, 255)
	testing.expect_value(t, pixel, 0xFF804020)
}

@(test)
port__blazediff_shared__yiq__tests__test_identical_pixels_zero_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixel: u32 = 0xFF8080FF // Opaque pixel
	delta := color_delta(pixel, pixel, 0)
	testing.expect_value(t, delta, 0.0)
}

@(test)
port__blazediff_shared__yiq__tests__test_black_white_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	black: u32 = 0xFF000000 // Opaque black
	white: u32 = 0xFFFFFFFF // Opaque white
	delta := color_delta(black, white, 0)
	// Should be close to max delta
	testing.expect(t, abs(delta) > 30000.0)
}

// Tolerance is tight because both sides compute in f64.
PARITY_EPS :: 1e-9

@(test)
port__blazediff_shared__yiq__tests__test_opaque_matches_js_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	// (128,128,128,255) vs (100,100,100,255)
	a := pack_pixel(128, 128, 128, 255)
	b := pack_pixel(100, 100, 100, 255)
	testing.expect(t, abs(color_delta(a, b, 0) - -396.15520792310406) < PARITY_EPS)
}

@(test)
port__blazediff_shared__yiq__tests__test_blended_matches_js_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := pack_pixel(200, 100, 50, 128)
	b := pack_pixel(200, 100, 50, 255)
	// Same pixels, different positions: the checkerboard shifts the result.
	testing.expect(t, abs(color_delta(a, b, 0) - 1153.478327410409) < PARITY_EPS)
	testing.expect(t, abs(color_delta(a, b, 1) - 1708.0302351603877) < PARITY_EPS)
	testing.expect(t, abs(color_delta(a, b, 2) - 1708.0302351603877) < PARITY_EPS)
	testing.expect(t, abs(color_delta(a, b, 3) - -1473.7036513888258) < PARITY_EPS)
}

@(test)
port__blazediff_shared__yiq__tests__test_both_semi_transparent_matches_js_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := pack_pixel(10, 20, 30, 64)
	b := pack_pixel(40, 50, 60, 192)
	testing.expect(t, abs(color_delta(a, b, 7) - -1214.8615274328758) < PARITY_EPS)
}

// Guards the f64 index math: an f32 implementation diverges from
// pixel_index 4_000_000 onward.
@(test)
port__blazediff_shared__yiq__tests__test_large_pixel_index_uses_f64_checkerboard :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := pack_pixel(10, 20, 30, 64)
	b := pack_pixel(40, 50, 60, 192)
	testing.expect(t, abs(color_delta(a, b, 4_000_000) - -1214.8615274328758) < PARITY_EPS)
	testing.expect(t, abs(color_delta(a, b, 4_000_001) - -249.8771422513972) < PARITY_EPS)
}

@(test)
port__blazediff_shared__yiq__tests__test_identical_semi_transparent_is_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := pack_pixel(10, 20, 30, 64)
	testing.expect_value(t, color_delta(p, p, 5), 0.0)
	testing.expect_value(t, brightness_delta(p, p, 5), 0.0)
}

@(test)
port__blazediff_shared__yiq__tests__test_brightness_delta_matches_js_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := pack_pixel(200, 100, 50, 128)
	b := pack_pixel(200, 100, 50, 255)
	testing.expect(t, abs(brightness_delta(a, b, 0) - -37.93336604917647) < PARITY_EPS)
	testing.expect(t, abs(brightness_delta(a, b, 3) - 8.520232133999997) < PARITY_EPS)

	oa := pack_pixel(128, 128, 128, 255)
	ob := pack_pixel(100, 100, 100, 255)
	testing.expect(t, abs(brightness_delta(oa, ob, 0) - 28.000000280000002) < PARITY_EPS)
}

@(test)
port__blazediff_shared__yiq__tests__test_alpha_only_difference_is_detected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Identical RGB, differing alpha: must not be treated as identical.
	a := pack_pixel(100, 150, 200, 128)
	b := pack_pixel(100, 150, 200, 129)
	testing.expect(t, color_delta(a, b, 0) != 0.0)
}

@(test)
port__blazediff_shared__yiq__tests__test_threshold_conversion :: proc(t: ^testing.T) {
	testkit.begin(t)
	threshold := 0.1
	max_delta := threshold_to_max_delta(threshold)
	// 35215 * 0.1 * 0.1 = 352.15
	testing.expect(t, abs(max_delta - 352.15) < 0.1)
}
