package mln_builtins

import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Cut a fallback tile's input to the parts that its descendants leave it.
// A kernel can still spread past the cut, including into an empty tile.

// The paint of the original vertices or instances at the given indexes,
// in the order the pieces use them. Not ok where `source` no longer holds the
// paint of an index. Returns memory from `allocator`; free it with
// `mln_engine.layer_binders_destroy`.
@(private = "file", require_results)
paint :: proc(
	layer: string,
	source: ^Heatmap_Binders,
	indexes: []int,
	allocator := context.allocator,
) -> (
	binders: mln_engine.Layer_Binders(Heatmap_Binders),
	ok: bool,
) {
	stride := source.interleaved_vertex_buffer.stride
	values := make([dynamic]u8, 0, len(indexes) * stride, allocator)
	if stride != 0 {
		data := mln_engine.geometry_list_data(&source.interleaved_vertex_buffer.shared_vertex_vector)
		for i in indexes {
			if (i + 1) * stride > len(data) {
				delete(values)
				return {}, false
			}
			append(&values, ..data[i * stride:(i + 1) * stride])
		}
	}
	result := Heatmap_Binders {
		heatmap_radius = mln_engine.paint_property_binder_clone(&source.heatmap_radius, allocator),
		heatmap_weight = mln_engine.paint_property_binder_clone(&source.heatmap_weight, allocator),
		interleaved_vertex_buffer = {
			stride = stride,
			vertex_count = len(indexes),
			shared_vertex_vector = mln_engine.geometry_list_make(values),
		},
	}
	layers := make([dynamic]mln_engine.Layer_Binders_Layer(Heatmap_Binders), 0, 1, allocator)
	append(
		&layers,
		mln_engine.Layer_Binders_Layer(Heatmap_Binders){id = strings.clone(layer, allocator), binders = result},
	)
	return {layers = layers, destroy_p = heatmap_binders_type.destroy}, true
}

