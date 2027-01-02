package mln_ffi_plugin_abi

// The requests and replies in the binary form of `mln_wire`, for the calls that
// a plugin and its host make while a map runs.
//
// Bulk bytes (vertices, `u16` indexes, RGBA pixels, `[2]i16` rings, resource
// files, uniform blocks, GeoJSON features) travel in the call's `payload`, not
// in the message.
//
// A message that owns strings or arrays is a value tree on one allocator, which
// its `_clone` and `_destroy` take; `mln_wire`'s reads allocate it from
// `context.allocator`.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"

import "mln:support"
import mln_wire "mln:wire"

// A copy of `items` with each item copied by `clone_item`, all from
// `allocator`.
@(private)
dynamic_clone :: proc(
	items: ^[dynamic]$T,
	clone_item: proc(item: ^T, allocator: runtime.Allocator) -> T,
	allocator: runtime.Allocator,
) -> [dynamic]T {
	cloned := make([dynamic]T, 0, len(items), allocator)
	for &item in items {
		append(&cloned, clone_item(&item, allocator))
	}
	return cloned
}

// Frees each item with `destroy_item`, then `items`.
@(private)
dynamic_destroy :: proc(
	items: ^[dynamic]$T,
	destroy_item: proc(item: ^T, allocator: runtime.Allocator),
	allocator: runtime.Allocator,
) {
	for &item in items {
		destroy_item(&item, allocator)
	}
	delete(items^)
	items^ = nil
}

@(private)
dynamic_equal :: proc(a, b: ^[dynamic]$T, equal_item: proc(a, b: ^T) -> bool) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &item, i in a {
		if !equal_item(&item, &b[i]) {
			return false
		}
	}
	return true
}

// `strings.clone` for `dynamic_clone`.
@(private)
string_clone :: proc(self: ^string, allocator: runtime.Allocator) -> string {
	return strings.clone(self^, allocator)
}

// `delete` for `dynamic_destroy`.
@(private)
string_destroy :: proc(self: ^string, allocator: runtime.Allocator) {
	delete(self^, allocator)
	self^ = ""
}

@(private = "file")
maybe_string_clone :: proc(self: Maybe(string), allocator: runtime.Allocator) -> Maybe(string) {
	if text, ok := self.?; ok {
		return strings.clone(text, allocator)
	}
	return nil
}

// Shared value types

// derive(Wire)
Wire_Color :: struct {
	r: f32,
	g: f32,
	b: f32,
	a: f32,
}

// derive(Wire)
Wire_Vec2 :: struct {
	x: f32,
	y: f32,
}

// derive(Wire)
Wire_Lat_Lng :: struct {
	latitude:  f64,
	longitude: f64,
}

// derive(Wire)
Wire_Screen_Point :: struct {
	x: f64,
	y: f64,
}

// derive(Wire)
Wire_Point_I16 :: struct {
	x: i16,
	y: i16,
}

// derive(Wire)
Wire_Canonical_Tile_Id :: struct {
	z: u32,
	x: u32,
	y: u32,
}

// derive(Wire)
Wire_Tile_Id :: struct {
	overscaled_z: u32,
	wrap:         i32,
	canonical_z:  u32,
	canonical_x:  u32,
	canonical_y:  u32,
}

// derive(Wire)
Wire_Draw_Range :: struct {
	first_index:    u32,
	index_count:    u32,
	base_vertex:    i32,
	first_instance: u32,
	instance_count: u32,
}

// derive(Wire)
Wire_Projection_Ubo :: struct {
	matrix_:               [16]f32 `debug:"matrix"`,
	fallback_matrix:       [16]f32,
	tile_mercator_coords:  [4]f32,
	clipping_plane:        [4]f32,
	projection_transition: f32,
	depth_offset:          f32,
	translate:             [2]f32,
	anchor:                [4]f32,
	anchor_angles:         [4]f32,
}

// derive(Wire)
Wire_Collision_Shape_Kind :: union #no_nil {
	Wire_Collision_Shape_Kind_Box,
	Wire_Collision_Shape_Kind_Circle,
}
Wire_Collision_Shape_Kind_Box :: struct {
	min: Wire_Vec2,
	max: Wire_Vec2,
}
Wire_Collision_Shape_Kind_Circle :: struct {
	center: Wire_Vec2,
	radius: f32,
}

// derive(Wire)
Wire_Collision_Shape :: struct {
	kind:   Wire_Collision_Shape_Kind,
	placed: bool,
}

// derive(Wire)
Wire_Map_Mode :: enum {
	Continuous,
	Static,
	Tile,
}

// derive(Wire)
Wire_Projection_Variant :: enum {
	Mercator,
	Globe,
	Mercator_Standing,
	Globe_Standing,
}

// derive(Wire)
Wire_Alignment :: enum {
	Map,
	Viewport,
}

// derive(Wire)
Wire_Feature_Type :: enum {
	Unknown,
	Point,
	Line_String,
	Polygon,
}

// derive(Wire)
Wire_Feature_Id :: union #no_nil {
	u64,
	i64,
	string,
}

wire_feature_id_clone :: proc(self: ^Wire_Feature_Id, allocator := context.allocator) -> Wire_Feature_Id {
	#partial switch v in self {
	case string:
		return strings.clone(v, allocator)
	}
	return self^
}

wire_feature_id_destroy :: proc(self: ^Wire_Feature_Id, allocator := context.allocator) {
	#partial switch v in self {
	case string:
		delete(v, allocator)
	}
	self^ = {}
}

wire_feature_id_equal :: proc(a, b: ^Wire_Feature_Id) -> bool {
	return a^ == b^
}

// Hashes the index of the variant, then the value.
wire_feature_id_hash :: proc(self: ^Wire_Feature_Id, h: ^support.Hasher) {
	switch v in self {
	case u64:
		support.hasher_write_u64(h, 0)
		support.hasher_write_u64(h, v)
	case i64:
		support.hasher_write_u64(h, 1)
		support.hasher_write_u64(h, u64(v))
	case string:
		support.hasher_write_u64(h, 2)
		support.hasher_write_string(h, v)
	}
}

// derive(Wire)
Wire_Style_Image_Info :: struct {
	width:       u32,
	height:      u32,
	pixel_ratio: f32,
	sdf:         bool,
}

// derive(Wire)
Wire_Texture_Channel_Type :: enum {
	Unsigned_Byte,
	Half_Float,
	Float,
}

// derive(Wire)
Wire_Shared_Target_Info :: struct {
	width:        u32,
	height:       u32,
	channel_type: Wire_Texture_Channel_Type,
}

// derive(Wire)
Wire_Tile_Matrix :: enum {
	Main,
	Near_Clipped,
	Pixel_Aligned,
}

// derive(Wire)
Wire_Tile_Transform :: struct {
	translate:        [2]f32,
	translate_anchor: Wire_Alignment,
	matrix_:          Wire_Tile_Matrix `debug:"matrix"`,
	volume_depth:     bool,
	depth_setback:    f32,
}

// derive(Wire)
Wire_Light_Anchor :: enum {
	Map,
	Viewport,
}

// derive(Wire)
Wire_Ambient_Light :: struct {
	color:     Wire_Color,
	intensity: f32,
}

// derive(Wire)
Wire_Light_Info :: struct {
	anchor:    Wire_Light_Anchor,
	position:  [3]f32,
	color:     Wire_Color,
	intensity: f32,
	ambient:   Maybe(Wire_Ambient_Light),
}

// derive(Wire)
Wire_Collision_Item :: struct {
	anchor:         [2]f32,
	elevation:      f32,
	base_box_px:    [4]f32,
	sort_key:       f32,
	cross_tile_key: u64,
	feature_index:  u32,
}

// derive(Wire)
Wire_Placement_Item_State :: struct {
	opacity: f32,
	placed:  bool,
}

// derive(Wire)
Wire_Frame_Info :: struct {
	width:                       u32,
	height:                      u32,
	pixel_ratio:                 f32,
	pixel_scale:                 f64,
	pixels_to_gl_units:          [2]f32,
	camera_moving:               bool,
	terrain:                     bool,
	composites_with_frame_depth: bool,
	drape_lit:                   bool,
	has_ground:                  bool,
	time_point_ns:               Maybe(i64),
	placement_fade:              f32,
}

// derive(Wire)
Wire_View_Info :: struct {
	width:                     u32,
	height:                    u32,
	zoom:                      f64,
	integer_zoom:              u8,
	angle_rad:                 f64,
	pitch_rad:                 f64,
	camera_to_center_distance: f64,
	is_globe:                  bool,
	world_wraps:               bool,
	center:                    Wire_Lat_Lng,
	roll_rad:                  f64,
	fov_rad:                   f64,
}

// derive(Wire)
Wire_Ground_Frame :: struct {
	east:  Wire_Vec2,
	north: Wire_Vec2,
}

// derive(Wire)
Wire_Projected_Point :: struct {
	clip_x:                      f64,
	clip_y:                      f64,
	signed_distance_from_camera: f64,
	occluded:                    bool,
}

// derive(Wire)
Wire_Color_Mode :: enum {
	Alpha_Blended,
	Unblended,
	Additive,
	Disabled,
	Destination_Over,
}

// derive(Wire)
Wire_Cull_Face_Side :: enum {
	Back,
	Front,
	Front_And_Back,
}

// derive(Wire)
Wire_Cull_Face_Winding :: enum {
	Ccw,
	Cw,
}

// derive(Wire)
Wire_Cull_Face_Mode :: struct {
	enabled: bool,
	side:    Wire_Cull_Face_Side,
	winding: Wire_Cull_Face_Winding,
}

