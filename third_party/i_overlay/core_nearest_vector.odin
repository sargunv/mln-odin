package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// Picks, among vectors leaving the center `c`, the one nearest to the target
// vector `va` by rotation in a given direction.
@(private)
Nearest_Vector :: struct {
	c:               i_float.Int_Point, // center
	va:              i_float.Int_Vector, // our target vector
	vb:              i_float.Int_Vector, // nearest vector to Va by specified rotation
	ab_more_180:     bool, // is angle between Va and Vb more than 180 degrees
	best_id:         int,
	rotation_factor: i64, // +1 for clockwise, -1 for counterclockwise
}

// Starts with `b` (id `best_id`) as the nearest vector to `a`, both from
// `center`, rotating clockwise when `clockwise`.
@(private)
nearest_vector_make :: proc(center, a, b: i_float.Int_Point, best_id: int, clockwise: bool) -> Nearest_Vector {
	va := i_float.int_point_sub(a, center)
	vb := i_float.int_point_sub(b, center)
	cross := i_float.int_vector_cross_product(va, vb)
	return {
		c = center,
		va = va,
		vb = vb,
		ab_more_180 = cross >= 0 if clockwise else cross <= 0,
		best_id = best_id,
		rotation_factor = 1 if clockwise else -1,
	}
}

// Offers the vector to `p` (id `id`), keeping it when it is nearer to `va`
// than the best so far.
@(private)
nearest_vector_add :: proc(self: ^Nearest_Vector, p: i_float.Int_Point, id: int) {
	vp := i_float.int_point_sub(p, self.c)
	ap_more_180 := i_float.int_vector_cross_product(self.va, vp) * self.rotation_factor >= 0

	if self.ab_more_180 == ap_more_180 {
		if i_float.int_vector_cross_product(vp, self.vb) * self.rotation_factor < 0 {
			self.vb = vp
			self.best_id = id
		}
	} else if self.ab_more_180 {
		self.ab_more_180 = false
		self.vb = vp
		self.best_id = id
	}
}
