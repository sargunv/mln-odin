package mln_builtins

import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Takes GeoJSON features in the world square apart into the tiler's
// geometry, and ranks their lines' points for simplification.

// The features of `features`, whose positions are in the world square,
// simplified with squared `tolerances` in world units. A feature without
// geometry or points has none. A geometry collection becomes a feature for
// each of its geometries, and, with `line_metrics`, a multi line string one
// for each line, so that each line has its own metrics.
//
// `heights` are the features' in order, which `world`'s scale puts in world
// units, or empty for two-dimensional ones, where `world` may be nil.
//
// Borrows `features`, or with `take`, which then come from `allocator`, moves
// their properties and frees their geometry, which leaves the zero values. Returns
// memory from `allocator`; free it with `feature_pool_destroy`.
@(private, require_results)
convert :: proc(
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	heights: []mln_style.Heights,
	world: ^mln_style.World_Mapping,
	tolerances: []f64,
	line_metrics: bool,
	take := false,
	allocator := context.allocator,
) -> Feature_Pool {
	pool := feature_pool_make(allocator)
	reserve(&pool.features, len(features))
	ranges := make([dynamic][2]int, allocator)
	defer delete(ranges)
	for &f, i in features {
		geometry := (&f.geometry.?) or_continue
		properties := f.properties if take else property_map_clone(&f.properties, allocator)
		if take {
			f.properties = {}
		}
		shared := mln_style.shared_property_map_create(properties, allocator)
		defer support.arc_release(shared)
		converter := Converter {
			tolerances = tolerances,
			line_metrics = line_metrics,
			has_heights = len(heights) > 0,
			like = {properties = shared, id = f.id},
			pool = &pool,
			ranges = &ranges,
		}
		if i < len(heights) {
			converter.heights = heights[i].meters[:]
			converter.like.height_mode = heights[i].mode
			converter.world = world
		}
		converter_geometry(&converter, geometry)
		if take {
			geo_types.geometry_destroy(geometry)
			f.geometry = nil
		}
	}
	return pool
}

// Takes one feature apart into `pool`. Stack-built; never stored.
@(private = "file")
Converter :: struct {
	tolerances:   []f64, // Borrowed: valid for the conversion.
	// The heights of the positions not yet read.
	heights:      []f32, // Borrowed: valid for the conversion.
	world:        ^mln_style.World_Mapping, // Borrowed: valid for the conversion. nil without heights.
	line_metrics: bool,
	// Whether the source's vertices have heights.
	has_heights:  bool,
	// A feature with the properties, the id and the height mode of those that it
	// makes.
	like:         Feature, // Borrowed: valid for the conversion.
	pool:         ^Feature_Pool, // Borrowed: valid for the conversion.
	// `simplify`'s stack.
	ranges:       ^[dynamic][2]int, // Borrowed: valid for the conversion.
}

@(private = "file")
converter_geometry :: proc(self: ^Converter, geometry: ^geo_types.Geometry(f64)) {
	pool := self.pool
	switch &g in geometry {
	case geo_types.Point(f64):
		converter_points(self, {g})
	case geo_types.Multi_Point(f64):
		converter_points(self, g.points[:])
	case geo_types.Line(f64):
		converter_lines(self, {geo_types.Line_String(f64){coords = support.list_view([][2]f64{g.start, g.end})}})
	case geo_types.Line_String(f64):
		converter_lines(self, {g})
	case geo_types.Multi_Line_String(f64):
		if !self.line_metrics {
			converter_lines(self, g.lines[:])
			return
		}
		for line in g.lines {
			converter_lines(self, {line})
		}
	case geo_types.Polygon(f64):
		converter_polygons(self, {g})
	case geo_types.Multi_Polygon(f64):
		converter_polygons(self, g.polygons[:])
	case geo_types.Rect(f64):
		polygon := geo_types.rect_to_polygon(g, pool.features.allocator)
		defer geo_types.polygon_destroy(&polygon)
		converter_polygons(self, {polygon})
	case geo_types.Triangle(f64):
		polygon := geo_types.triangle_to_polygon(g, pool.features.allocator)
		defer geo_types.polygon_destroy(&polygon)
		converter_polygons(self, {polygon})
	case geo_types.Geometry_Collection(f64):
		for &member in g.geometries {
			converter_geometry(self, &member)
		}
	}
}

// Adds the vertices at `coords`, each with the next height. Returns their bounds.
@(private = "file")
converter_vertices :: proc(self: ^Converter, coords: [][2]f64) -> Bbox {
	bbox := BBOX_EMPTY
	vertices := &self.pool.vertices
	for xy in coords {
		meters := f32(0.0)
		if len(self.heights) > 0 {
			meters, self.heights = self.heights[0], self.heights[1:]
		}
		vertices_push(vertices, vertex_make(xy.x, xy.y, meters), self.has_heights)
		bbox_extend_point(&bbox, xy)
	}
	return bbox
}

