package mln_third_party_glam

// The dot product of two 4-lane vectors, summed pairwise, `(x + y) + (z + w)`,
// as aarch64's `vaddvq_f32` does. This rounds the same on every target.
@(private, require_results)
dot4 :: proc "contextless" (lhs, rhs: [4]f32) -> f32 {
	x2_y2_z2_w2 := lhs * rhs
	return (x2_y2_z2_w2.x + x2_y2_z2_w2.y) + (x2_y2_z2_w2.z + x2_y2_z2_w2.w)
}
