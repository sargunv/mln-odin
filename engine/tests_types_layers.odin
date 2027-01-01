#+test
package mln_engine

// The tests' own layer types: render halves of the specification's layer types,
// whose style halves are `mln_style`'s, so that the tests' styles parse as they
// are. Each draws one color: a geometry layer a quad at each of its features'
// points, a raster or raster-dem layer and a background each tile's square. A
// symbol layer asks for the glyphs of its text and its icons, as the built-in
// type does, and doesn't place. They meet terrain, blend, turn with the map and
// read feature state as the built-in types do as far as the engine's tests need,
// and no further: what the built-in types draw is their own tests'.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Adds the tests' layer types. The error lives in temp memory.
@(private)
register_layer_types :: proc(builder: ^Registry_Builder) -> (err: mln_style.Register_Error) {
	registry_builder_add_layer_type(builder, &test_fill_features_type) or_return
	registry_builder_add_layer_type(builder, &test_line_features_type) or_return
	registry_builder_add_layer_type(builder, &test_circle_features_type) or_return
	registry_builder_add_layer_type(builder, &test_heatmap_features_type) or_return
	registry_builder_add_layer_type(builder, &test_fill_extrusion_features_type) or_return
	registry_builder_add_layer_type(builder, &test_symbol_features_type) or_return
	registry_builder_add_layer_type(builder, &test_raster_type) or_return
	registry_builder_add_layer_type(builder, &test_hillshade_dem_type) or_return
	registry_builder_add_layer_type(builder, &test_color_relief_dem_type) or_return
	return registry_builder_add_layer_type(builder, &test_background_type)
}

// The test program's color, premultiplied.
// derive(UniformBlock)
Test_Props_UBO :: struct #align (16) {
	color: [4]f32,
}

@(private = "file", rodata)
test_wgsl := mln_gfx.Wgsl_Source {
	vertex   = `
@vertex
fn main(in: VertexInput) -> @builtin(position) vec4<f32> {
    return projectTileFor3D(vec2<f32>(f32(in.pos.x), f32(in.pos.y)), 0.0, projectionVector[globalIndex.value]);
}
`,
	fragment = `
@fragment
fn main() -> @location(0) vec4<f32> {
    return props.color;
}
`,
	prelude  = nil,
}

// The storage of `TEST`.
// The tests' layers' program, of WebGPU alone: a mesh of tile positions in
// one color.
@(private = "file")
test_program := mln_gfx.Program {
	name                = "TestShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&test_props_ubo_block, "props", 0, .Fragment),
	},
	paint_params        = nil,
	projection          = .Per_Draw,
	clip_layer_depth    = false,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	properties          = {},
	defines             = {},
	sources             = mln_gfx.sources_wgsl(mln_gfx.SOURCES_NONE, &test_wgsl),
}

// Pushes a draw of `mesh` for each of `tiles` whose value is a mesh, and
// the layer's color.
@(private = "file")
push_draws :: proc(cx: ^Render_Layer_Prepare_Cx($S, Objects_Mesh), ids: []Overscaled_Tile_ID, out: ^Draws) {
	for tile_id in ids {
		entry := tile_map_entry(cx.tiles, tile_id) or_continue
		mesh := (&entry.value.?) or_continue
		projection := tile_projection(overscaled_tile_id_to_unwrapped(tile_id), cx.frame, TILE_TRANSFORM_NONE)
		draw := DRAW_DEFAULT
		draw.order = objects_mesh_seq(mesh)
		draw.depth = Depth_Layer {
			sub_layer = .L0,
			mask      = .Read_Only,
		}
		ubo := projection_data_ubo(&projection)
		group_push_at(&out.main, mesh, tile_id, &ubo, draw)
	}
	props := Test_Props_UBO {
		color = {0.0, 0.0, 1.0, 1.0},
	}
	group_block(&out.main, &test_props_ubo_block, &props)
}

// The square of a tile, of the test program in `projection_variant`. Free it
// with `objects_mesh_destroy`.
@(private = "file")
square :: proc(res: ^Resources, projection_variant: mln_gfx.Projection_Variant) -> Objects_Mesh {
	shader := resources_shader_key(res, &test_program, Uniforms{}, projection_variant)
	return square_of(res, shader)
}

// The square of a tile, of `shader`, a variant of the test program. Takes
// ownership of `shader`; free the mesh with `objects_mesh_destroy`.
@(private = "file")
square_of :: proc(res: ^Resources, shader: mln_gfx.Shader_Key) -> Objects_Mesh {
	corners := render_static_data_tile_vertices(context.temp_allocator)
	vertices := make([dynamic]Test_Vertex, 0, len(corners), context.temp_allocator)
	for pos in corners {
		append(&vertices, Test_Vertex{pos})
	}
	buffer := resources_vertices(res, vertices[:])
	defer vertex_buffer_destroy(&buffer)
	indexes := resources_indexes(res, render_static_data_quad_triangle_indices(context.temp_allocator)[:])
	return resources_mesh(
		res,
		Mesh_Desc {
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = slice.clone_to_dynamic(
				[]Vertex_Binding{vertex_binding_of(Test_Vertex, &buffer, test_vertex_attributes[:])},
			),
			vertex_count = len(vertices),
			instances = nil,
			indexes = indexes,
			ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(6)}),
			textures = {},
		},
	)
}

// A geometry layer type whose render half the tests give: how its layers
// meet terrain and turn with the map, and the binders of its data-driven
// paint values, which feature state rewrites. A nil proc, a zero constant:
// the default. `S` is the layer type's marker and `B` its binders; the group
// `test_geometry_vtable` finds the table by the marker.
@(private)
Test_Geometry_VTable :: struct($S, $B: typeid) {
	// The table of the binders `B`. Borrowed: it lives as long as the process.
	binders_type:      ^Paint_Binders_Type(B, intrinsics.type_field_type(Evaluated_Layer(S), "paint")),
	TERRAIN:           On_Terrain,
	VOLUME:            bool,
	DRAWS_HEIGHTS:     bool,
	// The pattern that `layer` draws with, an image its layout waits for: a copy
	// from `allocator`. nil: none.
	pattern:           proc(layer: ^Evaluated_Layer(S), allocator: runtime.Allocator) -> Maybe(string),
	// Whether the layer draws by the map's bearing with `paint`. nil: false.
	drapes_by_bearing: proc(paint: ^intrinsics.type_field_type(Evaluated_Layer(S), "paint")) -> bool,
	// Whether the layer draws a drape by the map's zoom beyond its evaluated
	// paint properties. nil: true.
	drapes_by_zoom:    proc(
		transitioning: ^intrinsics.type_field_type(Layer_Values(S), "transitioning"),
		paint: ^intrinsics.type_field_type(Evaluated_Layer(S), "paint"),
	) -> bool,
	// How the layer composites onto the frame with `paint`, as a layer of
	// a layer opacity or blend does: nil where it draws onto the frame.
	composite:         proc(paint: ^intrinsics.type_field_type(Evaluated_Layer(S), "paint")) -> Maybe(Composite),
	// Whether a layout of `group` may ask for glyphs or images. nil: whether a
	// layer of it has a `pattern`.
	needs_resources:   proc(group: []^Evaluated_Layer(S)) -> bool,
	// Whether the layer type places items across tiles.
	PLACES:            bool,
	// Asks for what `feature`, which the layout selects, draws with but
	// the group's pattern. nil: nothing.
	need:              proc(cx: ^Layout_Cx(S), feature: ^mln_style.Geometry_Tile_Feature),
}

