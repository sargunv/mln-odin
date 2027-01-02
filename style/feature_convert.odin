package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Ring classification and the conversions between tile coordinates and
// longitude/latitude, which expressions and the tile decoders share.

// What an `Out_Of_Range` points at.
Out_Of_Range_Data :: struct {
	index: int,
	len:   int,
}

// An index past the end of a list; nil is success. The error lives in temp
// memory.
Out_Of_Range :: distinct ^Out_Of_Range_Data

@(private = "file")
out_of_range_make :: proc(index, len_: int) -> Out_Of_Range {
	return Out_Of_Range(new_clone(Out_Of_Range_Data{index = index, len = len_}, context.temp_allocator))
}

// Writes `index <index> is out of range for <len> elements`; nothing for nil.
out_of_range_format :: proc(b: ^strings.Builder, err: Out_Of_Range) {
	if err == nil {
		return
	}
	fmt.sbprintf(b, "index %d is out of range for %d elements", err.index, err.len)
}

// Twice the signed area of `ring`, positive for a ring that is clockwise
// with y down.
@(require_results)
signed_area :: proc(ring: [][2]i16) -> f64 {
	if len(ring) == 0 {
		return 0.0
	}
	prev := ring[len(ring) - 1]
	sum := i64(0)
	for p in ring {
		sum += (i64(prev.x) - i64(p.x)) * (i64(p.y) + i64(prev.y))
		prev = p
	}
	return f64(sum)
}

