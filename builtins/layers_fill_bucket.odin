package mln_builtins

import "base:intrinsics"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Keep colors in a single texel and the atlas rectangle texel-aligned.
//
// derive(PaintPropertyBinders(mln_style.Fill_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Fill_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	fill_color:                mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	fill_outline_color:        mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"outline_color"`,
	fill_pattern:              mln_engine.Cross_Faded_Paint_Property_Binder(
		mln_style.Expression_Image,
	) `attributes:"pattern_from,pattern_to,pattern_pixel_ratio"`,
	fill_opacity:              mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
}

// `rows_layout` of the fields as the shaders name them: the color, the outline
// color, the opacity, the patterns' rectangles and their pixel ratios.
@(private, require_results)
fill_binders_row_layout :: proc(self: ^Fill_Binders) -> u32 {
	return rows_layout(
		&self.interleaved_vertex_buffer,
		fill_binders_source_rows(self),
		[?]Row_Field {
			{&self.fill_color.paint_property_binder_base, 0},
			{&self.fill_outline_color.paint_property_binder_base, 0},
			{&self.fill_opacity.paint_property_binder_base, 0},
			{&self.fill_pattern.paint_property_binder_base, 0},
			{&self.fill_pattern.paint_property_binder_base, 2},
		},
	)
}

// The position and feature index share a buffer so pulled outlines fit
// both endpoints and the paint rows in three storage bindings.
@(private)
Fill_Row_Vertex :: struct {
	pos:     [2]i16,
	feature: u32,
}
#assert(size_of(Fill_Row_Vertex) == 8)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Row_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_row_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Fill_Row_Vertex, pos))},
	{name = "feature", format = .U_Int, offset = u32(offset_of(Fill_Row_Vertex, feature))},
}

@(private)
Fill_Layout_Vertex :: struct {
	a1: [2]i16,
}
#assert(size_of(Fill_Layout_Vertex) == 4)
#assert(offset_of(Fill_Layout_Vertex, a1) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Layout_Vertex))

// The vertex's attributes, for `mln_engine.vertex_binding_of`.
@(private, rodata)
fill_layout_vertex_attributes := [?]mln_engine.Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Fill_Layout_Vertex, a1))},
}

// Free it with `fill_bucket_destroy`. `fill_bucket_write` and
// `fill_bucket_read` are written by hand: they need the binders' table.
@(private)
Fill_Bucket :: struct {
	// Outline line indices, built when `needs_outlines` is true. On devices
	// that draw outlines as quads, upload derives per-vertex outline ends
	// from these and discards them.
	basic_lines:              mln_engine.Geometry_List(u16), // Owned.
	basic_line_segments:      [dynamic]Segment_Base, // Owned.
	vertices:                 mln_engine.Geometry_List(Fill_Layout_Vertex), // Owned.
	// The vertices with their features' rows, of a bucket whose paint differs by
	// feature: `fill_bucket_finish` makes them in place of `vertices`.
	row_vertices:             mln_engine.Geometry_List(Fill_Row_Vertex), // Owned.
	// Exclusive end of each feature's vertices, used only during layout; nil
	// where no layer's paint differs by feature. Doesn't cross the wire.
	row_ends:                 Maybe([dynamic]int), // Owned.
	triangles:                mln_engine.Geometry_List(u16), // Owned.
	triangle_segments:        [dynamic]Segment_Base, // Owned.
	subdivision_granularity:  mln_style.Subdivision_Granularity_Setting,
	// Whether the layers round the polygons' corners: then `arcs` says how
	// each vertex moves with the corner distance, and is empty otherwise.
	rounds_corners:           bool,
	// Whether any layer in the group may draw outlines.
	needs_outlines:           bool,
	// The tile units in a meter on the ground at the tile's center
	// (`tile_units_per_ground_meter`), the scale that the corner distance takes
	// across the tile: 0 where the layers don't round corners.
	units_per_meter:          f64,
	arcs:                     mln_engine.Geometry_List(Fill_Arc_Vertex), // Owned.
	paint_property_binders:   mln_engine.Layer_Binders(Fill_Binders), // Owned.
	// By layer id. Crosses the wire in key order.
	sdf_patterns:             map[string]bool, // Owned, with keys from the map's allocator.
	// Crosses the wire in order.
	mixed_sdf_pattern_layers: map[string]struct{}, // Owned, with keys from the map's allocator.
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `fill_bucket_destroy`.
@(private, require_results)
fill_bucket_clone :: proc(self: ^Fill_Bucket, allocator := context.allocator) -> Fill_Bucket {
	sdf_patterns := make(map[string]bool, allocator)
	for layer_id, sdf in self.sdf_patterns {
		sdf_patterns[strings.clone(layer_id, allocator)] = sdf
	}
	mixed_sdf_pattern_layers := make(map[string]struct{}, allocator)
	for layer_id in self.mixed_sdf_pattern_layers {
		mixed_sdf_pattern_layers[strings.clone(layer_id, allocator)] = {}
	}
	row_ends: Maybe([dynamic]int)
	if ends, ok := self.row_ends.?; ok {
		row_ends = slice.clone_to_dynamic(ends[:], allocator)
	}
	return {
		basic_lines = mln_engine.geometry_list_clone(&self.basic_lines, allocator),
		basic_line_segments = slice.clone_to_dynamic(self.basic_line_segments[:], allocator),
		vertices = mln_engine.geometry_list_clone(&self.vertices, allocator),
		row_vertices = mln_engine.geometry_list_clone(&self.row_vertices, allocator),
		row_ends = row_ends,
		triangles = mln_engine.geometry_list_clone(&self.triangles, allocator),
		triangle_segments = slice.clone_to_dynamic(self.triangle_segments[:], allocator),
		subdivision_granularity = self.subdivision_granularity,
		rounds_corners = self.rounds_corners,
		needs_outlines = self.needs_outlines,
		units_per_meter = self.units_per_meter,
		arcs = mln_engine.geometry_list_clone(&self.arcs, allocator),
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			fill_binders_type.clone,
			allocator,
		),
		sdf_patterns = sdf_patterns,
		mixed_sdf_pattern_layers = mixed_sdf_pattern_layers,
	}
}