// The pattern that `layer` draws with, an image its layout waits for. Returns
// memory from `allocator`.
@(private = "file")
test_geometry_pattern :: proc(layer: ^Evaluated_Layer($S), allocator := context.allocator) -> Maybe(string) {
	pattern := test_geometry_vtable(S).pattern
	return pattern(layer, allocator) if pattern != nil else nil
}

// Whether the layer draws by the map's bearing with `paint`.
@(private = "file")
test_geometry_drapes_by_bearing :: proc(
	$S: typeid,
	paint: ^$P,
) -> bool where P ==
	intrinsics.type_field_type(Evaluated_Layer(S), "paint") {
	drapes_by_bearing := test_geometry_vtable(S).drapes_by_bearing
	return drapes_by_bearing(paint) if drapes_by_bearing != nil else false
}

// Whether the layer draws a drape by the map's zoom beyond its evaluated
// paint properties.
@(private = "file")
test_geometry_drapes_by_zoom :: proc(
	$S: typeid,
	transitioning: ^$T,
	paint: ^$P,
) -> bool where T ==
	intrinsics.type_field_type(Layer_Values(S), "transitioning"),
	P ==
	intrinsics.type_field_type(Evaluated_Layer(S), "paint") {
	drapes_by_zoom := test_geometry_vtable(S).drapes_by_zoom
	return drapes_by_zoom(transitioning, paint) if drapes_by_zoom != nil else true
}

// How the layer composites onto the frame with `paint`, as a layer of
// a layer opacity or blend does: nil where it draws onto the frame.
@(private = "file")
test_geometry_composite :: proc(
	$S: typeid,
	paint: ^$P,
) -> Maybe(Composite) where P ==
	intrinsics.type_field_type(Evaluated_Layer(S), "paint") {
	composite := test_geometry_vtable(S).composite
	return composite(paint) if composite != nil else nil
}

// Whether a layout of `group` may ask for glyphs or images.
@(private = "file")
test_geometry_needs_resources :: proc(group: []^Evaluated_Layer($S)) -> bool {
	needs_resources := test_geometry_vtable(S).needs_resources
	if needs_resources != nil {
		return needs_resources(group)
	}
	for item in group {
		if test_geometry_pattern(item, context.temp_allocator) != nil {
			return true
		}
	}
	return false
}

// Asks for what `feature`, which the layout selects, draws with but
// the group's pattern.
@(private = "file")
test_geometry_need :: proc(cx: ^Layout_Cx($S), feature: ^mln_style.Geometry_Tile_Feature) {
	if need := test_geometry_vtable(S).need; need != nil {
		need(cx, feature)
	}
}

// The binders of one data-driven paint value of each geometry type, which
// feature state rewrites. The tests' draws don't read them.
//
// derive_gen writes each one's procs and its table, `<NAME>_TYPE`.
// derive(PaintPropertyBinders(mln_style.Fill_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Fill_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	fill_color:                Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
}

// derive(PaintPropertyBinders(mln_style.Line_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Line_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	line_color:                Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
}

// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Circle_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	circle_color:              Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
}

// derive(PaintPropertyBinders(mln_style.Heatmap_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Heatmap_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	heatmap_weight:            Paint_Property_Binder(f32) `attributes:"weight"`,
}

// derive(PaintPropertyBinders(mln_style.Fill_Extrusion_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Fill_Extrusion_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	fill_extrusion_color:      Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
}

// derive(PaintPropertyBinders(mln_style.Symbol_Paint_Properties(.Possibly_Evaluated)))
@(private)
Test_Symbol_Binders :: struct {
	features:                  Row_Features,
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer,
	text_color:                Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
}

@(private = "file")
FILL_TERRAIN :: On_Terrain_Drapes{}

@(private = "file")
fill_pattern :: proc(layer: ^Evaluated_Layer(mln_style.Fill), allocator: runtime.Allocator) -> Maybe(string) {
	pattern := mln_style.evaluated_faded(&layer.paint.fill_pattern).to.image_id
	return strings.clone(pattern, allocator) if pattern != "" else nil
}

@(private = "file")
fill_drapes_by_zoom :: proc(
	transitioning: ^intrinsics.type_field_type(Layer_Values(mln_style.Fill), "transitioning"),
	paint: ^intrinsics.type_field_type(Evaluated_Layer(mln_style.Fill), "paint"),
) -> bool {
	return(
		!mln_style.transitioning_value_is_undefined(&transitioning.fill_pattern) ||
		mln_style.evaluated_uniform(&paint.fill_translate) != {0.0, 0.0} ||
		.Zoom in
			(mln_style.evaluated_dependencies(&paint.fill_color) |
					mln_style.evaluated_dependencies(&paint.fill_outline_color) |
					mln_style.evaluated_dependencies(&paint.fill_opacity)) \
	)
}

@(private = "file")
fill_composite :: proc(
	paint: ^intrinsics.type_field_type(Evaluated_Layer(mln_style.Fill), "paint"),
) -> Maybe(Composite) {
	return composite_of(
		mln_style.evaluated_uniform(&paint.fill_layer_opacity),
		mln_style.evaluated_uniform(&paint.fill_layer_blend),
	)
}