// derive(Wire)
Wire_Draw_Mode :: union #no_nil {
	Wire_Draw_Mode_Triangles,
	Wire_Draw_Mode_Triangle_Strip,
	Wire_Draw_Mode_Triangle_Fan,
	Wire_Draw_Mode_Lines,
	Wire_Draw_Mode_Line_Loop,
	Wire_Draw_Mode_Line_Strip,
	Wire_Draw_Mode_Points,
}
Wire_Draw_Mode_Triangles :: struct {}
Wire_Draw_Mode_Triangle_Strip :: struct {}
Wire_Draw_Mode_Triangle_Fan :: struct {}
Wire_Draw_Mode_Lines :: distinct f32
Wire_Draw_Mode_Line_Loop :: distinct f32
Wire_Draw_Mode_Line_Strip :: distinct f32
Wire_Draw_Mode_Points :: distinct f32

// derive(Wire)
Wire_Depth_Mode :: union #no_nil {
	Wire_Depth_Mode_Layer,
	Wire_Depth_Mode_Off,
	Wire_Depth_Mode_Volume,
}
Wire_Depth_Mode_Layer :: struct {
	sub_layer: u8,
	write:     bool,
}
Wire_Depth_Mode_Off :: struct {}
Wire_Depth_Mode_Volume :: struct {
	write: bool,
}

// derive(Wire)
Wire_Draw_Options :: struct {
	order:  i64,
	opaque: bool,
	depth:  Wire_Depth_Mode,
	clip:   bool,
}

// derive(Wire)
Wire_Texture_Format :: enum {
	Rgba8_Unorm,
	R8_Unorm,
	R16_Float,
	R32_Float,
	Rgba16_Float,
	Rgba32_Float,
}

// derive(Wire)
Wire_Texture_Filter :: enum {
	Nearest,
	Linear,
}

// derive(Wire)
Wire_Texture_Wrap :: enum {
	Clamp,
	Repeat,
}

// derive(Wire)
Wire_Sampler_State :: struct {
	filter:         Wire_Texture_Filter,
	wrap_u:         Wire_Texture_Wrap,
	wrap_v:         Wire_Texture_Wrap,
	max_anisotropy: u8,
	mipmapped:      bool,
}

// `mln_plugin_layer_blend`.
// derive(Wire)
Wire_Layer_Blend :: enum {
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

// derive(Wire)
Wire_Composite :: struct {
	opacity:     f32,
	blend:       Wire_Layer_Blend,
	frame_depth: bool,
}

// derive(Wire)
Wire_Image_Alpha :: enum {
	Premultiplied,
	Straight,
}

// derive(Wire)
Wire_Attribute_Format :: enum {
	Byte,
	Byte2,
	Byte3,
	Byte4,
	U_Byte,
	U_Byte2,
	U_Byte3,
	U_Byte4,
	Short,
	Short2,
	Short3,
	Short4,
	U_Short,
	U_Short2,
	U_Short3,
	U_Short4,
	Int,
	Int2,
	Int3,
	Int4,
	U_Int,
	U_Int2,
	U_Int3,
	U_Int4,
	Float,
	Float2,
	Float3,
	Float4,
	U_Byte4_Normalized,
}

// derive(Wire)
Wire_Property_Scope :: enum {
	Paint,
	Layout,
}

// derive(Wire)
Wire_Vertex_Attribute :: struct {
	name:   string, // Owned.
	format: Wire_Attribute_Format,
	offset: u32,
}

wire_vertex_attribute_clone :: proc(
	self: ^Wire_Vertex_Attribute,
	allocator := context.allocator,
) -> Wire_Vertex_Attribute {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

wire_vertex_attribute_destroy :: proc(self: ^Wire_Vertex_Attribute, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

wire_vertex_attribute_equal :: proc(a, b: ^Wire_Vertex_Attribute) -> bool {
	return a^ == b^
}

// derive(Wire)
Wire_Vertex_Binding :: struct {
	buffer_handle: u64,
	stride:        u32,
	first_vertex:  u32,
	attributes:    [dynamic]Wire_Vertex_Attribute, // Owned.
}

wire_vertex_binding_clone :: proc(self: ^Wire_Vertex_Binding, allocator := context.allocator) -> Wire_Vertex_Binding {
	cloned := self^
	cloned.attributes = dynamic_clone(&self.attributes, wire_vertex_attribute_clone, allocator)
	return cloned
}

wire_vertex_binding_destroy :: proc(self: ^Wire_Vertex_Binding, allocator := context.allocator) {
	dynamic_destroy(&self.attributes, wire_vertex_attribute_destroy, allocator)
	self^ = {}
}

wire_vertex_binding_equal :: proc(a, b: ^Wire_Vertex_Binding) -> bool {
	return(
		a.buffer_handle == b.buffer_handle &&
		a.stride == b.stride &&
		a.first_vertex == b.first_vertex &&
		dynamic_equal(&a.attributes, &b.attributes, wire_vertex_attribute_equal) \
	)
}

// derive(Wire)
Wire_Mesh_Desc :: struct {
	program_handle:          u64,
	projection_variant:      Wire_Projection_Variant,
	extra_defines:           [dynamic]string, // Owned.
	paint_attributes_handle: Maybe(u64),
	color_mode:              Wire_Color_Mode,
	cull_face_mode:          Wire_Cull_Face_Mode,
	draw_mode:               Wire_Draw_Mode,
	vertex_bindings:         [dynamic]Wire_Vertex_Binding, // Owned.
	vertex_count:            u32,
	instance_bindings:       [dynamic]Wire_Vertex_Binding, // Owned.
	indexes_handle:          u64,
	ranges:                  [dynamic]Wire_Draw_Range, // Owned.
	texture_handles:         [dynamic]Maybe(u64), // Owned.
}

wire_mesh_desc_clone :: proc(self: ^Wire_Mesh_Desc, allocator := context.allocator) -> Wire_Mesh_Desc {
	cloned := self^
	cloned.extra_defines = dynamic_clone(&self.extra_defines, string_clone, allocator)
	cloned.vertex_bindings = dynamic_clone(&self.vertex_bindings, wire_vertex_binding_clone, allocator)
	cloned.instance_bindings = dynamic_clone(&self.instance_bindings, wire_vertex_binding_clone, allocator)
	cloned.ranges = slice.clone_to_dynamic(self.ranges[:], allocator)
	cloned.texture_handles = slice.clone_to_dynamic(self.texture_handles[:], allocator)
	return cloned
}

wire_mesh_desc_destroy :: proc(self: ^Wire_Mesh_Desc, allocator := context.allocator) {
	dynamic_destroy(&self.extra_defines, string_destroy, allocator)
	dynamic_destroy(&self.vertex_bindings, wire_vertex_binding_destroy, allocator)
	dynamic_destroy(&self.instance_bindings, wire_vertex_binding_destroy, allocator)
	delete(self.ranges)
	delete(self.texture_handles)
	self^ = {}
}

wire_mesh_desc_equal :: proc(a, b: ^Wire_Mesh_Desc) -> bool {
	return(
		a.program_handle == b.program_handle &&
		a.projection_variant == b.projection_variant &&
		slice.equal(a.extra_defines[:], b.extra_defines[:]) &&
		a.paint_attributes_handle == b.paint_attributes_handle &&
		a.color_mode == b.color_mode &&
		a.cull_face_mode == b.cull_face_mode &&
		a.draw_mode == b.draw_mode &&
		dynamic_equal(&a.vertex_bindings, &b.vertex_bindings, wire_vertex_binding_equal) &&
		a.vertex_count == b.vertex_count &&
		dynamic_equal(&a.instance_bindings, &b.instance_bindings, wire_vertex_binding_equal) &&
		a.indexes_handle == b.indexes_handle &&
		slice.equal(a.ranges[:], b.ranges[:]) &&
		slice.equal(a.texture_handles[:], b.texture_handles[:]) \
	)
}

// derive(Wire)
Wire_Loaded_Feature_Info :: struct {
	feature_index: u32,
	feature_type:  Wire_Feature_Type,
	ring_count:    u32,
	id:            Maybe(Wire_Feature_Id), // Owned.
}

wire_loaded_feature_info_clone :: proc(
	self: ^Wire_Loaded_Feature_Info,
	allocator := context.allocator,
) -> Wire_Loaded_Feature_Info {
	cloned := self^
	if id, ok := &self.id.?; ok {
		cloned.id = wire_feature_id_clone(id, allocator)
	}
	return cloned
}

wire_loaded_feature_info_destroy :: proc(self: ^Wire_Loaded_Feature_Info, allocator := context.allocator) {
	if id, ok := &self.id.?; ok {
		wire_feature_id_destroy(id, allocator)
	}
	self^ = {}
}

wire_loaded_feature_info_equal :: proc(a, b: ^Wire_Loaded_Feature_Info) -> bool {
	return a^ == b^
}

// Generic small request / reply envelopes

// derive(Wire)
Name_Req :: struct {
	name: string, // Owned.
}

name_req_clone :: proc(self: ^Name_Req, allocator := context.allocator) -> Name_Req {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

name_req_destroy :: proc(self: ^Name_Req, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

name_req_equal :: proc(a, b: ^Name_Req) -> bool {
	return a^ == b^
}

// derive(Wire)
U32_Req :: struct {
	value: u32,
}

// derive(Wire)
U32_Reply :: struct {
	value: u32,
}

// derive(Wire)
Handle_Req :: struct {
	handle: u64,
}

// derive(Wire)
Bool_Reply :: struct {
	value: bool,
}

// derive(Wire)
String_Reply :: struct {
	value: string, // Owned.
}

string_reply_clone :: proc(self: ^String_Reply, allocator := context.allocator) -> String_Reply {
	cloned := self^
	cloned.value = strings.clone(self.value, allocator)
	return cloned
}

string_reply_destroy :: proc(self: ^String_Reply, allocator := context.allocator) {
	delete(self.value, allocator)
	self^ = {}
}

string_reply_equal :: proc(a, b: ^String_Reply) -> bool {
	return a^ == b^
}

// Guest-owned style extension member value reference returned by host lookups.
// derive(Wire)
Member_Value_Ref :: struct {
	registration_id: u64,
	value_handle:    u64,
}

// derive(Wire)
Optional_Member_Value_Reply :: struct {
	value: Maybe(Member_Value_Ref),
}

// derive(Wire)
Texture_Info_Reply :: struct {
	handle: u64,
	id:     u64,
}

// derive(Wire)
Mesh_Info_Reply :: struct {
	handle: u64,
	seq:    i64,
}

// derive(Wire)
Loaded_Resource_Meta :: struct {
	handle:       u64,
	id:           u64,
	buffer_count: u32,
	image_count:  u32,
}

// derive(Wire)
Decoded_Image_Meta :: struct {
	width:  u32,
	height: u32,
	alpha:  Wire_Image_Alpha,
}

// derive(Wire)
Raster_Tile_Meta :: struct {
	image_id: u64,
	width:    u32,
	height:   u32,
}

// derive(Wire)
Vertex_Stream_Info :: struct {
	count:  u32,
	stride: u32,
}

// Ground_Heights

// `Host_Op.Ground_Heights_Apply` (`payload` holds packed `[2]i16` centers).
// derive(Wire)
Ground_Heights_Apply_Req :: struct {
	mesh_handle:      u64,
	resources_handle: u64,
	frame_handle:     u64,
	tile_id:          Wire_Tile_Id,
	attribute_name:   string, // Owned.
}

ground_heights_apply_req_clone :: proc(
	self: ^Ground_Heights_Apply_Req,
	allocator := context.allocator,
) -> Ground_Heights_Apply_Req {
	cloned := self^
	cloned.attribute_name = strings.clone(self.attribute_name, allocator)
	return cloned
}

ground_heights_apply_req_destroy :: proc(self: ^Ground_Heights_Apply_Req, allocator := context.allocator) {
	delete(self.attribute_name, allocator)
	self^ = {}
}

ground_heights_apply_req_equal :: proc(a, b: ^Ground_Heights_Apply_Req) -> bool {
	return a^ == b^
}

// Evaluated_Layer & Evaluate_Cx

// derive(Wire)
Evaluated_Paint_Query :: union #no_nil {
	Evaluated_Paint_Query_Is_Constant,
	Evaluated_Paint_Query_F32,
	f32,
	Evaluated_Paint_Query_Bool,
	Evaluated_Paint_Query_Color,
	Wire_Color,
	Evaluated_Paint_Query_Vec2,
	Evaluated_Paint_Query_Lat_Lng,
	Evaluated_Paint_Query_Rotation_Degrees,
	Evaluated_Paint_Query_String,
	Evaluated_Paint_Query_Enum,
	// Keys currently present in a `Map` paint property, in sorted order.
	Evaluated_Paint_Query_Map_Keys,
	// Whether UTF-8 `payload` key in a `Map` paint property is absent or constant.
	Evaluated_Paint_Query_Map_Is_Constant,
	// Constant entry for UTF-8 `payload` key in a `Map` paint property.
	// Replies with `Property_Value_Reply_None` when absent or data-driven, or
	// the typed scalar variant otherwise.
	Layout_Value_Kind,
}
Evaluated_Paint_Query_Is_Constant :: struct {}
Evaluated_Paint_Query_F32 :: struct {}
Evaluated_Paint_Query_Bool :: struct {}
Evaluated_Paint_Query_Color :: struct {}
Evaluated_Paint_Query_Vec2 :: struct {}
Evaluated_Paint_Query_Lat_Lng :: struct {}
Evaluated_Paint_Query_Rotation_Degrees :: struct {}
Evaluated_Paint_Query_String :: struct {}
Evaluated_Paint_Query_Enum :: struct {}
Evaluated_Paint_Query_Map_Keys :: struct {}
Evaluated_Paint_Query_Map_Is_Constant :: struct {}

// `Host_Op.Evaluated_Layer_Paint`.
// derive(Wire)
Evaluated_Paint_Req :: struct {
	slot:  u32,
	query: Evaluated_Paint_Query,
}

// Unified typed property reply for `Evaluated_Layer`, `Tile_Build_Cx`, and
// `Hit_Cx`.
// derive(Wire)
Property_Value_Reply :: union #no_nil {
	bool,
	f32,
	Wire_Color,
	Wire_Vec2,
	Wire_Lat_Lng,
	string,
	u32,
	Property_Value_Reply_None,
	[dynamic]string,
}
Property_Value_Reply_None :: struct {}

property_value_reply_clone :: proc(
	self: ^Property_Value_Reply,
	allocator := context.allocator,
) -> Property_Value_Reply {
	#partial switch &v in self {
	case string:
		return strings.clone(v, allocator)
	case [dynamic]string:
		return dynamic_clone(&v, string_clone, allocator)
	}
	return self^
}

property_value_reply_destroy :: proc(self: ^Property_Value_Reply, allocator := context.allocator) {
	#partial switch &v in self {
	case string:
		delete(v, allocator)
	case [dynamic]string:
		dynamic_destroy(&v, string_destroy, allocator)
	}
	self^ = {}
}

property_value_reply_equal :: proc(a, b: ^Property_Value_Reply) -> bool {
	switch x in a {
	case bool:
		y := b.(bool) or_return
		return x == y
	case f32:
		y := b.(f32) or_return
		return x == y
	case Wire_Color:
		y := b.(Wire_Color) or_return
		return x == y
	case Wire_Vec2:
		y := b.(Wire_Vec2) or_return
		return x == y
	case Wire_Lat_Lng:
		y := b.(Wire_Lat_Lng) or_return
		return x == y
	case string:
		y := b.(string) or_return
		return x == y
	case u32:
		y := b.(u32) or_return
		return x == y
	case Property_Value_Reply_None:
		_, ok := b.(Property_Value_Reply_None)
		return ok
	case [dynamic]string:
		y := b.([dynamic]string) or_return
		return slice.equal(x[:], y[:])
	}
	return false
}

// derive(Wire)
Compiled_Expr_Value :: union #no_nil {
	f32,
	Wire_Color,
	Wire_Vec2,
}

