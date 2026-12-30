package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:math/linalg"
import "core:slice"
import "core:sync"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The dash entry occupies the first texel whenever it varies by feature.
//
// derive(PaintPropertyBinders(mln_style.Line_Paint_Properties(.Possibly_Evaluated), rows))
@(private)
Line_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	line_dasharray:            Dash_Array_Binder `attributes:"dasharray"`,
	line_color:                mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	line_blur:                 mln_engine.Paint_Property_Binder(f32) `attributes:"blur"`,
	line_opacity:              mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	line_gap_width:            mln_engine.Paint_Property_Binder(f32) `attributes:"gapwidth"`,
	line_offset:               mln_engine.Paint_Property_Binder(f32) `attributes:"offset"`,
	line_width:                mln_engine.Paint_Property_Binder(f32) `attributes:"width"`,
	line_floor_width:          mln_engine.Paint_Property_Binder(f32) `attributes:"floorwidth"`,
	line_pattern:              mln_engine.Cross_Faded_Paint_Property_Binder(
		mln_style.Expression_Image,
	) `attributes:"pattern_from,pattern_to"`,
}

// `rows_layout` of the fields as the shaders name them: the numbers, then the
// patterns' rectangles of a `pattern`'s shaders and the color of any other.
@(private, require_results)
line_binders_row_layout :: proc(self: ^Line_Binders, pattern: bool) -> u32 {
	material := &self.line_color.paint_property_binder_base
	if pattern {
		material = &self.line_pattern.paint_property_binder_base
	}
	return rows_layout(
		&self.interleaved_vertex_buffer,
		line_binders_source_rows(self),
		[?]Row_Field {
			{&self.line_blur.paint_property_binder_base, 0},
			{&self.line_opacity.paint_property_binder_base, 0},
			{&self.line_gap_width.paint_property_binder_base, 0},
			{&self.line_offset.paint_property_binder_base, 0},
			{&self.line_width.paint_property_binder_base, 0},
			{&self.line_floor_width.paint_property_binder_base, 0},
			{material, 0},
		},
	)
}

// The binder of `line-dasharray`. Where the dash array differs by feature,
// each feature's row holds its pattern's `Dash_Entry` in the bucket's
// `Dash_Atlas`, as four floats with the last unused.
//
// The interface is a field beside the variants, as the generated code of
// `Line_Binders` reads it. Free it with `dash_array_binder_destroy`.
// derive(Wire)
@(private)
Dash_Array_Binder :: struct {
	paint_property_binder_base: mln_engine.Paint_Property_Binder_Base `wire:"skip"`, // set by `dash_array_binder_default`
	variant:                    union #no_nil {
		Dash_Array_Binder_Constant,
		^Per_Feature_Dashes, // Owned.
	} `wire:"with=dash_array_binder_variant"`,
	allocator:                  runtime.Allocator, // the variant's
}

@(private)
Dash_Array_Binder_Constant :: struct {}

// The data of a `Dash_Array_Binder` whose dash array differs by feature.
//
// It holds no allocator: what it owns comes from its binder's. Free it with
// `per_feature_dashes_destroy`.
// derive(Wire)
@(private)
Per_Feature_Dashes :: struct {
	expression:    mln_style.Property_Expression([dynamic]f32), // Owned.
	default_value: [dynamic]f32, // Owned.
	zoom:          f32,
	cap:           mln_style.Evaluated(mln_style.Line_Cap_Type), // Owned.
	atlas:         Dash_Atlas, // Owned.
	vertex_data:   mln_engine.Interleaved_Vertex_Data,
}

// Returns memory from `allocator`; free it with `per_feature_dashes_destroy`.
@(private, require_results)
per_feature_dashes_clone :: proc(self: ^Per_Feature_Dashes, allocator := context.allocator) -> Per_Feature_Dashes {
	return {
		expression = mln_style.property_expression_clone(&self.expression, allocator),
		default_value = slice.clone_to_dynamic(self.default_value[:], allocator),
		zoom = self.zoom,
		cap = mln_style.evaluated_clone(&self.cap, allocator),
		atlas = dash_atlas_clone(&self.atlas, allocator),
		vertex_data = self.vertex_data,
	}
}

// `allocator` is the one that the memory of `self` is from.
@(private)
per_feature_dashes_destroy :: proc(self: ^Per_Feature_Dashes, allocator := context.allocator) {
	mln_style.property_expression_destroy(&self.expression, allocator)
	delete(self.default_value)
	mln_style.evaluated_destroy(&self.cap, allocator)
	dash_atlas_destroy(&self.atlas)
	self^ = {}
}

// The size of a dash vertex: four floats.
@(private = "file")
DASH_VERTEX_SIZE :: 16

