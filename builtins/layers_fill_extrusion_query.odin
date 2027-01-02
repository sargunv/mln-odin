package mln_builtins

@(require) import "base:runtime" // feature: layer-fill-extrusion
import "core:math"
import "core:math/linalg"
@(require) import "core:slice" // feature: layer-fill-extrusion
import mln_engine "mln:engine"
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
import "mln:support"
import glam "mln:third_party/glam"

// Where a query's lines of sight meet the extrusions: against the roofs and
// walls projected into the view.

// A point of an extrusion as the view shows it: in pixels from the view's
// bottom left, and how far from the camera.
@(private = "file")
Shown :: struct {
	// Its tile position before translation.
	tile:     [2]f64,
	at:       [2]f32,
	distance: f64,
}

// The query, and the parts of the tile that draw. Stack-built; never stored.
@(private = "file")
Sight :: struct {
	query:     [][2]f32, // Borrowed: valid until the query returns.
	mask:      ^mln_engine.Tile_Mask, // Borrowed: valid until the query returns.
	// The buffers that testing a face reuses, in temp memory.
	clipped:   [dynamic]Shown,
	scratch:   [dynamic]Shown,
	positions: [dynamic][2]f32,
}

// How a feature's extrusions stand. Stack-built; never stored.
@(private)
Extrusion :: struct {
	// The heights of the base and of the roof's top, in meters.
	base:        f64,
	height:      f64,
	roof:        Roof_Style,
	// The roof's height in meters, or one below 0 (`mln_style.NO_NUMBER`) for a
	// roof as high as its shape's pitch makes it.
	roof_height: f64,
	// How far the layer moves them, in tile units.
	offset:      [2]f32,
}

// The part of the tile a point's line of sight passes through between
// the base and the roof: its least corner, then its greatest. On a globe the
// line isn't straight in tile space, and over terrain each polygon stands at a
// different elevation: then, and for a query that isn't of a point or a roof
// that isn't flat, `ok` is false.
@(private = "file", require_results)
point_bounds :: proc(
	region: ^mln_engine.Query_Region,
	extrusion: ^Extrusion,
) -> (
	min_: [2]f32,
	max_: [2]f32,
	ok: bool,
) {
	if len(region.screen) != 1 {
		return
	}
	if region.ground != nil || extrusion.roof.shape != .Flat {
		return
	}
	near, far := mln_engine.view_line_of_sight(region.view, &region.screen[0]) or_return
	if !(near.z > extrusion.height && far.z < extrusion.base) {
		return
	}
	at :: proc(
		region: ^mln_engine.Query_Region,
		extrusion: ^Extrusion,
		near, far: [3]f64,
		z: f64,
	) -> (
		corner: [2]f32,
		ok: bool,
	) {
		world := linalg.lerp(near, far, (z - near.z) / (far.z - near.z))
		p := mln_engine.tile_coordinate_to_geometry_coordinate(region.projector.tile_id, &{world.x, world.y})
		for v in p {
			if v == min(i16) || v == max(i16) {
				return
			}
		}
		return ([2]f32)(p) - extrusion.offset, true
	}
	a := at(region, extrusion, near, far, extrusion.base) or_return
	b := at(region, extrusion, near, far, extrusion.height) or_return
	// Allow for truncation to tile units at both ends and rounding to
	// screen pixels in the hit test.
	pad := [2]f32{2.0, 2.0}
	return glam.vec2_min(a, b) - pad, glam.vec2_max(a, b) + pad, true
}