// The intersection of a triangle with a box is convex. The internal
// edges of its triangle fan cancel in the density.
@(private = "file")
clip_triangle :: proc(fills, edges: ^Shape_Bucket, triangle: [3][2]i16, bounds: [4]i16) {
	l, t, r, b := bounds[0], bounds[1], bounds[2], bounds[3]
	p0, p1, p2 := triangle[0], triangle[1], triangle[2]
	if (p0.x <= l && p1.x <= l && p2.x <= l) ||
	   (p0.x >= r && p1.x >= r && p2.x >= r) ||
	   (p0.y <= t && p1.y <= t && p2.y <= t) ||
	   (p0.y >= b && p1.y >= b && p2.y >= b) {
		return
	}
	inside := true
	for p in triangle {
		inside &&= p.x >= l && p.x <= r && p.y >= t && p.y <= b
	}
	if inside {
		shape_bucket_triangle(fills, edges, {p0, p1, p2})
		return
	}
	outline := [?][2]f64{([2]f64)(p0), ([2]f64)(p1), ([2]f64)(p2), ([2]f64)(p0)}
	ring := mln_engine.clip_ring(outline[:], {f64(l), f64(t), f64(r), f64(b)})
	defer delete(ring, context.allocator)
	if len(ring) < 2 {
		return
	}
	to_point :: proc(p: [2]f64) -> mln_style.Geometry_Coordinate {
		return {support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
	}
	first := ring[0]
	tail := ring[1:len(ring) - 1]
	for i in 0 ..< len(tail) - 1 {
		shape_bucket_triangle(fills, edges, {to_point(first), to_point(tail[i]), to_point(tail[i + 1])})
	}
}

// The bucket of the parts of the tile that `mask` keeps, for the layer `layer`
// alone. Not ok where the bucket no longer holds the layer's paint. Returns
// memory from `allocator`; free it with `heatmap_bucket_destroy`.
@(private, require_results)
heatmap_bucket_masked :: proc(
	self: ^Heatmap_Bucket,
	layer: string,
	mask: ^mln_engine.Tile_Mask,
	allocator := context.allocator,
) -> (
	masked: Heatmap_Bucket,
	ok: bool,
) {
	context.allocator = allocator
	result := heatmap_bucket_default()
	defer heatmap_bucket_destroy(&result)
	bounds := make([dynamic][4]i16, context.temp_allocator)
	for part in mln_engine.tile_mask_parts(mask) {
		edge :: proc(x: u32, z: u8) -> i16 {
			return i16((i64(x) * i64(mln_style.EXTENT)) >> z)
		}
		rect := [4]i16{edge(part.x, part.z), edge(part.y, part.z), edge(part.x + 1, part.z), edge(part.y + 1, part.z)}
		if rect[0] < rect[2] && rect[1] < rect[3] {
			append(&bounds, rect)
		}
	}
	if binders := mln_engine.layer_binders_get(&self.paint_property_binders, layer); binders != nil {
		indexes := make([dynamic]int)
		defer delete(indexes)
		points := make([dynamic][2]i16)
		defer delete(points)
		centers: for center, i in self.centers {
			for rect in bounds {
				if center.x >= rect[0] && center.x < rect[2] && center.y >= rect[1] && center.y < rect[3] {
					append(&indexes, i * 4, i * 4 + 1, i * 4 + 2, i * 4 + 3)
					append(&points, center)
					continue centers
				}
			}
		}
		add_point_quads(
			mln_engine.geometry_list_values(&result.vertices),
			&result.segments,
			0.0,
			points[:],
			proc(a1: [2]i16) -> Heatmap_Layout_Vertex {return {a1 = a1}},
		)
		point_paint := paint(layer, binders, indexes[:]) or_return
		mln_engine.layer_binders_destroy(&result.paint_property_binders)
		result.paint_property_binders = point_paint
	}
	for &shape in self.shapes {
		if shape.shape == .Boundary || shape.shape == .Fold {
			continue
		}
		binders := mln_engine.layer_binders_get(&shape.binders, layer)
		if binders == nil {
			continue
		}
		no_binders :: proc() -> mln_engine.Layer_Binders(Heatmap_Binders) {
			return mln_engine.layer_binders_default(Heatmap_Binders, heatmap_binders_type.destroy)
		}
		pieces := shape_bucket_make(shape.shape, no_binders())
		defer shape_bucket_destroy(&pieces)
		indexes := make([dynamic]int)
		defer delete(indexes)
		edges := shape_bucket_make(.Boundary, no_binders())
		defer shape_bucket_destroy(&edges)
		edge_indexes := make([dynamic]int)
		defer delete(edge_indexes)
		for i in 0 ..< len(shape.positions) / 3 {
			a, b, c := shape.positions[i * 3], shape.positions[i * 3 + 1], shape.positions[i * 3 + 2]
			for rect in bounds {
				if shape.shape == .Line {
					segment := [2]mln_style.Geometry_Coordinate{a, b}
					south_edge := rect[3] == i16(mln_style.EXTENT)
					if clipped, meets := clip_to_box(segment, rect[0], rect[1], rect[2], rect[3], south_edge); meets {
						shape_bucket_segment(&pieces, clipped)
					}
				} else {
					clip_triangle(&pieces, &edges, {a, b, c}, rect)
				}
			}
			for len(indexes) < mln_engine.geometry_list_len(&pieces.instances) {
				append(&indexes, i)
			}
			for len(edge_indexes) < mln_engine.geometry_list_len(&edges.instances) {
				append(&edge_indexes, i)
			}
		}
		groups := [2]^Shape_Bucket{&pieces, &edges}
		for indices, g in ([2][]int{indexes[:], edge_indexes[:]}) {
			if len(indices) != 0 {
				group := groups[g]
				group_paint := paint(layer, binders, indices) or_return
				mln_engine.layer_binders_destroy(&group.binders)
				group.binders = group_paint
				append(&result.shapes, group^)
				group^ = {}
			}
		}
	}
	masked, result = result, {}
	return masked, true
}
