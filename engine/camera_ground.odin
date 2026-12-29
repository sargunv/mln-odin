package mln_engine

// Where a line of sight meets the ground a frame drew.

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// How far apart, in pixels at the zoom across the ground, a ray samples the
// ground, and the most samples it takes.
@(private = "file")
STEP_PX :: f64(4.0)
@(private = "file")
MAX_SAMPLES :: u32(512)

// How near, in pixels at the zoom across the ground, bisection brings a
// hit, in at most `MAX_BISECTIONS` steps.
@(private = "file")
BISECTION_PX :: f64(1e-3)
@(private = "file")
MAX_BISECTIONS :: u32(40)

// How far above the surface a point still counts as on it, in meters.
@(private = "file")
HIT_EPSILON :: f64(1e-6)

// How far, in meters, a ray looks past the snapshot's lowest and highest
// ground, which keeps the band open over flat ground.
@(private = "file")
BAND_PADDING :: f64(10.0)

// A point of the ground a frame drew.
@(private)
Ground_Hit :: struct {
	// Its point in the map's world square at zoom 0, Web Mercator's or a
	// registered projection's (from 0 to 1 across, y south), with x in the
	// world copy the view shows it in. On a globe's polar cap y is past 0
	// or 1.
	world:  [2]f64,
	// The height of the surface there, in meters with the terrain's
	// exaggeration (`elevation_surface_at`).
	height: f64,
}

// Its location where lng/lat maps to the world square as `mapping`,
// the map's, maps it: in the world copy of `Ground_Hit.world`
// unless `wrap_mode` wraps it, which a registered projection's world
// doesn't.
@(private, require_results)
ground_hit_location :: proc(
	self: ^Ground_Hit,
	mapping: ^mln_style.World_Mapping,
	wrap_mode: mln_style.Wrap_Mode,
) -> mln_style.Lat_Lng {
	// A finite point of the world always has a location.
	location, err := mln_style.world_mapping_unproject(mapping, &self.world, 1.0 / mln_style.TILE_SIZE_D, wrap_mode)
	if err != nil {
		return mln_style.Lat_Lng{}
	}
	return location
}

// Where the line of sight through `point`, measured from the top
// edge (y down), first enters `ground` from above, between the near and
// far planes; a line that starts under the ground finds where it next
// enters it. It samples the surface the
// frame drew (`elevation_surface_at`) every 4 pixels across the
// ground within the band of its heights, at most 512 times, which a
// long line spaces closer near the eye, and bisects the first step
// that ends under the ground. On the globe the band lies between the
// spheres of the lowest and highest heights and sea level, a point's
// height is measured up its vertical from the sea-level sphere, and the
// hit's `Ground_Hit.world` is in the world copy nearest the
// view's center; past the Mercator range, where the globe closes its
// poles at sea level, the ground is at sea level wherever the tile at
// the range's edge below it drew. Nil where the line meets no drawn
// ground, and while the view shows nothing.
@(private, require_results)
view_ground_at_pixel :: proc(
	self: ^View,
	point: ^Screen_Coordinate,
	ground: ^Elevation,
) -> (
	hit: Ground_Hit,
	ok: bool,
) {
	if view_is_globe(self) {
		return view_ground_under_on_globe(self, point, ground)
	}
	near, far := view_line_of_sight(self, point) or_return
	return view_ground_along(self, near, far, ground)
}

// The height `ground` was drawn at, at `lat_lng`, read in the world
// copy nearest the center: on the globe, past the Mercator range, the
// sea-level polar caps. Nil where no ground was drawn there, though
// the camera may stand on ground under its center that wasn't drawn
// (`elevation_at`).
@(private, require_results)
view_drawn_height_at :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng, ground: ^Elevation) -> (meters: f64, ok: bool) {
	near := view_lat_lng_near_center(self, lat_lng)
	if view_is_globe(self) && abs(near.lat) > mln_style.LATITUDE_MAX {
		return 0.0, true
	}
	world := mln_style.world_mapping_project(view_world(self), &near, 1.0 / mln_style.TILE_SIZE_D)
	return elevation_surface_at(ground, world)
}

// A line of sight on the globe, in unit-sphere space, and the ground it is
// marched to: what `march`'s `sample` captures there.
@(private = "file")
Globe_Sight :: struct {
	view:   ^View, // Borrowed: valid until the march returns.
	ground: ^Elevation, // Borrowed: valid until the march returns.
	near:   [3]f64,
	along:  [3]f64,
}

