#+test
#+private file
package mln_engine

import "core:math"
import "core:math/linalg"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// The generator of the inputs that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	fraction := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + fraction * (hi - lo)
}

rng_f32 :: proc(r: ^Rng, lo, hi: f64) -> f32 {
	return f32(rng_f64(r, lo, hi))
}

rng_coordinate :: proc(r: ^Rng, wide: bool) -> i16 {
	if wide {
		return i16(u16(rng_next(r) >> 48))
	}
	return i16(rng_below(r, 17) - 8)
}

rng_point :: proc(r: ^Rng, wide: bool) -> [2]i16 {
	x := rng_coordinate(r, wide)
	y := rng_coordinate(r, wide)
	return {x, y}
}

// Free it with `delete`.
rng_ring :: proc(r: ^Rng, wide: bool) -> [dynamic][2]i16 {
	ring := make([dynamic][2]i16)
	n := rng_below(r, 8)
	for _ in 0 ..< n {
		append(&ring, rng_point(r, wide))
	}
	return ring
}

rng_vec2 :: proc(r: ^Rng) -> [2]f32 {
	x := rng_f32(r, -8.0, 8.0)
	y := rng_f32(r, -8.0, 8.0)
	return {x, y}
}

// Free it with `delete`.
rng_vec2_ring :: proc(r: ^Rng) -> [][2]f32 {
	ring := make([dynamic][2]f32)
	n := rng_below(r, 7)
	for _ in 0 ..< n {
		append(&ring, rng_vec2(r))
	}
	return ring[:]
}

rng_d_vec3 :: proc(r: ^Rng, bound: f64) -> [3]f64 {
	x := rng_f64(r, -bound, bound)
	y := rng_f64(r, -bound, bound)
	z := rng_f64(r, -bound, bound)
	return {x, y, z}
}

// FNV-1a of the results, and how many of each result there were.
Hash :: struct {
	fnv:    u64,
	counts: [3]int,
}

HASH_START :: Hash {
	fnv = 0xcbf29ce484222325,
}

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h.fnv = (h.fnv ~ (value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64 :: proc(h: ^Hash, value: f64) {
	hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

hash_bool :: proc(h: ^Hash, value: bool) {
	h.counts[int(value)] += 1
	hash_u64(h, u64(value))
}

hash_result :: proc(h: ^Hash, value: Intersection_Result) {
	h.counts[int(value)] += 1
	hash_u64(h, u64(value))
}

hash_frustum :: proc(h: ^Hash, f: ^Frustum) {
	for point in &f.points {
		for v in point {
			hash_f64(h, v)
		}
	}
	for plane in &f.planes {
		for v in plane {
			hash_f64(h, v)
		}
	}
}

expect_hash :: proc(t: ^testing.T, h, expected: Hash, loc := #caller_location) {
	testing.expectf(
		t,
		testkit.golden_hash(h.fnv, expected.fnv),
		"got %#16x, not %#16x",
		h.fnv,
		expected.fnv,
		loc = loc,
	)
	when testkit.GOLDEN_BITS {
		testing.expect_value(t, h.counts, expected.counts, loc)
	} else {
		// A box that touches a side by no more than the last bits can fall on the other one.
		for count, i in h.counts {
			testing.expectf(
				t,
				abs(count - expected.counts[i]) <= 1,
				"got %v, not %v",
				h.counts,
				expected.counts,
				loc = loc,
			)
		}
	}
}

// The expected hashes in this file are the oracle's, which draws the same
// inputs and hashes its results alike.

@(test)
port__geo__tile_geometry_intersects_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x9e3779b97f4a7c15), HASH_START
	for i in 0 ..< 20000 {
		wide := i % 4 == 0
		a := rng_ring(&r, wide)
		defer delete(a)
		b0 := rng_ring(&r, wide)
		defer delete(b0)
		b1 := rng_ring(&r, wide)
		defer delete(b1)
		b := [2][dynamic][2]i16{b0, b1}
		p := rng_point(&r, wide)
		radius := rng_f32(&r, 0.0, 20000.0 if wide else 4.0)
		hash_bool(&h, polygon_contains_point(a[:], p))
		hash_bool(&h, polygon_intersects_buffered_point(a[:], p, radius))
		hash_bool(&h, polygon_intersects_buffered_line(a[:], b0[:], radius))
		hash_bool(&h, polygon_intersects_buffered_multi_line(a[:], b[:], radius))
		hash_bool(&h, polygon_intersects_polygon(a[:], b0[:]))
		hash_bool(&h, polygon_intersects_multi_polygon(a[:], b[:]))
	}
	expect_hash(t, h, {0x0608be0894c59c25, {65270, 54730, 0}})
}

@(test)
port__geo__unrounded_rings_intersect_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x2545f4914f6cdd1d), HASH_START
	for _ in 0 ..< 20000 {
		a := rng_vec2_ring(&r)
		defer delete(a, context.allocator)
		b := rng_vec2_ring(&r)
		defer delete(b, context.allocator)
		p := rng_vec2(&r)
		hash_bool(&h, ring_contains(a, p))
		hash_bool(&h, rings_cross(a, b))
		hash_bool(&h, polygons_intersect(a, b))
	}
	expect_hash(t, h, {0x645d23a5456bfb85, {43326, 16674, 0}})
}