// Not `rodata`: it points at another table.
@(private = "file")
fill_test_geometry := Test_Geometry_VTable(mln_style.Fill, Test_Fill_Binders) {
	binders_type   = &test_fill_binders_type,
	TERRAIN        = FILL_TERRAIN,
	pattern        = fill_pattern,
	drapes_by_zoom = fill_drapes_by_zoom,
	composite      = fill_composite,
}

// impl(TestGeometry, vtable)
@(private)
fill_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Fill_Binders) where S ==
	mln_style.Fill {
	return &fill_test_geometry
}

@(private = "file")
LINE_DRAWS_HEIGHTS :: true

@(private = "file")
LINE_TERRAIN :: On_Terrain_Drapes{}

// A line translated in the viewport turns with the map.
@(private = "file")
line_drapes_by_bearing :: proc(paint: ^intrinsics.type_field_type(Evaluated_Layer(mln_style.Line), "paint")) -> bool {
	return(
		mln_style.evaluated_uniform(&paint.line_translate_anchor) == .Viewport &&
		mln_style.evaluated_uniform(&paint.line_translate) != {0.0, 0.0} \
	)
}

// Not `rodata`: it points at another table.
@(private = "file")
line_test_geometry := Test_Geometry_VTable(mln_style.Line, Test_Line_Binders) {
	binders_type      = &test_line_binders_type,
	DRAWS_HEIGHTS     = LINE_DRAWS_HEIGHTS,
	TERRAIN           = LINE_TERRAIN,
	drapes_by_bearing = line_drapes_by_bearing,
}

// impl(TestGeometry, vtable)
@(private)
line_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Line_Binders) where S ==
	mln_style.Line {
	return &line_test_geometry
}

// Circles stand on the terrain, behind whatever ground is nearer.
@(private = "file")
CIRCLE_TERRAIN :: Render_Layer_Ground_Depth.Occlusion

// Not `rodata`: it points at another table.
@(private = "file")
circle_test_geometry := Test_Geometry_VTable(mln_style.Circle, Test_Circle_Binders) {
	binders_type = &test_circle_binders_type,
	TERRAIN      = CIRCLE_TERRAIN,
}

// impl(TestGeometry, vtable)
@(private)
circle_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Circle_Binders) where S ==
	mln_style.Circle {
	return &circle_test_geometry
}

// Heatmaps stand on the terrain and are fogged as the ground drawn at
// each of their pixels.
@(private = "file")
HEATMAP_TERRAIN :: Render_Layer_Ground_Depth.Fog

// Not `rodata`: it points at another table.
@(private = "file")
heatmap_test_geometry := Test_Geometry_VTable(mln_style.Heatmap, Test_Heatmap_Binders) {
	binders_type = &test_heatmap_binders_type,
	TERRAIN      = HEATMAP_TERRAIN,
}

// impl(TestGeometry, vtable)
@(private)
heatmap_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Heatmap_Binders) where S ==
	mln_style.Heatmap {
	return &heatmap_test_geometry
}

@(private = "file")
FILL_EXTRUSION_VOLUME :: true

// Not `rodata`: it points at another table.
@(private = "file")
fill_extrusion_test_geometry := Test_Geometry_VTable(mln_style.Fill_Extrusion, Test_Fill_Extrusion_Binders) {
	binders_type = &test_fill_extrusion_binders_type,
	VOLUME       = FILL_EXTRUSION_VOLUME,
}

// impl(TestGeometry, vtable)
@(private)
fill_extrusion_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Fill_Extrusion_Binders) where S ==
	mln_style.Fill_Extrusion {
	return &fill_extrusion_test_geometry
}

@(private = "file")
SYMBOL_PLACES :: true

@(private = "file")
symbol_needs_resources :: proc(group: []^Evaluated_Layer(mln_style.Symbol)) -> bool {
	return true
}

// Asks for the glyphs of the feature's text, in the stack of its
// section or of `text-font`, the images of its text's image sections,
// and its icon, as the leader's layout evaluates them.
@(private = "file")
symbol_need :: proc(cx: ^Layout_Cx(mln_style.Symbol), feature: ^mln_style.Geometry_Tile_Feature) {
	parameters := layout_cx_parameters(cx)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	layout := mln_style.symbol_layout_properties_evaluate(&cx.layers[0].style.layout, &parameters)
	defer mln_style.symbol_layout_properties_destroy(&layout)
	context_ := mln_style.Evaluation_Context {
		zoom               = layout_cx_zoom(cx),
		feature            = feature,
		available_images   = cx.parameters.available_images,
		unavailable_images = cx.parameters.unavailable_images,
	}
	text := mln_style.evaluated_evaluate(&layout.text_field, &context_, context.temp_allocator)
	font_stack: Font_Stack = mln_style.evaluated_evaluate(&layout.text_font, &context_, context.temp_allocator)
	for &section in text.sections {
		if image, ok := &section.image.?; ok {
			if !mln_style.expression_image_is_empty(image) {
				layout_cx_need_image(cx, image.image_id, .Icon)
			}
			continue
		}
		names := &font_stack
		if own, ok := &section.font_stack.?; ok {
			names = own
		}
		ids := make([dynamic]Glyph_ID, context.temp_allocator)
		for c in section.text {
			if id, covered := glyph_id_from_char(c); covered {
				append(&ids, id)
			}
		}
		glyph_dependencies_record_pbf_glyphs(cx.parameters.glyph_dependencies, names, 0, ids[:])
	}
	icon := mln_style.evaluated_evaluate(&layout.icon_image, &context_, context.temp_allocator)
	if !mln_style.expression_image_is_empty(&icon) {
		layout_cx_need_image(cx, icon.image_id, .Icon)
	}
}

// Not `rodata`: it points at another table.
@(private = "file")
symbol_test_geometry := Test_Geometry_VTable(mln_style.Symbol, Test_Symbol_Binders) {
	binders_type    = &test_symbol_binders_type,
	needs_resources = symbol_needs_resources,
	PLACES          = SYMBOL_PLACES,
	need            = symbol_need,
}

// impl(TestGeometry, vtable)
@(private)
symbol_test_geometry_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Geometry_VTable(S, Test_Symbol_Binders) where S ==
	mln_style.Symbol {
	return &symbol_test_geometry
}

@(private)
Test_Vertex :: struct {
	pos: [2]i16,
}
#assert(size_of(Test_Vertex) == 4)
#assert(offset_of(Test_Vertex, pos) == 0)
#assert(!intrinsics.type_struct_has_implicit_padding(Test_Vertex))

@(private = "file", rodata)
test_vertex_attributes := [?]Vertex_Attribute {
	{name = "pos", format = .Short2, offset = u32(offset_of(Test_Vertex, pos))},
}

