package mln_third_party_font_types

// A transformation matrix.
//
// This is a column-major 3x2 affine matrix with the following
// representation:
//
// ```none
// | xx xy dx |
// | yx yy dy |
// ```
// with the basis vectors `(xx, yx)`, `(xy, yy)` and the translation
// `(dx, dy)`.
//
// Transformation of the point `(x, y)` is applied as follows:
// ```none
// x' = xx * x + xy * y + dx
// y' = yx * x + yy * y + dy
// ```
//
// Our matrices are typically considered to be _right-handed_, meaning that
// positive angles apply counter-clockwise rotations and the rotation matrix
// for angle a is:
// ```none
// | cos(a) -sin(a) 0 |
// | sin(a)  cos(a) 0 |
// ```
//
// Matrix multiplication chains transforms in _right to left_ order meaning
// that for `C = A * B`, matrix `C` will apply `B` and then `A`.
//
// Its default is `matrix_identity(T)`, not the zero value.
Matrix :: struct($T: typeid) {
	xx: T,
	yx: T,
	xy: T,
	yy: T,
	dx: T,
	dy: T,
}

// Creates a new matrix from an array of elements in the order
// `[xx, yx, xy, yy, dx, dy]`.
matrix_from_elements :: #force_inline proc(elements: [6]$T) -> Matrix(T) {
	return {xx = elements[0], yx = elements[1], xy = elements[2], yy = elements[3], dx = elements[4], dy = elements[5]}
}

// Returns the elements as an array in the order
// `[xx, yx, xy, yy, dx, dy]`.
matrix_elements :: #force_inline proc(self: ^Matrix($T)) -> [6]T {
	return {self.xx, self.yx, self.xy, self.yy, self.dx, self.dy}
}

// Maps `Matrix(T)` to `Matrix(U)` by applying a function to each element.
matrix_map :: #force_inline proc(self: Matrix($T), f: proc(x: T) -> $U) -> Matrix(U) {
	self := self
	elements := matrix_elements(&self)
	mapped: [6]U
	for e, i in elements {
		mapped[i] = f(e)
	}
	return matrix_from_elements(mapped)
}

// The identity matrix.
matrix_identity :: #force_inline proc($T: typeid) -> Matrix(T) {
	return {
		xx = matrix_element_one(T),
		yx = matrix_element_zero(T),
		xy = matrix_element_zero(T),
		yy = matrix_element_one(T),
		dx = matrix_element_zero(T),
		dy = matrix_element_zero(T),
	}
}

// Applies the matrix to the given coordinates.
matrix_transform :: proc(self: ^Matrix($T), x, y: T) -> (T, T) {
	return element_mul(self.xx, x) + element_mul(self.xy, y) + self.dx,
		element_mul(self.yx, x) + element_mul(self.yy, y) + self.dy
}

// The matrix that applies `rhs` and then `self`.
matrix_mul :: proc(self, rhs: Matrix($T)) -> Matrix(T) {
	return {
		xx = element_mul(self.xx, rhs.xx) + element_mul(self.xy, rhs.yx),
		yx = element_mul(self.yx, rhs.xx) + element_mul(self.yy, rhs.yx),
		xy = element_mul(self.xx, rhs.xy) + element_mul(self.xy, rhs.yy),
		yy = element_mul(self.yx, rhs.xy) + element_mul(self.yy, rhs.yy),
		dx = element_mul(self.xx, rhs.dx) + element_mul(self.xy, rhs.dy) + self.dx,
		dy = element_mul(self.yx, rhs.dx) + element_mul(self.yy, rhs.dy) + self.dy,
	}
}

matrix_mul_assign :: proc(self: ^Matrix($T), rhs: Matrix(T)) {
	self^ = matrix_mul(self^, rhs)
}

// Applies the matrix to the given point.
matrix_mul_point :: proc(self: Matrix($T), rhs: Point(T)) -> Point(T) {
	self := self
	x, y := matrix_transform(&self, rhs.x, rhs.y)
	return {x, y}
}

// A matrix takes its zero and its one from the proc groups
// `matrix_element_zero` and `matrix_element_one`, which hold the procs below,
// and calculates with `+` and `element_mul`.

// impl(MatrixElement)
fixed_one :: #force_inline proc($T: typeid) -> T where T == Fixed {
	return FIXED_ONE
}

// impl(MatrixElement)
fixed_zero :: #force_inline proc($T: typeid) -> T where T == Fixed {
	return FIXED_ZERO
}

// impl(MatrixElement)
f32_one :: #force_inline proc($T: typeid) -> T where T == f32 {
	return 1.0
}

// impl(MatrixElement)
f32_zero :: #force_inline proc($T: typeid) -> T where T == f32 {
	return 0.0
}
