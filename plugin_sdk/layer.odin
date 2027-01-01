package mln_plugin_sdk

import "mln:support"

// Host handle for one-time plugin initialization

// Borrowed host handle passed to `Layer_Plugin_Type.init` when a plugin is
// registered, allowing one-time creation of shared resources such as shader
// `Program`s. Never stored: valid until the `init` call returns.
Host :: struct {
	using vtable: ^Host_VTable,
}

// Registers a multi-backend shader program with the host.
host_create_program :: proc(host: ^Host, desc: ^Program_Desc) -> (program: ^Program, err: Error) {
	return host->create_program(desc)
}

// Schema descriptors

// Whether a custom property belongs to paint or layout.
Property_Scope :: enum {
	Paint,
	Layout,
}

// A stage of a layer that reads the file a resource property names.
Resource_Use_Flag :: enum {
	// Drawing reads the file. A tile lays out without waiting for it:
	// `tile_build_cx_eval_draw_resource` adds it to the tile, and
	// `tile_resource` / `tile_cx_resource` reads it once it has loaded.
	Draw,
	// The tile's layout reads the file, so the tile waits for it before
	// running `Layer_Plugin_Type.build_tile_geometry`.
	// `tile_build_cx_eval_layout_resource` reads its compact layout bytes.
	Layout,
}

// The stages of a layer that read a resource property's file.
Resource_Use :: distinct bit_set[Resource_Use_Flag;u32]

RESOURCE_USE_ALL :: Resource_Use{.Draw, .Layout}

// The set with these bits, unless a bit names no stage.
@(require_results)
resource_use_from_bits :: proc(bits_: u32) -> (use: Resource_Use, ok: bool) {
	return transmute(Resource_Use)bits_, bits_ &~ transmute(u32)RESOURCE_USE_ALL == 0
}

// Typed default value for a custom style property. Borrows everything it
// names (strings, slices, the inner default of a map) for as long as the
// descriptor that holds it lives, usually the program.
Property_Default :: union #no_nil {
	Property_Default_Float,
	bool,
	Color,
	[2]f32,
	Lat_Lng,
	Property_Default_Rotation_Degrees,
	string,
	Property_Default_Enum,
	// The URL of a file the layer loads, which `Layer_Plugin_Type.decode_resource`
	// decodes on a worker. An empty URL names no file.
	Property_Default_Resource,
	// Keyed map from string names to values of a scalar `Property_Default`.
	//
	// The inner default specifies both the value type and the per-entry
	// fallback (for example `&Property_Default(Color(COLOR_NONE))` for
	// optional color overrides, or `&Property_Default(Property_Default_Float(1.0))`
	// for per-part multipliers). Nested maps and `Property_Default_Resource`
	// values are rejected at registration time. Borrowed: valid while the
	// descriptor lives.
	^Property_Default,
}
Property_Default_Float :: distinct f32
Property_Default_Rotation_Degrees :: distinct f32
Property_Default_Enum :: struct {
	variants:      []string, // Borrowed: valid while the descriptor lives.
	default_index: u32,
}
Property_Default_Resource :: struct {
	default_url: string, // Borrowed: valid while the descriptor lives.
	usage:       Resource_Use,
	kind:        u32,
}

// Whether paint properties with this value type transition by default.
@(require_results)
property_default_default_transitions :: proc(d: ^Property_Default) -> bool {
	switch v in d {
	case Property_Default_Float, Color, [2]f32, Lat_Lng, Property_Default_Rotation_Degrees:
		return true
	case bool, string, Property_Default_Enum, Property_Default_Resource:
		return false
	case ^Property_Default:
		return property_default_default_transitions(v)
	}
	return false
}

// Descriptor for one custom paint or layout property.
Property_Desc :: struct {
	name:           string, // Borrowed: valid while the descriptor lives.
	scope:          Property_Scope,
	data_driven:    bool,
	paint_lays_out: bool,
	attribute_name: string, // Borrowed: valid while the descriptor lives.
	default:        Property_Default,
	// Whether this paint property interpolates across style transitions.
	transitions:    bool,
}

// Constant (non-data-driven) paint property.
@(require_results)
property_desc_paint :: proc(name: string, default: Property_Default) -> Property_Desc {
	default := default
	transitions := property_default_default_transitions(&default)
	return {name = name, scope = .Paint, default = default, transitions = transitions}
}

// Data-driven paint property backed by a vertex attribute.
@(require_results)
property_desc_paint_data_driven :: proc(
	name: string,
	attribute_name: string,
	default: Property_Default,
) -> Property_Desc {
	default := default
	transitions := property_default_default_transitions(&default)
	return {
		name = name,
		scope = .Paint,
		data_driven = true,
		attribute_name = attribute_name,
		default = default,
		transitions = transitions,
	}
}

// Resource property: a data-driven layout property whose value is the
// URL of a file the layer loads, for a `Layer_Input.Geometry_Tiles`
// layer, with resource format `kind` = 0.
@(require_results)
property_desc_resource :: proc(name: string, default_url: string, usage: Resource_Use) -> Property_Desc {
	return property_desc_resource_kind(name, default_url, usage, 0)
}

// Resource property with an explicit plugin-defined format `kind` tag
// passed to `Layer_Plugin_Type.decode_resource`.
@(require_results)
property_desc_resource_kind :: proc(
	name: string,
	default_url: string,
	usage: Resource_Use,
	kind: u32,
) -> Property_Desc {
	return {
		name = name,
		scope = .Layout,
		data_driven = true,
		default = Property_Default_Resource{default_url = default_url, usage = usage, kind = kind},
	}
}

// Paint resource property: a non-data-driven paint property whose value is
// the URL of one file the layer draws with, for a layer of any
// `Layer_Input`, with resource format `kind` = 0.
@(require_results)
property_desc_paint_resource :: proc(name: string, default_url: string) -> Property_Desc {
	return property_desc_paint_resource_kind(name, default_url, 0)
}

// Paint resource property with an explicit plugin-defined format `kind`
// tag passed to `Layer_Plugin_Type.decode_resource`.
@(require_results)
property_desc_paint_resource_kind :: proc(name: string, default_url: string, kind: u32) -> Property_Desc {
	return {
		name = name,
		scope = .Paint,
		default = Property_Default_Resource{default_url = default_url, usage = {.Draw}, kind = kind},
	}
}

// Constant (non-data-driven) layout property.
@(require_results)
property_desc_layout :: proc(name: string, default: Property_Default) -> Property_Desc {
	return {name = name, scope = .Layout, default = default}
}

// Feature-dependent (data-driven) layout property.
@(require_results)
property_desc_layout_data_driven :: proc(name: string, default: Property_Default) -> Property_Desc {
	return {name = name, scope = .Layout, data_driven = true, default = default}
}

// Static descriptor for a custom layer type returned by `Layer_Plugin_Type.desc`.
Layer_Desc :: struct {
	name:                      string, // Borrowed: valid while the plugin lives.
	input:                     Layer_Input,
	tile_order:                Tile_Order,
	terrain_mode:              Terrain_Mode,
	is_volume:                 bool,
	properties:                []Property_Desc, // Borrowed: valid while the plugin lives.
	// Whether tile buckets built for this layer report content elevation via
	// `tile_geometry_builder_set_max_elevation` for high-pitch tile cover.
	reports_content_elevation: bool,
	// Whether this layer reads style images during `prepare` and declares
	// per-tile image dependencies via `tile_build_cx_depend_on_image`.
	reads_style_images:        bool,
	// Whether this layer participates in engine collision placement via
	// `tile_geometry_builder_add_collision_item` and `Evaluation.placement`.
	participates_in_placement: bool,
}

// Output of `Layer_Instance_Type.evaluate`.
Evaluation :: struct {
	passes:                 Render_Passes,
	solid_color:            Maybe(Color),
	drapes_by_bearing:      bool,
	drapes_by_zoom:         bool,
	needs_repaint:          bool,
	repaint_after_ns:       Maybe(u64),
	// Whether the layer reads the shapes the frame's placement tested
	// (`frame_collision_shapes`). Placement records them only while a
	// layer the frame draws reads them.
	reads_collision_shapes: bool,
	// How the layer blends with what is drawn below it. Must match the blend you
	// give the main group in `draw_group_set_composite`. The host plans the frame
	// with it before it calls `Layer_Instance_Type.prepare`: a `.Multiply` layer,
	// for example, can't draw into a shared target.
	blend:                  Layer_Blend,
	// Whether the layer casts directional shadows into the frame's shadow map.
	casts_shadow:           bool,
	// Per-frame placement parameters when `Layer_Desc.participates_in_placement`
	// is `true` (`nil` skips placement for this frame).
	placement:              Maybe(Placement_Params),
}

// Outcome of a tile-feature hit test (`Layer_Instance_Type.hit`). An `f64` is a
// hit at that distance.
Hit :: union #no_nil {
	Hit_Miss,
	Hit_In_Place,
	f64,
}
Hit_Miss :: struct {}
Hit_In_Place :: struct {}

// Layer blend & compositing

// Compositing blend mode for a draw group.
Layer_Blend :: enum {
	Normal,
	Multiply,
	Screen,
	Overlay,
	Darken,
	Lighten,
	Color_Dodge,
	Color_Burn,
	Hard_Light,
	Soft_Light,
	Difference,
	Exclusion,
	Hue,
	Saturation,
	Color,
	Luminosity,
	Plus_Lighter,
}

// Compositing configuration for a `Draw_Group`.
Composite :: struct {
	opacity:     f32,
	blend:       Layer_Blend,
	frame_depth: bool,
}

// GPU handles

// Owned GPU vertex buffer handle. Destroy with `vertex_buffer_destroy`.
Vertex_Buffer :: struct {
	using vtable: ^Vertex_Buffer_VTable,
}

// Destroys the buffer. Nil is allowed.
vertex_buffer_destroy :: proc(b: ^Vertex_Buffer) {
	if b != nil {
		b->destroy()
	}
}

// Owned GPU index buffer handle. Destroy with `index_buffer_destroy`.
Index_Buffer :: struct {
	using vtable: ^Index_Buffer_VTable,
}

// Destroys the buffer. Nil is allowed.
index_buffer_destroy :: proc(b: ^Index_Buffer) {
	if b != nil {
		b->destroy()
	}
}

// Owned GPU texture handle.
//
// Clones share one host handle, which is released with the last of them. Render
// thread only. Destroy each clone with `texture_destroy`.
Texture :: struct {
	owner:        ^support.Arc, // the implementation's header
	using vtable: ^Texture_VTable,
}