// A tile's quads, one at each point of its features, and their paint
// values. The tests' tiles have fewer points than 16-bit indexes reach.
//
// The procs of the bucket take the table of the binders `B` as `binders_type`,
// as `Layer_Binders(B)` holds none. Free it with `test_bucket_destroy`.
// `test_bucket_write` and `test_bucket_read` are written by hand, since
// derive_gen's can't pass the binders' table.
@(private)
Test_Bucket :: struct($B: typeid) {
	vertices:  Geometry_List(Test_Vertex), // Owned.
	triangles: Geometry_List(u16), // Owned.
	binders:   Layer_Binders(B), // Owned.
	heights:   Maybe(mln_style.Range(f32)),
}

@(private = "file")
test_bucket_upload :: proc(self: ^Test_Bucket($B), up: ^Upload, binders_type: ^Paint_Binders_Type(B, $V)) {
	upload_list(up, &self.vertices)
	upload_indexes(up, &self.triangles)
	upload_binders(up, &self.binders, binders_type)
}

// Returns memory from `allocator`; free it with `test_bucket_destroy`.
@(private = "file", require_results)
test_bucket_clone :: proc(
	self: ^Test_Bucket($B),
	binders_type: ^Paint_Binders_Type(B, $V),
	allocator := context.allocator,
) -> Test_Bucket(B) {
	return {
		vertices = geometry_list_clone(&self.vertices, allocator),
		triangles = geometry_list_clone(&self.triangles, allocator),
		binders = layer_binders_clone(&self.binders, binders_type.clone, allocator),
		heights = self.heights,
	}
}

@(private = "file")
test_bucket_destroy :: proc(self: ^Test_Bucket($B), binders_type: ^Paint_Binders_Type(B, $V)) {
	geometry_list_destroy(&self.vertices)
	geometry_list_destroy(&self.triangles)
	layer_binders_destroy(&self.binders)
	self^ = {}
}

// Writes the fields in order.
@(private = "file")
test_bucket_write :: proc(self: ^Test_Bucket($B), w: ^mln_wire.Writer, binders_type: ^Paint_Binders_Type(B, $V)) {
	geometry_list_write(&self.vertices, w)
	geometry_list_write(&self.triangles, w)
	layer_binders_write(&self.binders, w, binders_type)
	heights, has_heights := self.heights.?
	mln_wire.bool_write(&has_heights, w)
	if has_heights {
		mln_style.range_write(&heights, w)
	}
}

// Reads what `test_bucket_write` wrote, into memory from `context.allocator`.
@(private = "file")
test_bucket_read :: proc(
	r: ^mln_wire.Reader,
	binders_type: ^Paint_Binders_Type($B, $V),
) -> (
	value: Test_Bucket(B),
	ok: bool,
) {
	read: {
		value.vertices = geometry_list_read(type_of(value.vertices), r) or_break read
		value.triangles = geometry_list_read(type_of(value.triangles), r) or_break read
		value.binders = layer_binders_read(r, binders_type) or_break read
		if mln_wire.bool_read(bool, r) or_break read {
			value.heights = mln_style.range_read(mln_style.Range(f32), r) or_break read
		}
		return value, true
	}
	test_bucket_destroy(&value, binders_type)
	return {}, false
}

// The bucket type of the layer type `S` whose binders are `B`: a table to keep
// in a package variable.
@(private = "file")
test_bucket_type :: proc "contextless" ($S, $B: typeid) -> Bucket_Type(Test_Bucket(B)) {
	return {upload = proc(self: ^Test_Bucket(B), up: ^Upload) {
			test_bucket_upload(self, up, test_geometry_vtable(S).binders_type)
		}, height_range = proc(self: ^Test_Bucket(B)) -> Maybe(mln_style.Range(f32)) {
			return self.heights
		}, clone = proc(self: ^Test_Bucket(B)) -> Test_Bucket(B) {
			return test_bucket_clone(self, test_geometry_vtable(S).binders_type)
		}, destroy = proc(self: ^Test_Bucket(B)) {
			test_bucket_destroy(self, test_geometry_vtable(S).binders_type)
		}, write = proc(self: ^Test_Bucket(B), w: ^mln_wire.Writer) {
			test_bucket_write(self, w, test_geometry_vtable(S).binders_type)
		}, read = proc(r: ^mln_wire.Reader) -> (value: Test_Bucket(B), ok: bool) {
			return test_bucket_read(r, test_geometry_vtable(S).binders_type)
		}}
}

// The features of a tile that the group's filter selects.
@(private)
Test_Layout :: struct($S: typeid) {
	features: [dynamic]int, // Owned.
}

@(private = "file")
test_layout_needs_resources :: proc(group: []^Evaluated_Layer($S)) -> bool {
	return test_geometry_needs_resources(group)
}

// The layout's memory is from `context.allocator`; the error lives in temp
// memory.
@(private = "file")
test_layout_make :: proc(cx: ^Layout_Cx($S)) -> (layout: Test_Layout(S), err: mln_style.Error) {
	for item in cx.layers {
		if pattern, ok := test_geometry_pattern(item, context.temp_allocator).?; ok {
			layout_cx_need_image(cx, pattern, .Pattern)
		}
	}
	tile_layer := layout_cx_source_layer(cx) or_return
	defer tile_layer_destroy(&tile_layer)
	selection := layout_cx_select(cx, &tile_layer, layout_cx_filter_context(cx))
	defer selection_destroy(&selection)
	features := make([dynamic]int)
	for i in 0 ..< tile_layer_len(&tile_layer) {
		if !selection_may_select(&selection, i) {
			continue
		}
		feature, feature_err := tile_layer_feature(&tile_layer, i)
		if feature_err != nil {
			delete(features)
			return {}, error_from_tile_error(feature_err)
		}
		defer tile_data_feature_destroy(&feature)
		if selection_selects(&selection, &feature.geometry_tile_feature) {
			test_geometry_need(cx, &feature.geometry_tile_feature)
			append(&features, i)
		}
	}
	return {features = features}, nil
}

