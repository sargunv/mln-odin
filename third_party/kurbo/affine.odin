package mln_third_party_kurbo

// A 2D affine transform. With the coefficients `(a, b, c, d, e, f)` it is the
// matrix
//
//     | a c e |
//     | b d f |
//     | 0 0 1 |
//
// that a point, as a column, is multiplied by.
Affine :: distinct [6]f64

AFFINE_IDENTITY :: Affine{1, 0, 0, 1, 0, 0}

// A scale of its own for each axis.
affine_scale_non_uniform :: proc "contextless" (s_x, s_y: f64) -> Affine {
	return {s_x, 0, 0, s_y, 0, 0}
}

// A translation by the vector `p`.
affine_translate :: proc "contextless" (p: Point) -> Affine {
	return {1, 0, 0, 1, p.x, p.y}
}

// The transform that does `b` first and then `a`.
affine_mul :: proc "contextless" (a, b: Affine) -> Affine {
	return {
		a[0] * b[0] + a[2] * b[1],
		a[1] * b[0] + a[3] * b[1],
		a[0] * b[2] + a[2] * b[3],
		a[1] * b[2] + a[3] * b[3],
		a[0] * b[4] + a[2] * b[5] + a[4],
		a[1] * b[4] + a[3] * b[5] + a[5],
	}
}

// The point `p`, transformed.
affine_apply :: proc "contextless" (self: Affine, p: Point) -> Point {
	return {self[0] * p.x + self[2] * p.y + self[4], self[1] * p.x + self[3] * p.y + self[5]}
}

// The path element `el`, transformed.
affine_apply_el :: proc "contextless" (self: Affine, el: Path_El) -> Path_El {
	switch el in el {
	case Move_To:
		return Move_To{affine_apply(self, el.p)}
	case Line_To:
		return Line_To{affine_apply(self, el.p)}
	case Quad_To:
		return Quad_To{affine_apply(self, el.p1), affine_apply(self, el.p2)}
	case Curve_To:
		return Curve_To{affine_apply(self, el.p1), affine_apply(self, el.p2), affine_apply(self, el.p3)}
	case Close_Path:
	}
	return el
}