// Stable, non-zero identifier for comparing texture handles.
@(require_results)
texture_id :: proc(t: ^Texture) -> u64 {
	return t->id()
}

// Whether two handles have the same id.
texture_equal :: proc(a, b: ^Texture) -> bool {
	return texture_id(a) == texture_id(b)
}

// Another strong reference to the same host handle. Free with `texture_destroy`.
texture_clone :: proc(t: ^Texture) -> ^Texture {
	return support.arc_clone(t)
}

// Releases a strong reference. Nil is allowed.
texture_destroy :: proc(t: ^Texture) {
	if t != nil {
		support.arc_release(t.owner)
	}
}

// Owned offscreen render target handle. Destroy with `target_destroy`.
Target :: struct {
	using vtable: ^Target_VTable,
}

// Returns a handle to the color texture backed by this render target, nil for
// none. Free it with `texture_destroy`.
@(require_results)
target_texture :: proc(t: ^Target) -> ^Texture {
	return t->texture()
}

// Resizes this render target in place without changing its texture identity.
//
// When the size changes, any previously rendered contents are discarded.
target_set_size :: proc(t: ^Target, res: ^Resources, width: u32, height: u32) -> (err: Error) {
	return res->target_set_size(t, width, height)
}

// Returns whether this target still holds contents rendered in a prior frame.
@(require_results)
target_holds :: proc(t: ^Target, res: ^Resources) -> bool {
	return res->target_holds(t)
}

// Destroys the target. Nil is allowed.
target_destroy :: proc(t: ^Target) {
	if t != nil {
		t->destroy()
	}
}

// Owned paint-attribute binder snapshot for a tile/layer. Destroy with
// `paint_attributes_destroy`.
Paint_Attributes :: struct {
	using vtable: ^Paint_Attributes_VTable,
}

// Destroys the snapshot. Nil is allowed.
paint_attributes_destroy :: proc(p: ^Paint_Attributes) {
	if p != nil {
		p->destroy()
	}
}

// Owned GPU mesh handle. Destroy with `mesh_destroy`.
Mesh :: struct {
	using vtable: ^Mesh_VTable,
}

// Monotonic sequence number suitable for `Draw_Options.order`.
@(require_results)
mesh_seq :: proc(mesh: ^Mesh) -> i64 {
	return mesh->seq()
}

// Binds or clears (`texture` nil) a texture at `slot` on this mesh.
mesh_set_texture :: proc(mesh: ^Mesh, res: ^Resources, slot: Texture_Slot, texture: ^Texture) -> (err: Error) {
	return res->mesh_set_texture(mesh, slot, texture)
}

// Overrides the sampler state at `slot` on this mesh.
mesh_set_sampler :: proc(mesh: ^Mesh, res: ^Resources, slot: Texture_Slot, sampler: Sampler_State) -> (err: Error) {
	return res->mesh_set_sampler(mesh, slot, sampler)
}

// Updates paint attributes on this mesh after paint property changes.
mesh_set_paint :: proc(mesh: ^Mesh, res: ^Resources, paint: ^Paint_Attributes) -> (err: Error) {
	return res->mesh_set_paint(mesh, paint)
}

// Rebinds a vertex stream on this mesh.
mesh_bind_vertices :: proc(mesh: ^Mesh, res: ^Resources, binding: ^Vertex_Binding) -> (err: Error) {
	return res->mesh_bind_vertices(mesh, binding)
}

// Destroys the mesh. Nil is allowed.
mesh_destroy :: proc(mesh: ^Mesh) {
	if mesh != nil {
		mesh->destroy()
	}
}

// Owned ground-height sampler cache for standing geometry layers. Destroy
// with `ground_heights_destroy`.
Ground_Heights :: struct {
	using vtable: ^Ground_Heights_VTable,
}

// Samples terrain heights at `centers`, points of `draw_id` in tile units, and
// binds them to `attribute_name` on `mesh` when terrain data changes.
ground_heights_apply :: proc(
	g: ^Ground_Heights,
	mesh: ^Mesh,
	res: ^Resources,
	frame: ^Frame,
	draw_id: Draw_Tile_Id,
	attribute_name: string,
	centers: [][2]i16,
) -> (
	err: Error,
) {
	return res->apply_ground_heights(g, mesh, frame, Tile_Id(draw_id), attribute_name, centers)
}

// Destroys the sampler cache. Nil is allowed.
ground_heights_destroy :: proc(g: ^Ground_Heights) {
	if g != nil {
		g->destroy()
	}
}

// Mesh descriptors

// Attribute entry inside a `Vertex_Binding`.
Vertex_Attribute :: struct {
	name:   string, // Borrowed: valid while the binding is used.
	format: Attribute_Format,
	offset: u32,
}

// Vertex buffer stream binding passed to `Mesh_Desc` or `mesh_bind_vertices`.
// Stack-built; never stored.
Vertex_Binding :: struct {
	buffer:       ^Vertex_Buffer, // Borrowed: valid until the call it is passed to returns.
	stride:       u32,
	first_vertex: u32,
	attributes:   []Vertex_Attribute, // Borrowed: valid until the call it is passed to returns.
}

// Descriptor passed to `resources_create_mesh`. Stack-built; never stored;
// every pointer and slice is Borrowed: valid until `resources_create_mesh`
// returns.
Mesh_Desc :: struct {
	program:            ^Program,
	projection_variant: Projection_Variant,
	extra_defines:      []string,
	paint_attributes:   ^Paint_Attributes, // nil: none.
	color_mode:         Color_Mode,
	cull_face_mode:     Cull_Face_Mode,
	draw_mode:          Draw_Mode,
	vertex_bindings:    []Vertex_Binding,
	vertex_count:       int,
	instance_bindings:  []Vertex_Binding,
	indexes:            ^Index_Buffer,
	ranges:             []Draw_Range,
	// The textures the mesh binds, each at a slot of the program's.
	textures:           []Mesh_Desc_Texture,
}

// An element of `Mesh_Desc.textures`: a slot of the program's and the texture
// bound there.
Mesh_Desc_Texture :: struct {
	slot:    Texture_Slot,
	texture: ^Texture, // Borrowed: valid until `resources_create_mesh` returns.
}

// Borrowed host contexts

// Borrowed view of an evaluated custom style layer. Never stored: valid until
// the callback it is passed to returns.
Evaluated_Layer :: struct {
	using vtable: ^Evaluated_Layer_VTable,
}

// Layer ID from the style. Borrowed: valid while `layer` is.
@(require_results)
evaluated_layer_id :: proc(layer: ^Evaluated_Layer) -> string {
	return layer->id()
}

// Returns true if paint property `slot` has a constant (non-data-driven) value.
@(require_results)
evaluated_layer_paint_is_constant :: proc(layer: ^Evaluated_Layer, slot: u32) -> bool {
	return layer->paint_is_constant(slot)
}

// Reads a constant float paint property.
evaluated_layer_paint_f32 :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: f32, err: Error) {
	return layer->paint_f32(slot)
}

// Reads a float paint property if constant, or returns `fallback` when data-driven.
evaluated_layer_paint_f32_constant_or :: proc(
	layer: ^Evaluated_Layer,
	slot: u32,
	fallback: f32,
) -> (
	value: f32,
	err: Error,
) {
	return layer->paint_f32_constant_or(slot, fallback)
}

// Reads a constant bool paint property.
evaluated_layer_paint_bool :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: bool, err: Error) {
	return layer->paint_bool(slot)
}

// Reads a constant color paint property.
evaluated_layer_paint_color :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: Color, err: Error) {
	return layer->paint_color(slot)
}

// Reads a color paint property if constant, or returns `fallback` when data-driven.
evaluated_layer_paint_color_constant_or :: proc(
	layer: ^Evaluated_Layer,
	slot: u32,
	fallback: Color,
) -> (
	value: Color,
	err: Error,
) {
	return layer->paint_color_constant_or(slot, fallback)
}

// Reads a constant 2-vector paint property.
evaluated_layer_paint_vec2 :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: [2]f32, err: Error) {
	return layer->paint_vec2(slot)
}

// Reads a constant geographic position paint property.
evaluated_layer_paint_lat_lng :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: Lat_Lng, err: Error) {
	return layer->paint_lat_lng(slot)
}

// Reads a constant rotation paint property in degrees.
evaluated_layer_paint_rotation_degrees :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: f32, err: Error) {
	return layer->paint_rotation_degrees(slot)
}

// Reads a constant string (or enum label) paint property. Borrowed: valid
// while `layer` is.
evaluated_layer_paint_str :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: string, err: Error) {
	return layer->paint_str(slot)
}

// Reads a constant enum paint property as its 0-based variant index.
evaluated_layer_paint_enum :: proc(layer: ^Evaluated_Layer, slot: u32) -> (value: u32, err: Error) {
	return layer->paint_enum(slot)
}

// Returns a read-only view over a `^Property_Default` (map) paint property
// at `slot`.
@(require_results)
evaluated_layer_paint_map :: proc(layer: ^Evaluated_Layer, slot: u32) -> Paint_Map {
	return {layer = layer, slot = slot}
}

// Reads the parsed value of layer extension member `name`, if set and of
// type `T` (nil otherwise). Borrowed: valid while `layer` is.
@(require_results)
evaluated_layer_member :: proc(layer: ^Evaluated_Layer, name: string, $T: typeid) -> ^T {
	value, _ := &layer->member_any(name).(T)
	return value
}

// Read-only view of a `^Property_Default` (map) paint property on an
// `Evaluated_Layer`. Stack-built; never stored.
Paint_Map :: struct {
	layer: ^Evaluated_Layer, // Borrowed: valid while the evaluated layer is.
	slot:  u32,
}

// Returns the keys currently present in the evaluated map (both constant
// and data-driven entries), in sorted order. The slice and each key come
// from `allocator`: free them with it.
paint_map_keys :: proc(m: Paint_Map, allocator := context.allocator) -> (keys: []string, err: Error) {
	return m.layer->paint_map_keys(m.slot, allocator)
}

// Returns `true` if `key` is absent or has a constant (non-data-driven)
// value.
@(require_results)
paint_map_is_constant :: proc(m: Paint_Map, key: string) -> bool {
	return m.layer->paint_map_is_constant(m.slot, key)
}

// Reads the constant float entry for `key`, or `nil` if `key` is
// absent or data-driven.
paint_map_f32 :: proc(m: Paint_Map, key: string) -> (value: Maybe(f32), err: Error) {
	return m.layer->paint_map_f32(m.slot, key)
}