// Takes ownership of `self` on every path. The bucket's memory is from
// `context.allocator`; the error lives in temp memory.
@(private = "file")
test_layout_build :: proc(
	self: Test_Layout($S),
	cx: ^Build_Cx(S),
	binders_type: ^Paint_Binders_Type($B, $V),
) -> (
	bucket: Test_Bucket(B),
	ok: bool,
	err: mln_style.Error,
) {
	self := self
	defer test_layout_destroy(&self)
	source_layer := build_cx_source_layer(cx) or_return
	defer tile_layer_destroy(&source_layer)
	built := Test_Bucket(B) {
		vertices  = geometry_list_default(Test_Vertex),
		triangles = geometry_list_default(u16),
		binders   = build_cx_binders(cx, binders_type),
	}
	for i in self.features {
		if tile_err := test_layout_build_feature(&built, cx, &source_layer, i, binders_type); tile_err != nil {
			test_bucket_destroy(&built, binders_type)
			return {}, false, error_from_tile_error(tile_err)
		}
	}
	if geometry_list_is_empty(&built.triangles) {
		test_bucket_destroy(&built, binders_type)
		return {}, false, nil
	}
	return built, true, nil
}

// Adds the quads and the paint values of the feature at `i` of `source_layer`
// to `bucket`. The error lives in temp memory.
@(private = "file")
test_layout_build_feature :: proc(
	bucket: ^Test_Bucket($B),
	cx: ^Build_Cx($S),
	source_layer: ^Tile_Layer,
	i: int,
	binders_type: ^Paint_Binders_Type(B, $V),
) -> Tile_Error {
	feature := tile_layer_feature(source_layer, i) or_return
	defer tile_data_feature_destroy(&feature)
	geometry := tile_data_feature_geometry(&feature) or_return
	if test_geometry_vtable(S).DRAWS_HEIGHTS && geometry.heights != nil {
		range := bucket.heights.? or_else {}
		mln_style.heights_extend_range(geometry.heights, &range)
		bucket.heights = range
	}
	for ring in geometry.rings {
		for p in ring {
			// Each corner is the point doubled, with the corner's right
			// and top sides in the low bits.
			x, y := p.x * 2, p.y * 2
			vertices := geometry_list_values(&bucket.vertices)
			first := u16(len(vertices))
			append(
				vertices,
				Test_Vertex{{x, y}},
				Test_Vertex{{x | 1, y}},
				Test_Vertex{{x | 1, y | 1}},
				Test_Vertex{{x, y | 1}},
			)
			append(
				geometry_list_values(&bucket.triangles),
				first + 0,
				first + 1,
				first + 2,
				first + 0,
				first + 3,
				first + 2,
			)
		}
	}
	build_cx_populate(
		cx,
		&bucket.binders,
		binders_type,
		i,
		&feature.geometry_tile_feature,
		geometry_list_len(&bucket.vertices),
		nil,
		nil,
	)
	build_cx_index(cx, i, geometry)
	return nil
}

@(private = "file")
test_layout_destroy :: proc(self: ^Test_Layout($S)) {
	delete(self.features)
	self^ = {}
}

// The layout type of the layer type `S`: a table to keep in a package variable.
// `bucket_type` and `style` are borrowed: they live as long as the process.
@(private = "file")
test_layout_type :: proc "contextless" (
	$S: typeid,
	bucket_type: ^Bucket_Type(Test_Bucket($B)),
	style: ^mln_style.Style_Layer_Type_Type(S),
) -> Layout_Type(Test_Layout(S), S, Test_Bucket(B)) {
	return {bucket_type = bucket_type, style = style, needs_resources = proc(group: []^Evaluated_Layer(S)) -> bool {
			return test_layout_needs_resources(group)
		}, new = proc(cx: ^Layout_Cx(S)) -> (layout: Test_Layout(S), err: mln_style.Error) {
			return test_layout_make(cx)
		}, build = proc(
			self: Test_Layout(S),
			cx: ^Build_Cx(S),
		) -> (
			bucket: Test_Bucket(B),
			ok: bool,
			err: mln_style.Error,
		) {
			return test_layout_build(self, cx, test_geometry_vtable(S).binders_type)
		}, destroy = proc(self: ^Test_Layout(S)) {test_layout_destroy(self)}}
}

// The ids of `tiles`, in temp memory.
@(private = "file")
frame_tile_ids :: proc(tiles: []Frame_Tile($I)) -> []Overscaled_Tile_ID {
	ids := make([dynamic]Overscaled_Tile_ID, 0, len(tiles), context.temp_allocator)
	for tile in tiles {
		append(&ids, frame_tile_id(tile))
	}
	return ids[:]
}

// The tests' render half of the geometry layer type `S`.
@(private)
Test_Features :: struct($S: typeid) {}

@(private = "file")
test_features_make :: proc(values: ^Layer_Values($S)) -> Test_Features(S) {
	return {}
}

@(private = "file")
test_features_evaluate :: proc(self: ^Test_Features($S), cx: Evaluate_Cx(S)) -> Evaluation {
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.drapes_by_bearing = test_geometry_drapes_by_bearing(S, &cx.evaluated.paint)
	evaluation.drapes_by_zoom = test_geometry_drapes_by_zoom(S, &cx.values.transitioning, &cx.evaluated.paint)
	return evaluation
}

// Takes ownership of `previous`.
@(private = "file")
test_features_tile :: proc(
	self: ^Test_Features($S),
	cx: ^Tile_Cx(S),
	tile: Frame_Tile($I),
	data: Layer_Bucket(S, Test_Bucket($B)),
	previous: Maybe(Objects_Mesh),
) -> Maybe(Objects_Mesh) {
	previous := previous
	defer if mesh, ok := &previous.?; ok {
		objects_mesh_destroy(mesh)
	}
	bucket := data.bucket
	geometry := &data.contents.bucket_geometry
	vertices, has_vertices := bucket_vertices(geometry, &bucket.vertices)
	if !has_vertices {
		return nil
	}
	defer vertex_buffer_destroy(&vertices)
	indexes, has_indexes := bucket_indexes(geometry, &bucket.triangles)
	if !has_indexes {
		return nil
	}
	shader := resources_shader_key(&cx.res, &test_program, Uniforms{}, cx.base.projection_variant)
	return resources_mesh(
		&cx.res,
		Mesh_Desc {
			shader = shader,
			color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
			cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
			mode = mln_gfx.DRAW_MODE_TRIANGLES,
			vertices = slice.clone_to_dynamic(
				[]Vertex_Binding{vertex_binding_of(Test_Vertex, &vertices, test_vertex_attributes[:])},
			),
			vertex_count = geometry_list_len(&bucket.vertices),
			instances = nil,
			indexes = indexes,
			ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(geometry_list_len(&bucket.triangles))}),
			textures = {},
		},
	)
}