@(test)
port__geo__point_math_matches_rust_bit_for_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0xda942042e4dd58b5), HASH_START
	for _ in 0 ..< 20000 {
		x := rng_f64(&r, -1e3, 1e3)
		y := rng_f64(&r, -1e3, 1e3)
		v := [2]f64{x, y}
		q, u := perp(v), unit(v)
		for value in ([?]f64{q.x, q.y, linalg.length(v), u.x, u.y}) {
			hash_f64(&h, value)
		}
		a := rng_point(&r, true)
		b := rng_point(&r, true)
		c_x := rng_f32(&r, -4e4, 4e4)
		c_y := rng_f32(&r, -4e4, 4e4)
		hash_f64(&h, f64(dist_sqr_i16(a, b)))
		hash_f64(&h, f64(dist_sqr_i16_f32(a, {c_x, c_y})))
		turned := rotate_i16(a, rng_f32(&r, -10.0, 10.0))
		hash_u64(&h, u64(u16(turned.x)))
		hash_u64(&h, u64(u16(turned.y)))
	}
	expect_hash(t, h, {0x96fa727bf53335ac, {}})
}

@(test)
port__geo__frustums_match_rust_bit_for_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0xaf251af3b0f025b5), HASH_START
	for i in 0 ..< 4000 {
		zoom := rng_f64(&r, 0.0, 25.0)
		world_size_ := 512.0 * support.exp2(zoom)
		fov := rng_f64(&r, 0.2, 1.5)
		aspect := rng_f64(&r, 0.3, 3.0)
		near := rng_f64(&r, 0.1, 10.0)
		far := near + rng_f64(&r, 100.0, 5000.0)
		center := -rng_f64(&r, 50.0, 800.0)
		pitch := rng_f64(&r, 0.0, 1.5)
		bearing := rng_f64(&r, -4.0, 4.0)
		x := -rng_f64(&r, 0.0, 1.0) * world_size_
		y := -rng_f64(&r, 0.0, 1.0) * world_size_
		proj := glam.opengl_perspective(fov, aspect, near, far)
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, -1.0, 1.0}))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({0.0, 0.0, center}))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_x(pitch))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_z(bearing))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({x, y, 0.0}))
		inv, invertible := glam.d_mat4_try_inverse(proj)
		if !invertible {
			hash_u64(&h, 1)
			continue
		}
		direction := rng_d_vec3(&r, 1.0)
		horizon_w := rng_f64(&r, -2000.0, 2000.0)
		horizon: Maybe([4]f64)
		if i % 3 == 0 {
			horizon = [4]f64{direction.x, direction.y, direction.z, horizon_w}
		}
		f := frustum_from_inv_proj_matrix(&inv, world_size_, zoom, i % 2 == 0, horizon)
		m := frustum_from_inv_proj_matrix_metres(&inv, world_size_, zoom)
		hash_frustum(&h, &f)
		hash_frustum(&h, &m)
		camera := rng_d_vec3(&r, 10.0)
		pushed := frustum_with_far_plane_pushed(&f, rng_f64(&r, 0.0, 20.0), camera)
		hash_frustum(&h, &pushed)
		// From one of the frustum's own points, so that boxes meet it.
		points := f.points
		for j in 0 ..< 8 {
			from := linalg.lerp(points[j], points[(j + 3) % 8], rng_f64(&r, 0.0, 1.0))
			size := rng_f64(&r, 0.0, 1.0) * linalg.length(points[4] - points[6])
			extent := linalg.abs(rng_d_vec3(&r, 0.5)) * size
			if j % 2 == 0 {
				extent.z = 0.0
			}
			aabb := Bounding_Volumes_Aabb {
				min = from - extent * 0.5,
				max = from + extent * 0.5,
			}
			for frustum in ([?]^Frustum{&f, &m, &pushed}) {
				hash_result(&h, frustum_intersects(frustum, &aabb))
				hash_result(&h, frustum_intersects_precise(frustum, &aabb, false))
				hash_result(&h, frustum_intersects_precise(frustum, &aabb, true))
			}
			for v in bounding_volumes_aabb_distance_xyz(&aabb, camera) {
				hash_f64(&h, v)
			}
		}
	}
	expect_hash(t, h, {0x6620986c9e3a9e70, {128607, 158269, 1124}})
}