@(private)
fill_bucket_destroy :: proc(self: ^Fill_Bucket) {
	mln_engine.geometry_list_destroy(&self.basic_lines)
	delete(self.basic_line_segments)
	mln_engine.geometry_list_destroy(&self.vertices)
	mln_engine.geometry_list_destroy(&self.row_vertices)
	if ends, ok := self.row_ends.?; ok {
		delete(ends)
	}
	mln_engine.geometry_list_destroy(&self.triangles)
	delete(self.triangle_segments)
	mln_engine.geometry_list_destroy(&self.arcs)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	for layer_id in self.sdf_patterns {
		delete(layer_id, self.sdf_patterns.allocator)
	}
	delete(self.sdf_patterns)
	for layer_id in self.mixed_sdf_pattern_layers {
		delete(layer_id, self.mixed_sdf_pattern_layers.allocator)
	}
	delete(self.mixed_sdf_pattern_layers)
	self^ = {}
}

// Writes the fields in order, without the features' ends.
@(private = "file")
fill_bucket_write :: proc(self: ^Fill_Bucket, w: ^mln_wire.Writer) {
	mln_engine.geometry_list_write(&self.basic_lines, w)
	segments_write(&self.basic_line_segments, w)
	mln_engine.geometry_list_write(&self.vertices, w)
	mln_engine.geometry_list_write(&self.row_vertices, w)
	mln_engine.geometry_list_write(&self.triangles, w)
	segments_write(&self.triangle_segments, w)
	mln_style.subdivision_granularity_setting_write(&self.subdivision_granularity, w)
	mln_wire.bool_write(&self.rounds_corners, w)
	mln_wire.bool_write(&self.needs_outlines, w)
	mln_wire.f64_write(&self.units_per_meter, w)
	mln_engine.geometry_list_write(&self.arcs, w)
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &fill_binders_type)
	mln_wire.sorted_map_write(&self.sdf_patterns, w)
	mln_wire.set_write(&self.mixed_sdf_pattern_layers, w)
}

// Reads what `fill_bucket_write` wrote, into memory from `context.allocator`.
// Free it with `fill_bucket_destroy`.
@(private = "file")
fill_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Fill_Bucket, ok: bool) {
	read: {
		value.basic_lines = mln_engine.geometry_list_read(type_of(value.basic_lines), r) or_break read
		segments_read(r, &value.basic_line_segments) or_break read
		value.vertices = mln_engine.geometry_list_read(type_of(value.vertices), r) or_break read
		value.row_vertices = mln_engine.geometry_list_read(type_of(value.row_vertices), r) or_break read
		value.triangles = mln_engine.geometry_list_read(type_of(value.triangles), r) or_break read
		segments_read(r, &value.triangle_segments) or_break read
		value.subdivision_granularity = mln_style.subdivision_granularity_setting_read(
			mln_style.Subdivision_Granularity_Setting,
			r,
		) or_break read
		value.rounds_corners = mln_wire.bool_read(bool, r) or_break read
		value.needs_outlines = mln_wire.bool_read(bool, r) or_break read
		value.units_per_meter = mln_wire.f64_read(f64, r) or_break read
		value.arcs = mln_engine.geometry_list_read(type_of(value.arcs), r) or_break read
		value.paint_property_binders = mln_engine.layer_binders_read(r, &fill_binders_type) or_break read
		value.sdf_patterns = mln_wire.sorted_map_read(map[string]bool, r) or_break read
		value.mixed_sdf_pattern_layers = mln_wire.set_read(map[string]struct{}, r) or_break read
		return value, true
	}
	fill_bucket_destroy(&value)
	return {}, false
}

