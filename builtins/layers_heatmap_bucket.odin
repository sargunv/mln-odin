package mln_builtins

import "base:intrinsics"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The vertices and indices are `Geometry_List`s, which a worker fills and the
// bucket's upload moves into the context's stores, which its draws read.

// derive(PaintPropertyBinders(mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated), fixed_rows))
@(private)
Heatmap_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	heatmap_radius:            mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
	heatmap_weight:            mln_engine.Paint_Property_Binder(f32) `attributes:"weight"`,
}

// A heatmap layout vertex, also used for the heatmap texture's quad.
@(private)
Heatmap_Layout_Vertex :: struct {
	a1: [2]i16,
}
#assert(size_of(Heatmap_Layout_Vertex) == 4)
#assert(offset_of(Heatmap_Layout_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Heatmap_Layout_Vertex))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
heatmap_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Heatmap_Layout_Vertex, a1))},
}

@(private)
Heatmap_Texture_Layout_Vertex :: Heatmap_Layout_Vertex

// Make one with `heatmap_bucket_default`; free it with
// `heatmap_bucket_destroy`. `heatmap_bucket_write` and `heatmap_bucket_read`
// are written by hand: they need the binders' table.
@(private)
Heatmap_Bucket :: struct {
	shapes:                 [dynamic]Shape_Bucket, // Owned.
	// The row of each vertex's point in `paint_property_binders`, empty where no
	// layer's paint differs by feature.
	features:               mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex), // Owned.
	// The exclusive end point index of each paint row, for clipping after upload.
	row_ends:               [dynamic]u32, // Owned.
	vertices:               mln_engine.Geometry_List(Heatmap_Layout_Vertex), // Owned.
	// The center of each point (one per 4-vertex quad), which the upload keeps
	// before the vertices move: where the heights of the ground under them are.
	// Owned. Not part of the wire form.
	centers:                [dynamic][2]i16,
	segments:               [dynamic]Segment_Base, // Owned.
	paint_property_binders: mln_engine.Layer_Binders(Heatmap_Binders), // Owned.
	// The paint of the lines, then of the polygons (`heatmap_bucket_shape_paint`).
	lines:                  mln_engine.Layer_Binders(Heatmap_Binders), // Owned.
	polygons:               mln_engine.Layer_Binders(Heatmap_Binders), // Owned.
}

// The paint of the instances of `shape`. Polygon interiors, boundaries and
// terrain folds share theirs. Lines keep separate statistics for choosing the
// density texture size. Borrowed: valid while `self` is.
@(private, require_results)
heatmap_bucket_shape_paint :: proc(self: ^Heatmap_Bucket, shape: Shape) -> ^mln_engine.Layer_Binders(Heatmap_Binders) {
	return &self.lines if shape == .Line else &self.polygons
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `heatmap_bucket_destroy`.
@(private, require_results)
heatmap_bucket_clone :: proc(self: ^Heatmap_Bucket, allocator := context.allocator) -> Heatmap_Bucket {
	shapes := make([dynamic]Shape_Bucket, 0, len(self.shapes), allocator)
	for &shape in self.shapes {
		append(&shapes, shape_bucket_clone(&shape, allocator))
	}
	return {
		shapes = shapes,
		features = mln_engine.geometry_list_clone(&self.features, allocator),
		row_ends = slice.clone_to_dynamic(self.row_ends[:], allocator),
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		centers = slice.clone_to_dynamic(self.centers[:], allocator),
		segments = slice.clone_to_dynamic(self.segments[:], allocator),
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			heatmap_binders_type.clone,
			allocator,
		),
		lines = mln_engine.layer_binders_clone(&self.lines, heatmap_binders_type.clone, allocator),
		polygons = mln_engine.layer_binders_clone(&self.polygons, heatmap_binders_type.clone, allocator),
	}
}

// A bucket with nothing to draw, of no layer. Its lists grow in memory from
// `allocator`; free it with `heatmap_bucket_destroy`.
@(private, require_results)
heatmap_bucket_default :: proc(allocator := context.allocator) -> Heatmap_Bucket {
	destroy := heatmap_binders_type.destroy
	return {
		shapes = make([dynamic]Shape_Bucket, allocator),
		features = mln_engine.geometry_list_default(mln_engine.Feature_Row_Vertex, allocator),
		row_ends = make([dynamic]u32, allocator),
		vertices = mln_engine.geometry_list_default(Heatmap_Layout_Vertex, allocator),
		centers = make([dynamic][2]i16, allocator),
		segments = make([dynamic]Segment_Base, allocator),
		paint_property_binders = mln_engine.layer_binders_default(Heatmap_Binders, destroy, allocator),
		lines = mln_engine.layer_binders_default(Heatmap_Binders, destroy, allocator),
		polygons = mln_engine.layer_binders_default(Heatmap_Binders, destroy, allocator),
	}
}