// Reads the constant bool entry for `key`, or `nil` if `key` is
// absent or data-driven.
paint_map_bool :: proc(m: Paint_Map, key: string) -> (value: Maybe(bool), err: Error) {
	return m.layer->paint_map_bool(m.slot, key)
}

// Reads the constant color entry for `key`, or `nil` if `key` is
// absent, evaluates to `COLOR_NONE`, or is data-driven.
paint_map_color :: proc(m: Paint_Map, key: string) -> (value: Maybe(Color), err: Error) {
	return m.layer->paint_map_color(m.slot, key)
}

// Reads the constant 2-vector entry for `key`, or `nil` if `key` is
// absent or data-driven.
paint_map_vec2 :: proc(m: Paint_Map, key: string) -> (value: Maybe([2]f32), err: Error) {
	return m.layer->paint_map_vec2(m.slot, key)
}

// Reads the constant geographic position entry for `key`, or `nil`
// if `key` is absent or data-driven.
paint_map_lat_lng :: proc(m: Paint_Map, key: string) -> (value: Maybe(Lat_Lng), err: Error) {
	return m.layer->paint_map_lat_lng(m.slot, key)
}

// Reads the constant rotation entry in degrees for `key`, or `nil`
// if `key` is absent or data-driven.
paint_map_rotation_degrees :: proc(m: Paint_Map, key: string) -> (value: Maybe(f32), err: Error) {
	return m.layer->paint_map_rotation_degrees(m.slot, key)
}

// Reads the constant string (or enum label) entry for `key`, or
// `nil` if `key` is absent or data-driven. Returns memory from `allocator`.
paint_map_string :: proc(
	m: Paint_Map,
	key: string,
	allocator := context.allocator,
) -> (
	value: Maybe(string),
	err: Error,
) {
	return m.layer->paint_map_string(m.slot, key, allocator)
}

// Reads the constant enum entry for `key` as its 0-based variant index,
// or `nil` if `key` is absent or data-driven.
paint_map_enum_index :: proc(m: Paint_Map, key: string) -> (value: Maybe(u32), err: Error) {
	return m.layer->paint_map_enum(m.slot, key)
}

// Borrowed context for `Layer_Instance_Type.evaluate`. Never stored: valid
// until `evaluate` returns.
Evaluate_Cx :: struct {
	using vtable: ^Evaluate_Cx_VTable,
}

@(require_results)
evaluate_cx_evaluated :: proc(cx: ^Evaluate_Cx) -> ^Evaluated_Layer {
	return cx->evaluated()
}

// Current frame clock offset in signed nanoseconds relative to the host's
// process epoch, if a frame clock is active.
@(require_results)
evaluate_cx_time_point_ns :: proc(cx: ^Evaluate_Cx) -> (time_ns: i64, ok: bool) {
	return cx->time_point_ns()
}

// Evaluates a compiled `f32` expression against the current evaluation
// context (zoom, camera, global state), returning `fallback` when undefined.
@(require_results)
evaluate_cx_eval_expr_f32 :: proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr(f32), fallback: f32) -> f32 {
	if value := compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	return cx->eval_expr_f32(expr, fallback)
}

// Evaluates a compiled `Color` expression against the current evaluation
// context (zoom, camera, global state), returning `fallback` when undefined.
@(require_results)
evaluate_cx_eval_expr_color :: proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr(Color), fallback: Color) -> Color {
	if value := compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	return cx->eval_expr_color(expr, fallback)
}

// Evaluates a compiled `[2]f32` expression against the current evaluation
// context (zoom, camera, global state), returning `fallback` when undefined.
@(require_results)
evaluate_cx_eval_expr_vec2 :: proc(cx: ^Evaluate_Cx, expr: ^Compiled_Expr([2]f32), fallback: [2]f32) -> [2]f32 {
	if value := compiled_expr_constant_value(expr); value != nil {
		return value^
	}
	return cx->eval_expr_vec2(expr, fallback)
}

// Borrowed context for `Layer_Instance_Type.update`. Stack-built; never
// stored.
Update_Cx :: struct {
	ro: ^Update_Cx_Read_Backend, // Borrowed: valid until `update` returns.
	rw: ^Update_Cx_Backend, // Borrowed: valid until `update` returns.
}

@(require_results)
update_cx_evaluated :: proc(cx: ^Update_Cx) -> ^Evaluated_Layer {
	return cx.ro->evaluated()
}

@(require_results)
update_cx_source_max_zoom :: proc(cx: ^Update_Cx) -> (zoom: u8, ok: bool) {
	return cx.ro->source_max_zoom()
}

@(require_results)
update_cx_tile_count :: proc(cx: ^Update_Cx) -> int {
	return cx.ro->tile_count()
}

// The tile at `index`; nil if out of range.
@(require_results)
update_cx_tile :: proc(cx: ^Update_Cx, index: int) -> ^Tile {
	return cx.ro->tile(index)
}

update_cx_pick_tiles :: proc(cx: ^Update_Cx, tiles: []Tile_Id) -> (err: Error) {
	return cx.rw->pick_tiles(tiles)
}

// Reports conservative `(min_elevation, max_elevation)` content bounds in
// meters relative to ground for the current frame, used to fit shadow
// slabs around geometry whose height is only known once draw resources
// load.
update_cx_set_elevation_bounds :: proc(cx: ^Update_Cx, min_elevation: f32, max_elevation: f32) -> (err: Error) {
	return cx.rw->set_elevation_bounds(min_elevation, max_elevation)
}

// Alpha representation for host-decoded images in `resource_builder_add_encoded_image`.
Image_Alpha :: enum {
	// RGB channels premultiplied by alpha (standard for alpha-blended color textures).
	Premultiplied,
	// Unpremultiplied straight RGBA8 (for non-color data maps such as normals or PBR channels).
	Straight,
}

// Borrowed RGBA8 image decoded by the host's image decoder.
Decoded_Image :: struct {
	width:  u32,
	height: u32,
	alpha:  Image_Alpha,
	pixels: []u8, // Borrowed: valid while the loaded resource is.
}

// Names one load of a resource's file. Every tile that draws with the file
// sees the same id, so it keys what a layer makes of the file once, such as
// its meshes; a file loaded again after a failure gets a new one.
Resource_Id :: distinct u64

// Compact layout data produced by `Layer_Plugin_Type.decode_resource` via
// `resource_builder_set_layout`, borrowed on tile workers during
// `Layer_Plugin_Type.build_tile_geometry`.
Layout_Resource :: struct {
	id:    Resource_Id,
	bytes: []u8, // Borrowed: valid until the tile build context's next call.
}

// A loaded, worker-decoded resource (`Layer_Plugin_Type.decode_resource`).
// Destroy with `loaded_resource_destroy`. Crosses threads.
Loaded_Resource :: struct {
	using vtable: ^Loaded_Resource_VTable,
}

@(require_results)
loaded_resource_id :: proc(r: ^Loaded_Resource) -> Resource_Id {
	return r->id()
}

// Number of binary draw buffers written by `resource_builder_add_buffer`.
@(require_results)
loaded_resource_buffer_count :: proc(r: ^Loaded_Resource) -> int {
	return r->buffer_count()
}

// Binary draw buffer at `index` (nil: none; an empty one is not nil).
// Borrowed: valid while `r` is.
@(require_results)
loaded_resource_buffer :: proc(r: ^Loaded_Resource, index: int) -> []u8 {
	return r->buffer(index)
}

// Number of host-decoded images queued by `resource_builder_add_encoded_image`.
@(require_results)
loaded_resource_image_count :: proc(r: ^Loaded_Resource) -> int {
	return r->image_count()
}

// Host-decoded RGBA8 image at `index`. Borrowed: valid while `r` is.
@(require_results)
loaded_resource_image :: proc(r: ^Loaded_Resource, index: int) -> (image: Decoded_Image, ok: bool) {
	return r->image(index)
}

// A handle that doesn't keep the resource alive, which tells a layer when
// no tile or layer holds the file anymore, so that it can drop what it
// cached for it (such as GPU meshes or textures). Free it with
// `weak_resource_destroy`.
loaded_resource_downgrade :: proc(r: ^Loaded_Resource) -> (weak: Weak_Resource, err: Error) {
	return r->downgrade()
}

// Destroys the caller's hold on the resource. Nil is allowed.
loaded_resource_destroy :: proc(r: ^Loaded_Resource) {
	if r != nil {
		r->destroy()
	}
}

// A handle to a resource that doesn't keep it alive
// (`loaded_resource_downgrade`). Clones share one host handle. Crosses
// threads. Destroy each clone with `weak_resource_destroy`.
Weak_Resource :: struct {
	id:     Resource_Id,
	handle: ^Weak_Resource_Handle, // Strong.
}

// Whether any tile or layer still holds the resource.
@(require_results)
weak_resource_is_alive :: proc(w: ^Weak_Resource) -> bool {
	return w.handle->is_alive()
}

// Another strong reference to the same host handle. Free with
// `weak_resource_destroy`.
weak_resource_clone :: proc(w: ^Weak_Resource) -> Weak_Resource {
	return {id = w.id, handle = weak_resource_handle_retain(w.handle)}
}

// Releases this reference to the host handle.
weak_resource_destroy :: proc(w: ^Weak_Resource) {
	handle := w.handle
	w^ = {}
	weak_resource_handle_release(handle)
}

// Worker context passed to `Layer_Plugin_Type.decode_resource`. Never stored:
// valid until `decode_resource` returns.
Resource_Decode_Cx :: struct {
	using vtable: ^Resource_Decode_Cx_VTable,
}

// Plugin-defined format `kind` tag declared on the resource property.
@(require_results)
resource_decode_cx_kind :: proc(cx: ^Resource_Decode_Cx) -> u32 {
	return cx->kind()
}

// URL of the resource file being decoded. Borrowed: valid while `cx` is.
@(require_results)
resource_decode_cx_url :: proc(cx: ^Resource_Decode_Cx) -> string {
	return cx->url()
}

// Raw bytes of the resource file. Borrowed: valid while `cx` is.
@(require_results)
resource_decode_cx_bytes :: proc(cx: ^Resource_Decode_Cx) -> []u8 {
	return cx->bytes()
}

// Output builder passed to `Layer_Plugin_Type.decode_resource`. Never stored:
// valid until `decode_resource` returns.
Resource_Builder :: struct {
	using vtable: ^Resource_Builder_VTable,
}

