package mln_third_party_vello_common

// Flattening of cubic curves with vectors, a combination of
// https://gist.github.com/raphlinus/5f4e9feb85fd79bafc72da744571ec0e and
// https://gist.github.com/raphlinus/44e114fef2fd33b889383a60ced0129b: the cubic
// becomes quadratic curves, which are mapped to the parabola y = x^2 and
// subdivided evenly along it.
//
// A vector of 8 has 4 points, x and y in turn.

import "core:math"
import "core:simd"

import "mln:support"
import kurbo "mln:third_party/kurbo"

// The most quadratic curves that a cubic is approximated by. Only a very large
// transform takes a curve to it.
@(private)
MAX_QUADS :: 16

// The part of the tolerance that the approximation with quadratic curves takes.
@(private = "file")
TO_QUAD_TOL :: 0.1

// The memory that flattening uses. Its zero value is ready for use.
Flatten_Ctx :: struct {
	// The end points of the quadratic curves, and the last one four times over.
	even_pts:         [MAX_QUADS + 4][2]f32,
	// Their control points.
	odd_pts:          [MAX_QUADS][2]f32,
	a0:               [MAX_QUADS]f32,
	da:               [MAX_QUADS]f32,
	u0:               [MAX_QUADS]f32,
	uscale:           [MAX_QUADS]f32,
	val:              [MAX_QUADS]f32,
	n_quads:          int,
	flattened_cubics: [dynamic][2]f32, // Owned.
}

flatten_ctx_destroy :: proc(self: ^Flatten_Ctx) {
	delete(self.flattened_cubics)
	self^ = {}
}

// Flattens the cubic Bézier curve with the control points `cubic` to `n` lines, whose
// points from 0 to `n` are those of `ctx.flattened_cubics`. The first may be NaN.
// Returns `n`.
@(private)
flatten_cubic :: proc(level: Level, ctx: ^Flatten_Ctx, cubic: [4]kurbo.Point) -> int {
	when HAS_FUSED && HAS_SEPARATE {
		return flatten_cubic_fused(ctx, cubic) if level == .Fused else flatten_cubic_separate(ctx, cubic)
	} else when HAS_FUSED {
		return flatten_cubic_fused(ctx, cubic)
	} else {
		return flatten_cubic_separate(ctx, cubic)
	}
}

when HAS_FUSED {
	@(private = "file", enable_target_feature = FUSED_FEATURES)
	flatten_cubic_fused :: proc(ctx: ^Flatten_Ctx, cubic: [4]kurbo.Point) -> int {
		return flatten_cubic_at(.Fused, ctx, cubic)
	}
}

when HAS_SEPARATE {
	@(private = "file")
	flatten_cubic_separate :: proc(ctx: ^Flatten_Ctx, cubic: [4]kurbo.Point) -> int {
		return flatten_cubic_at(.Separate, ctx, cubic)
	}
}

@(private = "file")
flatten_cubic_at :: #force_inline proc($L: Level, ctx: ^Flatten_Ctx, cubic: [4]kurbo.Point) -> int {
	n_quads := estimate_num_quads(cubic, TOL)
	eval_cubics(L, cubic, n_quads, ctx)
	tol := f32(TOL) * (1.0 - f32(TO_QUAD_TOL))
	sqrt_tol := math.sqrt(tol)
	estimate_subdiv(L, sqrt_tol, ctx)
	sum: f32
	for val in ctx.val[:n_quads] {
		sum += val
	}
	n := max(support.saturating_cast(int, support.ceil(0.5 * sum / sqrt_tol)), 1)
	// `output_lines` writes its points in fours.
	if n + 4 > len(ctx.flattened_cubics) {
		resize(&ctx.flattened_cubics, n + 4)
	}

	step := sum / f32(n)
	step_recip := 1.0 / step
	val_sum: f32
	last_n := 0
	x0_base: f32
	for i in 0 ..< n_quads {
		val := ctx.val[i]
		val_sum += val
		this_n := val_sum * step_recip
		this_n_next := 1.0 + support.floor(this_n)
		next_n := support.saturating_cast(int, this_n_next)
		if dn := next_n - last_n; dn > 0 {
			dx := step / val
			output_lines(L, ctx, i, x0_base * dx, dx, dn, last_n)
		}
		x0_base = this_n_next - this_n
		last_n = next_n
	}

	ctx.flattened_cubics[n] = ctx.even_pts[n_quads]
	return n
}

// The number of quadratic curves that are within `accuracy` of the cubic `cubic`.
@(private = "file")
estimate_num_quads :: proc "contextless" (cubic: [4]kurbo.Point, accuracy: f32) -> int {
	q_accuracy := f64(accuracy * f32(TO_QUAD_TOL))
	max_hypot2 := 432.0 * q_accuracy * q_accuracy
	p1x2 := cubic[1] * 3.0 - cubic[0]
	p2x2 := cubic[2] * 3.0 - cubic[3]
	d := p2x2 - p1x2
	return estimate_quads((d.x * d.x + d.y * d.y) / max_hypot2)
}

