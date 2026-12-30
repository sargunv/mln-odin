package mln_style

import "base:runtime"
import "core:math"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Converts GeoJSON from lng/lat to the world square of a map's projection,
// where the map tiles it.

// Features in lng/lat, or in a world square.
@(private = "file")
Features :: [dynamic]Feature(f64, Property_Map)

// The longitude step, in degrees, between the positions that an edge along
// a limit of the latitude range gets, so that it follows the parallel in
// the projection instead of cutting across it.
@(private = "file")
PARALLEL_STEP :: f64(10.0)

// A turn around the pole, in degrees of longitude, past which an edge along
// a parallel traces it again.
@(private = "file")
TURN :: f64(360.0)

// `features` with every position moved from lng/lat to its place in the
// world square of `world`. A registered projection gets them in one batch.
//
// The positions of lines and rings that reach past the projection's
// latitude range move onto it first, and an edge that then runs along it
// gets a position every 10 degrees of longitude, over a turn at most, so
// that what lies past it, such as the far pole of a polar projection, ends
// up along it, off the map. Points move as they are. A position that isn't
// a lng/lat, or that the projection has no finite place for, is left out,
// and a geometry left without positions with it.
//
// Takes ownership of `features`, whose geometries come from `allocator`, as
// the result's do; the geometries it replaces are freed.
@(require_results)
features_to_world :: proc(features: Features, world: ^World_Mapping, allocator := context.allocator) -> Features {
	return source_features_into_world({features = features}, world, allocator).features
}

// Projects as `features_to_world` does, interpolating heights along parallels
// and dropping the heights of positions without a place. Takes ownership of
// `self`, whose memory comes from `allocator`, as the result's does.
@(require_results)
source_features_into_world :: proc(
	self: Source_Features,
	world: ^World_Mapping,
	allocator := context.allocator,
) -> Source_Features {
	self := self
	latitudes := world_mapping_latitude_range(world)
	range := Onto_Latitude_Range {
		south = latitudes[0],
		north = latitudes[1],
	}
	source_features_map(&self, &range, allocator)
	if world_mapping_equal(world^, mercator) {
		for &feature in self.features {
			if geometry, ok := &feature.geometry.?; ok {
				for_each_position(geometry, proc(position: ^[2]f64, world: ^World_Mapping) {
						coord := [1]Crs_Lat_Lng{{position.y, position.x}}
						place: [1][2]f64
						world_mapping_world_from_lat_lngs(world, coord[:], place[:])
						position^ = place[0]
					}, &mercator)
			}
		}
		return self
	}

	coords := make([dynamic]Crs_Lat_Lng)
	defer delete(coords)
	for &feature in self.features {
		if geometry, ok := &feature.geometry.?; ok {
			for_each_position(geometry, proc(position: ^[2]f64, coords: ^[dynamic]Crs_Lat_Lng) {
					append(coords, Crs_Lat_Lng{position.y, position.x})
				}, &coords)
		}
	}
	converted := make([][2]f64, len(coords))
	defer delete(converted)
	world_mapping_world_from_lat_lngs(world, coords[:], converted)
	// Drop positions without a finite place before making polygons. A NaN at
	// both ends of a ring would make `polygon_make` add another closing point.
	places := Places{converted}
	source_features_map(&self, &places, allocator)
	return self
}

// Maps each feature's geometry with `positions`, and its heights with it.
@(private = "file")
source_features_map :: proc(self: ^Source_Features, positions: ^$P, allocator: runtime.Allocator) {
	for &feature, i in self.features {
		heights: ^Heights
		if list, ok := &self.heights.?; ok && i < len(list) {
			heights = &list[i]
		}
		z: Elevations
		if heights != nil {
			z = {
				input  = heights.meters[:],
				output = make([dynamic]f32, 0, len(heights.meters), allocator),
			}
		}
		if geometry, ok := feature.geometry.?; ok {
			feature.geometry = map_geometry(geometry, positions, &z, allocator)
		}
		if heights != nil {
			delete(heights.meters)
			heights.meters = z.output
		}
	}
}

