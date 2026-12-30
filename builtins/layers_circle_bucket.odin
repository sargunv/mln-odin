package mln_builtins

import "base:intrinsics"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"
import mln_wire "mln:wire"

// The per-point instances are stored in a `Geometry_List`, which a worker fills
// and the bucket's upload moves into the context's stores, which its draws read.

// Colors come first so neither of their two components can straddle a texel.
//
// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Circle_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	circle_color:              mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	circle_stroke_color:       mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"stroke_color"`,
	circle_blur:               mln_engine.Paint_Property_Binder(f32) `attributes:"blur"`,
	circle_opacity:            mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	circle_radius:             mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
	circle_stroke_opacity:     mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_opacity"`,
	circle_stroke_width:       mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_width"`,
}

// Stride in texels and offsets in units of one scalar property. Seven data-driven
// fields plus padding need at most twelve units with one stop and ten with two.
@(private, require_results)
circle_binders_row_layout :: proc(self: ^Circle_Binders) -> u32 {
	return rows_layout(
		&self.interleaved_vertex_buffer,
		circle_binders_source_rows(self),
		[?]Row_Field {
			{&self.circle_color.paint_property_binder_base, 0},
			{&self.circle_stroke_color.paint_property_binder_base, 0},
			{&self.circle_blur.paint_property_binder_base, 0},
			{&self.circle_opacity.paint_property_binder_base, 0},
			{&self.circle_radius.paint_property_binder_base, 0},
			{&self.circle_stroke_opacity.paint_property_binder_base, 0},
			{&self.circle_stroke_width.paint_property_binder_base, 0},
		},
	)
}

// Per-point instance data: the circle's center in tile coordinates.
@(private)
Circle_Layout_Vertex :: struct {
	pos: [2]i16,
}
#assert(size_of(Circle_Layout_Vertex) == 4)
#assert(offset_of(Circle_Layout_Vertex, pos) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Circle_Layout_Vertex))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
circle_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Circle_Layout_Vertex, pos))},
}

// A contiguous run of circle instances sharing one `circle-sort-key`.
// derive(Wire)
@(private)
Circle_Segment :: struct {
	first_instance: u32,
	instance_count: u32,
	sort_key:       f32,
}

// Make one with `circle_bucket_default`, since the geometry of the zero value
// has no identity; free it with `circle_bucket_destroy`. `circle_bucket_write`
// and `circle_bucket_read` are written by hand: they need the binders' table.
@(private)
Circle_Bucket :: struct {
	vertices:               mln_engine.Geometry_List(Circle_Layout_Vertex), // Owned.
	// The center of each point, which the upload keeps before `vertices`
	// moves: where the heights of the ground under them are sampled.
	centers:                [dynamic][2]i16, // Owned. Doesn't cross the wire.
	// In `circle-sort-key` order, each run of circles of one key, which a
	// frame orders across its tiles.
	segments:               [dynamic]Circle_Segment, // Owned.
	paint_property_binders: mln_engine.Layer_Binders(Circle_Binders), // Owned.
	// The row of each point's feature in the layers' paint, empty where no
	// layer's differs by feature.
	features:               mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex), // Owned.
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `circle_bucket_destroy`.
@(private, require_results)
circle_bucket_clone :: proc(self: ^Circle_Bucket, allocator := context.allocator) -> Circle_Bucket {
	return {
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		centers = slice.clone_to_dynamic(self.centers[:], allocator),
		segments = slice.clone_to_dynamic(self.segments[:], allocator),
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			circle_binders_type.clone,
			allocator,
		),
		features = mln_engine.geometry_list_clone(&self.features, allocator),
	}
}

// A bucket without points, layers or binders, which grows in memory from
// `allocator`. Free it with `circle_bucket_destroy`.
@(private, require_results)
circle_bucket_default :: proc(allocator := context.allocator) -> Circle_Bucket {
	return {
		vertices = mln_engine.geometry_list_default(Circle_Layout_Vertex, allocator),
		centers = make([dynamic][2]i16, allocator),
		segments = make([dynamic]Circle_Segment, allocator),
		paint_property_binders = mln_engine.layer_binders_default(
			Circle_Binders,
			circle_binders_type.destroy,
			allocator,
		),
		features = mln_engine.geometry_list_default(mln_engine.Feature_Row_Vertex, allocator),
	}
}

