package mln_third_party_blazediff

import "base:intrinsics"
import "core:c/libc"
import "core:math"
import "core:slice"
import "mln:support"

// Block-based image diff, walked one block row at a time.
//
// Cold pass: a row-order scan of the band flags blocks with a pixel over
// the threshold. Hot pass: YIQ perceptual delta with anti-aliasing detection
// on flagged blocks only. The other blocks get the gray background.
//
// The verdicts are those of blazediff's NEON kernels to the last bit, on every
// target. Those take 4 pixels at a time, a chunk, and evaluate the YIQ delta of
// an opaque chunk with fused multiply-adds; a row's remainder pixels, and the
// chunks with a semi-transparent pixel, take the scalar kernel, which rounds
// after every operation. Chunks start at multiples of 4 from each block's left
// edge.

@(private = "file")
YIQ_I_F32 :: [3]f32{0.59597799, -0.2741761, -0.32180189}
@(private = "file")
YIQ_Q_F32 :: [3]f32{0.21147017, -0.52261711, 0.31114694}
@(private = "file")
YIQ_WEIGHTS_F32 :: [3]f32{0.5053, 0.299, 0.1957}

@(private)
calculate_block_size :: proc "contextless" (width, height: u32) -> u32 {
	area := f64(width) * f64(height)
	scale := math.sqrt(area) / 100.0
	raw_size := 16.0 * math.sqrt(scale)
	log2_val := libc.log2(raw_size)
	return clamp(u32(1) << support.saturating_cast(u32, support.round(log2_val)), 8, 128)
}

// Largest eigenvalue of the YIQ metric's quadratic form, rounded up so the
// derived bound can only ever shrink the reject window.
@(private = "file")
YIQ_LAMBDA_MAX :: f64(0.2560782)

// Squared channel distance below which a pixel is provably under
// `max_delta`. The bound is exact in real arithmetic; the kernels evaluate
// the metric in f32, so it is shaved by 1e-5 relative.
@(private)
reject_bound :: #force_inline proc "contextless" (max_delta: f32) -> u32 {
	return support.saturating_cast(u32, f64(max_delta) / YIQ_LAMBDA_MAX * (1.0 - 1e-5))
}

// Whether every pixel of both chunks is fully opaque.
@(private = "file")
all_opaque_4 :: #force_inline proc "contextless" (a32, b32: []u32, at: int) -> bool {
	for lane in 0 ..< 4 {
		if !all_opaque_pair(a32[at + lane], b32[at + lane]) {
			return false
		}
	}
	return true
}

// The integer reject. The YIQ metric is a positive-definite quadratic form, so
// delta <= LAMBDA_MAX * (dr^2 + dg^2 + db^2). A chunk whose every lane is within
// `reject` is provably below threshold. Both chunks must be fully opaque.
@(private = "file")
within_reject_4 :: #force_inline proc "contextless" (a32, b32: []u32, at: int, reject: u32) -> bool {
	for lane in 0 ..< 4 {
		pa, pb := a32[at + lane], b32[at + lane]
		sum: u32
		for shift in ([3]u32{0, 8, 16}) {
			ca, cb := (pa >> shift) & 0xFF, (pb >> shift) & 0xFF
			d := ca - cb if ca > cb else cb - ca
			sum += d * d
		}
		if sum > reject {
			return false
		}
	}
	return true
}

// The signed YIQ delta of two fully opaque pixels in a chunk, with fused
// multiply-adds.
@(private = "file")
yiq_delta_lane_opaque_signed :: #force_inline proc "contextless" (pixel_a, pixel_b: u32) -> f32 {
	dr := f32(pixel_a & 0xFF) - f32(pixel_b & 0xFF)
	dg := f32((pixel_a >> 8) & 0xFF) - f32((pixel_b >> 8) & 0xFF)
	db := f32((pixel_a >> 16) & 0xFF) - f32((pixel_b >> 16) & 0xFF)

	vy := intrinsics.fused_mul_add(db, YIQ_Y_F32[2], intrinsics.fused_mul_add(dg, YIQ_Y_F32[1], dr * YIQ_Y_F32[0]))
	vi := intrinsics.fused_mul_add(db, YIQ_I_F32[2], intrinsics.fused_mul_add(dg, YIQ_I_F32[1], dr * YIQ_I_F32[0]))
	vq := intrinsics.fused_mul_add(db, YIQ_Q_F32[2], intrinsics.fused_mul_add(dg, YIQ_Q_F32[1], dr * YIQ_Q_F32[0]))

	vy2 := vy * vy
	vi2 := vi * vi
	vq2 := vq * vq

	delta := intrinsics.fused_mul_add(
		vq2,
		YIQ_WEIGHTS_F32[2],
		intrinsics.fused_mul_add(vi2, YIQ_WEIGHTS_F32[1], vy2 * YIQ_WEIGHTS_F32[0]),
	)
	return -delta if vy > 0 else delta
}

