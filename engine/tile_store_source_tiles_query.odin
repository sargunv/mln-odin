package mln_engine

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Rendered and source feature queries for `Source_Tiles`.

// Where the line of sight through `p` first meets `query.ground`; not ok
// where it meets none, or without a ground.
@(private = "file")
screen_on_ground :: proc(query: ^Rendered_Feature_Query, p: ^Screen_Coordinate) -> (hit: Ground_Hit, ok: bool) {
	ground := query.ground.? or_return
	return view_ground_at_pixel(query.view, p, &ground.elevation.elevation)
}

// Where the query looks in the world square through `p`.
@(private = "file")
screen_to_world :: proc(query: ^Rendered_Feature_Query, p: ^Screen_Coordinate) -> [2]f64 {
	hit, on_ground := screen_on_ground(query, p)
	switch {
	case !on_ground:
		return view_tile_at_pixel(query.view, p, 0).p
	case view_is_globe(query.view):
		// On the main world, where the globe's sea-level points are.
		return {support.rem_euclid(hit.world.x, 1.0), hit.world.y}
	}
	return hit.world
}

// Whether `p` looks at the globe, or at ground raised past its limb.
@(private = "file")
screen_on_planet :: proc(query: ^Rendered_Feature_Query, p: ^Screen_Coordinate) -> bool {
	if vertical_perspective_projection_screen_coordinate_hits_globe(query.view, p, 0.0) {
		return true
	}
	_, on_ground := screen_on_ground(query, p)
	return on_ground
}

// The bounding box of points, of which the geometry has at least one.
@(private = "file")
points_envelope :: proc(points: [][2]f64) -> (min_, max_: [2]f64) {
	min_ = {math.INF_F64, math.INF_F64}
	max_ = {math.NEG_INF_F64, math.NEG_INF_F64}
	for p in points {
		min_ = {support.min_num(min_.x, p.x), support.min_num(min_.y, p.y)}
		max_ = {support.max_num(max_.x, p.x), support.max_num(max_.y, p.y)}
	}
	return min_, max_
}

// The features found for `layer_id`, empty at first. Takes ownership of
// `layer_id`, which is from `allocator`, as `results` is. Borrowed: valid until
// another entry joins `results`.
@(private = "file")
results_entry :: proc(results: ^Query_Results, layer_id: string, allocator: runtime.Allocator) -> ^[dynamic]Found {
	if features, ok := &results[layer_id]; ok {
		delete(layer_id, allocator)
		return features
	}
	results[layer_id] = make([dynamic]Found, allocator)
	return &results[layer_id]
}

// Whether `found` or one of `earlier` has a feature with `feature`'s GeoJSON
// base: id, geometry and properties.
@(private = "file")
holds_feature :: proc(found: []Found, earlier: [][]Found, feature: ^Found) -> bool {
	same :: proc(a, b: ^Tile_Feature) -> bool {
		if !mln_style.identifier_equal(&a.id, &b.id) {
			return false
		}
		x, x_some := &a.geometry.?
		y, y_some := &b.geometry.?
		if x_some != y_some || (x_some && !geo_types.geometry_equal(x, y)) {
			return false
		}
		return mln_style.sorted_map_equal(&a.properties, &b.properties, mln_style.feature_value_equal)
	}
	for &other in found {
		if same(&other.feature, &feature.feature) {
			return true
		}
	}
	for list in earlier {
		for &other in list {
			if same(&other.feature, &feature.feature) {
				return true
			}
		}
	}
	return false
}