@(test)
port__geo__insets_and_focus_have_their_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan, infinity := math.nan_f64(), math.INF_F64
	zero := Edge_Insets {
		top    = 0,
		left   = 0,
		bottom = 0,
		right  = 0,
	}
	testing.expect(t, edge_insets_is_valid(&zero))
	insets := Edge_Insets {
		top    = 1,
		left   = 2,
		bottom = 3,
		right  = 4,
	}
	testing.expect(t, edge_insets_is_valid(&insets))
	sides := [4]f64{insets.top, insets.left, insets.bottom, insets.right}
	testing.expect_value(t, sides, [4]f64{1, 2, 3, 4})
	for value in ([?]f64{-1, -5e-324, nan, infinity, -infinity}) {
		for side in 0 ..< 4 {
			sides = {1, 2, 3, 4}
			sides[side] = value
			invalid := Edge_Insets {
				top    = sides[0],
				left   = sides[1],
				bottom = sides[2],
				right  = sides[3],
			}
			testing.expectf(t, !edge_insets_is_valid(&invalid), "%v at side %d", value, side)
		}
	}
	testing.expect_value(t, edge_insets_add(insets, {10, 20, 30, 40}), Edge_Insets{11, 22, 33, 44})
	edge_insets_add_assign(&insets, {-1, -1, -1, -1})
	testing.expect_value(t, insets, Edge_Insets{0, 1, 2, 3})

	for focus in ([?]Focus{{0, 0}, {1, 1}, {0, 1}, Focus{1, 0}, FOCUS_DEFAULT}) {
		testing.expectf(t, focus_is_valid(focus), "%v", focus)
	}
	for value in ([?]f64{-5e-324, 1.0000000000000002, nan, infinity}) {
		testing.expectf(t, !focus_is_valid({value, 0.5}), "x %v", value)
		testing.expectf(t, !focus_is_valid({0.5, value}), "y %v", value)
	}
	testing.expect_value(t, FOCUS_DEFAULT, Focus{0.5, 0.5})
	testing.expect_value(t, world_size(2), 1024)
	testing.expect_value(t, M2PI, 6.283185307179586)
}

// Free it with `delete`.
rng_grid_ring :: proc(r: ^Rng) -> [][2]f32 {
	ring := make([dynamic][2]f32)
	n := rng_below(r, 5)
	for _ in 0 ..< n {
		append(&ring, rng_grid_corner(r))
	}
	return ring[:]
}