// Classifies an array of rings into polygons with outer rings and holes.
// Returns memory from `allocator`; free each polygon with
// `tile_feature_geometry_collection_destroy`, then the array.
@(require_results)
classify_rings :: proc(
	rings: ^Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> []Tile_Feature_Geometry_Collection {
	return classify_rings_if(rings, proc(ring: [][2]i16) -> bool {return true}, allocator)
}

// Classifies only the polygons whose outer ring passes `include`, which the
// second form gives `data`, keeping each selected polygon's holes. Returns
// memory from `allocator`; free each polygon with
// `tile_feature_geometry_collection_destroy`, then the array.
classify_rings_if :: proc {
	classify_rings_if_plain,
	classify_rings_if_data,
}

// The polygons of `classify_rings`, whose rings are `rings`' own: each polygon is
// borrowed, valid while `rings` doesn't change, and isn't destroyed: a proc that
// drops rings of one, such as `mln_engine.limit_holes`, frees none of `rings`'. The
// list is in temp memory.
@(require_results)
classify_rings_borrowed :: proc(rings: ^Tile_Feature_Geometry_Collection) -> []Tile_Feature_Geometry_Collection {
	if len(rings.rings) <= 1 {
		only := make([]Tile_Feature_Geometry_Collection, 1, context.temp_allocator)
		only[0] = {
			rings     = support.list_view(rings.rings[:]),
			heights   = rings.heights,
			triangles = support.list_view(rings.triangles[:]),
		}
		return only
	}
	// Every ring with an area, and where each polygon's end among them.
	kept := make([dynamic]Geometry_Coordinates, 0, len(rings.rings), context.temp_allocator)
	polygons := make([dynamic]Tile_Feature_Geometry_Collection, context.temp_allocator)
	exterior: Maybe(bool)
	start := 0
	end_polygon :: proc(
		polygons: ^[dynamic]Tile_Feature_Geometry_Collection,
		kept: []Geometry_Coordinates,
		start: ^int,
	) {
		if len(kept) > start^ {
			append(polygons, Tile_Feature_Geometry_Collection{rings = support.list_view(kept[start^:])})
			start^ = len(kept)
		}
	}
	for ring in rings.rings {
		area := signed_area(ring[:])
		if area == 0.0 {
			continue
		}
		clockwise := area > 0.0
		if exterior == nil {
			exterior = clockwise
		}
		if exterior == clockwise {
			end_polygon(&polygons, kept[:], &start)
		}
		append(&kept, support.list_view(ring[:]))
	}
	end_polygon(&polygons, kept[:], &start)
	return polygons[:]
}

classify_rings_if_plain :: proc(
	rings: ^Tile_Feature_Geometry_Collection,
	include: proc(ring: [][2]i16) -> bool,
	allocator := context.allocator,
) -> []Tile_Feature_Geometry_Collection {
	return classify_rings_if_data(rings, proc(ring: [][2]i16, include: proc(ring: [][2]i16) -> bool) -> bool {
			return include(ring)
		}, include, allocator)
}

classify_rings_if_data :: proc(
	rings: ^Tile_Feature_Geometry_Collection,
	include: proc(ring: [][2]i16, data: $D) -> bool,
	data: D,
	allocator := context.allocator,
) -> []Tile_Feature_Geometry_Collection {
	polygons := make([dynamic]Tile_Feature_Geometry_Collection, allocator)

	if len(rings.rings) <= 1 {
		if len(rings.rings) == 0 || include(rings.rings[0][:], data) {
			append(&polygons, tile_feature_geometry_collection_clone(rings, allocator))
		}
		return polygons[:]
	}

	polygon := tile_feature_geometry_collection_make(allocator)
	exterior: Maybe(bool)
	keep := false
	for ring in rings.rings {
		area := signed_area(ring[:])
		if area == 0.0 {
			continue
		}
		clockwise := area > 0.0
		if exterior == nil {
			exterior = clockwise
		}
		if exterior == clockwise {
			if len(polygon.rings) > 0 {
				append(&polygons, polygon)
				polygon = tile_feature_geometry_collection_make(allocator)
			}
			keep = include(ring[:], data)
		}
		if keep {
			append(&polygon.rings, slice.clone_to_dynamic(ring[:], allocator))
		}
	}

	if len(polygon.rings) > 0 {
		append(&polygons, polygon)
	} else {
		tile_feature_geometry_collection_destroy(&polygon)
	}

	return polygons[:]
}

// Converts `geometries`, the geometry of a feature of type `feature_type`
// in `tile_id`, from tile coordinates to the world square, which tile
// 0/0/0 covers from 0 to 1 on both axes, y down: the place of a map in a
// map, whose world mapping takes it to longitude/latitude. Fails with
// `Out_Of_Range` for a point feature without rings. A feature of
// `Feature_Type.Unknown` converts to `Point(NaN, NaN)`. Returns memory from
// `allocator`; free it with `geo_types.geometry_destroy`.
convert_geometry_to_world :: proc(
	feature_type: Feature_Type,
	geometries: ^Tile_Feature_Geometry_Collection,
	tile_id: Canonical_Tile_ID,
	allocator := context.allocator,
) -> (
	geometry: geo_types.Geometry(f64),
	err: Out_Of_Range,
) {
	return tile_geometry(feature_type, geometries, tile_square_make(tile_id), allocator)
}

// Converts `geometries`, the geometry of a feature of type `feature_type`
// in `tile_id`, a tile of the world square of `world`, from tile
// coordinates to longitude/latitude, every point in one batch: NaN where
// `world` has none. Fails as `convert_geometry_to_world` does. Returns
// memory from `allocator`; free it with `geo_types.geometry_destroy`.
convert_geometry :: proc(
	feature_type: Feature_Type,
	geometries: ^Tile_Feature_Geometry_Collection,
	tile_id: Canonical_Tile_ID,
	world: ^World_Mapping,
	allocator := context.allocator,
) -> (
	geometry: geo_types.Geometry(f64),
	err: Out_Of_Range,
) {
	geometry = convert_geometry_to_world(feature_type, geometries, tile_id, allocator) or_return
	places := make([dynamic][2]f64, allocator)
	defer delete(places)
	for_each_coord(&geometry, proc(coord: ^[2]f64, places: ^[dynamic][2]f64) {
			append(places, coord^)
		}, &places)
	coords := make([]Crs_Lat_Lng, len(places), allocator)
	defer delete(coords, allocator)
	slice.fill(coords, CRS_LAT_LNG_INVALID)
	world_mapping_lat_lngs_from_world(world, places[:], coords)
	// The places not taken yet.
	rest := coords
	for_each_coord(&geometry, proc(coord: ^[2]f64, rest: ^[]Crs_Lat_Lng) {
			if len(rest) > 0 {
				ll := rest[0]
				rest^ = rest[1:]
				coord^ = {ll.longitude, ll.latitude}
			}
		}, &rest)
	return geometry, nil
}

// Calls `f` with every point of `geometry`, of the kinds that
// `tile_geometry` makes, in order.
@(private = "file")
for_each_coord :: proc(geometry: ^geo_types.Geometry(f64), f: proc(coord: ^[2]f64, data: ^$D), data: ^D) {
	switch &g in geometry {
	case geo_types.Point(f64):
		f(&g.coord, data)
	case geo_types.Multi_Point(f64):
		for &point in g.points {
			f(&point.coord, data)
		}
	case geo_types.Line_String(f64):
		for &coord in g.coords {
			f(&coord, data)
		}
	case geo_types.Multi_Line_String(f64):
		for &line in g.lines {
			for &coord in line.coords {
				f(&coord, data)
			}
		}
	case geo_types.Polygon(f64):
		polygon_coords(&g, f, data)
	case geo_types.Multi_Polygon(f64):
		for &polygon in g.polygons {
			polygon_coords(&polygon, f, data)
		}
	// The conversion makes none of these.
	case geo_types.Line(f64), geo_types.Geometry_Collection(f64), geo_types.Rect(f64), geo_types.Triangle(f64):
	}
}

// Calls `f` with every point of `polygon`'s exterior, then of its interiors.
@(private = "file")
polygon_coords :: proc(polygon: ^geo_types.Polygon(f64), f: proc(coord: ^[2]f64, data: ^$D), data: ^D) {
	Visit :: struct {
		f:    proc(coord: ^[2]f64, data: ^D),
		data: ^D,
	}
	visit := Visit{f, data}
	geo_types.polygon_change_exterior(polygon, proc(exterior: ^geo_types.Line_String(f64), visit: ^Visit) {
			for &coord in exterior.coords {
				visit.f(&coord, visit.data)
			}
		}, &visit)
	geo_types.polygon_change_interiors(polygon, proc(interiors: []geo_types.Line_String(f64), visit: ^Visit) {
			for &ring in interiors {
				for &coord in ring.coords {
					visit.f(&coord, visit.data)
				}
			}
		}, &visit)
}

// A tile's square, in tile units of its zoom.
@(private)
Tile_Square :: struct {
	size, x0, y0: f64, // The world's side, and the tile's corner.
}

@(private = "file")
tile_square_make :: proc(tile: Canonical_Tile_ID) -> Tile_Square {
	return {
		size = f64(EXTENT) * support.powi(f64(2), i32(tile.z)),
		x0 = f64(EXTENT) * f64(tile.x),
		y0 = f64(EXTENT) * f64(tile.y),
	}
}

// The place in the world square of the point `p` of `tile`.
@(private = "file")
tile_square_to_world :: proc(tile: Tile_Square, p: [2]i16) -> [2]f64 {
	return {(f64(p.x) + tile.x0) / tile.size, (f64(p.y) + tile.y0) / tile.size}
}

// `geometries`, the geometry of a feature of type `feature_type` in the tile
// `tile`, as a geometry in the world square. Fails as
// `convert_geometry_to_world` does. Returns memory from `allocator`; free it
// with `geo_types.geometry_destroy`.
@(private)
tile_geometry :: proc(
	feature_type: Feature_Type,
	geometries: ^Tile_Feature_Geometry_Collection,
	tile: Tile_Square,
	allocator := context.allocator,
) -> (
	geometry: geo_types.Geometry(f64),
	err: Out_Of_Range,
) {
	line_string :: proc(
		points: [][2]i16,
		tile: Tile_Square,
		allocator: runtime.Allocator,
	) -> geo_types.Line_String(f64) {
		coords := make([dynamic][2]f64, 0, len(points), allocator)
		for p in points {
			append(&coords, tile_square_to_world(tile, p))
		}
		return {coords}
	}

	switch feature_type {
	case .Unknown:
		// A vector tile can hold a feature without a type, which a query of its
		// source's features converts.
		return geo_types.point_make(math.nan_f64(), math.nan_f64()), nil

	case .Point:
		if len(geometries.rings) == 0 {
			return {}, out_of_range_make(0, 0)
		}
		count := 0
		for ring in geometries.rings {
			count += len(ring)
		}
		if count == 1 {
			for ring in geometries.rings {
				for p in ring {
					return geo_types.Point(f64){tile_square_to_world(tile, p)}, nil
				}
			}
		}
		all := make([dynamic]geo_types.Point(f64), 0, count, allocator)
		for ring in geometries.rings {
			for p in ring {
				append(&all, geo_types.Point(f64){tile_square_to_world(tile, p)})
			}
		}
		return geo_types.Multi_Point(f64){all}, nil

	case .Line_String:
		if len(geometries.rings) == 1 {
			return line_string(geometries.rings[0][:], tile, allocator), nil
		}
		lines := make([dynamic]geo_types.Line_String(f64), 0, len(geometries.rings), allocator)
		for g in geometries.rings {
			append(&lines, line_string(g[:], tile, allocator))
		}
		return geo_types.Multi_Line_String(f64){lines}, nil

	case .Polygon:
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
		polygons := classify_rings_borrowed(geometries)
		multi_polygon := make([dynamic]geo_types.Polygon(f64), 0, len(polygons), allocator)
		for pg in polygons {
			// A polygon of no rings has an empty exterior.
			rings := pg.rings[:]
			exterior := line_string(rings[0][:] if len(rings) > 0 else nil, tile, allocator)
			interiors := make([dynamic]geo_types.Line_String(f64), 0, max(len(rings) - 1, 0), allocator)
			for ring in rings[min(1, len(rings)):] {
				append(&interiors, line_string(ring[:], tile, allocator))
			}
			append(&multi_polygon, geo_types.polygon_make(exterior, interiors))
		}
		if len(multi_polygon) == 1 {
			defer delete(multi_polygon)
			return multi_polygon[0], nil
		}
		return geo_types.Multi_Polygon(f64){multi_polygon}, nil
	}
	return {}, nil
}

// Converts `geometry` from longitude/latitude to the coordinates of
// `tile_id`, truncated toward zero and clamped to the `i16` range. Returns
// memory from `allocator`; free it with
// `tile_feature_geometry_collection_destroy`.
@(require_results)
convert_geometry_to_tile :: proc(
	geometry: ^geo_types.Geometry(f64),
	tile_id: Canonical_Tile_ID,
	allocator := context.allocator,
) -> Tile_Feature_Geometry_Collection {
	lat_lon_to_tile_coordinates :: proc(c_: [2]f64, tile: Tile_Square) -> [2]i16 {
		x := (c_.x + 180.0) * tile.size / 360.0 - tile.x0
		px := support.saturating_cast(i16, x)

		y :=
			(180.0 - (support.ln(support.tan((c_.y + 90.0) * math.PI / 360.0)) * 180.0 / math.PI)) *
				tile.size /
				360.0 -
			tile.y0
		py := support.saturating_cast(i16, y)

		return {px, py}
	}
	return Tile_Feature_Geometry_Collection {
		rings = geometry_rings(geometry, lat_lon_to_tile_coordinates, tile_square_make(tile_id), allocator),
	}
}

// The points of `geometry` as lines or rings, each through `point`, which
// gets `tile`: one for a point, its line for a line string, one per line, and
// a polygon's exterior then its interiors. A geometry collection has none.
// Returns memory from `allocator`.
@(private = "file")
geometry_rings :: proc(
	geometry: ^geo_types.Geometry($T),
	point: proc(c: [2]T, tile: Tile_Square) -> [2]i16,
	tile: Tile_Square,
	allocator := context.allocator,
) -> [dynamic][dynamic][2]i16 {
	line :: proc(
		coords: [][2]T,
		point: proc(c: [2]T, tile: Tile_Square) -> [2]i16,
		tile: Tile_Square,
		allocator: runtime.Allocator,
	) -> [dynamic][2]i16 {
		points := make([dynamic][2]i16, 0, len(coords), allocator)
		for c_ in coords {
			append(&points, point(c_, tile))
		}
		return points
	}
	polygon_rings :: proc(
		rings: ^[dynamic][dynamic][2]i16,
		polygon: ^geo_types.Polygon(T),
		point: proc(c: [2]T, tile: Tile_Square) -> [2]i16,
		tile: Tile_Square,
		allocator: runtime.Allocator,
	) {
		exterior, interiors := &polygon.exterior, polygon.interiors[:]
		// A polygon of no rings has an empty exterior.
		if len(exterior.coords) > 0 || len(interiors) > 0 {
			append(rings, line(exterior.coords[:], point, tile, allocator))
		}
		for ring in interiors {
			append(rings, line(ring.coords[:], point, tile, allocator))
		}
	}

	rings := make([dynamic][dynamic][2]i16, allocator)
	switch &g in geometry {
	case geo_types.Point(T):
		append(&rings, line({g.coord}, point, tile, allocator))
	case geo_types.Multi_Point(T):
		points := make([dynamic][2]i16, 0, len(g.points), allocator)
		for p in g.points {
			append(&points, point(p.coord, tile))
		}
		append(&rings, points)
	case geo_types.Line(T):
		append(&rings, line({g.start, g.end}, point, tile, allocator))
	case geo_types.Line_String(T):
		append(&rings, line(g.coords[:], point, tile, allocator))
	case geo_types.Multi_Line_String(T):
		for l in g.lines {
			append(&rings, line(l.coords[:], point, tile, allocator))
		}
	case geo_types.Polygon(T):
		polygon_rings(&rings, &g, point, tile, allocator)
	case geo_types.Multi_Polygon(T):
		for &polygon in g.polygons {
			polygon_rings(&rings, &polygon, point, tile, allocator)
		}
	case geo_types.Rect(T):
		polygon := geo_types.rect_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		polygon_rings(&rings, &polygon, point, tile, allocator)
	case geo_types.Triangle(T):
		polygon := geo_types.triangle_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&polygon)
		polygon_rings(&rings, &polygon, point, tile, allocator)
	case geo_types.Geometry_Collection(T):
	}
	return rings
}

// The lines or rings of a tile feature's geometry; a null geometry (nil)
// has none. Returns memory from `allocator`; free it with
// `tile_feature_geometry_collection_destroy`.
@(require_results)
to_geometry_collection :: proc(
	geom: ^geo_types.Geometry(i16),
	allocator := context.allocator,
) -> Tile_Feature_Geometry_Collection {
	if geom == nil {
		return tile_feature_geometry_collection_make(allocator)
	}
	point :: proc(c_: [2]i16, _: Tile_Square) -> [2]i16 {return c_}
	return Tile_Feature_Geometry_Collection{rings = geometry_rings(geom, point, {}, allocator)}
}