// What lays out roofs, whose files exist only with the layer type.
when FEATURE_LAYER_FILL_EXTRUSION {
	// Where the view shows the point `p` of the tile, moved as the layer moves
	// the extrusions, `elevation` meters up.
	@(private = "file", require_results)
	show :: proc(
		region: ^mln_engine.Query_Region,
		extrusion: ^Extrusion,
		p: mln_style.Geometry_Coordinate,
		elevation: f64,
	) -> Shown {
		size := mln_engine.view_size(region.view)
		point := ([2]f64)(p) + ([2]f64)(extrusion.offset)
		projected := mln_engine.tile_projector_project(region.projector, &point, elevation)
		return {
			tile = ([2]f64)(p),
			at = {
				(f32(projected.point.x) + 1.0) * f32(size.width) * 0.5,
				(f32(projected.point.y) + 1.0) * f32(size.height) * 0.5,
			},
			distance = projected.signed_distance_from_camera,
		}
	}

	@(private = "file", require_results)
	shown_lerp :: proc(a, b: Shown, t: f64) -> Shown {
		distance := a.distance + (b.distance - a.distance) * t
		at := linalg.lerp(([2]f64)(a.at) * a.distance, ([2]f64)(b.at) * b.distance, t) / distance
		return {tile = linalg.lerp(a.tile, b.tile, t), at = ([2]f32)(at), distance = distance}
	}

	// How far from the camera the query meets `face`, a roof triangle or a wall,
	// where the tile still draws it: infinite if it doesn't.
	@(private = "file", require_results)
	face_distance :: proc(sight: ^Sight, face: []Shown) -> f64 {
		intersect :: proc(sight: ^Sight, face: []Shown) -> f64 {
			clear(&sight.positions)
			for p in face {
				append(&sight.positions, p.at)
			}
			if len(face) >= 3 && mln_engine.polygons_intersect(sight.query, sight.positions[:]) {
				return distance(sight.query, face)
			}
			return math.INF_F64
		}
		if mln_engine.tile_mask_is_whole(sight.mask) {
			return intersect(sight, face)
		}
		nearest := f64(math.INF_F64)
		for part in mln_engine.tile_mask_parts(sight.mask) {
			clear(&sight.clipped)
			append(&sight.clipped, ..face)
			tile_bounds_clip(tile_bounds_of(part), &sight.clipped, &sight.scratch, proc(p: Shown, axis: int) -> f64 {
					return p.tile[axis]
				}, shown_lerp)
			nearest = support.min_num(nearest, intersect(sight, sight.clipped[:]))
		}
		return nearest
	}
}

when FEATURE_FILL_EXTRUSION_ROOF {
	// The distance from the camera of the nearest face that the query meets of
	// the polygon's roof, which isn't flat, and of the walls that rise to it
	// from `base` meters above its `ground`: infinite if it meets none. `ok` is false if
	// the roof is flat.
	@(private = "file", require_results)
	hit_pitched :: proc(
		region: ^mln_engine.Query_Region,
		extrusion: ^Extrusion,
		sight: ^Sight,
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		centroid: [2]i16,
		ground, base: f64,
		tessellator: ^Tessellator,
	) -> (
		distance: f64,
		ok: bool,
	) {
		laid_out := roof_style_lay_out(
			&extrusion.roof,
			polygon.rings[:],
			region.tile_id.canonical,
			centroid,
			tessellator,
		) or_return
		roof_height := laid_out_roof_pitch_height(&laid_out) if extrusion.roof_height < 0.0 else extrusion.roof_height
		roof_height = support.min_num(roof_height, support.max_num(extrusion.height - extrusion.base, 0.0))
		// At zero height an overhanging roof is its flat footprint.
		if roof_height == 0.0 && len(laid_out.roof.downward) > 0 {
			return 0, false
		}
		// The elevation of the roof `fraction` of the way up to its top.
		elevation_at :: proc(ridge, roof_height: f64, fraction: f32) -> f64 {
			return ridge - roof_height * (1.0 - f64(fraction))
		}
		ridge := ground + extrusion.height
		roof := laid_out.roof
		nearest := f64(math.INF_F64)
		for triangle in roof.triangles {
			face: [3]Shown
			for index, i in triangle {
				vertex := roof.vertices[index]
				face[i] = show(region, extrusion, vertex.at, elevation_at(ridge, roof_height, vertex.fraction))
			}
			nearest = support.min_num(nearest, face_distance(sight, face[:]))
		}
		rings := roof_rings(roof)
		for ring, rises in roof_rings_next(&rings) {
			for i in 1 ..< len(ring) {
				a, b := ring[i - 1], ring[i]
				if a == b || is_boundary_edge(a, b) {
					continue
				}
				face := [4]Shown {
					show(region, extrusion, a, elevation_at(ridge, roof_height, rises[i - 1])),
					show(region, extrusion, b, elevation_at(ridge, roof_height, rises[i])),
					show(region, extrusion, b, ground + base),
					show(region, extrusion, a, ground + base),
				}
				nearest = support.min_num(nearest, face_distance(sight, face[:]))
			}
		}
		return nearest, true
	}
}