// Writes small layout-only bytes delivered to tile layout workers.
resource_builder_set_layout :: proc(b: ^Resource_Builder, bytes_: []u8) -> (err: Error) {
	return b->set_layout(bytes_)
}

// Appends a transferable binary draw buffer and returns its 0-based index.
resource_builder_add_buffer :: proc(b: ^Resource_Builder, bytes_: []u8) -> (index: int, err: Error) {
	return b->add_buffer(bytes_)
}

// Queues an encoded PNG, JPEG, or WebP image for host decoding (using
// `createImageBitmap` on Web Workers in the browser) and returns its
// 0-based image index in `loaded_resource_image`.
resource_builder_add_encoded_image :: proc(
	b: ^Resource_Builder,
	bytes_: []u8,
	alpha: Image_Alpha,
) -> (
	index: int,
	err: Error,
) {
	return b->add_encoded_image(bytes_, alpha)
}

// Borrowed context for `Layer_Instance_Type.create_tile_resources`.
// Stack-built; never stored.
Tile_Cx :: struct {
	evaluated:          ^Evaluated_Layer,
	projection_variant: Projection_Variant,
	frame:              ^Frame,
	tile:               ^Tile,
	resources:          ^Resources, // Borrowed: valid until `create_tile_resources` returns.
	paint_resources:    ^Paint_Resources_Backend, // Borrowed: valid until `create_tile_resources` returns.
}

// The draw resource at `index` among those the tile's layout added
// (`tile_build_cx_eval_draw_resource`), once its file has loaded and
// decoded. `nil` while it loads, after it failed, or for an index the
// layout didn't add. When the file arrives, the engine asks for the
// tile's resources again, handing back the previous ones. Free it with
// `loaded_resource_destroy`.
@(require_results)
tile_cx_resource :: proc(cx: ^Tile_Cx, index: u32) -> ^Loaded_Resource {
	return tile_resource(cx.tile, index)
}

// The resource named by the paint resource property at `paint_slot`, once
// its file has loaded and decoded. `nil` while it loads, after it failed,
// or when the property's URL is empty. Free it with `loaded_resource_destroy`.
@(require_results)
tile_cx_paint_resource :: proc(cx: ^Tile_Cx, paint_slot: u32) -> ^Loaded_Resource {
	return paint_resources_backend_paint_resource(cx.paint_resources, paint_slot)
}

// Borrowed context for `Layer_Instance_Type.prepare`; `T` is the instance's
// tile resources type. Stack-built; never stored.
Prepare_Cx :: struct($T: typeid) {
	evaluated:          ^Evaluated_Layer,
	frame:              ^Frame,
	projection_variant: Projection_Variant,
	ro:                 ^Prepare_Cx_Read_Backend, // Borrowed: valid until `prepare` returns.
	rw:                 ^Prepare_Cx_Backend, // Borrowed: valid until `prepare` returns.
}

// The resource named by the paint resource property at `paint_slot`, once
// its file has loaded and decoded. `nil` while it loads, after it failed,
// or when the property's URL is empty. Free it with `loaded_resource_destroy`.
@(require_results)
prepare_cx_paint_resource :: proc(cx: ^Prepare_Cx($T), paint_slot: u32) -> ^Loaded_Resource {
	return paint_resources_backend_paint_resource((^Paint_Resources_Backend)(cx.ro), paint_slot)
}

@(require_results)
prepare_cx_tile_count :: proc(cx: ^Prepare_Cx($T)) -> int {
	return cx.ro->tile_count()
}

// The tile at `index`; nil if out of range.
@(require_results)
prepare_cx_tile :: proc(cx: ^Prepare_Cx($T), index: int) -> ^Tile {
	return cx.ro->tile(index)
}

// A cursor over the tiles that `prepare_cx_tile` returns. They are counted when
// the cursor is made, and an index without a tile is skipped.
Prepare_Cx_Tiles_Iter :: struct {
	ro:    ^Prepare_Cx_Read_Backend, // Borrowed: valid until `prepare` returns.
	index: int,
	count: int,
}

prepare_cx_tiles :: proc(cx: ^Prepare_Cx($T)) -> Prepare_Cx_Tiles_Iter {
	return {ro = cx.ro, index = 0, count = prepare_cx_tile_count(cx)}
}

prepare_cx_tiles_next :: proc(it: ^Prepare_Cx_Tiles_Iter) -> (tile: ^Tile, ok: bool) {
	for it.index < it.count {
		i := it.index
		it.index += 1
		if tile = it.ro->tile(i); tile != nil {
			return tile, true
		}
	}
	return {}, false
}

@(require_results)
prepare_cx_resources :: proc(cx: ^Prepare_Cx($T)) -> ^Resources {
	return cx.rw->resources()
}

// Mutably borrows the tile resources for `tile_id` (nil: none, or not a `T`)
// together with `Resources`.
prepare_cx_tile_resources_and_allocator :: proc(
	cx: ^Prepare_Cx($T),
	tile_id: Tile_Id,
) -> (
	tile_resources: ^T,
	res: ^Resources,
	err: Error,
) {
	slot: any
	slot, res = cx.rw->tile_resources_and_allocator(tile_id) or_return
	tile_resources, _ = &slot.(T)
	return tile_resources, res, nil
}

// Mutably borrows the tile resources for `tile_id` (nil: none, or not a `T`).
prepare_cx_tile_resources :: proc(cx: ^Prepare_Cx($T), tile_id: Tile_Id) -> (tile_resources: ^T, err: Error) {
	slot := cx.rw->tile_resources(tile_id) or_return
	tile_resources, _ = &slot.(T)
	return tile_resources, nil
}

@(require_results)
prepare_cx_take_tile_changes :: proc(cx: ^Prepare_Cx($T), tile_id: Tile_Id) -> Tile_Changes {
	return cx.rw->take_tile_changes(tile_id)
}

// Free the result with `delete(tiles, allocator)`.
@(require_results)
prepare_cx_picked_tiles :: proc(cx: ^Prepare_Cx($T), allocator := context.allocator) -> (tiles: []Tile_Id) {
	return cx.ro->picked_tiles(allocator)
}

// The color texture of the shared target `name`; nil for none. Free it with
// `texture_destroy`.
@(require_results)
prepare_cx_read_shared_target :: proc(cx: ^Prepare_Cx($T), name: string) -> ^Texture {
	return cx.rw->read_shared_target(name)
}

// Pixel dimensions `(width, height)` of the attachment that `draws_main`
// draws into: the routed destination shared target's size if routed, or
// the frame's device pixel dimensions otherwise.
@(require_results)
prepare_cx_destination_size :: proc(cx: ^Prepare_Cx($T)) -> (width: u32, height: u32) {
	info := prepare_cx_destination_info(cx)
	return info.width, info.height
}

// Size and channel precision of the resolved destination for main draws.
@(require_results)
prepare_cx_destination_info :: proc(cx: ^Prepare_Cx($T)) -> Shared_Target_Info {
	return cx.ro->destination_info()
}

// Pixel dimensions and channel precision of the declared shared target
// `name`, if a shared target with that name exists in the frame. Does not record a read dependency on `name`.
@(require_results)
prepare_cx_shared_target_info :: proc(cx: ^Prepare_Cx($T), name: string) -> (info: Shared_Target_Info, ok: bool) {
	return cx.rw->shared_target_info(name)
}

// Monotonic version that increments whenever a style image is added,
// updated, removed, or cleared, or when this layer's style changes require
// resolving on-demand sprites again. Publishing a frame leaves this unchanged.
@(require_results)
prepare_cx_style_image_version :: proc(cx: ^Prepare_Cx($T)) -> u64 {
	return cx.ro->style_image_version()
}

// Metadata of the style image named `name`, if there is one.
@(require_results)
prepare_cx_style_image_info :: proc(cx: ^Prepare_Cx($T), name: string) -> (info: Style_Image_Info, ok: bool) {
	return cx.ro->style_image_info(name)
}

// Read-only RGBA8 texture shared by consumers of this image. The
// renderer updates its contents in place as frames arrive. Reacquire
// it when the style image version changes. A sprite provider's image that is
// still missing stays asked for while the layer is rendered, until that version
// changes, so a caller may keep both a missing image and a texture by name and
// version. A dynamic image starts transparent until its first frame. Nil if
// there is no image `name`. Free it with `texture_destroy`.
@(require_results)
prepare_cx_style_image_texture :: proc(cx: ^Prepare_Cx($T), name: string) -> ^Texture {
	return cx.rw->style_image_texture(name)
}

// Borrowed premultiplied RGBA8 bytes, or nil for a missing or
// dynamic image. This never reads back GPU pixels. Borrowed: valid until
// `prepare` returns.
@(require_results)
prepare_cx_style_image_pixels :: proc(cx: ^Prepare_Cx($T), name: string) -> []u8 {
	return cx.ro->style_image_pixels(name)
}

// Requests another frame on the next vsync (in continuous mode).
prepare_cx_request_repaint :: proc(cx: ^Prepare_Cx($T)) {
	cx.rw->request_repaint()
}

// Requests another frame after `delay_ns` nanoseconds from the current
// frame's time point (in continuous mode; ignored in still modes).
prepare_cx_request_repaint_after_ns :: proc(cx: ^Prepare_Cx($T), delay_ns: u64) {
	cx.rw->request_repaint_after_ns(delay_ns)
}

// Borrowed raster pixel info for a raster tile.
Raster_Tile_Info :: struct {
	image_id: u64,
	width:    u32,
	height:   u32,
	pixels:   []u8, // Borrowed: valid while the tile is.
}

// Borrowed tile handle valid during `update`, `create_tile_resources`, and
// `prepare`. Never stored: valid until the callback it is passed to returns.
Tile :: struct {
	using vtable: ^Tile_VTable,
}

// Use this to look up the tile's resources and changes.
@(require_results)
tile_id :: proc(tile: ^Tile) -> Tile_Id {
	return tile->id()
}

// Use this to draw the tile.
@(require_results)
tile_draw_id :: proc(tile: ^Tile) -> Draw_Tile_Id {
	return Draw_Tile_Id(tile->draw_id())
}

// Whether only the sun sees the tile. Draw it into the shadow map alone.
@(require_results)
tile_shadow_only :: proc(tile: ^Tile) -> bool {
	return tile->shadow_only()
}

@(require_results)
tile_render_passes :: proc(tile: ^Tile) -> Render_Passes {
	return tile->render_passes()
}

@(require_results)
tile_has_data_for_pass :: proc(tile: ^Tile, pass: Render_Pass) -> bool {
	return tile->has_data_for_pass(pass)
}