@(private = "file")
test_features_prepare :: proc(
	self: ^Test_Features($S),
	cx: ^Render_Layer_Prepare_Cx(S, Objects_Mesh),
	tiles: []Frame_Tile($I),
	out: ^Draws,
) {
	for tile in tiles {
		if entry, found := tile_map_entry(cx.tiles, frame_tile_id(tile)); found {
			tile_entry_take_changes(&entry)
		}
	}
	push_draws(cx, frame_tile_ids(tiles), out)
	group_composite(&out.main, test_geometry_composite(S, &cx.values.evaluated.paint))
}

// The render half of the geometry layer type `S`: a table to keep in a package
// variable. `layout` and `style` are borrowed: they live as long as the
// process.
@(private = "file")
test_features_type :: proc "contextless" (
	$S: typeid,
	layout: ^Layout_Type(Test_Layout(S), S, Test_Bucket($B)),
	style: ^mln_style.Style_Layer_Type_Type(S),
) -> Layer_Type(Test_Features(S), S, Features(Test_Layout(S), S, Test_Bucket(B)), Objects_Mesh) {
	return {
		style = style,
		layout = layout,
		TERRAIN = test_geometry_vtable(S).TERRAIN,
		VOLUME = test_geometry_vtable(S).VOLUME,
		DRAWS_HEIGHTS = test_geometry_vtable(S).DRAWS_HEIGHTS,
		PLACES = test_geometry_vtable(S).PLACES,
		new = proc(values: ^Layer_Values(S), allocator: runtime.Allocator) -> Test_Features(S) {
			return test_features_make(values)
		},
		evaluate = proc(self: ^Test_Features(S), cx: Evaluate_Cx(S)) -> Evaluation {
			return test_features_evaluate(self, cx)
		},
		tile = proc(
			self: ^Test_Features(S),
			cx: ^Tile_Cx(S),
			tile: Frame_Tile(Features(Test_Layout(S), S, Test_Bucket(B))),
			data: Layer_Bucket(S, Test_Bucket(B)),
			previous: Maybe(Objects_Mesh),
		) -> Maybe(Objects_Mesh) {
			return test_features_tile(self, cx, tile, data, previous)
		},
		prepare = proc(
			self: ^Test_Features(S),
			cx: ^Render_Layer_Prepare_Cx(S, Objects_Mesh),
			tiles: []Frame_Tile(Features(Test_Layout(S), S, Test_Bucket(B))),
			out: ^Draws,
		) {
			test_features_prepare(self, cx, tiles, out)
		},
		destroy_tile = proc(tile: ^Objects_Mesh) {objects_mesh_destroy(tile)},
	}
}

@(private = "file")
test_fill_bucket_type := test_bucket_type(mln_style.Fill, Test_Fill_Binders)

@(private)
test_fill_layout_type := test_layout_type(mln_style.Fill, &test_fill_bucket_type, &mln_style.fill_style_layer_type)

@(private)
test_fill_features_type := test_features_type(mln_style.Fill, &test_fill_layout_type, &mln_style.fill_style_layer_type)

@(private)
test_line_bucket_type := test_bucket_type(mln_style.Line, Test_Line_Binders)

@(private)
test_line_layout_type := test_layout_type(mln_style.Line, &test_line_bucket_type, &mln_style.line_style_layer_type)

@(private)
test_line_features_type := test_features_type(mln_style.Line, &test_line_layout_type, &mln_style.line_style_layer_type)

@(private = "file")
test_circle_bucket_type := test_bucket_type(mln_style.Circle, Test_Circle_Binders)

@(private = "file")
test_circle_layout_type := test_layout_type(
	mln_style.Circle,
	&test_circle_bucket_type,
	&mln_style.circle_style_layer_type,
)

@(private)
test_circle_features_type := test_features_type(
	mln_style.Circle,
	&test_circle_layout_type,
	&mln_style.circle_style_layer_type,
)

@(private = "file")
test_heatmap_bucket_type := test_bucket_type(mln_style.Heatmap, Test_Heatmap_Binders)

@(private = "file")
test_heatmap_layout_type := test_layout_type(
	mln_style.Heatmap,
	&test_heatmap_bucket_type,
	&mln_style.heatmap_style_layer_type,
)

@(private)
test_heatmap_features_type := test_features_type(
	mln_style.Heatmap,
	&test_heatmap_layout_type,
	&mln_style.heatmap_style_layer_type,
)

@(private = "file")
test_fill_extrusion_bucket_type := test_bucket_type(mln_style.Fill_Extrusion, Test_Fill_Extrusion_Binders)

@(private = "file")
test_fill_extrusion_layout_type := test_layout_type(
	mln_style.Fill_Extrusion,
	&test_fill_extrusion_bucket_type,
	&mln_style.fill_extrusion_style_layer_type,
)

@(private)
test_fill_extrusion_features_type := test_features_type(
	mln_style.Fill_Extrusion,
	&test_fill_extrusion_layout_type,
	&mln_style.fill_extrusion_style_layer_type,
)

@(private = "file")
test_symbol_bucket_type := test_bucket_type(mln_style.Symbol, Test_Symbol_Binders)

@(private = "file")
test_symbol_layout_type := test_layout_type(
	mln_style.Symbol,
	&test_symbol_bucket_type,
	&mln_style.symbol_style_layer_type,
)

@(private)
test_symbol_features_type := test_features_type(
	mln_style.Symbol,
	&test_symbol_layout_type,
	&mln_style.symbol_style_layer_type,
)

// The tests' render half of the raster layer type.
@(private)
Test_Raster :: struct {}

@(private = "file")
TEST_RASTER_TERRAIN :: On_Terrain_Drapes{}

@(private = "file")
test_raster_make :: proc(values: ^Layer_Values(mln_style.Raster), allocator: runtime.Allocator) -> Test_Raster {
	return {}
}

// The style's `raster-fade-duration`, as the raster layer type fades.
@(private = "file")
test_raster_tile_fade :: proc(values: ^Evaluated_Layer(mln_style.Raster)) -> time.Duration {
	duration := mln_style.evaluated_uniform(&values.paint.raster_fade_duration)
	fade, ok := support.duration_try_from_secs_f64(f64(support.max_num(duration, 0.0)) / 1000.0)
	fmt.assertf(ok, "a fade that is a duration")
	return fade
}