when FEATURE_LAYER_FILL_EXTRUSION {
	// Where `region`'s query meets the extrusions of the polygons of
	// `geometry`, which stand as `extrusion` says: at the distance from the
	// camera of the nearest roof or wall it meets (`distance`). Over terrain,
	// each polygon stands on the ground under its centroid, as the layer draws
	// it, its base 10 m lower where it is at the ground. Like the layer, it has
	// no walls along the lines the tile was clipped at.
	//
	// Borrows every argument. It lays out roofs with the thread's shared
	// tessellator, so a test that calls this ends with `defer
	// support.run_thread_destructors()`.
	@(private, require_results)
	hit :: proc(
		region: ^mln_engine.Query_Region,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		extrusion: ^Extrusion,
	) -> mln_engine.Hit {
		if mln_engine.tile_mask_is_empty(region.mask) {
			return mln_engine.Hit_Miss{}
		}
		// Frees the polygons and the faces, of which a query meets many features.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		// A single feature may group buildings across the entire tile. Only
		// project the roofs and walls of footprints the ray can reach.
		polygons: []mln_style.Tile_Feature_Geometry_Collection
		if min_, max_, bounded := point_bounds(region, extrusion); bounded {
			bounds := [2][2]f32{min_, max_}
			polygons = mln_style.classify_rings_if(geometry, proc(ring: [][2]i16, bounds: ^[2][2]f32) -> bool {
					lo, hi: [2]f32 = math.INF_F32, math.NEG_INF_F32
					for p in ring {
						v := ([2]f32)(p)
						lo = glam.vec2_min(lo, v)
						hi = glam.vec2_max(hi, v)
					}
					return lo.x <= bounds[1].x && lo.y <= bounds[1].y && hi.x >= bounds[0].x && hi.y >= bounds[0].y
				}, &bounds, context.temp_allocator)
		} else {
			polygons = mln_style.classify_rings(geometry, context.temp_allocator)
		}
		if len(polygons) == 0 {
			return mln_engine.Hit_Miss{}
		}
		size := mln_engine.view_size(region.view)
		query := make([][2]f32, len(region.screen), context.temp_allocator)
		for p, i in region.screen {
			query[i] = {f32(p.x), f32(size.height) - f32(p.y)}
		}

		sight := Sight {
			query     = query,
			mask      = region.mask,
			clipped   = make([dynamic]Shown, context.temp_allocator),
			scratch   = make([dynamic]Shown, context.temp_allocator),
			positions = make([dynamic][2]f32, context.temp_allocator),
		}

		tessellator := shared_tessellator_take()
		defer shared_tessellator_put(&tessellator)
		nearest := f64(math.INF_F64)
		for &polygon in polygons {
			centroid := polygon_centroid(polygon.rings[:])
			ground := mln_engine.query_region_ground_height(region, centroid)
			base := -10.0 if region.ground != nil && extrusion.base == 0.0 else extrusion.base
			height := extrusion.height
			// A roof that isn't flat: the triangles of its surface, and the
			// walls that rise to it.
			when FEATURE_FILL_EXTRUSION_ROOF {
				if distance_, ok := hit_pitched(
					region,
					extrusion,
					&sight,
					&polygon,
					centroid,
					ground,
					base,
					&tessellator,
				); ok {
					nearest = support.min_num(nearest, distance_)
					continue
				}
			}
			bottoms := make([][]Shown, len(polygon.rings), context.temp_allocator)
			tops := make([][]Shown, len(polygon.rings), context.temp_allocator)
			for ring, r in polygon.rings {
				bottoms[r] = make([]Shown, len(ring), context.temp_allocator)
				tops[r] = make([]Shown, len(ring), context.temp_allocator)
				for p, i in ring {
					bottoms[r][i] = show(region, extrusion, p, ground + base)
					tops[r][i] = show(region, extrusion, p, ground + height)
				}
			}

			if mln_engine.tile_mask_is_whole(region.mask) {
				roof := make([][][2]f32, len(tops), context.temp_allocator)
				for top, r in tops {
					roof[r] = make([][2]f32, len(top), context.temp_allocator)
					for p, i in top {
						roof[r][i] = p.at
					}
				}
				if meets_roof(query, roof) && len(tops) != 0 {
					nearest = support.min_num(nearest, distance(query, tops[0]))
				}
			} else {
				// Clip the roof's triangles, not the footprint. A cut across
				// a courtyard can split the roof and never creates a wall.
				top := slice.concatenate(tops, context.temp_allocator)
				for triangle in tessellator_triangulate(&tessellator, polygon.rings[:]) {
					face := [3]Shown{top[triangle[0]], top[triangle[1]], top[triangle[2]]}
					nearest = support.min_num(nearest, face_distance(&sight, face[:]))
				}
			}
			for ring, r in polygon.rings {
				bottom, top := bottoms[r], tops[r]
				for i in 0 ..< len(top) {
					j := (i + 1) % len(top)
					if ring[i] == ring[j] || is_boundary_edge(ring[i], ring[j]) {
						continue
					}
					face := [4]Shown{top[i], top[j], bottom[j], bottom[i]}
					nearest = support.min_num(nearest, face_distance(&sight, face[:]))
				}
			}
		}
		if support.is_finite(nearest) {
			return nearest
		}
		return mln_engine.Hit_Miss{}
	}
}