// The `sample` of `march` for the globe: the point at `t` as its Web Mercator
// point and height.
@(private = "file")
globe_sight_sample :: proc(t: f64, self: ^Globe_Sight) -> (point: [3]f64, surface: f64, ok: bool) {
	world := vertical_perspective_projection_sphere_point_to_world(self.view, self.near + self.along * t) or_return
	// A polar cap draws at sea level where the tile at the edge of
	// Web Mercator's square below it drew.
	edge := [2]f64{world.x, support.clamp_nan(world.y, 0.0, 1.0)}
	height := elevation_surface_at(self.ground, edge) or_return
	return world, height if edge.y == world.y else 0.0, true
}

// `view_ground_at_pixel` on the globe, in unit-sphere space.
@(private = "file")
view_ground_under_on_globe :: proc(
	self: ^View,
	point: ^Screen_Coordinate,
	ground: ^Elevation,
) -> (
	hit: Ground_Hit,
	ok: bool,
) {
	size := view_size(self)
	if mln_style.size_is_empty(size) {
		return {}, false
	}
	// The band holds sea level, where the globe closes its poles.
	lowest, highest := elevation_range(ground) or_return
	radius :: proc(height: f64) -> f64 {
		return 1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	}
	low := radius(support.min_num(lowest, 0.0) - BAND_PADDING)
	high := radius(support.max_num(highest, 0.0) + BAND_PADDING)

	// The line of sight from the near plane to the far plane.
	inverse := view_inverse_globe_view_projection_matrix(self)
	ndc := [2]f64{point.x / f64(size.width) * 2.0 - 1.0, 1.0 - point.y / f64(size.height) * 2.0}
	near := glam.d_mat4_project_point3(inverse, {ndc.x, ndc.y, -1.0})
	along := glam.d_mat4_project_point3(inverse, {ndc.x, ndc.y, 1.0}) - near
	if !(glam.d_vec3_is_finite(near) && glam.d_vec3_is_finite(along)) {
		return {}, false
	}

	// The stretch of it within the shell of the ground's heights: from
	// where it enters the outer sphere, or the near plane inside it, to
	// where it enters the inner sphere, or else leaves the outer one.
	outer_in, outer_out := sphere_crossings(near, along, high) or_return
	start := support.max_num(outer_in, 0.0)
	inner_in, _, crosses_inner := sphere_crossings(near, along, low)
	end := support.min_num(inner_in if crosses_inner else outer_out, 1.0)
	if start >= end {
		return {}, false
	}

	sight := Globe_Sight {
		view   = self,
		ground = ground,
		near   = near,
		along  = along,
	}
	// The ground the band spans, from the directions of its ends.
	globe_radius := view_globe_radius(self)
	from := glam.d_vec3_normalize(near + along * start)
	to := glam.d_vec3_normalize(near + along * end)
	band_px := linalg.length(from - to) * globe_radius
	return march(start, end, band_px / STEP_PX, BISECTION_PX * (end - start) / band_px, globe_sight_sample, &sight)
}

// A line above the flat map and the ground it is marched to: what `march`'s
// `sample` captures there.
@(private = "file")
Flat_Sight :: struct {
	ground: ^Elevation, // Borrowed: valid until the march returns.
	near:   [3]f64,
	along:  [3]f64,
}

// The `sample` of `march` for the flat map.
@(private = "file")
flat_sight_sample :: proc(t: f64, self: ^Flat_Sight) -> (point: [3]f64, surface: f64, ok: bool) {
	point = self.near + self.along * t
	surface = elevation_surface_at(self.ground, point.xy) or_return
	return point, surface, true
}

// Where the line from `near` to `far`, each a Web Mercator point at
// zoom 0 (x in the world copy the view shows it in) and a height in
// meters, first enters `ground` from above, as
// `view_ground_at_pixel` finds it on a line of sight,
// sampling every 4 pixels across the ground at the view's zoom. Nil
// where the line meets no drawn ground.
@(private, require_results)
view_ground_along :: proc(self: ^View, near, far: [3]f64, ground: ^Elevation) -> (hit: Ground_Hit, ok: bool) {
	lowest, highest := elevation_range(ground) or_return
	low, high := lowest - BAND_PADDING, highest + BAND_PADDING
	along := far - near

	// The stretch of the line within the band of the ground's heights.
	start, end := 0.0, 1.0
	if along.z == 0.0 {
		if near.z < low || near.z > high {
			return {}, false
		}
	} else {
		to_high, to_low := (high - near.z) / along.z, (low - near.z) / along.z
		start = support.max_num(support.min_num(to_high, to_low), 0.0)
		end = support.min_num(support.max_num(to_high, to_low), 1.0)
		if start > end {
			return {}, false
		}
	}

	sight := Flat_Sight {
		ground = ground,
		near   = near,
		along  = along,
	}
	length_px := linalg.length(along.xy) * world_size(view_scale(self))
	return march(start, end, length_px * (end - start) / STEP_PX, BISECTION_PX / length_px, flat_sight_sample, &sight)
}

