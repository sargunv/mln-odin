package mln_plugins_image_process

import "core:math"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The most linear taps a blur takes each side of a texel (`weights[0]` holds
// the center weight and 31 `(offset, weight)` pairs fill the remaining 62
// floats of the 16-vec4 weight block). A wider blur halves its input first.
@(private = "file")
MAX_TAPS :: int(31)

// The most halvings a wide blur performs before sampling.
@(private = "file")
MAX_HALVINGS :: u32(6)

// Upper bound on Gaussian blur standard deviation in logical pixels.
@(private = "file")
MAX_BLUR_SIGMA :: f32(512.0)

// The most samples per side a dilate or erode pass takes.
@(private = "file")
MAX_MORPH_REACH :: u32(64)

// The most pointwise operations a single pass applies.
@(private = "file")
MAX_OPS :: int(8)

// A blur's reach, in standard deviations.
@(private = "file")
REACH :: f32(3.0)

// Minimum half-width of a threshold's antialiased edge, in coverage.
// Fine enough for contours on half-float targets without background bleed.
@(private = "file")
THRESHOLD_EDGE_FLOOR_HIGH :: f32(1e-5)
// Half-LSB floor for 8-bit (`Unsigned_Byte`) targets to avoid quantization steps.
@(private = "file")
THRESHOLD_EDGE_FLOOR_STANDARD :: f32(1.0) / f32(512.0)

// Kernel kinds stored in `kernel_info.x`; 0 copies.
@(private)
KERNEL_BLUR :: f32(1.0)
@(private)
KERNEL_CONVOLVE :: f32(2.0)
@(private)
KERNEL_MORPH :: f32(3.0)
@(private)
KERNEL_OFFSET :: f32(4.0)

// Pointwise operation kinds stored in `ops[3 * i].x`.
@(private)
OP_THRESHOLD :: f32(1.0)
@(private)
OP_INVERT :: f32(2.0)
@(private = "file")
OP_COLOR :: f32(3.0)
@(private)
OP_OPACITY :: f32(4.0)
@(private = "file")
OP_LUMINANCE :: f32(5.0)
@(private = "file")
OP_RAMP :: f32(6.0)
@(private)
OP_BANDS :: f32(7.0)
@(private = "file")
OP_GRADIENT :: f32(8.0)
@(private)
OP_COMBINE :: f32(9.0)
@(private = "file")
OP_NOISE_ADAPTIVE :: f32(10.0)
@(private = "file")
OP_NOISE_ADAPTIVE_MOVING :: f32(11.0)
@(private = "file")
OP_NOISE_FIXED :: f32(12.0)

// Width and height in pixels.
@(private)
Size :: struct {
	width:  u32,
	height: u32,
}

// Frame and camera state needed to plan passes and populate uniforms.
@(private)
Frame_Params :: struct {
	// Pixel size of the initial input texture (source shared target, or
	// `dest_size` for standalone `gradient` layers).
	source_size:    Size,
	// Pixel size of the final output attachment (routed destination shared
	// target, or the map framebuffer's device pixel size).
	dest_size:      Size,
	// Exact viewport size in logical pixels (`frame / pixel_ratio`).
	logical:        [2]f32,
	// Integer logical pixel size (`ceil(logical)`).
	logical_size:   Size,
	// Whether this pipeline uses half-float precision (source, destination,
	// or any combined target is `Half_Float`/`Float`).
	high_precision: bool,
	// Current map zoom.
	zoom:           f64,
	// Map center in normalized `[0, 1]` world coordinates (unwrapped).
	origin_world:   [2]f64,
	// Elapsed animation time in seconds (`0.0` in static mode).
	elapsed_s:      f64,
	// Homography rows mapping NDC `(ndc_x, ndc_y, 1)` to camera-relative
	// logical map pixels `(dx, dy, w)` on the `z = 0` plane.
	unproject:      [3][4]f32,
}

// Evaluated gradient parameters for the current frame.
@(private)
Evaluated_Gradient :: union #no_nil {
	Evaluated_Gradient_Linear,
	Evaluated_Gradient_Radial,
}
@(private)
Evaluated_Gradient_Linear :: struct {
	angle:  f32,
	center: [2]f32,
	length: Maybe(f32),
}
@(private)
Evaluated_Gradient_Radial :: struct {
	center: [2]f32,
	radius: Maybe(f32),
}

