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

// The height in meters at which the stroke draws `at`.
@(private = "file", require_results)
stroke_height :: proc(self: ^Stroke, at: Line_Position) -> f64 {
	ground := mln_engine.query_region_ground_height(self.region, at.xy) if self.relative else 0.0
	return ground + f64(at.z)
}

// Where the tile position `point` at `height` shows, in pixels, and how far from
// the camera it is.
@(private = "file", require_results)
stroke_projected :: proc(self: ^Stroke, point: [2]f64, height: f64) -> (screen: [2]f64, distance: f64) {
	drawn := point + self.translate
	shown := mln_engine.tile_projector_project_as_drawn(self.region.projector, &drawn, height)
	return (shown.point + 1.0) * 0.5 * self.size, shown.signed_distance_from_camera
}

@(private = "file", require_results)
stroke_map_vertex :: proc(self: ^Stroke, at: Line_Position, vertex: Line_Layout_Vertex, height: f64) -> Stroke_Vertex {
	center := ([2]f64)(at.xy)
	scale :=
		mln_engine.tile_projector_line_scale_at(self.region.projector, &center) * f64(self.region.pixels_to_tile_units)
	normal := stroke_normal(vertex.a1)
	extrude := ([2]f64)(vertex.a2.xy)
	offset := ([2]f64)(vertex.a2.zw)
	point := center + (extrude * self.half_width - offset * self.offset * normal.y) * (scale / 63.0)
	screen, distance := stroke_projected(self, point, height)
	return {
		position = {point.x, point.y, height},
		center = center,
		normal = normal,
		screen = screen,
		distance = distance,
	}
}

// Adds `vertices`, those of the corner in the middle of `points`, to `shown`.
@(private = "file")
stroke_facing_corner :: proc(
	self: ^Stroke,
	points: [3]Line_Position,
	vertices: []Viewport_Vertex,
	shown: ^[dynamic]Stroke_Vertex,
) {
	tangent :: proc(self: ^Stroke, at, p: Line_Position, screen: [2]f64, w: f64) -> [2]f64 {
		if p == at {
			return {}
		}
		pixels, distance := stroke_projected(self, ([2]f64)(p.xy), stroke_height(self, p))
		return (pixels - screen) * Y_DOWN * (distance / w)
	}
	Y_DOWN :: [2]f64{1.0, -1.0}

	at := points[1]
	center := ([2]f64)(at.xy)
	height := stroke_height(self, at)
	screen, w := stroke_projected(self, center, height)
	// Form the tangents in pixels with Y down, before the perspective divide.
	back := tangent(self, at, points[0], screen, w)
	forward := tangent(self, at, points[2], screen, w)
	pixels_per_width := mln_engine.view_camera_to_center_distance(self.region.view) / w
	for vertex in vertices {
		normal := stroke_normal(vertex.pos_normal)
		side := -normal.y
		threshold, along, turn := f64(vertex.join[1]), f64(vertex.join[2]), f64(vertex.join[3])
		right := facing_right(-back, forward, side, turn / 63.0, threshold / 65534.0)
		cap_ := -mln_engine.perp(right) * (along - 1.0)
		delta := right * (side * self.half_width + self.offset) + cap_ * self.half_width
		append(
			shown,
			Stroke_Vertex {
				position = {center.x, center.y, height},
				center = center,
				normal = normal,
				screen = screen + delta * Y_DOWN * pixels_per_width,
				distance = w,
			},
		)
	}
}

// A vertex's coordinates across and along the stroke, from the low bits of its
// position.
@(private = "file", require_results)
stroke_normal :: proc(pos: [2]i16) -> [2]f64 {
	return {f64(pos.x & 1), f64((pos.y & 1) * 2 - 1)}
}