// Written out, since `mln_wire`'s procs for lists don't know this package's
// types.
@(private = "file")
segments_write :: proc(segments: ^[dynamic]Segment_Base, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(segments)))
	for &segment in segments {
		segment_base_write(&segment, w)
	}
}

// Reads what `segments_write` wrote into `segments`, whose memory is from
// `context.allocator` and which the caller frees also where it fails.
@(private = "file", require_results)
segments_read :: proc(r: ^mln_wire.Reader, segments: ^[dynamic]Segment_Base) -> (ok: bool) {
	len_ := mln_wire.reader_length_of(r, Segment_Base) or_return
	segments^ = make([dynamic]Segment_Base, 0, len_)
	for _ in 0 ..< len_ {
		append(segments, segment_base_read(Segment_Base, r) or_return)
	}
	return true
}

// A bucket with no features of the layers of `paint_property_binders`,
// which splits its polygons as `subdivision_granularity` says, rounds
// their corners if `rounds_corners`, builds outlines if `needs_outlines`,
// in a tile with `units_per_meter` tile units in a meter on the ground.
//
// Takes ownership of `paint_property_binders`. Returns memory from `allocator`;
// free it with `fill_bucket_destroy`.
@(private, require_results)
fill_bucket_make :: proc(
	paint_property_binders: mln_engine.Layer_Binders(Fill_Binders),
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	rounds_corners: bool,
	needs_outlines: bool,
	units_per_meter: f64,
	allocator := context.allocator,
) -> Fill_Bucket {
	row_ends: Maybe([dynamic]int)
	for &layer in paint_property_binders.layers {
		if layer.binders.interleaved_vertex_buffer.stride != 0 {
			row_ends = make([dynamic]int, allocator)
			break
		}
	}
	return {
		basic_lines = mln_engine.geometry_list_default(u16, allocator),
		basic_line_segments = make([dynamic]Segment_Base, allocator),
		vertices = mln_engine.geometry_list_default(Fill_Layout_Vertex, allocator),
		row_vertices = mln_engine.geometry_list_default(Fill_Row_Vertex, allocator),
		row_ends = row_ends,
		triangles = mln_engine.geometry_list_default(u16, allocator),
		triangle_segments = make([dynamic]Segment_Base, allocator),
		subdivision_granularity = subdivision_granularity,
		rounds_corners = rounds_corners,
		needs_outlines = needs_outlines,
		units_per_meter = units_per_meter,
		arcs = mln_engine.geometry_list_default(Fill_Arc_Vertex, allocator),
		paint_property_binders = paint_property_binders,
		sdf_patterns = make(map[string]bool, allocator),
		mixed_sdf_pattern_layers = make(map[string]struct{}, allocator),
	}
}

// Adds the polygons of `geometry`, a feature's in the tile `canonical`.
// Borrows both. Returns how many rows of paint the bucket's features have with
// this one's; `ok` is false for a feature that needs none: one without
// vertices, or in a bucket whose paint doesn't differ by feature.
@(private)
fill_bucket_add_geometry :: proc(
	self: ^Fill_Bucket,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	canonical: mln_style.Canonical_Tile_ID,
	tessellator: ^Tessellator,
) -> (
	rows: int,
	ok: bool,
) {
	buffers := Fill_Buffers {
		vertices = mln_engine.geometry_list_values(&self.vertices),
		triangles = {indexes = mln_engine.geometry_list_values(&self.triangles), segments = &self.triangle_segments},
	}
	if self.needs_outlines {
		buffers.lines = Indexed {
			indexes  = mln_engine.geometry_list_values(&self.basic_lines),
			segments = &self.basic_line_segments,
		}
	}
	if self.rounds_corners {
		buffers.arcs = mln_engine.geometry_list_values(&self.arcs)
	}
	granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
		self.subdivision_granularity.fill,
		canonical.z,
	)
	fill_buffers_add_polygons(&buffers, geometry, canonical, granularity, tessellator)
	ends := (&self.row_ends.?) or_return
	end := mln_engine.geometry_list_len(&self.vertices)
	if end == (ends[len(ends) - 1] if len(ends) != 0 else 0) {
		return 0, false
	}
	append(ends, end)
	return len(ends), true
}

