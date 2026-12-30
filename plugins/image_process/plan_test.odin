#+test
#+private file
package mln_plugins_image_process

import "core:slice"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

KERNEL_COPY :: f32(0.0)

// The passes' sizes, `{width, height}`, in temp memory.
sizes :: proc(passes: []Pass) -> [][2]u32 {
	list := make([][2]u32, len(passes), context.temp_allocator)
	for pass, i in passes {
		list[i] = {pass.size.width, pass.size.height}
	}
	return list
}

expect_sizes :: proc(t: ^testing.T, passes: []Pass, expected: [][2]u32, loc := #caller_location) {
	actual := sizes(passes)
	testing.expectf(t, slice.equal(actual, expected), "sizes: expected %v, got %v", expected, actual, loc = loc)
}

FRAME :: Size{200, 100}
LOGICAL :: Size{100, 50}

params :: proc() -> Frame_Params {
	return {
		source_size = FRAME,
		dest_size = FRAME,
		logical = {f32(LOGICAL.width), f32(LOGICAL.height)},
		logical_size = LOGICAL,
		high_precision = false,
		zoom = 5.25,
		origin_world = {0.5, 0.5},
		elapsed_s = 0.0,
		unproject = {{1.0, 0.0, 0.0, 0.0}, {0.0, 1.0, 0.0, 0.0}, {0.0, 0.0, 1.0, 0.0}},
	}
}

read_weight :: proc(block: ^Image_Process_UBO, i: int) -> f32 {
	return block.weights[i / 4][i % 4]
}

destroy_passes :: proc(passes: []Pass) {
	support.destroy_all(passes[:], pass_destroy)
	delete(passes, context.allocator)
}

@(test)
plan__tests__pointwise_operations_draw_in_one_pass_at_the_frames_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := [?]Evaluated_Operation {
		Evaluated_Operation_Threshold{cutoff = 0.2},
		Evaluated_Operation_Opacity{value = 0.5},
		Evaluated_Operation_Combine{target = "other", mode = .Max},
	}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{200, 100}})
	block := &passes[0].block
	testing.expect_value(t, block.pass_info, [4]f32{f32(1.0) / f32(200.0), f32(1.0) / f32(100.0), 3.0, 0.0})
	testing.expect_value(t, block.ops[0], [4]f32{OP_THRESHOLD, 0.2, 0.0, 0.0})
	testing.expect_value(t, block.ops[6], [4]f32{OP_COMBINE, 2.0, 0.0, 0.0})
	testing.expect_value(t, passes[0].other, "other")
	testing.expectf(
		t,
		block.kernel_info[0] == KERNEL_COPY,
		"a copy takes no kernel: expected %v, got %v",
		KERNEL_COPY,
		block.kernel_info[0],
	)
}

@(test)
plan__tests__a_blur_runs_both_axes_at_logical_size_and_composites_pointwise_ops_at_dest_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := [?]Evaluated_Operation {
		Evaluated_Operation_Blur{size = 2.0},
		Evaluated_Operation_Threshold{cutoff = 0.5},
	}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	// Along X & Y run at logical (100x50); 1-tap composite applies threshold at full 2x dest (200x100).
	expect_sizes(t, passes, {{100, 50}, {100, 50}, {200, 100}})
	// Along x, from the 2x source's texels: 4 of them a logical pixel's 2.
	testing.expect_value(t, passes[0].block.kernel_info.xy, [2]f32{KERNEL_BLUR, 6.0})
	testing.expect_value(t, passes[0].block.step.xy, [2]f32{f32(1.0) / f32(200.0), 0.0})
	testing.expect_value(t, passes[1].block.kernel_info.xy, [2]f32{KERNEL_BLUR, 3.0})
	testing.expect_value(t, passes[1].block.step.xy, [2]f32{0.0, f32(1.0) / f32(50.0)})
	testing.expect_value(t, passes[1].block.pass_info[2], 0.0)
	testing.expect_value(t, passes[2].block.kernel_info[0], KERNEL_COPY)
	testing.expect_value(t, passes[2].block.pass_info[2], 1.0)
	block := &passes[1].block
	taps: f32
	for tap in 0 ..< 3 {
		taps += read_weight(block, 2 + 2 * tap)
	}
	testkit.expect_abs_diff_eq(t, read_weight(block, 0) + 2.0 * taps, 1.0, epsilon = 1e-5)
}

