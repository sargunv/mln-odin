package mln_third_party_mlt_core

// The encoder's view of a layer: its features one at a time, however they are stored.
//
// The view is the generated `layer_source_*` proc groups, whose members are
// marked `impl(LayerSource)`: those of `Tile_Layer` here, those of
// `Layer_Writer` in layer_writer.odin.

import "core:slice"

import geo_types "mln:third_party/geo_types"

// The order features are staged in: as stored, or a permutation of them.
//
// A `Permuted` order owns its permutation; free it with `order_destroy`.
@(private)
Order :: union #no_nil {
	Order_Stored,
	Order_Permuted,
}

@(private)
Order_Stored :: distinct int

@(private)
Order_Permuted :: distinct [dynamic]u32 // Owned.

@(private)
order_destroy :: proc(self: ^Order) {
	if permutation, ok := self.(Order_Permuted); ok {
		delete(permutation)
	}
	self^ = Order_Stored(0)
}

// Feature indexes, in staging order. Borrows the order.
@(private)
Order_Iter :: struct {
	stored:   int,
	permuted: []u32,
	pos:      int,
}

// Feature indexes, in staging order.
@(private, require_results)
order_iter :: proc(self: ^Order) -> Order_Iter {
	switch v in self^ {
	case Order_Stored:
		return {stored = int(v)}
	case Order_Permuted:
		return {permuted = v[:]}
	}
	return {}
}

@(private)
order_iter_next :: proc(it: ^Order_Iter) -> (feature: int, ok: bool) {
	if it.pos < it.stored {
		feature = it.pos
		it.pos += 1
		return feature, true
	}
	k := it.pos - it.stored
	if k < len(it.permuted) {
		it.pos += 1
		return int(it.permuted[k]), true
	}
	return 0, false
}

// impl(LayerSource)
@(private)
tile_layer_layer_source_feature_count :: proc(self: ^Tile_Layer) -> int {
	return len(self.features)
}

// How many property columns there are, which `layer_source_property` indexes.
//
// impl(LayerSource)
@(private)
tile_layer_property_count :: proc(self: ^Tile_Layer) -> int {
	return len(self.property_names)
}

// impl(LayerSource)
@(private)
tile_layer_property_name :: proc(self: ^Tile_Layer, column: int) -> string {
	return self.property_names[column]
}

// impl(LayerSource)
@(private)
tile_layer_layer_source_property_kinds :: proc(self: ^Tile_Layer) -> []Prop_Kind {
	return self.property_kinds[:]
}

// impl(LayerSource)
@(private)
tile_layer_id :: #force_inline proc(self: ^Tile_Layer, feature: int) -> Maybe(u64) {
	return self.features[feature].id
}

// The feature's value in `column`; `ok` is false when it has none there.
//
// impl(LayerSource)
@(private)
tile_layer_property :: #force_inline proc(
	self: ^Tile_Layer,
	feature: int,
	column: int,
) -> (
	value: Prop_Value_Ref,
	ok: bool,
) {
	properties := self.features[feature].properties[:]
	if column < 0 || column >= len(properties) {
		return
	}
	return prop_value_ref(&properties[column])
}

// Every coordinate of every feature, in no particular order. Borrows the layer.
@(private)
Tile_Layer_Coords_Iter :: struct {
	layer:   ^Tile_Layer,
	feature: int,
	// The current feature's coordinates. Temp memory.
	coords:  [dynamic][2]i32,
	pos:     int,
}

// Every coordinate of every feature, in no particular order.
//
// The cursor buffers one feature's coordinates at a time in
// `context.temp_allocator`.
//
// impl(LayerSource)
@(private, require_results)
tile_layer_coords :: proc(self: ^Tile_Layer) -> Tile_Layer_Coords_Iter {
	return {layer = self, coords = make([dynamic][2]i32, context.temp_allocator)}
}

// impl(LayerSource, coords_next)
@(private)
tile_layer_coords_next :: proc(it: ^Tile_Layer_Coords_Iter) -> (coord: [2]i32, ok: bool) {
	for it.pos >= len(it.coords) {
		if it.feature >= len(it.layer.features) {
			return {}, false
		}
		clear(&it.coords)
		it.pos = 0
		append_coords(&it.layer.features[it.feature].geometry, &it.coords)
		it.feature += 1
	}
	coord = it.coords[it.pos]
	it.pos += 1
	return coord, true
}