// The features the source's rendered tiles draw in `query.screen`, screen
// points from the top left. The candidate footprint follows `geometry`,
// traced over terrain and past the globe's limb
// (`query_screen_geometry`).
// With `query.ground`, the ground a frame drew of the terrain, a point finds
// features where its line of sight first meets the ground; else, and
// where it meets none, on the flat map at sea level. Every rendered
// tile is a candidate for layers that stand on the ground
// (`Query_Ground.standing`).
// For `volume` layers, which draw 3D geometry, the candidates are those
// that stand anywhere along the query's lines of sight
// (`Query_Region.geometry`).
//
// Returns memory from `allocator`; free it with `query_results_destroy`. With
// an `err`, which lives in temp memory, `result` is empty.
@(private)
source_tiles_query_rendered_features :: proc(
	self: ^Source_Tiles,
	query: ^Rendered_Feature_Query,
	geometry: []Screen_Coordinate,
	volume: bool,
	allocator := context.allocator,
) -> (
	result: Query_Results,
	err: mln_style.Error,
) {
	view, layers := query.view, query.layers
	feature_state := &self.info.feature_state

	result = make(Query_Results, allocator)
	if mln_style.sorted_map_is_empty(&self.rendered) || len(geometry) == 0 {
		return result, nil
	}

	globe := view_is_globe(view)
	ground, has_ground := query.ground.?
	whole_tiles := has_ground && ground.standing

	query_geometry := make([dynamic][2]f64, 0, len(geometry), context.temp_allocator)
	for &p in geometry {
		append(&query_geometry, screen_to_world(query, &p))
	}

	if globe {
		// The globe has no world copies, so a box across the
		// antimeridian lands on the rest of the world, which shows when
		// its slightly shrunken corners fall outside it. It moves to the
		// copy west of the main world.
		screen_min, screen_max := points_envelope(geometry)
		shrink_ := support.min_num(screen_max.x - screen_min.x, screen_max.y - screen_min.y) * 0.001
		screen_min += shrink_
		screen_max -= shrink_
		bounds_min, bounds_max := points_envelope(query_geometry[:])
		// A corner past the planet stands for the nearest point on the
		// horizon, which tells nothing about the antimeridian: a check of
		// the corners alone would lose boxes that reach into space, such
		// as the whole view of a small globe. Such corners are left out,
		// and the box's center, when it is on the planet, decides by
		// longitude for them.
		covered := true
		reaches_into_space := false
		corners := [4]Screen_Coordinate {
			screen_min,
			{screen_max.x, screen_min.y},
			{screen_min.x, screen_max.y},
			screen_max,
		}
		for &corner in corners {
			if !screen_on_planet(query, &corner) {
				reaches_into_space = true
				continue
			}
			c := screen_to_world(query, &corner)
			covered =
				covered && bounds_min.x <= c.x && c.x <= bounds_max.x && bounds_min.y <= c.y && c.y <= bounds_max.y
		}
		center := Screen_Coordinate {
			support.midpoint(screen_min.x, screen_max.x),
			support.midpoint(screen_min.y, screen_max.y),
		}
		if reaches_into_space && screen_on_planet(query, &center) {
			// The box's horizon points include the one due north or south
			// of the center, at its longitude: a center within rounding
			// of the box's edge is past it.
			EDGE :: f64(1e-9)
			c := screen_to_world(query, &center)
			covered = covered && bounds_min.x + EDGE < c.x && c.x < bounds_max.x - EDGE
		}
		if !covered {
			for &c in query_geometry {
				if c.x > 0.5 {
					c.x -= 1.0
				}
			}
		}
	}

	// What a 3D layer draws in a line of sight stands between where the
	// view starts drawing at the near plane and either ground level or,
	// when content extends below ground, `min_content_elevation` along the
	// ray. On the globe, which draws no straight lines of sight to the
	// ground, every feature of a rendered tile is a candidate.
	if volume {
		min_z := view_params(view).min_content_elevation
		endpoints := make([dynamic][2]f64, 0, len(geometry) * (2 if min_z < 0.0 else 1), context.temp_allocator)
		all_valid := true
		for &p in geometry {
			near, far, traced := view_line_of_sight(view, &p)
			if !traced {
				all_valid = false
				break
			}
			append(&endpoints, near.xy)
			if min_z < 0.0 {
				below := far
				if far.z < min_z && near.z != far.z {
					below = linalg.lerp(near, far, support.clamp_nan((min_z - near.z) / (far.z - near.z), 0.0, 1.0))
				}
				append(&endpoints, below.xy)
			}
		}
		if all_valid {
			append(&query_geometry, ..endpoints[:])
		} else {
			whole_tiles = true
		}
	}

	// The bounding box of the query.
	box_min, box_max := points_envelope(query_geometry[:])

	// Sorted by (z, y, x, wrap), so that a tile's world copies follow
	// one another.
	Sorted_Tile :: struct {
		id:    Unwrapped_Tile_ID,
		entry: ^Rendered, // Borrowed: valid until the query returns.
	}
	sorted_tiles := make([dynamic]Sorted_Tile, 0, mln_style.sorted_map_len(&self.rendered), context.temp_allocator)
	rendered := mln_style.sorted_map_iter(&self.rendered)
	for id, entry in mln_style.sorted_map_iter_next(&rendered) {
		if !entry.shadow_only {
			append(&sorted_tiles, Sorted_Tile{id, entry})
		}
	}
	slice.sort_by_cmp(sorted_tiles[:], proc(a, b: Sorted_Tile) -> slice.Ordering {
		x, y := a.id, b.id
		order := slice.cmp(x.canonical.z, y.canonical.z)
		if order == .Equal {
			order = slice.cmp(x.canonical.y, y.canonical.y)
		}
		if order == .Equal {
			order = slice.cmp(x.canonical.x, y.canonical.x)
		}
		return slice.cmp(x.wrap, y.wrap) if order == .Equal else order
	})

	max_pitch_scale_factor := f32(view_max_pitch_scale_factor(view))

	// A feature is returned once per tile, though a flat map renders the
	// tile in each world copy, and the globe tests it at three copies and
	// can render it at two wraps: each rendered tile's features, less
	// those an earlier copy of its tile found, and where its tile's
	// first copy starts among them.
	Found_By_Tile :: struct {
		id:    Unwrapped_Tile_ID,
		found: Query_Results, // Owned, from the query's `allocator`.
	}
	found_by_tile := make([dynamic]Found_By_Tile, context.temp_allocator)
	canonical_tile_start := 0
	tile_space_query_geometry := make(mln_style.Geometry_Coordinates, context.temp_allocator)
	earlier := make([dynamic][]Found, context.temp_allocator)

	for sorted in sorted_tiles {
		id := sorted.id
		tile := source_tiles_tile(self, sorted.entry.key)
		if tile == nil {
			continue
		}
		shown := tile_contents(tile)
		if shown == nil {
			continue
		}
		contents := contents_geometry(shown)
		if contents == nil {
			continue
		}

		// 2 to the power of the zoom's distance above the tile's.
		scale := f32(view_scale(view) / f64(u64(1) << (id.canonical.z & 63))) // A source's zoom can be past the bits.
		query_padding :=
			f64(max_pitch_scale_factor * geometry_contents_query_padding(contents, layers) * f32(mln_style.EXTENT)) /
			mln_style.TILE_SIZE_D /
			f64(scale) *
			map_aligned_padding_scale(view, id)

		if canonical_tile_start >= len(found_by_tile) ||
		   found_by_tile[canonical_tile_start].id.canonical != id.canonical {
			canonical_tile_start = len(found_by_tile)
		}
		tile_found := make(Query_Results, allocator)

		// The query geometry lies on the main world or, across the
		// antimeridian, west of it, and its padding reaches past either
		// side of it: a globe tile is tested at its copies west of, on and
		// east of the main world, so that a query just west of the
		// antimeridian finds the features just east of it.
		globe_copies := [3]Unwrapped_Tile_ID{{-1, id.canonical}, {0, id.canonical}, {1, id.canonical}}
		flat_copy := [?]Unwrapped_Tile_ID{id}
		copies := globe_copies[:] if globe else flat_copy[:]
		for copy_ in copies {
			tile_space_bounds_min := tile_coordinate_to_geometry_coordinate(copy_, &box_min)
			if !whole_tiles &&
			   (f64(tile_space_bounds_min.x) - query_padding >= f64(mln_style.EXTENT) ||
					   f64(tile_space_bounds_min.y) - query_padding >= f64(mln_style.EXTENT)) {
				continue
			}

			tile_space_bounds_max := tile_coordinate_to_geometry_coordinate(copy_, &box_max)
			if !whole_tiles &&
			   (f64(tile_space_bounds_max.x) + query_padding < 0.0 ||
					   f64(tile_space_bounds_max.y) + query_padding < 0.0) {
				continue
			}

			clear(&tile_space_query_geometry)
			for &c in query_geometry {
				append(&tile_space_query_geometry, tile_coordinate_to_geometry_coordinate(copy_, &c))
			}

			found := make(Query_Results, allocator)
			copy_id := unwrapped_tile_id_overscale_to(copy_, tile.id.overscaled_z)
			query_err := geometry_contents_query_rendered_features(
				contents,
				copy_id,
				&sorted.entry.mask,
				&found,
				tile_space_query_geometry[:],
				whole_tiles,
				query,
				feature_state,
				allocator,
			)
			if query_err != nil {
				query_results_destroy(&found, allocator)
				query_results_destroy(&tile_found, allocator)
				for &other in found_by_tile {
					query_results_destroy(&other.found, allocator)
				}
				query_results_destroy(&result, allocator)
				return nil, query_err
			}
			if len(found_by_tile) == canonical_tile_start && len(tile_found) == 0 {
				// No earlier copy found anything to compare with.
				delete(tile_found)
				tile_found = found
				continue
			}
			for layer_id, &features in found {
				clear(&earlier)
				for &other in found_by_tile[canonical_tile_start:] {
					if of_layer, ok := other.found[layer_id]; ok {
						append(&earlier, of_layer[:])
					}
				}
				layer_found := results_entry(&tile_found, layer_id, allocator)
				end := len(layer_found)
				for &feature in features {
					if holds_feature(layer_found[:end], earlier[:], &feature) {
						found_destroy(&feature)
					} else {
						append(layer_found, feature)
					}
				}
				delete(features)
			}
			// Its ids and features moved on.
			delete(found)
		}
		append(&found_by_tile, Found_By_Tile{id, tile_found})
	}

	// A flat map returns the world copies' features west to east, by
	// (z, y, wrap, x).
	if !globe {
		mln_style.sort_by(found_by_tile[:], proc(a, b: ^Found_By_Tile) -> slice.Ordering {
			x, y := a.id, b.id
			order := slice.cmp(x.canonical.z, y.canonical.z)
			if order == .Equal {
				order = slice.cmp(x.canonical.y, y.canonical.y)
			}
			if order == .Equal {
				order = slice.cmp(x.wrap, y.wrap)
			}
			return slice.cmp(x.canonical.x, y.canonical.x) if order == .Equal else order
		})
	}
	for of_tile in found_by_tile {
		if len(result) == 0 {
			delete(result)
			result = of_tile.found
			continue
		}
		for layer_id, features in of_tile.found {
			layer_result := results_entry(&result, layer_id, allocator)
			append(layer_result, ..features[:])
			delete(features)
		}
		delete(of_tile.found)
	}

	return result, nil
}

// The features of the source's tiles that `options` select, in
// longitude/latitude as `world`, the map's mapping, gives them. `global_state`
// can be nil. Returns memory from `allocator`: the caller frees the list and
// its features. With an `err`, which lives in temp memory, `result` is empty.
@(private)
source_tiles_query_source_features :: proc(
	self: ^Source_Tiles,
	options: ^Source_Query_Options,
	global_state: ^mln_style.Global_State_Map,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	result: [dynamic]Tile_Feature,
	err: mln_style.Error,
) {
	result = make([dynamic]Tile_Feature, allocator)
	cover := source_tiles_cover(self)
	for tile in source_tiles_cover_next(&cover) {
		contents := tile_contents(tile)
		if contents == nil {
			continue
		}
		geometry := contents_geometry(contents)
		if geometry == nil {
			continue
		}
		query_err := geometry_contents_query_source_features(
			geometry,
			tile.id,
			&result,
			options,
			global_state,
			world,
			allocator,
		)
		if query_err != nil {
			support.destroy_list(&result, tile_feature_destroy)
			return nil, query_err
		}
	}
	return result, nil
}