// `Host_Op.Evaluate_Cx_Eval_Expr`.
// derive(Wire)
Eval_Compiled_Expr_Req :: struct {
	expr_handle: u64,
	fallback:    Compiled_Expr_Value,
}

// View & Frame

// `Host_Op.View_Project_Tile_Point`.
// derive(Wire)
Project_Tile_Point_Req :: struct {
	tile_id:     Wire_Tile_Id,
	x:           f64,
	y:           f64,
	elevation_m: f64,
}

// `Host_Op.View_Map_Aligned_Scale_At`.
// derive(Wire)
Tile_Point_F64_Req :: struct {
	tile_id: Wire_Tile_Id,
	x:       f64,
	y:       f64,
}

// `Host_Op.View_Tile_Unit_Translation`.
// derive(Wire)
Tile_Unit_Translation_Req :: struct {
	tile_id:   Wire_Tile_Id,
	translate: Wire_Vec2,
	anchor:    Wire_Alignment,
}

// `Host_Op.Frame_Info`.
// derive(Wire)
Frame_Meta_Reply :: struct {
	info:        Wire_Frame_Info,
	view_handle: u64,
	light:       Wire_Light_Info,
	shadow:      Maybe(Wire_Shadow_Frame),
}

// `Host_Op.Frame_Tile_Projection`.
// derive(Wire)
Tile_Projection_Req :: struct {
	tile_id:   Wire_Tile_Id,
	transform: Wire_Tile_Transform,
}

// `Host_Op.Frame_Camera_Relative_Projection`.
// derive(Wire)
Camera_Relative_Projection_Req :: struct {
	origin_world: [3]f64,
	volume_depth: bool,
}

// `Host_Op.Frame_Ground_Height` and `Host_Op.Frame_Query_Cx_Ground_Height`.
// derive(Wire)
Ground_Height_F32_Req :: struct {
	tile_id: Wire_Tile_Id,
	x:       f32,
	y:       f32,
}

// A frame's shadow parameters and affine receiver.
// derive(Wire)
Wire_Shadow_Frame :: struct {
	intensity:        f32,
	ground_darkening: f32,
	depth_bias:       f32,
	penumbra:         f32,
	texel_size:       f32,
	flat_z:           [4]f32,
	globe_rows:       [3][4]f32,
}

// The `Shadow_Tile_Receiver` of the plugin SDK
// (`Host_Op.Frame_Shadow_Tile_Receiver`).
// derive(Wire)
Wire_Shadow_Tile_Receiver :: struct {
	flat:  [4]f32,
	globe: [4]f32,
}

// Tile & Tile_Geometry

// `Host_Op.Tile_Info`.
// derive(Wire)
Tile_Info_Reply :: struct {
	id:                Wire_Tile_Id,
	draw_id:           Wire_Tile_Id,
	shadow_only:       bool,
	render_passes:     u32,
	data_passes:       u32,
	// Borrowed `Tile_Geometry` handle, or `0` if this tile has no geometry.
	geometry_handle:   u64,
	placement_version: u64,
}

// `Host_Op.Tile_Paint_Attributes`.
//
// A payload that isn't empty is a message of selected map keys, a list of slots
// (`u32`) with a key (`string`) each; an empty one selects the scalar bindings
// only.
// derive(Wire)
Tile_Paint_Attributes_Req :: struct {
	resources_handle: u64,
	evaluated_handle: u64,
}

