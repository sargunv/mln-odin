#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

@(test)
camera__constraints__tests__axis_domain_step_is_continuous_invertible_and_catches_mid_bounce :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis := axis_domain_make(2.0, 22.0, 0.0, 25.5, 0.75, 0.55, ZOOM_EPS)
	z1 := axis_domain_step(axis, 22.0, 0.5)
	testing.expect(t, z1 > 22.0 && z1 < 22.75)
	testkit.expect_abs_diff_eq(t, z1 - 22.0, rubber_band(0.5, axis.d_high, axis.resistance), epsilon = 1e-12)
	z2 := axis_domain_step(axis, z1, 0.5)
	testing.expect(t, z2 > z1 && z2 < 22.75)
	testkit.expect_abs_diff_eq(t, z2 - 22.0, rubber_band(1.0, axis.d_high, axis.resistance), epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, axis_domain_step(axis, z2, -1.0), 22.0, epsilon = 1e-12)
	z_catch := axis_domain_step(axis, 22.35, 0.0)
	testkit.expect_abs_diff_eq(t, z_catch, 22.35, epsilon = 1e-9)
	testing.expect(t, axis_domain_step(axis, z_catch, 0.2) > z_catch)
}

@(test)
camera__constraints__tests__axis_domain_step_crosses_zero_smoothly_for_locked_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := math.to_radians(f64(15.0))
	axis := axis_domain_make(0.0, 0.0, -d, d, d, 0.45, BEARING_EPS)
	pos := axis_domain_step(axis, 0.0, math.to_radians(f64(20.0)))
	testing.expect(t, pos > 0.0 && pos < d)
	neg := axis_domain_step(axis, pos, math.to_radians(f64(-40.0)))
	testkit.expect_abs_diff_eq(t, neg, -rubber_band(math.to_radians(f64(20.0)), d, axis.resistance), epsilon = 1e-12)
}

grid :: proc(t: ^testing.T, spacing, offset: f64, circular: bool, loc := #caller_location) -> Periodic_Grid {
	result, ok := periodic_grid_make(spacing, offset, circular)
	testing.expect(t, ok, "a grid", loc = loc)
	return result
}

@(test)
camera__constraints__tests__periodic_grid_agrees_across_linear_and_circular_seams :: proc(t: ^testing.T) {
	testkit.begin(t)
	linear := grid(t, 1.0, 0.0, false)
	testkit.expect_abs_diff_eq(t, periodic_grid_nearest_delta(&linear, 2.3), -0.3, epsilon = 1e-12)
	expect_present(t, periodic_grid_first_after(&linear, -0.2, 2.1), 0.0)
	expect_present(t, periodic_grid_first_after(&linear, 0.0, 2.1), 1.0)
	expect_present(t, periodic_grid_first_after(&linear, 2.1, -0.2), 2.0)

	circular := grid(t, 200.0, 0.0, true)
	testkit.expect_abs_diff_eq(t, periodic_grid_nearest_delta(&circular, 350.0), 10.0, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, periodic_grid_nearest_delta(&circular, 195.0), 5.0, epsilon = 1e-12)
	expect_present(t, periodic_grid_first_after(&circular, -10.0, 210.0), 0.0)
	expect_present(t, periodic_grid_first_after(&circular, 0.0, 210.0), 200.0)
	expect_present(t, periodic_grid_first_after(&circular, 200.0, 370.0), 0.0)
	expect_present(t, periodic_grid_first_after(&circular, 360.0, 190.0), 200.0)

	near := grid(t, 119.999_999_99, 0.0, true)
	_, n, _ := periodic_grid_circular_layout(&near)
	testing.expect_value(t, n, 3.0)
	expect_present(t, periodic_grid_first_after(&near, -1.0, 361.0), 0.0)
	near_hit, near_ok := periodic_grid_first_after(&near, 360.0, 230.0)
	testing.expect(t, near_ok)
	testkit.expect_abs_diff_eq(t, near_hit, 239.999_999_98, epsilon = 1e-9)

	// Large linear offsets reduce to grid phase without skipping steps or overflowing,
	// and FMA preserves exact inclusive endpoints after phase reduction.
	huge_int := grid(t, 1.0, support.powi(f64(2.0), 60), false)
	expect_present(t, periodic_grid_first_after(&huge_int, 11.0, 13.0), 12.0)
	huge_exp := grid(t, 0.25, support.powi(f64(2.0), 1023), false)
	expect_present(t, periodic_grid_first_after(&huge_exp, 11.0, 13.0), 11.25)
	inclusive := grid(t, 0.1, 1.22, false)
	expect_present(t, periodic_grid_first_after(&inclusive, 1.2, 1.22), 1.22)

	// Circular wrapping never reports the silent starting edge, continues past it,
	// and preserves inclusive endpoint hits across 0°/360°.
	north := grid(t, 360.0, 0.0, true)
	expect_present(t, periodic_grid_first_after(&north, -0.1, 0.0), 0.0)
	tiny_circ := grid(t, 0h0000_0000_0000_0001, 0.0, true)
	hit, hit_ok := periodic_grid_first_after(&tiny_circ, 0.0, -2.0)
	testing.expect(t, hit_ok, "subnormal circular notch")
	testing.expectf(t, hit >= 358.0 && hit < 360.0, "%v", hit)
	expect_absent(t, periodic_grid_first_after(&tiny_circ, 0.0, -1e-20))
	seam := grid(t, 59.9, 300.0, true)
	expect_absent(t, periodic_grid_first_after(&seam, f64(359.9) - f64(360.0), 1.0))
	seam_hit, seam_ok := periodic_grid_first_after(&seam, f64(359.9) - f64(360.0), 60.0)
	testing.expect(t, seam_ok)
	testkit.expect_abs_diff_eq(t, seam_hit, 59.8, epsilon = 1e-12)
}