// Whether a 4-pixel chunk known to differ holds a pixel over the threshold.
@(private = "file")
chunk_exceeds :: proc "contextless" (a32, b32: []u32, chunk_start: int, max_delta: f32) -> bool {
	if all_opaque_4(a32, b32, chunk_start) {
		if within_reject_4(a32, b32, chunk_start, reject_bound(max_delta)) {
			return false
		}
		for lane in 0 ..< 4 {
			idx := chunk_start + lane
			if abs(yiq_delta_lane_opaque_signed(a32[idx], b32[idx])) > max_delta {
				return true
			}
		}
		return false
	}
	// A lane is semi-transparent: the checkerboard background depends on
	// pixel position, so fall back to the exact scalar kernel for this chunk.
	for lane in 0 ..< 4 {
		idx := chunk_start + lane
		pa := a32[idx]
		pb := b32[idx]
		if pa != pb && abs(color_delta_scalar(pa, pb, idx)) > f64(max_delta) {
			return true
		}
	}
	return false
}

// Cold pass: the column of the first chunk (or remainder pixel) over the
// threshold in `start_x..end_x` of rows `start_y..end_y`, scanning rows in
// order.
@(private = "file")
first_perceptual_diff :: proc "contextless" (
	a32, b32: []u32,
	width, start_x, start_y, end_x, end_y: u32,
	max_delta: f32,
) -> (
	x: u32,
	found: bool,
) {
	row_width := int(end_x - start_x)

	for y in start_y ..< end_y {
		row_start := int(y) * int(width) + int(start_x)
		offset := 0

		for ; offset + 4 <= row_width; offset += 4 {
			at := row_start + offset
			differs :=
				a32[at] != b32[at] ||
				a32[at + 1] != b32[at + 1] ||
				a32[at + 2] != b32[at + 2] ||
				a32[at + 3] != b32[at + 3]
			if differs && chunk_exceeds(a32, b32, at, max_delta) {
				return start_x + u32(offset), true
			}
		}

		// Scalar remainder
		for i in offset ..< row_width {
			idx := row_start + i
			pa := a32[idx]
			pb := b32[idx]
			if pa != pb && abs(color_delta_scalar(pa, pb, idx)) > f64(max_delta) {
				return start_x + u32(i), true
			}
		}
	}
	return 0, false
}

// Opaque-only YIQ delta in f32: the scalar twin of the vector kernels, which
// rounds after every operation where they fuse.
@(private = "file")
color_delta_opaque_f32 :: #force_inline proc "contextless" (pixel_a, pixel_b: u32) -> f32 {
	dr := f32(pixel_a & 0xFF) - f32(pixel_b & 0xFF)
	dg := f32((pixel_a >> 8) & 0xFF) - f32((pixel_b >> 8) & 0xFF)
	db := f32((pixel_a >> 16) & 0xFF) - f32((pixel_b >> 16) & 0xFF)

	y := dr * YIQ_Y_F32[0] + dg * YIQ_Y_F32[1] + db * YIQ_Y_F32[2]
	i := dr * YIQ_I_F32[0] + dg * YIQ_I_F32[1] + db * YIQ_I_F32[2]
	q := dr * YIQ_Q_F32[0] + dg * YIQ_Q_F32[1] + db * YIQ_Q_F32[2]

	delta := YIQ_WEIGHTS_F32[0] * y * y + YIQ_WEIGHTS_F32[1] * i * i + YIQ_WEIGHTS_F32[2] * q * q

	return -delta if y > 0.0 else delta
}