@(private)
heatmap_bucket_destroy :: proc(self: ^Heatmap_Bucket) {
	support.destroy_list(&self.shapes, shape_bucket_destroy)
	mln_engine.geometry_list_destroy(&self.features)
	delete(self.row_ends)
	mln_engine.geometry_list_destroy(&self.vertices)
	delete(self.centers)
	delete(self.segments)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	mln_engine.layer_binders_destroy(&self.lines)
	mln_engine.layer_binders_destroy(&self.polygons)
	self^ = {}
}

// Writes the fields in order but `centers`, the binders with
// `heatmap_binders_type`.
@(private = "file")
heatmap_bucket_write :: proc(self: ^Heatmap_Bucket, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self.shapes)))
	for &shape in self.shapes {
		shape_bucket_write(&shape, w)
	}
	mln_engine.geometry_list_write(&self.features, w)
	row_ends_write(self.row_ends[:], w)
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_wire.write_varint(w, u64(len(self.segments)))
	for &segment in self.segments {
		segment_base_write(&segment, w)
	}
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &heatmap_binders_type)
	mln_engine.layer_binders_write(&self.lines, w, &heatmap_binders_type)
	mln_engine.layer_binders_write(&self.polygons, w, &heatmap_binders_type)
}

@(private)
row_ends_write :: proc(self: []u32, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self)))
	for &end in self {
		mln_wire.u32_write(&end, w)
	}
}

// Appends what `row_ends_write` wrote to `row_ends`.
@(private, require_results)
row_ends_read :: proc(row_ends: ^[dynamic]u32, r: ^mln_wire.Reader) -> (ok: bool) {
	count := mln_wire.reader_length_of(r, u32) or_return
	reserve(row_ends, count)
	for _ in 0 ..< count {
		append(row_ends, mln_wire.u32_read(u32, r) or_return)
	}
	return true
}

// Reads what `heatmap_bucket_write` wrote, with no centers, into memory from
// `context.allocator`. Free it with `heatmap_bucket_destroy`.
@(private = "file")
heatmap_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Heatmap_Bucket, ok: bool) {
	value = heatmap_bucket_default()
	read: {
		shape_count := mln_wire.reader_length_of(r, Shape_Bucket) or_break read
		reserve(&value.shapes, shape_count)
		for _ in 0 ..< shape_count {
			append(&value.shapes, shape_bucket_read(r) or_break read)
		}
		features := mln_engine.geometry_list_read(type_of(value.features), r) or_break read
		mln_engine.geometry_list_destroy(&value.features)
		value.features = features
		row_ends_read(&value.row_ends, r) or_break read
		vertices := mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		mln_engine.geometry_list_destroy(&value.vertices)
		value.vertices = vertices
		segment_count := mln_wire.reader_length_of(r, Segment_Base) or_break read
		reserve(&value.segments, segment_count)
		for _ in 0 ..< segment_count {
			append(&value.segments, segment_base_read(Segment_Base, r) or_break read)
		}
		groups := [?]^mln_engine.Layer_Binders(Heatmap_Binders) {
			&value.paint_property_binders,
			&value.lines,
			&value.polygons,
		}
		for group in groups {
			binders := mln_engine.layer_binders_read(r, &heatmap_binders_type) or_break read
			mln_engine.layer_binders_destroy(group)
			group^ = binders
		}
		return value, true
	}
	heatmap_bucket_destroy(&value)
	return {}, false
}

// Adds a quad for each point of `geometry` in the tile; points outside
// it are left to the tiles they're in.
@(private)
heatmap_bucket_add_points :: proc(self: ^Heatmap_Bucket, geometry: ^mln_style.Tile_Feature_Geometry_Collection) {
	in_tile :: proc(p: [2]i16) -> bool {
		x, y := i32(p.x), i32(p.y)
		return x >= 0 && x < mln_style.EXTENT && y >= 0 && y < mln_style.EXTENT
	}
	points := make([dynamic][2]i16)
	defer delete(points)
	for ring in geometry.rings {
		for p in ring {
			if in_tile(p) {
				append(&points, p)
			}
		}
	}
	add_point_quads(
		mln_engine.geometry_list_values(&self.vertices),
		&self.segments,
		0.0,
		points[:],
		proc(a1: [2]i16) -> Heatmap_Layout_Vertex {return {a1 = a1}},
	)
}