// The port__camera_geometry__* tests draw the pseudo-random inputs that the
// oracle draws, in its order, and compare the hash of the results' bits with
// the one that it printed.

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

// Mostly in the range, sometimes on its ends or not finite.
rng_wild :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	switch rng_below(r, 40) {
	case 0:
		return math.nan_f64()
	case 1:
		return math.INF_F64
	case 2:
		return math.NEG_INF_F64
	case 3:
		return 0.0
	case 4:
		return lo
	case 5:
		return hi
	}
	return rng_f64(r, lo, hi)
}

rng_d_vec3 :: proc(r: ^Rng, lo, hi: [3]f64) -> [3]f64 {
	x := rng_f64(r, lo.x, hi.x)
	y := rng_f64(r, lo.y, hi.y)
	z := rng_f64(r, lo.z, hi.z)
	return {x, y, z}
}

// FNV-1a of the results, and how many of them were there to hash.
Hash :: struct {
	fnv:   u64,
	count: int,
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

hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_f64(h, value)
	}
}

hash_maybe :: proc(h: ^Hash, v: f64, some: bool) {
	hash_u64(h, u64(some))
	if some {
		h.count += 1
		hash_f64(h, v)
	}
}

hash_text :: proc(h: ^Hash, text: string) {
	for i in 0 ..< len(text) {
		h.fnv = (h.fnv ~ u64(text[i])) * 0x100000001b3
	}
	hash_u64(h, u64(len(text)))
}

hash_mat4 :: proc(h: ^Hash, m: matrix[4, 4]f64) {
	values := glam.d_mat4_to_cols_array(m)
	hash_f64s(h, ..values[:])
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_plan :: proc(h: ^Hash, plan: Maybe(Axis_Spring_Plan)) {
	p, ok := plan.?
	hash_u64(h, u64(ok))
	if ok {
		h.count += 1
		hash_f64s(h, p.rest, p.x0, p.v0, p.phys_min, p.phys_max)
		hash_u64(h, u64(p.duration))
		hash_f64s(h, axis_spring_plan_sample(&p, 0.05, false), axis_spring_plan_sample(&p, 0.3, true))
	}
}

hash_axis :: proc(h: ^Hash, axis: Maybe(Axis_Domain)) {
	a, ok := axis.?
	hash_u64(h, u64(ok))
	if ok {
		h.count += 1
		hash_f64s(h, a.rest_min, a.rest_max, a.phys_min, a.phys_max, a.d_low, a.d_high, a.resistance)
		hash_f64s(h, a.eps.pos, a.eps.vel, a.eps.over, a.eps.wall)
	}
}

error_text :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

expect_hash :: proc(t: ^testing.T, h: Hash, fnv: u64, count: int, loc := #caller_location) {
	testing.expectf(
		t,
		testkit.golden_hash(h.fnv, fnv) && h.count == count,
		"got %#16x of %d, not %#16x of %d",
		h.fnv,
		h.count,
		fnv,
		count,
		loc = loc,
	)
}

@(test)
port__camera_geometry__periodic_grids_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x1234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 200_000 {
		spacing: f64
		switch rng_below(&r, 8) {
		case 0:
			spacing = rng_f64(&r, 0.01, 10.0)
		case 1:
			spacing = f64(1 + rng_below(&r, 120))
		case 2:
			spacing = 360.0 / f64(1 + rng_below(&r, 24))
		case 3:
			spacing = 1.0 / f64(u64(1) << uint(rng_below(&r, 60)))
		case 4:
			spacing = rng_f64(&r, 100.0, 800.0)
		case 5:
			spacing = transmute(f64)u64(1 + rng_below(&r, 5))
		case 6:
			spacing = 0.1 * f64(1 + rng_below(&r, 30))
		case:
			spacing = rng_wild(&r, 0.0, 1.0)
		}
		offset: f64
		switch rng_below(&r, 5) {
		case 0:
			offset = 0.0
		case 1:
			offset = rng_f64(&r, -400.0, 400.0)
		case 2:
			offset = transmute(f64)(u64(1023 + rng_below(&r, 1023)) << 52)
		case 3:
			offset = f64(rng_below(&r, 720)) - 360.0
		case:
			offset = rng_wild(&r, -1.0, 1.0)
		}
		circular := rng_below(&r, 2) == 0
		step := f64(rng_below(&r, 9)) - 4.0
		begin: f64
		switch rng_below(&r, 4) {
		case 0:
			begin = offset + step * spacing
		case 1:
			begin = f64(rng_below(&r, 1440)) - 720.0
		case 2:
			begin = rng_f64(&r, -800.0, 800.0)
		case:
			begin = rng_f64(&r, -0.01, 0.01)
		}
		end: f64
		switch rng_below(&r, 5) {
		case 0:
			end = begin + rng_f64(&r, -500.0, 500.0)
		case 1:
			end = begin + rng_f64(&r, -1.0, 1.0)
		case 2:
			end = begin + step * spacing
		case 3:
			end = f64(rng_below(&r, 1440)) - 720.0
		case:
			end = begin + 1e-12 * step
		}
		hash_f64(&h, periodic_grid_signed_delta(circular, begin, end))
		lattice, ok := periodic_grid_make(spacing, offset, circular)
		if !ok {
			hash_u64(&h, 0)
			continue
		}
		s, n, gap := periodic_grid_circular_layout(&lattice)
		hash_f64s(&h, s, n, gap)
		hash_f64(&h, periodic_grid_nearest_delta(&lattice, begin))
		hash_maybe(&h, periodic_grid_first_after(&lattice, begin, end))
	}
	expect_hash(t, h, 0x447a3ee974a2e459, 120157)
}

