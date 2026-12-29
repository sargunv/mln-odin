package mln_third_party_vello_common

import "core:math"
import "core:math/linalg"

import "mln:support"
import kurbo "mln:third_party/kurbo"

// The farthest that a flattened path is from the curves: 0.25. Its square root
// is the constant, as `sqrt` isn't one.
@(private)
SQRT_TOL :: 0.5
@(private)
TOL :: SQRT_TOL * SQRT_TOL
@(private)
TOL_2 :: TOL * TOL

// A directed line segment, in pixels.
Line :: struct {
	p0, p1: [2]f32,
}

// Replaces `lines` with those of the filled path `path`, transformed by `affine`.
// Curves become lines within `TOL` of them. A path that has a NaN is ill-defined
// and has no lines.
//
// A subpath that isn't closed is closed with a line to its first point. But the
// lines may not be closed loops, as those that don't change what is inside
// `cull_bbox` are left out. The winding number of a point sums the lines on its
// left, so only those that cross the box or are left of it matter:
//
//                       * * * * *                              *
//                     *         *                            *
//        ---------- * -----     *           ---------- * -----
//        |        *░░░░░░░|     *           |        *░░░░░░░|
//        |      *░░░░░░░░░|     *           |      *░░░░░░░░░|
//        |    *░░░░░░░░░░░|     *           |    *░░░░░░░░░░░|
//        |  *░░░░░░░░░░░░░|     *           |  *░░░░░░░░░░░░░|
//        |*░░░░░░░░░░░░░░░|     *           |*░░░░░░░░░░░░░░░|
//       *|░░░░░░░░░░░░░░░░|     *          *|░░░░░░░░░░░░░░░░|
//     *  |░░░░░░░░░░░░░░░░|     *        *  |░░░░░░░░░░░░░░░░|
//     *  ------------------     *        *  ------------------
//     *                         *        *
//     * * * * * * * * * * * * * *        *
//
// Closing the lines on the right again would change the shape in the box.
@(private)
flatten_fill :: proc(
	level: Level,
	path: []kurbo.Path_El,
	affine: kurbo.Affine,
	lines: ^[dynamic]Line,
	ctx: ^Flatten_Ctx,
	cull_bbox: Rect_U16,
) {
	clear(lines)
	clear(&ctx.flattened_cubics)
	if len(path) == 0 {
		return
	}
	first, has_start := path[0].(kurbo.Move_To)
	if !has_start {
		return
	}

	// The top of the box is that of its row of strips. A nearly horizontal line
	// between the two tops adds no winding to the rows below, but tiles that end
	// the strips of its own row: without them, the inside of a shape would not be
	// filled there. At the bottom there is no such need: if anything in the row
	// is to be drawn, a line above the box's bottom has tiles in it or winding
	// from the row above.
	cull := Cull_Box {
		left   = f64(cull_bbox.x0),
		top    = f64((cull_bbox.y0 / TILE_HEIGHT) * TILE_HEIGHT),
		right  = f64(cull_bbox.x1),
		bottom = f64(cull_bbox.y1),
	}

	start := kurbo.affine_apply(affine, first.p)
	last := start
	out := Line_Writer {
		lines = lines,
	}
	line_writer_move_to(&out, start)

	for el in path[1:] {
		switch el in kurbo.affine_apply_el(affine, el) {
		case kurbo.Move_To:
			if last != start && !cull_box_culls(cull, {last, start}) {
				line_writer_line_to(&out, start)
			}
			last = el.p
			start = el.p
			line_writer_move_to(&out, el.p)
		case kurbo.Line_To:
			if cull_box_culls(cull, {last, el.p}) {
				line_writer_move_to(&out, el.p)
			} else {
				line_writer_line_to(&out, el.p)
			}
			last = el.p
		case kurbo.Quad_To:
			flatten_quad(&out, cull, last, el.p1, el.p2)
			last = el.p2
		case kurbo.Curve_To:
			flatten_cubic_segment(level, ctx, &out, cull, last, el.p1, el.p2, el.p3)
			last = el.p3
		case kurbo.Close_Path:
			if last != start {
				if cull_box_culls(cull, {last, start}) {
					line_writer_move_to(&out, start)
				} else {
					line_writer_line_to(&out, start)
				}
				// What follows without a Move_To begins there.
				last = start
			}
		}
	}

	if last != start && !cull_box_culls(cull, {last, start}) {
		line_writer_line_to(&out, start)
	}
	if out.is_nan {
		clear(lines)
	}
}