// Scalar YIQ delta for the diff hot loops, returned as f64: opaque pixels
// in f32 widened (exactly), semi-transparent ones through the canonical f64
// kernel.
@(private)
color_delta_scalar :: #force_inline proc "contextless" (pixel_a, pixel_b: u32, pixel_index: int) -> f64 {
	if pixel_a == pixel_b {
		return 0.0
	}
	if all_opaque_pair(pixel_a, pixel_b) {
		return f64(color_delta_opaque_f32(pixel_a, pixel_b))
	}
	return color_delta(pixel_a, pixel_b, pixel_index)
}

// True when both pixels are fully opaque, i.e. neither needs background
// blending. `a & b` has 0xFF in the alpha byte only when both do.
@(private = "file")
all_opaque_pair :: #force_inline proc "contextless" (pixel_a, pixel_b: u32) -> bool {
	return ((pixel_a & pixel_b) >> 24) == 0xFF
}

// The options of a hot block that don't change from block to block.
@(private = "file")
Hot :: struct {
	max_delta:       f32,
	include_aa:      bool,
	draw_background: bool,
	diff_color:      u32,
	diff_color_alt:  u32,
	aa_color:        u32,
	alpha_f32:       f32,
	image1:          Px,
	image2:          Px,
}

// The diff count of a flagged block, drawing its pixels into `out32` (nil: no
// output).
@(private = "file")
process_hot_block :: proc(
	a32, b32: []u32,
	out32: []u32,
	width, start_x, start_y, end_x, end_y: u32,
	hot: ^Hot,
) -> u32 {
	diff_count: u32 = 0
	inv_255 := f32(1.0) / f32(255.0)
	reject_limit := reject_bound(hot.max_delta)
	alpha_scaled := hot.alpha_f32 * inv_255
	draw := hot.draw_background && out32 != nil

	for y in start_y ..< end_y {
		row_offset := int(y) * int(width)
		base_offset := row_offset + int(start_x)
		row_width := int(end_x - start_x)
		offset := 0

		for ; offset + 4 <= row_width; offset += 4 {
			at := base_offset + offset
			identical :=
				a32[at] == b32[at] &&
				a32[at + 1] == b32[at + 1] &&
				a32[at + 2] == b32[at + 2] &&
				a32[at + 3] == b32[at + 3]
			if identical {
				// All 4 pixels identical - draw gray if needed
				if draw {
					gray_4(a32, out32, at, alpha_scaled)
				}
				continue
			}
			// At least one pixel differs - compute deltas
			opaque := all_opaque_4(a32, b32, at)
			if opaque && within_reject_4(a32, b32, at, reject_limit) {
				// Provably under the threshold.
				if draw {
					gray_4(a32, out32, at, alpha_scaled)
				}
				continue
			}

			delta_arr: [4]f32
			exceeds_arr: [4]bool
			if opaque {
				any_exceeds := false
				for lane in 0 ..< 4 {
					delta_arr[lane] = yiq_delta_lane_opaque_signed(a32[at + lane], b32[at + lane])
					exceeds_arr[lane] = abs(delta_arr[lane]) > hot.max_delta
					any_exceeds ||= exceeds_arr[lane]
				}
				if !any_exceeds {
					// No lane crosses the threshold: every pixel renders as
					// background, as in the all-identical branch.
					if draw {
						gray_4(a32, out32, at, alpha_scaled)
					}
					continue
				}
			} else {
				// A lane is semi-transparent: the checkerboard background
				// depends on pixel position, so fall back to the exact
				// scalar kernel for this chunk.
				for lane in 0 ..< 4 {
					idx := at + lane
					d := color_delta_scalar(a32[idx], b32[idx], idx)
					delta_arr[lane] = f32(d)
					exceeds_arr[lane] = abs(d) > f64(hot.max_delta)
				}
			}

			for lane in 0 ..< 4 {
				pixel_index := at + lane
				pa := a32[pixel_index]
				pb := b32[pixel_index]

				if pa != pb && exceeds_arr[lane] {
					diff_count += process_diff_pixel(
						pixel_index,
						delta_arr[lane],
						start_x + u32(offset + lane),
						y,
						out32,
						hot,
					)
				} else if draw {
					out32[pixel_index] = gray_pixel(pa, alpha_scaled)
				}
			}
		}

		// Scalar remainder
		for i in offset ..< row_width {
			pixel_index := base_offset + i
			pa := a32[pixel_index]
			pb := b32[pixel_index]

			if pa == pb {
				if draw {
					out32[pixel_index] = gray_pixel(pa, alpha_scaled)
				}
			} else {
				delta := color_delta_scalar(pa, pb, pixel_index)
				if abs(delta) > f64(hot.max_delta) {
					diff_count += process_diff_pixel(pixel_index, f32(delta), start_x + u32(i), y, out32, hot)
				} else if draw {
					out32[pixel_index] = gray_pixel(pa, alpha_scaled)
				}
			}
		}
	}

	return diff_count
}