@(private)
circle_bucket_destroy :: proc(self: ^Circle_Bucket) {
	mln_engine.geometry_list_destroy(&self.vertices)
	delete(self.centers)
	delete(self.segments)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	mln_engine.geometry_list_destroy(&self.features)
	self^ = {}
}

// Writes the vertices, the segments, the binders and the rows of the points'
// features, without the centers.
@(private = "file")
circle_bucket_write :: proc(self: ^Circle_Bucket, w: ^mln_wire.Writer) {
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_wire.write_varint(w, u64(len(self.segments)))
	for &segment in self.segments {
		circle_segment_write(&segment, w)
	}
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &circle_binders_type)
	mln_engine.geometry_list_write(&self.features, w)
}

// Reads what `circle_bucket_write` wrote, into memory from `context.allocator`,
// without centers. Free it with `circle_bucket_destroy`.
@(private = "file")
circle_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Circle_Bucket, ok: bool) {
	value = circle_bucket_default()
	read: {
		vertices := mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		mln_engine.geometry_list_destroy(&value.vertices)
		value.vertices = vertices
		segment_count := mln_wire.reader_length_of(r, Circle_Segment) or_break read
		reserve(&value.segments, segment_count)
		for _ in 0 ..< segment_count {
			append(&value.segments, circle_segment_read(Circle_Segment, r) or_break read)
		}
		binders := mln_engine.layer_binders_read(r, &circle_binders_type) or_break read
		mln_engine.layer_binders_destroy(&value.paint_property_binders)
		value.paint_property_binders = binders
		features := mln_engine.geometry_list_read(type_of(value.features), r) or_break read
		mln_engine.geometry_list_destroy(&value.features)
		value.features = features
		return value, true
	}
	circle_bucket_destroy(&value)
	return {}, false
}

// How far outside a feature a query for `layer` still hits it, from
// the layer's current values and the bucket's statistics of them.
@(private, require_results)
circle_bucket_query_radius :: proc(self: ^Circle_Bucket, layer: ^mln_engine.Evaluated_Layer(mln_style.Circle)) -> f32 {
	evaluated := &layer.paint
	binders := mln_engine.layer_binders_get(&self.paint_property_binders, layer.style.id)
	radius := mln_style.evaluated_constant_or(
		&evaluated.circle_radius,
		mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_RADIUS,
	)
	stroke := mln_style.evaluated_constant_or(
		&evaluated.circle_stroke_width,
		mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_STROKE_WIDTH,
	)
	if binders != nil {
		// A data-driven property's largest value over the bucket's features.
		radius = binders.circle_radius.statistics.max.? or_else radius
		stroke = binders.circle_stroke_width.statistics.max.? or_else stroke
	}
	translate := mln_style.evaluated_uniform(&evaluated.circle_translate)
	// The translation's length, in `f32`.
	return radius + stroke + linalg.length(translate)
}

@(private, rodata)
circle_bucket_type := mln_engine.Bucket_Type(Circle_Bucket) {
	upload = circle_bucket_upload,
	clone = proc(self: ^Circle_Bucket) -> Circle_Bucket {return circle_bucket_clone(self)},
	destroy = circle_bucket_destroy,
	write = circle_bucket_write,
	read = circle_bucket_read,
}

@(private = "file")
circle_bucket_upload :: proc(self: ^Circle_Bucket, up: ^mln_engine.Upload) {
	if mln_engine.upload_caps(up) != nil && !mln_engine.geometry_list_is_moved(&self.vertices) {
		vertices := mln_engine.geometry_list_data(&self.vertices)
		clear(&self.centers)
		reserve(&self.centers, len(vertices))
		for vertex in vertices {
			append(&self.centers, vertex.pos)
		}
	}
	mln_engine.upload_list(up, &self.vertices)
	if !mln_engine.geometry_list_is_empty(&self.features) {
		mln_engine.upload_list(up, &self.features)
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &circle_binders_type)
}