// A constant binder. The generated `dash_array_binder_read` starts from it,
// since the interface doesn't cross the wire.
@(private, require_results)
dash_array_binder_default :: proc(allocator := context.allocator) -> Dash_Array_Binder {
	return {
		paint_property_binder_base = {vtable = &dash_array_binder_vtable},
		variant = Dash_Array_Binder_Constant{},
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `dash_array_binder_destroy`.
@(private, require_results)
dash_array_binder_clone :: proc(self: ^Dash_Array_Binder, allocator := context.allocator) -> Dash_Array_Binder {
	clone := dash_array_binder_default(allocator)
	switch dashes in self.variant {
	case Dash_Array_Binder_Constant:
	case ^Per_Feature_Dashes:
		clone.variant = new_clone(per_feature_dashes_clone(dashes, allocator), allocator)
	}
	return clone
}

@(private)
dash_array_binder_destroy :: proc(self: ^Dash_Array_Binder) {
	switch dashes in self.variant {
	case Dash_Array_Binder_Constant:
	case ^Per_Feature_Dashes:
		per_feature_dashes_destroy(dashes, self.allocator)
		free(dashes, self.allocator)
	}
	self^ = {}
}

// Writes the variant's index, then its value.
@(private)
dash_array_binder_variant_write :: proc(
	self: ^intrinsics.type_field_type(Dash_Array_Binder, "variant"),
	w: ^mln_wire.Writer,
) {
	switch dashes in self {
	case Dash_Array_Binder_Constant:
		mln_wire.write_tag(w, 0)
	case ^Per_Feature_Dashes:
		mln_wire.write_tag(w, 1)
		per_feature_dashes_write(dashes, w)
	}
}

// Reads what `dash_array_binder_variant_write` wrote, into memory from
// `context.allocator`.
@(private)
dash_array_binder_variant_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	intrinsics.type_field_type(Dash_Array_Binder, "variant") {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return Dash_Array_Binder_Constant{}, true
	case 1:
		dashes := per_feature_dashes_read(Per_Feature_Dashes, r) or_return
		return new_clone(dashes), true
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}

// The binder of `value`, `line-dasharray` evaluated for a tile at `zoom`.
// Copies what it keeps. Returns memory from `allocator`; free it with
// `dash_array_binder_destroy`.
@(private, require_results)
dash_array_binder_make :: proc(
	value: ^mln_style.Evaluated([dynamic]f32),
	zoom: f32,
	allocator := context.allocator,
) -> Dash_Array_Binder {
	binder := dash_array_binder_default(allocator)
	switch &v in value {
	case ^mln_style.Evaluated_Transition([dynamic]f32):
		// Dash arrays have no value between two.
		return dash_array_binder_make(&v.to, zoom, allocator)
	case [dynamic]f32, mln_style.Faded([dynamic]f32):
	case mln_style.Evaluated_Per_Feature([dynamic]f32):
		binder.variant = new_clone(
			Per_Feature_Dashes {
				expression = mln_style.property_expression_clone(&v.expression, allocator),
				default_value = slice.clone_to_dynamic(v.default[:], allocator),
				zoom = zoom,
				cap = mln_style.Line_Cap_Type.Butt,
				atlas = dash_atlas_default(allocator),
				vertex_data = mln_engine.Interleaved_Vertex_Data_Uninitialized{},
			},
			allocator,
		)
	}
	return binder
}

// Whether the features' patterns differ by zoom too.
@(private, require_results)
dash_array_binder_is_interpolated :: proc(self: ^Dash_Array_Binder) -> bool {
	dashes, ok := self.variant.(^Per_Feature_Dashes)
	return ok && !dashes.expression.base.is_zoom_constant
}

// Places the features' patterns in the rows of `buffer`: a texel each, of one
// zoom's pattern whether the rows are `source_only` or not.
@(private)
dash_array_binder_set_row_field :: proc(
	self: ^Dash_Array_Binder,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	source_only: bool,
) {
	dash_array_binder_set_interleaved(&self.paint_property_binder_base, buffer)
}

// Sets the `line-cap` that gives a feature round dashes. Copies `line_cap`.
@(private)
dash_array_binder_set_line_cap :: proc(
	self: ^Dash_Array_Binder,
	line_cap: ^mln_style.Evaluated(mln_style.Line_Cap_Type),
) {
	if dashes, ok := self.variant.(^Per_Feature_Dashes); ok {
		cap_ := mln_style.evaluated_clone(line_cap, self.allocator)
		mln_style.evaluated_destroy(&dashes.cap, self.allocator)
		dashes.cap = cap_
	}
}

// The patterns of the features, or nil if the dash array doesn't differ by
// feature. Borrowed: valid while `self` is.
@(private, require_results)
dash_array_binder_atlas :: proc(self: ^Dash_Array_Binder) -> ^Dash_Atlas {
	dashes, ok := self.variant.(^Per_Feature_Dashes)
	return &dashes.atlas if ok else nil
}

@(private = "file", require_results)
dash_array_binder_vertex_offset :: proc(self: ^Dash_Array_Binder) -> (offset: int, ok: bool) {
	dashes := self.variant.(^Per_Feature_Dashes) or_return
	return mln_engine.interleaved_vertex_data_offset(dashes.vertex_data)
}

// The procs for feature state, which the binder never reads, are nil.
@(private = "file", rodata)
dash_array_binder_vtable := mln_engine.Paint_Property_Binder_Base_VTable {
	set_interleaved     = dash_array_binder_set_interleaved,
	repopulates         = dash_array_binder_repopulates,
	populate            = dash_array_binder_populate,
	binder_vertex_count = dash_array_binder_binder_vertex_count,
	attribute           = dash_array_binder_attribute,
}

@(private = "file")
dash_array_binder_set_interleaved :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
) {
	self := container_of(base, Dash_Array_Binder, "paint_property_binder_base")
	dashes, ok := self.variant.(^Per_Feature_Dashes)
	if !ok {
		return
	}
	new_vertex_offset := mln_engine.interleaved_vertex_buffer_extend_vertex_format(
		buffer,
		DASH_VERTEX_SIZE,
		align_of(f32),
	)
	if _, uninitialized := dashes.vertex_data.(mln_engine.Interleaved_Vertex_Data_Uninitialized); uninitialized {
		dashes.vertex_data = mln_engine.Interleaved_Vertex_Data_Interleaved{new_vertex_offset}
	}
}

@(private = "file")
dash_array_binder_repopulates :: proc(base: ^mln_engine.Paint_Property_Binder_Base) -> bool {
	self := container_of(base, Dash_Array_Binder, "paint_property_binder_base")
	_, constant := self.variant.(Dash_Array_Binder_Constant)
	return constant
}

@(private = "file")
dash_array_binder_populate :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	cx: ^mln_engine.Populate_Context,
) {
	self := container_of(base, Dash_Array_Binder, "paint_property_binder_base")
	dashes, ok := self.variant.(^Per_Feature_Dashes)
	if !ok {
		return
	}
	vertex_offset, placed := mln_engine.interleaved_vertex_data_offset(dashes.vertex_data)
	if !placed {
		return
	}
	context_ := mln_style.Evaluation_Context {
		zoom      = f64(dashes.zoom),
		feature   = cx.feature,
		canonical = cx.canonical,
		world     = cx.world,
	}
	dasharray := mln_style.property_expression_evaluate(
		&dashes.expression,
		&context_,
		slice.clone_to_dynamic(dashes.default_value[:], context.temp_allocator),
		context.temp_allocator,
	)
	line_cap := mln_style.evaluated_evaluate(&dashes.cap, &context_, context.temp_allocator)
	cap_: Line_Pattern_Cap = .Round if line_cap == .Round else .Square
	entry := dash_atlas_add(&dashes.atlas, dasharray[:], cap_)
	value := [4]f32{entry.y, entry.height, entry.width, 0.0}
	#assert(size_of(value) == DASH_VERTEX_SIZE)
	mln_engine.interleaved_vertex_buffer_fill(
		buffer,
		{buffer.vertex_count, cx.length},
		vertex_offset,
		slice.to_bytes(value[:]),
	)
}

