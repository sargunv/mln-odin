package mln_builtins

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"

// Writes features in a tile's coordinates.

// A tile's features.
//
// All it owns comes from one allocator.
@(private)
Tile :: struct {
	features:       Tile_Features, // Owned.
	// The features' heights, or empty for two-dimensional ones.
	heights:        [dynamic]mln_style.Heights, // Owned.
	// The source distances of clipped lines
	// (`mln_engine.Feature_Parts.line_distances`).
	line_distances: [dynamic]Maybe(mln_style.Line_Distances), // Owned.
	// The polygons that the tile holds a part of, whole
	// (`mln_engine.Feature_Parts.whole_polygons`).
	whole_polygons: [dynamic]mln_engine.Whole_Polygon, // Owned.
	// The points of the features it was written from.
	num_points:     u32,
}

// Writes the features of `src` in the coordinates of tile `id`, `extent` units
// wide, leaving out what simplifying with `tolerance` (in the unit
// square) drops. A polygon that the tile holds a part of, and that is
// less than `whole_under` across (in the unit square), is written whole
// as well. Returns memory from `allocator`.
@(private, require_results)
tile_make :: proc(
	src: ^Feature_Pool,
	id: Tile_Id,
	extent: u16,
	tolerance: f64,
	whole_under: f64,
	line_metrics: bool,
	allocator := context.allocator,
) -> Tile {
	writer := Writer {
		zoom         = id.z,
		z2           = support.powi(f64(2.0), i32(id.z)),
		x            = f64(id.x),
		y            = f64(id.y),
		extent       = f64(extent),
		tolerance    = tolerance,
		sq_tolerance = tolerance * tolerance,
		whole_under  = whole_under,
		line_metrics = line_metrics,
	}
	tile := Tile {
		features       = make(Tile_Features, 0, len(src.features), allocator),
		heights        = make([dynamic]mln_style.Heights, allocator),
		line_distances = make([dynamic]Maybe(mln_style.Line_Distances), allocator),
		whole_polygons = make([dynamic]mln_engine.Whole_Polygon, allocator),
	}
	for &feature in src.features {
		tile.num_points += feature.num_points
		writer_write(&writer, src, &feature, &tile)
	}
	return tile
}

@(private = "file")
Writer :: struct {
	zoom:         u8,
	z2:           f64,
	x:            f64,
	y:            f64,
	extent:       f64,
	tolerance:    f64,
	sq_tolerance: f64,
	whole_under:  f64,
	line_metrics: bool,
}

// What it adds to `out` comes from the allocator of `out.features`.
@(private = "file")
writer_write :: proc(self: ^Writer, src: ^Feature_Pool, feature: ^Feature, out: ^Tile) {
	allocator := out.features.allocator
	// What a feature has before it is known how much is kept of it.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	// Strong: a map of its own, or nil for the feature's.
	properties: ^mln_style.Shared_Property_Map
	geometry: geo_types.Geometry(i16)
	// nil for a two-dimensional feature.
	heights: ^mln_style.Heights
	feature_heights: mln_style.Heights
	if mode, ok := feature.height_mode.?; ok {
		feature_heights = {
			mode   = mode,
			meters = make([dynamic]f32, allocator),
		}
		heights = &feature_heights
	}
	written := false
	defer if !written && heights != nil {
		mln_style.heights_destroy(heights)
	}
	parts := feature.parts
	switch feature.kind {
	case .Points:
		coords := src.vertices.coords[parts.start:parts.end]
		if heights != nil {
			append(&heights.meters, ..src.vertices.meters[parts.start:parts.end])
		}
		if len(coords) == 1 {
			geometry = geo_types.Point(i16){writer_transform(self, coords[0])}
		} else {
			points := make([dynamic]geo_types.Point(i16), 0, len(coords), allocator)
			for xy in coords {
				append(&points, geo_types.Point(i16){writer_transform(self, xy)})
			}
			geometry = geo_types.Multi_Point(i16){points}
		}
	case .Lines:
		lines := src.lines[parts.start:parts.end]
		kept := make([dynamic]geo_types.Line_String(i16), 0, len(lines), context.temp_allocator)
		first: ^Line
		for &line_ in lines {
			if !(line_.length > self.tolerance) {
				continue
			}
			if first == nil {
				first = &line_
			}
			coords := writer_kept(self, &src.vertices, line_.points, heights, allocator)
			append(&kept, geo_types.Line_String(i16){coords})
		}
		switch len(kept) {
		case 0:
			return
		case 1:
			if self.line_metrics {
				properties = mln_style.shared_property_map_create(
					with_clip_range(&feature.properties.property_map, first, allocator),
					allocator,
				)
				// Preserve the source distances before rounding and
				// simplification change the length of this piece.
				if first.start > 0.0 || first.end < first.length {
					scale := self.z2 * self.extent
					for len(out.line_distances) < len(out.features) {
						append(&out.line_distances, nil)
					}
					append(
						&out.line_distances,
						mln_style.Line_Distances {
							start = first.start * scale,
							end = first.end * scale,
							offset = first.offset,
						},
					)
				}
			}
			geometry = kept[0]
		case:
			geometry = geo_types.Multi_Line_String(i16){slice.clone_to_dynamic(kept[:], allocator)}
		}
	case .Polygons:
		kept := make([dynamic]geo_types.Polygon(i16), 0, parts.end - parts.start, context.temp_allocator)
		for &polygon in src.polygons[parts.start:parts.end] {
			rings := src.rings[polygon.rings.start:polygon.rings.end]
			part := writer_polygon(self, &src.vertices, rings, heights, allocator) or_continue
			// The polygon again, as it was before it was cut, if the tile has it
			// whole.
			if whole := polygon.whole; whole != nil && whole_is_under(whole.bbox, self.whole_under) {
				if all, ok := writer_polygon(self, &whole.vertices, whole.rings, nil, allocator); ok {
					append(
						&out.whole_polygons,
						mln_engine.Whole_Polygon {
							feature = u32(len(out.features)),
							part = u32(len(kept)),
							polygon = all,
						},
					)
				}
			}
			append(&kept, part)
		}
		switch len(kept) {
		case 0:
			return
		case 1:
			geometry = kept[0]
		case:
			geometry = geo_types.Multi_Polygon(i16){slice.clone_to_dynamic(kept[:], allocator)}
		}
	}
	if properties == nil {
		properties = support.arc_clone(feature.properties)
	}
	if heights != nil {
		append(&out.heights, heights^)
	}
	written = true
	append(
		&out.features,
		mln_engine.Geo_Json_Feature {
			geometry = geometry,
			properties = properties,
			id = mln_style.identifier_clone(&feature.id, allocator),
			destroy_p = mln_style.shared_property_map_release,
		},
	)
}