// Reads heights in the same order as positions, and keeps one for each position
// that is retained or added. Those of a two-dimensional feature stay empty.
@(private)
Elevations :: struct {
	input:  []f32, // Borrowed: valid while the feature is mapped.
	output: [dynamic]f32,
}

// The height of the next position; nil in two dimensions.
@(private = "file")
elevations_next :: proc(self: ^Elevations) -> Maybe(f32) {
	if len(self.input) == 0 {
		return nil
	}
	z := self.input[0]
	self.input = self.input[1:]
	return z
}

// Moves past the height of the next position, and keeps it if `keep`, which it
// returns.
@(private = "file")
elevations_retain :: proc(self: ^Elevations, keep: bool) -> bool {
	if z, ok := elevations_next(self).?; ok && keep {
		append(&self.output, z)
	}
	return keep
}

// Calls `visit` with each position of `geometry`, in order.
@(private = "file")
for_each_position :: proc(geometry: ^geo_types.Geometry(f64), visit: proc(position: ^[2]f64, data: ^$D), data: ^D) {
	switch &g in geometry {
	case geo_types.Point(f64):
		visit(&g.coord, data)
	case geo_types.Line(f64):
		visit(&g.start, data)
		visit(&g.end, data)
	case geo_types.Line_String(f64):
		for &position in g.coords {
			visit(&position, data)
		}
	case geo_types.Polygon(f64):
		for_each_polygon_position(&g, visit, data)
	case geo_types.Multi_Point(f64):
		for &point in g.points {
			visit(&point.coord, data)
		}
	case geo_types.Multi_Line_String(f64):
		for &line in g.lines {
			for &position in line.coords {
				visit(&position, data)
			}
		}
	case geo_types.Multi_Polygon(f64):
		for &polygon in g.polygons {
			for_each_polygon_position(&polygon, visit, data)
		}
	case geo_types.Geometry_Collection(f64):
		for &member in g.geometries {
			for_each_position(&member, visit, data)
		}
	case geo_types.Rect(f64):
		min_, max_ := g.min, g.max
		visit(&min_, data)
		visit(&max_, data)
		g = geo_types.rect_make(min_, max_)
	case geo_types.Triangle(f64):
		corners := geo_types.triangle_to_array(&g)
		for &corner in corners {
			visit(&corner, data)
		}
		g = geo_types.triangle_make(corners[0], corners[1], corners[2])
	}
}

@(private = "file")
for_each_polygon_position :: proc(
	polygon: ^geo_types.Polygon(f64),
	visit: proc(position: ^[2]f64, data: ^$D),
	data: ^D,
) {
	Visit :: struct {
		call: proc(position: ^[2]f64, data: ^D),
		data: ^D,
	}
	visit := Visit{visit, data}
	geo_types.polygon_change_exterior(polygon, proc(ring: ^geo_types.Line_String(f64), visit: ^Visit) {
			for &position in ring.coords {
				visit.call(&position, visit.data)
			}
		}, &visit)
	geo_types.polygon_change_interiors(polygon, proc(rings: []geo_types.Line_String(f64), visit: ^Visit) {
			for &ring in rings {
				for &position in ring.coords {
					visit.call(&position, visit.data)
				}
			}
		}, &visit)
}

// How a geometry's positions map: points one by one, and lines and rings as a
// whole, which may gain or lose positions. The procs of each mapping, marked
// `// impl(Positions)`, are gathered by derive_gen into the groups
// `positions_point` (the position that `position` maps to, if any) and
// `positions_line` (the positions that the line or ring `positions` maps to,
// whose heights go through `z`).