// The tile's geometry; nil for a tile without one.
@(require_results)
tile_geometry :: proc(tile: ^Tile) -> ^Tile_Geometry {
	return tile->geometry()
}

// The buffer of the vertex stream `stream`; nil for none. Free it with
// `vertex_buffer_destroy`.
@(require_results)
tile_geometry_vertices :: proc(tile: ^Tile, stream: Vertex_Stream_Id) -> ^Vertex_Buffer {
	return tile->geometry_vertices(stream)
}

// The buffer of the index stream `stream`; nil for none. Free it with
// `index_buffer_destroy`.
@(require_results)
tile_geometry_indexes :: proc(tile: ^Tile, stream: Index_Stream_Id) -> ^Index_Buffer {
	return tile->geometry_indexes(stream)
}

// The paint attributes of `evaluated` for the tile's geometry; nil for none.
// Free them with `paint_attributes_destroy`.
@(require_results)
tile_paint_attributes :: proc(tile: ^Tile, res: ^Resources, evaluated: ^Evaluated_Layer) -> ^Paint_Attributes {
	return tile->paint_attributes(res, evaluated)
}

// Like `tile_paint_attributes`, selecting the keyed entry `key` for each
// `(paint_slot, key)` map property. Free the result with
// `paint_attributes_destroy`.
@(require_results)
tile_paint_attributes_with_keys :: proc(
	tile: ^Tile,
	res: ^Resources,
	evaluated: ^Evaluated_Layer,
	keys: []Tile_Paint_Attributes_With_Keys_Key,
) -> ^Paint_Attributes {
	return tile->paint_attributes_with_keys(res, evaluated, keys)
}

@(require_results)
tile_raster_info :: proc(tile: ^Tile) -> (info: Raster_Tile_Info, ok: bool) {
	return tile->raster_info()
}

// The draw resource at `index` among those this tile's layout added
// (`tile_build_cx_eval_draw_resource`), once its file has loaded and
// decoded; nil otherwise. Free it with `loaded_resource_destroy`.
@(require_results)
tile_resource :: proc(tile: ^Tile, index: u32) -> ^Loaded_Resource {
	return tile->resource(int(index))
}

// Monotonic version incremented whenever engine placement updates this
// tile's `tile_placement_states`.
@(require_results)
tile_placement_version :: proc(tile: ^Tile) -> u64 {
	return tile->placement_version()
}

// Latest per-collision-item placement states for this tile, parallel to
// the items emitted via `tile_geometry_builder_add_collision_item`. Borrowed
// from the tile, or in temp memory.
@(require_results)
tile_placement_states :: proc(tile: ^Tile) -> []Placement_Item_State {
	return tile->placement_states()
}

// Borrowed worker-built tile geometry handle. Never stored: valid while the
// tile is.
Tile_Geometry :: struct {
	using vtable: ^Tile_Geometry_VTable,
}

@(require_results)
tile_geometry_vertex_stream_count :: proc(g: ^Tile_Geometry) -> int {
	return g->vertex_stream_count()
}

@(require_results)
tile_geometry_vertex_count :: proc(g: ^Tile_Geometry, stream: Vertex_Stream_Id) -> int {
	return g->vertex_count(stream)
}

@(require_results)
tile_geometry_vertex_stride :: proc(g: ^Tile_Geometry, stream: Vertex_Stream_Id) -> u32 {
	return g->vertex_stride(stream)
}

@(require_results)
tile_geometry_index_stream_count :: proc(g: ^Tile_Geometry) -> int {
	return g->index_stream_count()
}

@(require_results)
tile_geometry_index_count :: proc(g: ^Tile_Geometry, stream: Index_Stream_Id) -> int {
	return g->index_count(stream)
}

// Borrowed from the geometry, or in temp memory.
@(require_results)
tile_geometry_draw_ranges :: proc(g: ^Tile_Geometry) -> []Draw_Range {
	return g->draw_ranges()
}

// Borrowed: valid while the geometry is.
@(require_results)
tile_geometry_metadata :: proc(g: ^Tile_Geometry) -> []u8 {
	return g->metadata()
}

@(require_results)
tile_geometry_max_elevation :: proc(g: ^Tile_Geometry) -> f32 {
	return g->max_elevation()
}

@(require_results)
tile_geometry_binder_interpolation_factor :: proc(
	g: ^Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
) -> f32 {
	return g->binder_interpolation_factor(layer_id, paint_slot, zoom)
}

// Zoom interpolation factor for `key` in a keyed map paint binder at
// `paint_slot`, or `0.0` when absent or zoom-constant.
@(require_results)
tile_geometry_binder_map_interpolation_factor :: proc(
	g: ^Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	key: string,
	zoom: f32,
) -> f32 {
	return g->binder_map_interpolation_factor(layer_id, paint_slot, key, zoom)
}

@(require_results)
tile_geometry_binder_statistics_max_f32 :: proc(
	g: ^Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
) -> (
	value: f32,
	ok: bool,
) {
	return g->binder_statistics_max_f32(layer_id, paint_slot)
}

// Information about the currently loaded feature inside `Tile_Build_Cx`.
// Owns `id`'s string: clone with `loaded_feature_info_clone`, free with
// `loaded_feature_info_destroy`.
Loaded_Feature_Info :: struct {
	feature_index: int,
	feature_type:  Feature_Type,
	ring_count:    int,
	id:            Maybe(Feature_Id), // Owned.
}

// Returns memory from `allocator`; free with `loaded_feature_info_destroy`.
loaded_feature_info_clone :: proc(info: ^Loaded_Feature_Info, allocator := context.allocator) -> Loaded_Feature_Info {
	clone := info^
	if id, ok := &info.id.?; ok {
		clone.id = feature_id_clone(id, allocator)
	}
	return clone
}

// Frees `info`'s id, which was made in `allocator`.
loaded_feature_info_destroy :: proc(info: ^Loaded_Feature_Info, allocator := context.allocator) {
	if id, ok := &info.id.?; ok {
		feature_id_destroy(id, allocator)
	}
	info^ = {}
}

loaded_feature_info_equal :: proc(a, b: ^Loaded_Feature_Info) -> bool {
	return a^ == b^
}

// Tile-worker layout context passed to `Layer_Plugin_Type.build_tile_geometry`.
// Never stored: valid until `build_tile_geometry` returns.
Tile_Build_Cx :: struct {
	using vtable: ^Tile_Build_Cx_VTable,
}

@(require_results)
tile_build_cx_tile_id :: proc(cx: ^Tile_Build_Cx) -> Tile_Id {
	return cx->tile_id()
}

// Tile layout zoom level (`f64(tile_build_cx_tile_id(cx).overscaled_z)`).
@(require_results)
tile_build_cx_zoom :: proc(cx: ^Tile_Build_Cx) -> f64 {
	return cx->zoom()
}

@(require_results)
tile_build_cx_mode :: proc(cx: ^Tile_Build_Cx) -> Map_Mode {
	return cx->mode()
}

@(require_results)
tile_build_cx_pixel_ratio :: proc(cx: ^Tile_Build_Cx) -> f32 {
	return cx->pixel_ratio()
}

@(require_results)
tile_build_cx_first_load :: proc(cx: ^Tile_Build_Cx) -> bool {
	return cx->first_load()
}

@(require_results)
tile_build_cx_layer_count :: proc(cx: ^Tile_Build_Cx) -> int {
	return cx->layer_count()
}

// The layer at `index`; nil if out of range.
@(require_results)
tile_build_cx_layer :: proc(cx: ^Tile_Build_Cx, index: int) -> ^Evaluated_Layer {
	return cx->layer(index)
}

