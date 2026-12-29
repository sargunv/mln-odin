package mln_third_party_font_types

// Two dimensional point with a generic coordinate type.
//
// The procs work on each coordinate by itself, and use the fixed-point product
// and quotient for `Fixed` and `F26_Dot6`.
Point :: struct($T: typeid) {
	// X coordinate.
	x: T,
	// Y coordinate.
	y: T,
}

// Maps `Point(T)` to `Point(U)` by applying a function to each coordinate.
point_map :: #force_inline proc(self: Point($T), f: proc(x: T) -> $U) -> Point(U) {
	return {f(self.x), f(self.y)}
}

point_add :: #force_inline proc(self, rhs: Point($T)) -> Point(T) {
	return {self.x + rhs.x, self.y + rhs.y}
}

point_add_assign :: #force_inline proc(self: ^Point($T), rhs: Point(T)) {
	self.x += rhs.x
	self.y += rhs.y
}

point_sub :: #force_inline proc(self, rhs: Point($T)) -> Point(T) {
	return {self.x - rhs.x, self.y - rhs.y}
}

point_sub_assign :: #force_inline proc(self: ^Point($T), rhs: Point(T)) {
	self.x -= rhs.x
	self.y -= rhs.y
}

point_mul :: #force_inline proc(self, rhs: Point($T)) -> Point(T) {
	return {element_mul(self.x, rhs.x), element_mul(self.y, rhs.y)}
}

point_mul_scalar :: #force_inline proc(self: Point($T), rhs: T) -> Point(T) {
	return {element_mul(self.x, rhs), element_mul(self.y, rhs)}
}

point_mul_assign :: #force_inline proc(self: ^Point($T), rhs: Point(T)) {
	self.x = element_mul(self.x, rhs.x)
	self.y = element_mul(self.y, rhs.y)
}

point_mul_assign_scalar :: #force_inline proc(self: ^Point($T), rhs: T) {
	self.x = element_mul(self.x, rhs)
	self.y = element_mul(self.y, rhs)
}

point_div :: #force_inline proc(self, rhs: Point($T)) -> Point(T) {
	return {element_div(self.x, rhs.x), element_div(self.y, rhs.y)}
}

point_div_scalar :: #force_inline proc(self: Point($T), rhs: T) -> Point(T) {
	return {element_div(self.x, rhs), element_div(self.y, rhs)}
}

point_div_assign :: #force_inline proc(self: ^Point($T), rhs: Point(T)) {
	self.x = element_div(self.x, rhs.x)
	self.y = element_div(self.y, rhs.y)
}

point_div_assign_scalar :: #force_inline proc(self: ^Point($T), rhs: T) {
	self.x = element_div(self.x, rhs)
	self.y = element_div(self.y, rhs)
}

point_neg :: #force_inline proc(self: Point($T)) -> Point(T) {
	return {-self.x, -self.y}
}

// The fixed-point product for `Fixed` and `F26_Dot6`, else Odin's `*`. The
// other fixed-point types have no product.
@(private)
element_mul :: #force_inline proc(
	a, b: $T,
) -> T where T != F2_Dot14 &&
	T != F4_Dot12 &&
	T != F6_Dot10 &&
	T != F48_Dot16 {
	when T == Fixed {
		return fixed_mul(a, b)
	} else when T == F26_Dot6 {
		return f26_dot6_mul(a, b)
	} else {
		return a * b
	}
}

// The fixed-point quotient for `Fixed` and `F26_Dot6`, else Odin's `/`. The
// other fixed-point types have no quotient.
@(private)
element_div :: #force_inline proc(
	a, b: $T,
) -> T where T != F2_Dot14 &&
	T != F4_Dot12 &&
	T != F6_Dot10 &&
	T != F48_Dot16 {
	when T == Fixed {
		return fixed_div(a, b)
	} else when T == F26_Dot6 {
		return f26_dot6_div(a, b)
	} else {
		return a / b
	}
}