// `geometry` with its positions mapped by `positions`, or nil for a point
// that maps to none. Lines and rectangles become line strings and polygons,
// which can gain positions. Takes ownership of `geometry`, whose arrays come
// from `allocator`, as the result's do.
@(private = "file")
map_geometry :: proc(
	geometry: geo_types.Geometry(f64),
	positions: ^$P,
	z: ^Elevations,
	allocator := context.allocator,
) -> Maybe(geo_types.Geometry(f64)) {
	switch g in geometry {
	case geo_types.Point(f64):
		position, ok := positions_point(positions, g.coord)
		if !elevations_retain(z, ok) {
			return nil
		}
		return geo_types.Point(f64){position}
	case geo_types.Multi_Point(f64):
		points := g.points
		kept := 0
		for point in points {
			if position, ok := positions_point(positions, point.coord); elevations_retain(z, ok) {
				points[kept] = {position}
				kept += 1
			}
		}
		resize(&points, kept)
		return geo_types.Multi_Point(f64){points}
	case geo_types.Line(f64):
		line := make([dynamic][2]f64, 0, 2, allocator)
		append(&line, g.start, g.end)
		return geo_types.Line_String(f64){positions_line(positions, line, z)}
	case geo_types.Line_String(f64):
		return geo_types.Line_String(f64){positions_line(positions, g.coords, z)}
	case geo_types.Multi_Line_String(f64):
		for &line in g.lines {
			line.coords = positions_line(positions, line.coords, z)
		}
		return g
	case geo_types.Polygon(f64):
		return map_polygon(g, positions, z, allocator)
	case geo_types.Multi_Polygon(f64):
		for &polygon in g.polygons {
			polygon = map_polygon(polygon, positions, z, allocator)
		}
		return g
	case geo_types.Rect(f64):
		return map_polygon(geo_types.rect_to_polygon(g, allocator), positions, z, allocator)
	case geo_types.Triangle(f64):
		return map_polygon(geo_types.triangle_to_polygon(g, allocator), positions, z, allocator)
	case geo_types.Geometry_Collection(f64):
		geometries := g.geometries
		kept := 0
		for member in geometries {
			if mapped, ok := map_geometry(member, positions, z, allocator).?; ok {
				geometries[kept] = mapped
				kept += 1
			}
		}
		resize(&geometries, kept)
		return geo_types.Geometry_Collection(f64){geometries}
	}
	return {}
}

// Takes ownership of `polygon`, whose rings come from `allocator`, as the
// result's do.
@(private = "file")
map_polygon :: proc(
	polygon: geo_types.Polygon(f64),
	positions: ^$P,
	z: ^Elevations,
	allocator := context.allocator,
) -> geo_types.Polygon(f64) {
	map_ring :: proc(ring: ^geo_types.Line_String(f64), positions: ^P, z: ^Elevations) {
		start := len(z.output)
		ring.coords = positions_line(positions, ring.coords, z)
		// `polygon_make` closes a ring whose endpoint was removed.
		if !geo_types.line_string_is_closed(ring) && start < len(z.output) {
			append(&z.output, z.output[start])
		}
	}
	exterior, interiors := geo_types.polygon_into_inner(polygon)
	map_ring(&exterior, positions, z)
	for &ring in interiors {
		map_ring(&ring, positions, z)
	}
	return geo_types.polygon_make(exterior, interiors)
}

// Whether `position` is a lng/lat: a finite longitude and a latitude within
// 90 degrees of the equator.
@(private = "file")
is_lng_lat :: proc(position: [2]f64) -> bool {
	return support.is_finite(position.x) && abs(position.y) <= 90.0
}

// Lines and rings moved onto a latitude range, still in lng/lat, and
// positions that aren't lng/lat left out.
@(private)
Onto_Latitude_Range :: struct {
	south: f64,
	north: f64,
}

// Whether `latitude` is a limit of the range short of a pole, along which an
// edge follows the parallel.
@(private = "file")
onto_latitude_range_is_limit :: proc(self: ^Onto_Latitude_Range, latitude: f64) -> bool {
	return (latitude == self.south && self.south > -90.0) || (latitude == self.north && self.north < 90.0)
}