@(private = "file")
dash_array_binder_binder_vertex_count :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
) -> int {
	self := container_of(base, Dash_Array_Binder, "paint_property_binder_base")
	_, placed := dash_array_binder_vertex_offset(self)
	return buffer.vertex_count if placed else 0
}

@(private = "file")
dash_array_binder_attribute :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	index: int,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	self := container_of(base, Dash_Array_Binder, "paint_property_binder_base")
	vertex_offset := dash_array_binder_vertex_offset(self) or_return
	return .Float4, u32(vertex_offset), true
}

// The heights of a source layer, which supplies one mode of them per tile.
// derive(Wire)
@(private)
Line_Heights :: struct {
	mode:            mln_style.Height_Mode,
	units_per_meter: f64,
	range:           mln_style.Range(f32),
}

// The vertices of a bucket's lines. The positions that the ground is sampled at
// stay on the CPU: one for each vertex in the map plane, and a corner for the
// vertices that share it where they face the viewport.
//
// Free it with `line_mesh_destroy`.
// derive(Wire)
@(private)
Line_Mesh :: union #no_nil {
	Line_Mesh_Map,
	Line_Mesh_Viewport,
}

@(private)
Line_Mesh_Map :: struct {
	vertices:  mln_engine.Geometry_List(Line_Layout_Vertex), // Owned.
	// As many as the vertices of raised lines, and none of flat ones.
	positions: mln_engine.Geometry_List(Line_Position), // Owned.
}