// Use one scale along a path so that cutting it preserves distances. On
// Mercator take the scale at its first point.
@(private = "file", require_results)
converter_height_scale :: proc(self: ^Converter, coords: [][2]f64) -> f64 {
	if self.world == nil {
		return 0.0
	}
	if mln_style.world_mapping_equal(self.world^, mln_style.mercator) && len(coords) > 0 {
		if position, err := mln_style.world_mapping_lat_lng_from_world(self.world, &coords[0]); err == nil {
			return 1.0 / mln_style.world_mapping_height_meters_per_world_unit(self.world, &position)
		}
	}
	return 1.0 / mln_style.world_mapping_world_extent_meters(self.world)
}

// Ranks the pool's vertices from `start` on.
@(private = "file")
converter_simplify :: proc(self: ^Converter, start: int, height_scale: f64) {
	vertices := &self.pool.vertices
	meters := vertices.meters[start:] if self.has_heights else nil
	simplify(vertices.coords[start:], vertices.min_zoom[start:], meters, self.tolerances, height_scale, self.ranges)
}

// Adds a feature of `points`, unless there are none.
@(private = "file")
converter_points :: proc(self: ^Converter, points: []geo_types.Point(f64)) {
	start := len(self.pool.vertices.coords)
	bbox := BBOX_EMPTY
	for &point in points {
		bbox_extend(&bbox, converter_vertices(self, {point.coord}))
	}
	if end := len(self.pool.vertices.coords); end > start {
		feature_pool_push(self.pool, &self.like, .Points, parts_range(start, end), bbox, u32(end - start))
	}
}

// Adds a feature of `lines`, unless they have no points.
@(private = "file")
converter_lines :: proc(self: ^Converter, lines: []geo_types.Line_String(f64)) {
	pool := self.pool
	first_line, first_vertex := len(pool.lines), len(pool.vertices.coords)
	bbox := BBOX_EMPTY
	for line in lines {
		coords := line.coords[:]
		if len(coords) == 0 {
			continue
		}
		height_scale := converter_height_scale(self, coords)
		start := len(pool.vertices.coords)
		line_bbox := converter_vertices(self, coords)
		end := len(pool.vertices.coords)
		length := f64(0.0)
		for i in start + 1 ..< end {
			a, b := vertices_get(&pool.vertices, i - 1), vertices_get(&pool.vertices, i)
			length += vertex_distance(a, b, height_scale)
		}
		converter_simplify(self, start, height_scale)
		append(
			&pool.lines,
			Line {
				points = parts_range(start, end),
				bbox = line_bbox,
				height_scale = height_scale,
				length = length,
				end = length,
			},
		)
		bbox_extend(&bbox, line_bbox)
	}
	if count := len(pool.vertices.coords) - first_vertex; count > 0 {
		feature_pool_push(pool, &self.like, .Lines, parts_range(first_line, len(pool.lines)), bbox, u32(count))
	}
}

// Adds a ring of `coords`, closed if it isn't, and returns its bounds.
@(private = "file", require_results)
converter_ring :: proc(self: ^Converter, coords: [][2]f64) -> Bbox {
	if len(coords) == 0 {
		return BBOX_EMPTY
	}
	vertices := &self.pool.vertices
	height_scale := converter_height_scale(self, coords)
	start := len(vertices.coords)
	bbox := converter_vertices(self, coords)
	first := vertices_get(vertices, start)
	if !vertex_same_position(first, vertices_get(vertices, len(vertices.coords) - 1)) {
		vertices_push(vertices, first, self.has_heights)
	}
	points := vertices.coords[start:]
	area := f64(0.0)
	for i in 1 ..< len(points) {
		area += points[i - 1].x * points[i].y - points[i].x * points[i - 1].y
	}
	converter_simplify(self, start, height_scale)
	append(&self.pool.rings, Ring{parts_range(start, len(vertices.coords)), abs(area) / 2.0})
	return bbox
}

// Adds a feature of `polygons`, unless they have no points.
@(private = "file")
converter_polygons :: proc(self: ^Converter, polygons: []geo_types.Polygon(f64)) {
	pool := self.pool
	first_polygon, first_vertex := len(pool.polygons), len(pool.vertices.coords)
	bbox := BBOX_EMPTY
	for &polygon in polygons {
		first_ring := len(pool.rings)
		polygon_bbox := converter_ring(self, polygon.exterior.coords[:])
		for interior in polygon.interiors {
			bbox_extend(&polygon_bbox, converter_ring(self, interior.coords[:]))
		}
		if len(pool.rings) == first_ring {
			continue
		}
		append(&pool.polygons, Polygon{rings = parts_range(first_ring, len(pool.rings)), bbox = polygon_bbox})
		bbox_extend(&bbox, polygon_bbox)
	}
	if count := len(pool.vertices.coords) - first_vertex; count > 0 {
		feature_pool_push(
			pool,
			&self.like,
			.Polygons,
			parts_range(first_polygon, len(pool.polygons)),
			bbox,
			u32(count),
		)
	}
}