tile_build_cx_eval_layout_f32 :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: Error,
) {
	return cx->eval_layout_f32(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_bool :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: bool,
	err: Error,
) {
	return cx->eval_layout_bool(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_color :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Color,
	err: Error,
) {
	return cx->eval_layout_color(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_vec2 :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: [2]f32,
	err: Error,
) {
	return cx->eval_layout_vec2(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_lat_lng :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Lat_Lng,
	err: Error,
) {
	return cx->eval_layout_lat_lng(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_rotation_degrees :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: Error,
) {
	return cx->eval_layout_rotation_degrees(layer_index, layout_slot, for_current_feature)
}

// Borrowed: valid until the context's next call.
tile_build_cx_eval_layout_str :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: string,
	err: Error,
) {
	return cx->eval_layout_str(layer_index, layout_slot, for_current_feature)
}

// Evaluates the draw resource property at `layout_slot`
// (`Resource_Use_Flag.Draw`) and adds the file it names to the tile, for
// `tile_resource` / `tile_cx_resource` once the file has loaded.
// Returns the file's index among the tile's draw resources, the same for
// every feature that names the same `(kind, url)`, or `nil` for an empty
// URL.
tile_build_cx_eval_draw_resource :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	index: Maybe(u32),
	err: Error,
) {
	return cx->eval_draw_resource(layer_index, layout_slot, for_current_feature)
}

// Evaluates the layout resource property at `layout_slot`
// (`Resource_Use_Flag.Layout`) and returns its resolved compact layout bytes,
// or `nil` for an empty URL or a file that failed to load or decode.
// Borrowed: valid until the context's next call.
tile_build_cx_eval_layout_resource :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	resource: Maybe(Layout_Resource),
	err: Error,
) {
	return cx->eval_layout_resource(layer_index, layout_slot, for_current_feature)
}

tile_build_cx_eval_layout_enum :: proc(
	cx: ^Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: u32,
	err: Error,
) {
	return cx->eval_layout_enum(layer_index, layout_slot, for_current_feature)
}

@(require_results)
tile_build_cx_feature_count :: proc(cx: ^Tile_Build_Cx) -> int {
	return cx->feature_count()
}

// Free the result with `loaded_feature_info_destroy` (its `id` lives in
// `allocator`).
tile_build_cx_load_feature :: proc(
	cx: ^Tile_Build_Cx,
	selected_index: int,
	allocator := context.allocator,
) -> (
	info: Loaded_Feature_Info,
	err: Error,
) {
	return cx->load_feature(selected_index, allocator)
}

// The ring at `ring_index` of the loaded feature, in tile units (nil: none; an
// empty one is not nil). Borrowed until the next feature loads, or in temp
// memory.
@(require_results)
tile_build_cx_feature_ring :: proc(cx: ^Tile_Build_Cx, ring_index: int) -> [][2]i16 {
	return cx->feature_ring(ring_index)
}

// The `Ground_Frame` at each point of the tile in `points`, in tile units, in
// the map's projection: `nil` where the projection has no location there or
// its metric is singular (as at a cylindrical projection's poles). At an
// exact pole where the projection is smooth (such as polar stereographic),
// returns a grid-aligned metric frame.
//
// A frame depends only on the tile and the point, so a plugin can compute
// it here once for geometry it draws in meters, such as a model standing
// at a point, rather than every frame. Free the result with
// `delete(frames, allocator)`.
tile_build_cx_ground_frames :: proc(
	cx: ^Tile_Build_Cx,
	points: [][2]i16,
	allocator := context.allocator,
) -> (
	frames: []Maybe(Ground_Frame),
	err: Error,
) {
	return cx->ground_frames(points, allocator)
}

tile_build_cx_populate_binders :: proc(cx: ^Tile_Build_Cx, vertex_count: int) -> (err: Error) {
	return cx->populate_binders(vertex_count)
}

tile_build_cx_index_current_feature :: proc(cx: ^Tile_Build_Cx) -> (err: Error) {
	return cx->index_current_feature()
}

// Records a style-image dependency for this tile, triggering
// `styleimagemissing` when absent and relayout when added or updated.
//
// Effective when `Layer_Desc.reads_style_images` is `true`.
tile_build_cx_depend_on_image :: proc(cx: ^Tile_Build_Cx, name: string) -> (err: Error) {
	return cx->depend_on_image(name)
}

// Output builder passed to `Layer_Plugin_Type.build_tile_geometry`. Never
// stored: valid until `build_tile_geometry` returns.
Tile_Geometry_Builder :: struct {
	using vtable: ^Tile_Geometry_Builder_VTable,
}

tile_geometry_builder_add_vertices :: proc(
	b: ^Tile_Geometry_Builder,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	stream: Vertex_Stream_Id,
	err: Error,
) {
	return b->add_vertices(bytes_, vertex_count, stride)
}

tile_geometry_builder_add_indexes :: proc(
	b: ^Tile_Geometry_Builder,
	indexes: []u16,
) -> (
	stream: Index_Stream_Id,
	err: Error,
) {
	return b->add_indexes(indexes)
}

tile_geometry_builder_add_draw_range :: proc(b: ^Tile_Geometry_Builder, range: Draw_Range) -> (err: Error) {
	return b->add_draw_range(range)
}

tile_geometry_builder_set_metadata :: proc(b: ^Tile_Geometry_Builder, bytes_: []u8) -> (err: Error) {
	return b->set_metadata(bytes_)
}

tile_geometry_builder_set_max_elevation :: proc(b: ^Tile_Geometry_Builder, max_elevation: f32) -> (err: Error) {
	return b->set_max_elevation(max_elevation)
}

// Appends a declarative collision item for engine placement when
// `Layer_Desc.participates_in_placement` is `true`.
tile_geometry_builder_add_collision_item :: proc(b: ^Tile_Geometry_Builder, item: Collision_Item) -> (err: Error) {
	return b->add_collision_item(item)
}

// Borrowed per-frame read-only state (viewport, ground, tile projection). Never
// stored: valid until the callback it is passed to returns.
Frame :: struct {
	using vtable: ^Frame_VTable,
}

@(require_results)
frame_info :: proc(frame: ^Frame) -> Frame_Info {
	return frame->info()
}

@(require_results)
frame_view :: proc(frame: ^Frame) -> ^View {
	return frame->view()
}

// Returns the style's evaluated light for this frame.
@(require_results)
frame_light :: proc(frame: ^Frame) -> Light_Info {
	return frame->light()
}

frame_tile_projection :: proc(
	frame: ^Frame,
	draw_id: Draw_Tile_Id,
	transform: Tile_Transform,
) -> (
	projection: Projection_Ubo,
	err: Error,
) {
	return frame->tile_projection(Tile_Id(draw_id), transform)
}

// Computes a column-major world-to-clip matrix in `f64` relative to
// `origin_world` (`[world_x, world_y, altitude_m]`) before casting to `f32`.
//
// Accounts for the focal point (the viewport's padding and the camera's
// focus), center altitude, roll, FOV, and (when `volume_depth` is true)
// OpenGL `[0, 1]` clip-Z remapping.
@(require_results)
frame_camera_relative_projection :: proc(frame: ^Frame, origin_world: [3]f64, volume_depth: bool) -> [16]f32 {
	return frame->camera_relative_projection(origin_world, volume_depth)
}

@(require_results)
frame_ground_height :: proc(frame: ^Frame, draw_id: Draw_Tile_Id, x: f32, y: f32) -> f32 {
	return frame->ground_height(Tile_Id(draw_id), x, y)
}

// The depth texture of the frame's ground; nil for none. Free it with
// `texture_destroy`.
@(require_results)
frame_ground_depth_texture :: proc(frame: ^Frame) -> ^Texture {
	return frame->ground_depth_texture()
}

// Directional shadow-map state for this frame, unless shadows are
// inactive (`light.shadow-intensity == 0`, no caster layer, or rendering a
// terrain drape).
@(require_results)
frame_shadow :: proc(frame: ^Frame) -> (shadow: Frame_Shadow, ok: bool) {
	params, frame_receiver := frame->shadow_frame() or_return
	return {frame = frame, params = params, frame_receiver = frame_receiver}, true
}

// A cursor over the shapes of a frame. They are counted when the cursor is made,
// and one that is missing reads as the zero value.
Frame_Collision_Shapes_Iter :: struct {
	frame: ^Frame, // Borrowed: valid while the frame is.
	index: int,
	count: int,
}

// The shapes the frame's placement tested for its labels and icons, in
// the order it tested them. Empty unless a layer the frame draws reads
// them (`Evaluation.reads_collision_shapes`).
frame_collision_shapes :: proc(frame: ^Frame) -> Frame_Collision_Shapes_Iter {
	return {frame = frame, index = 0, count = frame->collision_shape_count()}
}

frame_collision_shapes_next :: proc(it: ^Frame_Collision_Shapes_Iter) -> (shape: Collision_Shape, ok: bool) {
	if it.index >= it.count {
		return {}, false
	}
	i := it.index
	it.index += 1
	shape = it.frame->collision_shape(i) or_else {}
	return shape, true
}

// Borrowed handle to the frame's directional shadow map and per-tile light
// projections. Stack-built; never stored.
Frame_Shadow :: struct {
	frame:          ^Frame, // Borrowed: valid while the frame is.
	// Per-frame scalar shadow parameters.
	params:         Shadow_Params,
	// Per-frame affine shadow receiver transform shared by all tiles.
	frame_receiver: Shadow_Frame_Receiver,
}

// The depth-compare shadow-map texture to bind on shadow-receiving meshes.
// Free it with `texture_destroy`.
frame_shadow_map :: proc(s: ^Frame_Shadow) -> (texture: ^Texture, err: Error) {
	return s.frame->shadow_map_texture()
}

// Light-space projection UBO for casting `draw_id`'s geometry into
// `draws_shadow`.
frame_shadow_caster_projection :: proc(
	s: ^Frame_Shadow,
	draw_id: Draw_Tile_Id,
	transform: Tile_Transform,
) -> (
	projection: Projection_Ubo,
	err: Error,
) {
	return s.frame->shadow_caster_projection(Tile_Id(draw_id), transform)
}

// Compact per-tile affine shadow receiver coordinates (`32` bytes), paired
// with `Frame_Shadow.frame_receiver`.
frame_shadow_tile_receiver :: proc(
	s: ^Frame_Shadow,
	draw_id: Draw_Tile_Id,
	transform: Tile_Transform,
) -> (
	receiver: Shadow_Tile_Receiver,
	err: Error,
) {
	return s.frame->shadow_tile_receiver(Tile_Id(draw_id), transform)
}

// Borrowed camera/projection view handle. Never stored: valid until the
// callback it is passed to returns.
View :: struct {
	using vtable: ^View_VTable,
}

@(require_results)
view_info :: proc(view: ^View) -> View_Info {
	return view->info()
}

// Camera eye position in world `[0..1]` x/y coordinates and altitude in meters
// (works for both Mercator and globe projections).
@(require_results)
view_eye_world :: proc(view: ^View) -> [3]f64 {
	return view->eye_world()
}

view_world_from_lat_lng :: proc(view: ^View, lat_lng: Lat_Lng) -> (world_x: f64, world_y: f64, err: Error) {
	return view->world_from_lat_lng(lat_lng)
}

view_lat_lng_near_center :: proc(view: ^View, lat_lng: Lat_Lng) -> (near: Lat_Lng, err: Error) {
	return view->lat_lng_near_center(lat_lng)
}

@(require_results)
view_ground_meters_per_world_unit_at :: proc(view: ^View, lat_lng: Lat_Lng) -> f64 {
	return view->ground_meters_per_world_unit_at(lat_lng)
}

// Free the result with `delete(copies, allocator)`.
view_world_copies :: proc(view: ^View, allocator := context.allocator) -> (copies: []i16, err: Error) {
	return view->world_copies(allocator)
}

view_project_tile_point :: proc(
	view: ^View,
	draw_id: Draw_Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> (
	point: Projected_Point,
	err: Error,
) {
	return view->project_tile_point(Tile_Id(draw_id), x, y, elevation_m)
}

@(require_results)
view_map_aligned_scale_at :: proc(view: ^View, tile_id: Tile_Id, x: f64, y: f64) -> f64 {
	return view->map_aligned_scale_at(tile_id, x, y)
}

@(require_results)
view_globe_extrude_scale :: proc(view: ^View, tile_id: Tile_Id) -> f32 {
	return view->globe_extrude_scale(tile_id)
}

// A layer's `translate`, in pixels, in tile units, rotated for `anchor`.
view_tile_unit_translation :: proc(
	view: ^View,
	tile_id: Tile_Id,
	translate: [2]f32,
	anchor: Alignment,
) -> (
	translation: [2]f32,
	err: Error,
) {
	return view->tile_unit_translation(tile_id, translate, anchor)
}

// The `Ground_Frame` at `(x, y)` in `tile_id`'s tile units, in the map's
// projection: `nil` where the projection has no location there or its
// metric is singular (as at a cylindrical projection's poles). At an exact
// pole where the projection is smooth (such as polar stereographic),
// returns a grid-aligned metric frame.
view_tile_ground_frame :: proc(
	view: ^View,
	tile_id: Tile_Id,
	x: f64,
	y: f64,
) -> (
	ground_frame: Maybe(Ground_Frame),
	err: Error,
) {
	return view->tile_ground_frame(tile_id, x, y)
}

// Meters of elevation per world unit used by the view's projection
// matrices (terrain, extrusions, camera altitude).
@(require_results)
view_height_meters_per_world_unit :: proc(view: ^View) -> f64 {
	return view->height_meters_per_world_unit()
}

// Borrowed GPU resource allocator valid during `create_tile_resources` and
// `prepare`. Never stored: valid until the callback it is passed to returns.
Resources :: struct {
	using vtable: ^Resources_VTable,
}

// Free the result with `program_destroy`.
resources_create_program :: proc(res: ^Resources, desc: ^Program_Desc) -> (program: ^Program, err: Error) {
	return res->create_program(desc)
}

// Creates a ground-height sampler cache for `ground_heights_apply`. The
// cache holds GPU buffers, so plugins create it while rendering, never in
// `Layer_Plugin_Type.init`. Free it with `ground_heights_destroy`.
resources_create_ground_heights :: proc(res: ^Resources) -> (heights: ^Ground_Heights, err: Error) {
	return res->create_ground_heights()
}

// Free the result with `vertex_buffer_destroy`.
resources_create_vertices :: proc(
	res: ^Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^Vertex_Buffer,
	err: Error,
) {
	return res->create_vertices(bytes_, vertex_count, stride)
}

// Free the result with `vertex_buffer_destroy`.
resources_create_dynamic_vertices :: proc(
	res: ^Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^Vertex_Buffer,
	err: Error,
) {
	return res->create_dynamic_vertices(bytes_, vertex_count, stride)
}

resources_update_vertices :: proc(res: ^Resources, buffer: ^Vertex_Buffer, bytes_: []u8) -> bool {
	return res->update_vertices(buffer, bytes_)
}

// Free the result with `index_buffer_destroy`.
resources_create_indexes :: proc(res: ^Resources, indexes: []u16) -> (buffer: ^Index_Buffer, err: Error) {
	return res->create_indexes(indexes)
}

// Free the result with `index_buffer_destroy`.
resources_quad_indexes :: proc(res: ^Resources) -> (buffer: ^Index_Buffer, err: Error) {
	return res->quad_indexes()
}

// Free the result with `texture_destroy`.
resources_create_texture :: proc(
	res: ^Resources,
	format: Texture_Format,
	sampler: Sampler_State,
) -> (
	texture: ^Texture,
	err: Error,
) {
	return res->create_texture(format, sampler)
}

resources_write_texture :: proc(
	res: ^Resources,
	texture: ^Texture,
	data: []u8,
	width: u32,
	height: u32,
) -> (
	err: Error,
) {
	return res->write_texture(texture, data, width, height)
}

// Writes `data` into the `width x height` sub-rectangle at `(x, y)` of `texture`.
resources_write_texture_region :: proc(
	res: ^Resources,
	texture: ^Texture,
	data: []u8,
	x: u32,
	y: u32,
	width: u32,
	height: u32,
) -> (
	err: Error,
) {
	return res->write_texture_region(texture, data, x, y, width, height)
}

// Free the result with `target_destroy`.
resources_create_target :: proc(
	res: ^Resources,
	width: u32,
	height: u32,
	channel_type: Texture_Channel_Type,
	clear_color: Color,
) -> (
	target: ^Target,
	err: Error,
) {
	return res->create_target(width, height, channel_type, clear_color)
}

// Free the result with `mesh_destroy`.
resources_create_mesh :: proc(res: ^Resources, desc: ^Mesh_Desc) -> (mesh: ^Mesh, err: Error) {
	return res->create_mesh(desc)
}

// Borrowed draw collector passed to `Layer_Instance_Type.prepare`. Never
// stored: valid until `prepare` returns.
Draws :: struct {
	using vtable: ^Draws_VTable,
}

// Returns the main draw group targeting the map framebuffer.
@(require_results)
draws_main :: proc(d: ^Draws) -> ^Draw_Group {
	return d->main()
}

// Returns the depth-only shadow-caster draw group rendered before the
// main pass when shadows are active.
@(require_results)
draws_shadow :: proc(d: ^Draws) -> ^Draw_Group {
	return d->shadow()
}

// Returns a draw group targeting an offscreen `Target`.
@(require_results)
draws_target :: proc(d: ^Draws, target: ^Target) -> ^Draw_Group {
	return d->target(target)
}

// Schedules a raw backend GPU command lending callback (`Layer_Instance_Type.lend`)
// for this frame at stage `at`.
draws_lend :: proc(d: ^Draws, at: Lend_At) -> (err: Error) {
	return d->lend(at)
}

// Borrowed draw group for pushing draws and uniform blocks. Never stored: valid
// until the next call on its `Draws`.
Draw_Group :: struct {
	using vtable: ^Draw_Group_VTable,
}

draw_group_push :: proc(g: ^Draw_Group, mesh: ^Mesh, options: Draw_Options, blocks: [][]u8) -> (err: Error) {
	return g->push(mesh, options, blocks)
}

// Draws `mesh` at the tile `draw_id`. Set `Draw_Options.clip` to clip it to
// that tile.
draw_group_push_at :: proc(
	g: ^Draw_Group,
	mesh: ^Mesh,
	draw_id: Draw_Tile_Id,
	projection: ^Projection_Ubo,
	options: Draw_Options,
	blocks: [][]u8,
) -> (
	err: Error,
) {
	return g->push_at(mesh, Tile_Id(draw_id), projection, options, blocks)
}

draw_group_set_block :: proc(g: ^Draw_Group, program: ^Program, buffer_name: string, bytes_: []u8) -> (err: Error) {
	return g->set_block(program, buffer_name, bytes_)
}

// Makes this frame's draws of the group composite onto the frame as
// `composite` says. A frame where the layer doesn't call it draws the
// group straight onto the frame.
draw_group_set_composite :: proc(g: ^Draw_Group, composite: Composite) -> (err: Error) {
	return g->set_composite(composite)
}

// Cleanup after GPU work, and raw GPU lending

// Owned handle to a render session's post-GPU cleanup queue.
//
// Clone from `Lend_Parameters.after_gpu` to schedule GPU resource teardown
// from a destroy proc after in-flight GPU work finishes. Clones share one
// host handle, which is released with the last of them. Crosses threads. Destroy
// each clone with `after_gpu_destroy`.
After_Gpu :: struct {
	owner:        ^support.Arc, // the implementation's header
	using vtable: ^After_Gpu_VTable,
}

// Schedules `callback` to run once after the renderer's in-flight GPU work
// ends. Takes ownership of `callback`: it runs or is discarded exactly once,
// on any thread.
after_gpu_push :: proc(a: ^After_Gpu, callback: support.Task(Gpu_End)) -> (err: Error) {
	return a->push(callback)
}

// Another strong reference to the same host handle. Free with `after_gpu_destroy`.
after_gpu_clone :: proc(a: ^After_Gpu) -> ^After_Gpu {
	return support.arc_clone(a)
}

// Releases a strong reference. Nil is allowed.
after_gpu_destroy :: proc(a: ^After_Gpu) {
	if a != nil {
		support.arc_release(a.owner)
	}
}

// Borrowed reference to a render session's post-GPU cleanup queue valid during
// `Layer_Instance_Type.lend`. Never stored: valid until `lend` returns.
After_Gpu_Ref :: struct {
	using vtable: ^After_Gpu_Ref_VTable,
}

// Clones an owned `After_Gpu` handle that can be stored on the layer
// instance. Free it with `after_gpu_destroy`.
after_gpu_ref_clone_handle :: proc(r: ^After_Gpu_Ref) -> (handle: ^After_Gpu, err: Error) {
	return r->clone_handle()
}

// Schedules `callback` to run once after the renderer's in-flight GPU work
// ends. Takes ownership of `callback`: it runs or is discarded exactly once,
// on any thread.
after_gpu_ref_push :: proc(r: ^After_Gpu_Ref, callback: support.Task(Gpu_End)) -> (err: Error) {
	return r->push(callback)
}

// Borrowed parameters passed to `Layer_Instance_Type.lend`. Stack-built;
// never stored.
Lend_Parameters :: struct {
	// Whether the callback runs before passes or inside the pass.
	at:        Lend_At,
	// The frame's view, projection, and attachment dimensions.
	frame:     Lend_Frame,
	// The active stage and the backend's encoder or pass handles.
	stage:     Lend_Stage, // Borrows the backend's pass formats: valid until `lend` returns.
	// The session's queue for cleanup after the GPU's work; nil if it has none.
	after_gpu: ^After_Gpu_Ref,
}

// Query contexts (`Hit_Cx`, `Frame_Query_Cx`)

// Metadata snapshot for a tile-feature hit test (`Layer_Instance_Type.hit`).
// The slices are borrowed from the host, or in temp memory: valid until `hit`
// returns.
Hit_Info :: struct {
	tile_id:              Tile_Id,
	pixels_to_tile_units: f32,
	has_ground:           bool,
	query_geometry:       [][2]i16, // In tile units.
	screen_geometry:      []Screen_Point,
	feature_ring_count:   int,
}

// Borrowed hit-test context passed to `Layer_Instance_Type.hit`. Never stored:
// valid until `hit` returns.
Hit_Cx :: struct {
	using vtable: ^Hit_Cx_VTable,
}

@(require_results)
hit_cx_info :: proc(cx: ^Hit_Cx) -> Hit_Info {
	return cx->info()
}

@(require_results)
hit_cx_evaluated :: proc(cx: ^Hit_Cx) -> ^Evaluated_Layer {
	return cx->evaluated()
}

@(require_results)
hit_cx_view :: proc(cx: ^Hit_Cx) -> ^View {
	return cx->view()
}

// The ring at `index` of the tested feature, in tile units (nil: none; an
// empty one is not nil). Borrowed from the host, or in temp memory.
@(require_results)
hit_cx_feature_ring :: proc(cx: ^Hit_Cx, index: int) -> [][2]i16 {
	return cx->feature_ring(index)
}

hit_cx_eval_paint_f32 :: proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error) {
	return cx->eval_paint_f32(slot)
}

hit_cx_eval_paint_bool :: proc(cx: ^Hit_Cx, slot: u32) -> (value: bool, err: Error) {
	return cx->eval_paint_bool(slot)
}

hit_cx_eval_paint_color :: proc(cx: ^Hit_Cx, slot: u32) -> (value: Color, err: Error) {
	return cx->eval_paint_color(slot)
}

hit_cx_eval_paint_vec2 :: proc(cx: ^Hit_Cx, slot: u32) -> (value: [2]f32, err: Error) {
	return cx->eval_paint_vec2(slot)
}

hit_cx_eval_paint_rotation_degrees :: proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error) {
	return cx->eval_paint_rotation_degrees(slot)
}

hit_cx_eval_paint_enum :: proc(cx: ^Hit_Cx, slot: u32) -> (value: u32, err: Error) {
	return cx->eval_paint_enum(slot)
}

// Returns memory from `allocator`.
hit_cx_eval_paint_string :: proc(
	cx: ^Hit_Cx,
	slot: u32,
	allocator := context.allocator,
) -> (
	value: string,
	err: Error,
) {
	return cx->eval_paint_string(slot, allocator)
}

hit_cx_eval_layout_f32 :: proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error) {
	return cx->eval_layout_f32(slot)
}