@(test)
port__camera_geometry__axis_domains_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x2234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 100_000 {
		a := rng_f64(&r, -50.0, 50.0)
		b := rng_f64(&r, -50.0, 50.0)
		lo, hi := min(a, b), max(a, b)
		if rng_below(&r, 5) == 0 {
			hi = lo
		}
		pmin := lo - rng_f64(&r, -0.5, 5.0)
		pmax := hi + rng_f64(&r, -0.5, 5.0)
		max_over := rng_f64(&r, -0.5, 4.0)
		resistance := rng_f64(&r, -0.1, 1.2)
		tolerances := [4]Axis_Tolerances{ZOOM_EPS, ANGLE_EPS, BEARING_EPS, FLAT_PAN_EPS}
		eps := tolerances[rng_below(&r, 4)]
		axis := axis_domain_make(lo, hi, pmin, pmax, max_over, resistance, eps)
		hash_axis(&h, axis)
		value := rng_wild(&r, lo - 5.0, hi + 5.0)
		hash_f64(&h, axis_domain_clamp_resting(axis, value))
		hash_f64(&h, axis_domain_clamp_physical(axis, value))
		hash_f64(&h, axis_domain_clamp_elastic(axis, value))
		x, y, z, over := axis_domain_overscroll(axis, value)
		hash_u64(&h, u64(over))
		if over {
			hash_f64s(&h, x, y, z)
		}
		hash_u64(&h, u64(axis_domain_is_overscrolled(axis, value)))
		delta := rng_f64(&r, -6.0, 6.0)
		hash_f64(&h, axis_domain_step(axis, value, delta))
		response := time.Duration(50 + rng_below(&r, 900)) * time.Millisecond
		ratios := [4]f64{0.5, 0.8, 1.0, 1.3}
		spring := Spring{response, ratios[rng_below(&r, 4)]}
		v := rng_wild(&r, -120.0, 120.0)
		hash_plan(&h, axis_domain_spring_from_release(axis, value, v, spring))
		currents := [3]f64{lo, hi, value}
		current := currents[rng_below(&r, 3)]
		hash_plan(&h, axis_domain_spring_from_wall_hit(axis, value, current, v, spring))
		bound: Maybe(Axis_Domain)
		if rng_below(&r, 4) != 0 {
			bound = axis
		}
		hash_plan(&h, coast_axis(current, v, bound, spring, eps))
	}
	expect_hash(t, h, 0x43863bd1b7f0b029, 262520)
}

@(test)
port__camera_geometry__camera_poses_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x3234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 100_000 {
		position := rng_d_vec3(&r, {-1.0, 0.0, 0.0}, {2.0, 1.0, 1.0})
		roll, pitch: f64
		if rng_below(&r, 4) != 0 {
			roll = rng_f64(&r, -3.2, 3.2)
		}
		if rng_below(&r, 4) != 0 {
			pitch = rng_f64(&r, -1.6, 1.6)
		}
		bearing := rng_f64(&r, -7.0, 7.0)
		pose := camera_pose_from_angles(position, roll, pitch, bearing)
		directions := [3][3]f64{camera_pose_forward(&pose), camera_pose_right(&pose), camera_pose_up(&pose)}
		for v in directions {
			hash_f64s(&h, v.x, v.y, v.z)
		}
		a, b, c := camera_pose_orientation_angles(&pose)
		hash_f64s(&h, a, b, c)
		forward := glam.d_vec3_normalize(rng_d_vec3(&r, -1.0, 1.0))
		up: [3]f64
		switch rng_below(&r, 4) {
		case 0:
			up = forward
		case 1:
			up = {0, 0, 1}
		case:
			up = glam.d_vec3_normalize(rng_d_vec3(&r, -1.0, 1.0))
		}
		q, ok := camera_pose_orientation_from_frame(forward, up)
		hash_u64(&h, u64(ok))
		if ok {
			h.count += 1
			hash_f64s(&h, q.x, q.y, q.z, q.w)
		}
		scale := rng_f64(&r, 1.0, 1e6)
		pixels_per_meter := rng_f64(&r, 0.0, 10.0)
		hash_mat4(&h, camera_pose_world_to_camera(&pose, scale, pixels_per_meter))
	}
	expect_hash(t, h, 0x7d24c5ff616235d4, 75002)
}

