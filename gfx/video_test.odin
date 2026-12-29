#+test
#+private file
package mln_gfx

import "core:encoding/endian"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
video__tests__auxiliary_planes_require_fallback_but_missing_color_planes_are_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of `validate_dma_buf` for an NV12 frame.
	nv12 :: proc(modifier: u64, count: int) -> Gpu_Error {
		fourcc, _ := endian.get_u32([]u8{'N', 'V', '1', '2'}, .Little)
		_, _, err := validate_dma_buf(fourcc, modifier, {5, 3}, count)
		return err
	}
	gen12_mc_ccs: u64 = 0x0100_0000_0000_0007
	{
		_, is_unsupported := nv12(gen12_mc_ccs, 4).(Gpu_Error_Unsupported)
		testing.expect(t, is_unsupported)
	}
	{
		_, is_invalid := nv12(gen12_mc_ccs, 1).(Gpu_Error_Invalid)
		testing.expect(t, is_invalid)
	}
	{
		_, is_invalid := nv12(0, 4).(Gpu_Error_Invalid)
		testing.expect(t, is_invalid)
	}
}

rgb :: proc(color: Yuv_Color, yuv: [3]u8) -> [3]f32 {
	y, u, v := yuv[0], yuv[1], yuv[2]
	sample := [4]f32{f32(y) / 255.0, f32(u) / 255.0, f32(v) / 255.0, 1.0}
	rows := yuv_color_to_rgb_rows(color)
	result: [3]f32
	for row, i in rows {
		sum: f32 = 0
		for w, j in row {
			sum += w * sample[j]
		}
		result[i] = sum
	}
	return result
}

assert_near :: proc(t: ^testing.T, actual: [3]f32, expected: [3]f32, loc := #caller_location) {
	debug :: proc(b: ^strings.Builder, values: [3]f32) {
		strings.write_byte(b, '[')
		for value, i in values {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_f32(b, value)
		}
		strings.write_byte(b, ']')
	}
	for a, i in actual {
		e := expected[i]
		if !(abs(a - e) < 0.01) {
			b := strings.builder_make(context.temp_allocator)
			debug(&b, actual)
			strings.write_string(&b, " isn't near ")
			debug(&b, expected)
			testing.fail_now(t, strings.to_string(b), loc)
		}
	}
}

@(test)
video__tests__limited_range_black_and_white_are_the_range_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	color := YUV_COLOR_DEFAULT
	assert_near(t, rgb(color, {16, 128, 128}), {0.0, 0.0, 0.0})
	assert_near(t, rgb(color, {235, 128, 128}), {1.0, 1.0, 1.0})
}

@(test)
video__tests__full_range_bt601_red_comes_back_red :: proc(t: ^testing.T) {
	testkit.begin(t)
	// JPEG's full-range BT.601 encoding of pure red.
	color := Yuv_Color {
		matrix_ = .Bt601,
		range   = .Full,
	}
	assert_near(t, rgb(color, {76, 85, 255}), {1.0, 0.0, 0.0})
}

@(test)
video__tests__limited_range_bt709_green_comes_back_green :: proc(t: ^testing.T) {
	testkit.begin(t)
	// BT.709's limited-range encoding of pure green.
	assert_near(t, rgb(YUV_COLOR_DEFAULT, {173, 42, 26}), {0.0, 1.0, 0.0})
}
