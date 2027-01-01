package mln_builtins

import "core:slice"
import glam "mln:third_party/glam"

// Cuts features to the band between two lines parallel to an axis, and
// wraps them around the antimeridian or cuts them at the world's edges.
//
// `AXIS`, a constant first parameter, is `X` or `Y`.

// What `tile_clip` leaves of a pool.
@(private)
Clip_Result :: enum {
	// All of it: `out` is as it was.
	Borrowed,
	// Nothing.
	Empty,
	// What `out` holds.
	Clipped,
}

// The parts of `src` between `k1` and `k2` on `AXIS`, which `out` holds in place
// of what it held, unless they are all or none of it. `bbox` bounds the features
// of `src`, and `clipped` those of `out`. A part of a polygon
// keeps the polygon whole beside it (`Polygon.whole`) if that is less than
// `whole_under` across, both ways, and has at most `WHOLE_POLYGON_POINTS`
// points. With `line_metrics`, each piece of a cut line becomes a feature of
// its own, so that each has its own metrics.
@(private, require_results)
tile_clip :: proc(
	$AXIS: int,
	src: ^Feature_Pool,
	k1, k2: f64,
	bbox: Bbox,
	whole_under: f64,
	line_metrics: bool,
	out: ^Feature_Pool,
) -> (
	result: Clip_Result,
	clipped: Bbox,
) {
	min_, max_ := bbox_range(AXIS, bbox)
	if len(src.features) == 0 || max_ < k1 || min_ >= k2 {
		return .Empty, {}
	}
	if min_ >= k1 && max_ < k2 {
		return .Borrowed, {}
	}
	vertices, features := 0, 0
	for feature in src.features {
		low, high := bbox_range(AXIS, feature.bbox)
		if high >= k1 && low < k2 {
			features += 1
			vertices += int(feature.num_points)
		}
	}
	if features == 0 {
		return .Empty, {}
	}
	feature_pool_clear(out)
	reserve(&out.features, features)
	vertices_reserve(&out.vertices, vertices, vertices_has_heights(&src.vertices))
	clipped = clip_append(AXIS, src, k1, k2, whole_under, line_metrics, out)
	return .Empty if len(out.features) == 0 else .Clipped, clipped
}

// Appends the parts of `src` between `k1` and `k2` on `AXIS` to `out`, as
// `tile_clip` does, and returns their bounds.
@(private = "file")
clip_append :: proc(
	$AXIS: int,
	src: ^Feature_Pool,
	k1, k2: f64,
	whole_under: f64,
	line_metrics: bool,
	out: ^Feature_Pool,
) -> Bbox {
	has_heights := vertices_has_heights(&src.vertices)
	out_bbox := BBOX_EMPTY
	for &feature in src.features {
		low, high := bbox_range(AXIS, feature.bbox)
		if high < k1 || low >= k2 {
			continue
		}
		if low >= k1 && high < k2 {
			feature_pool_copy_feature(out, src, &feature, whole_under)
			bbox_extend(&out_bbox, feature.bbox)
			continue
		}

		bbox := BBOX_EMPTY
		switch feature.kind {
		case .Points:
			start := len(out.vertices.coords)
			for i in feature.parts.start ..< feature.parts.end {
				v := vertices_get(&src.vertices, int(i))
				if k := v.xy[AXIS]; k1 <= k && k <= k2 {
					vertices_push(&out.vertices, v, has_heights)
					bbox_extend_point(&bbox, v.xy)
				}
			}
			if end := len(out.vertices.coords); end > start {
				feature_pool_push(out, &feature, .Points, parts_range(start, end), bbox, u32(end - start))
			}
		case .Lines:
			start := len(out.lines)
			for &line in src.lines[feature.parts.start:feature.parts.end] {
				line_low, line_high := bbox_range(AXIS, line.bbox)
				if line_high < k1 || line_low > k2 {
					continue
				}
				if !line_metrics && line_low >= k1 && line_high <= k2 && line.points.end - line.points.start > 1 {
					feature_pool_copy_line(out, src, line)
				} else {
					clip_line(AXIS, &src.vertices, &line, k1, k2, line_metrics, out)
				}
			}
			if len(out.lines) == start {
				continue
			}
			points: u32
			for piece, i in out.lines[start:] {
				bbox_extend(&bbox, piece.bbox)
				piece_points := piece.points.end - piece.points.start
				points += piece_points
				if line_metrics {
					parts := parts_range(start + i, start + i + 1)
					feature_pool_push(out, &feature, .Lines, parts, piece.bbox, piece_points)
				}
			}
			if !line_metrics {
				feature_pool_push(out, &feature, .Lines, parts_range(start, len(out.lines)), bbox, points)
			}
		case .Polygons:
			start := len(out.polygons)
			points: u32
			for &polygon in src.polygons[feature.parts.start:feature.parts.end] {
				polygon_low, polygon_high := bbox_range(AXIS, polygon.bbox)
				if polygon_high < k1 || polygon_low > k2 {
					continue
				}
				if polygon_low >= k1 && polygon_high <= k2 {
					points += feature_pool_copy_polygon(out, src, polygon, whole_under)
					bbox_extend(&bbox, polygon.bbox)
				} else {
					points += clip_polygon(AXIS, src, &polygon, k1, k2, whole_under, out, &bbox)
				}
			}
			if len(out.polygons) == start {
				continue
			}
			feature_pool_push(out, &feature, .Polygons, parts_range(start, len(out.polygons)), bbox, points)
		}
		bbox_extend(&out_bbox, bbox)
	}
	return out_bbox
}