// The sixth root of `err_div`, rounded up, from 1 to `MAX_QUADS`.
@(private)
estimate_quads :: proc "contextless" (err_div: f64) -> int {
	for i in 1 ..< MAX_QUADS {
		n := f64(i)
		if err_div <= n * n * n * n * n * n {
			return i
		}
	}
	return MAX_QUADS
}

@(private = "file")
points_load :: #force_inline proc(points: [][2]f32) -> F32x8 {
	return transmute(F32x8)(^[4][2]f32)(raw_data(points[:4]))^
}

@(private = "file")
points_store :: #force_inline proc(points: [][2]f32, v: F32x8) {
	(^[4][2]f32)(raw_data(points[:4]))^ = transmute([4][2]f32)v
}

@(private = "file")
floats_store :: #force_inline proc(floats: []f32, v: F32x4) {
	(^[4]f32)(raw_data(floats[:4]))^ = transmute([4]f32)v
}

@(private = "file")
point_splat :: #force_inline proc "contextless" (p: [2]f32) -> F32x8 {
	return {p.x, p.y, p.x, p.y, p.x, p.y, p.x, p.y}
}

@(private = "file")
low_half :: #force_inline proc "contextless" (v: F32x8) -> F32x4 {
	return simd.shuffle(v, v, 0, 1, 2, 3)
}

@(private = "file")
high_half :: #force_inline proc "contextless" (v: F32x8) -> F32x4 {
	return simd.shuffle(v, v, 4, 5, 6, 7)
}

@(private = "file")
join_halves :: #force_inline proc "contextless" (low, high: F32x4) -> F32x8 {
	return simd.shuffle(low, high, 0, 1, 2, 3, 4, 5, 6, 7)
}

// `approx_parabola_integral` of a vector of 4 or 8.
@(private = "file")
approx_parabola_integral_simd :: #force_inline proc "contextless" ($L: Level, x: $T) -> T {
	D: f32 : 0.67
	D_POWI_4: f32 : 0.201_511_2
	one: f32 = 1.0
	temp := simd.sqrt(simd.sqrt(mul_add(L, T(0.25), x * x, T(D_POWI_4))))
	return x / (temp + T(one - D))
}

// `approx_parabola_inv_integral` of a vector.
@(private = "file")
approx_parabola_inv_integral_simd :: #force_inline proc "contextless" ($L: Level, x: F32x8) -> F32x8 {
	b: f32 = 0.39
	temp := simd.sqrt(mul_add(L, F32x8(0.25), x * x, F32x8(b * b)))
	return x * (F32x8(1.0 - b) + temp)
}

// Splits the cubic `cubic` into `n` quadratic curves: puts its points at every half
// of a curve into `ctx.even_pts` and `ctx.odd_pts` in turn.
@(private = "file")
eval_cubics :: #force_inline proc($L: Level, cubic: [4]kurbo.Point, n: int, ctx: ^Flatten_Ctx) {
	ctx.n_quads = n
	dt := 0.5 / f32(n)

	p0 := point_splat({f32(cubic[0].x), f32(cubic[0].y)})
	p1 := point_splat({f32(cubic[1].x), f32(cubic[1].y)})
	p2 := point_splat({f32(cubic[2].x), f32(cubic[2].y)})
	p3 := point_splat({f32(cubic[3].x), f32(cubic[3].y)})

	// p(t) is ((a*t + b)*t + c)*t + d, three multiply-adds in a row.
	coeff_a := mul_add(L, p1 - p2, F32x8(3.0), p3 - p0)
	coeff_b := mul_add(L, p1, F32x8(-2.0), p0 + p2) * F32x8(3.0)
	coeff_c := (p1 - p0) * F32x8(3.0)
	coeff_d := p0

	t := F32x8{0, 0, 2, 2, 1, 1, 3, 3} * F32x8(dt)
	t_inc := F32x8(4.0 * dt)
	for i in 0 ..< (n + 1) / 2 {
		p := mul_add(L, mul_add(L, mul_add(L, coeff_a, t, coeff_b), t, coeff_c), t, coeff_d)
		points := transmute([4][2]f32)p
		ctx.even_pts[i * 2] = points[0]
		ctx.even_pts[i * 2 + 1] = points[1]
		ctx.odd_pts[i * 2] = points[2]
		ctx.odd_pts[i * 2 + 1] = points[3]
		t += t_inc
	}
	points_store(ctx.even_pts[n:], p3)
}