// `Host_Op.Tile_Geometry_Info` (`payload` carries raw metadata bytes).
// derive(Wire)
Tile_Geometry_Info_Reply :: struct {
	vertex_streams: [dynamic]Vertex_Stream_Info, // Owned.
	index_counts:   [dynamic]u32, // Owned.
	draw_ranges:    [dynamic]Wire_Draw_Range, // Owned.
	max_elevation:  f32,
}

tile_geometry_info_reply_clone :: proc(
	self: ^Tile_Geometry_Info_Reply,
	allocator := context.allocator,
) -> Tile_Geometry_Info_Reply {
	cloned := self^
	cloned.vertex_streams = slice.clone_to_dynamic(self.vertex_streams[:], allocator)
	cloned.index_counts = slice.clone_to_dynamic(self.index_counts[:], allocator)
	cloned.draw_ranges = slice.clone_to_dynamic(self.draw_ranges[:], allocator)
	return cloned
}

tile_geometry_info_reply_destroy :: proc(self: ^Tile_Geometry_Info_Reply, allocator := context.allocator) {
	delete(self.vertex_streams)
	delete(self.index_counts)
	delete(self.draw_ranges)
	self^ = {}
}

tile_geometry_info_reply_equal :: proc(a, b: ^Tile_Geometry_Info_Reply) -> bool {
	return(
		slice.equal(a.vertex_streams[:], b.vertex_streams[:]) &&
		slice.equal(a.index_counts[:], b.index_counts[:]) &&
		slice.equal(a.draw_ranges[:], b.draw_ranges[:]) &&
		a.max_elevation == b.max_elevation \
	)
}

// `Host_Op.Tile_Geometry_Binder_Interpolation_Factor`.
//
// A payload that isn't empty is a map key, as the message of a `string`; an
// empty one asks for the scalar binder.
// derive(Wire)
Binder_Interp_Req :: struct {
	layer_id:   string, // Owned.
	paint_slot: u32,
	zoom:       f32,
}

binder_interp_req_clone :: proc(self: ^Binder_Interp_Req, allocator := context.allocator) -> Binder_Interp_Req {
	cloned := self^
	cloned.layer_id = strings.clone(self.layer_id, allocator)
	return cloned
}

binder_interp_req_destroy :: proc(self: ^Binder_Interp_Req, allocator := context.allocator) {
	delete(self.layer_id, allocator)
	self^ = {}
}

binder_interp_req_equal :: proc(a, b: ^Binder_Interp_Req) -> bool {
	return a^ == b^
}

// `Host_Op.Tile_Geometry_Binder_Statistics_Max_F32`.
// derive(Wire)
Binder_Stats_Req :: struct {
	layer_id:   string, // Owned.
	paint_slot: u32,
}

binder_stats_req_clone :: proc(self: ^Binder_Stats_Req, allocator := context.allocator) -> Binder_Stats_Req {
	cloned := self^
	cloned.layer_id = strings.clone(self.layer_id, allocator)
	return cloned
}

binder_stats_req_destroy :: proc(self: ^Binder_Stats_Req, allocator := context.allocator) {
	delete(self.layer_id, allocator)
	self^ = {}
}

binder_stats_req_equal :: proc(a, b: ^Binder_Stats_Req) -> bool {
	return a^ == b^
}

// Update_Cx & Prepare_Cx

// `Host_Op.Update_Cx_Info`.
// derive(Wire)
Update_Cx_Info_Reply :: struct {
	source_max_zoom: Maybe(u8),
	tile_handles:    [dynamic]u64, // Owned.
}

update_cx_info_reply_clone :: proc(
	self: ^Update_Cx_Info_Reply,
	allocator := context.allocator,
) -> Update_Cx_Info_Reply {
	cloned := self^
	cloned.tile_handles = slice.clone_to_dynamic(self.tile_handles[:], allocator)
	return cloned
}

update_cx_info_reply_destroy :: proc(self: ^Update_Cx_Info_Reply, allocator := context.allocator) {
	delete(self.tile_handles)
	self^ = {}
}

update_cx_info_reply_equal :: proc(a, b: ^Update_Cx_Info_Reply) -> bool {
	return a.source_max_zoom == b.source_max_zoom && slice.equal(a.tile_handles[:], b.tile_handles[:])
}

// `Host_Op.Prepare_Cx_Info`.
// derive(Wire)
Prepare_Cx_Info_Reply :: struct {
	resources_handle:    u64,
	tile_handles:        [dynamic]u64, // Owned.
	picked_tiles:        [dynamic]Wire_Tile_Id, // Owned.
	destination:         Wire_Shared_Target_Info,
	style_image_version: u64,
}

prepare_cx_info_reply_clone :: proc(
	self: ^Prepare_Cx_Info_Reply,
	allocator := context.allocator,
) -> Prepare_Cx_Info_Reply {
	cloned := self^
	cloned.tile_handles = slice.clone_to_dynamic(self.tile_handles[:], allocator)
	cloned.picked_tiles = slice.clone_to_dynamic(self.picked_tiles[:], allocator)
	return cloned
}

prepare_cx_info_reply_destroy :: proc(self: ^Prepare_Cx_Info_Reply, allocator := context.allocator) {
	delete(self.tile_handles)
	delete(self.picked_tiles)
	self^ = {}
}

prepare_cx_info_reply_equal :: proc(a, b: ^Prepare_Cx_Info_Reply) -> bool {
	return(
		a.resources_handle == b.resources_handle &&
		slice.equal(a.tile_handles[:], b.tile_handles[:]) &&
		slice.equal(a.picked_tiles[:], b.picked_tiles[:]) &&
		a.destination == b.destination &&
		a.style_image_version == b.style_image_version \
	)
}

// `Host_Op.Prepare_Cx_Style_Image`.
// derive(Wire)
Style_Image_Req :: struct {
	name:           string, // Owned.
	include_pixels: bool,
}