// The direction to the right of a corner between the tangents `incoming` and
// `outgoing`, either of which may be none, on its `side`: the miter of the two
// where the cosine of half its angle is `threshold` at least, and otherwise the
// right of the direction `turn` of the way from one to the other.
@(private = "file", require_results)
facing_right :: proc(incoming, outgoing: [2]f64, side, turn, threshold: f64) -> [2]f64 {
	incoming, outgoing := incoming, outgoing
	if linalg.length(outgoing) <= 1e-4 {
		outgoing = incoming if linalg.length(incoming) > 1e-4 else {1.0, 0.0}
	}
	if linalg.length(incoming) <= 1e-4 {
		incoming = outgoing
	}
	a, b := linalg.normalize(incoming), linalg.normalize(outgoing)
	cos_, sin_ := linalg.dot(a, b), linalg.cross(a, b)
	half := math.sqrt(support.max_num(0.5 + 0.5 * cos_, 0.0))
	min_cos := 0.5 if sin_ * side > 0.0 else threshold
	if half < min_cos {
		s, c := math.sincos(support.atan2(sin_, cos_) * turn)
		return mln_engine.perp([2]f64{c * a.x - s * a.y, s * a.x + c * a.y})
	}
	return mln_engine.perp((a + b) / support.max_num(2.0 * half * half, 1e-6))
}

// How far from the camera `v` is, if the stroke draws there and it shows.
@(private = "file", require_results)
stroke_point :: proc(self: ^Stroke, v: Stroke_Vertex) -> (distance: f64, ok: bool) {
	if linalg.length2(v.normal) > 1.0 + 1e-8 || !tile_bounds_contains(TILE_BOUNDS, v.center) {
		return
	}
	for part in mln_engine.tile_mask_parts(self.region.mask) {
		if tile_bounds_contains(stroke_part(self, part), v.position.xy) {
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
stroke_part :: proc(self: ^Stroke, part: mln_style.Canonical_Tile_ID) -> Tile_Bounds {
	tile := self.region.tile_id.canonical
	wraps := mln_style.world_mapping_wraps(mln_engine.view_world(self.region.view))
	bounds := tile_bounds_of(part)
	for index, axis in ([2]u32{tile.x, tile.y}) {
		wrap := axis == 0 && wraps
		if bounds.low[axis] == 0.0 && (wrap || index > 0) {
			bounds.low[axis] = math.NEG_INF_F64
		}
		if bounds.high[axis] == f64(mln_style.EXTENT) && (wrap || u64(index) + 1 < u64(1) << tile.z) {
			bounds.high[axis] = math.INF_F64
		}
	}
	return bounds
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
	tile_bounds_clip(TILE_BOUNDS, &self.polygon, &self.clipped, proc(v: Stroke_Vertex, axis: int) -> f64 {
			return v.center[axis]
		}, stroke_vertex_lerp)
	clip_face(
		&self.polygon,
		&self.clipped,
		{sign = 1.0, limit = self.region.near_distance},
		proc(v: Stroke_Vertex, _: int) -> f64 {
			return v.distance
		},
		stroke_vertex_lerp,
	)
	if len(self.polygon) < 3 {
		return
	}

	hit := false
	for part in mln_engine.tile_mask_parts(self.region.mask) {
		clear(&self.drawn)
		append(&self.drawn, ..self.polygon[:])
		tile_bounds_clip(
			stroke_part(self, part),
			&self.drawn,
			&self.clipped,
			proc(v: Stroke_Vertex, axis: int) -> f64 {
				return v.position[axis]
			},
			stroke_vertex_lerp,
		)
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
	raised, _ := bucket.heights.?
	_, viewport := bucket.mesh.(Line_Mesh_Viewport)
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
	attributes := Line_Attributes {
		progress = &progress,
	}
	shown := make([dynamic]Stroke_Vertex, context.temp_allocator)
	facing := make([dynamic]Viewport_Vertex, context.temp_allocator)
	corners := make([dynamic]Viewport_Corner, context.temp_allocator)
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
			units_per_meter = raised.units_per_meter,
			granularity     = granularity,
		}
		meters = meters[len(line):]
		if viewport {
			clear(&facing)
			clear(&corners)
			output := Line_Output_Viewport{&facing, &corners}
			add_line(output, attributes, nil, &scratch, line[:], &options, elevation)
			reserve(&shown, len(facing))
			for corner in corners {
				stroke_facing_corner(&stroke, corner.points, facing[len(shown):corner.end], &shown)
			}
		} else {
			output := Line_Output_Map{&vertices, &positions}
			add_line(output, attributes, nil, &scratch, line[:], &options, elevation)
			reserve(&shown, len(vertices))
			// The vertices of a corner share its height.
			height: f64
			for at, i in positions {
				if i == 0 || at != positions[i - 1] {
					height = stroke_height(&stroke, at)
				}
				append(&shown, stroke_map_vertex(&stroke, at, vertices[i], height))
			}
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