// Appends the lines between the points that it is given.
@(private = "file")
Line_Writer :: struct {
	lines:  ^[dynamic]Line,
	p0:     [2]f32,
	is_nan: bool, // Whether a point so far had a NaN.
}

@(private = "file")
line_writer_move_to :: proc(self: ^Line_Writer, p: kurbo.Point) {
	self.is_nan |= math.is_nan(p.x) || math.is_nan(p.y)
	self.p0 = {f32(p.x), f32(p.y)}
}

@(private = "file")
line_writer_line_to :: proc(self: ^Line_Writer, p: kurbo.Point) {
	self.is_nan |= math.is_nan(p.x) || math.is_nan(p.y)
	p1 := [2]f32{f32(p.x), f32(p.y)}
	append(self.lines, Line{self.p0, p1})
	self.p0 = p1
}

@(private = "file")
Cull_Box :: struct {
	left, top, right, bottom: f64,
}

// Whether all `points` are right of the box, or all above it, or all below it. A
// segment or a curve with these control points changes nothing in the box.
@(private = "file")
cull_box_culls :: proc "contextless" (self: Cull_Box, points: []kurbo.Point) -> bool {
	right, above, below := true, true, true
	for p in points {
		right &&= p.x > self.right
		above &&= p.y < self.top
		below &&= p.y > self.bottom
	}
	return right || above || below
}

// Whether all `points` are left of the box. A curve with these control points
// gives it winding, but its shape does not matter.
@(private = "file")
cull_box_is_right_of :: proc "contextless" (self: Cull_Box, points: []kurbo.Point) -> bool {
	for p in points {
		if !(p.x < self.left) {
			return false
		}
	}
	return true
}

// Writes the quadratic Bézier curve from the writer's point `p0` to `p2`.
@(private = "file")
flatten_quad :: proc(out: ^Line_Writer, cull: Cull_Box, p0, p1, p2: kurbo.Point) {
	points := [3]kurbo.Point{p0, p1, p2}
	if cull_box_culls(cull, points[:]) {
		line_writer_move_to(out, p2)
		return
	}
	// The curve is q(t) = B0(t) p0 + B1(t) p1 + B2(t) p2, where p0 and p2 are on
	// the segment between them. So its distance from the segment is at most that
	// of p1 times B1(t) = 2 (1-t) t, whose maximum is 1/2 at t = 1/2. Both sides
	// are squared here, which saves the square root.
	distance_sq, _ := kurbo.line_nearest(p0, p2, p1)
	if cull_box_is_right_of(cull, points[:]) || distance_sq <= 4.0 * TOL_2 {
		line_writer_line_to(out, p2)
		return
	}
	params := quad_estimate_subdiv(p0, p1, p2, SQRT_TOL)
	n := max(support.saturating_cast(int, support.ceil(0.5 / SQRT_TOL * params.val)), 1)
	step := 1.0 / f64(n)
	for i in 1 ..< n {
		t := quad_params_subdiv_t(params, f64(i) * step)
		line_writer_line_to(out, kurbo.quad_bez_eval(p0, p1, p2, t))
	}
	line_writer_line_to(out, p2)
}