// Appends the pieces of `line`, whose vertices are in `src`, between `k1` and
// `k2` to `out`.
@(private)
clip_line :: proc($AXIS: int, src: ^Vertices, line: ^Line, k1, k2: f64, line_metrics: bool, out: ^Feature_Pool) {
	first_, end_ := int(line.points.start), int(line.points.end)
	if end_ - first_ < 2 {
		return
	}
	// The piece of `line` between two vertices of `out`, from `start` to `end`
	// along it.
	push_piece :: proc(out: ^Feature_Pool, line: ^Line, points: Parts_Range, bbox: Bbox, start, end, offset: f64) {
		piece := line^
		piece.points, piece.bbox, piece.start, piece.end, piece.offset = points, bbox, start, end, offset
		append(&out.lines, piece)
	}
	// Adds a vertex to the piece that `bbox` bounds.
	add :: #force_inline proc(out: ^Vertices, bbox: ^Bbox, v: Vertex, has_heights: bool) {
		vertices_push(out, v, has_heights)
		bbox_extend_point(bbox, v.xy)
	}
	has_heights := vertices_has_heights(src)
	vertices := &out.vertices
	piece_start := len(vertices.coords)
	bbox := BBOX_EMPTY
	start, start_offset := line.start, line.offset
	// How far along the whole line `a` is.
	distance := line.start
	offset := line.offset
	previous: Maybe([2]f64)

	b := vertices_get(src, first_)
	for i in first_ + 1 ..< end_ {
		a := b
		b = vertices_get(src, i)
		ak, bk := a.xy[AXIS], b.xy[AXIS]
		segment: f64
		if line_metrics {
			// A piece starting within this segment must include all
			// earlier turns, even those outside the tile's buffer.
			if normal, ok := glam.d_vec2_try_normalize({a.xy.y - b.xy.y, b.xy.x - a.xy.x}); ok {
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
					add(vertices, &bbox, intersect(AXIS, a, b, k, t), has_heights)
				}
				start = distance + segment * t
				start_offset = offset
			}
		} else if len(vertices.coords) == piece_start {
			add(vertices, &bbox, end(a), has_heights)
			start_offset = offset
		} else {
			add(vertices, &bbox, a, has_heights)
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
			add(vertices, &bbox, intersect(AXIS, a, b, k, t), has_heights)
			points := parts_range(piece_start, len(vertices.coords))
			push_piece(out, line, points, bbox, start, distance + segment * t, start_offset)
			piece_start = len(vertices.coords)
			bbox = BBOX_EMPTY
		}
		distance += segment
	}

	if k := b.xy[AXIS]; k1 <= k && k <= k2 {
		add(vertices, &bbox, b, has_heights)
	}
	// A lone point, where the line only touches the band, isn't a line.
	if len(vertices.coords) - piece_start > 1 {
		points := parts_range(piece_start, len(vertices.coords))
		push_piece(out, line, points, bbox, start, distance if line_metrics else line.end, start_offset)
	} else {
		vertices_truncate(vertices, piece_start)
	}
}

// The most points of a polygon that its parts keep whole beside them: more
// than the footprint of a building has. Every tile that a polygon reaches
// into holds a copy of what its parts keep, whether or not a layer reads
// it, which a coastline's points would make costly.
@(private = "file")
WHOLE_POLYGON_POINTS :: 256