@(test)
port__camera_geometry__tile_coordinates_and_matrices_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x4234_5678_9abc_def1), HASH_START
	identity := mln_style.map_projection_identity()
	defer mln_style.map_projection_destroy(&identity)
	identity_world := mln_style.map_projection_world(&identity)
	for _ in 0 ..< 100_000 {
		world := &identity_world if rng_below(&r, 3) == 0 else &mln_style.mercator
		lat := rng_f64(&r, -90.0, 90.0)
		lon := rng_f64(&r, -400.0, 400.0)
		lat_lng := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		zoom: f64
		if rng_below(&r, 3) == 0 {
			zoom = f64(rng_below(&r, 23))
		} else {
			zoom = rng_f64(&r, 0.0, 22.0)
		}
		c := tile_coordinate_from_lat_lng(zoom, &lat_lng, world)
		hash_f64s(&h, c.p.x, c.p.y, c.z)
		to := tile_coordinate_zoom_to(&c, rng_f64(&r, -1.0, 24.0))
		hash_f64s(&h, to.p.x, to.p.y, to.z)
		z := u8(rng_below(&r, 23))
		x := u32(rng_below(&r, 1 << z))
		y := u32(rng_below(&r, 1 << z))
		wrap := i16(rng_below(&r, 5)) - 2
		tile := Unwrapped_Tile_ID{wrap, mln_style.canonical_tile_id_make(z, x, y)}
		tiles := f64(u64(1) << z)
		px := (f64(x) + rng_f64(&r, -3.0, 5.0)) / tiles + f64(wrap)
		py := (f64(y) + rng_f64(&r, -3.0, 5.0)) / tiles
		place := Tile_Coordinate_Point{px, py}
		g := tile_coordinate_to_geometry_coordinate(tile, &place)
		hash_u64(&h, u64(u16(g.x)))
		hash_u64(&h, u64(u16(g.y)))
		coords := mercator_tile_coords(tile)
		hash_f64s(&h, coords.x, coords.y, coords.z, coords.w)
		m := mercator_tile_matrix(tile, rng_f64(&r, 1.0, 1e6))
		hash_mat4(&h, m)
		point_x := rng_f64(&r, -100.0, 9000.0)
		point_y := rng_f64(&r, -100.0, 9000.0)
		point := [2]f64{point_x, point_y}
		data := PROJECTION_DATA_DEFAULT
		data.main_matrix = m
		height := rng_f64(&r, -10.0, 100.0)
		p := projection_project_tile_point(.Mercator, &data, tile, &point, height)
		testing.expect(t, p == projection_drawn_tile_point(.Mercator, &data, tile, &point, height))
		hash_f64s(&h, p.point.x, p.point.y, p.signed_distance_from_camera)
		width := u32(rng_below(&r, 5000))
		rows := u32(rng_below(&r, 5000))
		extent := Logical_Extent {
			size         = mln_style.Size{width, rows},
			scale_factor = rng_wild(&r, -0.1, 4.0),
		}
		size, ok := logical_extent_physical_size(&extent)
		hash_u64(&h, u64(size.width) << 32 | u64(size.height) if ok else 1 << 40)
	}
	expect_hash(t, h, 0xb5364fc7b3bced79, 0)
}

// A planar world that doesn't wrap, half as large as its square. Free it with
// `mln_style.world_mapping_destroy`, or give it away.
local_world :: proc() -> mln_style.World_Mapping {
	crs := mln_style.crs_identity()
	crs.meters_per_unit = 0.5
	crs.valid_bounds.min.x = -60.0
	crs.valid_bounds.max.y = 45.0
	shared := support.arc_create(crs, mln_style.crs_destroy)
	return mln_style.world_mapping_make(shared)
}

random_projection :: proc(r: ^Rng) -> View_Projection {
	transition := rng_f64(r, -0.2, 1.2)
	switch rng_below(r, 6) {
	case 0:
		return view_projection_vertical_perspective()
	case 1:
		blend, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			transition,
		)
		fmt.assertf(err == nil, "a blend")
		return blend
	case 2:
		blend, err := view_projection_between(
			mln_style.map_projection_mercator(),
			mln_style.map_projection_vertical_perspective(),
			transition,
		)
		fmt.assertf(err == nil, "a blend")
		return blend
	case 3:
		return view_projection_planar(local_world())
	}
	return view_projection_mercator()
}