rng_grid_corner :: proc(r: ^Rng) -> [2]f32 {
	x := f32(rng_below(r, 5))
	y := f32(rng_below(r, 5))
	return {x, y}
}

// Rings with corners on a small grid, whose edges meet at corners and lie on
// one line, and distances equal to the radius.
@(test)
port__geo__ties_fall_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x71c94d2b90ae33f7), HASH_START
	for _ in 0 ..< 40000 {
		a := rng_grid_ring(&r)
		defer delete(a, context.allocator)
		b := rng_grid_ring(&r)
		defer delete(b, context.allocator)
		p := rng_grid_corner(&r)
		hash_bool(&h, ring_contains(a, p))
		hash_bool(&h, rings_cross(a, b))
		c_ := rng_ring(&r, false)
		defer delete(c_)
		q := rng_point(&r, false)
		radius := f32(rng_below(&r, 6))
		hash_bool(&h, polygon_intersects_buffered_point(c_[:], q, radius))
		hash_bool(&h, polygon_intersects_buffered_line(c_[:], {q}, radius))
		point := rng_point(&r, true)
		turned := rotate_i16(point, rng_f32(&r, -10.0, 10.0))
		hash_u64(&h, u64(u16(turned.x)))
		hash_u64(&h, u64(u16(turned.y)))
	}
	expect_hash(t, h, {0x5c6ecab33d9fabf7, {125140, 34860, 0}})
}

// Cameras over the unit sphere, whose far planes the horizon pulls in, boxes
// a hair from touching a frustum, and cameras on its far plane.
@(test)
port__geo__horizons_and_touching_boxes_match_rust_bit_for_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x3b5d07c1e86fa429), HASH_START
	for i in 0 ..< 4000 {
		height := 1.0 + rng_f64(&r, 0.01, 3.0)
		pitch := 0.0 if i % 4 == 0 else rng_f64(&r, 0.0, 1.2)
		fov := rng_f64(&r, 0.2, 1.5)
		aspect := rng_f64(&r, 0.3, 3.0)
		proj := glam.opengl_perspective(fov, aspect, 0.01, 20.0)
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_x(pitch))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_z(rng_f64(&r, -4.0, 4.0)))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({0.0, 0.0, -height}))
		inv, invertible := glam.d_mat4_try_inverse(proj)
		testing.expect(t, invertible)
		scale := rng_f64(&r, 0.5, 3.0)
		f := frustum_from_inv_proj_matrix(&inv, 1.0, 0.0, i % 2 == 0, [4]f64{0.0, 0.0, scale, -scale / height})
		hash_frustum(&h, &f)
		pushed := frustum_with_far_plane_pushed(&f, 0.5, f.points[4 + i % 4])
		hash_frustum(&h, &pushed)

		// The footprint of a camera straight above `x` spans `x` +- 5.
		x := f64(rng_below(&r, 1 << 25))
		proj = glam.opengl_perspective(math.PI / 2.0, 1.0, 0.1, 100.0)
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, -1.0, 1.0}))
		proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({-x, 0.0, -5.0}))
		inv, invertible = glam.d_mat4_try_inverse(proj)
		testing.expect(t, invertible)
		f = frustum_from_inv_proj_matrix(&inv, 1.0, 0.0, false, nil)
		off := rng_f64(&r, -2.0, 2.0) * 1e-12 * x
		for sides in ([2][2]f64{{5.0, 6.0}, {4.0, 5.0}}) {
			aabb := Bounding_Volumes_Aabb {
				min = {x + sides[0] + off, -1.0, 0.0},
				max = {x + sides[1] + off, 1.0, 0.0},
			}
			hash_result(&h, frustum_intersects(&f, &aabb))
			hash_result(&h, frustum_intersects_precise(&f, &aabb, false))
		}
	}
	expect_hash(t, h, {0x2dfade9f3d9b5cdb, {5942, 7014, 3044}})
}