// Draws the grays of the chunk at `at`.
@(private = "file")
gray_4 :: #force_inline proc "contextless" (a32, out32: []u32, at: int, alpha_scaled: f32) {
	for lane in 0 ..< 4 {
		out32[at + lane] = gray_4_lane(a32[at + lane], alpha_scaled)
	}
}

// One differing pixel: 1 when it counts, 0 when it looks like
// anti-aliasing. Draws it into `out32` unless that is nil.
@(private = "file")
process_diff_pixel :: proc "contextless" (pixel_index: int, delta: f32, x, y: u32, out32: []u32, hot: ^Hot) -> u32 {
	if !hot.include_aa &&
	   (is_antialiased_px(hot.image1, hot.image2, x, y) || is_antialiased_px(hot.image2, hot.image1, x, y)) {
		if out32 != nil {
			out32[pixel_index] = hot.aa_color
		}
		return 0
	}
	if out32 != nil {
		out32[pixel_index] = hot.diff_color_alt if delta < 0.0 else hot.diff_color
	}
	return 1
}

// Compares two RGBA images pixel by pixel, drawing the differences into
// `output` (nil: none) over a faded copy of `image1`.
//
// Images of different sizes return `Diff_Result_Dimension_Mismatch`. Errors
// are reserved for invalid buffers.
diff :: proc(
	image1, image2: ^Image,
	output: ^Image,
	options: ^Diff_Options,
) -> (
	result: Diff_Result,
	err: Diff_Error,
) {
	return diff_with(image1, image2, output, options, true)
}

// `diff` that, with `fill_identical` false, leaves `output`
// unwritten when nothing differs.
diff_with :: proc(
	image1, image2: ^Image,
	output: ^Image,
	options: ^Diff_Options,
	fill_identical: bool,
) -> (
	result: Diff_Result,
	err: Diff_Error,
) {
	check_data_size(image1) or_return
	check_data_size(image2) or_return
	if image1.width != image2.width || image1.height != image2.height {
		return Diff_Result_Dimension_Mismatch {
				a = {width = image1.width, height = image1.height},
				b = {width = image2.width, height = image2.height},
			},
			nil
	}
	if output != nil {
		check_data_size(output) or_return
		if output.width != image1.width || output.height != image1.height {
			return {}, Diff_Error_Invalid_Data_Size{expected = int(image1.width) * int(image1.height) * 4, actual = len(output.data)}
		}
	}

	// Buffers that aren't aligned as pixels are copied, so any bytes work.
	same_buffer := raw_data(image1.data) == raw_data(image2.data)
	a := Px{words(image1.data[:]), image1.width, image1.height}
	defer words_destroy(a.data, image1.data[:])
	// One buffer passed twice must stay one buffer, even when it was copied.
	b := a
	if !same_buffer {
		b.data = words(image2.data[:])
	}
	defer if !same_buffer {
		words_destroy(b.data, image2.data[:])
	}
	if output == nil {
		return diff_px(a, b, nil, options, fill_identical), nil
	}
	// A copy of the output holds its bytes, so pixels the diff leaves
	// unwritten stay untouched.
	out := words(output.data[:])
	defer words_destroy(out, output.data[:])
	result = diff_px(a, b, out, options, fill_identical)
	if rawptr(raw_data(out)) != rawptr(raw_data(output.data)) {
		copy(output.data[:], slice.to_bytes(out))
	}
	return result, nil
}

// The bytes as native-endian pixels: borrowed when aligned, else a copy
// from `allocator`, which `words_destroy` frees.
@(private)
words :: proc(data: []u8, allocator := context.allocator) -> []u32 {
	if uintptr(raw_data(data)) % align_of(u32) == 0 && len(data) % 4 == 0 {
		return slice.reinterpret([]u32, data)
	}
	copied := make([]u32, len(data) / 4, allocator)
	copy(slice.to_bytes(copied), data[:len(copied) * 4])
	return copied
}