@(private = "file")
test_raster_evaluate :: proc(self: ^Test_Raster, cx: Evaluate_Cx(mln_style.Raster)) -> Evaluation {
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.drapes_by_zoom = false
	return evaluation
}

// Takes ownership of `previous`.
@(private = "file")
test_raster_tile :: proc(
	self: ^Test_Raster,
	cx: ^Tile_Cx(mln_style.Raster),
	tile: Frame_Tile(Raster_Tiles),
	data: intrinsics.type_field_type(Raster_Tiles, "data"),
	previous: Maybe(Objects_Mesh),
) -> Maybe(Objects_Mesh) {
	previous := previous
	defer if mesh, ok := &previous.?; ok {
		objects_mesh_destroy(mesh)
	}
	return square(&cx.res, cx.base.projection_variant)
}

@(private = "file")
test_raster_prepare :: proc(
	self: ^Test_Raster,
	cx: ^Render_Layer_Prepare_Cx(mln_style.Raster, Objects_Mesh),
	tiles: []Frame_Tile(Raster_Tiles),
	out: ^Draws,
) {
	push_draws(cx, frame_tile_ids(tiles), out)
}

@(private)
test_raster_type := Layer_Type(Test_Raster, mln_style.Raster, Raster_Tiles, Objects_Mesh) {
	style = &mln_style.raster_style_layer_type,
	TERRAIN = TEST_RASTER_TERRAIN,
	new = test_raster_make,
	tile_fade = test_raster_tile_fade,
	evaluate = test_raster_evaluate,
	tile = test_raster_tile,
	prepare = test_raster_prepare,
	destroy_tile = proc(tile: ^Objects_Mesh) {objects_mesh_destroy(tile)},
}

// A raster-dem layer type whose render half the tests give; the group
// `test_dem_style_vtable` finds the table by the layer type's marker `S`.
@(private)
Test_Dem_Style_VTable :: struct($S: typeid) {
	// Whether the terrain's surface shades the layer's drapes by the map's
	// bearing with `layer`'s values. nil: false.
	lit_by_bearing: proc(layer: ^Evaluated_Layer(S)) -> bool,
}

// Whether the terrain's surface shades the layer's drapes by the map's
// bearing with `layer`'s values.
@(private = "file")
test_dem_style_lit_by_bearing :: proc(layer: ^Evaluated_Layer($S)) -> bool {
	lit_by_bearing := test_dem_style_vtable(S).lit_by_bearing
	return lit_by_bearing(layer) if lit_by_bearing != nil else false
}

@(private = "file")
hillshade_lit_by_bearing :: proc(layer: ^Evaluated_Layer(mln_style.Hillshade)) -> bool {
	return mln_style.evaluated_uniform(&layer.paint.hillshade_illumination_anchor) == .Viewport
}

// A hillshade lit from the viewport.
@(private = "file", rodata)
hillshade_test_dem_style := Test_Dem_Style_VTable(mln_style.Hillshade) {
	lit_by_bearing = hillshade_lit_by_bearing,
}

// impl(TestDemStyle, vtable)
@(private)
hillshade_test_dem_style_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Dem_Style_VTable(S) where S ==
	mln_style.Hillshade {
	return &hillshade_test_dem_style
}

@(private = "file", rodata)
color_relief_test_dem_style := Test_Dem_Style_VTable(mln_style.Color_Relief){}

// impl(TestDemStyle, vtable)
@(private)
color_relief_test_dem_style_vtable :: proc "contextless" (
	$S: typeid,
) -> ^Test_Dem_Style_VTable(S) where S ==
	mln_style.Color_Relief {
	return &color_relief_test_dem_style
}

@(private = "file")
Test_Surface_Shading :: struct {
	surface_shading: Surface_Shading,
}

@(private = "file", rodata)
test_surface_shading_vtable := Surface_Shading_VTable {
	program = test_surface_shading_program,
}

@(private = "file")
test_surface_shading_program :: proc(surface: ^Surface_Shading) -> ^mln_gfx.Program {
	return &programs_terrain
}

// The tests' render half of the raster-dem layer type `S`: a layer lit
// by the bearing has the terrain's surface shade its drapes with a light
// of the frame's bearing.
@(private)
Test_Dem :: struct($S: typeid) {
	surface_shading: Test_Surface_Shading,
}

@(private = "file")
TEST_DEM_TERRAIN :: proc "contextless" ($S: typeid) -> On_Terrain {
	return On_Terrain_Drapes{}
}

@(private = "file")
test_dem_make :: proc(values: ^Layer_Values($S)) -> Test_Dem(S) {
	return {surface_shading = {surface_shading = {vtable = &test_surface_shading_vtable}}}
}

// The surface shading that the layer adds, or nil. Borrows `self`.
@(private = "file")
test_dem_surface_shading :: proc(
	self: ^Test_Dem($S),
	values: ^Layer_Values(S),
	frame: ^Layer_Frame,
) -> ^Surface_Shading {
	return &self.surface_shading.surface_shading if test_dem_style_lit_by_bearing(values.evaluated) else nil
}

@(private = "file")
test_dem_evaluate :: proc(self: ^Test_Dem($S), cx: Evaluate_Cx(S)) -> Evaluation {
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.drapes_by_bearing = test_dem_style_lit_by_bearing(cx.evaluated)
	evaluation.drapes_by_zoom = false
	return evaluation
}

// Takes ownership of `previous`.
@(private = "file")
test_dem_tile :: proc(
	self: ^Test_Dem($S),
	cx: ^Tile_Cx(S),
	tile: Frame_Tile(Dem_Tiles),
	dem: intrinsics.type_field_type(Dem_Tiles, "data"),
	previous: Maybe(Objects_Mesh),
) -> Maybe(Objects_Mesh) {
	previous := previous
	defer if mesh, ok := &previous.?; ok {
		objects_mesh_destroy(mesh)
	}
	if !dem_contents_has_data(dem) {
		return nil
	}
	return square(&cx.res, cx.base.projection_variant)
}

@(private = "file")
test_dem_prepare :: proc(
	self: ^Test_Dem($S),
	cx: ^Render_Layer_Prepare_Cx(S, Objects_Mesh),
	tiles: []Frame_Tile(Dem_Tiles),
	out: ^Draws,
) {
	push_draws(cx, frame_tile_ids(tiles), out)
}

