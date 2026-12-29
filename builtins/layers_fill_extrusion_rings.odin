package mln_builtins

@(require) import "core:c/libc" // feature: layer-fill-extrusion
@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion

// The fill extrusions' rings: where the tile's clip cut them, and their
// corners rounded by `fill-extrusion-rounded-corner-distance`.

when FEATURE_LAYER_FILL_EXTRUSION {
	// Whether all of `ring` lies beyond one edge of the tile, in its buffer.
	@(private, require_results)
	is_entirely_outside :: proc(ring: [][2]i16) -> bool {
		west, east, north, south := true, true, true, true
		for p in ring {
			west &= p.x < 0
			east &= i32(p.x) > mln_style.EXTENT
			north &= p.y < 0
			south &= i32(p.y) > mln_style.EXTENT
		}
		return west || east || north || south
	}

	// Replaces each corner of the rings of `polygon` with an arc whose ends
	// lie `corner_distance` tile units from the corner along its edges, or 20%
	// of the shorter edge if that is less, in steps of at most 30°.
	//
	// Corners that turn by less than 5° or nearly reverse stay sharp, and so
	// do corners on a line the tile was clipped at: the neighbouring tile cuts
	// the feature elsewhere, and the two halves have to meet. The vertices are
	// rounded to whole tile units, dropping any that then repeat the one
	// before, since arcs finer than a unit would triangulate into spikes. A
	// ring with fewer than three distinct vertices, before or after rounding,
	// is kept as it is. Closed rings stay closed.
	//
	// Returns memory from `allocator`; free it with
	// `mln_style.tile_feature_geometry_collection_destroy`.
	@(private, require_results)
	round_polygon_corners :: proc(
		polygon: ^mln_style.Tile_Feature_Geometry_Collection,
		corner_distance: f64,
		allocator := context.allocator,
	) -> mln_style.Tile_Feature_Geometry_Collection {
		rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(polygon.rings), allocator)
		for ring in polygon.rings {
			append(&rings, round_ring(ring[:], corner_distance, allocator))
		}
		return {rings = rings}
	}

	// `ring` with its corners rounded. Returns memory from `allocator`.
	@(private = "file", require_results)
	round_ring :: proc(
		ring: [][2]i16,
		corner_distance: f64,
		allocator := context.allocator,
	) -> mln_style.Geometry_Coordinates {
		closed := len(ring) > 1 && ring[0] == ring[len(ring) - 1]
		vertex_count := len(ring) - 1 if closed else len(ring)
		if vertex_count < 3 {
			return slice.clone_to_dynamic(ring, allocator)
		}

		rounded := make([dynamic][2]f64, 0, vertex_count * 4, allocator)
		defer delete(rounded)
		previous_is_boundary := is_boundary_edge(ring[vertex_count - 1], ring[0])
		for i in 0 ..< vertex_count {
			previous := ring[(i + vertex_count - 1) % vertex_count]
			corner := ring[i]
			next := ring[(i + 1) % vertex_count]
			next_is_boundary := is_boundary_edge(corner, next)
			if previous_is_boundary || next_is_boundary {
				append(&rounded, ([2]f64)(corner))
			} else {
				append_round_corner(&rounded, previous, corner, next, corner_distance)
			}
			previous_is_boundary = next_is_boundary
		}

		// Halves round up. The arcs lie within the corners they replace, so they
		// fit an i16.
		half_up :: proc(v: f64) -> i16 {
			return support.saturating_cast(i16, support.floor(v + 0.5))
		}
		snapped := make(mln_style.Geometry_Coordinates, 0, len(rounded) + 1, allocator)
		for exact in rounded {
			p := [2]i16{half_up(exact.x), half_up(exact.y)}
			if len(snapped) == 0 || snapped[len(snapped) - 1] != p {
				append(&snapped, p)
			}
		}
		for len(snapped) > 1 && snapped[0] == snapped[len(snapped) - 1] {
			pop(&snapped)
		}
		if len(snapped) < 3 {
			delete(snapped)
			return slice.clone_to_dynamic(ring, allocator)
		}
		if closed {
			first := snapped[0]
			append(&snapped, first)
		}
		return snapped
	}

	// Appends to `ring` the arc that replaces `corner`, between `previous` and
	// `next`, or the corner itself when it is too shallow or too sharp to
	// round.
	@(private = "file")
	append_round_corner :: proc(ring: ^[dynamic][2]f64, previous, corner, next: [2]i16, corner_distance: f64) {
		MAX_EDGE_FRACTION :: f64(0.2)

		c := ([2]f64)(corner)
		a := ([2]f64)(previous) - c
		b := ([2]f64)(next) - c
		len_a, len_b := libc.hypot(a.x, a.y), libc.hypot(b.x, b.y)
		if len_a == 0.0 || len_b == 0.0 {
			append(ring, c)
			return
		}
		ua, ub := a / len_a, b / len_b

		dot := linalg.dot(ua, ub)
		if abs(dot) > math.cos(mln_style.deg2rad(5.0)) {
			append(ring, c)
			return
		}

		r := support.min_num(support.min_num(corner_distance, len_a * MAX_EDGE_FRACTION), len_b * MAX_EDGE_FRACTION)
		tangent_a, tangent_b := c + ua * r, c + ub * r

		// The arc's center lies on the bisector, r / cos(θ/2) from the corner.
		bisector := ua + ub
		to_center := r / math.sqrt(support.midpoint(1.0, dot)) / libc.hypot(bisector.x, bisector.y)
		center := c + bisector * to_center

		// Rotates tangent A around the center onto tangent B, the short way.
		from, to := tangent_a - center, tangent_b - center
		sweep := libc.atan2(linalg.cross(from, to), linalg.dot(from, to))
		// The epsilon keeps rounding error from adding a step at a multiple of 30°.
		steps := max(support.saturating_cast(i32, support.ceil(abs(sweep) / (f64(math.PI) / f64(6.0)) - 1e-6)), 2)
		for step in 0 ..= steps {
			sin, cos := support.sin_cos(sweep * f64(step) / f64(steps))
			append(ring, [2]f64{center.x + cos * from.x - sin * from.y, center.y + sin * from.x + cos * from.y})
		}
	}
}