@(test)
port__camera_geometry__projection_definitions_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := HASH_START
	debug_text :: proc(p: ^View_Projection) -> string {
		b := strings.builder_make(context.temp_allocator)
		view_projection_debug_format(&b, p)
		return strings.to_string(b)
	}
	// The registered projection, or the default.
	registered :: proc(registry: ^mln_style.Style_Registry, name: string) -> mln_style.Map_Projection {
		projection := mln_style.style_registry_projection(registry, name)
		if projection == nil {
			return mln_style.map_projection_mercator()
		}
		return mln_style.map_projection_clone(projection)
	}
	names := [6]string{"mercator", "vertical-perspective", "globe", "identity", "test.local", "missing"}
	for with_builtins in ([2]bool{false, true}) {
		projections := [3]mln_style.Map_Projection {
			mln_style.map_projection_identity(),
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
		}
		registry := mln_style.style_registry_make(nil, {}, {}, {}, projections[:3 if with_builtins else 1])
		defer mln_style.style_registry_destroy(&registry)
		for from in names {
			for to in names {
				for transition in ([5]f64{0.0, 0.25, 1.0, 1.5, math.nan_f64()}) {
					for zoom in ([3]f64{0.0, 11.25, 13.0}) {
						definition := mln_style.projection_definition_between(from, to, transition)
						defer mln_style.projection_definition_destroy(&definition)
						if p, err := view_projection_from_definition(&definition, zoom, &registry); err == nil {
							defer view_projection_destroy(&p)
							h.count += 1
							hash_text(&h, debug_text(&p))
							d := view_projection_definition(&p)
							defer mln_style.projection_definition_destroy(&d)
							hash_text(&h, mln_style.projection_name_as_str(&d.from))
							hash_text(&h, mln_style.projection_name_as_str(&d.to))
							hash_f64(&h, d.transition)
							hash_f64(&h, p.transition)
							hash_text(&h, mln_style.world_mapping_name(view_projection_world(&p)))
							default := view_projection_default()
							hash_u64(&h, u64(view_projection_equal(&p, &default)))
							hash_f64(&h, view_projection_globe_transition(&p))
						} else {
							hash_text(&h, error_text(err))
						}
						blend, err := view_projection_between(
							registered(&registry, from),
							registered(&registry, to),
							transition,
						)
						if err == nil {
							hash_text(&h, debug_text(&blend))
							view_projection_destroy(&blend)
						} else {
							hash_text(&h, error_text(err))
						}
					}
				}
			}
		}
	}
	expect_hash(t, h, 0x09f5050b6a44d828, 162)
}

@(test)
port__camera_geometry__projection_zooms_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x5234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 50_000 {
		p := random_projection(&r)
		defer view_projection_destroy(&p)
		zoom := Mercator_Zoom(rng_f64(&r, -4.0, 25.0))
		lat := rng_f64(&r, -90.0, 90.0)
		other := rng_f64(&r, -90.0, 90.0)
		apparent := view_projection_apparent_zoom(&p, zoom, lat)
		hash_f64(&h, f64(apparent))
		hash_f64(&h, f64(view_projection_zoom_for_apparent(&p, apparent, other)))
		ground := view_projection_ground_zoom(&p, apparent)
		hash_f64(&h, f64(ground))
		hash_f64(&h, f64(view_projection_apparent_for_ground(&p, ground)))
		hash_f64(&h, view_projection_zoom_delta_for_latitudes(&p, lat, other))
		hash_f64(&h, view_projection_globe_transition(&p))
		hash_f64(&h, mercator_zoom_to_scale(zoom))
		hash_f64(&h, f64(mercator_zoom_from_scale(mercator_zoom_to_scale(zoom))))
	}
	expect_hash(t, h, 0x145938f0f2667a7f, 0)
}

random_insets :: proc(r: ^Rng, bound: f64) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, bound)
	left := rng_f64(r, 0.0, bound)
	bottom := rng_f64(r, 0.0, bound)
	right := rng_f64(r, 0.0, bound)
	return Edge_Insets{top = top, left = left, bottom = bottom, right = right}
}

random_view :: proc(r: ^Rng) -> View {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = random_projection(r)
	params.size.width = u32(rng_below(r, 1500))
	params.size.height = u32(rng_below(r, 1500))
	params.padding = random_insets(r, 400.0)
	orientations := [4]North_Orientation{.Upwards, .Rightwards, .Downwards, .Leftwards}
	params.north_orientation = orientations[rng_below(r, 4)]
	params.pose = random_pose(r, false)
	return view_make(params)
}

