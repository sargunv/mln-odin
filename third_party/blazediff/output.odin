package mln_third_party_blazediff

import "base:intrinsics"
import "mln:support"

@(private)
YIQ_Y_F32 :: [3]f32{0.29889531, 0.58662247, 0.11448223}

// Fills `start_x..end_x` × `start_y..end_y` of `output` with the gray of
// `source`'s pixels, faded toward white by `alpha`.
//
// Each row's 4-pixel chunks take the fused arithmetic of `gray_4_lane`, the
// remainder `gray_pixel`'s.
@(private)
fill_gray_rect :: proc(source: []u32, width: u32, output: []u32, alpha: f64, start_x, start_y, end_x, end_y: u32) {
	alpha_scaled := f32(alpha / 255.0)
	row_width := int(end_x - start_x)
	for y in start_y ..< end_y {
		row_start := int(y) * int(width) + int(start_x)
		chunks_end := row_start + row_width / 4 * 4
		for i in row_start ..< chunks_end {
			output[i] = gray_4_lane(source[i], alpha_scaled)
		}
		for i in chunks_end ..< row_start + row_width {
			output[i] = gray_pixel(source[i], alpha_scaled)
		}
	}
}

// The gray of a pixel in a 4-pixel chunk, with fused multiply-adds. The result
// truncates to an integer.
@(private)
gray_4_lane :: #force_inline proc "contextless" (pixel: u32, alpha_scaled: f32) -> u32 {
	r := f32(pixel & 0xFF)
	g := f32((pixel >> 8) & 0xFF)
	b := f32((pixel >> 16) & 0xFF)
	a := f32(pixel >> 24)

	luminance := intrinsics.fused_mul_add(b, YIQ_Y_F32[2], intrinsics.fused_mul_add(g, YIQ_Y_F32[1], r * YIQ_Y_F32[0]))
	gray_f := intrinsics.fused_mul_add(luminance - 255.0, alpha_scaled * a, 255.0)
	return pack_gray(support.saturating_cast(u8, min(max(gray_f, 0.0), 255.0)))
}

// `gray_4_lane` with every operation rounded: the gray of the pixels after a
// row's last chunk of 4, and of the chunks that take the scalar kernel.
@(private)
gray_pixel :: #force_inline proc "contextless" (pixel: u32, alpha_scaled: f32) -> u32 {
	r := f32(pixel & 0xFF)
	g := f32((pixel >> 8) & 0xFF)
	b := f32((pixel >> 16) & 0xFF)
	a := f32((pixel >> 24) & 0xFF)

	luminance := r * YIQ_Y_F32[0] + g * YIQ_Y_F32[1] + b * YIQ_Y_F32[2]
	gray := 255.0 + (luminance - 255.0) * alpha_scaled * a
	return pack_gray(support.saturating_cast(u8, clamp(gray, 0.0, 255.0)))
}

@(private = "file")
pack_gray :: #force_inline proc "contextless" (gray: u8) -> u32 {
	return u32(gray) | (u32(gray) << 8) | (u32(gray) << 16) | 0xFF000000
}