// impl(Positions)
@(private)
onto_latitude_range_point :: proc(self: ^Onto_Latitude_Range, position: [2]f64) -> (mapped: [2]f64, ok: bool) {
	if !is_lng_lat(position) {
		return {}, false
	}
	return position, true
}

// Takes ownership of `positions`; the result comes from its allocator.
// impl(Positions)
@(private)
onto_latitude_range_line :: proc(
	self: ^Onto_Latitude_Range,
	positions: [dynamic][2]f64,
	z: ^Elevations,
) -> [dynamic][2]f64 {
	positions := positions
	within := true
	for position in positions {
		if !(position.y >= self.south && position.y <= self.north) {
			within = false
			break
		}
	}
	if within {
		kept := 0
		for position in positions {
			if elevations_retain(z, is_lng_lat(position)) {
				positions[kept] = position
				kept += 1
			}
		}
		resize(&positions, kept)
		return positions
	}
	line := make([dynamic][2]f64, 0, len(positions), positions.allocator)
	add :: proc(line: ^[dynamic][2]f64, position: [2]f64, z: ^Elevations, height: Maybe(f32)) {
		if is_lng_lat(position) {
			append(line, position)
			if meters, ok := height.?; ok {
				append(&z.output, meters)
			}
		}
	}
	previous_longitude := 0.0
	previous_latitude := math.nan_f64()
	previous_height: Maybe(f32)
	for position in positions {
		height := elevations_next(z)
		if !support.is_finite(position.x) || math.is_nan(position.y) {
			continue
		}
		latitude := support.min_num(support.max_num(position.y, self.south), self.north)
		if latitude == previous_latitude && onto_latitude_range_is_limit(self, latitude) {
			span := parallel_span(position.x - previous_longitude)
			steps := support.saturating_cast(u32, support.ceil(abs(span) / PARALLEL_STEP))
			for step in 1 ..< steps {
				longitude := previous_longitude + span * f64(step) / f64(steps)
				interpolated: Maybe(f32)
				a, has_a := previous_height.?
				b, has_b := height.?
				if has_a && has_b {
					sum := f64(a) * f64(steps - step) + f64(b) * f64(step)
					interpolated = f32(sum / f64(steps))
				}
				add(&line, {longitude, latitude}, z, interpolated)
			}
		}
		add(&line, {position.x, latitude}, z, height)
		previous_height = height
		previous_longitude = position.x
		previous_latitude = latitude
	}
	delete(positions)
	return line
}

// The longitude that an edge along a parallel, spanning `span` degrees,
// gets positions over: `span` up to a turn, and past one what is left of
// it after its whole turns, or a turn if nothing is, which ends where
// `span` does and draws the same parallel.
@(private = "file")
parallel_span :: proc(span: f64) -> f64 {
	if abs(span) <= TURN {
		return span
	}
	rest := math.mod(span, TURN)
	return math.copy_sign(TURN, span) if rest == 0.0 else rest
}

// A registered projection's places of the positions, in the order that
// `map_geometry` reads them. Positions without a finite one are left out.
@(private)
Places :: struct {
	rest: [][2]f64, // Borrowed: valid while the features are mapped.
}

// impl(Positions)
@(private)
places_point :: proc(self: ^Places, _: [2]f64) -> (mapped: [2]f64, ok: bool) {
	if len(self.rest) == 0 {
		return {}, false
	}
	place := self.rest[0]
	self.rest = self.rest[1:]
	return place, support.is_finite(place)
}

// Takes ownership of `positions`; the result reuses it.
// impl(Positions)
@(private)
places_line :: proc(self: ^Places, positions: [dynamic][2]f64, z: ^Elevations) -> [dynamic][2]f64 {
	positions := positions
	kept := 0
	for position in positions {
		if place, ok := places_point(self, position); elevations_retain(z, ok) {
			positions[kept] = place
			kept += 1
		}
	}
	resize(&positions, kept)
	return positions
}