random_pose :: proc(r: ^Rng, wild: bool) -> Pose {
	draw := rng_wild if wild else rng_f64
	x := draw(r, 0.0, 1.0)
	y := draw(r, 0.0, 1.0)
	center_x := draw(r, -1.5, 1.5)
	center_y := draw(r, -0.6, 0.6)
	center_altitude := draw(r, -100.0, 3000.0)
	zoom := draw(r, -2.0, 24.0)
	bearing := draw(r, -4.0, 4.0)
	pitch := draw(r, -0.5, 1.6)
	roll := draw(r, -1.0, 1.0)
	fov := draw(r, 0.0, 3.0)
	return Pose {
		focus = Focus{x, y},
		center_point = {center_x, center_y},
		center_altitude = center_altitude,
		scale = support.exp2(zoom),
		bearing = bearing,
		pitch = pitch,
		roll = roll,
		fov = fov,
	}
}

random_limits :: proc(r: ^Rng) -> Camera_Limits {
	limits := camera_limits_default()
	if rng_below(r, 3) != 0 {
		a := rng_f64(r, -88.0, 88.0)
		b := rng_f64(r, -88.0, 88.0)
		west := rng_f64(r, -200.0, 180.0)
		spans := [4]f64{0.001, 1.0, 40.0, 400.0}
		span := spans[rng_below(r, 4)]
		east := west + rng_f64(r, 0.0, span)
		north := support.clamp_nan(a + b * span / 90.0, -90.0, 90.0) if span < 10.0 else b
		limits.bounds = mln_style.lat_lng_bounds_hull(
			mln_style.lat_lng_saturating(a, west, .Unwrapped),
			mln_style.lat_lng_saturating(north, east, .Unwrapped),
		)
	}
	modes := [4]Constrain_Mode{.None, .Height_Only, .Width_And_Height, .Screen}
	limits.constrain_mode = modes[rng_below(r, 4)]
	least := rng_f64(r, 0.0, 12.0)
	limits.min_zoom = 0.0 if rng_below(r, 2) == 0 else least
	limits.max_zoom = limits.min_zoom + rng_f64(r, 0.0, 25.5 - limits.min_zoom)
	if rng_below(r, 2) == 0 {
		limits.min_pitch = rng_f64(r, 0.0, 40.0)
	}
	if rng_below(r, 2) == 0 {
		limits.max_pitch = rng_f64(r, limits.min_pitch, 89.0)
	}
	bearing := rng_f64(r, -180.0, 180.0)
	min_zoom := rng_f64(r, 0.0, 20.0)
	switch rng_below(r, 4) {
	case 0:
		limits.bearing = Bearing_Limit_Free{}
	case 1:
		limits.bearing = Bearing_Limit_Locked{bearing}
	case 2:
		limits.bearing = Bearing_Limit_Locked_Below{min_zoom, bearing}
	}
	if rng_below(r, 3) == 0 {
		limits.elasticity.pan = AXIS_ELASTICITY_NONE
	}
	if rng_below(r, 3) == 0 {
		limits.elasticity.zoom = AXIS_ELASTICITY_NONE
	}
	if rng_below(r, 3) == 0 {
		limits.elasticity.pitch = AXIS_ELASTICITY_NONE
	}
	if rng_below(r, 3) == 0 {
		limits.elasticity.bearing = AXIS_ELASTICITY_NONE
	}
	return limits
}

random_regime :: proc(r: ^Rng) -> Regime {
	regimes := [4]Regime{.Resting, .Resting, .Elastic, .Physical_Only}
	return regimes[rng_below(r, 4)]
}

random_regimes :: proc(r: ^Rng) -> Axis_Regimes {
	pan := random_regime(r)
	zoom := random_regime(r)
	pitch := random_regime(r)
	bearing := random_regime(r)
	return {pan, zoom, pitch, bearing}
}