// Pairs the vertices with their features' rows, once every feature is added.
@(private)
fill_bucket_finish :: proc(self: ^Fill_Bucket) {
	ends, has_rows := self.row_ends.?
	if !has_rows {
		return
	}
	defer delete(ends)
	self.row_ends = nil
	rows_interleave(
		&self.vertices,
		&self.row_vertices,
		ends[:],
		proc(vertex: Fill_Layout_Vertex, feature: u32) -> Fill_Row_Vertex {
			return {pos = vertex.a1, feature = feature}
		},
	)
}

// Whether the bucket has anything to draw.
@(private, require_results)
fill_bucket_has_data :: proc(self: ^Fill_Bucket) -> bool {
	return len(self.triangle_segments) != 0 || len(self.basic_line_segments) != 0
}

// Records whether the layer `layer_id` draws a pattern that is an SDF
// image; a layer can't mix both. Copies `layer_id` where it keeps it.
@(private)
fill_bucket_record_sdf_pattern :: proc(self: ^Fill_Bucket, layer_id: string, sdf: bool) {
	existing, recorded := self.sdf_patterns[layer_id]
	if !recorded {
		self.sdf_patterns[strings.clone(layer_id, self.sdf_patterns.allocator)] = sdf
	} else if existing != sdf && layer_id not_in self.mixed_sdf_pattern_layers {
		self.mixed_sdf_pattern_layers[strings.clone(layer_id, self.mixed_sdf_pattern_layers.allocator)] = {}
		support.log_event(
			.Warn,
			LOG_TARGET_STYLE,
			"Cannot mix SDF and non-SDF fill patterns in a layer",
			{"layer_id", layer_id},
		)
	}
}

// Whether the layer `layer_id`'s patterns are SDF images.
@(private, require_results)
fill_bucket_is_sdf_pattern :: proc(self: ^Fill_Bucket, layer_id: string) -> bool {
	return self.sdf_patterns[layer_id] or_else false
}

// `max_elevation` and `min_elevation` are nil: a fill has no height.
@(private, rodata)
fill_bucket_type := mln_engine.Bucket_Type(Fill_Bucket) {
	upload = fill_bucket_upload,
	clone = proc(self: ^Fill_Bucket) -> Fill_Bucket {return fill_bucket_clone(self)},
	destroy = fill_bucket_destroy,
	write = fill_bucket_write,
	read = fill_bucket_read,
}

@(private)
fill_bucket_upload :: proc(self: ^Fill_Bucket, up: ^mln_engine.Upload) {
	if caps := mln_engine.upload_caps(up); caps != nil {
		quads := draws_outline_quads(caps)
		if len(self.basic_line_segments) == 0 {
			mln_engine.geometry_list_discard(&self.basic_lines)
		} else if quads {
			// What `outline_ends` takes beside the vertices.
			Outline :: struct {
				lines:    []u16,
				segments: []Segment_Base,
			}
			outline := Outline{mln_engine.geometry_list_data(&self.basic_lines), self.basic_line_segments[:]}
			if mln_engine.geometry_list_is_empty(&self.row_vertices) {
				mln_engine.upload_derive(
					up,
					&self.vertices,
					proc(vertices: []Fill_Layout_Vertex, outline: ^Outline) -> [dynamic]Fill_Layout_Vertex {
						return outline_ends(vertices, outline.lines, outline.segments)
					},
					&outline,
				)
			} else {
				mln_engine.upload_derive(
					up,
					&self.row_vertices,
					proc(vertices: []Fill_Row_Vertex, outline: ^Outline) -> [dynamic]Fill_Layout_Vertex {
						return mapped_outline_ends(
							vertices,
							outline.lines,
							outline.segments,
							proc(vertex: Fill_Row_Vertex) -> Fill_Layout_Vertex {return {a1 = vertex.pos}},
						)
					},
					&outline,
				)
			}
			if self.rounds_corners {
				mln_engine.upload_derive(
					up,
					&self.arcs,
					proc(arcs: []Fill_Arc_Vertex, outline: ^Outline) -> [dynamic]Fill_Arc_Vertex {
						return outline_ends(arcs, outline.lines, outline.segments)
					},
					&outline,
				)
			}
			mln_engine.geometry_list_discard(&self.basic_lines)
		} else {
			mln_engine.upload_indexes(up, &self.basic_lines)
		}
	}
	if mln_engine.geometry_list_is_empty(&self.row_vertices) {
		mln_engine.upload_list(up, &self.vertices)
	} else {
		mln_engine.upload_list(up, &self.row_vertices)
	}
	mln_engine.upload_indexes(up, &self.triangles)
	if self.rounds_corners {
		mln_engine.upload_list(up, &self.arcs)
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &fill_binders_type)
}
