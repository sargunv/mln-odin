package mln_third_party_i_float

import "core:fmt"
import "core:strings"

// The difference of two `Int_Point`s, exact.
//
// Widening the components does not widen their products again. Consequently,
// `int_vector_cross_product`, `int_vector_dot_product`, and
// `int_vector_sqr_length` require their intermediate products and final sum
// or difference to fit in `i64`. Vectors obtained by subtracting `Int_Point`
// values are covered by the conservative coordinate range documented on
// `Int_Point`; vectors constructed directly from arbitrary wide values are
// not.
Int_Vector :: struct {
	x: i64,
	y: i64,
}

int_vector_cross_product :: proc(self, v: Int_Vector) -> i64 {
	return self.x * v.y - self.y * v.x
}

int_vector_dot_product :: proc(self, v: Int_Vector) -> i64 {
	return self.x * v.x + self.y * v.y
}

int_vector_sqr_length :: proc(self: Int_Vector) -> u64 {
	return u64(self.x * self.x) + u64(self.y * self.y)
}

// Writes `[x, y]`.
int_vector_format :: proc(b: ^strings.Builder, self: Int_Vector) {
	fmt.sbprintf(b, "[%d, %d]", self.x, self.y)
}