// Whether `query` meets the roof of `rings`, an outer ring and its holes,
// as the view shows them: it meets the outer ring and doesn't lie inside a
// hole.
@(private, require_results)
meets_roof :: proc(query: [][2]f32, rings: [][][2]f32) -> bool {
	if len(rings) == 0 {
		return false
	}
	outer, holes := rings[0], rings[1:]
	if !mln_engine.polygons_intersect(query, outer) {
		return false
	}
	for hole in holes {
		inside := true
		for p in query {
			if !mln_engine.ring_contains(hole, p) {
				inside = false
				break
			}
		}
		if inside && !mln_engine.rings_cross(query, hole) {
			return false
		}
	}
	return true
}

// How far from the camera `query` meets the flat `face`: for a point, where
// its line of sight meets the face's plane, through the first corners that
// span it; for a polygon, the face's nearest corner. Infinite for a face
// with no span.
@(private = "file", require_results)
distance :: proc(query: [][2]f32, face: []Shown) -> f64 {
	if len(query) != 1 {
		nearest := f64(math.INF_F64)
		for p in face {
			nearest = support.min_num(nearest, p.distance)
		}
		return nearest
	}
	if len(face) == 0 {
		return math.INF_F64
	}
	a, rest := face[0], face[1:]
	i := 0
	for i < len(rest) && rest[i].at == a.at {
		i += 1
	}
	if i == len(rest) {
		return math.INF_F64
	}
	b := rest[i]
	// The inverse of the distance runs linearly across the view.
	from_a :: proc(a: Shown, at: [2]f32) -> [2]f64 {
		return ([2]f64)(at) - ([2]f64)(a.at)
	}
	p, ab := from_a(a, query[0]), from_a(a, b.at)
	for c_ in rest[i + 1:] {
		ac := from_a(a, c_.at)
		ab_ab, ab_ac, ac_ac := linalg.dot(ab, ab), linalg.dot(ab, ac), linalg.dot(ac, ac)
		denominator := ab_ab * ac_ac - ab_ac * ab_ac
		v := (ac_ac * linalg.dot(p, ab) - ab_ac * linalg.dot(p, ac)) / denominator
		w := (ab_ab * linalg.dot(p, ac) - ab_ac * linalg.dot(p, ab)) / denominator
		u := 1.0 - v - w
		inverse := u / a.distance + v / b.distance + w / c_.distance
		distance := 1.0 / inverse
		if support.is_finite(distance) {
			return distance
		}
	}
	return math.INF_F64
}
