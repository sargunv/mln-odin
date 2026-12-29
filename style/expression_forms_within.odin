package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// The geometry tests take differences and products of tile coordinates in
// `i128`, where they are exact. Rings and lines with fewer than two points
// have no edges.

@(private = "file")
Tile_Polygon :: [dynamic][dynamic][2]i64

// The largest polygon coordinate, in magnitude. A feature's coordinates,
// from a tile's `u32` coordinates and `i16` offsets, shifted by at most a
// world's width toward the polygon, stay within 2^63 of it. Differences
// then fit in 64 bits and cross products of two differences in `i128`.
@(private)
COORDINATE_LIMIT :: i64(1 << 61)

@(private = "file")
line_intersect_polygon :: proc(p1, p2: [2]i64, polygon: [][dynamic][2]i64) -> bool {
	// loop through every edge of every ring
	for ring in polygon {
		for i in 1 ..< len(ring) {
			if segment_intersect_segment(p1, p2, ring[i - 1], ring[i]) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
point_within_polygons :: proc(point: [2]i64, polygons: []Tile_Polygon, boundary_mode: Boundary_Mode) -> bool {
	for polygon in polygons {
		if point_within_polygon(point, polygon[:], boundary_mode) {
			return true
		}
	}
	return false
}

@(private)
line_string_within_polygon :: proc(line: [][2]i64, polygon: [][dynamic][2]i64) -> bool {
	// First, check if geometry points of line segments are all inside polygon
	for point in line {
		if !point_within_polygon(point, polygon, .Outside) {
			return false
		}
	}

	// Second, check if there is line segment intersecting polygon edge
	for i in 1 ..< len(line) {
		if line_intersect_polygon(line[i - 1], line[i], polygon) {
			return false
		}
	}
	return true
}

@(private = "file")
line_string_within_polygons :: proc(line: [][2]i64, polygons: []Tile_Polygon) -> bool {
	for polygon in polygons {
		if line_string_within_polygon(line, polygon[:]) {
			return true
		}
	}
	return false
}

// `point`, a place in the world square, in the coordinates of the tiles at
// `canonical`'s zoom.
@(private = "file")
world_to_tile_coordinates :: proc(point: [2]f64, canonical: Canonical_Tile_ID) -> [2]i64 {
	size := f64(EXTENT) * support.powi(f64(2), i32(canonical.z))
	// A coordinate beyond the limit, far outside the square, is clamped to it.
	limit := f64(COORDINATE_LIMIT)
	return {
		support.saturating_cast(i64, support.clamp_nan(point.x * size, -limit, limit)),
		support.saturating_cast(i64, support.clamp_nan(point.y * size, -limit, limit)),
	}
}

// The rings of `polygon`, the exterior first, in the coordinates of the
// tiles at `canonical`'s zoom, each position added to `bbox`. Returns memory
// from `allocator`.
@(private = "file")
tile_polygon :: proc(
	polygon: ^geo_types.Polygon(f64),
	bbox: ^[4]i64,
	canonical: Canonical_Tile_ID,
	allocator := context.allocator,
) -> Tile_Polygon {
	tile_ring :: proc(
		ring: ^geo_types.Line_String(f64),
		bbox: ^[4]i64,
		canonical: Canonical_Tile_ID,
		allocator: runtime.Allocator,
	) -> [dynamic][2]i64 {
		temp := make([dynamic][2]i64, 0, len(ring.coords), allocator)
		for p in ring.coords {
			coord := world_to_tile_coordinates(p, canonical)
			append(&temp, coord)
			update_bbox(bbox, coord)
		}
		return temp
	}

	interiors := polygon.interiors[:]
	result := make(Tile_Polygon, 0, 1 + len(interiors), allocator)
	append(&result, tile_ring(&polygon.exterior, bbox, canonical, allocator))
	for &ring in interiors {
		append(&result, tile_ring(&ring, bbox, canonical, allocator))
	}
	return result
}

// The polygons of `polygon_geo_set` in tile coordinates, each of its
// positions converted by `to_tile`. Returns memory from `allocator`.
@(private = "file")
tile_polygons :: proc(
	polygon_geo_set: ^geo_types.Geometry(f64),
	bbox: ^[4]i64,
	canonical: Canonical_Tile_ID,
	allocator := context.allocator,
) -> []Tile_Polygon {
	result := make([dynamic]Tile_Polygon, allocator)
	#partial switch &g in polygon_geo_set {
	case geo_types.Multi_Polygon(f64):
		reserve(&result, len(g.polygons))
		for &pg in g.polygons {
			append(&result, tile_polygon(&pg, bbox, canonical, allocator))
		}
	case geo_types.Polygon(f64):
		append(&result, tile_polygon(&g, bbox, canonical, allocator))
	case geo_types.Rect(f64):
		polygon := geo_types.rect_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		append(&result, tile_polygon(&polygon, bbox, canonical, allocator))
	case geo_types.Triangle(f64):
		polygon := geo_types.triangle_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		append(&result, tile_polygon(&polygon, bbox, canonical, allocator))
	case:
	}
	return result[:]
}

// The polygons of `polygon_geo_set`, in lng/lat, in the coordinates of the
// tiles at `canonical`'s zoom of the world square of `world`: at their
// places on its plane (`world_mapping_places_from_lat_lngs`), past
// Mercator's latitude limit too, where tile buffers reach. Where the
// projection has no finite place for one of their positions, they go where
// a GeoJSON source of a map drawn in it places them (`features_to_world`).
// Returns memory from `allocator`.
@(private = "file")
tile_polygons_in_world :: proc(
	polygon_geo_set: ^geo_types.Geometry(f64),
	canonical: Canonical_Tile_ID,
	world: ^World_Mapping,
	bbox: ^[4]i64,
	allocator := context.allocator,
) -> []Tile_Polygon {
	// Borrowed from `polygon_geo_set`, or from `converted`, the polygon of a
	// rectangle or a triangle.
	converted: geo_types.Polygon(f64)
	defer geo_types.polygon_destroy(&converted)
	polygons: []geo_types.Polygon(f64)
	#partial switch &g in polygon_geo_set {
	case geo_types.Multi_Polygon(f64):
		polygons = g.polygons[:]
	case geo_types.Polygon(f64):
		polygons = slice.from_ptr(&g, 1)
	case geo_types.Rect(f64):
		converted = geo_types.rect_to_polygon(g, allocator)
		polygons = slice.from_ptr(&converted, 1)
	case geo_types.Triangle(f64):
		converted = geo_types.triangle_to_polygon(g, allocator)
		polygons = slice.from_ptr(&converted, 1)
	case:
	}

	append_ring :: proc(coords: ^[dynamic]Crs_Lat_Lng, ring: ^geo_types.Line_String(f64)) {
		for c in ring.coords {
			append(coords, Crs_Lat_Lng{c.y, c.x})
		}
	}
	coords := make([dynamic]Crs_Lat_Lng, allocator)
	defer delete(coords)
	for &polygon in polygons {
		append_ring(&coords, &polygon.exterior)
		for &interior in polygon.interiors {
			append_ring(&coords, &interior)
		}
	}
	places := make([][2]f64, len(coords), allocator)
	defer delete(places, allocator)
	world_mapping_places_from_lat_lngs(world, coords[:], places)

	all_finite := true
	for place in places {
		if !support.is_finite(place) {
			all_finite = false
			break
		}
	}
	if all_finite {
		// The ring of the next `len(ring)` places.
		place_ring :: proc(
			ring: ^geo_types.Line_String(f64),
			places: ^[][2]f64,
			allocator: runtime.Allocator,
		) -> geo_types.Line_String(f64) {
			placed := slice.clone_to_dynamic(places[:len(ring.coords)], allocator)
			places^ = places[len(ring.coords):]
			return {placed}
		}
		remaining := places
		placed_polygons := make([dynamic]geo_types.Polygon(f64), 0, len(polygons), allocator)
		for &polygon in polygons {
			exterior := place_ring(&polygon.exterior, &remaining, allocator)
			interiors := polygon.interiors[:]
			placed_interiors := make([dynamic]geo_types.Line_String(f64), 0, len(interiors), allocator)
			for &interior in interiors {
				append(&placed_interiors, place_ring(&interior, &remaining, allocator))
			}
			append(&placed_polygons, geo_types.polygon_make(exterior, placed_interiors))
		}
		placed := geo_types.Geometry(f64)(geo_types.Multi_Polygon(f64){placed_polygons})
		defer geo_types.geometry_destroy(&placed)
		return tile_polygons(&placed, bbox, canonical, allocator)
	}
	features_ := make([dynamic]Feature(f64, Property_Map), 0, 1, allocator)
	append(
		&features_,
		feature_make(
			geo_types.geometry_clone(polygon_geo_set, allocator),
			nil,
			proc(properties: ^Property_Map) {sorted_map_destroy(properties)},
			allocator,
		),
	)
	placed_features := features_to_world(features_, world, allocator)
	defer {
		for &feature in placed_features {
			feature_destroy(&feature, allocator)
		}
		delete(placed_features)
	}
	if len(placed_features) > 0 {
		if placed, ok := &placed_features[0].geometry.?; ok {
			return tile_polygons(placed, bbox, canonical, allocator)
		}
	}
	return nil
}

@(private = "file")
update_point :: proc(p: ^[2]i64, bbox: ^[4]i64, poly_bbox: ^[4]i64, world_size: i64) {
	if p.x < poly_bbox[0] || p.x > poly_bbox[2] {
		get_shift :: proc(point: [2]i64, polygon_side: i64, size: i64) -> i64 {
			if point.x - polygon_side > size / 2 {
				return -size
			}
			if polygon_side - point.x > size / 2 {
				return size
			}
			return 0
		}

		shift := get_shift(p^, poly_bbox[0], world_size)
		if shift == 0 {
			shift = get_shift(p^, poly_bbox[2], world_size)
		}
		p.x += shift
	}
	update_bbox(bbox, p^)
}

// The world coordinate of a tile's edge, from its tile coordinate.
@(private = "file")
tile_shift :: proc(coordinate: u32) -> i64 {
	return i64(EXTENT) * i64(coordinate)
}

@(private = "file")
world_size :: proc(canonical: Canonical_Tile_ID) -> i64 {
	return support.saturating_cast(i64, f64(EXTENT) * support.powi(f64(2), i32(canonical.z)))
}

// The points of `points`, in `canonical`, in the coordinates of the tiles
// at its zoom. Where the world `wraps`, a point more than half the world
// east or west of the polygons moves a world toward them. Returns memory
// from `allocator`.
@(private = "file")
tile_points :: proc(
	points: []Geometry_Coordinate,
	canonical: Canonical_Tile_ID,
	wraps: bool,
	bbox: ^[4]i64,
	poly_bbox: ^[4]i64,
	allocator := context.allocator,
) -> [][2]i64 {
	shift := [2]i64{tile_shift(canonical.x), tile_shift(canonical.y)}
	size := world_size(canonical)
	results := make([dynamic][2]i64, 0, len(points), allocator)
	for p in points {
		point := ([2]i64)(p) + shift
		if wraps {
			update_point(&point, bbox, poly_bbox, size)
		} else {
			update_bbox(bbox, point)
		}
		append(&results, point)
	}
	return results[:]
}

// The lines of `lines`, in `canonical`, in the coordinates of the tiles at
// its zoom. Where the world `wraps`, lines that span less than half the
// world move as points do. Returns memory from `allocator`.
@(private = "file")
tile_lines :: proc(
	lines: []Geometry_Coordinates,
	canonical: Canonical_Tile_ID,
	wraps: bool,
	bbox: ^[4]i64,
	poly_bbox: ^[4]i64,
	allocator := context.allocator,
) -> [][dynamic][2]i64 {
	shift := [2]i64{tile_shift(canonical.x), tile_shift(canonical.y)}
	results := make([dynamic][dynamic][2]i64, 0, len(lines), allocator)
	for line in lines {
		line_string := make([dynamic][2]i64, 0, len(line), allocator)
		for p in line {
			point := ([2]i64)(p) + shift
			update_bbox(bbox, point)
			append(&line_string, point)
		}
		append(&results, line_string)
	}

	size := world_size(canonical)
	// An empty bbox, max below min, is narrow too.
	if wraps && intrinsics.saturating_sub(bbox[2], bbox[0]) <= size / 2 {
		bbox^ = i64_empty_bbox(i64)
		for line in results {
			for &p in line {
				update_point(&p, bbox, poly_bbox, size)
			}
		}
	}
	return results[:]
}

// Whether `feature`, in `canonical` of the world square of `world`, lies
// inside `polygon_geo_set`.
@(private = "file")
feature_within_polygons :: proc(
	feature: ^Geometry_Tile_Feature,
	canonical: Canonical_Tile_ID,
	world: ^World_Mapping,
	polygon_geo_set: ^geo_types.Geometry(f64),
) -> bool {
	poly_bbox := i64_empty_bbox(i64)
	polygons := tile_polygons_in_world(polygon_geo_set, canonical, world, &poly_bbox)
	defer {
		for polygon in polygons {
			for ring in polygon {
				delete(ring)
			}
			delete(polygon)
		}
		delete(polygons, context.allocator)
	}
	wraps := world_mapping_wraps(world)
	// Polygons without a position, such as an empty multi-polygon or a
	// polygon whose rings are empty, contain nothing.
	if len(polygons) == 0 || poly_bbox == i64_empty_bbox(i64) {
		return false
	}
	// A geometry that can't be decoded is within nothing.
	geometries, err := geometry_tile_feature_geometries(feature)
	if err != nil {
		return false
	}
	switch geometry_tile_feature_feature_type(feature) {
	case .Point:
		// A point feature without a geometry is within nothing.
		if len(geometries.rings) == 0 {
			return false
		}
		point_bbox := i64_empty_bbox(i64)
		points := tile_points(geometries.rings[0][:], canonical, wraps, &point_bbox, &poly_bbox)
		defer delete(points, context.allocator)
		if !box_within_box(&point_bbox, &poly_bbox) {
			return false
		}

		for p in points {
			if !point_within_polygons(p, polygons, .Outside) {
				return false
			}
		}
		return true
	case .Line_String:
		line_bbox := i64_empty_bbox(i64)
		multi_line_string := tile_lines(geometries.rings[:], canonical, wraps, &line_bbox, &poly_bbox)
		defer {
			for line in multi_line_string {
				delete(line)
			}
			delete(multi_line_string, context.allocator)
		}
		if !box_within_box(&line_bbox, &poly_bbox) {
			return false
		}

		for line in multi_line_string {
			if !line_string_within_polygons(line[:], polygons) {
				return false
			}
		}
		return true
	case .Unknown, .Polygon:
	}
	return false
}

@(private)
POLYGON_REQUIRED :: "'within' expression requires valid geojson source that contains polygon geometry type."

// The GeoJSON object `value`; `ok` false, with an error in `ctx`,
// otherwise. Returns memory from `allocator`; free it with
// `geojson.geo_json_destroy`.
@(private = "file")
parse_value :: proc(
	value: ^Convertible,
	ctx: ^Parsing_Context,
	allocator := context.allocator,
) -> (
	geojson_: geojson.Geo_Json,
	ok: bool,
) {
	if convertible_is_object(value) {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		geojson_, ok = convertible_to_geojson(value, &error, allocator)
		if ok && error.message == "" {
			return geojson_, true
		}
		if ok {
			geojson.geo_json_destroy(&geojson_, allocator)
		}
		parsing_context_error(ctx, error.message)
	}

	parsing_context_error(ctx, POLYGON_REQUIRED)
	return {}, false
}

// `["within", geojson]`: whether the feature lies inside the polygons.
//
// Owns its GeoJSON and polygons, both from `allocator`; free it with
// `within_destroy`.
@(private)
Within :: struct {
	geojson_source: geojson.Geo_Json, // Owned.
	geometries:     geo_types.Geometry(f64), // Owned.
	allocator:      runtime.Allocator,
}

// Returns memory from `allocator`; free it with `within_destroy`.
@(private)
within_clone :: proc(w: ^Within, allocator := context.allocator) -> Within {
	return Within {
		geojson_source = geojson.geo_json_clone(&w.geojson_source, allocator),
		geometries = geo_types.geometry_clone(&w.geometries, allocator),
		allocator = allocator,
	}
}

@(private)
within_destroy :: proc(w: ^Within) {
	geojson.geo_json_destroy(&w.geojson_source, w.allocator)
	geo_types.geometry_destroy(&w.geometries)
	w^ = {}
}

// Whether the GeoJSON and the polygons are equal.
@(private)
within_equal :: proc(a, b: ^Within) -> bool {
	return(
		geojson.geo_json_equal(&a.geojson_source, &b.geojson_source) &&
		geo_types.geometry_equal(&a.geometries, &b.geometries) \
	)
}

// A `within` crosses as its GeoJSON, as the style writes it, and finds its
// polygons again.
// impl(Wire)
@(private)
within_write :: proc(self: ^Within, w: ^mln_wire.Writer) {
	value := within_source_value(self)
	defer feature_value_destroy(&value)
	feature_value_write(&value, w)
}

// Reads what `within_write` wrote, into memory from `context.allocator`.
// impl(Wire)
@(private)
within_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Within {
	style_value := feature_value_read(Feature_Value, r) or_return
	within, err := within_try_from_feature_value(style_value)
	if err != nil {
		mln_wire.reader_fail(r, "invalid within GeoJSON")
		return {}, false
	}
	return within, true
}

// The `within` of a GeoJSON style value. Takes ownership of `value`. The error,
// the parse errors joined, lives in temp memory. Returns memory from
// `allocator`; free it with `within_destroy`.
@(private)
within_try_from_feature_value :: proc(
	value: Feature_Value,
	allocator := context.allocator,
) -> (
	within: Within,
	err: Maybe(string),
) {
	value := value
	defer feature_value_destroy(&value, allocator)
	ctx := parsing_context_without_functions(allocator)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&value)
	if geojson_source, parsed := parse_value(&convertible, &ctx, allocator); parsed {
		if within_, ok := within_from_source(geojson_source, &ctx, allocator); ok {
			return within_, nil
		}
	}
	return {}, parsing_context_combined_errors(&ctx, context.temp_allocator)
}