// One operation evaluated at the current frame's zoom/camera/global state.
//
// A value tree whose memory comes from one allocator, which
// `evaluated_operation_clone` and `evaluated_operation_destroy` take.
@(private)
Evaluated_Operation :: union #no_nil {
	Evaluated_Operation_Blur,
	Evaluated_Operation_Noise,
	Evaluated_Operation_Threshold,
	Evaluated_Operation_Invert,
	Evaluated_Operation_Sharpen,
	Evaluated_Operation_High_Pass,
	Evaluated_Operation_Convolve,
	Evaluated_Operation_Offset,
	Evaluated_Operation_Dilate,
	Evaluated_Operation_Erode,
	Evaluated_Operation_Combine,
	Evaluated_Operation_Opacity,
	Evaluated_Operation_Color,
	Evaluated_Operation_Luminance,
	Evaluated_Operation_Ramp,
	Evaluated_Operation_Gradient,
	Evaluated_Operation_Bands,
}
@(private)
Evaluated_Operation_Blur :: struct {
	size: f32,
}
@(private)
Evaluated_Operation_Noise :: struct {
	size:   f32,
	amount: f32,
	speed:  f32,
	anchor: Noise_Anchor,
}
@(private)
Evaluated_Operation_Threshold :: struct {
	cutoff: f32,
}
@(private)
Evaluated_Operation_Invert :: struct {}
@(private)
Evaluated_Operation_Sharpen :: struct {
	size:   f32,
	amount: f32,
}
@(private)
Evaluated_Operation_High_Pass :: struct {
	size: f32,
}
@(private)
Evaluated_Operation_Convolve :: struct {
	kernel: [dynamic]f32, // Owned.
}
@(private)
Evaluated_Operation_Offset :: struct {
	translate: [2]f32,
}
@(private)
Evaluated_Operation_Dilate :: struct {
	size: f32,
}
@(private)
Evaluated_Operation_Erode :: struct {
	size: f32,
}
@(private)
Evaluated_Operation_Combine :: struct {
	target: string, // Owned.
	mode:   Combine,
}
@(private)
Evaluated_Operation_Opacity :: struct {
	value: f32,
}
@(private)
Evaluated_Operation_Color :: struct {
	color: mln_plugin.Color,
}
@(private)
Evaluated_Operation_Luminance :: struct {}
@(private)
Evaluated_Operation_Ramp :: struct {
	stops: [dynamic]Evaluated_Operation_Ramp_Stop, // Owned.
}
@(private)
Evaluated_Operation_Gradient :: struct {
	kind: Evaluated_Gradient,
}
@(private)
Evaluated_Operation_Bands :: struct {
	count: f32,
	width: f32,
}

// A ramp stop's coverage and its color.
@(private)
Evaluated_Operation_Ramp_Stop :: struct {
	coverage: f32,
	color:    mln_plugin.Color,
}

// Returns memory from `allocator`; free with `evaluated_operation_destroy`.
@(private, require_results)
evaluated_operation_clone :: proc(
	operation: ^Evaluated_Operation,
	allocator := context.allocator,
) -> Evaluated_Operation {
	clone := operation^
	#partial switch &op in clone {
	case Evaluated_Operation_Convolve:
		op.kernel = slice.clone_to_dynamic(op.kernel[:], allocator)
	case Evaluated_Operation_Combine:
		op.target = strings.clone(op.target, allocator)
	case Evaluated_Operation_Ramp:
		op.stops = slice.clone_to_dynamic(op.stops[:], allocator)
	}
	return clone
}

// Frees what the operation owns, which was built from `allocator`.
@(private)
evaluated_operation_destroy :: proc(operation: ^Evaluated_Operation, allocator := context.allocator) {
	#partial switch &op in operation {
	case Evaluated_Operation_Convolve:
		delete(op.kernel)
	case Evaluated_Operation_Combine:
		delete(op.target, allocator)
	case Evaluated_Operation_Ramp:
		delete(op.stops)
	}
	operation^ = {}
}

// Which texture a blur-combining pass (`sharpen`, `high-pass`) samples as its
// pre-blur `original` input.
@(private)
Original_Input :: union #no_nil {
	// The layer's source shared target.
	Original_Input_Source,
	// The scratch target written by the earlier pass at this index.
	int,
}
@(private)
Original_Input_Source :: struct {}

// How the final pass of a Gaussian blur combines with its pre-blur input. The
// shaders know each by its index.
@(private = "file")
Blur_Combine :: enum {
	None,
	Sharpen,
	High_Pass,
}