@(private)
Line_Mesh_Viewport :: struct {
	vertices: mln_engine.Geometry_List(Viewport_Vertex), // Owned.
	corners:  mln_engine.Geometry_List(Viewport_Corner), // Owned.
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `line_mesh_destroy`.
@(private, require_results)
line_mesh_clone :: proc(self: ^Line_Mesh, allocator := context.allocator) -> Line_Mesh {
	switch &mesh in self {
	case Line_Mesh_Map:
		return Line_Mesh_Map {
			vertices = mln_engine.geometry_list_clone(&mesh.vertices, allocator),
			positions = mln_engine.geometry_list_clone(&mesh.positions, allocator),
		}
	case Line_Mesh_Viewport:
		return Line_Mesh_Viewport {
			vertices = mln_engine.geometry_list_clone(&mesh.vertices, allocator),
			corners = mln_engine.geometry_list_clone(&mesh.corners, allocator),
		}
	}
	return {}
}

@(private)
line_mesh_destroy :: proc(self: ^Line_Mesh) {
	switch &mesh in self {
	case Line_Mesh_Map:
		mln_engine.geometry_list_destroy(&mesh.vertices)
		mln_engine.geometry_list_destroy(&mesh.positions)
	case Line_Mesh_Viewport:
		mln_engine.geometry_list_destroy(&mesh.vertices)
		mln_engine.geometry_list_destroy(&mesh.corners)
	}
	self^ = {}
}

// How many vertices it has.
@(private, require_results)
line_mesh_len :: proc(self: ^Line_Mesh) -> int {
	switch &mesh in self {
	case Line_Mesh_Map:
		return mln_engine.geometry_list_len(&mesh.vertices)
	case Line_Mesh_Viewport:
		return mln_engine.geometry_list_len(&mesh.vertices)
	}
	return 0
}

// Free it with `line_bucket_destroy`. `line_bucket_write` and
// `line_bucket_read` are written by hand: they need the binders' table.
@(private)
Line_Bucket :: struct {
	layout:                  mln_style.Line_Layout_Properties(.Possibly_Evaluated), // Owned, from `allocator`.
	mesh:                    Line_Mesh, // Owned.
	heights:                 Maybe(Line_Heights), // nil for flat lines.
	// A vertex for each of the mesh's, or nil: only buckets shared by a dashed or
	// patterned layer need path lengths.
	path:                    Maybe(mln_engine.Geometry_List(Line_Path_Vertex)), // Owned.
	// The row of each vertex's feature in the layers' paint, empty where no
	// layer's differs by feature.
	features:                mln_engine.Geometry_List(mln_engine.Feature_Row_Vertex), // Owned.
	// The row of the next feature that has vertices, used only during layout; nil
	// where no layer's paint differs by feature. Doesn't cross the wire.
	next_row:                Maybe(u32),
	// A vertex for each of the mesh's once a line is clipped, and none
	// before: zeros for the vertices of a line that isn't.
	progress:                mln_engine.Geometry_List(Line_Progress_Vertex), // Owned.
	// The parts of their whole lines that the clipped lines are, from and
	// to a fraction of the whole line's length: a row each of the tile's
	// color ramp, which `progress` indexes.
	clips:                   [dynamic][2]f64, // Owned.
	// The length of the longest clipped line, in tile units.
	max_clip_length:         f64,
	triangles:               mln_engine.Geometry_List(u16), // Owned.
	segments:                [dynamic]Segment_Base, // Owned.
	paint_property_binders:  mln_engine.Layer_Binders(Line_Binders), // Owned.
	zoom:                    f32,
	// How many times the tile is magnified past its data's zoom.
	overscaling:             u32,
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	allocator:               runtime.Allocator, // the layout's
}

// A copy whose geometry keeps its identities. Returns memory from `allocator`;
// free it with `line_bucket_destroy`.
@(private, require_results)
line_bucket_clone :: proc(self: ^Line_Bucket, allocator := context.allocator) -> Line_Bucket {
	path: Maybe(mln_engine.Geometry_List(Line_Path_Vertex))
	if list, ok := &self.path.?; ok {
		path = mln_engine.geometry_list_clone(list, allocator)
	}
	return {
		layout = mln_style.line_layout_properties_clone(&self.layout, allocator),
		mesh = line_mesh_clone(&self.mesh, allocator),
		heights = self.heights,
		path = path,
		features = mln_engine.geometry_list_clone(&self.features, allocator),
		next_row = self.next_row,
		progress = mln_engine.geometry_list_clone(&self.progress, allocator),
		clips = slice.clone_to_dynamic(self.clips[:], allocator),
		max_clip_length = self.max_clip_length,
		triangles = mln_engine.geometry_list_clone(&self.triangles, allocator),
		segments = slice.clone_to_dynamic(self.segments[:], allocator),
		paint_property_binders = mln_engine.layer_binders_clone(
			&self.paint_property_binders,
			line_binders_type.clone,
			allocator,
		),
		zoom = self.zoom,
		overscaling = self.overscaling,
		subdivision_granularity = self.subdivision_granularity,
		allocator = allocator,
	}
}

@(private)
line_bucket_destroy :: proc(self: ^Line_Bucket) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	mln_style.line_layout_properties_destroy(&self.layout, allocator)
	line_mesh_destroy(&self.mesh)
	if path, ok := &self.path.?; ok {
		mln_engine.geometry_list_destroy(path)
	}
	mln_engine.geometry_list_destroy(&self.features)
	mln_engine.geometry_list_destroy(&self.progress)
	delete(self.clips)
	mln_engine.geometry_list_destroy(&self.triangles)
	delete(self.segments)
	mln_engine.layer_binders_destroy(&self.paint_property_binders)
	self^ = {}
}