// Writes the cubic Bézier curve from the writer's point `p0` to `p3`.
@(private = "file")
flatten_cubic_segment :: proc(
	level: Level,
	ctx: ^Flatten_Ctx,
	out: ^Line_Writer,
	cull: Cull_Box,
	p0, p1, p2, p3: kurbo.Point,
) {
	points := [4]kurbo.Point{p0, p1, p2, p3}
	if cull_box_culls(cull, points[:]) {
		line_writer_move_to(out, p3)
		return
	}
	// As for the quadratic curve, the distance from the segment p0 p3 is at most
	// B1(t) + B2(t) = 3 ((1-t) t^2 + (1-t)^2 t) times the larger of those of p1
	// and p2, and the factor's maximum is 3/4 at t = 1/2.
	distance_sq_1, _ := kurbo.line_nearest(p0, p3, p1)
	distance_sq_2, _ := kurbo.line_nearest(p0, p3, p2)
	if cull_box_is_right_of(cull, points[:]) || support.max_num(distance_sq_1, distance_sq_2) <= 16.0 / 9.0 * TOL_2 {
		line_writer_line_to(out, p3)
		return
	}
	// The cubic is flattened in `f32`, which is too coarse far from the origin,
	// so its start is the origin. A curve is then flattened in the same way
	// wherever it is.
	n := flatten_cubic(level, ctx, {{}, p1 - p0, p2 - p0, p3 - p0})
	for p in ctx.flattened_cubics[1:n] {
		line_writer_line_to(out, kurbo.Point{f64(p.x), f64(p.y)} + p0)
	}
	// The end point itself, so that the subpath stays watertight.
	line_writer_line_to(out, p3)
}

// An approximation of the integral of (1 + 4x^2) ^ -0.25.
@(private = "file")
approx_parabola_integral :: proc "contextless" (x: f64) -> f64 {
	D :: 0.67
	D_POWI_4 :: 0.20151121000000005
	return x / (1.0 - D + math.sqrt(math.sqrt(D_POWI_4 + 0.25 * x * x)))
}

// An approximation of the inverse of the parabola integral.
@(private = "file")
approx_parabola_inv_integral :: proc "contextless" (x: f64) -> f64 {
	B :: 0.39
	return x * (1.0 - B + math.sqrt(B * B + 0.25 * x * x))
}

@(private = "file")
Flatten_Params :: struct {
	a0, a2: f64,
	u0:     f64,
	uscale: f64,
	val:    f64, // The number of subdivisions * 2 * sqrt_tol.
}

// How to subdivide the quadratic Bézier curve so that its lines are within
// `sqrt_tol` squared of it.
@(private = "file")
quad_estimate_subdiv :: proc "contextless" (p0, p1, p2: kurbo.Point, sqrt_tol: f64) -> Flatten_Params {
	// The transformation of the curve to the parabola y = x^2.
	d01 := p1 - p0
	d12 := p2 - p1
	dd := d01 - d12
	cross := linalg.cross(p2 - p0, dd)
	cross_recip := 1.0 / cross
	x0 := linalg.dot(d01, dd) * cross_recip
	x2 := linalg.dot(d12, dd) * cross_recip
	scale := abs(cross / (math.sqrt(linalg.dot(dd, dd)) * (x2 - x0)))

	a0 := approx_parabola_integral(x0)
	a2 := approx_parabola_integral(x2)
	val := 0.0
	if support.is_finite(scale) {
		da := abs(a2 - a0)
		sqrt_scale := math.sqrt(scale)
		if support.signum(x0) == support.signum(x2) {
			val = da * sqrt_scale
		} else {
			// The curve has its curvature's maximum, a cusp.
			xmin := sqrt_tol / sqrt_scale
			val = sqrt_tol * da / approx_parabola_integral(xmin)
		}
	}
	u0 := approx_parabola_inv_integral(a0)
	u2 := approx_parabola_inv_integral(a2)
	return {a0 = a0, a2 = a2, u0 = u0, uscale = 1.0 / (u2 - u0), val = val}
}

// The curve's parameter at `x`, from 0 to 1, of the way through its subdivisions.
@(private = "file")
quad_params_subdiv_t :: proc "contextless" (params: Flatten_Params, x: f64) -> f64 {
	a := params.a0 + (params.a2 - params.a0) * x
	return (approx_parabola_inv_integral(a) - params.u0) * params.uscale
}