hit_cx_eval_layout_bool :: proc(cx: ^Hit_Cx, slot: u32) -> (value: bool, err: Error) {
	return cx->eval_layout_bool(slot)
}

hit_cx_eval_layout_color :: proc(cx: ^Hit_Cx, slot: u32) -> (value: Color, err: Error) {
	return cx->eval_layout_color(slot)
}

hit_cx_eval_layout_vec2 :: proc(cx: ^Hit_Cx, slot: u32) -> (value: [2]f32, err: Error) {
	return cx->eval_layout_vec2(slot)
}

hit_cx_eval_layout_rotation_degrees :: proc(cx: ^Hit_Cx, slot: u32) -> (value: f32, err: Error) {
	return cx->eval_layout_rotation_degrees(slot)
}

hit_cx_eval_layout_enum :: proc(cx: ^Hit_Cx, slot: u32) -> (value: u32, err: Error) {
	return cx->eval_layout_enum(slot)
}

// Returns memory from `allocator`.
hit_cx_eval_layout_string :: proc(
	cx: ^Hit_Cx,
	slot: u32,
	allocator := context.allocator,
) -> (
	value: string,
	err: Error,
) {
	return cx->eval_layout_string(slot, allocator)
}

// The height in meters of the ground under `point`, in tile units; 0 without
// ground.
@(require_results)
hit_cx_ground_height :: proc(cx: ^Hit_Cx, point: [2]i16) -> f64 {
	return cx->ground_height(point)
}