// Writes the fields in order, without the next row.
@(private)
line_bucket_write :: proc(self: ^Line_Bucket, w: ^mln_wire.Writer) {
	mln_style.line_layout_properties_write(&self.layout, w)
	line_mesh_write(&self.mesh, w)
	heights, has_heights := &self.heights.?
	mln_wire.bool_write(&has_heights, w)
	if has_heights {
		line_heights_write(heights, w)
	}
	path, has_path := &self.path.?
	mln_wire.bool_write(&has_path, w)
	if has_path {
		mln_engine.geometry_list_write(path, w)
	}
	mln_engine.geometry_list_write(&self.features, w)
	mln_engine.geometry_list_write(&self.progress, w)
	mln_wire.write_varint(w, u64(len(self.clips)))
	for &clip in self.clips {
		mln_wire.f64_write(&clip[0], w)
		mln_wire.f64_write(&clip[1], w)
	}
	mln_wire.f64_write(&self.max_clip_length, w)
	mln_engine.geometry_list_write(&self.triangles, w)
	mln_wire.write_varint(w, u64(len(self.segments)))
	for &segment in self.segments {
		segment_base_write(&segment, w)
	}
	mln_engine.layer_binders_write(&self.paint_property_binders, w, &line_binders_type)
	mln_wire.f32_write(&self.zoom, w)
	mln_wire.u32_write(&self.overscaling, w)
	mln_style.subdivision_granularity_setting_write(&self.subdivision_granularity, w)
}

// Reads what `line_bucket_write` wrote, into memory from `context.allocator`.
// Free it with `line_bucket_destroy`.
@(private)
line_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Line_Bucket, ok: bool) {
	read: {
		value.allocator = context.allocator
		value.layout = mln_style.line_layout_properties_read(type_of(value.layout), r) or_break read
		value.mesh = line_mesh_read(Line_Mesh, r) or_break read
		if mln_wire.bool_read(bool, r) or_break read {
			value.heights = line_heights_read(Line_Heights, r) or_break read
		}
		if mln_wire.bool_read(bool, r) or_break read {
			value.path = mln_engine.geometry_list_read(mln_engine.Geometry_List(Line_Path_Vertex), r) or_break read
		}
		value.features = mln_engine.geometry_list_read(type_of(value.features), r) or_break read
		value.progress = mln_engine.geometry_list_read(type_of(value.progress), r) or_break read
		clips_len := mln_wire.reader_length(r) or_break read
		value.clips = make([dynamic][2]f64, clips_len)
		for &clip in value.clips {
			clip[0] = mln_wire.f64_read(f64, r) or_break read
			clip[1] = mln_wire.f64_read(f64, r) or_break read
		}
		value.max_clip_length = mln_wire.f64_read(f64, r) or_break read
		value.triangles = mln_engine.geometry_list_read(type_of(value.triangles), r) or_break read
		segments_len := mln_wire.reader_length(r) or_break read
		value.segments = make([dynamic]Segment_Base, segments_len)
		for &segment in value.segments {
			segment = segment_base_read(Segment_Base, r) or_break read
		}
		value.paint_property_binders = mln_engine.layer_binders_read(r, &line_binders_type) or_break read
		value.zoom = mln_wire.f32_read(f32, r) or_break read
		value.overscaling = mln_wire.u32_read(u32, r) or_break read
		value.subdivision_granularity = mln_style.subdivision_granularity_setting_read(
			mln_style.Subdivision_Granularity_Setting,
			r,
		) or_break read
		return value, true
	}
	line_bucket_destroy(&value)
	return {}, false
}