@(test)
port__camera_geometry__camera_domains_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x6234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 60_000 {
		current := random_view(&r)
		defer view_destroy(&current)
		limits := random_limits(&r)
		projection: View_Projection
		if rng_below(&r, 2) == 0 {
			projection = view_projection_clone(&view_params(&current).projection)
		} else {
			projection = random_projection(&r)
		}
		defer view_projection_destroy(&projection)
		world := view_projection_world(&projection)
		world_box := mln_style.world_mapping_valid_world_box(world)
		if bounds, ok := &limits.bounds.?; ok {
			b := mln_style.world_mapping_lng_lat_box_to_world_box(world, bounds)
			if abs(b.min.x) < math.INF_F64 &&
			   abs(b.min.y) < math.INF_F64 &&
			   abs(b.max.x) < math.INF_F64 &&
			   abs(b.max.y) < math.INF_F64 {
				world_box = b
			}
		}
		domain := camera_domain_make(&limits, &projection, world_box, &current)
		regimes := random_regimes(&r)
		if rng_below(&r, 3) == 0 {
			regimes = axis_regimes_merge(regimes, random_regimes(&r))
		}
		hash_u64(&h, u64(axis_regimes_is_elastic(regimes)) | u64(axis_regimes_has_physical_only(regimes)) << 1)
		hash_f64(&h, f64(camera_domain_min_zoom(&domain)))
		hash_maybe(&h, camera_domain_screen_floor(&domain))
		latitude := rng_f64(&r, -90.0, 90.0)
		longitude := rng_f64(&r, -400.0, 400.0)
		place := mln_style.lat_lng_saturating(latitude, longitude, .Unwrapped)
		requested := Mercator_Zoom(rng_f64(&r, -1.0, 24.0))
		relax := rng_below(&r, 2) == 0
		hash_axis(&h, camera_domain_zoom(&domain, latitude, relax))
		ground := Ground_Zoom(rng_f64(&r, 0.0, 20.0))
		hash_axis(&h, camera_domain_pitch(&domain, ground))
		hash_axis(&h, camera_domain_bearing_lock_axis(&domain))
		hash_f64(&h, camera_domain_trial_pitch(&domain, rng_wild(&r, -0.5, 2.0)))
		hash_lat_lng(&h, camera_domain_bounds_copy(&domain, place))
		latch: Maybe(Bearing_Latch)
		if rng_below(&r, 2) == 0 {
			l: Bearing_Latch
			bearing_latch_set(&l, rng_below(&r, 3) != 0)
			latch = l
		}
		hash_maybe(&h, camera_domain_bearing(&domain, ground, latch))
		space := camera_domain_pan(&domain, requested, latitude)
		ua, va := pan_space_axes(space, &domain, regimes)
		hash_axis(&h, ua)
		hash_axis(&h, va)
		u, v, has_coords := pan_space_coords(space, world, &place)
		hash_u64(&h, u64(has_coords))
		if has_coords {
			hash_f64s(&h, u, v)
			hash_lat_lng(&h, pan_space_unproject(space, world, u + 1.0, v - 1.0))
			eu, ev := pan_space_eps(space)
			vu := rng_f64(&r, -900.0, 900.0)
			vv := rng_f64(&r, -900.0, 900.0)
			plan := Pan_Spring_Plan {
				space = space,
				u     = coast_axis(u, vu, ua, SPRING_DEFAULT, eu),
				v     = coast_axis(v, vv, va, SPRING_DEFAULT, ev),
			}
			pan_spring_plan_shift_longitude(&plan, 360.0)
			hash_u64(&h, u64(pan_spring_plan_duration(&plan)))
			hash_lat_lng(&h, pan_spring_plan_sample(&plan, world, 0.1, false))
			hash_lat_lng(&h, pan_spring_plan_rest_center(&plan, world))
		}
		zoom := camera_domain_screen_zoom(&domain, requested, regimes)
		hash_f64(&h, f64(zoom))
		options: Camera_Options
		if rng_below(&r, 2) == 0 {
			options.center = place
		}
		if rng_below(&r, 2) == 0 {
			options.anchor = Screen_Coordinate{1.0, 2.0}
		}
		if rng_below(&r, 3) == 0 {
			x := rng_f64(&r, -0.2, 1.2)
			y := rng_f64(&r, 0.0, 1.0)
			options.focus = Focus{x, y}
		}
		planned, ok := camera_domain_plan_screen(&domain, &options, requested, zoom, regimes)
		hash_u64(&h, u64(ok))
		if ok {
			hash_lat_lng(&h, planned)
		}
		hash_u64(&h, u64(options.center != nil) | u64(options.anchor != nil) << 1)
		if center, has_center := options.center.?; has_center {
			hash_lat_lng(&h, center)
		}
		wild := rng_below(&r, 4) == 0
		pose := random_pose(&r, wild)
		intent: Zoom_Intent = Zoom_Intent_Absolute{}
		if rng_below(&r, 2) != 0 {
			intent = Apparent_Zoom(rng_f64(&r, -2.0, 24.0))
		}
		hash_pose(&h, camera_domain_constrain_pose(&domain, pose, intent, regimes, latch))
	}
	expect_hash(t, h, 0x2134ea6f9b0b7220, 305540)
}

hash_pose :: proc(h: ^Hash, p: Pose) {
	hash_f64s(h, p.focus.x, p.focus.y, p.center_point.x, p.center_point.y, p.center_altitude)
	hash_f64s(h, p.scale, p.bearing, p.pitch, p.roll, p.fov)
}