// The render half of the raster-dem layer type `S`: a table to keep in a
// package variable. `style` is borrowed: it lives as long as the process.
@(private = "file")
test_dem_type :: proc "contextless" (
	$S: typeid,
	style: ^mln_style.Style_Layer_Type_Type(S),
) -> Layer_Type(Test_Dem(S), S, Dem_Tiles, Objects_Mesh) {
	return {
		style = style,
		TERRAIN = TEST_DEM_TERRAIN(S),
		new = proc(values: ^Layer_Values(S), allocator: runtime.Allocator) -> Test_Dem(S) {
			return test_dem_make(values)
		},
		surface_shading = proc(self: ^Test_Dem(S), values: ^Layer_Values(S), frame: ^Layer_Frame) -> ^Surface_Shading {
			return test_dem_surface_shading(self, values, frame)
		},
		evaluate = proc(self: ^Test_Dem(S), cx: Evaluate_Cx(S)) -> Evaluation {
			return test_dem_evaluate(self, cx)
		},
		tile = proc(
			self: ^Test_Dem(S),
			cx: ^Tile_Cx(S),
			tile: Frame_Tile(Dem_Tiles),
			dem: intrinsics.type_field_type(Dem_Tiles, "data"),
			previous: Maybe(Objects_Mesh),
		) -> Maybe(Objects_Mesh) {
			return test_dem_tile(self, cx, tile, dem, previous)
		},
		prepare = proc(
			self: ^Test_Dem(S),
			cx: ^Render_Layer_Prepare_Cx(S, Objects_Mesh),
			tiles: []Frame_Tile(Dem_Tiles),
			out: ^Draws,
		) {
			test_dem_prepare(self, cx, tiles, out)
		},
		destroy_tile = proc(tile: ^Objects_Mesh) {objects_mesh_destroy(tile)},
	}
}

@(private)
test_hillshade_dem_type := test_dem_type(mln_style.Hillshade, &mln_style.hillshade_style_layer_type)

@(private)
test_color_relief_dem_type := test_dem_type(mln_style.Color_Relief, &mln_style.color_relief_style_layer_type)

// The variant of the test program that a background layer of `base` draws
// with in `projection`: one of its own, named by a define of its id, so
// that a test tells the shaders of its layers apart.
@(private = "file")
background_shader :: proc(
	res: ^Resources,
	base: ^Render_Layer_Base,
	projection: mln_gfx.Projection_Variant,
) -> mln_gfx.Shader_Key {
	id := mln_style.erased_layer_style_base(base.style).id
	key, err := mln_gfx.shader_key_with_named_define(
		resources_shader_key(res, &test_program, Uniforms{}, projection),
		fmt.tprintf("LAYER_%s", id),
		"",
	)
	fmt.assertf(err == nil, "a layer id that names a define")
	return key
}

// The tests' render half of the background layer type: the tiles that
// cover the view.
@(private)
Test_Background :: struct {}

@(private = "file")
TEST_BACKGROUND_TERRAIN :: On_Terrain_Drapes{}

@(private = "file")
TEST_BACKGROUND_PICKS_TILES :: true

@(private = "file")
test_background_crossfades :: proc(values: ^Layer_Values(mln_style.Background)) -> bool {
	pattern := &values.transitioning.background_pattern
	return(
		!mln_style.transitioning_value_is_undefined(pattern) ||
		mln_style.transitioning_value_has_transition(pattern) \
	)
}

@(private = "file")
test_background_make :: proc(
	values: ^Layer_Values(mln_style.Background),
	allocator: runtime.Allocator,
) -> Test_Background {
	return {}
}

@(private = "file")
test_background_evaluate :: proc(self: ^Test_Background, cx: Evaluate_Cx(mln_style.Background)) -> Evaluation {
	if mln_style.evaluated_uniform(&cx.evaluated.paint.background_opacity) == 0.0 {
		return EVALUATION_NONE
	}
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.drapes_by_zoom = !mln_style.transitioning_value_is_undefined(
		&cx.values.transitioning.background_pattern,
	)
	return evaluation
}

@(private = "file")
test_background_update :: proc(
	self: ^Test_Background,
	cx: ^Render_Layer_Update_Cx(mln_style.Background),
	tiles: []Frame_Tile(No_Tiles),
) {
	view, update_parameters := cx.parameters.view, cx.parameters.update_parameters
	zoom := view_integer_zoom(view)
	picked := tile_store_tile_cover(
		&Tile_Cover_Parameters {
			view = view,
			zoom_tolerance = update_parameters.tile_lod_zoom_tolerance,
			requested_zoom = nil,
			round_zoom = false,
			max_content_elevation = 0.0,
			content_overflows = false,
		},
		zoom,
		mln_style.Range(u8){min = 0, max = zoom},
		nil,
	)
	defer delete(picked, context.allocator)
	render_layer_update_cx_pick_tiles(cx, picked)
}

@(private = "file")
test_background_shaders :: proc(self: ^Test_Background, cx: ^Shaders_Cx(mln_style.Background)) {
	key := background_shader(&cx.res, cx.base, cx.projection)
	shaders_cx_add(cx, key)
}

@(private = "file")
test_background_prepare :: proc(
	self: ^Test_Background,
	cx: ^Render_Layer_Prepare_Cx(mln_style.Background, Objects_Mesh),
	tiles: []Frame_Tile(No_Tiles),
	out: ^Draws,
) {
	picked := slice.clone(cx.picked, context.temp_allocator)
	for tile_id in picked {
		entry := tile_map_entry(cx.tiles, tile_id) or_continue
		if entry.value^ == nil {
			shader := background_shader(&cx.res, cx.base, cx.base.projection_variant)
			entry.value^ = square_of(&cx.res, shader)
		}
	}
	push_draws(cx, picked, out)
	// Below full opacity, it composites, as a layer of a layer opacity does.
	opacity := mln_style.evaluated_uniform(&cx.values.evaluated.paint.background_opacity)
	group_composite(&out.main, composite_of(opacity, .Normal))
}

@(private)
test_background_type := Layer_Type(Test_Background, mln_style.Background, No_Tiles, Objects_Mesh) {
	style = &mln_style.background_style_layer_type,
	TERRAIN = TEST_BACKGROUND_TERRAIN,
	PICKS_TILES = TEST_BACKGROUND_PICKS_TILES,
	crossfades = test_background_crossfades,
	new = test_background_make,
	evaluate = test_background_evaluate,
	update = test_background_update,
	shaders = test_background_shaders,
	prepare = test_background_prepare,
	destroy_tile = proc(tile: ^Objects_Mesh) {objects_mesh_destroy(tile)},
}