// Where a line, from `start` to `end` of its parameter, first enters the
// ground from above, or next enters it where it starts under it: `sample`
// gives the line's Web Mercator point at zoom 0 and height in meters at a
// parameter, with the surface's height there, or `ok` false where no ground
// was drawn. It samples the line `steps` times, at most 512, spaced closer
// toward `start` where it would take more, and bisects the first step that
// ends under the ground to within `tolerance` of the parameter.
//
// `sample` runs up to 512 times a ray, so it is a constant proc parameter,
// which the compiler inlines; `sight` is what it reads.
@(private = "file")
march :: proc(
	start: f64,
	end: f64,
	steps: f64,
	tolerance: f64,
	$sample: proc(t: f64, sight: ^$S) -> (point: [3]f64, surface: f64, ok: bool),
	sight: ^S,
) -> (
	hit: Ground_Hit,
	ok: bool,
) {
	surface :: proc(t: f64, sight: ^S) -> (height: f64, ok: bool) {
		_, height, ok = sample(t, sight)
		return height, ok
	}
	below :: proc(t: f64, sight: ^S) -> bool {
		point, height, ok := sample(t, sight)
		return ok && point.z <= height + HIT_EPSILON
	}

	step_count := support.ceil(steps)
	samples := support.saturating_cast(u32, support.clamp_nan(step_count, 1.0, f64(MAX_SAMPLES)))
	capped := step_count > f64(MAX_SAMPLES)

	above := !below(start, sight)
	previous := start
	for i in 1 ..= samples {
		f := f64(i) / f64(samples)
		t := start + (end - start) * (f * f if capped else f)
		if !above {
			above = !below(t, sight)
		} else if below(t, sight) {
			lo, hi := previous, t
			// A line that runs straight down needs no bisection: its surface
			// doesn't change along it.
			for _ in 0 ..< MAX_BISECTIONS {
				if hi - lo <= tolerance {
					break
				}
				mid := support.midpoint(lo, hi)
				if below(mid, sight) {
					hi = mid
				} else {
					lo = mid
				}
			}
			// `hi` is under drawn ground.
			height_at :: proc(t: f64, sight: ^S) -> f64 {
				point, _, ok := sample(t, sight)
				return point.z if ok else math.nan_f64()
			}
			at, height, refined := refine(lo, hi, height_at, surface, sight)
			if !refined {
				at = hi
				height, _ = surface(hi, sight)
			}
			point, _, drawn := sample(at, sight)
			if !drawn {
				point = f64(0h7ff8_0000_0000_0000) // NaN
			}
			return Ground_Hit{world = point.xy, height = height}, true
		}
		previous = t
	}
	return {}, false
}

// Where a line from `origin` along `along` crosses the sphere of `radius`
// about the planet's center, in units of `along`: where it goes in and
// where it comes out, `ok` false where it misses.
@(private = "file")
sphere_crossings :: proc(origin, along: [3]f64, radius: f64) -> (enters, leaves: f64, ok: bool) {
	a := linalg.length2(along)
	b := linalg.dot(origin, along)
	// The line's nearest point to the center, then the half chord either side
	// of it, which stays exact where |origin| is near `radius`.
	nearest := -b / a
	closest := origin + along * nearest
	half_chord_sq := (radius * radius - linalg.length2(closest)) / a
	if math.is_nan(half_chord_sq) || half_chord_sq < 0.0 {
		return 0.0, 0.0, false
	}
	half_chord := math.sqrt(half_chord_sq)
	return nearest - half_chord, nearest + half_chord, true
}

// Where between `lo`, above the ground, and `hi`, under it, a line of heights
// `z` crosses the `surface`, taking both as straight between them, and the
// surface's height there; `ok` is false where the surface isn't drawn at `lo`
// or where it would be. `sight` is what `z` and `surface` read, as `march`'s
// `sample`.
@(private = "file")
refine :: proc(
	lo, hi: f64,
	$z: proc(t: f64, sight: ^$S) -> f64,
	$surface: proc(t: f64, sight: ^S) -> (height: f64, ok: bool),
	sight: ^S,
) -> (
	t, height: f64,
	ok: bool,
) {
	over_lo := z(lo, sight) - (surface(lo, sight) or_return)
	over_hi := z(hi, sight) - (surface(hi, sight) or_return)
	t = hi
	if over_lo > over_hi {
		t = support.clamp_nan(lo + over_lo * (hi - lo) / (over_lo - over_hi), lo, hi)
	}
	height = surface(t, sight) or_return
	return t, height, true
}