// Finds how to subdivide each quadratic curve of `ctx`, and replaces the points of
// `ctx.odd_pts` on the curves with their control points.
@(private = "file")
estimate_subdiv :: #force_inline proc($L: Level, sqrt_tol: f32, ctx: ^Flatten_Ctx) {
	I32x4 :: #simd[4]i32

	for i in 0 ..< (ctx.n_quads + 3) / 4 {
		p0 := points_load(ctx.even_pts[i * 4:])
		p_onehalf := points_load(ctx.odd_pts[i * 4:])
		p2 := points_load(ctx.even_pts[i * 4 + 1:])
		x1 := mul_add(L, p_onehalf, F32x8(2.0), p0 * F32x8(-0.5))
		p1 := mul_add(L, p2, F32x8(-0.5), x1)
		points_store(ctx.odd_pts[i * 4:], p1)

		d01 := p1 - p0
		d12 := p2 - p1
		d01x := simd.shuffle(d01, d01, 0, 2, 4, 6, 0, 2, 4, 6)
		d01y := simd.shuffle(d01, d01, 1, 3, 5, 7, 1, 3, 5, 7)
		d12x := simd.shuffle(d12, d12, 0, 2, 4, 6, 0, 2, 4, 6)
		d12y := simd.shuffle(d12, d12, 1, 3, 5, 7, 1, 3, 5, 7)
		ddx := d01x - d12x
		ddy := d01y - d12y
		d02x := d01x + d12x
		d02y := d01y + d12y
		// d02x * ddy - d02y * ddx
		cross := mul_add(L, ddx, -d02y, d02x * ddy)

		x0_x2_a := join_halves(low_half(d12x), low_half(d01x)) * ddx
		x0_x2_num := mul_add(L, join_halves(low_half(d12y), low_half(d01y)), ddy, x0_x2_a)
		x0_x2 := x0_x2_num / cross
		ddx_low := low_half(ddx)
		ddy_low := low_half(ddy)
		dd_hypot := simd.sqrt(mul_add(L, ddy_low, ddy_low, ddx_low * ddx_low))
		x0 := low_half(x0_x2)
		x2 := high_half(x0_x2)
		scale := simd.abs(low_half(cross) / (dd_hypot * (x2 - x0)))
		a0_a2 := approx_parabola_integral_simd(L, x0_x2)
		a0 := low_half(a0_a2)
		da := high_half(a0_a2) - a0
		da_abs := simd.abs(da)
		sqrt_scale := simd.sqrt(scale)

		// Where x0 and x2 have different signs, the curve has its curvature's
		// maximum, a cusp.
		same_sign := simd.lanes_ge(simd.bit_or(transmute(I32x4)x0, transmute(I32x4)x2), I32x4(0))
		noncusp := da_abs * sqrt_scale
		xmin := F32x4(sqrt_tol) / sqrt_scale
		cusp := (F32x4(sqrt_tol) * da_abs) / approx_parabola_integral_simd(L, xmin)
		val_raw := simd.select(same_sign, noncusp, cusp)

		u0_u2 := approx_parabola_inv_integral_simd(L, a0_a2)
		u0 := low_half(u0_u2)
		uscale := F32x4(1.0) / (high_half(u0_u2) - u0)
		// A curve that is straight needs no subdivision.
		INFINITY :: F32x4(math.INF_F32)
		finite := simd.bit_and(simd.lanes_lt(simd.abs(val_raw), INFINITY), simd.lanes_lt(simd.abs(uscale), INFINITY))
		val := simd.select(finite, val_raw, F32x4(0.0))

		floats_store(ctx.a0[i * 4:], a0)
		floats_store(ctx.da[i * 4:], da)
		floats_store(ctx.u0[i * 4:], u0)
		floats_store(ctx.uscale[i * 4:], uscale)
		floats_store(ctx.val[i * 4:], val)
	}
}

// Writes `n` points of the quadratic curve `i` to `ctx.flattened_cubics` from
// `start` on, and up to 3 more. The first is at `x0`, and each next one is `dx`
// farther, where the whole curve is 1.
@(private = "file")
output_lines :: #force_inline proc($L: Level, ctx: ^Flatten_Ctx, i: int, x0, dx: f32, n, start: int) {
	p0 := point_splat(ctx.even_pts[i])
	p1 := point_splat(ctx.odd_pts[i])
	p2 := point_splat(ctx.even_pts[i + 1])

	x := mul_add(L, F32x8{0, 0, 1, 1, 2, 2, 3, 3}, F32x8(dx), F32x8(x0))
	da := F32x8(ctx.da[i])
	a := mul_add(L, da, x, F32x8(ctx.a0[i]))
	a_inc := F32x8(4.0 * dx) * da
	uscale := F32x8(ctx.uscale[i])
	u0 := F32x8(ctx.u0[i])

	coeff_a := mul_add(L, p1, F32x8(-2.0), p0) + p2
	coeff_b := (p1 - p0) * F32x8(2.0)
	coeff_c := p0

	for j in 0 ..< (n + 3) / 4 {
		u := approx_parabola_inv_integral_simd(L, a)
		t := (u - u0) * uscale
		p := mul_add(L, mul_add(L, coeff_a, t, coeff_b), t, coeff_c)
		points_store(ctx.flattened_cubics[start + j * 4:], p)
		a += a_inc
	}
}