@(test)
plan__tests__a_scaled_source_blurs_at_source_scale_and_fuses_when_dest_matches :: proc(t: ^testing.T) {
	testkit.begin(t)
	half := Size{50, 25}
	operations := [?]Evaluated_Operation {
		Evaluated_Operation_Blur{size = 6.0},
		Evaluated_Operation_Opacity{value = 0.8},
	}
	to_map := params()
	to_map.source_size = half
	to_map.dest_size = FRAME
	passes := plan(operations[:], &to_map)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{50, 25}, {50, 25}, {200, 100}})
	testing.expect_value(t, passes[2].block.kernel_info[0], KERNEL_COPY)
	testing.expect_value(t, passes[2].block.pass_info[2], 1.0)

	to_same := params()
	to_same.source_size = half
	to_same.dest_size = half
	same_passes := plan(operations[:], &to_same)
	defer destroy_passes(same_passes)
	expect_sizes(t, same_passes, {{50, 25}, {50, 25}})
	testing.expect_value(t, same_passes[1].block.pass_info[2], 1.0)
}

@(test)
plan__tests__a_blur_too_narrow_to_reach_a_neighbor_takes_no_taps :: proc(t: ^testing.T) {
	testkit.begin(t)
	for size in ([2]f32{0.04, 1e-23}) {
		operations := [?]Evaluated_Operation{Evaluated_Operation_Blur{size = size}}
		frame := params()
		passes := plan(operations[:], &frame)
		defer destroy_passes(passes)
		taps := passes[1].block.kernel_info[1]
		testing.expectf(t, taps == 0.0, "only the center at %v: expected 0, got %v", size, taps)
		center := read_weight(&passes[1].block, 0)
		testing.expectf(t, center == 1.0, "full center weight at %v: expected 1, got %v", size, center)
		for &pass in passes {
			finite := true
			for row in pass.block.weights {
				for value in row {
					finite &&= support.is_finite(value)
				}
			}
			testing.expectf(t, finite, "at %v", size)
		}
	}
}

@(test)
plan__tests__a_wide_blur_runs_on_its_input_halved_without_upsampling_blur_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := [?]Evaluated_Operation{Evaluated_Operation_Blur{size = 40.0}}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	// 40 logical pixels are 80 of the 2x source's, then 40, then 20 texels:
	// 60 a side at three deviations. Both blur X and Y run at 50x25, then
	// a 1-tap composite draws to 200x100.
	expect_sizes(t, passes, {{100, 50}, {50, 25}, {50, 25}, {50, 25}, {200, 100}})
	testing.expect_value(t, passes[2].block.kernel_info[1], 30.0)
	testing.expect_value(t, passes[4].block.kernel_info[0], KERNEL_COPY)
}

@(test)
plan__tests__a_wide_sharpen_restores_against_its_pre_blur_input_and_fuses_trailing_pointwise :: proc(t: ^testing.T) {
	testkit.begin(t)
	ops := [?]Evaluated_Operation {
		Evaluated_Operation_Offset{translate = {4.0, 0.0}},
		Evaluated_Operation_Sharpen{size = 40.0, amount = 1.5},
		Evaluated_Operation_Invert{},
	}
	frame := params()
	passes := plan(ops[:], &frame)
	defer destroy_passes(passes)
	// Pass 0: offset -> scratch[0] (200x100)
	// Pass 1..=2: halvings (100x50, 50x25)
	// Pass 3..=4: BlurX, BlurY at (50x25)
	// Pass 5: Restore (sharpen) at (200x100), original = Scratch(0), with Invert fused
	testing.expect_value(t, len(passes), 6)
	testing.expect_value(t, passes[0].block.kernel_info[0], KERNEL_OFFSET)
	testing.expect_value(t, passes[5].original, Original_Input(int(0)))
	testing.expect_value(t, passes[5].block.kernel_info, [4]f32{KERNEL_BLUR, 0.0, 1.0, 1.5})
	testing.expect_value(t, passes[5].block.pass_info[2], 1.0)
	testing.expect_value(t, passes[5].block.ops[0][0], OP_INVERT)
}

