// The image comparison of the render tests and of the tests that compare
// renders: how many pixels differ, by pixelmatch's YIQ distance and
// antialiasing detection.
package mln_tools_image_diff

import "base:intrinsics"

import blazediff "mln:third_party/blazediff"

// How many pixels of `a` and `b`, `width * height` RGBA pixels each, differ by
// more than `threshold` (the YIQ distance, from 0 to 1), leaving out the ones
// that look like antialiasing. The differences are drawn into `diff`, if given
// (nil: none), over a faded copy of `a`.
//
// The buffers hold premultiplied pixels, which compare as composited over
// white: a transparent pixel matches a white one.
//
// Fails with `Invalid_Data_Size` when a buffer doesn't hold `width * height *
// 4` bytes.
@(require_results)
differing_pixels :: proc(
	a, b: []u8,
	width, height: u32,
	threshold: f64,
	diff: []u8 = nil,
) -> (
	count: u64,
	err: blazediff.Diff_Error,
) {
	expected := int(width) * int(height) * 4
	if diff != nil && len(diff) != expected {
		return 0, blazediff.Diff_Error_Invalid_Data_Size{expected = expected, actual = len(diff)}
	}
	image_a := blazediff.Image {
		data   = over_white(a),
		width  = width,
		height = height,
	}
	defer blazediff.image_destroy(&image_a)
	image_b := blazediff.Image {
		data   = over_white(b),
		width  = width,
		height = height,
	}
	defer blazediff.image_destroy(&image_b)
	output: blazediff.Image
	output_ptr: ^blazediff.Image
	if diff != nil {
		output = blazediff.image_make(width, height)
		output_ptr = &output
	}
	defer blazediff.image_destroy(&output)
	options := blazediff.DIFF_OPTIONS_DEFAULT
	options.threshold = threshold
	result := blazediff.diff(&image_a, &image_b, output_ptr, &options) or_return
	if diff != nil {
		copy(diff, output.data[:])
	}
	// Both images have `width` × `height` pixels, so they compare.
	n, _ := blazediff.diff_result_count(result)
	return u64(n), nil
}

// The premultiplied `image` composited over opaque white:
// `c + 255 * (1 - a)` per channel, at most 255 (for a color brighter than
// its alpha). A trailing partial pixel is left out.
@(private = "file")
over_white :: proc(image: []u8) -> [dynamic]u8 {
	pixels := len(image) / 4
	out := make([dynamic]u8, pixels * 4)
	for i in 0 ..< pixels {
		r, g, b, a := image[i * 4], image[i * 4 + 1], image[i * 4 + 2], image[i * 4 + 3]
		out[i * 4] = intrinsics.saturating_add(r, 255 - a)
		out[i * 4 + 1] = intrinsics.saturating_add(g, 255 - a)
		out[i * 4 + 2] = intrinsics.saturating_add(b, 255 - a)
		out[i * 4 + 3] = 255
	}
	return out
}