// A bucket with no features, for the tile `tile`, of the layers of
// `paint_property_binders`, laid out as `layout` says and split as
// `subdivision_granularity` says. `patterned` is whether a layer repeats dashes or
// an image along the lines.
//
// Takes ownership of `layout`, whose memory is from `allocator`, and of
// `paint_property_binders`. Returns memory from `allocator`; free it with
// `line_bucket_destroy`.
@(private, require_results)
line_bucket_make :: proc(
	layout: mln_style.Line_Layout_Properties(.Possibly_Evaluated),
	paint_property_binders: mln_engine.Layer_Binders(Line_Binders),
	tile: mln_engine.Overscaled_Tile_ID,
	subdivision_granularity: mln_style.Subdivision_Granularity_Setting,
	patterned: bool,
	allocator := context.allocator,
) -> Line_Bucket {
	layout, paint_property_binders := layout, paint_property_binders
	next_row: Maybe(u32)
	for &layer in paint_property_binders.layers {
		dash_array_binder_set_line_cap(&layer.binders.line_dasharray, &layout.line_cap)
		if layer.binders.interleaved_vertex_buffer.stride != 0 {
			next_row = 0
		}
	}
	path: Maybe(mln_engine.Geometry_List(Line_Path_Vertex))
	if patterned {
		path = mln_engine.geometry_list_default(Line_Path_Vertex, allocator)
	}
	return {
		layout = layout,
		mesh = Line_Mesh_Map {
			vertices = mln_engine.geometry_list_default(Line_Layout_Vertex, allocator),
			positions = mln_engine.geometry_list_default(Line_Position, allocator),
		},
		path = path,
		features = mln_engine.geometry_list_default(mln_engine.Feature_Row_Vertex, allocator),
		next_row = next_row,
		progress = mln_engine.geometry_list_default(Line_Progress_Vertex, allocator),
		clips = make([dynamic][2]f64, allocator),
		triangles = mln_engine.geometry_list_default(u16, allocator),
		segments = make([dynamic]Segment_Base, allocator),
		paint_property_binders = paint_property_binders,
		zoom = f32(tile.overscaled_z),
		overscaling = mln_engine.overscaled_tile_id_overscale_factor(tile),
		subdivision_granularity = subdivision_granularity,
		allocator = allocator,
	}
}

// How far outside a feature a query for `layer` still hits it, from
// the layer's current values and the bucket's statistics of them.
@(private, require_results)
line_bucket_query_radius :: proc(self: ^Line_Bucket, layer: ^mln_engine.Evaluated_Layer(mln_style.Line)) -> f32 {
	evaluated := &layer.paint
	binders := mln_engine.layer_binders_get(&self.paint_property_binders, layer.style.id)
	translate := mln_style.evaluated_uniform(&evaluated.line_translate)
	// A line is offset to either side, so the farthest is the larger of
	// the smallest and the largest offsets' sizes.
	offset_max, line_width_max, gap_width_max: Maybe(f32)
	if binders != nil {
		statistics := &binders.line_offset.statistics
		min_, has_min := statistics.min.?
		max_, has_max := statistics.max.?
		if has_min && has_max {
			offset_max = support.max_num(abs(min_), abs(max_))
		}
		line_width_max = binders.line_width.statistics.max
		gap_width_max = binders.line_gap_width.statistics.max
	}
	offset :=
		offset_max.? or_else mln_style.evaluated_constant_or(
			&evaluated.line_offset,
			mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_OFFSET,
		)
	line_width :=
		line_width_max.? or_else mln_style.evaluated_constant_or(
			&evaluated.line_width,
			mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_WIDTH,
		)
	gap_width :=
		gap_width_max.? or_else mln_style.evaluated_constant_or(
			&evaluated.line_gap_width,
			mln_style.LINE_PAINT_PROPERTIES_DEFAULT_LINE_GAP_WIDTH,
		)
	if gap_width != 0.0 {
		line_width = gap_width + 2.0 * line_width
	}

	return line_width / 2.0 + abs(offset) + linalg.length(translate)
}

// Gives the vertices added since the last call the next row: those of one
// feature, whose lines share it even across segments. Returns how many rows of
// paint the bucket's features have with it; `ok` is false for a feature that
// needs none: one without vertices, or in a bucket whose paint doesn't differ by
// feature.
@(private, require_results)
line_bucket_finish_feature :: proc(self: ^Line_Bucket) -> (rows: int, ok: bool) {
	row := (&self.next_row.?) or_return
	vertex_count := line_mesh_len(&self.mesh)
	first := mln_engine.geometry_list_len(&self.features)
	if vertex_count == first {
		return 0, false
	}
	features := mln_engine.geometry_list_values(&self.features)
	// Grows by doubling, as this runs once per feature: `resize` alone grows to
	// just the length.
	if vertex_count > cap(features) {
		reserve(features, max(vertex_count, 2 * cap(features)))
	}
	resize(features, vertex_count)
	for &feature in features[first:] {
		feature.row = row^
	}
	row^ += 1
	return int(row^), true
}