@(test)
plan__tests__narrow_high_pass_runs_blur_at_logical_and_restores_against_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := [?]Evaluated_Operation{Evaluated_Operation_High_Pass{size = 3.0}}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	// 2x source -> BlurX & BlurY at 1x logical (100x50), then 1-tap restore at 2x (200x100).
	testing.expect_value(t, len(passes), 3)
	expect_sizes(t, passes, {{100, 50}, {100, 50}, {200, 100}})
	testing.expect_value(t, passes[2].original, Original_Input(Original_Input_Source{}))
	testing.expect_value(t, passes[2].block.kernel_info[2], 2.0)

	logical_source := params()
	logical_source.source_size = LOGICAL
	logical_source.dest_size = LOGICAL
	same := plan(operations[:], &logical_source)
	defer destroy_passes(same)
	testing.expect_value(t, len(same), 2)
	testing.expect_value(t, same[1].original, Original_Input(Original_Input_Source{}))
	testing.expect_value(t, same[1].block.kernel_info[2], 2.0)

	zero_operations := [?]Evaluated_Operation{Evaluated_Operation_High_Pass{size = 0.0}}
	zero := plan(zero_operations[:], &frame)
	defer destroy_passes(zero)
	testing.expect_value(t, len(zero), 1)
	testing.expect_value(t, zero[0].block.ops[0], [4]f32{OP_OPACITY, 0.0, 0.0, 0.0})
}

@(test)
plan__tests__a_second_target_or_second_ramp_starts_a_new_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	first_stops := slice.clone_to_dynamic(
		[]Evaluated_Operation_Ramp_Stop{{0.0, mln_plugin.COLOR_BLACK}, {1.0, mln_plugin.COLOR_WHITE}},
	)
	defer delete(first_stops)
	second_stops := slice.clone_to_dynamic(
		[]Evaluated_Operation_Ramp_Stop{{0.5, mln_plugin.COLOR_BLACK}, {0.2, mln_plugin.COLOR_WHITE}},
	)
	defer delete(second_stops)
	operations := [?]Evaluated_Operation {
		Evaluated_Operation_Combine{target = "a", mode = .Multiply},
		Evaluated_Operation_Combine{target = "a", mode = .Over},
		Evaluated_Operation_Combine{target = "b", mode = .Under},
		Evaluated_Operation_Ramp{stops = first_stops},
		Evaluated_Operation_Ramp{stops = second_stops},
	}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{200, 100}, {200, 100}, {200, 100}})
	testing.expect_value(t, passes[0].other, "a")
	testing.expect_value(t, passes[0].block.pass_info[2], 2.0)
	testing.expect_value(t, passes[1].other, "b")
	testing.expect_value(t, passes[1].block.pass_info[3], 2.0)
	testing.expect_value(t, passes[2].block.pass_info[3], 2.0)
	// Out-of-order second stop is clamped monotonically to the preceding stop.
	testing.expect_value(t, passes[2].block.ramp_at[0][0], 0.5)
	testing.expect_value(t, passes[2].block.ramp_at[0][1], 0.5)
}

@(test)
plan__tests__dilate_erode_convolve_and_offset_encode_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	kernel := slice.clone_to_dynamic([]f32{0.0, -1.0, 0.0, -1.0, 5.0, -1.0, 0.0, -1.0, 0.0})
	defer delete(kernel)
	ops := [?]Evaluated_Operation {
		Evaluated_Operation_Dilate{size = 3.0},
		Evaluated_Operation_Convolve{kernel = kernel},
		Evaluated_Operation_Offset{translate = {6.0, -4.0}},
		Evaluated_Operation_Bands{count = 4.0, width = 0.5},
	}
	frame := params()
	passes := plan(ops[:], &frame)
	defer destroy_passes(passes)
	// Dilate = 2 passes, Convolve = 1 pass, Offset + Bands = 1 pass
	testing.expect_value(t, len(passes), 4)
	testing.expect_value(t, passes[0].block.kernel_info, [4]f32{KERNEL_MORPH, 6.0, 0.0, 0.0})
	testing.expect_value(t, passes[1].block.kernel_info, [4]f32{KERNEL_MORPH, 3.0, 0.0, 0.0})
	testing.expect_value(t, passes[2].block.kernel_info, [4]f32{KERNEL_CONVOLVE, 3.0, 0.0, 0.0})
	testing.expect_value(t, read_weight(&passes[2].block, 4), 5.0)
	testing.expect_value(t, passes[3].block.kernel_info[0], KERNEL_OFFSET)
	testing.expect_value(t, passes[3].block.step, [4]f32{0.0, 0.0, f32(-6.0) / f32(100.0), f32(4.0) / f32(50.0)})
	testing.expect_value(t, passes[3].block.pass_info[2], 1.0)
	testing.expect_value(t, passes[3].block.ops[0], [4]f32{OP_BANDS, 4.0, 0.5, 0.0})
}