// The GeoJSON, as a style value. Takes ownership of `within`. Returns memory
// from `allocator`; free it with `feature_value_destroy`.
@(private)
feature_value_from_within :: proc(within: Within, allocator := context.allocator) -> Feature_Value {
	within := within
	defer within_destroy(&within)
	return within_source_value(&within, allocator)
}

// Parses `["within", geojson]`; `ok` false, with errors in `ctx`, when it isn't
// one.
@(private)
within_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	// object value, quoted with ["within", value]
	if convertible_array_length(value) != 2 {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"'within' expression requires exactly one argument, but found %d instead.",
				convertible_array_length(value) - 1,
			),
		)
		return {}, false
	}

	argument := convertible_array_member(value, 1)
	parsed_value := parse_value(&argument, ctx, context.temp_allocator) or_return
	within := within_from_source(parsed_value, ctx, context.temp_allocator) or_return
	return expr_make(new_clone(within, context.temp_allocator)), true
}

// The `within` of a GeoJSON value: of every Polygon and `MultiPolygon` in
// it, skipping its other geometries. One without a Polygon or
// `MultiPolygon`, or with an invalid geometry, is an error.
//
// Takes ownership of `geojson_source`, whose memory came from `allocator`.
// Returns memory from `allocator`; free it with `within_destroy`.
@(private = "file")
within_from_source :: proc(
	geojson_source: geojson.Geo_Json,
	ctx: ^Parsing_Context,
	allocator := context.allocator,
) -> (
	within: Within,
	ok: bool,
) {
	geojson_source := geojson_source
	polygons := make([dynamic]geo_types.Polygon(f64), allocator)
	found := false
	for source in geojson_geometries(&geojson_source, context.temp_allocator) {
		geometry_, err := geometry(geojson.geometry_clone(source, allocator), allocator)
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			geojson.error_format(&b, err)
			parsing_context_error(ctx, strings.to_string(b))
			unused := geo_types.Multi_Polygon(f64){polygons}
			geo_types.multi_polygon_destroy(&unused)
			geojson.geo_json_destroy(&geojson_source, allocator)
			return {}, false
		}
		#partial switch &g in geometry_ {
		case geo_types.Polygon(f64):
			append(&polygons, g)
		case geo_types.Multi_Polygon(f64):
			append(&polygons, ..g.polygons[:])
			delete(g.polygons)
		case:
			geo_types.geometry_destroy(&geometry_)
			continue
		}
		found = true
	}
	if !found {
		parsing_context_error(ctx, POLYGON_REQUIRED)
		delete(polygons)
		geojson.geo_json_destroy(&geojson_source, allocator)
		return {}, false
	}
	return Within {
			geometries = geo_types.Multi_Polygon(f64){polygons},
			geojson_source = geojson_source,
			allocator = allocator,
		},
		true
}

