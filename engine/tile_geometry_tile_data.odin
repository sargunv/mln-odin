package mln_engine

import "core:slice"
import mln_style "mln:style"
import "mln:support"
import i_float "mln:third_party/i_float"
import i_overlay "mln:third_party/i_overlay"
import i_shape "mln:third_party/i_shape"

// Polygon fixup runs on i_overlay. Ring classification
// and the conversions to and from longitude/latitude are in
// `mln_style` (feature_convert.odin), where expressions reach them.

// Repairs the rings of a polygon from a version 1 vector tile, whose spec
// doesn't require them to be wound or simple: unions them with an even-odd
// fill. Gives each polygon's outer ring, wound clockwise with y down as
// version 2 wants, followed by its holes, wound the other way; every ring
// is closed. Returns memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(private, require_results)
fixup_polygons :: proc(
	rings: ^mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> mln_style.Tile_Feature_Geometry_Collection {
	return overlay_rings(rings, .Subject, allocator)
}

// Intersect a polygon with the tile proper. A hole that reaches a tile
// edge becomes part of the outline, and a concave polygon can split. Returns
// memory from `allocator`; free it with
// `mln_style.tile_feature_geometry_collection_destroy`.
@(require_results)
clip_polygon_to_tile :: proc(
	rings: ^mln_style.Tile_Feature_Geometry_Collection,
	allocator := context.allocator,
) -> mln_style.Tile_Feature_Geometry_Collection {
	return overlay_rings(rings, .Intersect, allocator)
}

@(private = "file")
overlay_rings :: proc(
	rings: ^mln_style.Tile_Feature_Geometry_Collection,
	rule: i_overlay.Overlay_Rule,
	allocator := context.allocator,
) -> mln_style.Tile_Feature_Geometry_Collection {
	capacity := 0
	for ring in rings.rings {
		capacity += len(ring)
	}
	overlay := i_overlay.overlay_make(capacity, allocator)
	defer i_overlay.overlay_destroy(&overlay)
	points := make([dynamic]i_float.Int_Point, 0, capacity, allocator)
	defer delete(points)
	for ring in rings.rings {
		clear(&points)
		for p in ring {
			append(&points, i_float.Int_Point{i32(p.x), i32(p.y)})
		}
		i_overlay.overlay_add_path_iter(&overlay, points[:], .Subject)
	}

	if rule == .Intersect {
		corners := [4]i_float.Int_Point {
			{0, 0},
			{mln_style.EXTENT, 0},
			{mln_style.EXTENT, mln_style.EXTENT},
			{0, mln_style.EXTENT},
		}
		i_overlay.overlay_add_path_iter(&overlay, corners[:], .Clip)
	}
	result := mln_style.tile_feature_geometry_collection_make(allocator)
	shapes := i_overlay.overlay_overlay(&overlay, rule, .Even_Odd, allocator)
	defer i_shape.int_shapes_destroy(&shapes)
	for shape in shapes {
		for contour in shape {
			// The union's vertices lie within the input's bounding box, so
			// they fit an i16.
			ring := make(mln_style.Geometry_Coordinates, 0, len(contour) + 1, allocator)
			for p in contour {
				append(&ring, [2]i16{i16(p.x), i16(p.y)})
			}
			if len(ring) > 0 {
				append(&ring, ring[0])
			}
			append(&result.rings, ring)
		}
	}
	return result
}

// Truncates `polygon` to its `max_holes` largest inner rings by absolute
// area, without its heights. The order of the kept rings is unspecified, and
// so is which of several rings tied at the cut is kept.
limit_holes :: proc(polygon: ^mln_style.Tile_Feature_Geometry_Collection, max_holes: u32) {
	keep := 1 + int(max_holes)
	if len(polygon.rings) <= keep {
		return
	}
	// The size and `not_copy` choose the order in which the selection leaves
	// rings of one area.
	support.select_nth_unstable_by_cmp(
		polygon.rings[1:],
		int(max_holes),
		proc(a, b: mln_style.Geometry_Coordinates) -> slice.Ordering {
			return support.total_cmp(abs(mln_style.signed_area(b[:])), abs(mln_style.signed_area(a[:])))
		},
		{size = 24, not_copy = true},
	)
	for ring in polygon.rings[keep:] {
		delete(ring)
	}
	resize(&polygon.rings, keep)
	mln_style.tile_feature_geometry_collection_clear_heights(polygon)
}

// Converts a feature of `tile_id` whose geometry is `geometries` to a
// `mln_style.Feature` in longitude/latitude, with its properties and id:
// through `world`, the mapping of the map whose tile it is, from that map's
// world square. Fails as `mln_style.convert_geometry` does. Returns memory
// from `allocator`; free it with `mln_style.feature_destroy`.
@(private)
convert_feature :: proc(
	feature: ^mln_style.Geometry_Tile_Feature,
	geometries: ^mln_style.Tile_Feature_Geometry_Collection,
	tile_id: mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> (
	converted: mln_style.Feature(f64, mln_style.Property_Map),
	err: Tile_Error,
) {
	geometry := mln_style.convert_geometry(
		mln_style.geometry_tile_feature_feature_type(feature),
		geometries,
		tile_id,
		world,
		allocator,
	) or_return
	converted = {
		geometry  = geometry,
		destroy_p = feature_properties_destroy,
	}
	properties := mln_style.geometry_tile_feature_properties(feature)
	converted.properties = mln_style.value_object_clone(properties, allocator)
	converted.id = mln_style.geometry_tile_feature_id(feature, allocator)
	return converted, nil
}