@(test)
plan__tests__no_operations_copy_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	operations := [?]Evaluated_Operation{Evaluated_Operation_Blur{size = 0.0}}
	frame := params()
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{200, 100}})
	testing.expect_value(t, passes[0].block.pass_info, [4]f32{f32(1.0) / f32(200.0), 0.01, 0.0, 0.0})
	testing.expect_value(t, passes[0].block.kernel_info, [4]f32{0.0, 0.0, 0.0, 0.0})
	testing.expect_value(t, pass_variant(&passes[0]), Pass_Variant{.Copy, .None})
}

@(test)
plan__tests__pass_variants_match_kernel_and_op_tiers :: proc(t: ^testing.T) {
	testkit.begin(t)
	kernel := [?]f32{0.0, -1.0, 0.0, -1.0, 5.0, -1.0, 0.0, -1.0, 0.0}
	ops := [?]Evaluated_Operation {
		Evaluated_Operation_Blur{size = 2.0},
		Evaluated_Operation_Dilate{size = 2.0},
		Evaluated_Operation_Convolve{kernel = slice.clone_to_dynamic(kernel[:], context.temp_allocator)},
		Evaluated_Operation_Invert{},
		Evaluated_Operation_Offset{translate = {4.0, 0.0}},
		Evaluated_Operation_Noise{size = 12.0, amount = 0.4, speed = 0.0, anchor = Noise_Anchor_Viewport{}},
	}
	frame := params()
	passes := plan(ops[:], &frame)
	defer destroy_passes(passes)
	expected := [?]Pass_Variant {
		{.Blur, .None},
		{.Blur, .None},
		{.Morph, .None},
		{.Morph, .None},
		{.Convolve, .None},
		{.Copy, .Ops},
		{.Copy, .Noise},
	}
	testing.expect_value(t, len(passes), len(expected))
	for &pass, i in passes {
		testing.expect_value(t, pass_variant(&pass), expected[i])
	}
}

@(test)
plan__tests__unproject_plane_round_trips_a_tilted_turned_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Synthetic camera-relative projection mapping normalized world (dx, dy, 0) to clip.
	world_size := 512.0 * support.exp2(f64(14.0))
	s, c_ := support.sin_cos(f64(0.5))
	px_to_clip := [4][4]f64 {
		{0.004 * c_, 0.002 * s, 0.0, 0.0003},
		{-0.004 * s, 0.002 * c_, 0.0, 0.00015},
		{0.0, 0.0, 1.0, 0.0},
		{0.05, -0.08, 0.4, 1.0},
	}
	// Column-major matrix with world_size baked into columns 0 and 1.
	m: [16]f32
	for row in 0 ..< 4 {
		m[row] = f32(px_to_clip[0][row] * world_size)
		m[4 + row] = f32(px_to_clip[1][row] * world_size)
		m[8 + row] = f32(px_to_clip[2][row])
		m[12 + row] = f32(px_to_clip[3][row])
	}
	rows := unproject_plane(&m, world_size)
	clip :: proc(px_to_clip: ^[4][4]f64, px: [2]f64, r: int) -> f64 {
		return px_to_clip[0][r] * px[0] + px_to_clip[1][r] * px[1] + px_to_clip[3][r]
	}
	for px in ([3][2]f64{{0.0, 0.0}, {120.0, -40.0}, {-250.0, 180.0}}) {
		ndc := [3]f64 {
			clip(&px_to_clip, px, 0) / clip(&px_to_clip, px, 3),
			clip(&px_to_clip, px, 1) / clip(&px_to_clip, px, 3),
			1.0,
		}
		h: [3]f64
		for &sum, r in h {
			for k in 0 ..< 3 {
				sum += f64(rows[r][k]) * ndc[k]
			}
		}
		testkit.expect_abs_diff_eq(t, h[0] / h[2], px[0], epsilon = 1e-2)
		testkit.expect_abs_diff_eq(t, h[1] / h[2], px[1], epsilon = 1e-2)
	}
}

// A camera matrix that only scales: `x` and `y` of the world, `w` of the clip
// space.
scaling :: proc(x, y, w: f32) -> (m: [16]f32) {
	m[0] = x
	m[5] = y
	m[10] = 1.0
	m[15] = w
	return m
}