// Every coordinate the geometry stores, rings exterior first, a `Rect` as its
// four corners and a `Triangle` as its three.
@(private = "file")
append_coords :: proc(geom: ^geo_types.Geometry(i32), out: ^[dynamic][2]i32) {
	switch &g in geom^ {
	case geo_types.Point(i32):
		append(out, g.coord)
	case geo_types.Line(i32):
		append(out, g.start, g.end)
	case geo_types.Line_String(i32):
		append(out, ..g.coords[:])
	case geo_types.Polygon(i32):
		append_polygon_coords(&g, out)
	case geo_types.Multi_Point(i32):
		for p in g.points {
			append(out, p.coord)
		}
	case geo_types.Multi_Line_String(i32):
		for ls in g.lines {
			append(out, ..ls.coords[:])
		}
	case geo_types.Multi_Polygon(i32):
		for &p in g.polygons {
			append_polygon_coords(&p, out)
		}
	case geo_types.Geometry_Collection(i32):
		for &member in g.geometries {
			append_coords(&member, out)
		}
	case geo_types.Rect(i32):
		// Counterclockwise from (max.x, min.y).
		append(out, [2]i32{g.max.x, g.min.y}, g.max, [2]i32{g.min.x, g.max.y}, g.min)
	case geo_types.Triangle(i32):
		append(out, g.v1, g.v2, g.v3)
	}
}

@(private = "file")
append_polygon_coords :: proc(p: ^geo_types.Polygon(i32), out: ^[dynamic][2]i32) {
	append(out, ..p.exterior.coords[:])
	for ring in p.interiors {
		append(out, ..ring.coords[:])
	}
}

// impl(LayerSource)
@(private)
tile_layer_first_coord :: #force_inline proc(self: ^Tile_Layer, feature: int) -> (coord: [2]i32, ok: bool) {
	return first_vertex(&self.features[feature].geometry)
}

// How many coordinates the feature holds, to size the geometry buffers up front.
//
// impl(LayerSource)
@(private)
tile_layer_coord_count :: #force_inline proc(self: ^Tile_Layer, feature: int) -> int {
	return coord_count(&self.features[feature].geometry)
}

// impl(LayerSource)
@(private)
tile_layer_push_geometry :: proc(self: ^Tile_Layer, feature: int, geometry: ^Geometry_Stager) {
	f := &self.features[feature]
	geometry_stager_geom(geometry, &f.geometry)
}

// The rings of each of the feature's polygons, exterior first, and none for
// points and lines. Borrows the layer's rings; the outer slices are from
// `allocator`.
//
// impl(LayerSource)
@(private, require_results)
tile_layer_polygons :: proc(self: ^Tile_Layer, feature: int, allocator := context.temp_allocator) -> [][][][2]i32 {
	polygons: []geo_types.Polygon(i32)
	#partial switch &g in self.features[feature].geometry {
	case geo_types.Polygon(i32):
		polygons = ([^]geo_types.Polygon(i32))(&g)[:1]
	case geo_types.Multi_Polygon(i32):
		polygons = g.polygons[:]
	}
	out := make([][][][2]i32, len(polygons), allocator)
	for &polygon, i in polygons {
		rings_ := make([][][2]i32, 1 + len(polygon.interiors), allocator)
		rings_[0] = polygon.exterior.coords[:]
		for ring, j in polygon.interiors {
			rings_[1 + j] = ring.coords[:]
		}
		out[i] = rings_
	}
	return out
}

// The first coordinate of a geometry, which is what spatial sorts order features by.
@(private = "file")
first_vertex :: proc(geom: ^geo_types.Geometry(i32)) -> (vertex: [2]i32, ok: bool) {
	switch &g in geom^ {
	case geo_types.Point(i32):
		return g.coord, true
	case geo_types.Line(i32):
		return g.start, true
	case geo_types.Line_String(i32):
		return slice.get(g.coords[:], 0)
	case geo_types.Polygon(i32):
		return slice.get(g.exterior.coords[:], 0)
	case geo_types.Multi_Point(i32):
		point := slice.get(g.points[:], 0) or_return
		return point.coord, true
	case geo_types.Multi_Line_String(i32):
		for ls in g.lines {
			if len(ls.coords) > 0 {
				return ls.coords[0], true
			}
		}
	case geo_types.Multi_Polygon(i32):
		for p in g.polygons {
			if len(p.exterior.coords) > 0 {
				return p.exterior.coords[0], true
			}
		}
	case geo_types.Triangle(i32):
		return g.v1, true
	case geo_types.Rect(i32):
		return g.min, true
	case geo_types.Geometry_Collection(i32):
		for &member in g.geometries {
			if vertex, ok = first_vertex(&member); ok {
				return
			}
		}
	}
	return
}