// How far outside a feature a query for `layer` still hits it, from
// the layer's current values and the bucket's statistics of them.
@(private, require_results)
heatmap_bucket_query_radius :: proc(
	self: ^Heatmap_Bucket,
	layer: ^mln_engine.Evaluated_Layer(mln_style.Heatmap),
) -> f32 {
	max_: Maybe(f32)
	// Raises `max_` to the largest radius of `binders`, which may be nil.
	widen :: proc(max_: ^Maybe(f32), binders: ^Heatmap_Binders) {
		if binders == nil {
			return
		}
		radius, ok := binders.heatmap_radius.statistics.max.?
		if !ok {
			return
		}
		current, has_current := max_.?
		max_^ = support.max_num(current, radius) if has_current else radius
	}
	widen(&max_, mln_engine.layer_binders_get(&self.paint_property_binders, layer.style.id))
	widen(&max_, mln_engine.layer_binders_get(&self.lines, layer.style.id))
	widen(&max_, mln_engine.layer_binders_get(&self.polygons, layer.style.id))
	radius, ok := max_.?
	if !ok {
		default := mln_style.HEATMAP_PAINT_PROPERTIES_DEFAULT_HEATMAP_RADIUS
		radius = mln_style.evaluated_constant_or(&layer.paint.heatmap_radius, default)
	}
	min_ := f32(0.0) if len(self.shapes) == 0 else 1.0
	return support.clamp_nan(radius, min_, MAX_HEATMAP_RADIUS)
}

// The smallest radius held by populated point/line geometry and populated
// polygon geometry in this bucket for `layer_id`. Uses `constant_radius` when
// the property is uniform, or each binder's
// `mln_engine.paint_property_binder_data_min` when data-driven. Shape shaders
// clamp radius to `[1.0, MAX_HEATMAP_RADIUS]`.
@(private, require_results)
heatmap_bucket_min_radius_by_kind :: proc(
	self: ^Heatmap_Bucket,
	layer_id: string,
	constant_radius: Maybe(f32),
) -> (
	point_or_line: Maybe(f32),
	polygon: Maybe(f32),
) {
	// `constant_radius`, or the smallest radius of the layer's binders.
	radius_of :: proc(
		binders: ^mln_engine.Layer_Binders(Heatmap_Binders),
		layer_id: string,
		constant_radius: Maybe(f32),
	) -> Maybe(f32) {
		if constant_radius != nil {
			return constant_radius
		}
		layer_binders := mln_engine.layer_binders_get(binders, layer_id)
		if layer_binders == nil {
			return nil
		}
		return mln_engine.paint_property_binder_data_min(&layer_binders.heatmap_radius)
	}
	if !mln_engine.geometry_list_is_empty(&self.vertices) {
		if radius, ok := radius_of(&self.paint_property_binders, layer_id, constant_radius).?; ok {
			point_or_line = support.min_num(radius, MAX_HEATMAP_RADIUS)
		}
	}
	for &shape in self.shapes {
		if mln_engine.geometry_list_is_empty(&shape.instances) {
			continue
		}
		radius := radius_of(heatmap_bucket_shape_paint(self, shape.shape), layer_id, constant_radius).? or_continue
		radius = support.clamp_nan(radius, 1.0, MAX_HEATMAP_RADIUS)
		slot := &point_or_line if shape.shape == .Line else &polygon
		current, has_current := slot.?
		slot^ = support.min_num(current, radius) if has_current else radius
	}
	return point_or_line, polygon
}

@(private, rodata)
heatmap_bucket_type := mln_engine.Bucket_Type(Heatmap_Bucket) {
	upload = heatmap_bucket_upload,
	clone = proc(self: ^Heatmap_Bucket) -> Heatmap_Bucket {return heatmap_bucket_clone(self)},
	destroy = heatmap_bucket_destroy,
	write = heatmap_bucket_write,
	read = heatmap_bucket_read,
}

@(private)
heatmap_bucket_upload :: proc(self: ^Heatmap_Bucket, up: ^mln_engine.Upload) {
	if mln_engine.upload_caps(up) != nil && !mln_engine.geometry_list_is_moved(&self.vertices) {
		vertices := mln_engine.geometry_list_data(&self.vertices)
		centers := make([dynamic][2]i16, 0, len(vertices) / 4, self.centers.allocator)
		for i := 0; i < len(vertices); i += 4 {
			append(&centers, mln_engine.point_center(vertices[i].a1))
		}
		delete(self.centers)
		self.centers = centers
	}
	for &shapes in self.shapes {
		shape_bucket_upload(&shapes, up)
	}
	mln_engine.upload_list(up, &self.vertices)
	if !mln_engine.geometry_list_is_empty(&self.features) {
		mln_engine.upload_list(up, &self.features)
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &heatmap_binders_type)
	mln_engine.upload_rows(up, &self.lines, &heatmap_binders_type)
	mln_engine.upload_rows(up, &self.polygons, &heatmap_binders_type)
}