// Whether the bucket has anything to draw.
@(private, require_results)
line_bucket_has_data :: proc(self: ^Line_Bucket) -> bool {
	return len(self.segments) != 0
}

// Adds `lines`, the lines of `feature`'s geometry in the tile
// `canonical` of the world square of `world`. The feature's layout
// values and clip range are read once, for the first line it draws.
// Borrows every argument.
@(private)
line_bucket_add_geometry :: proc(
	self: ^Line_Bucket,
	lines: ^mln_style.Tile_Feature_Geometry_Collection,
	feature: ^mln_style.Geometry_Tile_Feature,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
	tessellator: ^Tessellator,
) {
	// Without a line layer, a build's `Tessellator` has no `Line_Scratch`.
	when FEATURE_LAYER_LINE {
		// The heights of the lines that are left.
		meters: []f32
		if lines.heights != nil {
			if self.heights == nil {
				if mln_style.evaluated_uniform(&self.layout.line_pitch_alignment) == .Viewport {
					line_mesh_destroy(&self.mesh)
					self.mesh = Line_Mesh_Viewport {
						vertices = mln_engine.geometry_list_default(Viewport_Vertex, self.allocator),
						corners  = mln_engine.geometry_list_default(Viewport_Corner, self.allocator),
					}
				}
				self.heights = Line_Heights {
					mode            = lines.heights.mode,
					units_per_meter = tile_units_per_ground_meter(world, canonical^),
				}
			}
			raised, _ := &self.heights.?
			mln_style.heights_extend_range(lines.heights, &raised.range)
			meters = lines.heights.meters[:]
		}
		closed := mln_style.geometry_tile_feature_feature_type(feature) == .Polygon
		granularity := mln_style.subdivision_granularity_expression_granularity_for_zoom_level(
			self.subdivision_granularity.line,
			canonical.z,
		)
		feature_options: Maybe(Line_Options)
		for &whole_line in lines.rings {
			elevation: Maybe(Line_Elevation)
			if raised, ok := self.heights.?; ok && lines.heights != nil && len(whole_line) <= len(meters) {
				elevation = Line_Elevation {
					meters          = meters[:len(whole_line)],
					units_per_meter = raised.units_per_meter,
					granularity     = line_pieces(raised.mode, granularity, self.subdivision_granularity.terrain > 1),
				}
				meters = meters[len(whole_line):]
			}
			if len(whole_line) < (3 if closed else 2) {
				warn_invalid_geometry()
				continue
			}
			if feature_options == nil {
				feature_options = line_bucket_line_options(self, feature, closed, canonical, world)
			}
			options, _ := feature_options.?
			line := whole_line[:]
			subdivided: mln_style.Geometry_Coordinates
			defer delete(subdivided)
			if elevation == nil && granularity >= 2 {
				subdivided = subdivide_vertex_line(line, granularity, false)
				line = subdivided[:]
			}
			if clip, ok := options.clip.?; ok {
				options.clip = line_bucket_add_clip(self, clip)
			}
			attributes := Line_Attributes {
				progress = mln_engine.geometry_list_values(&self.progress),
			}
			if path, ok := &self.path.?; ok {
				attributes.path = mln_engine.geometry_list_values(path)
			}
			triangles := Indexed {
				indexes  = mln_engine.geometry_list_values(&self.triangles),
				segments = &self.segments,
			}
			output: Line_Output
			switch &mesh in self.mesh {
			case Line_Mesh_Map:
				output = Line_Output_Map {
					vertices  = mln_engine.geometry_list_values(&mesh.vertices),
					positions = mln_engine.geometry_list_values(&mesh.positions) if elevation != nil else nil,
				}
			case Line_Mesh_Viewport:
				output = Line_Output_Viewport {
					vertices = mln_engine.geometry_list_values(&mesh.vertices),
					corners  = mln_engine.geometry_list_values(&mesh.corners),
				}
			}
			length := add_line(output, attributes, &triangles, &tessellator.line, line, &options, elevation)
			self.max_clip_length = support.max_num(self.max_clip_length, length)
		}
	}
}

// `clip`, of a clipped line, with the row of the color ramp
// that covers it: the last row if the line before covered the same
// part, and a new one otherwise.
@(private = "file", require_results)
line_bucket_add_clip :: proc(self: ^Line_Bucket, clip: Line_Clip) -> Line_Clip {
	clip := clip
	range := [2]f64{clip.start, clip.end}
	if len(self.clips) == 0 || self.clips[len(self.clips) - 1] != range {
		append(&self.clips, range)
	}
	clip.row = u32(len(self.clips) - 1)
	return clip
}

