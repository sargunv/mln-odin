package mln_builtins

import "base:runtime"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Cuts features to the band between two lines parallel to an axis, and
// wraps them around the antimeridian or cuts them at the world's edges.
//
// `AXIS`, a constant first parameter, is `X` or `Y`.

// The parts of `features` between `k1` and `k2` on `AXIS`. `min_` and `max_`
// bound all of them on that axis: if they lie inside, `owned` is false,
// `clipped` is nil and the parts are `features` themselves. A part of a polygon
// keeps the polygon whole beside it (`Polygon.whole`) if that is less than
// `whole_under` across, both ways, and has at most `WHOLE_POLYGON_POINTS`
// points. With `line_metrics`, each piece of a cut line becomes a feature of
// its own, so that each has its own metrics.
//
// `clipped` is memory from `allocator`; free each feature with
// `feature_destroy`, then the list.
@(private, require_results)
tile_clip :: proc(
	$AXIS: int,
	features: []Feature,
	k1, k2: f64,
	min_, max_: f64,
	whole_under: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> (
	clipped: [dynamic]Feature,
	owned: bool,
) {
	if min_ >= k1 && max_ < k2 {
		return nil, false
	}
	if max_ < k1 || min_ >= k2 {
		return make([dynamic]Feature, allocator), true
	}

	clipped = make([dynamic]Feature, 0, len(features), allocator)
	for &feature in features {
		low, high := bbox_range(AXIS, feature.bbox)
		if low >= k1 && high < k2 {
			append(&clipped, feature_clone(&feature, allocator))
			continue
		}
		if high < k1 || low >= k2 {
			continue
		}

		switch &parts in feature.geometry {
		case Geometry_Points:
			points: Parts(Vertex)
			for p in parts_slice(&parts) {
				if k := vertex_get(AXIS, p); k1 <= k && k <= k2 {
					parts_push(&points, p, allocator)
				}
			}
			append_part(&clipped, points, &feature)
		case Geometry_Lines:
			pieces: Parts(Line)
			for &line_ in parts_slice(&parts) {
				clip_line(AXIS, &line_, k1, k2, line_metrics, &pieces, allocator)
			}
			if !line_metrics {
				append_part(&clipped, pieces, &feature)
				continue
			}
			for piece in parts_slice(&pieces) {
				append_part(&clipped, parts_of_one(piece), &feature)
			}
			parts_destroy(&pieces)
		case Geometry_Polygons:
			polygons: Parts(Polygon)
			for &polygon in parts_slice(&parts) {
				if part, ok := clip_polygon(AXIS, &polygon, k1, k2, whole_under, allocator); ok {
					parts_push(&polygons, part, allocator)
				}
			}
			append_part(&clipped, polygons, &feature)
		}
	}
	return clipped, true
}

// Appends the feature of `geometry`, a part of `feature`'s, to `clipped`, if it
// has points. Takes ownership of `geometry`, from the allocator of `clipped`.
@(private = "file")
append_part :: proc(clipped: ^[dynamic]Feature, geometry: Geometry, feature: ^Feature) {
	allocator := clipped.allocator
	id := mln_style.identifier_clone(&feature.id, allocator)
	properties := support.arc_clone(feature.properties)
	if part, ok := feature_make(geometry, properties, id, feature.height_mode, allocator); ok {
		append(clipped, part)
	}
}

// What `tile_clip` returned for `features`, owned: clones of them if it
// borrowed them.
@(private = "file", require_results)
owned_features :: proc(
	clipped: [dynamic]Feature,
	owned: bool,
	features: []Feature,
	allocator: runtime.Allocator,
) -> [dynamic]Feature {
	if owned {
		return clipped
	}
	cloned := make([dynamic]Feature, 0, len(features), allocator)
	for &feature in features {
		append(&cloned, feature_clone(&feature, allocator))
	}
	return cloned
}

// Appends the pieces of `line` between `k1` and `k2` to `pieces`, which are
// pushed with `allocator`, as the pieces' points come from it.
@(private)
clip_line :: proc(
	$AXIS: int,
	line: ^Line,
	k1, k2: f64,
	line_metrics: bool,
	pieces: ^Parts(Line),
	allocator := context.allocator,
) {
	points := line.points[:]
	if len(points) < 2 {
		return
	}
	last := points[len(points) - 1]
	piece := make([dynamic]Vertex, allocator)
	start, start_offset := line.start, line.offset
	// How far along the whole line `a` is.
	distance := line.start
	offset := line.offset
	previous: Maybe([2]f64)

	for i in 1 ..< len(points) {
		a, b := points[i - 1], points[i]
		ak, bk := vertex_get(AXIS, a), vertex_get(AXIS, b)
		segment: f64
		if line_metrics {
			// A piece starting within this segment must include all
			// earlier turns, even those outside the tile's buffer.
			if normal, ok := glam.d_vec2_try_normalize({a.y - b.y, b.x - a.x}); ok {
				if before, turns := previous.?; turns {
					turn := turn_make(before, normal)
					offset += turn_offset_distance(&turn)
				}
				previous = normal
			}
			segment = vertex_distance(a, b, line.height_scale)
		}

		if ak < k1 || ak > k2 {
			// Outside: the segment may enter at the edge it comes from. When
			// it ends on that edge, `b` starts the piece.
			k := k1 if ak < k1 else k2
			if (ak < k1 && bk >= k1) || (ak > k2 && bk <= k2) {
				t := progress(AXIS, a, b, k)
				if bk != k {
					append(&piece, intersect(AXIS, a, b, k, t))
				}
				start = distance + segment * t
				start_offset = offset
			}
		} else if len(piece) == 0 {
			append(&piece, end(a))
			start_offset = offset
		} else {
			append(&piece, a)
		}

		// The segment may leave at either edge, entered or not.
		exit: Maybe(f64)
		if bk < k1 && ak >= k1 {
			exit = k1
		} else if bk > k2 && ak <= k2 {
			exit = k2
		}
		if k, ok := exit.?; ok {
			t := progress(AXIS, a, b, k)
			append(&piece, intersect(AXIS, a, b, k, t))
			push_piece(pieces, line, piece, start, distance + segment * t, start_offset, allocator)
			piece = make([dynamic]Vertex, allocator)
		}
		distance += segment
	}

	if k := vertex_get(AXIS, last); k1 <= k && k <= k2 {
		append(&piece, last)
	}
	// A lone point, where the line only touches the band, isn't a line.
	if len(piece) > 1 {
		push_piece(pieces, line, piece, start, distance if line_metrics else line.end, start_offset, allocator)
	} else {
		delete(piece)
	}
}

// Appends the piece of `line` that `points` are, from `start` to `end` along it.
// Takes ownership of `points`.
@(private = "file")
push_piece :: proc(
	pieces: ^Parts(Line),
	line: ^Line,
	points: [dynamic]Vertex,
	start, end, offset: f64,
	allocator: runtime.Allocator,
) {
	piece := line^
	piece.points, piece.start, piece.end, piece.offset = points, start, end, offset
	parts_push(pieces, piece, allocator)
}

// The most points of a polygon that its parts keep whole beside them: more
// than the footprint of a building has. Every tile that a polygon reaches
// into holds a copy of what its parts keep, whether or not a layer reads
// it, which a coastline's points would make costly.
@(private = "file")
WHOLE_POLYGON_POINTS :: 256

// What lies of `polygon` between `k1` and `k2`, if anything: its rings cut
// along them, with the polygon as it was before any cut, if that is less
// than `whole_under` across, both ways, and has at most
// `WHOLE_POLYGON_POINTS` points. Returns memory from `allocator`; free it with
// `polygon_destroy`.
@(private = "file", require_results)
clip_polygon :: proc(
	$AXIS: int,
	polygon: ^Polygon,
	k1, k2: f64,
	whole_under: f64,
	allocator := context.allocator,
) -> (
	part: Polygon,
	ok: bool,
) {
	rings := make([dynamic]Ring, 0, min(len(polygon.rings), 1), allocator)
	for &ring_ in polygon.rings {
		clipped := clip_ring(AXIS, &ring_, k1, k2, allocator)
		if len(clipped.points) == 0 {
			ring_destroy(&clipped)
			continue
		}
		append(&rings, clipped)
	}
	if len(rings) == 0 {
		delete(rings)
		return {}, false
	}
	if polygon.cut {
		whole: ^Whole
		if polygon.whole != nil && whole_is_under(polygon.whole.bbox, whole_under) {
			whole = support.arc_clone(polygon.whole)
		}
		return {rings = rings, cut = true, whole = whole}, true
	}
	bbox := BBOX_EMPTY
	if len(polygon.rings) > 0 {
		for v in polygon.rings[0].points {
			bbox_extend(&bbox, {min = vertex_coord(v), max = vertex_coord(v)})
		}
	}
	// A polygon between the lines is all there still.
	low, high := bbox_range(AXIS, bbox)
	if low >= k1 && high <= k2 {
		return {rings = rings}, true
	}
	points := 0
	for ring_ in polygon.rings {
		points += len(ring_.points)
	}
	whole: ^Whole
	if points <= WHOLE_POLYGON_POINTS && whole_is_under(bbox, whole_under) {
		whole_rings := make([dynamic]Ring, 0, len(polygon.rings), allocator)
		for &ring_ in polygon.rings {
			append(&whole_rings, ring_clone(&ring_, allocator))
		}
		whole = support.arc_create(Whole{rings = whole_rings, bbox = bbox}, whole_destroy, allocator)
	}
	return {rings = rings, cut = true, whole = whole}, true
}

// What lies of `ring` between `k1` and `k2`: the ring cut along them, and
// closed. Returns memory from `allocator`; free it with `ring_destroy`.
@(private, require_results)
clip_ring :: proc($AXIS: int, ring: ^Ring, k1, k2: f64, allocator := context.allocator) -> Ring {
	points := make([dynamic]Vertex, allocator)
	// Whether the ring comes from outside and `a` is where it meets the edge.
	enters := false
	source := ring.points[:]
	if len(source) >= 2 {
		for i in 1 ..< len(source) {
			a, b := source[i - 1], source[i]
			ak, bk := vertex_get(AXIS, a), vertex_get(AXIS, b)
			if ak < k1 {
				if bk > k1 {
					append(&points, intersect(AXIS, a, b, k1, progress(AXIS, a, b, k1)))
				}
			} else if ak > k2 {
				if bk < k2 {
					append(&points, intersect(AXIS, a, b, k2, progress(AXIS, a, b, k2)))
				}
			} else {
				append(&points, end(a) if enters else a)
			}
			enters = (ak < k1 && bk == k1) || (ak > k2 && bk == k2)
			if bk < k1 && ak >= k1 {
				append(&points, intersect(AXIS, a, b, k1, progress(AXIS, a, b, k1)))
			} else if bk > k2 && ak <= k2 {
				append(&points, intersect(AXIS, a, b, k2, progress(AXIS, a, b, k2)))
			}
		}
		last := source[len(source) - 1]
		if k := vertex_get(AXIS, last); k1 <= k && k <= k2 {
			append(&points, last)
		}
	}
	if len(points) > 0 {
		first := points[0]
		if !vertex_same_position(first, points[len(points) - 1]) {
			append(&points, first)
		}
	}
	return {points = points, area = ring.area}
}

// The `whole_under` of `tile_clip` that keeps no polygon whole beside its
// parts: for a cut at the world's edges, which every tile there shares.
@(private)
NONE_WHOLE :: f64(0.0)

// `v` where cutting ends a line or makes a corner of a ring, which
// simplifying has to keep however little it mattered before.
@(private = "file", require_results)
end :: proc(v: Vertex) -> Vertex {
	v := v
	v.min_zoom = 0
	return v
}

// How far along the segment from `a` to `b` it crosses `k` on `AXIS`.
@(private = "file", require_results)
progress :: proc($AXIS: int, a, b: Vertex, k: f64) -> f64 {
	return (k - vertex_get(AXIS, a)) / (vertex_get(AXIS, b) - vertex_get(AXIS, a))
}

// The point `t` along the segment from `a` to `b`, which is `k` on `AXIS`.
@(private = "file", require_results)
intersect :: proc($AXIS: int, a, b: Vertex, k: f64, t: f64) -> Vertex {
	meters := f32(f64(a.meters) * (1.0 - t) + f64(b.meters) * t)
	when AXIS == X {
		return end(vertex_make(k, (b.y - a.y) * t + a.y, meters))
	} else {
		return end(vertex_make((b.x - a.x) * t + a.x, k, meters))
	}
}

// `features` with a copy of what lies within `buffer` (in the unit square)
// past either side of the world on the other side, so that tiles at the
// antimeridian get what crosses it.
//
// Takes ownership of `features`, whose memory came from `allocator`, as the
// result's does.
@(private, require_results)
wrap :: proc(
	features: [dynamic]Feature,
	buffer: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> [dynamic]Feature {
	features := features
	left, left_owned := tile_clip(
		X,
		features[:],
		-1.0 - buffer,
		buffer,
		-1.0,
		2.0,
		NONE_WHOLE,
		line_metrics,
		allocator,
	)
	left = owned_features(left, left_owned, features[:], allocator)
	right, right_owned := tile_clip(
		X,
		features[:],
		1.0 - buffer,
		2.0 + buffer,
		-1.0,
		2.0,
		NONE_WHOLE,
		line_metrics,
		allocator,
	)
	right = owned_features(right, right_owned, features[:], allocator)
	if len(left) == 0 && len(right) == 0 {
		delete(left)
		delete(right)
		return features
	}
	center, center_owned := tile_clip(
		X,
		features[:],
		-buffer,
		1.0 + buffer,
		-1.0,
		2.0,
		NONE_WHOLE,
		line_metrics,
		allocator,
	)

	for &f in left {
		feature_shift_x(&f, 1.0)
	}
	for &f in right {
		feature_shift_x(&f, -1.0)
	}
	merged := left
	if center_owned {
		append(&merged, ..center[:])
		delete(center)
		feature_list_destroy(&features)
	} else {
		append(&merged, ..features[:])
		delete(features)
	}
	append(&merged, ..right[:])
	delete(right)
	return merged
}

// `features` without what lies past `buffer` (in the unit square) beyond
// the world's edges on `AXIS`.
//
// Takes ownership of `features`, whose memory came from `allocator`, as the
// result's does.
@(private, require_results)
clip_to_world :: proc(
	$AXIS: int,
	features: [dynamic]Feature,
	buffer: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> [dynamic]Feature {
	features := features
	bbox := BBOX_EMPTY
	for feature in features {
		bbox_extend(&bbox, feature.bbox)
	}
	low, high := bbox_range(AXIS, bbox)
	clipped, owned := tile_clip(
		AXIS,
		features[:],
		-buffer,
		1.0 + buffer,
		low,
		high,
		NONE_WHOLE,
		line_metrics,
		allocator,
	)
	if !owned {
		return features
	}
	feature_list_destroy(&features)
	return clipped
}