style_image_req_clone :: proc(self: ^Style_Image_Req, allocator := context.allocator) -> Style_Image_Req {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

style_image_req_destroy :: proc(self: ^Style_Image_Req, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

style_image_req_equal :: proc(a, b: ^Style_Image_Req) -> bool {
	return a^ == b^
}

// Tile_Build_Cx & Tile_Geometry_Builder

// `Host_Op.Tile_Build_Cx_Info`.
// derive(Wire)
Tile_Build_Cx_Info_Reply :: struct {
	tile_id:       Wire_Tile_Id,
	zoom:          f64,
	mode:          Wire_Map_Mode,
	pixel_ratio:   f32,
	first_load:    bool,
	feature_count: u32,
	layer_handles: [dynamic]u64, // Owned.
}

tile_build_cx_info_reply_clone :: proc(
	self: ^Tile_Build_Cx_Info_Reply,
	allocator := context.allocator,
) -> Tile_Build_Cx_Info_Reply {
	cloned := self^
	cloned.layer_handles = slice.clone_to_dynamic(self.layer_handles[:], allocator)
	return cloned
}

tile_build_cx_info_reply_destroy :: proc(self: ^Tile_Build_Cx_Info_Reply, allocator := context.allocator) {
	delete(self.layer_handles)
	self^ = {}
}

tile_build_cx_info_reply_equal :: proc(a, b: ^Tile_Build_Cx_Info_Reply) -> bool {
	return(
		a.tile_id == b.tile_id &&
		a.zoom == b.zoom &&
		a.mode == b.mode &&
		a.pixel_ratio == b.pixel_ratio &&
		a.first_load == b.first_load &&
		a.feature_count == b.feature_count &&
		slice.equal(a.layer_handles[:], b.layer_handles[:]) \
	)
}

// derive(Wire)
Layout_Value_Kind :: enum {
	F32,
	Bool,
	Color,
	Vec2,
	Lat_Lng,
	Rotation_Degrees,
	String,
	Enum,
}

// `Host_Op.Tile_Build_Cx_Eval_Layout`.
// derive(Wire)
Tile_Build_Eval_Layout_Req :: struct {
	layer_index:         u32,
	layout_slot:         u32,
	for_current_feature: bool,
	kind:                Layout_Value_Kind,
}

// `Host_Op.Tile_Build_Cx_Eval_Draw_Resource` and
// `Host_Op.Tile_Build_Cx_Eval_Layout_Resource`.
// derive(Wire)
Tile_Build_Resource_Req :: struct {
	layer_index:         u32,
	layout_slot:         u32,
	for_current_feature: bool,
}

// `Host_Op.Tile_Geom_Builder_Add_Vertices` (`payload` carries raw vertex bytes).
// derive(Wire)
Add_Vertices_Req :: struct {
	vertex_count: u32,
	stride:       u32,
}

// Resources & Draws

// `Host_Op.Resources_Create_Vertices` (`payload` carries raw vertex bytes).
// derive(Wire)
Create_Vertices_Req :: struct {
	vertex_count: u32,
	stride:       u32,
	dynamic_:     bool `debug:"dynamic"`,
}

// `Host_Op.Resources_Create_Texture`.
// derive(Wire)
Create_Texture_Req :: struct {
	format:  Wire_Texture_Format,
	sampler: Wire_Sampler_State,
}

// `Host_Op.Resources_Write_Texture` (`payload` carries raw texel bytes).
// derive(Wire)
Write_Texture_Req :: struct {
	texture_handle: u64,
	x:              u32,
	y:              u32,
	width:          u32,
	height:         u32,
	is_region:      bool,
}

// `Host_Op.Resources_Create_Target`.
// derive(Wire)
Create_Target_Req :: struct {
	width:        u32,
	height:       u32,
	channel_type: Wire_Texture_Channel_Type,
	clear_color:  Wire_Color,
}

// `Host_Op.Resources_Target_Set_Size`.
// derive(Wire)
Target_Set_Size_Req :: struct {
	target_handle: u64,
	width:         u32,
	height:        u32,
}

// `Host_Op.Resources_Mesh_Set_Texture`.
// derive(Wire)
Mesh_Set_Texture_Req :: struct {
	mesh_handle:    u64,
	slot:           u32,
	texture_handle: Maybe(u64),
}

// `Host_Op.Resources_Mesh_Set_Sampler`.
// derive(Wire)
Mesh_Set_Sampler_Req :: struct {
	mesh_handle: u64,
	slot:        u32,
	sampler:     Wire_Sampler_State,
}

// `Host_Op.Resources_Mesh_Set_Paint`.
// derive(Wire)
Mesh_Set_Paint_Req :: struct {
	mesh_handle:  u64,
	paint_handle: u64,
}

// `Host_Op.Resources_Mesh_Bind_Vertices`.
// derive(Wire)
Mesh_Bind_Vertices_Req :: struct {
	mesh_handle: u64,
	binding:     Wire_Vertex_Binding, // Owned.
}

mesh_bind_vertices_req_clone :: proc(
	self: ^Mesh_Bind_Vertices_Req,
	allocator := context.allocator,
) -> Mesh_Bind_Vertices_Req {
	cloned := self^
	cloned.binding = wire_vertex_binding_clone(&self.binding, allocator)
	return cloned
}

mesh_bind_vertices_req_destroy :: proc(self: ^Mesh_Bind_Vertices_Req, allocator := context.allocator) {
	wire_vertex_binding_destroy(&self.binding, allocator)
	self^ = {}
}

mesh_bind_vertices_req_equal :: proc(a, b: ^Mesh_Bind_Vertices_Req) -> bool {
	return a.mesh_handle == b.mesh_handle && wire_vertex_binding_equal(&a.binding, &b.binding)
}

// derive(Wire)
Tile_Draw_At :: struct {
	tile_id:    Wire_Tile_Id,
	projection: Wire_Projection_Ubo,
}

// The `target_handle` that selects the depth-only draws of shadow casters. The
// handle of an offscreen target is never 0.
SHADOW_DRAW_GROUP :: u64(0)

// `Host_Op.Draws_Push` (`payload` carries concatenated block bytes described by
// `block_lengths`).
// derive(Wire)
Draws_Push_Req :: struct {
	target_handle: Maybe(u64),
	mesh_handle:   u64,
	tile:          Maybe(Tile_Draw_At),
	options:       Wire_Draw_Options,
	block_lengths: [dynamic]u32, // Owned.
}

draws_push_req_clone :: proc(self: ^Draws_Push_Req, allocator := context.allocator) -> Draws_Push_Req {
	cloned := self^
	cloned.block_lengths = slice.clone_to_dynamic(self.block_lengths[:], allocator)
	return cloned
}

draws_push_req_destroy :: proc(self: ^Draws_Push_Req, allocator := context.allocator) {
	delete(self.block_lengths)
	self^ = {}
}

draws_push_req_equal :: proc(a, b: ^Draws_Push_Req) -> bool {
	return(
		a.target_handle == b.target_handle &&
		a.mesh_handle == b.mesh_handle &&
		a.tile == b.tile &&
		a.options == b.options &&
		slice.equal(a.block_lengths[:], b.block_lengths[:]) \
	)
}

// `Host_Op.Draws_Set_Block` (`payload` carries raw uniform block bytes).
// derive(Wire)
Draws_Set_Block_Req :: struct {
	target_handle:  Maybe(u64),
	program_handle: u64,
	buffer_name:    string, // Owned.
}

draws_set_block_req_clone :: proc(self: ^Draws_Set_Block_Req, allocator := context.allocator) -> Draws_Set_Block_Req {
	cloned := self^
	cloned.buffer_name = strings.clone(self.buffer_name, allocator)
	return cloned
}

draws_set_block_req_destroy :: proc(self: ^Draws_Set_Block_Req, allocator := context.allocator) {
	delete(self.buffer_name, allocator)
	self^ = {}
}

draws_set_block_req_equal :: proc(a, b: ^Draws_Set_Block_Req) -> bool {
	return a^ == b^
}

// `Host_Op.Draws_Set_Composite`.
// derive(Wire)
Draws_Set_Composite_Req :: struct {
	target_handle: Maybe(u64),
	composite:     Maybe(Wire_Composite),
}

// Queries (Hit_Cx & Frame_Query_Cx)

// `Host_Op.Hit_Cx_Info`.
// derive(Wire)
Hit_Cx_Info_Reply :: struct {
	evaluated_handle:     u64,
	view_handle:          u64,
	tile_id:              Wire_Tile_Id,
	pixels_to_tile_units: f32,
	has_ground:           bool,
	query_geometry:       [dynamic]Wire_Point_I16, // Owned.
	screen_geometry:      [dynamic]Wire_Screen_Point, // Owned.
	feature_ring_count:   u32,
}

hit_cx_info_reply_clone :: proc(self: ^Hit_Cx_Info_Reply, allocator := context.allocator) -> Hit_Cx_Info_Reply {
	cloned := self^
	cloned.query_geometry = slice.clone_to_dynamic(self.query_geometry[:], allocator)
	cloned.screen_geometry = slice.clone_to_dynamic(self.screen_geometry[:], allocator)
	return cloned
}

hit_cx_info_reply_destroy :: proc(self: ^Hit_Cx_Info_Reply, allocator := context.allocator) {
	delete(self.query_geometry)
	delete(self.screen_geometry)
	self^ = {}
}

hit_cx_info_reply_equal :: proc(a, b: ^Hit_Cx_Info_Reply) -> bool {
	return(
		a.evaluated_handle == b.evaluated_handle &&
		a.view_handle == b.view_handle &&
		a.tile_id == b.tile_id &&
		a.pixels_to_tile_units == b.pixels_to_tile_units &&
		a.has_ground == b.has_ground &&
		slice.equal(a.query_geometry[:], b.query_geometry[:]) &&
		slice.equal(a.screen_geometry[:], b.screen_geometry[:]) &&
		a.feature_ring_count == b.feature_ring_count \
	)
}

// derive(Wire)
Hit_Value_Kind :: enum {
	F32,
	Bool,
	Color,
	Vec2,
	Rotation_Degrees,
	Enum,
	String,
}

// `Host_Op.Hit_Cx_Eval_Property`.
// derive(Wire)
Hit_Eval_Property_Req :: struct {
	scope: Wire_Property_Scope,
	slot:  u32,
	kind:  Hit_Value_Kind,
}

// `Host_Op.Hit_Cx_Translated_Query_Geometry`.
// derive(Wire)
Hit_Translated_Geometry_Req :: struct {
	translate: Wire_Vec2,
	anchor:    Wire_Alignment,
}

// `Host_Op.Hit_Cx_Plane_Geometry`.
// derive(Wire)
Hit_Plane_Geometry_Req :: struct {
	elevation_m: f64,
	translate:   Wire_Vec2,
	anchor:      Wire_Alignment,
}

// `Host_Op.Hit_Cx_Viewport_Point` and `Host_Op.Hit_Cx_Shows`.
// derive(Wire)
Hit_Point3_Req :: struct {
	x:           f64,
	y:           f64,
	elevation_m: f64,
}

// `Host_Op.Hit_Cx_Pitch_Scaled_Size`.
// derive(Wire)
Hit_Pitch_Scaled_Size_Req :: struct {
	size:            f32,
	point:           Wire_Point_I16,
	elevation_m:     f64,
	pitch_scale:     Wire_Alignment,
	pitch_alignment: Wire_Alignment,
}

// `Host_Op.Frame_Query_Cx_Info`.
// derive(Wire)
Frame_Query_Cx_Info_Reply :: struct {
	evaluated_handle: u64,
	view_handle:      u64,
	has_ground:       bool,
	geometry:         [dynamic]Wire_Screen_Point, // Owned.
}

frame_query_cx_info_reply_clone :: proc(
	self: ^Frame_Query_Cx_Info_Reply,
	allocator := context.allocator,
) -> Frame_Query_Cx_Info_Reply {
	cloned := self^
	cloned.geometry = slice.clone_to_dynamic(self.geometry[:], allocator)
	return cloned
}

frame_query_cx_info_reply_destroy :: proc(self: ^Frame_Query_Cx_Info_Reply, allocator := context.allocator) {
	delete(self.geometry)
	self^ = {}
}

frame_query_cx_info_reply_equal :: proc(a, b: ^Frame_Query_Cx_Info_Reply) -> bool {
	return(
		a.evaluated_handle == b.evaluated_handle &&
		a.view_handle == b.view_handle &&
		a.has_ground == b.has_ground &&
		slice.equal(a.geometry[:], b.geometry[:]) \
	)
}

// `Host_Op.Frame_Query_Cx_Ground_Visibility`.
// derive(Wire)
Ground_Visibility_Req :: struct {
	tile_id:     Wire_Tile_Id,
	x:           f64,
	y:           f64,
	elevation_m: f64,
}

// Style extensions (Expr_Compile_Cx, Style_View)

// derive(Wire)
Compiled_Expr_Kind :: enum {
	F32,
	Color,
	Vec2,
}

// `Host_Op.Expr_Compile` (`payload` carries UTF-8 JSON expression bytes).
// derive(Wire)
Expr_Compile_Req :: struct {
	kind: Compiled_Expr_Kind,
}

// `Host_Op.Style_View_Layer_Member`.
// derive(Wire)
Style_View_Layer_Member_Req :: struct {
	layer_index: u32,
	name:        string, // Owned.
}

style_view_layer_member_req_clone :: proc(
	self: ^Style_View_Layer_Member_Req,
	allocator := context.allocator,
) -> Style_View_Layer_Member_Req {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

style_view_layer_member_req_destroy :: proc(self: ^Style_View_Layer_Member_Req, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

style_view_layer_member_req_equal :: proc(a, b: ^Style_View_Layer_Member_Req) -> bool {
	return a^ == b^
}

// Per-layer metadata returned by `Host_Op.Style_View_Layer_Infos`.
// derive(Wire)
Style_View_Layer_Info :: struct {
	id:           string, // Owned.
	layer_type:   string, // Owned.
	source:       Maybe(string), // Owned.
	source_layer: Maybe(string), // Owned.
	visible:      bool,
	min_zoom:     f32,
	max_zoom:     f32,
}

style_view_layer_info_clone :: proc(
	self: ^Style_View_Layer_Info,
	allocator := context.allocator,
) -> Style_View_Layer_Info {
	cloned := self^
	cloned.id = strings.clone(self.id, allocator)
	cloned.layer_type = strings.clone(self.layer_type, allocator)
	cloned.source = maybe_string_clone(self.source, allocator)
	cloned.source_layer = maybe_string_clone(self.source_layer, allocator)
	return cloned
}

style_view_layer_info_destroy :: proc(self: ^Style_View_Layer_Info, allocator := context.allocator) {
	delete(self.id, allocator)
	delete(self.layer_type, allocator)
	delete(self.source.? or_else "", allocator)
	delete(self.source_layer.? or_else "", allocator)
	self^ = {}
}

style_view_layer_info_equal :: proc(a, b: ^Style_View_Layer_Info) -> bool {
	return a^ == b^
}

// How a feature transform behaves when its auxiliary source has zero features.
// derive(Wire)
Wire_Empty_Aux :: enum {
	Pass_Through,
	Run,
}

// Auxiliary source attachment inside `Host_Op.Transform_Plan_Attach`.
// derive(Wire)
Wire_Transform_Aux :: union #no_nil {
	Wire_Transform_Aux_None,
	string,
	Wire_Transform_Aux_Source,
}
Wire_Transform_Aux_None :: struct {}
Wire_Transform_Aux_Source :: struct {
	source:       string, // Owned.
	source_layer: string, // Owned.
}

wire_transform_aux_clone :: proc(self: ^Wire_Transform_Aux, allocator := context.allocator) -> Wire_Transform_Aux {
	#partial switch v in self {
	case string:
		return strings.clone(v, allocator)
	case Wire_Transform_Aux_Source:
		return Wire_Transform_Aux_Source {
			source = strings.clone(v.source, allocator),
			source_layer = strings.clone(v.source_layer, allocator),
		}
	}
	return self^
}

wire_transform_aux_destroy :: proc(self: ^Wire_Transform_Aux, allocator := context.allocator) {
	#partial switch v in self {
	case string:
		delete(v, allocator)
	case Wire_Transform_Aux_Source:
		delete(v.source, allocator)
		delete(v.source_layer, allocator)
	}
	self^ = {}
}

wire_transform_aux_equal :: proc(a, b: ^Wire_Transform_Aux) -> bool {
	return a^ == b^
}

// `Host_Op.Transform_Plan_Attach` (`payload` carries raw `config` bytes).
// derive(Wire)
Transform_Plan_Attach_Req :: struct {
	target_layer: string, // Owned.
	aux:          Wire_Transform_Aux, // Owned.
	empty_aux:    Wire_Empty_Aux,
}

transform_plan_attach_req_clone :: proc(
	self: ^Transform_Plan_Attach_Req,
	allocator := context.allocator,
) -> Transform_Plan_Attach_Req {
	cloned := self^
	cloned.target_layer = strings.clone(self.target_layer, allocator)
	cloned.aux = wire_transform_aux_clone(&self.aux, allocator)
	return cloned
}

transform_plan_attach_req_destroy :: proc(self: ^Transform_Plan_Attach_Req, allocator := context.allocator) {
	delete(self.target_layer, allocator)
	wire_transform_aux_destroy(&self.aux, allocator)
	self^ = {}
}

transform_plan_attach_req_equal :: proc(a, b: ^Transform_Plan_Attach_Req) -> bool {
	return a^ == b^
}

// `Host_Op.Transform_Cx_Info` (`payload` carries raw `config` bytes).
// derive(Wire)
Transform_Cx_Info_Reply :: struct {
	tile_id:           Wire_Tile_Id,
	zoom:              f64,
	feature_count:     u32,
	aux_feature_count: u32,
}

// Reply for `Host_Op.Transform_Cx_Load_Feature` and
// `Host_Op.Transform_Cx_Load_Aux_Feature`.
// derive(Wire)
Wire_Transform_Feature_Info :: struct {
	feature_index: u32,
	feature_type:  Wire_Feature_Type,
	ring_count:    u32,
	id:            Maybe(Wire_Feature_Id), // Owned.
	bounds:        Maybe([4]i16),
}

wire_transform_feature_info_clone :: proc(
	self: ^Wire_Transform_Feature_Info,
	allocator := context.allocator,
) -> Wire_Transform_Feature_Info {
	cloned := self^
	if id, ok := &self.id.?; ok {
		cloned.id = wire_feature_id_clone(id, allocator)
	}
	return cloned
}

wire_transform_feature_info_destroy :: proc(self: ^Wire_Transform_Feature_Info, allocator := context.allocator) {
	if id, ok := &self.id.?; ok {
		wire_feature_id_destroy(id, allocator)
	}
	self^ = {}
}

wire_transform_feature_info_equal :: proc(a, b: ^Wire_Transform_Feature_Info) -> bool {
	return a^ == b^
}

// `Host_Op.Transform_Builder_Replace_Geometry` (`payload` carries packed
// little-endian `[2]i16` vertices across all rings in order).
// derive(Wire)
Transform_Builder_Replace_Geometry_Req :: struct {
	feature_index: u32,
	feature_type:  Wire_Feature_Type,
	ring_lengths:  [dynamic]u32, // Owned.
}

transform_builder_replace_geometry_req_clone :: proc(
	self: ^Transform_Builder_Replace_Geometry_Req,
	allocator := context.allocator,
) -> Transform_Builder_Replace_Geometry_Req {
	cloned := self^
	cloned.ring_lengths = slice.clone_to_dynamic(self.ring_lengths[:], allocator)
	return cloned
}

transform_builder_replace_geometry_req_destroy :: proc(
	self: ^Transform_Builder_Replace_Geometry_Req,
	allocator := context.allocator,
) {
	delete(self.ring_lengths)
	self^ = {}
}

transform_builder_replace_geometry_req_equal :: proc(a, b: ^Transform_Builder_Replace_Geometry_Req) -> bool {
	return(
		a.feature_index == b.feature_index &&
		a.feature_type == b.feature_type &&
		slice.equal(a.ring_lengths[:], b.ring_lengths[:]) \
	)
}

// Guest callback wire messages

// `Guest_Op.Layer_Decode_Resource` (`payload` carries raw resource file bytes).
// derive(Wire)
Decode_Resource_Req :: struct {
	kind:           u32,
	url:            string, // Owned.
	builder_handle: u64,
}

decode_resource_req_clone :: proc(self: ^Decode_Resource_Req, allocator := context.allocator) -> Decode_Resource_Req {
	cloned := self^
	cloned.url = strings.clone(self.url, allocator)
	return cloned
}

decode_resource_req_destroy :: proc(self: ^Decode_Resource_Req, allocator := context.allocator) {
	delete(self.url, allocator)
	self^ = {}
}

decode_resource_req_equal :: proc(a, b: ^Decode_Resource_Req) -> bool {
	return a^ == b^
}

// `Guest_Op.Layer_Hit` reply.
// derive(Wire)
Layer_Hit_Reply :: union #no_nil {
	Layer_Hit_Reply_Miss,
	Layer_Hit_Reply_In_Place,
	f64,
}
Layer_Hit_Reply_Miss :: struct {}
Layer_Hit_Reply_In_Place :: struct {}