// The powers of two make every step exact.
@(test)
port__plan__a_plane_with_no_inverse_unprojects_to_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The determinant is 2^-61, less than 1e-18.
	singular := scaling(1.0 / (1 << 30), 1.0 / (1 << 31), 1.0)
	testing.expect_value(t, unproject_plane(&singular, 1.0), [3][4]f32{})
	// It is 2^-59, more than 1e-18.
	regular := scaling(1.0 / (1 << 29), 1.0 / (1 << 30), 1.0)
	testing.expect_value(
		t,
		unproject_plane(&regular, 1.0),
		[3][4]f32{{1 << 29, 0, 0, 0}, {0, 1 << 30, 0, 0}, {0, 0, 1, 0}},
	)
	// The inverse's last element is 2^-66 before the determinant divides it: too
	// little to divide by, so the determinant does.
	small := scaling(1.0 / (1 << 33), 1.0 / (1 << 33), 1 << 16)
	testing.expect_value(
		t,
		unproject_plane(&small, 1.0),
		[3][4]f32{{1 << 33, 0, 0, 0}, {0, 1 << 33, 0, 0}, {0, 0, f32(1.0) / (1 << 16), 0}},
	)
	testing.expect_value(t, unproject_plane(&regular, 0.0), [3][4]f32{})
}

// `3 * (sigma * 40 / 100)` is 62 and a bit for the first float past 62 / 1.2,
// and would be 62 with the factors taken in another order.
@(test)
port__plan__a_blur_halves_its_input_from_the_first_size_past_its_taps :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame := params()
	frame.source_size = {40, 20}
	frame.dest_size = {40, 20}
	fits := [?]Evaluated_Operation{Evaluated_Operation_Blur{size = f32(0h424e_aaaa)}}
	passes := plan(fits[:], &frame)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{40, 20}, {40, 20}})
	testing.expect_value(t, passes[0].block.kernel_info[1], 31.0)
	exceeds := [?]Evaluated_Operation{Evaluated_Operation_Blur{size = f32(0h424e_aaab)}}
	halved := plan(exceeds[:], &frame)
	defer destroy_passes(halved)
	expect_sizes(t, halved, {{20, 10}, {20, 10}, {20, 10}, {40, 20}})
	testing.expect_value(t, halved[1].block.kernel_info[1], 16.0)
}

@(test)
port__plan__a_ramp_without_stops_and_a_frame_without_pixels_make_a_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame := params()
	frame.source_size = {0, 0}
	frame.dest_size = {0, 0}
	operations := [?]Evaluated_Operation{Evaluated_Operation_Ramp{}}
	passes := plan(operations[:], &frame)
	defer destroy_passes(passes)
	expect_sizes(t, passes, {{0, 0}})
	testing.expect_value(t, passes[0].block.pass_info, [4]f32{1.0, 1.0, 0.0, 0.0})
	testing.expect_value(t, passes[0].block.view_info, [4]f32{50.0, 25.0, 1.0 / 512.0, 0.0})
}

@(test)
port__plan__a_cloned_operation_outlives_its_original :: proc(t: ^testing.T) {
	testkit.begin(t)
	convolve: Evaluated_Operation = Evaluated_Operation_Convolve {
		kernel = slice.clone_to_dynamic([]f32{1.0, 2.0}),
	}
	convolve_clone := evaluated_operation_clone(&convolve)
	defer evaluated_operation_destroy(&convolve_clone)
	evaluated_operation_destroy(&convolve)
	testing.expect(t, slice.equal(convolve_clone.(Evaluated_Operation_Convolve).kernel[:], []f32{1.0, 2.0}))

	combine: Evaluated_Operation = Evaluated_Operation_Combine {
		target = strings.clone("mask"),
		mode   = .Under,
	}
	combine_clone := evaluated_operation_clone(&combine)
	defer evaluated_operation_destroy(&combine_clone)
	evaluated_operation_destroy(&combine)
	testing.expect_value(
		t,
		combine_clone.(Evaluated_Operation_Combine),
		Evaluated_Operation_Combine{target = "mask", mode = .Under},
	)

	stops := [?]Evaluated_Operation_Ramp_Stop{{0.0, mln_plugin.COLOR_BLACK}, {1.0, mln_plugin.COLOR_WHITE}}
	ramp: Evaluated_Operation = Evaluated_Operation_Ramp {
		stops = slice.clone_to_dynamic(stops[:]),
	}
	ramp_clone := evaluated_operation_clone(&ramp)
	defer evaluated_operation_destroy(&ramp_clone)
	evaluated_operation_destroy(&ramp)
	testing.expect(t, slice.equal(ramp_clone.(Evaluated_Operation_Ramp).stops[:], stops[:]))
}
