// Package glam has the vector, matrix and quaternion operations of the glam crate 0.34.3 (MIT OR Apache-2.0) whose
// results differ from those of Odin's operators and core:math/linalg: linalg divides by a length where glam multiplies by
// its reciprocal, and sums the terms of a product in another order. The procs here round exactly as glam does on aarch64,
// operation by operation, on every target. The render tests' images and the golden files pin those results to the last bit,
// so a product or a normalized vector that reaches them comes from here.
//
// The types are Odin's own: `[2]f64`, `matrix[4, 4]f64`, `quaternion256`. What is elementwise is an operator, and `dot`,
// `length`, `length2`, `distance`, `cross`, `lerp` and `abs` of a vector are linalg's, which give the same bits, but for the
// `dot` and the length of a `[4]f32`. A proc is called `<type>_<operation>`, with `d_` before the type for f64:
// `vec2_rotate`, `d_mat4_mul_mat4`.
//
// Matrices are column-major (`m[row, col]`). An Odin matrix literal is written row by row, while `d_mat4_from_cols` and its
// like take columns.
//
// Quaternions are stored `x, y, z, w`. Odin's `*` on two quaternions, or on a quaternion and a scalar, rounds differently
// and turns an infinite component into NaN: use `d_quat_mul_quat`, `d_quat_mul_f64`, `d_quat_add` and `d_quat_neg`.
package mln_third_party_glam