// Camera context inside `Guest_Op.Expr_Eval`.
// derive(Wire)
Wire_Expr_Camera :: struct {
	zoom:             f64,
	bearing:          f64,
	pitch:            f64,
	roll:             f64,
	field_of_view:    f64,
	center:           Wire_Lat_Lng,
	center_altitude:  f64,
	viewport_width:   f64,
	viewport_height:  f64,
	meters_per_pixel: f64,
	is_globe:         bool,
}

// Evaluated argument inside `Guest_Op.Expr_Eval`.
// derive(Wire)
Wire_Expr_Arg :: union #no_nil {
	Wire_Expr_Arg_Null,
	bool,
	f64,
	Wire_Expr_Arg_String,
	Wire_Color,
	Wire_Expr_Arg_Array_Json,
	Wire_Expr_Arg_Object_Json,
}
Wire_Expr_Arg_Null :: struct {}
Wire_Expr_Arg_String :: distinct string
Wire_Expr_Arg_Array_Json :: distinct string
Wire_Expr_Arg_Object_Json :: distinct string

wire_expr_arg_clone :: proc(self: ^Wire_Expr_Arg, allocator := context.allocator) -> Wire_Expr_Arg {
	#partial switch v in self {
	case Wire_Expr_Arg_String:
		return Wire_Expr_Arg_String(strings.clone(string(v), allocator))
	case Wire_Expr_Arg_Array_Json:
		return Wire_Expr_Arg_Array_Json(strings.clone(string(v), allocator))
	case Wire_Expr_Arg_Object_Json:
		return Wire_Expr_Arg_Object_Json(strings.clone(string(v), allocator))
	}
	return self^
}