// Frees `pixels` if `words(data)` copied them.
@(private)
words_destroy :: proc(pixels: []u32, data: []u8, allocator := context.allocator) {
	if rawptr(raw_data(pixels)) != rawptr(raw_data(data)) {
		delete(pixels, allocator)
	}
}

@(private = "file")
diff_px :: proc(a, b: Px, output: []u32, options: ^Diff_Options, fill_identical: bool) -> Diff_Result {
	width, height := a.width, a.height
	total_pixels := width * height
	render := &options.render
	transparent := render.background == .Transparent
	has_output := output != nil

	if transparent && has_output {
		slice.zero(output)
	}

	if raw_data(a.data) == raw_data(b.data) {
		if has_output && !transparent {
			fill_gray_rect(a.data, width, output, render.alpha, 0, 0, width, height)
		}
		return diff_result_compared(0, total_pixels)
	}

	// Fast path on decoded RGBA equality.
	if slice.equal(a.data, b.data) {
		if fill_identical && !transparent && has_output {
			fill_gray_rect(a.data, width, output, render.alpha, 0, 0, width, height)
		}
		return diff_result_compared(0, total_pixels)
	}

	scan := scan_make(a, b, options, has_output && !transparent)
	return diff_result_compared(scan_run(&scan, output, fill_identical), total_pixels)
}

// The default YIQ diff, walked in bands of one block row.
//
// Each band is first scanned in row order to flag the blocks holding a pixel
// over the threshold, then rendered: unflagged blocks get the gray
// background, flagged ones the per-pixel hot kernel.
@(private = "file")
Scan :: struct {
	a:               Px,
	b:               Px,
	block_size:      u32,
	blocks_x:        int,
	draw_background: bool,
	alpha:           f64,
	hot:             Hot,
}

@(private = "file")
scan_make :: proc(a, b: Px, options: ^Diff_Options, draw_background: bool) -> Scan {
	render := &options.render
	block_size := calculate_block_size(a.width, a.height)
	diff_color := pack_color_pixel(render.diff_color)
	return {
		a = a,
		b = b,
		block_size = block_size,
		blocks_x = int((a.width + block_size - 1) / block_size),
		draw_background = draw_background,
		alpha = render.alpha,
		hot = {
			max_delta = threshold_to_max_delta_f32(options.threshold),
			include_aa = !options.antialiasing,
			draw_background = draw_background,
			diff_color = diff_color,
			diff_color_alt = pack_color_pixel(render.diff_color_alt.? or_else render.diff_color),
			aa_color = pack_color_pixel(render.aa_color),
			alpha_f32 = f32(render.alpha),
			image1 = a,
			image2 = b,
		},
	}
}

// Diff count. With `fill_identical` false the output stays unwritten until
// the first flagged block, then the skipped rows are caught up.
@(private = "file")
scan_run :: proc(s: ^Scan, output: []u32, fill_identical: bool) -> u32 {
	width, height := s.a.width, s.a.height
	flags := make([]bool, s.blocks_x)
	defer delete(flags)
	drawn_to: u32 = 0
	count: u32 = 0
	changed := false
	draw := output != nil && s.draw_background
	for y0: u32 = 0; y0 < height; y0 += s.block_size {
		y1 := min(y0 + s.block_size, height)
		if !scan_flag_band(s, flags, y0, y1) {
			if draw && (fill_identical || changed) {
				scan_fill(s, output, 0, drawn_to, width, y1)
				drawn_to = y1
			}
			continue
		}
		if draw {
			scan_fill(s, output, 0, drawn_to, width, y0)
			drawn_to = y1
		}
		changed = true
		count += scan_render_band(s, output, flags, y0, y1)
	}
	return count
}