// Appends what lies of `polygon` between `k1` and `k2` to `out`, if anything: its
// rings cut along them, with the polygon as it was before any cut, if that is less
// than `whole_under` across, both ways, and has at most
// `WHOLE_POLYGON_POINTS` points. Extends `bbox` to it, and returns how many
// vertices it has.
@(private = "file", require_results)
clip_polygon :: proc(
	$AXIS: int,
	src: ^Feature_Pool,
	polygon: ^Polygon,
	k1, k2: f64,
	whole_under: f64,
	out: ^Feature_Pool,
	bbox: ^Bbox,
) -> u32 {
	first_ring, first_vertex := len(out.rings), len(out.vertices.coords)
	part := Polygon {
		bbox = BBOX_EMPTY,
		cut  = true,
	}
	rings := src.rings[polygon.rings.start:polygon.rings.end]
	for ring in rings {
		start := len(out.vertices.coords)
		clip_ring(AXIS, &src.vertices, ring.points, k1, k2, &out.vertices, &part.bbox)
		if end := len(out.vertices.coords); end > start {
			append(&out.rings, Ring{parts_range(start, end), ring.area})
		}
	}
	if len(out.rings) == first_ring {
		return 0
	}
	part.rings = parts_range(first_ring, len(out.rings))
	if polygon.cut {
		part.whole = whole_clone_if_under(polygon.whole, whole_under)
	} else {
		outer := polygon.bbox
		if len(rings) > 1 {
			outer = BBOX_EMPTY
			for xy in src.vertices.coords[rings[0].points.start:rings[0].points.end] {
				bbox_extend_point(&outer, xy)
			}
		}
		// A polygon between the lines is all there still.
		low, high := bbox_range(AXIS, outer)
		part.cut = !(low >= k1 && high <= k2)
		span := rings_vertices(rings)
		if part.cut && span.end - span.start <= WHOLE_POLYGON_POINTS && whole_is_under(outer, whole_under) {
			part.whole = whole_create(src, polygon.rings, outer, out.features.allocator)
		}
	}
	append(&out.polygons, part)
	bbox_extend(bbox, part.bbox)
	return u32(len(out.vertices.coords) - first_vertex)
}

// Appends what lies of the ring `range` of `src` between `k1` and `k2` to `out`:
// the ring cut along them, and closed. Extends `bbox` to it.
@(private)
clip_ring :: proc($AXIS: int, src: ^Vertices, range: Parts_Range, k1, k2: f64, out: ^Vertices, bbox: ^Bbox) {
	if range.end - range.start < 2 {
		return
	}
	add :: #force_inline proc(out: ^Vertices, bbox: ^Bbox, v: Vertex, has_heights: bool) {
		vertices_push(out, v, has_heights)
		bbox_extend_point(bbox, v.xy)
	}
	// Adds where the segment from vertex `i` of `src` to the next crosses `k`.
	add_crossing :: proc(out: ^Vertices, bbox: ^Bbox, src: ^Vertices, i: int, k: f64, has_heights: bool) {
		a, b := vertices_get(src, i), vertices_get(src, i + 1)
		add(out, bbox, intersect(AXIS, a, b, k, progress(AXIS, a, b, k)), has_heights)
	}
	has_heights := vertices_has_heights(src)
	extended := bbox^
	start := len(out.coords)
	// Whether the ring comes from outside and `a` is where it meets the edge.
	enters := false
	last := int(range.end) - 1
	bk := src.coords[range.start][AXIS]
	for i in int(range.start) ..< last {
		ak := bk
		bk = src.coords[i + 1][AXIS]
		if ak < k1 {
			if bk > k1 {
				add_crossing(out, &extended, src, i, k1, has_heights)
			}
		} else if ak > k2 {
			if bk < k2 {
				add_crossing(out, &extended, src, i, k2, has_heights)
			}
		} else {
			a := vertices_get(src, i)
			add(out, &extended, end(a) if enters else a, has_heights)
		}
		enters = (ak < k1 && bk == k1) || (ak > k2 && bk == k2)
		if bk < k1 && ak >= k1 {
			add_crossing(out, &extended, src, i, k1, has_heights)
		} else if bk > k2 && ak <= k2 {
			add_crossing(out, &extended, src, i, k2, has_heights)
		}
	}
	if k1 <= bk && bk <= k2 {
		add(out, &extended, vertices_get(src, last), has_heights)
	}
	bbox^ = extended
	if count := len(out.coords); count > start {
		first := vertices_get(out, start)
		if !vertex_same_position(first, vertices_get(out, count - 1)) {
			vertices_push(out, first, has_heights)
		}
	}
}