// How the lines of `feature` draw: its layout values, and the range of
// it that draws if it is clipped.
@(private = "file", require_results)
line_bucket_line_options :: proc(
	self: ^Line_Bucket,
	feature: ^mln_style.Geometry_Tile_Feature,
	closed: bool,
	canonical: ^mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> Line_Options {
	clip: Maybe(Line_Clip)
	start_value, has_start := mln_style.geometry_tile_feature_value(
		feature,
		"mapbox_clip_start",
		context.temp_allocator,
	)
	end_value, has_end := mln_style.geometry_tile_feature_value(feature, "mapbox_clip_end", context.temp_allocator)
	if has_start && has_end {
		start, start_ok := mln_engine.numeric_value_f64(&start_value)
		end, end_ok := mln_engine.numeric_value_f64(&end_value)
		if start_ok && end_ok && start <= end {
			clip = Line_Clip {
				start     = start,
				end       = end,
				distances = mln_style.geometry_tile_feature_line_distances(feature),
			}
		}
	}
	context_ := mln_style.Evaluation_Context {
		zoom      = f64(self.zoom),
		feature   = feature,
		canonical = canonical,
		world     = world,
	}
	options := line_options_for_feature(&self.layout, &context_, closed, self.overscaling)
	options.clip = clip
	return options
}

// How the lines of the feature of `context_` draw with `layout`, whole.
@(private, require_results)
line_options_for_feature :: proc(
	layout: ^mln_style.Line_Layout_Properties(.Possibly_Evaluated),
	context_: ^mln_style.Evaluation_Context,
	closed: bool,
	overscaling: u32,
) -> Line_Options {
	return {
		closed = closed,
		join = mln_style.evaluated_evaluate(&layout.line_join, context_, context.temp_allocator),
		cap = mln_style.evaluated_evaluate(&layout.line_cap, context_, context.temp_allocator),
		miter_limit = mln_style.evaluated_evaluate(&layout.line_miter_limit, context_, context.temp_allocator),
		round_limit = mln_style.evaluated_evaluate(&layout.line_round_limit, context_, context.temp_allocator),
		overscaling = overscaling,
	}
}

@(private = "file")
warned_invalid_geometry: sync.Once

// Warns, once, of a line too short for a line layer to draw. A line layer
// can't draw a source's points, such as a GeoJSON `MultiPoint`. The layer
// and source aren't known here.
@(private = "file")
warn_invalid_geometry :: proc() {
	sync.once_do(&warned_invalid_geometry, proc() {
		support.log_event(.Warn, LOG_TARGET_GENERAL, "Invalid geometry in line layer")
	})
}

@(private, rodata)
line_bucket_type := mln_engine.Bucket_Type(Line_Bucket) {
	upload = line_bucket_upload,
	height_range = proc(self: ^Line_Bucket) -> Maybe(mln_style.Range(f32)) {
		if heights, ok := self.heights.?; ok {
			return heights.range
		}
		return nil
	},
	clone = proc(self: ^Line_Bucket) -> Line_Bucket {return line_bucket_clone(self)},
	destroy = line_bucket_destroy,
	write = line_bucket_write,
	read = line_bucket_read,
}

@(private)
line_bucket_upload :: proc(self: ^Line_Bucket, up: ^mln_engine.Upload) {
	heights, raised := self.heights.?
	fixed :=
		raised &&
		mln_engine.upload_caps(up) != nil &&
		(heights.mode != .Ground || self.subdivision_granularity.terrain <= 1)
	switch &mesh in self.mesh {
	case Line_Mesh_Map:
		if fixed {
			mln_engine.upload_derive(up, &mesh.positions, proc(points: []Line_Position) -> [dynamic]f32 {
				meters := make([dynamic]f32, len(points))
				for point, i in points {
					meters[i] = point.z
				}
				return meters
			})
			mln_engine.geometry_list_discard(&mesh.positions)
		}
		mln_engine.upload_list(up, &mesh.vertices)
	case Line_Mesh_Viewport:
		if fixed {
			mln_engine.upload_derive(up, &mesh.corners, proc(corners: []Viewport_Corner) -> [dynamic]Viewport_Heights {
				return viewport_heights(corners, nil)
			})
			mln_engine.geometry_list_discard(&mesh.corners)
		}
		mln_engine.upload_list(up, &mesh.vertices)
	}
	if path, ok := &self.path.?; ok {
		mln_engine.upload_list(up, path)
	}
	if mln_engine.geometry_list_len(&self.progress) != 0 {
		mln_engine.upload_list(up, &self.progress)
	}
	mln_engine.upload_indexes(up, &self.triangles)
	if !mln_engine.geometry_list_is_empty(&self.features) {
		mln_engine.upload_list(up, &self.features)
	}
	mln_engine.upload_rows(up, &self.paint_property_binders, &line_binders_type)
}