// Which spatial sampling kernel a pass compiles into its fragment shader.
@(private)
Kernel_Variant :: enum {
	// 1-tap copy or offset (`uv + step.zw`).
	Copy,
	// Separable Gaussian blur, sharpen, or high-pass (`KERNEL_BLUR`).
	Blur,
	// 2D convolution (`KERNEL_CONVOLVE`).
	Convolve,
	// Separable dilate or erode (`KERNEL_MORPH`).
	Morph,
}

// Which pointwise operation tier a pass compiles into its fragment shader.
@(private)
Ops_Variant :: enum {
	// No pointwise ops (pure kernel / halving / offset pass).
	None,
	// Non-noise pointwise ops (`HAS_OPS`).
	Ops,
	// Pointwise ops including noise and ground-plane homography (`HAS_OPS` + `HAS_NOISE`).
	Noise,
}

// Shader specialization of a pass (4 kernels × 3 op tiers = 12 variants).
@(private)
Pass_Variant :: struct {
	kernel: Kernel_Variant,
	ops:    Ops_Variant,
}

// The defines of `HAS_NOISE_DEFINE`'s tier, with each kernel's own before them;
// the lesser tiers take the front of a row. The copy has no define of its own.
@(private = "file", rodata)
variant_defines := [Kernel_Variant][3]string {
	.Copy     = {HAS_OPS_DEFINE, HAS_NOISE_DEFINE, ""},
	.Blur     = {KERNEL_BLUR_DEFINE, HAS_OPS_DEFINE, HAS_NOISE_DEFINE},
	.Convolve = {KERNEL_CONVOLVE_DEFINE, HAS_OPS_DEFINE, HAS_NOISE_DEFINE},
	.Morph    = {KERNEL_MORPH_DEFINE, HAS_OPS_DEFINE, HAS_NOISE_DEFINE},
}

// The defines that compile `variant`. The strings and the slice are static.
@(private)
pass_variant_defines :: proc(variant: Pass_Variant) -> []string {
	count := int(variant.ops)
	if variant.kernel != .Copy {
		count += 1
	}
	return variant_defines[variant.kernel][:count]
}

@(private)
pass_variant_uses_other :: proc(variant: Pass_Variant) -> bool {
	return variant.ops != .None
}

@(private)
pass_variant_uses_original :: proc(variant: Pass_Variant) -> bool {
	return variant.kernel == .Blur
}

// One pass of a frame's processing. Free it with `pass_destroy`.
@(private)
Pass :: struct {
	// The texels it draws: a scratch target's, or the frame's for the last
	// pass.
	size:     Size,
	// The shared target its `combine` operations read. Owned, from the
	// allocator `pass_destroy` takes.
	other:    Maybe(string),
	// The pre-blur input its `sharpen` or `high-pass` reads.
	original: Maybe(Original_Input),
	block:    Image_Process_UBO,
}

// Frees `other`, which was made from `allocator`.
@(private)
pass_destroy :: proc(pass: ^Pass, allocator := context.allocator) {
	if other, ok := pass.other.?; ok {
		delete(other, allocator)
	}
	pass^ = {}
}

// A copy of an input into `size` texels, which applies its pointwise
// operations.
@(private = "file", require_results)
pass_copy :: proc(size: Size) -> Pass {
	return {size = size}
}

// Shader variant matching this pass's kernel and pointwise operations.
@(private)
pass_variant :: proc(pass: ^Pass) -> (variant: Pass_Variant) {
	switch pass.block.kernel_info[0] {
	case KERNEL_BLUR:
		variant.kernel = .Blur
	case KERNEL_CONVOLVE:
		variant.kernel = .Convolve
	case KERNEL_MORPH:
		variant.kernel = .Morph
	}
	for i in 0 ..< pass_ops(pass) {
		variant.ops = .Ops
		if pass.block.ops[3 * i][0] >= OP_NOISE_ADAPTIVE {
			variant.ops = .Noise
			break
		}
	}
	return variant
}

@(private = "file")
pass_ops :: proc(pass: ^Pass) -> int {
	return support.saturating_cast(int, pass.block.pass_info[2])
}

@(private = "file")
pass_has_ramp :: proc(pass: ^Pass) -> bool {
	return pass.block.pass_info[3] > 0.0
}

@(private = "file")
pass_push_op :: proc(pass: ^Pass, a, b, d: [4]f32) {
	at := 3 * pass_ops(pass)
	pass.block.ops[at] = a
	pass.block.ops[at + 1] = b
	pass.block.ops[at + 2] = d
	pass.block.pass_info[2] += 1.0
}

@(private = "file")
pass_set_weight :: proc(pass: ^Pass, index: int, value: f32) {
	pass.block.weights[index / 4][index % 4] = value
}

