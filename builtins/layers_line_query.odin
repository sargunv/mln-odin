package mln_builtins

import "base:runtime"
import "core:math"
import "core:math/linalg"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A raised line can be far from its footprint. Rebuild the candidate's
// strip with the layout tessellator and test its projected triangles.

@(private = "file")
Stroke_Vertex :: struct {
	// Tile position before translation, and height in meters.
	position: [3]f64,
	center:   [2]f64,
	// The shader's distance coordinates, including the ends of round caps.
	normal:   [2]f64,
	screen:   [2]f64,
	distance: f64,
}

// Intersect a sight line in homogeneous coordinates. This also handles
// a triangle that straddles the eye plane, where dividing by W first
// would put the triangle on the other side of the screen.
@(private = "file", require_results)
stroke_vertex_at :: proc(triangle: [3]Stroke_Vertex, p: [2]f64) -> (vertex: Stroke_Vertex, ok: bool) {
	corners: [3][2]f64
	for v, i in triangle {
		corners[i] = (v.screen - p) * v.distance
	}
	weights := [3]f64 {
		linalg.cross(corners[1], corners[2]),
		linalg.cross(corners[2], corners[0]),
		linalg.cross(corners[0], corners[1]),
	}
	weights /= weights.x + weights.y + weights.z
	if !support.is_finite(weights) || min(weights.x, weights.y, weights.z) < -1e-8 {
		return
	}
	a, b, c := triangle[0], triangle[1], triangle[2]
	return {
			position = a.position * weights.x + b.position * weights.y + c.position * weights.z,
			center = a.center * weights.x + b.center * weights.y + c.center * weights.z,
			normal = a.normal * weights.x + b.normal * weights.y + c.normal * weights.z,
			screen = p,
			distance = a.distance * weights.x + b.distance * weights.y + c.distance * weights.z,
		},
		true
}

@(private = "file", require_results)
stroke_vertex_lerp :: proc(a, b: Stroke_Vertex, t: f64) -> Stroke_Vertex {
	distance := a.distance + (b.distance - a.distance) * t
	return {
		position = linalg.lerp(a.position, b.position, t),
		center = linalg.lerp(a.center, b.center, t),
		normal = linalg.lerp(a.normal, b.normal, t),
		screen = linalg.lerp(a.screen * a.distance, b.screen * b.distance, t) / distance,
		distance = distance,
	}
}

// In the shader's interpolated normal coordinates a round cap is a
// unit disk. Clip the segment there, before the perspective divide.
@(private = "file", require_results)
stroke_vertices_inside_cap :: proc(start, end: Stroke_Vertex) -> (segment: [2]Stroke_Vertex, ok: bool) {
	if linalg.length2(start.normal) <= 1.0 && linalg.length2(end.normal) <= 1.0 {
		return {start, end}, true
	}
	delta := end.normal - start.normal
	length2 := linalg.length2(delta)
	if length2 == 0.0 {
		return
	}
	t := -linalg.dot(start.normal, delta) / length2
	closest := start.normal + delta * t
	chord2 := 1.0 - linalg.length2(closest)
	if chord2 < 0.0 {
		return
	}
	half := math.sqrt(chord2 / length2)
	a, b := support.max_num(t - half, 0.0), support.min_num(t + half, 1.0)
	if !(a <= b) {
		return
	}
	return {stroke_vertex_lerp(start, end, a), stroke_vertex_lerp(start, end, b)}, true
}

// A line as its layer draws it, seen through a query. Stack-built; never
// stored.
@(private = "file")
Stroke :: struct {
	region:     ^mln_engine.Query_Region, // Borrowed: valid until the query returns.
	translate:  [2]f64,
	half_width: f64,
	offset:     f64,
	relative:   bool,
	size:       [2]f64,
	// The buffers that testing a triangle reuses.
	polygon:    [dynamic]Stroke_Vertex, // Owned.
	drawn:      [dynamic]Stroke_Vertex, // Owned.
	clipped:    [dynamic]Stroke_Vertex, // Owned.
}

@(private = "file", require_results)
stroke_project :: proc(self: ^Stroke, at: Line_Position, vertex: Line_Layout_Vertex) -> Stroke_Vertex {
	center := ([2]f64)(at.xy)
	scale :=
		mln_engine.tile_projector_line_scale_at(self.region.projector, &center) * f64(self.region.pixels_to_tile_units)
	normal := [2]f64{f64(vertex.a1.x & 1), f64((vertex.a1.y & 1) * 2 - 1)}
	extrude := [2]f64{f64(vertex.a2.x) - 128.0, f64(vertex.a2.y) - 128.0}
	offset := ([2]f64)(vertex.a3)
	point := center + (extrude * self.half_width - offset * self.offset * normal.y) * (scale / 63.0)
	ground := mln_engine.query_region_ground_height(self.region, at.xy) if self.relative else 0.0
	height := ground + f64(at.z)
	drawn := point + self.translate
	shown := mln_engine.tile_projector_project_as_drawn(self.region.projector, &drawn, height)
	return {
		position = {point.x, point.y, height},
		center = center,
		normal = normal,
		screen = (shown.point + 1.0) * 0.5 * self.size,
		distance = shown.signed_distance_from_camera,
	}
}