wire_expr_arg_destroy :: proc(self: ^Wire_Expr_Arg, allocator := context.allocator) {
	#partial switch v in self {
	case Wire_Expr_Arg_String:
		delete(string(v), allocator)
	case Wire_Expr_Arg_Array_Json:
		delete(string(v), allocator)
	case Wire_Expr_Arg_Object_Json:
		delete(string(v), allocator)
	}
	self^ = {}
}

wire_expr_arg_equal :: proc(a, b: ^Wire_Expr_Arg) -> bool {
	return a^ == b^
}

// `Guest_Op.Expr_Eval` request.
// derive(Wire)
Expr_Eval_Req :: struct {
	overload_index: u32,
	args:           [dynamic]Wire_Expr_Arg, // Owned.
	camera:         Maybe(Wire_Expr_Camera),
	tile:           Maybe(Wire_Canonical_Tile_Id),
}

expr_eval_req_clone :: proc(self: ^Expr_Eval_Req, allocator := context.allocator) -> Expr_Eval_Req {
	cloned := self^
	cloned.args = dynamic_clone(&self.args, wire_expr_arg_clone, allocator)
	return cloned
}

expr_eval_req_destroy :: proc(self: ^Expr_Eval_Req, allocator := context.allocator) {
	dynamic_destroy(&self.args, wire_expr_arg_destroy, allocator)
	self^ = {}
}

expr_eval_req_equal :: proc(a, b: ^Expr_Eval_Req) -> bool {
	return(
		a.overload_index == b.overload_index &&
		dynamic_equal(&a.args, &b.args, wire_expr_arg_equal) &&
		a.camera == b.camera &&
		a.tile == b.tile \
	)
}

// Value returned by `Guest_Op.Expr_Eval`.
// derive(Wire)
Wire_Expr_Value :: union #no_nil {
	Wire_Expr_Value_Null,
	bool,
	f64,
	Wire_Expr_Value_String,
	Wire_Color,
	Wire_Expr_Value_Json,
}
Wire_Expr_Value_Null :: struct {}
Wire_Expr_Value_String :: distinct string
Wire_Expr_Value_Json :: distinct string

wire_expr_value_clone :: proc(self: ^Wire_Expr_Value, allocator := context.allocator) -> Wire_Expr_Value {
	#partial switch v in self {
	case Wire_Expr_Value_String:
		return Wire_Expr_Value_String(strings.clone(string(v), allocator))
	case Wire_Expr_Value_Json:
		return Wire_Expr_Value_Json(strings.clone(string(v), allocator))
	}
	return self^
}

wire_expr_value_destroy :: proc(self: ^Wire_Expr_Value, allocator := context.allocator) {
	#partial switch v in self {
	case Wire_Expr_Value_String:
		delete(string(v), allocator)
	case Wire_Expr_Value_Json:
		delete(string(v), allocator)
	}
	self^ = {}
}

wire_expr_value_equal :: proc(a, b: ^Wire_Expr_Value) -> bool {
	return a^ == b^
}

// `Guest_Op.Expr_Eval` reply.
// derive(Wire)
Expr_Eval_Reply :: union #no_nil {
	Expr_Eval_Reply_Ok,
	string,
}
Expr_Eval_Reply_Ok :: distinct Wire_Expr_Value

expr_eval_reply_clone :: proc(self: ^Expr_Eval_Reply, allocator := context.allocator) -> Expr_Eval_Reply {
	switch &v in self {
	case Expr_Eval_Reply_Ok:
		return Expr_Eval_Reply_Ok(wire_expr_value_clone((^Wire_Expr_Value)(&v), allocator))
	case string:
		return strings.clone(v, allocator)
	}
	return self^
}

expr_eval_reply_destroy :: proc(self: ^Expr_Eval_Reply, allocator := context.allocator) {
	switch &v in self {
	case Expr_Eval_Reply_Ok:
		wire_expr_value_destroy((^Wire_Expr_Value)(&v), allocator)
	case string:
		delete(v, allocator)
	}
	self^ = {}
}

expr_eval_reply_equal :: proc(a, b: ^Expr_Eval_Reply) -> bool {
	return a^ == b^
}

// Codecs of the hottest messages that borrow and don't allocate
//
// They read and write the bytes of the owned messages above, reusing the
// caller's buffers and borrowing strings from the request.

// A writer over `out`'s memory, cleared. `finish_into` gives the bytes back.
@(private)
take_writer :: proc(out: ^[dynamic]u8) -> mln_wire.Writer {
	clear(out)
	if out.allocator.procedure == nil {
		out.allocator = context.allocator
	}
	writer := mln_wire.writer_from_bytes(out^)
	out^ = make([dynamic]u8, writer.allocator)
	return writer
}

// Gives `writer`'s bytes back to `out`, or leaves `out` empty and returns why
// they couldn't be written. Takes ownership of `writer`.
@(private)
finish_into :: proc(writer: mln_wire.Writer, out: ^[dynamic]u8) -> Abi_Error {
	bytes_, error := mln_wire.writer_finish(writer)
	if message, failed := error.?; failed {
		return wire_encode_error(message, writer.allocator)
	}
	out^ = bytes_
	return nil
}

// Why `r` couldn't read a value.
@(private)
wire_decode_error :: proc(r: ^mln_wire.Reader) -> Abi_Error {
	return Abi_Error_Wire_Decode(string(mln_wire.reader_error(r)))
}

// Borrowed view of `Wire_Expr_Arg` with identical `mln_wire` encoding. Its
// strings are borrowed: valid until the bytes they were read from, or the
// strings they were made from, are freed.
Wire_Expr_Arg_Ref :: union #no_nil {
	Wire_Expr_Arg_Ref_Null,
	bool,
	f64,
	Wire_Expr_Arg_Ref_String,
	Wire_Color,
	Wire_Expr_Arg_Ref_Array_Json,
	Wire_Expr_Arg_Ref_Object_Json,
}
Wire_Expr_Arg_Ref_Null :: struct {}
Wire_Expr_Arg_Ref_String :: distinct string // Borrowed.
Wire_Expr_Arg_Ref_Array_Json :: distinct string // Borrowed.
Wire_Expr_Arg_Ref_Object_Json :: distinct string // Borrowed.

// Writes this argument in the exact wire format of `Wire_Expr_Arg`.
wire_expr_arg_ref_write :: proc(self: ^Wire_Expr_Arg_Ref, w: ^mln_wire.Writer) {
	switch &v in self {
	case Wire_Expr_Arg_Ref_Null:
		mln_wire.write_tag(w, 0)
	case bool:
		mln_wire.write_tag(w, 1)
		mln_wire.bool_write(&v, w)
	case f64:
		mln_wire.write_tag(w, 2)
		mln_wire.f64_write(&v, w)
	case Wire_Expr_Arg_Ref_String:
		mln_wire.write_tag(w, 3)
		mln_wire.write_str(w, string(v))
	case Wire_Color:
		mln_wire.write_tag(w, 4)
		wire_color_write(&v, w)
	case Wire_Expr_Arg_Ref_Array_Json:
		mln_wire.write_tag(w, 5)
		mln_wire.write_str(w, string(v))
	case Wire_Expr_Arg_Ref_Object_Json:
		mln_wire.write_tag(w, 6)
		mln_wire.write_str(w, string(v))
	}
}

// Reads an argument borrowing strings directly from `r`: they are valid
// until the bytes `r` reads are freed. `ok = false` when it can't be read,
// with the reason in `r`.
wire_expr_arg_ref_read :: proc(r: ^mln_wire.Reader) -> (value: Wire_Expr_Arg_Ref, ok: bool) {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return Wire_Expr_Arg_Ref_Null{}, true
	case 1:
		return mln_wire.bool_read(bool, r) or_return, true
	case 2:
		return mln_wire.f64_read(f64, r) or_return, true
	case 3:
		return Wire_Expr_Arg_Ref_String(mln_wire.read_str(r) or_return), true
	case 4:
		return wire_color_read(Wire_Color, r) or_return, true
	case 5:
		return Wire_Expr_Arg_Ref_Array_Json(mln_wire.read_str(r) or_return), true
	case 6:
		return Wire_Expr_Arg_Ref_Object_Json(mln_wire.read_str(r) or_return), true
	}
	mln_wire.reader_fail_tag(r)
	return {}, false
}

// A decoded `Expr_Eval_Req` whose strings borrow the request's bytes. `args` may
// point into the struct itself: fill it in place with
// `decode_expr_eval_req_borrowed`, don't copy it, and free it with
// `expr_eval_ref_destroy`.
Expr_Eval_Ref :: struct {
	overload_index: u32,
	args:           []Wire_Expr_Arg_Ref, // Borrowed: `stack_args` or `heap_args`.
	camera:         Maybe(Wire_Expr_Camera),
	tile:           Maybe(Wire_Canonical_Tile_Id),
	stack_args:     [8]Wire_Expr_Arg_Ref,
	heap_args:      [dynamic]Wire_Expr_Arg_Ref, // Owned; empty when `stack_args` holds the arguments.
}

expr_eval_ref_destroy :: proc(self: ^Expr_Eval_Ref) {
	delete(self.heap_args)
	self^ = {}
}

