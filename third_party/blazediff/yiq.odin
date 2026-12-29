package mln_third_party_blazediff

import "mln:support"

// YIQ color space calculations.
//
// Reference: "Measuring perceived color difference using YIQ NTSC
// transmission color space", Kotsarenko & Ramos (2009).

YIQ_Y :: [3]f64{0.29889531, 0.58662247, 0.11448223}
YIQ_I :: [3]f64{0.59597799, -0.2741761, -0.32180189}
YIQ_Q :: [3]f64{0.21147017, -0.52261711, 0.31114694}
YIQ_WEIGHTS :: [3]f64{0.5053, 0.299, 0.1957}
MAX_YIQ_DELTA :: f64(35215.0)
MAX_YIQ_DELTA_F32 :: f32(35215.0)

@(private = "file")
PHI :: f64(1.618033988749895)
@(private = "file")
PHI2 :: f64(2.618033988749895)

// Red component of the procedural checkerboard background.
//
// The general form is `48 + 159 * (k & 1)` where `k` is the *byte* offset of
// the pixel. Since `k = pixel_index * 4` is always even, `k & 1` is always 0
// and this term is constant.
@(private = "file")
CHECKER_RB :: f64(48.0)

// The channels of a native-endian RGBA pixel.
unpack_pixel :: #force_inline proc "contextless" (pixel: u32) -> (r, g, b, a: u8) {
	return u8(pixel & 0xFF), u8((pixel >> 8) & 0xFF), u8((pixel >> 16) & 0xFF), u8((pixel >> 24) & 0xFF)
}

// The native-endian RGBA pixel of the channels.
pack_pixel :: #force_inline proc "contextless" (r, g, b, a: u8) -> u32 {
	return u32(r) | (u32(g) << 8) | (u32(b) << 16) | (u32(a) << 24)
}

// Per-channel deltas after alpha handling: the shared core of `color_delta`
// and `brightness_delta`. `ok` is false when the two pixels are
// byte-identical (including alpha).
//
// Semi-transparent pixels are blended against the procedural golden-ratio
// checkerboard. `pixel_index` is the **pixel** index; the checkerboard terms
// are driven by the byte offset `k = pixel_index * 4`.
//
// The index term is computed in `f64` deliberately: `f32` carries only a
// 24-bit mantissa, while `k / PHI` exceeds that from pixel_index 4_000_000
// onward (a 2000x2000 image).
@(private = "file")
channel_deltas :: #force_inline proc "contextless" (
	pixel_a, pixel_b: u32,
	pixel_index: int,
) -> (
	dr, dg, db: f64,
	ok: bool,
) {
	r1, g1, b1, a1 := unpack_pixel(pixel_a)
	r2, g2, b2, a2 := unpack_pixel(pixel_b)

	dr = f64(r1) - f64(r2)
	dg = f64(g1) - f64(g2)
	db = f64(b1) - f64(b2)
	da := f64(a1) - f64(a2)

	if dr == 0.0 && dg == 0.0 && db == 0.0 && da == 0.0 {
		return 0, 0, 0, false
	}

	if a1 == 255 && a2 == 255 {
		return dr, dg, db, true
	}

	k := f64(pixel_index) * 4.0
	// Truncation toward zero; only the low bit is consumed.
	gb := 48.0 + 159.0 * f64(support.saturating_cast(u64, k / PHI) & 1)
	bb := 48.0 + 159.0 * f64(support.saturating_cast(u64, k / PHI2) & 1)

	return (f64(r1) * f64(a1) - f64(r2) * f64(a2) - CHECKER_RB * da) / 255.0,
		(f64(g1) * f64(a1) - f64(g2) * f64(a2) - gb * da) / 255.0,
		(f64(b1) * f64(a1) - f64(b2) * f64(a2) - bb * da) / 255.0,
		true
}

// Perceptual YIQ delta between two pixels: the canonical scalar kernel,
// computed in `f64`. The sign encodes the direction of change: negative
// lightens, positive darkens.
color_delta :: proc "contextless" (pixel_a, pixel_b: u32, pixel_index: int) -> f64 {
	dr, dg, db, ok := channel_deltas(pixel_a, pixel_b, pixel_index)
	if !ok {
		return 0.0
	}

	y := dr * YIQ_Y[0] + dg * YIQ_Y[1] + db * YIQ_Y[2]
	i := dr * YIQ_I[0] + dg * YIQ_I[1] + db * YIQ_I[2]
	q := dr * YIQ_Q[0] + dg * YIQ_Q[1] + db * YIQ_Q[2]

	delta := YIQ_WEIGHTS[0] * y * y + YIQ_WEIGHTS[1] * i * i + YIQ_WEIGHTS[2] * q * q

	return -delta if y > 0.0 else delta
}

// Y-only (luminance) delta, used by anti-aliasing detection. When called on
// a centre/neighbour pair, `pixel_index` must be the **centre** pixel's
// index.
brightness_delta :: proc "contextless" (pixel_a, pixel_b: u32, pixel_index: int) -> f64 {
	dr, dg, db, ok := channel_deltas(pixel_a, pixel_b, pixel_index)
	if !ok {
		return 0.0
	}
	return dr * YIQ_Y[0] + dg * YIQ_Y[1] + db * YIQ_Y[2]
}

// The squared YIQ distance `threshold` (0 to 1) stands for.
threshold_to_max_delta :: proc "contextless" (threshold: f64) -> f64 {
	return MAX_YIQ_DELTA * threshold * threshold
}

// `threshold_to_max_delta` in `f32`, as the diff kernels compare.
threshold_to_max_delta_f32 :: proc "contextless" (threshold: f64) -> f32 {
	return MAX_YIQ_DELTA_F32 * f32(threshold * threshold)
}