// How far from the camera `v` is, if the stroke draws there and it shows.
@(private = "file", require_results)
stroke_point :: proc(self: ^Stroke, v: Stroke_Vertex) -> (distance: f64, ok: bool) {
	if linalg.length2(v.normal) > 1.0 + 1e-8 || !stroke_bounds_contains(TILE_BOUNDS, v.center) {
		return
	}
	for part in mln_engine.tile_mask_parts(self.region.mask) {
		if stroke_bounds_contains(stroke_part(self, part), v.position.xy) {
			return v.distance, stroke_visible(self, v.position, v.distance)
		}
	}
	return
}

// The bounds of `part` of the tile's mask.
//
// The tile that owns the centerline answers for both halves of the
// stroke at a shared edge. Only a world boundary or a finer tile can
// cut off the extruded part of that stroke.
@(private = "file", require_results)
stroke_part :: proc(self: ^Stroke, part: mln_style.Canonical_Tile_ID) -> Stroke_Bounds {
	tile := self.region.tile_id.canonical
	wraps := mln_style.world_mapping_wraps(mln_engine.view_world(self.region.view))
	side := f64(mln_style.EXTENT) / f64(u64(1) << part.z)
	low := [2]f64{f64(part.x), f64(part.y)} * side
	high := low + side
	for index, axis in ([2]u32{tile.x, tile.y}) {
		wrap := axis == 0 && wraps
		if low[axis] == 0.0 && (wrap || index > 0) {
			low[axis] = math.NEG_INF_F64
		}
		if high[axis] == f64(mln_style.EXTENT) && (wrap || u64(index) + 1 < u64(1) << tile.z) {
			high[axis] = math.INF_F64
		}
	}
	return {low, high}
}

@(private = "file", require_results)
stroke_visible :: proc(self: ^Stroke, at: [3]f64, distance: f64) -> bool {
	return(
		distance >= self.region.near_distance &&
		!mln_engine.tile_projector_is_past_mercator_horizon(self.region.projector, distance) &&
		mln_engine.query_region_shows(self.region, at.xy + self.translate, at.z) \
	)
}

// How far from the camera `query` meets what the stroke draws of `triangle`, if
// it does.
@(private = "file", require_results)
stroke_distance :: proc(self: ^Stroke, triangle: [3]Stroke_Vertex, query: [][2]f32) -> (distance: f64, ok: bool) {
	if len(query) == 1 {
		vertex := stroke_vertex_at(triangle, ([2]f64)(query[0])) or_return
		return stroke_point(self, vertex)
	}
	clear(&self.polygon)
	for v in triangle {
		append(&self.polygon, v)
	}
	stroke_clip_to_bounds(self, &self.polygon, TILE_BOUNDS, .Center)
	stroke_clip(self, &self.polygon, {of = .Distance, sign = 1.0, limit = self.region.near_distance})
	if len(self.polygon) < 3 {
		return
	}

	hit := false
	for part in mln_engine.tile_mask_parts(self.region.mask) {
		clear(&self.drawn)
		append(&self.drawn, ..self.polygon[:])
		stroke_clip_to_bounds(self, &self.drawn, stroke_part(self, part), .Position)
		if len(self.drawn) >= 3 && stroke_overlaps(self, triangle, self.drawn[:], query) {
			hit = true
			break
		}
	}
	if !hit {
		return
	}
	// Order the intersecting triangles by their centerline. Clipping
	// the centerline to the stroke's overlap would favor wider casings.
	distance = math.INF_F64
	for v in self.polygon {
		p := v.center + self.translate
		shown := mln_engine.tile_projector_project_as_drawn(self.region.projector, &p, v.position.z)
		distance = support.min_num(distance, shown.signed_distance_from_camera)
	}
	return distance, true
}

