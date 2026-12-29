package mln_builtins

import "base:intrinsics"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import mln_wire "mln:wire"

// The vertices and indices are `Geometry_List`s, which a worker fills and the
// bucket's upload moves into the context's stores, which its draws read.

// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated)))
@(private)
Circle_Binders :: struct {
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	circle_blur:               mln_engine.Paint_Property_Binder(f32) `attributes:"blur"`,
	circle_color:              mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	circle_opacity:            mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	circle_radius:             mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
	circle_stroke_color:       mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"stroke_color"`,
	circle_stroke_opacity:     mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_opacity"`,
	circle_stroke_width:       mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_width"`,
}

@(private)
Circle_Layout_Vertex :: struct {
	a1: [2]i16,
}
#assert(size_of(Circle_Layout_Vertex) == 4)
#assert(offset_of(Circle_Layout_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Circle_Layout_Vertex))

// The attributes that `mln_engine.vertex_binding_of` takes beside the type.
@(private, rodata)
circle_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Circle_Layout_Vertex, a1))},
}

// Make one with `circle_bucket_default`, since the geometry of the zero value
// has no identity; free it with `circle_bucket_destroy`. `circle_bucket_write`
// and `circle_bucket_read` are written by hand: they need the binders' table.
@(private)
Circle_Bucket :: struct {
	vertices:               mln_engine.Geometry_List(Circle_Layout_Vertex), // Owned.
	// The center of each point (one per 4-vertex quad), which the upload keeps
	// before the vertices move: where the heights of the ground under them are.
	centers:                [dynamic][2]i16, // Owned. Doesn't cross the wire.
	// In `circle-sort-key` order, each of the circles of one key, which a
	// frame orders across its tiles.
	segments:               [dynamic]Segment_Base, // Owned.
	paint_property_binders: mln_engine.Layer_Binders(Circle_Binders), // Owned.
	// Compact per-point paint bytes (vertex 0 of each quad) for layers whose
	// `4 * stride` exceeds WebGL's 255-byte vertex-attribute stride limit,
	// kept for the instanced globe grid after `paint_property_binders` moves
	// to GPU storage.
	compact_paint:          map[string][dynamic]u8, // Owned, with keys and values from the map's allocator. Doesn't cross the wire.
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `circle_bucket_destroy`.
@(private, require_results)
circle_bucket_clone :: proc(self: ^Circle_Bucket, allocator := context.allocator) -> Circle_Bucket {
	compact_paint := make(map[string][dynamic]u8, allocator)
	for layer_id, bytes in self.compact_paint {
		compact_paint[strings.clone(layer_id, allocator)] = slice.clone_to_dynamic(bytes[:], allocator)
	}
	return {
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		centers = slice.clone_to_dynamic(self.centers[:], allocator),
		segments = slice.clone_to_dynamic(self.segments[:], allocator),
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			circle_binders_type.clone,
			allocator,
		),
		compact_paint = compact_paint,
	}
}

// A bucket without points, layers or binders, which grows in memory from
// `allocator`. Free it with `circle_bucket_destroy`.
@(private, require_results)
circle_bucket_default :: proc(allocator := context.allocator) -> Circle_Bucket {
	return {
		vertices = mln_engine.geometry_list_default(Circle_Layout_Vertex, allocator),
		centers = make([dynamic][2]i16, allocator),
		segments = make([dynamic]Segment_Base, allocator),
		paint_property_binders = mln_engine.layer_binders_default(
			Circle_Binders,
			circle_binders_type.destroy,
			allocator,
		),
		compact_paint = make(map[string][dynamic]u8, allocator),
	}
}

@(private)
circle_bucket_destroy :: proc(self: ^Circle_Bucket) {
	mln_engine.geometry_list_destroy(&self.vertices)
	delete(self.centers)
	delete(self.segments)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	for layer_id, bytes in self.compact_paint {
		delete(layer_id, self.compact_paint.allocator)
		delete(bytes)
	}
	delete(self.compact_paint)
	self^ = {}
}

// Writes the vertices, the segments and the binders, without the centers and
// the compact paint bytes.
@(private = "file")
circle_bucket_write :: proc(self: ^Circle_Bucket, w: ^mln_wire.Writer) {
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_wire.write_varint(w, u64(len(self.segments)))
	for &segment in self.segments {
		segment_base_write(&segment, w)
	}
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &circle_binders_type)
}

// Reads what `circle_bucket_write` wrote, into memory from `context.allocator`,
// without centers or compact paint bytes. Free it with `circle_bucket_destroy`.
@(private = "file")
circle_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Circle_Bucket, ok: bool) {
	value = circle_bucket_default()
	read: {
		vertices := mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		mln_engine.geometry_list_destroy(&value.vertices)
		value.vertices = vertices
		segment_count := mln_wire.reader_length_of(r, Segment_Base) or_break read
		reserve(&value.segments, segment_count)
		for _ in 0 ..< segment_count {
			append(&value.segments, segment_base_read(Segment_Base, r) or_break read)
		}
		binders := mln_engine.layer_binders_read(r, &circle_binders_type) or_break read
		mln_engine.layer_binders_destroy(&value.paint_property_binders)
		value.paint_property_binders = binders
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
	if mln_engine.upload_caps(up) != nil {
		if !mln_engine.geometry_list_is_moved(&self.vertices) {
			vertices := mln_engine.geometry_list_data(&self.vertices)
			centers := make([dynamic][2]i16, 0, len(vertices) / 4, self.centers.allocator)
			for i := 0; i < len(vertices); i += 4 {
				append(&centers, mln_engine.point_center(vertices[i].a1))
			}
			delete(self.centers)
			self.centers = centers
		}
		allocator := self.compact_paint.allocator
		for &layer in self.paint_property_binders.layers {
			layer_id := layer.id
			binders := &layer.binders
			buffer := &binders.interleaved_vertex_buffer
			if !circle_binders_depends_on_feature_state(binders) &&
			   !mln_engine.geometry_list_is_moved(&buffer.shared_vertex_vector) &&
			   needs_compact_quad_paint(buffer.stride) {
				bytes := compact_quad_bytes(
					mln_engine.geometry_list_data(&buffer.shared_vertex_vector),
					buffer.stride,
					allocator,
				)
				if kept, held := &self.compact_paint[layer_id]; held {
					delete(kept^)
					kept^ = bytes
				} else {
					self.compact_paint[strings.clone(layer_id, allocator)] = bytes
				}
			}
		}
	}
	mln_engine.upload_list(up, &self.vertices)
	mln_engine.upload_binders(up, &self.paint_property_binders, &circle_binders_type)
}