// The query's geometry, in tile units, moved back by a layer's `translate` along
// the axes of `anchor`. Free the result with `delete(geometry, allocator)`.
hit_cx_translated_query_geometry :: proc(
	cx: ^Hit_Cx,
	translate: [2]f32,
	anchor: Alignment,
	allocator := context.allocator,
) -> (
	geometry: [][2]i16,
	err: Error,
) {
	return cx->translated_query_geometry(translate, anchor, allocator)
}

// Where the query's lines of sight meet the plane `elevation_m` meters up, in
// tile units, moved back by a layer's `translate` along the axes of `anchor`.
// Free the result with `delete(geometry, allocator)`.
hit_cx_plane_geometry :: proc(
	cx: ^Hit_Cx,
	elevation_m: f64,
	translate: [2]f32,
	anchor: Alignment,
	allocator := context.allocator,
) -> (
	geometry: [][2]i16,
	err: Error,
) {
	return cx->plane_geometry(elevation_m, translate, anchor, allocator)
}

// Where the tile's point (`x`, `y`), in tile units, `elevation_m` meters up,
// shows in the view, in pixels from its bottom left.
@(require_results)
hit_cx_viewport_point :: proc(cx: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> (point: [2]f32, ok: bool) {
	return cx->viewport_point(x, y, elevation_m)
}

@(require_results)
hit_cx_map_aligned_scale_at :: proc(cx: ^Hit_Cx, x: f64, y: f64) -> f64 {
	return cx->map_aligned_scale_at(x, y)
}

// `size`, of what stands at `point` of the tile, in tile units, `elevation_m`
// meters up, scaled by how far that is from the camera as `pitch_scale` says for
// `pitch_alignment`.
@(require_results)
hit_cx_pitch_scaled_size :: proc(
	cx: ^Hit_Cx,
	size: f32,
	point: [2]i16,
	elevation_m: f64,
	pitch_scale: Alignment,
	pitch_alignment: Alignment,
) -> f32 {
	return cx->pitch_scaled_size(size, point, elevation_m, pitch_scale, pitch_alignment)
}

@(require_results)
hit_cx_shows :: proc(cx: ^Hit_Cx, x: f64, y: f64, elevation_m: f64) -> bool {
	return cx->shows(x, y, elevation_m)
}

// Borrowed frame-query context passed to `Layer_Instance_Type.hit_frame`.
// Stack-built; never stored.
Frame_Query_Cx :: struct {
	ro: ^Frame_Query_Cx_Read_Backend, // Borrowed: valid until `hit_frame` returns.
	rw: ^Frame_Query_Cx_Backend, // Borrowed: valid until `hit_frame` returns.
}

@(require_results)
frame_query_cx_evaluated :: proc(cx: ^Frame_Query_Cx) -> ^Evaluated_Layer {
	return cx.ro->evaluated()
}

@(require_results)
frame_query_cx_view :: proc(cx: ^Frame_Query_Cx) -> ^View {
	return cx.ro->view()
}

// Borrowed from the host, or in temp memory: valid until `hit_frame` returns.
@(require_results)
frame_query_cx_geometry :: proc(cx: ^Frame_Query_Cx) -> []Screen_Point {
	return cx.ro->geometry()
}

@(require_results)
frame_query_cx_has_ground :: proc(cx: ^Frame_Query_Cx) -> bool {
	return cx.ro->has_ground()
}

@(require_results)
frame_query_cx_ground_height :: proc(cx: ^Frame_Query_Cx, draw_id: Draw_Tile_Id, x: f32, y: f32) -> f32 {
	return cx.ro->ground_height(Tile_Id(draw_id), x, y)
}

@(require_results)
frame_query_cx_ground_visibility :: proc(
	cx: ^Frame_Query_Cx,
	draw_id: Draw_Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> f64 {
	return cx.ro->ground_visibility(Tile_Id(draw_id), x, y, elevation_m)
}

frame_query_cx_push_feature_json :: proc(cx: ^Frame_Query_Cx, geojson_feature: string) -> (err: Error) {
	return cx.rw->push_feature_json(geojson_feature)
}

frame_query_cx_push_point_feature :: proc(cx: ^Frame_Query_Cx, position: Lat_Lng) -> (err: Error) {
	return cx.rw->push_point_feature(position)
}

// Layer plugins and their instances

// A custom style layer type, as a typed table over the plugin type `P`, its
// instance type `I` and that instance's tile resources `R`. For a nil proc the
// host supplies the default.
//
// One `Layer_Plugin_Type` value is registered once per registry builder
// (either directly in `mln_engine`'s registry builder or over the C Plugin
// ABI via `mln_plugin_c`'s registry builder) and lives for the lifetime of
// the registered type. Its procs on `P` run on any thread, and on several at
// once.
Layer_Plugin_Type :: struct($P, $I, $R: typeid) {
	// The table of the plugin's instances.
	instance_type:       ^Layer_Instance_Type(I, R),
	// Returns the static layer descriptor (name, input, properties, terrain mode).
	desc:                proc(plugin: ^P) -> Layer_Desc,
	// Optional one-time initialization against `host` when this plugin is
	// registered (for example, registering shader `Program`s with
	// `host_create_program`). nil: does nothing.
	init:                proc(plugin: ^P, host: ^Host) -> Error,
	// Creates per-layer render state when a style adds a layer of this type.
	create_instance:     proc(plugin: ^P, evaluated: ^Evaluated_Layer) -> (instance: I, err: Error),
	// Optional tile fade-in duration in nanoseconds. nil: 0.
	tile_fade_ns:        proc(plugin: ^P, evaluated: ^Evaluated_Layer) -> u64,
	// Optional tile-worker geometry layout hook (required for
	// `Layer_Input.Geometry_Tiles` layers). nil: does nothing.
	build_tile_geometry: proc(plugin: ^P, cx: ^Tile_Build_Cx, out: ^Tile_Geometry_Builder) -> Error,
	// Decodes a fetched file into wire-native layout and draw data (`out`).
	// Runs once per `(kind, url)` on a worker (worker thread natively, Web
	// Worker in the browser). May queue host-decoded images via
	// `resource_builder_add_encoded_image`. nil: fails with
	// `error_unsupported("the layer type decodes no resources")`.
	decode_resource:     proc(plugin: ^P, cx: ^Resource_Decode_Cx, out: ^Resource_Builder) -> Error,
	// Optional query padding radius in pixels for worker-built tile geometry.
	// nil: 0.
	query_radius:        proc(plugin: ^P, geometry: ^Tile_Geometry, evaluated: ^Evaluated_Layer) -> f32,
	// nil when `P` owns nothing.
	destroy:             proc(plugin: ^P),
}

// The per-style-layer render-thread instance for a `Layer_Plugin_Type`, as a
// typed table over the instance type `I` and its tile resources `R`, created in
// `create_tile_resources`. For a nil proc the host supplies the default; only
// `evaluate` is required.
Layer_Instance_Type :: struct($I, $R: typeid) {
	// Evaluates render passes and repaint scheduling for the current frame.
	evaluate:               proc(instance: ^I, cx: ^Evaluate_Cx) -> Evaluation,
	// Optional per-frame update hook before tile resource creation / draw
	// preparation. nil: does nothing.
	update:                 proc(instance: ^I, cx: ^Update_Cx),
	// Optional per-tile GPU resource creation hook; `previous` is nil for
	// none. nil: creates none.
	create_tile_resources:  proc(instance: ^I, cx: ^Tile_Cx, previous: ^R) -> (resources: Maybe(R), err: Error),
	// Records draw calls for the current frame. nil: does nothing.
	prepare:                proc(instance: ^I, cx: ^Prepare_Cx(R), draws: ^Draws),
	// Tile-feature hit test for geometry layers. nil: `Hit_Miss`.
	hit:                    proc(instance: ^I, cx: ^Hit_Cx) -> Hit,
	// Frame-level hit test for sourceless (`Layer_Input.Frame`) layers. nil:
	// does nothing.
	hit_frame:              proc(instance: ^I, cx: ^Frame_Query_Cx),
	// Records raw backend GPU commands requested via `draws_lend`. nil: does
	// nothing.
	lend:                   proc(instance: ^I, params: ^Lend_Parameters),
	// nil when `I` owns nothing.
	destroy:                proc(instance: ^I),
	// nil when `R` owns nothing.
	destroy_tile_resources: proc(resources: ^R),
}