// Flags each block column of the band that holds a pixel over the
// threshold. Returns whether any did.
//
// Each row scans a run of unflagged blocks in one kernel call. A hit flags
// its block and the scan resumes at the next one. Kernel chunks are 4 pixels
// and never cross a block edge, so every block gets the verdict a scan of
// that block alone would give.
@(private = "file")
scan_flag_band :: proc(s: ^Scan, flags: []bool, y0, y1: u32) -> bool {
	slice.fill(flags, false)
	clean := len(flags)
	for y in y0 ..< y1 {
		column := 0
		for column < len(flags) {
			if flags[column] {
				column += 1
				continue
			}
			run_end := len(flags)
			for c in column ..< len(flags) {
				if flags[c] {
					run_end = c
					break
				}
			}
			end_x := scan_block_end(s, run_end - 1)
			for column < run_end {
				x := scan_first_diff(s, y, scan_block_start(s, column), end_x) or_break
				block := int(x / s.block_size)
				flags[block] = true
				clean -= 1
				column = block + 1
			}
			column = run_end
		}
		if clean == 0 {
			break
		}
	}
	return clean < len(flags)
}

@(private = "file")
scan_block_start :: #force_inline proc "contextless" (s: ^Scan, column: int) -> u32 {
	return u32(column) * s.block_size
}

@(private = "file")
scan_block_end :: #force_inline proc "contextless" (s: ^Scan, column: int) -> u32 {
	return min(scan_block_start(s, column) + s.block_size, s.a.width)
}

// Hot kernel on flagged blocks, gray fill on runs of unflagged ones.
@(private = "file")
scan_render_band :: proc(s: ^Scan, output: []u32, flags: []bool, y0, y1: u32) -> u32 {
	count: u32 = 0
	column := 0
	for column < len(flags) {
		start_x := scan_block_start(s, column)
		if flags[column] {
			count += process_hot_block(
				s.a.data,
				s.b.data,
				output,
				s.a.width,
				start_x,
				y0,
				scan_block_end(s, column),
				y1,
				&s.hot,
			)
			column += 1
			continue
		}
		for column < len(flags) && !flags[column] {
			column += 1
		}
		if output != nil && s.draw_background {
			scan_fill(s, output, start_x, y0, scan_block_end(s, column - 1), y1)
		}
	}
	return count
}

@(private = "file")
scan_fill :: proc(s: ^Scan, out: []u32, start_x, start_y, end_x, end_y: u32) {
	if start_y < end_y {
		fill_gray_rect(s.a.data, s.a.width, out, s.alpha, start_x, start_y, end_x, end_y)
	}
}

// Column of the first pixel over the threshold in `start_x..end_x` of row `y`.
@(private = "file")
scan_first_diff :: proc(s: ^Scan, y, start_x, end_x: u32) -> (x: u32, found: bool) {
	a32, b32, width := s.a.data, s.b.data, s.a.width
	row := int(y) * int(width)
	from, to := row + int(start_x), row + int(end_x)
	skipped := equal_prefix(a32[from:to], b32[from:to])
	if skipped == to - from {
		return 0, false
	}
	// A multiple of 64 keeps the kernel's 4-pixel chunks where they were.
	return first_perceptual_diff(a32, b32, width, start_x + u32(skipped), y, end_x, y + 1, s.hot.max_delta)
}

// Pixels to skip before the first possible diff: all of them when the rows
// are equal, otherwise a multiple of `SKIP_GROUP` (itself a multiple of 64).
@(private = "file")
equal_prefix :: proc(a, b: []u32) -> int {
	skipped := 0
	for skipped + SKIP_GROUP <= len(a) {
		if !slice.equal(a[skipped:][:SKIP_GROUP], b[skipped:][:SKIP_GROUP]) {
			return skipped
		}
		skipped += SKIP_GROUP
	}
	return len(a) if slice.equal(a[skipped:], b[skipped:]) else skipped
}

// memcmp runs at memory speed; groups only bound how far a dirty row gets
// rescanned.
@(private = "file")
SKIP_GROUP :: 1024

@(private = "file")
check_data_size :: proc "contextless" (image: ^Image) -> Diff_Error {
	expected := int(image.width) * int(image.height) * 4
	if len(image.data) != expected {
		return Diff_Error_Invalid_Data_Size{expected = expected, actual = len(image.data)}
	}
	return nil
}

@(private = "file")
pack_color_pixel :: #force_inline proc "contextless" (color: [3]u8) -> u32 {
	return u32(color[0]) | (u32(color[1]) << 8) | (u32(color[2]) << 16) | 0xFF000000
}