@(private = "file")
pass_set_ramp :: proc(pass: ^Pass, stops: []Evaluated_Operation_Ramp_Stop) {
	count := min(len(stops), MAX_RAMP_STOPS)
	prev_at := f32(0.0)
	for stop, i in stops[:count] {
		at := support.max_num(support.clamp_nan(stop.coverage, 0.0, 1.0), prev_at)
		prev_at = at
		pass.block.ramp_at[i / 4][i % 4] = at
		pass.block.ramp_colors[i] = mln_plugin.color_to_premultiplied(stop.color)
	}
	pass.block.pass_info[3] = f32(count)
}

// Computes the 3×3 homography rows mapping NDC `(ndc_x, ndc_y, 1)` to
// camera-relative logical map pixels `(dx, dy, w)` on the `z = 0` plane,
// from a column-major camera-relative projection matrix and `world_size`
// (`512 * 2^zoom`).
@(private)
unproject_plane :: proc(m: ^[16]f32, world_size: f64) -> [3][4]f32 {
	if !support.is_finite(world_size) || world_size <= 0.0 {
		return {}
	}
	inv_ws := 1.0 / world_size
	// Rows (0, 1, 3) and columns (0, 1, 3) of `m`, with world X/Y scaled from
	// `[0, 1]` world units to logical map pixels at the current zoom.
	h := [3][3]f64 {
		{f64(m[0]) * inv_ws, f64(m[4]) * inv_ws, f64(m[12])},
		{f64(m[1]) * inv_ws, f64(m[5]) * inv_ws, f64(m[13])},
		{f64(m[3]) * inv_ws, f64(m[7]) * inv_ws, f64(m[15])},
	}
	c00 := h[1][1] * h[2][2] - h[1][2] * h[2][1]
	c01 := -(h[1][0] * h[2][2] - h[1][2] * h[2][0])
	c02 := h[1][0] * h[2][1] - h[1][1] * h[2][0]
	det := h[0][0] * c00 + h[0][1] * c01 + h[0][2] * c02
	if !support.is_finite(det) || abs(det) < 1e-18 {
		return {}
	}
	inv := [3][3]f64 {
		{c00, -(h[0][1] * h[2][2] - h[0][2] * h[2][1]), h[0][1] * h[1][2] - h[0][2] * h[1][1]},
		{c01, h[0][0] * h[2][2] - h[0][2] * h[2][0], -(h[0][0] * h[1][2] - h[0][2] * h[1][0])},
		{c02, -(h[0][0] * h[2][1] - h[0][1] * h[2][0]), h[0][0] * h[1][1] - h[0][1] * h[1][0]},
	}
	// Normalize homogeneously so `wh.z == +1.0` at screen center `ndc = (0, 0, 1)`.
	norm := 1.0 / inv[2][2] if abs(inv[2][2]) > 1e-18 else 1.0 / det
	return {
		{f32(inv[0][0] * norm), f32(inv[0][1] * norm), f32(inv[0][2] * norm), 0.0},
		{f32(inv[1][0] * norm), f32(inv[1][1] * norm), f32(inv[1][2] * norm), 0.0},
		{f32(inv[2][0] * norm), f32(inv[2][1] * norm), f32(inv[2][2] * norm), 0.0},
	}
}

@(private = "file")
is_multi_tap :: proc(pass: ^Pass) -> bool {
	kind := pass.block.kernel_info[0]
	if kind == KERNEL_BLUR {
		return pass.block.kernel_info[1] > 0.0
	}
	return kind == KERNEL_CONVOLVE || kind == KERNEL_MORPH
}

@(private = "file")
has_more_pixels :: proc(a, b: Size) -> bool {
	return u64(a.width) * u64(a.height) > u64(b.width) * u64(b.height)
}