@(test)
port__camera_geometry__map_view_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0x7234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 50_000 {
		projection := random_projection(&r)
		lat := rng_f64(&r, -90.0, 90.0)
		lon := rng_f64(&r, -400.0, 400.0)
		view := Map_View {
			camera = CAMERA_DEFAULT,
			extent = Logical_Extent{size = {800, 600}, scale_factor = 2.0},
			viewport = VIEWPORT_DEFAULT,
			projection = projection,
		}
		defer map_view_destroy(&view)
		camera := &view.camera
		camera.center = mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		camera.center_altitude = rng_f64(&r, -100.0, 1000.0)
		camera.focus.x = rng_f64(&r, 0.0, 1.0)
		camera.focus.y = rng_f64(&r, 0.0, 1.0)
		camera.zoom = rng_f64(&r, -4.0, 25.0)
		camera.bearing = rng_f64(&r, -400.0, 400.0)
		camera.pitch = rng_f64(&r, -90.0, 90.0)
		camera.roll = rng_f64(&r, -180.0, 180.0)
		camera.fov = rng_f64(&r, 0.0, 151.0)
		view.viewport.padding = random_insets(&r, 100.0)
		switch rng_below(&r, 30) {
		case 0:
			camera.center_altitude = math.nan_f64()
		case 1:
			camera.zoom = 26.0
		case 2:
			camera.pitch = 181.0
		case 3:
			camera.focus.x = -0.1
		case 4:
			view.viewport.padding.left = -1.0
		case 5:
			view.viewport.frustum_offset.top = math.nan_f64()
		case 6:
			view.extent.scale_factor = 0.0
		case 7:
			view.extent.size.width = 0
		case 8:
			view.viewport.camera_projection = camera_projection_oblique(math.nan_f64(), 0.0)
		case 9:
			view.viewport.camera_projection = camera_projection_oblique(0.0, -1.0)
		}
		state, err := map_view_to_state(&view)
		if err != nil {
			hash_text(&h, error_text(err))
			continue
		}
		defer transform_state_destroy(&state)
		h.count += 1
		params := view_params(&state.view)
		hash_pose(&h, params.pose)
		hash_f64s(&h, params.padding.left, params.padding.top)
		hash_u64(&h, u64(view_projection_equal(&params.projection, &view.projection)))
		hash_u64(&h, u64(camera_projection_is_oblique(params.camera_projection)))
		options := camera_options_from_camera(view.camera)
		zoom, _ := options.zoom.?
		hash_f64(&h, zoom)
		hash_u64(&h, u64(bearing_latch_from_state(&state).locked))
	}
	expect_hash(t, h, 0xf6b02f9e0c847ab5, 32029)
}

// A locked bearing stays locked for a quarter of a zoom level past its limit,
// and a zoom stretched below the least one counts as that one when the zoom is
// elastic.
@(test)
port__camera_geometry__a_bearing_latch_holds_past_its_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	below := Bearing_Limit(Bearing_Limit_Locked_Below{min_zoom = 5.0, bearing = 30.0})
	free, locked: Bearing_Latch
	bearing_latch_set(&locked, true)
	Case :: struct {
		ground:       f64,
		free, locked: Maybe(f64),
	}
	for c in ([]Case{{4.9, 30.0, 30.0}, {5.0, nil, 30.0}, {5.2, nil, 30.0}, {5.25, nil, nil}}) {
		ground := Ground_Zoom(c.ground)
		degrees, holds := bearing_latch_eval_at(free, below, ground)
		actual: Maybe(f64) = degrees if holds else nil
		testing.expect_value(t, actual, c.free)
		degrees, holds = bearing_latch_eval_at(locked, below, ground)
		actual = degrees if holds else nil
		testing.expect_value(t, actual, c.locked)
	}
	always := Bearing_Limit(Bearing_Limit_Locked{bearing = -7.0})
	expect_present(t, bearing_latch_eval_at(free, always, Ground_Zoom(20.0)), -7.0)
	never := Bearing_Limit(Bearing_Limit_Free{})
	expect_absent(t, bearing_latch_eval_at(locked, never, Ground_Zoom(0.0)))

	view := Map_View {
		camera = CAMERA_DEFAULT,
		extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = view_projection_mercator(),
	}
	defer map_view_destroy(&view)
	view.camera.zoom = 4.0
	view.camera.fov = 40.0
	shown, err := map_view_to_state(&view)
	testing.expect(t, err == nil)
	defer transform_state_destroy(&shown)
	limits := camera_limits_widest()
	limits.min_zoom = 6.0
	limits.bearing = below
	params := view_params_clone(view_params(&shown.view))
	state := transform_state_from_parts(params, &limits)
	defer transform_state_destroy(&state)
	latch := bearing_latch_from_state(&state)
	testing.expect(t, latch.locked)
	expect_present(t, bearing_latch_latch(&latch, &state, false), 30.0)
	testing.expect(t, latch.locked)
	expect_absent(t, bearing_latch_latch(&latch, &state, true))
	testing.expect(t, !latch.locked)
	bearing_latch_sync(&latch, &state)
	testing.expect(t, latch.locked)
}

// Release springs are empty only without a pan and every scalar.
@(test)
port__camera_geometry__release_springs_are_empty_without_a_plan :: proc(t: ^testing.T) {
	testkit.begin(t)
	springs: Release_Springs
	testing.expect(t, release_springs_is_empty(&springs))
	for i in 0 ..< len(springs.scalars) {
		springs = {}
		springs.scalars[i] = Axis_Spring_Plan{}
		testing.expectf(t, !release_springs_is_empty(&springs), "scalar %d", i)
	}
	springs = {
		pan = Pan_Spring_Plan{},
	}
	testing.expect(t, !release_springs_is_empty(&springs))
}
