#+test
#+private file
package mln_third_party_image_webp

import "core:testing"
import "mln:support/testkit"

@(test)
port__vp8__tests__test_avg2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	for i in 0 ..= 255 {
		for j in 0 ..= 255 {
			testing.expect_value(t, int(average_2(u8(i), u8(j))), (i + j + 1) / 2)
		}
	}
}

@(test)
port__vp8__tests__test_avg3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	for i in 0 ..= 255 {
		for j in 0 ..= 255 {
			for k in 0 ..= 255 {
				if int(average_3(u8(i), u8(j), u8(k))) != (i + 2 * j + k + 2) / 4 {
					testing.expectf(t, false, "%d, %d, %d", i, j, k)
				}
			}
		}
	}
}

@(test)
port__vp8__tests__test_add_residue :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixels := [16]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	block := [16]i32{-1, -2, -3, -4, 250, 249, 248, 250, -10, -18, -192, -17, -3, 15, 18, 9}
	add_residual(pixels[:], 4, 0, 0, &block)
	testing.expect_value(t, pixels, [16]u8{0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 0, 10, 29, 33, 25})
}

// Predicts the block at (1, 1), whose left pixels are 4 to 1, the pixel above
// those 5 and the pixels above the block 6 to 13.
predict :: proc(mode: Subblock_Mode) -> [4][4]u8 {
	ws: [5][9]u8
	for &pixel, x in ws[0] {
		pixel = u8(5 + x)
	}
	for y in 1 ..= 4 {
		ws[y][0] = u8(5 - y)
	}
	predict_subblock(([^]u8)(&ws)[:size_of(ws)], 9, 1, 1, mode)
	block: [4][4]u8
	for &row, y in block {
		copy(row[:], ws[y + 1][1:5])
	}
	return block
}

@(test)
port__vp8__tests__test_predict_bhepred :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, predict(.HE), [4][4]u8{{4, 4, 4, 4}, {3, 3, 3, 3}, {2, 2, 2, 2}, {1, 1, 1, 1}})
}

@(test)
port__vp8__tests__test_predict_brdpred :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, predict(.RD), [4][4]u8{{5, 6, 7, 8}, {4, 5, 6, 7}, {3, 4, 5, 6}, {2, 3, 4, 5}})
}

@(test)
port__vp8__tests__test_predict_bldpred :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, predict(.LD), [4][4]u8{{7, 8, 9, 10}, {8, 9, 10, 11}, {9, 10, 11, 12}, {10, 11, 12, 13}})
}

@(test)
port__vp8__tests__test_predict_bvepred :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, predict(.VE), [4][4]u8{0 ..< 4 = {6, 7, 8, 9}})
}

@(test)
port__vp8_arithmetic_decoder__tests__test_arithmetic_decoder_hello_short :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoder := arithmetic_decoder_make(transmute([]u8)string("hel"))
	expect_hello(t, &decoder)
	testing.expect(t, !decoder.past_end)
}

@(test)
port__vp8_arithmetic_decoder__tests__test_arithmetic_decoder_hello_long :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoder := arithmetic_decoder_make(transmute([]u8)string("hello world"))
	expect_hello(t, &decoder)
	testing.expect_value(t, arithmetic_decoder_read_literal(&decoder, 8), 31)
	testing.expect(t, !decoder.past_end)
}

expect_hello :: proc(t: ^testing.T, decoder: ^Arithmetic_Decoder) {
	testing.expect_value(t, arithmetic_decoder_read_flag(decoder), false)
	testing.expect_value(t, arithmetic_decoder_read_bool(decoder, 10), true)
	testing.expect_value(t, arithmetic_decoder_read_bool(decoder, 250), false)
	testing.expect_value(t, arithmetic_decoder_read_literal(decoder, 1), 1)
	testing.expect_value(t, arithmetic_decoder_read_literal(decoder, 3), 5)
	testing.expect_value(t, arithmetic_decoder_read_literal(decoder, 8), 64)
	testing.expect_value(t, arithmetic_decoder_read_literal(decoder, 8), 185)
}

// A stream may lack one byte at its end, and no more.
@(test)
port__vp8_arithmetic_decoder__reading_past_the_end_is_noted :: proc(t: ^testing.T) {
	testkit.begin(t)
	decoder := arithmetic_decoder_make(nil)
	arithmetic_decoder_read_flag(&decoder)
	testing.expect(t, !decoder.past_end)
	arithmetic_decoder_read_literal(&decoder, 8)
	testing.expect(t, decoder.past_end)
}

@(test)
port__yuv__tests__test_fancy_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	luma := [16]u8{77, 162, 202, 185, 28, 13, 199, 182, 135, 147, 164, 135, 66, 27, 171, 130}
	blue := [4]u8{34, 101, 123, 163}
	red := [4]u8{97, 167, 149, 23}
	frame := Vp8_Frame {
		width       = 4,
		height      = 4,
		luma_stride = 4,
		luma        = luma[:],
		blue        = blue[:],
		red         = red[:],
	}
	pixels: [16]Pixel
	vp8_frame_fill_pixels(frame, pixels[:])

	upsampled_blue := [16]u8{34, 51, 84, 101, 56, 71, 101, 117, 101, 112, 136, 148, 123, 133, 153, 163}
	upsampled_red := [16]u8{97, 115, 150, 167, 110, 115, 126, 131, 136, 117, 78, 59, 149, 118, 55, 23}
	for pixel, i in pixels {
		testing.expect_value(t, pixel, color(luma[i], upsampled_blue[i], upsampled_red[i]))
	}
}

@(test)
port__yuv__tests__test_yuv_conversions :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, color(203, 40, 42), Pixel{80, 255, 40, 255})
}