// Whether what shows of `drawn`, a part of `triangle`, overlaps `query`.
//
// The overlap's corners are the stroke vertices inside the query
// and the ends of each query edge clipped to the stroke. This also
// works for a segment query or a concave ring.
@(private = "file", require_results)
stroke_overlaps :: proc(self: ^Stroke, triangle: [3]Stroke_Vertex, drawn: []Stroke_Vertex, query: [][2]f32) -> bool {
	Sum :: struct {
		screen: [2]f64,
		count:  int,
	}
	hit :: proc(self: ^Stroke, sum: ^Sum, v: Stroke_Vertex) -> bool {
		sum.screen += v.screen
		sum.count += 1
		_, shows := stroke_point(self, v)
		return shows
	}
	sum: Sum
	for v in drawn {
		if mln_engine.ring_contains(query, ([2]f32)(v.screen)) && hit(self, &sum, v) {
			return true
		}
	}
	for a, i in query {
		b := query[(i + 1) % len(query)]
		segment := stroke_clip_segment(triangle, drawn, ([2]f64)(a), ([2]f64)(b)) or_continue
		if hit(self, &sum, segment[0]) ||
		   hit(self, &sum, segment[1]) ||
		   hit(self, &sum, stroke_vertex_lerp(segment[0], segment[1], 0.5)) {
			return true
		}
	}
	// Terrain can hide the perimeter and leave the middle visible.
	// For a concave query the mean may lie outside the query.
	if sum.count == 0 {
		return false
	}
	middle := sum.screen / f64(sum.count)
	if !mln_engine.ring_contains(query, ([2]f32)(middle)) {
		return false
	}
	vertex := stroke_vertex_at(triangle, middle) or_return
	_, shows := stroke_point(self, vertex)
	return shows
}

// The interval of a segment inside a convex projected stroke polygon.
@(private = "file", require_results)
stroke_clip_segment :: proc(
	triangle: [3]Stroke_Vertex,
	polygon: []Stroke_Vertex,
	a, b: [2]f64,
) -> (
	segment: [2]Stroke_Vertex,
	ok: bool,
) {
	area := 0.0
	for p, i in polygon {
		area += linalg.cross(p.screen, polygon[(i + 1) % len(polygon)].screen)
	}
	start, end := 0.0, 1.0
	for p, i in polygon {
		q := polygon[(i + 1) % len(polygon)]
		edge := (q.screen - p.screen) * math.copy_sign(1.0, area)
		from := linalg.cross(edge, a - p.screen)
		to := linalg.cross(edge, b - p.screen)
		if from < 0.0 && to < 0.0 {
			return
		}
		if from < 0.0 {
			start = support.max_num(start, from / (from - to))
		} else if to < 0.0 {
			end = support.min_num(end, from / (from - to))
		}
	}
	if start > end {
		return
	}
	from := stroke_vertex_at(triangle, linalg.lerp(a, b, start)) or_return
	to := stroke_vertex_at(triangle, linalg.lerp(a, b, end)) or_return
	return stroke_vertices_inside_cap(from, to)
}

@(private = "file")
Stroke_Bounds :: struct {
	low:  [2]f64,
	high: [2]f64,
}

@(private = "file")
TILE_BOUNDS :: Stroke_Bounds {
	high = {f64(mln_style.EXTENT), f64(mln_style.EXTENT)},
}

@(private = "file", require_results)
stroke_bounds_contains :: proc(self: Stroke_Bounds, p: [2]f64) -> bool {
	at := p + 1e-8
	return at.x >= self.low.x && at.y >= self.low.y && at.x < self.high.x && at.y < self.high.y
}

// What a clip compares of a vertex.
@(private = "file")
Clip_Of :: enum {
	Center,
	Position,
	Distance,
}

// The side of a plane that a clip keeps: where `sign` times the vertex's value
// past `limit`, on the `axis` where it has two, isn't negative.
@(private = "file")
Clip_Side :: struct {
	of:    Clip_Of,
	axis:  int,
	sign:  f64,
	limit: f64,
}

@(private = "file", require_results)
clip_side :: proc(self: Clip_Side, v: Stroke_Vertex) -> f64 {
	value: f64
	switch self.of {
	case .Center:
		value = v.center[self.axis]
	case .Position:
		value = v.position[self.axis]
	case .Distance:
		value = v.distance
	}
	return self.sign * (value - self.limit)
}

// Clips `polygon`, by the `of` of its vertices, to `bounds`.
@(private = "file")
stroke_clip_to_bounds :: proc(self: ^Stroke, polygon: ^[dynamic]Stroke_Vertex, bounds: Stroke_Bounds, of: Clip_Of) {
	for axis in 0 ..< 2 {
		if !math.is_inf(bounds.low[axis]) {
			stroke_clip(self, polygon, {of = of, axis = axis, sign = 1.0, limit = bounds.low[axis]})
		}
		if !math.is_inf(bounds.high[axis]) {
			side := Clip_Side {
				of    = of,
				axis  = axis,
				sign  = -1.0,
				limit = bounds.high[axis],
			}
			// What only touches the far edge belongs to the next tile.
			past := true
			for v in polygon {
				past &&= clip_side(side, v) <= 0.0
			}
			if past {
				clear(polygon)
				return
			}
			stroke_clip(self, polygon, side)
		}
	}
}