// Plans the passes that apply `operations` from `params.source_size` to
// `params.dest_size`. Multi-tap spatial kernels (`blur`, `morph`, `convolve`)
// run at their working target size (`<= logical_size` for blur/morph) and
// never upsample into a larger `dest_size`; a trailing 1-tap composite pass
// carries pointwise operations at `dest_size` when needed.
//
// Returns memory from `allocator`: the array and each pass, freed with
// `pass_destroy`.
@(private, require_results)
plan :: proc(operations: []Evaluated_Operation, params: ^Frame_Params, allocator := context.allocator) -> []Pass {
	passes := make([dynamic]Pass, allocator)
	source := params.source_size
	dest := params.dest_size
	logical := params.logical
	logical_size := params.logical_size

	for &operation in operations {
		last := slice.last_ptr(passes[:])
		has_room := last != nil && pass_ops(last) < MAX_OPS
		switch &op in operation {
		case Evaluated_Operation_Blur:
			blur_like(&passes, op.size, .None, 0.0, source, logical, logical_size)
		case Evaluated_Operation_Sharpen:
			amount := support.clamp_nan(op.amount, 0.0, 10.0)
			if amount > 0.0 {
				blur_like(&passes, op.size, .Sharpen, amount, source, logical, logical_size)
			}
		case Evaluated_Operation_High_Pass:
			if op.size <= 0.0 {
				pass_push_op(pointwise_pass(&passes, params, has_room), {OP_OPACITY, 0.0, 0.0, 0.0}, {}, {})
			} else {
				blur_like(&passes, op.size, .High_Pass, 0.0, source, logical, logical_size)
			}
		case Evaluated_Operation_Convolve:
			convolve(&passes, op.kernel[:], source, logical)
		case Evaluated_Operation_Dilate:
			morph(&passes, op.size, false, source, logical, logical_size)
		case Evaluated_Operation_Erode:
			morph(&passes, op.size, true, source, logical, logical_size)
		case Evaluated_Operation_Offset:
			offset(&passes, op.translate, source, logical)
		case Evaluated_Operation_Threshold:
			cutoff := support.clamp_nan(op.cutoff, 0.0, 1.0)
			pass_push_op(pointwise_pass(&passes, params, has_room), {OP_THRESHOLD, cutoff, 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Invert:
			pass_push_op(pointwise_pass(&passes, params, has_room), {OP_INVERT, 0.0, 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Color:
			pass_push_op(
				pointwise_pass(&passes, params, has_room),
				{OP_COLOR, 0.0, 0.0, 0.0},
				mln_plugin.color_to_premultiplied(op.color),
				{},
			)
		case Evaluated_Operation_Opacity:
			opacity := support.clamp_nan(op.value, 0.0, 1.0)
			pass_push_op(pointwise_pass(&passes, params, has_room), {OP_OPACITY, opacity, 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Luminance:
			pass_push_op(pointwise_pass(&passes, params, has_room), {OP_LUMINANCE, 0.0, 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Ramp:
			if len(op.stops) == 0 {
				continue
			}
			pass := pointwise_pass(&passes, params, has_room && !pass_has_ramp(last))
			pass_set_ramp(pass, op.stops[:])
			pass_push_op(pass, {OP_RAMP, 0.0, 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Bands:
			count := support.max_num(op.count, 0.0)
			width := support.clamp_nan(op.width, 0.0, 1.0)
			pass_push_op(pointwise_pass(&passes, params, has_room), {OP_BANDS, count, width, 0.0}, {}, {})
		case Evaluated_Operation_Gradient:
			a, b, d := encode_gradient(op.kind, logical)
			pass_push_op(pointwise_pass(&passes, params, has_room), a, b, d)
		case Evaluated_Operation_Combine:
			reads_target := has_room && (last.other.? or_else op.target) == op.target
			pass := pointwise_pass(&passes, params, reads_target)
			if other, ok := pass.other.?; ok {
				delete(other, allocator)
			}
			pass.other = strings.clone(op.target, allocator)
			pass_push_op(pass, {OP_COMBINE, f32(u8(op.mode)), 0.0, 0.0}, {}, {})
		case Evaluated_Operation_Noise:
			amount := support.clamp_nan(op.amount, 0.0, 1.0)
			if op.size <= 0.0 || amount <= 0.0 {
				continue
			}
			a, b, d := encode_noise(op.size, amount, support.max_num(op.speed, 0.0), op.anchor, params)
			pass := pointwise_pass(&passes, params, has_room)
			if _, ok := op.anchor.(Noise_Anchor_Viewport); !ok {
				pass.block.unproject = params.unproject
			}
			pass_push_op(pass, a, b, d)
		}
	}

	if len(passes) == 0 {
		append(&passes, pass_copy(dest))
	} else {
		last := &passes[len(passes) - 1]
		if is_multi_tap(last) && has_more_pixels(dest, last.size) {
			append(&passes, pass_copy(dest))
		} else {
			last.size = dest
		}
	}
	half_logical := logical * 0.5
	edge_floor := THRESHOLD_EDGE_FLOOR_HIGH if params.high_precision else THRESHOLD_EDGE_FLOOR_STANDARD
	for &pass in passes {
		pass.block.pass_info[0] = 1.0 / f32(max(pass.size.width, 1))
		pass.block.pass_info[1] = 1.0 / f32(max(pass.size.height, 1))
		pass.block.view_info = {half_logical.x, half_logical.y, edge_floor, 0.0}
	}
	return passes[:]
}

// Returns the last pass if the operation `fits` there without forcing a
// multi-tap spatial kernel to upsample into a larger `dest_size`, or appends a
// cheap 1-tap copy pass. `fits` is false where there is no pass yet. Borrowed:
// valid until `passes` changes.
@(private = "file")
pointwise_pass :: proc(passes: ^[dynamic]Pass, params: ^Frame_Params, fits: bool) -> ^Pass {
	pointwise_min := Size {
		min(params.dest_size.width, params.logical_size.width),
		min(params.dest_size.height, params.logical_size.height),
	}
	last := slice.last_ptr(passes[:])
	if !fits || is_multi_tap(last) && has_more_pixels(params.dest_size, last.size) {
		input := last.size if last != nil else params.source_size
		size := Size{max(input.width, pointwise_min.width), max(input.height, pointwise_min.height)}
		append(passes, pass_copy(size))
	}
	pass := &passes[len(passes) - 1]
	if !is_multi_tap(pass) && (pass.size.width < pointwise_min.width || pass.size.height < pointwise_min.height) {
		pass.size = {max(pass.size.width, pointwise_min.width), max(pass.size.height, pointwise_min.height)}
	}
	return pass
}

// The three vec4s of the pointwise operation that draws a gradient.
@(private = "file")
encode_gradient :: proc(kind: Evaluated_Gradient, logical: [2]f32) -> (a, b, d: [4]f32) {
	half := logical * 0.5
	switch gradient in kind {
	case Evaluated_Gradient_Linear:
		sin, cos := support.sin_cos(math.to_radians(gradient.angle))
		// Angle 0° runs top to bottom (+Y), 90° clockwise runs right to left (-X).
		direction := [2]f32{-sin, cos}
		default_len := 2.0 * (abs(half[0] * direction[0]) + abs(half[1] * direction[1]))
		extent := support.max_num(gradient.length.? or_else default_len, math.F32_MIN)
		per_px := direction * (1.0 / extent)
		center := gradient.center
		return {OP_GRADIENT, 0.0, 0.0, 0.0}, {per_px.x, per_px.y, 0.0, 0.0}, {center.x, center.y, 0.0, 0.0}
	case Evaluated_Gradient_Radial:
		farthest := support.hypot(half[0] + abs(gradient.center.x), half[1] + abs(gradient.center.y))
		extent := support.max_num(gradient.radius.? or_else farthest, math.F32_MIN)
		center := gradient.center
		return {OP_GRADIENT, 1.0, 0.0, 0.0}, {0.0, 0.0, 1.0 / extent, 0.0}, {center.x, center.y, 0.0, 0.0}
	}
	return {}, {}, {}
}

// The three vec4s of the pointwise operation that adds noise.
@(private = "file")
encode_noise :: proc(size, amount, speed: f32, anchor: Noise_Anchor, params: ^Frame_Params) -> (a, b, d: [4]f32) {
	// The travel along each axis, in the lattice's period.
	wrap :: proc(travel: [2]f64) -> [2]f32 {
		return {f32(support.rem_euclid(travel.x, 256.0)), f32(support.rem_euclid(travel.y, 256.0))}
	}
	feature := support.max_num(f64(size), 1e-4)
	zoom_floor := support.floor(params.zoom)
	fade := f32(params.zoom - zoom_floor)
	drift := params.elapsed_s * f64(speed) / feature
	moving := speed > 0.0
	drifts := f32(u8(moving))
	travel_a := [2]f64{0.8, 0.6} * drift
	travel_b := [2]f64{-0.6, 0.8} * (drift + 128.0)

	switch v in anchor {
	case Noise_Anchor_Adaptive:
		// Shader `world` is in camera-relative logical pixels at `params.zoom`.
		scale := support.exp2(zoom_floor - params.zoom) / feature
		origin_scale := 512.0 * support.exp2(zoom_floor) / feature
		origin := params.origin_world * origin_scale
		c := wrap(origin + travel_a)
		f := wrap(origin * 2.0 + travel_a)
		if !moving {
			return {OP_NOISE_ADAPTIVE, amount, fade, f32(scale)}, {c.x, c.y, f.x, f.y}, {}
		}
		c2 := wrap(origin + travel_b)
		f2 := wrap(origin * 2.0 + travel_b)
		return {OP_NOISE_ADAPTIVE_MOVING, amount, fade, f32(scale)}, {c.x, c.y, f.x, f.y}, {c2.x, c2.y, f2.x, f2.y}
	case Noise_Anchor_Map:
		scale := support.exp2(v.reference_zoom - params.zoom) / feature
		origin_scale := 512.0 * support.exp2(v.reference_zoom) / feature
		origin := params.origin_world * origin_scale
		first := wrap(origin + travel_a)
		second := wrap(origin + travel_b)
		return {OP_NOISE_FIXED, amount, 0, f32(scale)}, {first.x, first.y, drifts, 0}, {second.x, second.y, 0, 0}
	case Noise_Anchor_Viewport:
		scale := 1.0 / feature
		first, second := wrap(travel_a), wrap(travel_b)
		return {OP_NOISE_FIXED, amount, 1, f32(scale)}, {first.x, first.y, drifts, 0}, {second.x, second.y, 0, 0}
	}
	return {}, {}, {}
}

// Adds the passes of a Gaussian blur, sharpen, or high-pass of `sigma`
// logical pixels: halving copies until the kernel fits within `MAX_TAPS`,
// then separable X and Y blur passes (and a full-resolution restore pass
// when a halved blur combines with its pre-blur `original`).
@(private = "file")
blur_like :: proc(
	passes: ^[dynamic]Pass,
	size: f32,
	combine: Blur_Combine,
	amount: f32,
	frame: Size,
	logical: [2]f32,
	logical_size: Size,
) {
	sigma := support.clamp_nan(size, 0.0, MAX_BLUR_SIGMA)
	if sigma <= 0.0 {
		return
	}
	original_source: Original_Input = Original_Input_Source{}
	initial_size := frame
	if len(passes) > 0 {
		original_source = len(passes) - 1
		initial_size = passes[len(passes) - 1].size
	}
	input := initial_size
	logical_w := support.max_num(logical[0], 1.0)
	logical_h := support.max_num(logical[1], 1.0)

	halvings := u32(0)
	for halvings < MAX_HALVINGS &&
	    support.saturating_cast(int, support.ceil(REACH * (sigma * f32(input.width) / logical_w))) > 2 * MAX_TAPS &&
	    input.width > 1 &&
	    input.height > 1 {
		input = {support.div_ceil(input.width, 2), support.div_ceil(input.height, 2)}
		append(passes, pass_copy(input))
		halvings += 1
	}

	// Compensate for the box/tent variance introduced when downsampling below
	// logical pixel resolution and bilinearly upsampling back.
	down := support.max_num(logical_w / f32(max(input.width, 1)), 1.0)
	effective_sigma := sigma
	if halvings > 0 && down > 1.0 {
		added := (down * down - 1.0) / 12.0 + down * down / 6.0
		effective_sigma = math.sqrt(support.max_num(sigma * sigma - added, 0.0))
	}

	blur_out := Size{min(input.width, logical_size.width), min(input.height, logical_size.height)}
	along_x := pass_copy(blur_out)
	sigma_x := effective_sigma * f32(input.width) / logical_w
	write_blur_taps(&along_x, sigma_x, {1.0 / f32(max(input.width, 1)), 0.0}, .None, 0.0)
	append(passes, along_x)

	sigma_y := effective_sigma * f32(blur_out.height) / logical_h
	if combine != .None && (halvings > 0 || blur_out != initial_size) {
		// Complete the blur at the reduced size, then restore at full input
		// resolution while combining against `original_source`.
		along_y := pass_copy(blur_out)
		write_blur_taps(&along_y, sigma_y, {0.0, 1.0 / f32(max(blur_out.height, 1))}, .None, 0.0)
		append(passes, along_y)

		restore := pass_copy(initial_size)
		restore.original = original_source
		restore.block.kernel_info = {KERNEL_BLUR, 0.0, f32(int(combine)), amount}
		pass_set_weight(&restore, 0, 1.0)
		append(passes, restore)
	} else {
		y_out := blur_out if combine == .None else initial_size
		along_y := pass_copy(y_out)
		if combine != .None {
			along_y.original = original_source
		}
		write_blur_taps(&along_y, sigma_y, {0.0, 1.0 / f32(max(blur_out.height, 1))}, combine, amount)
		append(passes, along_y)
	}
}

// Writes a Gaussian blur kernel of `sigma` texels along `step` (one texel in
// uv) into `pass.block`, using linear texture taps.
@(private = "file")
write_blur_taps :: proc(pass: ^Pass, sigma: f32, step: [2]f32, combine: Blur_Combine, amount: f32) {
	if sigma <= 0.0 {
		pass.block.kernel_info = {KERNEL_BLUR, 0.0, f32(int(combine)), amount}
		pass.block.step = {step[0], step[1], 0.0, 0.0}
		pass_set_weight(pass, 0, 1.0)
		return
	}
	weight :: proc(sigma: f32, texel: int) -> f32 {
		return math.exp(-f32(texel * texel) / (2.0 * sigma * sigma))
	}
	reach := clamp(support.saturating_cast(int, support.ceil(REACH * sigma)), 1, 2 * MAX_TAPS)
	sum := f32(0.0)
	for texel in 1 ..= reach {
		sum += weight(sigma, texel)
	}
	total := 1.0 + 2.0 * sum
	pass_set_weight(pass, 0, 1.0 / total)
	count := 0
	for first := 1; first <= reach; first += 2 {
		a := weight(sigma, first) / total
		b := weight(sigma, first + 1) / total if first < reach else 0.0
		// A narrow Gaussian's weights past the center can underflow to 0.
		if a + b == 0.0 {
			break
		}
		tap_offset := (f32(first) * a + f32(first + 1) * b) / (a + b)
		pass_set_weight(pass, 1 + 2 * count, tap_offset)
		pass_set_weight(pass, 2 + 2 * count, a + b)
		count += 1
	}
	pass.block.kernel_info = {KERNEL_BLUR, f32(count), f32(int(combine)), amount}
	pass.block.step = {step[0], step[1], 0.0, 0.0}
}

@(private = "file")
convolve :: proc(passes: ^[dynamic]Pass, kernel: []f32, frame: Size, logical: [2]f32) {
	side: int
	switch len(kernel) {
	case 9:
		side = 3
	case 25:
		side = 5
	case 49:
		side = 7
	case:
		return
	}
	output := passes[len(passes) - 1].size if len(passes) > 0 else frame
	pass := pass_copy(output)
	pass.block.kernel_info = {KERNEL_CONVOLVE, f32(side), 0.0, 0.0}
	pass.block.step = {1.0 / support.max_num(logical[0], 1.0), 1.0 / support.max_num(logical[1], 1.0), 0.0, 0.0}
	for w, i in kernel {
		pass_set_weight(&pass, i, w)
	}
	append(passes, pass)
}

@(private = "file")
morph :: proc(passes: ^[dynamic]Pass, size: f32, erode: bool, frame: Size, logical: [2]f32, logical_size: Size) {
	radius := support.clamp_nan(size, 0.0, f32(MAX_MORPH_REACH))
	if radius <= 0.0 {
		return
	}
	logical_w := support.max_num(logical[0], 1.0)
	logical_h := support.max_num(logical[1], 1.0)
	input := passes[len(passes) - 1].size if len(passes) > 0 else frame
	output := Size{min(input.width, logical_size.width), min(input.height, logical_size.height)}
	erode_flag := f32(1.0) if erode else f32(0.0)

	reach_x := clamp(
		support.saturating_cast(u32, support.round(radius * f32(input.width) / logical_w)),
		1,
		MAX_MORPH_REACH,
	)
	step_x := (radius / f32(reach_x)) / logical_w
	along_x := pass_copy(output)
	along_x.block.kernel_info = {KERNEL_MORPH, f32(reach_x), erode_flag, 0.0}
	along_x.block.step = {step_x, 0.0, 0.0, 0.0}
	append(passes, along_x)

	reach_y := clamp(
		support.saturating_cast(u32, support.round(radius * f32(output.height) / logical_h)),
		1,
		MAX_MORPH_REACH,
	)
	step_y := (radius / f32(reach_y)) / logical_h
	along_y := pass_copy(output)
	along_y.block.kernel_info = {KERNEL_MORPH, f32(reach_y), erode_flag, 0.0}
	along_y.block.step = {0.0, step_y, 0.0, 0.0}
	append(passes, along_y)
}

@(private = "file")
offset :: proc(passes: ^[dynamic]Pass, translate: [2]f32, frame: Size, logical: [2]f32) {
	if translate == {} {
		return
	}
	output := passes[len(passes) - 1].size if len(passes) > 0 else frame
	pass := pass_copy(output)
	pass.block.kernel_info = {KERNEL_OFFSET, 0.0, 0.0, 0.0}
	pass.block.step = {
		0.0,
		0.0,
		-translate.x / support.max_num(logical[0], 1.0),
		-translate.y / support.max_num(logical[1], 1.0),
	}
	append(passes, pass)
}