@(private)
within_eval_bool :: proc(self: ^Within, params: ^Evaluation_Context) -> bool {
	if params.feature == nil || params.canonical == nil {
		return false
	}
	feature := params.feature
	geometry_type := geometry_tile_feature_feature_type(feature)
	// Currently only support Point and LineString types in Polygon/Polygons
	if geometry_type == .Point || geometry_type == .Line_String {
		return feature_within_polygons(feature, params.canonical^, evaluation_context_world(params), &self.geometries)
	}
	support.log_event(
		.Warn,
		LOG_TARGET_GENERAL,
		"within expression currently only support Point/LineString geometry type.",
	)

	return false
}

// `["within", <the GeoJSON>]`. Returns memory from `allocator`; free it
// with `feature_value_destroy`.
@(private)
within_serialize :: proc(self: ^Within, allocator := context.allocator) -> Feature_Value {
	array := make([dynamic]Feature_Value, 0, 2, allocator)
	append(&array, feature_value_from_string("within", allocator), within_source_value(self, allocator))
	return array
}

// The GeoJSON, as a style value. Returns memory from `allocator`; free it
// with `feature_value_destroy`.
@(private = "file")
within_source_value :: proc(self: ^Within, allocator := context.allocator) -> Feature_Value {
	// Through the JSON text, which reads back as the same value.
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geojson.geo_json_to_json(&s, &self.geojson_source)
	json_, err := serde_json.from_str(strings.to_string(b), context.temp_allocator)
	if err != nil {
		json_ = nil
	}
	return json_to_value(&json_, allocator)
}