// Encodes `Expr_Eval_Req` into `out` by streaming arguments from
// `write_args(w, data)`, which runs at most once, without allocating
// intermediate `[dynamic]Wire_Expr_Arg` or string values.
//
// `out` is cleared first and keeps its allocator and capacity. `err` says that
// the message can't be encoded, else `args_err` is the error `write_args`
// returned (its zero value is success; the bytes written up to it are left in
// `out`).
encode_expr_eval_req_into :: proc(
	out: ^[dynamic]u8,
	overload_index: u32,
	arg_count: int,
	camera: Maybe(Wire_Expr_Camera),
	tile: Maybe(Wire_Canonical_Tile_Id),
	write_args: proc(w: ^mln_wire.Writer, data: $D) -> $E,
	data: D,
) -> (
	args_err: E,
	err: Abi_Error,
) {
	overload_index, camera, tile := overload_index, camera, tile
	writer := take_writer(out)
	mln_wire.u32_write(&overload_index, &writer)
	mln_wire.write_varint(&writer, u64(arg_count))
	success: E
	if args_err = write_args(&writer, data); args_err != success {
		_ = finish_into(writer, out)
		return args_err, nil
	}
	wire_value_write(&camera, &writer)
	wire_value_write(&tile, &writer)
	return success, finish_into(writer, out)
}

// Decodes `Expr_Eval_Req` into the zeroed `out`, borrowing string arguments
// directly from `bytes_`. The caller destroys `out`, also after an error.
//
// Up to `len(out.stack_args)` arguments need no memory; more are allocated from
// `allocator`.
decode_expr_eval_req_borrowed :: proc(bytes_: []u8, out: ^Expr_Eval_Ref, allocator := context.allocator) -> Abi_Error {
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	if !expr_eval_ref_read(out, &r, allocator) {
		return wire_decode_error(&r)
	}
	if len(r.bytes) != 0 {
		return Abi_Error_Wire_Decode("bytes after the end")
	}
	return nil
}

@(private = "file")
expr_eval_ref_read :: proc(out: ^Expr_Eval_Ref, r: ^mln_wire.Reader, allocator: runtime.Allocator) -> (ok: bool) {
	out.overload_index = mln_wire.u32_read(u32, r) or_return
	arg_len := mln_wire.reader_length(r) or_return
	if arg_len > len(out.stack_args) {
		out.heap_args = make([dynamic]Wire_Expr_Arg_Ref, arg_len, allocator)
		out.args = out.heap_args[:]
	} else {
		out.args = out.stack_args[:arg_len]
	}
	for &arg in out.args {
		arg = wire_expr_arg_ref_read(r) or_return
	}
	out.camera = wire_value_read(Maybe(Wire_Expr_Camera), r) or_return
	out.tile = wire_value_read(Maybe(Wire_Canonical_Tile_Id), r) or_return
	return true
}

// Encodes `Binder_Interp_Req` into `out` without cloning `layer_id`. `out` is
// cleared first and keeps its allocator and capacity.
encode_binder_interp_req_into :: proc(
	out: ^[dynamic]u8,
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
) -> (
	err: Abi_Error,
) {
	paint_slot, zoom := paint_slot, zoom
	writer := take_writer(out)
	mln_wire.write_str(&writer, layer_id)
	mln_wire.u32_write(&paint_slot, &writer)
	mln_wire.f32_write(&zoom, &writer)
	return finish_into(writer, out)
}

// Decodes `Binder_Interp_Req` borrowing `layer_id` from `bytes_`: it is valid
// until `bytes_` is freed.
decode_binder_interp_req_borrowed :: proc(
	bytes_: []u8,
) -> (
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
	err: Abi_Error,
) {
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read :: proc(r: ^mln_wire.Reader) -> (layer_id: string, paint_slot: u32, zoom: f32, ok: bool) {
		layer_id = mln_wire.read_str(r) or_return
		paint_slot = mln_wire.u32_read(u32, r) or_return
		zoom = mln_wire.f32_read(f32, r) or_return
		return layer_id, paint_slot, zoom, true
	}
	ok: bool
	layer_id, paint_slot, zoom, ok = read(&r)
	if !ok {
		return "", 0, 0, wire_decode_error(&r)
	}
	if len(r.bytes) != 0 {
		return "", 0, 0, Abi_Error_Wire_Decode("bytes after the end")
	}
	return layer_id, paint_slot, zoom, nil
}

// Encodes `Draws_Set_Block_Req` into `out` without cloning `buffer_name`.
// `out` is cleared first and keeps its allocator and capacity.
encode_draws_set_block_req_into :: proc(
	out: ^[dynamic]u8,
	target_handle: Maybe(u64),
	program_handle: u64,
	buffer_name: string,
) -> (
	err: Abi_Error,
) {
	target_handle, program_handle := target_handle, program_handle
	writer := take_writer(out)
	wire_value_write(&target_handle, &writer)
	mln_wire.u64_write(&program_handle, &writer)
	mln_wire.write_str(&writer, buffer_name)
	return finish_into(writer, out)
}

// Decodes `Draws_Set_Block_Req` borrowing `buffer_name` from `bytes_`: it is
// valid until `bytes_` is freed.
decode_draws_set_block_req_borrowed :: proc(
	bytes_: []u8,
) -> (
	target_handle: Maybe(u64),
	program_handle: u64,
	buffer_name: string,
	err: Abi_Error,
) {
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read :: proc(
		r: ^mln_wire.Reader,
	) -> (
		target_handle: Maybe(u64),
		program_handle: u64,
		buffer_name: string,
		ok: bool,
	) {
		target_handle = wire_value_read(Maybe(u64), r) or_return
		program_handle = mln_wire.u64_read(u64, r) or_return
		buffer_name = mln_wire.read_str(r) or_return
		return target_handle, program_handle, buffer_name, true
	}
	ok: bool
	target_handle, program_handle, buffer_name, ok = read(&r)
	if !ok {
		return nil, 0, "", wire_decode_error(&r)
	}
	if len(r.bytes) != 0 {
		return nil, 0, "", Abi_Error_Wire_Decode("bytes after the end")
	}
	return target_handle, program_handle, buffer_name, nil
}

// Encodes `Draws_Push_Req` into `out` without allocating
// `block_lengths: [dynamic]u32`. `out` is cleared first and keeps its
// allocator and capacity.
encode_draws_push_req_into :: proc(
	out: ^[dynamic]u8,
	target_handle: Maybe(u64),
	mesh_handle: u64,
	tile: Maybe(Tile_Draw_At),
	options: Wire_Draw_Options,
	blocks: [][]u8,
) -> (
	err: Abi_Error,
) {
	target_handle, mesh_handle, tile, options := target_handle, mesh_handle, tile, options
	writer := take_writer(out)
	wire_value_write(&target_handle, &writer)
	mln_wire.u64_write(&mesh_handle, &writer)
	wire_value_write(&tile, &writer)
	wire_draw_options_write(&options, &writer)
	mln_wire.write_varint(&writer, u64(len(blocks)))
	for block in blocks {
		len_, len_ok := support.try_int_cast(u32, len(block))
		if !len_ok {
			mln_wire.writer_destroy(&writer)
			return Abi_Error_Invalid_Value("block exceeds u32::MAX")
		}
		mln_wire.u32_write(&len_, &writer)
	}
	return finish_into(writer, out)
}

// A decoded `Draws_Push_Req` whose blocks borrow the call's payload. `blocks` may
// point into the struct itself: fill it in place with
// `decode_draws_push_borrowed`, don't copy it, and free it with
// `draws_push_ref_destroy`.
Draws_Push_Ref :: struct {
	target_handle: Maybe(u64),
	mesh_handle:   u64,
	tile:          Maybe(Tile_Draw_At),
	options:       Wire_Draw_Options,
	blocks:        [][]u8, // Borrowed: `stack_blocks` or `heap_blocks`.
	stack_blocks:  [8][]u8,
	heap_blocks:   [dynamic][]u8, // Owned; empty when `stack_blocks` holds the blocks.
}

draws_push_ref_destroy :: proc(self: ^Draws_Push_Ref) {
	delete(self.heap_blocks)
	self^ = {}
}

// Decodes `Draws_Push_Req` into the zeroed `out`, with block slices carved
// directly out of `payload`, which the block lengths must cover exactly. The
// caller destroys `out`, also after an error.
//
// Up to `len(out.stack_blocks)` blocks need no memory; more are allocated from
// `allocator`.
decode_draws_push_borrowed :: proc(
	req: []u8,
	payload: []u8,
	out: ^Draws_Push_Ref,
	allocator := context.allocator,
) -> Abi_Error {
	read_header :: proc(out: ^Draws_Push_Ref, r: ^mln_wire.Reader) -> (block_count: int, ok: bool) {
		out.target_handle = wire_value_read(Maybe(u64), r) or_return
		out.mesh_handle = mln_wire.u64_read(u64, r) or_return
		out.tile = wire_value_read(Maybe(Tile_Draw_At), r) or_return
		out.options = wire_draw_options_read(Wire_Draw_Options, r) or_return
		return mln_wire.reader_length(r)
	}
	r := mln_wire.Reader {
		bytes = req,
	}
	block_count, header_ok := read_header(out, &r)
	if !header_ok {
		return wire_decode_error(&r)
	}
	if block_count > len(out.stack_blocks) {
		out.heap_blocks = make([dynamic][]u8, block_count, allocator)
		out.blocks = out.heap_blocks[:]
	} else {
		out.blocks = out.stack_blocks[:block_count]
	}
	offset := 0
	for &block in out.blocks {
		len_, len_ok := mln_wire.u32_read(u32, &r)
		if !len_ok {
			return wire_decode_error(&r)
		}
		end, overflow := intrinsics.overflow_add(offset, int(len_))
		if overflow {
			return Abi_Error_Invalid_Value("draws_push block_lengths overflow")
		}
		if end > len(payload) {
			return Abi_Error_Invalid_Value("draws_push block_lengths exceed payload size")
		}
		block = payload[offset:end]
		offset = end
	}
	if len(r.bytes) != 0 {
		return Abi_Error_Wire_Decode("bytes after the end")
	}
	if offset != len(payload) {
		return Abi_Error_Invalid_Value("draws_push payload size does not match sum of block_lengths")
	}
	return nil
}