// Clip an area query's triangle before the perspective divide.
@(private = "file")
stroke_clip :: proc(self: ^Stroke, polygon: ^[dynamic]Stroke_Vertex, side: Clip_Side) {
	if len(polygon) == 0 {
		return
	}
	inside := true
	for v in polygon {
		inside &&= clip_side(side, v) >= 0.0
	}
	if inside {
		return
	}
	clear(&self.clipped)
	a := polygon[len(polygon) - 1]
	for b in polygon {
		from, to := clip_side(side, a), clip_side(side, b)
		if (from >= 0.0) != (to >= 0.0) {
			append(&self.clipped, stroke_vertex_lerp(a, b, from / (from - to)))
		}
		if to >= 0.0 {
			append(&self.clipped, b)
		}
		a = b
	}
	polygon^, self.clipped = self.clipped, polygon^
}

// Where `region`'s query meets the lines of `geometry`, which has heights, as a
// layer of `values` draws them, `width` pixels wide and `offset` pixels to their
// right: at the distance from the camera of the nearest triangle it meets, by
// its centerline. Borrows every argument.
@(private, require_results)
raised_line_hit :: proc(
	values: ^mln_engine.Layer_Values(mln_style.Line),
	region: ^mln_engine.Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	width, offset: f32,
) -> mln_engine.Hit {
	// Frees the meshes, of which a query makes one for each candidate.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, laid_out := mln_engine.query_region_data(region, Line_Input, values.style.id)
	if !laid_out || data.bucket.heights == nil {
		return mln_engine.Hit_Miss{}
	}
	bucket, heights := data.bucket, geometry.heights
	tile := mln_engine.overscaled_tile_id_to_unwrapped(region.tile_id)
	view := region.view
	paint := &values.evaluated.paint
	translation := mln_engine.render_tile_tile_unit_translation(
		tile,
		mln_style.evaluated_uniform(&paint.line_translate),
		mln_style.evaluated_uniform(&paint.line_translate_anchor),
		view,
	)
	size := mln_engine.view_size(view)
	stroke := Stroke {
		region     = region,
		translate  = ([2]f64)(translation),
		half_width = f64(width) / 2.0,
		offset     = f64(offset),
		relative   = heights.mode == .Ground,
		size       = {f64(size.width), f64(size.height)},
		polygon    = make([dynamic]Stroke_Vertex, context.temp_allocator),
		drawn      = make([dynamic]Stroke_Vertex, context.temp_allocator),
		clipped    = make([dynamic]Stroke_Vertex, context.temp_allocator),
	}
	query := make([][2]f32, len(region.screen), context.temp_allocator)
	for p, i in region.screen {
		query[i] = {f32(p.x), f32(stroke.size.y - p.y)}
	}
	context_ := mln_style.Evaluation_Context {
		zoom         = f64(region.tile_id.overscaled_z),
		feature      = feature,
		canonical    = &tile.canonical,
		world        = mln_engine.view_world(view),
		global_state = region.global_state,
	}
	options := line_options_for_feature(
		&bucket.layout,
		&context_,
		mln_style.geometry_tile_feature_feature_type(feature) == .Polygon,
		mln_engine.overscaled_tile_id_overscale_factor(region.tile_id),
	)
	subdivision := &bucket.subdivision_granularity
	granularity := line_pieces(
		heights.mode,
		mln_style.subdivision_granularity_expression_granularity_for_zoom_level(subdivision.line, tile.canonical.z),
		subdivision.terrain > 1,
	)
	positions := make([dynamic]Line_Position, context.temp_allocator)
	vertices := make([dynamic]Line_Layout_Vertex, context.temp_allocator)
	progress := make([dynamic]Line_Progress_Vertex, context.temp_allocator)
	shown := make([dynamic]Stroke_Vertex, context.temp_allocator)
	scratch := line_scratch_default(context.temp_allocator)
	meters := heights.meters[:]
	nearest := math.INF_F64
	for line in geometry.rings {
		if len(line) > len(meters) {
			return mln_engine.Hit_Miss{}
		}
		clear(&positions)
		clear(&vertices)
		clear(&shown)
		elevation := Line_Elevation {
			meters          = meters[:len(line)],
			units_per_meter = bucket.heights.units_per_meter,
			granularity     = granularity,
			vertices        = &positions,
		}
		meters = meters[len(line):]
		add_line(&vertices, &progress, nil, &scratch, line[:], &options, elevation)
		for at, i in positions {
			append(&shown, stroke_project(&stroke, at, vertices[i]))
		}
		for indices in scratch.triangles {
			triangle := [3]Stroke_Vertex{shown[indices[0]], shown[indices[1]], shown[indices[2]]}
			if distance, hits := stroke_distance(&stroke, triangle, query); hits {
				nearest = support.min_num(nearest, distance)
			}
		}
	}
	if math.is_inf(nearest) {
		return mln_engine.Hit_Miss{}
	}
	return nearest
}