// The tile coordinates of `xy`.
@(private = "file", require_results)
writer_transform :: #force_inline proc(self: ^Writer, xy: [2]f64) -> [2]i16 {
	return {
		support.saturating_cast(i16, support.round((xy.x * self.z2 - self.x) * self.extent)),
		support.saturating_cast(i16, support.round((xy.y * self.z2 - self.y) * self.extent)),
	}
}

// Positions retained by simplification at this zoom, whose heights go on
// `heights` unless that is nil. Returns memory from `allocator`.
@(private = "file", require_results)
writer_kept :: proc(
	self: ^Writer,
	vertices: ^Vertices,
	range: Parts_Range,
	heights: ^mln_style.Heights,
	allocator := context.allocator,
) -> [dynamic][2]i16 {
	coords := vertices.coords[range.start:range.end]
	min_zoom := vertices.min_zoom[range.start:range.end]
	count := 0
	for zoom in min_zoom {
		count += int(zoom <= self.zoom)
	}
	kept := make([dynamic][2]i16, 0, count, allocator)
	for zoom, i in min_zoom {
		if zoom <= self.zoom {
			append(&kept, writer_transform(self, coords[i]))
			if heights != nil {
				append(&heights.meters, vertices.meters[int(range.start) + i])
			}
		}
	}
	return kept
}

// The polygon of the rings larger than the tolerance, if any is, whose heights
// go on `heights` unless that is nil. Returns
// memory from `allocator`; free it with `geo_types.polygon_destroy`.
@(private = "file", require_results)
writer_polygon :: proc(
	self: ^Writer,
	vertices: ^Vertices,
	rings: []Ring,
	heights: ^mln_style.Heights,
	allocator := context.allocator,
) -> (
	polygon: geo_types.Polygon(i16),
	ok: bool,
) {
	count := 0
	for ring_ in rings {
		count += int(ring_.area > self.sq_tolerance)
	}
	if count == 0 {
		return {}, false
	}
	exterior: geo_types.Line_String(i16)
	interiors := make([dynamic]geo_types.Line_String(i16), 0, count - 1, allocator)
	has_exterior := false
	for ring_, i in rings {
		if !(ring_.area > self.sq_tolerance) {
			continue
		}
		coords := writer_kept(self, vertices, ring_.points, heights, allocator)
		if rewind(coords[:], i == 0) && heights != nil {
			slice.reverse(heights.meters[len(heights.meters) - len(coords):])
		}
		if !has_exterior {
			exterior = geo_types.Line_String(i16){coords}
			has_exterior = true
		} else {
			append(&interiors, geo_types.Line_String(i16){coords})
		}
	}
	return geo_types.polygon_make(exterior, interiors), true
}

// `properties` with where along its whole line `line` starts and ends, as a
// fraction of the line's length, in `mapbox_clip_start` and
// `mapbox_clip_end`, unless they're there already. A line gradient reads
// them. Copies `properties` into memory from `allocator`; free the result with
// `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
with_clip_range :: proc(
	properties: ^mln_style.Property_Map,
	line_: ^Line,
	allocator := context.allocator,
) -> mln_style.Property_Map {
	result := property_map_clone(properties, allocator)
	start := mln_style.sorted_map_entry(&result, strings.clone("mapbox_clip_start", allocator))
	mln_style.entry_or_insert(start, mln_style.Feature_Value(line_.start / line_.length))
	end := mln_style.sorted_map_entry(&result, strings.clone("mapbox_clip_end", allocator))
	mln_style.entry_or_insert(end, mln_style.Feature_Value(line_.end / line_.length))
	return result
}

// Winds an outer ring clockwise and a hole counterclockwise, with y down,
// as the vector tile spec wants, so that a fill layer can tell a polygon's
// rings apart by their winding. This works on the rounded coordinates, so
// that the winding holds for the coordinates the tile carries. Returns whether
// it reversed the ring.
@(private = "file", require_results)
rewind :: proc(ring_: [][2]i16, outer: bool) -> bool {
	area := i64(0)
	j := len(ring_) - 1
	for p, i in ring_ {
		q := ring_[j]
		area += (i64(p.x) - i64(q.x)) * (i64(p.y) + i64(q.y))
		j = i
	}
	if (area > 0) == outer {
		slice.reverse(ring_)
		return true
	}
	return false
}