// The `whole_under` of `tile_clip` that keeps no polygon whole beside its
// parts: for a cut at the world's edges, which every tile there shares.
@(private)
NONE_WHOLE :: f64(0.0)

// `v` where cutting ends a line or makes a corner of a ring, which
// simplifying has to keep however little it mattered before.
@(private = "file", require_results)
end :: #force_inline proc(v: Vertex) -> Vertex {
	return {v.xy, v.meters, 0}
}

// How far along the segment from `a` to `b` it crosses `k` on `AXIS`.
@(private = "file", require_results)
progress :: #force_inline proc($AXIS: int, a, b: Vertex, k: f64) -> f64 {
	return (k - a.xy[AXIS]) / (b.xy[AXIS] - a.xy[AXIS])
}

// The point `t` along the segment from `a` to `b`, which is `k` on `AXIS`.
@(private = "file", require_results)
intersect :: proc($AXIS: int, a, b: Vertex, k: f64, t: f64) -> Vertex {
	meters := f32(f64(a.meters) * (1.0 - t) + f64(b.meters) * t)
	when AXIS == X {
		return {{k, (b.xy.y - a.xy.y) * t + a.xy.y}, meters, 0}
	} else {
		return {{(b.xy.x - a.xy.x) * t + a.xy.x, k}, meters, 0}
	}
}

// `features` with a copy of what lies within `buffer` (in the unit square)
// past either side of the world on the other side, so that tiles at the
// antimeridian get what crosses it.
//
// Takes ownership of `features`, whose memory came from `allocator`, as the
// result's does.
@(private, require_results)
wrap :: proc(features: Feature_Pool, buffer: f64, line_metrics: bool, allocator := context.allocator) -> Feature_Pool {
	features := features
	bbox := feature_pool_bbox(&features)
	sides: [2]Feature_Pool
	empty := true
	for &side, i in sides {
		side = feature_pool_make(allocator)
		k1, k2 := -1.0 - buffer, buffer
		if i == 1 {
			k1, k2 = 1.0 - buffer, 2.0 + buffer
		}
		result, _ := tile_clip(X, &features, k1, k2, bbox, NONE_WHOLE, line_metrics, &side)
		if result == .Borrowed {
			feature_pool_destroy(&side)
			side = feature_pool_clone(&features, allocator)
		}
		empty &&= result == .Empty
	}
	left, right := sides[0], sides[1]
	if empty {
		feature_pool_destroy(&left)
		feature_pool_destroy(&right)
		return features
	}
	feature_pool_shift_x(&left, 1.0)
	feature_pool_shift_x(&right, -1.0)

	// The left side's come first. Where all lie in the middle, they stay where
	// they are, and the sides' geometry goes after theirs.
	low, high := bbox_range(X, bbox)
	if low >= -buffer && high < 1.0 + buffer {
		count, left_count := len(features.features), len(left.features)
		reserve(&features.features, count + left_count + len(right.features))
		vertices := len(features.vertices.coords) + len(left.vertices.coords) + len(right.vertices.coords)
		vertices_reserve(&features.vertices, vertices, vertices_has_heights(&features.vertices))
		feature_pool_append(&features, left)
		slice.rotate_right(features.features[:], left_count)
		feature_pool_append(&features, right)
		return features
	}
	if high >= -buffer && low < 1.0 + buffer {
		clip_append(X, &features, -buffer, 1.0 + buffer, NONE_WHOLE, line_metrics, &left)
	}
	feature_pool_destroy(&features)
	feature_pool_append(&left, right)
	return left
}

// `features` without what lies past `buffer` (in the unit square) beyond
// the world's edges on `AXIS`.
//
// Takes ownership of `features`, whose memory came from `allocator`, as the
// result's does.
@(private, require_results)
clip_to_world :: proc(
	$AXIS: int,
	features: Feature_Pool,
	buffer: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> Feature_Pool {
	features := features
	clipped := feature_pool_make(allocator)
	bbox := feature_pool_bbox(&features)
	result, _ := tile_clip(AXIS, &features, -buffer, 1.0 + buffer, bbox, NONE_WHOLE, line_metrics, &clipped)
	if result == .Borrowed {
		feature_pool_destroy(&clipped)
		return features
	}
	feature_pool_destroy(&features)
	return clipped
}
