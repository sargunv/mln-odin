package mln_ffi_plugin_abi

// The descriptors that a plugin sends as JSON when it registers something
// (`Host_Op.Register_*`) or creates a shader program
// (`Host_Op.Program_Create`).
//
// Most fields may be left out of the JSON and take a default, so that JSON
// written by hand in C plugins and tests stays concise (for example,
// `{"name":"test.lend-a","input":"frame"}`). Unknown names are ignored, and a
// union is an object of its variant's name, except `Property_Default_Json`,
// whose variants say theirs in `"type"`.
//
// A descriptor that owns strings or arrays is a value tree on one allocator,
// which its `_clone` and `_destroy` take.

import "base:runtime"
import "core:encoding/base64"
import "core:slice"
import "core:strings"

import serde_json "mln:third_party/serde_json"

// Earth's mean radius in meters (IUGG), default for `Distance_Metric_Json`.
MEAN_EARTH_RADIUS_M :: f64(6_371_008.8)

// Layer registration (`Host_Op.Register_Layer`)

// derive(Json)
Layer_Input_Json :: enum {
	Frame,
	Viewport_Tiles,
	Geometry_Tiles,
	Geometry_Data,
	Raster_Tiles,
	Raster_Dem_Tiles,
	Source_Tiles,
}

// derive(Json)
Tile_Order_Json :: enum {
	By_Id,
	By_Y,
}

// derive(Json)
Terrain_Mode_Json :: enum {
	Flat,
	Stands,
	Stands_Hiding_Behind_Ground,
	Drapes,
}

// derive(Json)
Property_Scope_Json :: enum {
	Paint,
	Layout,
}

// derive(Json)
Resource_Use_Flag_Json :: enum {
	Draw,
	Layout,
}

// A property's default value, whose JSON names its variant in `"type"`.
// derive(Json(tag = type))
Property_Default_Json :: union #no_nil {
	Property_Default_Json_Float,
	Property_Default_Json_Bool,
	Property_Default_Json_Color,
	Property_Default_Json_Vec2,
	Property_Default_Json_Lat_Lng,
	Property_Default_Json_Rotation_Degrees,
	Property_Default_Json_String,
	Property_Default_Json_Enum,
	Property_Default_Json_Resource,
	Property_Default_Json_Map,
}
Property_Default_Json_Float :: struct {
	value: f32 `json:",optional"`,
}
Property_Default_Json_Bool :: struct {
	value: bool `json:",optional"`,
}
Property_Default_Json_Color :: struct {
	r:    f32 `json:",optional"`,
	g:    f32 `json:",optional"`,
	b:    f32 `json:",optional"`,
	a:    f32 `default:"1"`,
	// The color that stands for the absence of one.
	none: bool `json:",optional,omitempty"`,
}
Property_Default_Json_Vec2 :: struct {
	x: f32 `json:",optional"`,
	y: f32 `json:",optional"`,
}
Property_Default_Json_Lat_Lng :: struct {
	latitude:  f64 `json:",optional"`,
	longitude: f64 `json:",optional"`,
}
Property_Default_Json_Rotation_Degrees :: struct {
	value: f32 `json:",optional"`,
}
Property_Default_Json_String :: struct {
	value: string `json:",optional"`, // Owned.
}
Property_Default_Json_Enum :: struct {
	variants:      [dynamic]string, // Owned.
	default_index: u32 `json:",optional"`,
}
Property_Default_Json_Resource :: struct {
	default_url: string `json:",optional"`, // Owned.
	usage:       [dynamic]Resource_Use_Flag_Json `json:",optional"`, // Owned.
	kind:        u32 `json:",optional"`,
}
Property_Default_Json_Map :: struct {
	value: ^Property_Default_Json, // Owned.
}

// Whether paint properties with this default transition by default.
@(require_results)
property_default_json_default_transitions :: proc(self: ^Property_Default_Json) -> bool {
	switch &v in self {
	case Property_Default_Json_Float,
	     Property_Default_Json_Color,
	     Property_Default_Json_Vec2,
	     Property_Default_Json_Lat_Lng,
	     Property_Default_Json_Rotation_Degrees:
		return true
	case Property_Default_Json_Bool,
	     Property_Default_Json_String,
	     Property_Default_Json_Enum,
	     Property_Default_Json_Resource:
		return false
	case Property_Default_Json_Map:
		return property_default_json_default_transitions(v.value)
	}
	return false
}

property_default_json_clone :: proc(
	self: ^Property_Default_Json,
	allocator := context.allocator,
) -> Property_Default_Json {
	#partial switch &v in self {
	case Property_Default_Json_String:
		return Property_Default_Json_String{value = strings.clone(v.value, allocator)}
	case Property_Default_Json_Enum:
		return Property_Default_Json_Enum {
			variants = dynamic_clone(&v.variants, string_clone, allocator),
			default_index = v.default_index,
		}
	case Property_Default_Json_Resource:
		return Property_Default_Json_Resource {
			default_url = strings.clone(v.default_url, allocator),
			usage = slice.clone_to_dynamic(v.usage[:], allocator),
			kind = v.kind,
		}
	case Property_Default_Json_Map:
		return Property_Default_Json_Map{value = new_clone(property_default_json_clone(v.value, allocator), allocator)}
	}
	return self^
}

// Nil is allowed.
property_default_json_destroy :: proc(self: ^Property_Default_Json, allocator := context.allocator) {
	if self == nil {
		return
	}
	#partial switch &v in self {
	case Property_Default_Json_String:
		delete(v.value, allocator)
	case Property_Default_Json_Enum:
		dynamic_destroy(&v.variants, string_destroy, allocator)
	case Property_Default_Json_Resource:
		delete(v.default_url, allocator)
		delete(v.usage)
	case Property_Default_Json_Map:
		property_default_json_destroy(v.value, allocator)
		free(v.value, allocator)
	}
	self^ = {}
}

property_default_json_equal :: proc(a, b: ^Property_Default_Json) -> bool {
	switch &x in a {
	case Property_Default_Json_Float:
		y := b.(Property_Default_Json_Float) or_return
		return x == y
	case Property_Default_Json_Bool:
		y := b.(Property_Default_Json_Bool) or_return
		return x == y
	case Property_Default_Json_Color:
		y := b.(Property_Default_Json_Color) or_return
		return x == y
	case Property_Default_Json_Vec2:
		y := b.(Property_Default_Json_Vec2) or_return
		return x == y
	case Property_Default_Json_Lat_Lng:
		y := b.(Property_Default_Json_Lat_Lng) or_return
		return x == y
	case Property_Default_Json_Rotation_Degrees:
		y := b.(Property_Default_Json_Rotation_Degrees) or_return
		return x == y
	case Property_Default_Json_String:
		y := b.(Property_Default_Json_String) or_return
		return x == y
	case Property_Default_Json_Enum:
		y := (&b.(Property_Default_Json_Enum)) or_return
		return slice.equal(x.variants[:], y.variants[:]) && x.default_index == y.default_index
	case Property_Default_Json_Resource:
		y := (&b.(Property_Default_Json_Resource)) or_return
		return x.default_url == y.default_url && slice.equal(x.usage[:], y.usage[:]) && x.kind == y.kind
	case Property_Default_Json_Map:
		y := (&b.(Property_Default_Json_Map)) or_return
		return property_default_json_equal(x.value, y.value)
	}
	return false
}

// derive(Json)
Property_Desc_Json :: struct {
	name:           string, // Owned.
	scope:          Property_Scope_Json,
	data_driven:    bool `json:",optional"`,
	paint_lays_out: bool `json:",optional"`,
	attribute_name: string `json:",optional"`, // Owned.
	default:        Property_Default_Json, // Owned.
	// When nil, defaults to `property_default_json_default_transitions(&default)`
	// for paint properties and `false` for layout properties.
	transitions:    Maybe(bool) `json:",optional"`,
}

@(require_results)
property_desc_json_effective_transitions :: proc(self: ^Property_Desc_Json) -> bool {
	if transitions, ok := self.transitions.?; ok {
		return transitions
	}
	return self.scope == .Paint && property_default_json_default_transitions(&self.default)
}

property_desc_json_clone :: proc(self: ^Property_Desc_Json, allocator := context.allocator) -> Property_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.attribute_name = strings.clone(self.attribute_name, allocator)
	cloned.default = property_default_json_clone(&self.default, allocator)
	return cloned
}

property_desc_json_destroy :: proc(self: ^Property_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.attribute_name, allocator)
	property_default_json_destroy(&self.default, allocator)
	self^ = {}
}

property_desc_json_equal :: proc(a, b: ^Property_Desc_Json) -> bool {
	return(
		a.name == b.name &&
		a.scope == b.scope &&
		a.data_driven == b.data_driven &&
		a.paint_lays_out == b.paint_lays_out &&
		a.attribute_name == b.attribute_name &&
		property_default_json_equal(&a.default, &b.default) &&
		a.transitions == b.transitions \
	)
}

// Descriptor for `Host_Op.Register_Layer`.
// derive(Json)
Layer_Desc_Json :: struct {
	name:                      string, // Owned.
	input:                     Layer_Input_Json `json:",optional"`,
	tile_order:                Tile_Order_Json `json:",optional"`,
	terrain_mode:              Terrain_Mode_Json `json:",optional"`,
	is_volume:                 bool `json:",optional"`,
	properties:                [dynamic]Property_Desc_Json `json:",optional"`, // Owned.
	reports_content_elevation: bool `json:",optional"`,
	reads_style_images:        bool `json:",optional"`,
	participates_in_placement: bool `json:",optional"`,
}

layer_desc_json_clone :: proc(self: ^Layer_Desc_Json, allocator := context.allocator) -> Layer_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.properties = dynamic_clone(&self.properties, property_desc_json_clone, allocator)
	return cloned
}

layer_desc_json_destroy :: proc(self: ^Layer_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	dynamic_destroy(&self.properties, property_desc_json_destroy, allocator)
	self^ = {}
}

layer_desc_json_equal :: proc(a, b: ^Layer_Desc_Json) -> bool {
	return(
		a.name == b.name &&
		a.input == b.input &&
		a.tile_order == b.tile_order &&
		a.terrain_mode == b.terrain_mode &&
		a.is_volume == b.is_volume &&
		dynamic_equal(&a.properties, &b.properties, property_desc_json_equal) &&
		a.reports_content_elevation == b.reports_content_elevation &&
		a.reads_style_images == b.reads_style_images &&
		a.participates_in_placement == b.participates_in_placement \
	)
}

// Shader program creation (`Host_Op.Program_Create`)

// derive(Json)
Shader_Stages_Json :: enum {
	Vertex,
	Fragment,
	Both,
}

// derive(Json)
Projection_Mode_Json :: enum {
	None,
	Per_Draw,
	Own,
}

// derive(Json)
Variants_Json :: union #no_nil {
	Variants_Json_All,
	Variants_Json_Standing,
	Variants_Json_Per_Vertex,
	string, // json:"defined"
}
Variants_Json_All :: struct {}
Variants_Json_Standing :: struct {}
Variants_Json_Per_Vertex :: struct {}

variants_json_clone :: proc(self: ^Variants_Json, allocator := context.allocator) -> Variants_Json {
	#partial switch v in self {
	case string:
		return strings.clone(v, allocator)
	}
	return self^
}

variants_json_destroy :: proc(self: ^Variants_Json, allocator := context.allocator) {
	#partial switch v in self {
	case string:
		delete(v, allocator)
	}
	self^ = {}
}

variants_json_equal :: proc(a, b: ^Variants_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Block_Member_Type_Json :: union #no_nil {
	Block_Member_Type_Json_Float,
	Block_Member_Type_Json_Int,
	Block_Member_Type_Json_Uint,
	Block_Member_Type_Json_Vec2,
	Block_Member_Type_Json_Vec3,
	Block_Member_Type_Json_Vec4,
	Block_Member_Type_Json_Mat4,
	u32, // json:"vec4_array"
}
Block_Member_Type_Json_Float :: struct {}
Block_Member_Type_Json_Int :: struct {}
Block_Member_Type_Json_Uint :: struct {}
Block_Member_Type_Json_Vec2 :: struct {}
Block_Member_Type_Json_Vec3 :: struct {}
Block_Member_Type_Json_Vec4 :: struct {}
Block_Member_Type_Json_Mat4 :: struct {}

// derive(Json)
Block_Member_Json :: struct {
	name:   string, // Owned.
	ty:     Block_Member_Type_Json,
	offset: u32,
}

block_member_json_clone :: proc(self: ^Block_Member_Json, allocator := context.allocator) -> Block_Member_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

block_member_json_destroy :: proc(self: ^Block_Member_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

block_member_json_equal :: proc(a, b: ^Block_Member_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Block_Desc_Json :: struct {
	name:      string, // Owned.
	byte_size: u32,
	members:   [dynamic]Block_Member_Json `json:",optional"`, // Owned.
}

block_desc_json_clone :: proc(self: ^Block_Desc_Json, allocator := context.allocator) -> Block_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.members = dynamic_clone(&self.members, block_member_json_clone, allocator)
	return cloned
}

block_desc_json_destroy :: proc(self: ^Block_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	dynamic_destroy(&self.members, block_member_json_destroy, allocator)
	self^ = {}
}

block_desc_json_equal :: proc(a, b: ^Block_Desc_Json) -> bool {
	return(
		a.name == b.name &&
		a.byte_size == b.byte_size &&
		dynamic_equal(&a.members, &b.members, block_member_json_equal) \
	)
}

// derive(Json)
Buffer_Kind_Json :: enum {
	Uniform,
	Draw_Uniform,
	Storage,
	Vertices_Uint,
	Vertices_Float,
}

// derive(Json)
Buffer_Desc_Json :: struct {
	name:           string, // Owned.
	kind:           Buffer_Kind_Json,
	slot:           u32 `json:",optional"`,
	stages:         Shader_Stages_Json,
	variants:       Variants_Json `json:",optional"`, // Owned.
	block:          Maybe(Block_Desc_Json) `json:",optional"`, // Owned.
	storage_stride: u32 `json:",optional"`,
}

buffer_desc_json_clone :: proc(self: ^Buffer_Desc_Json, allocator := context.allocator) -> Buffer_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.variants = variants_json_clone(&self.variants, allocator)
	if block, ok := &self.block.?; ok {
		cloned.block = block_desc_json_clone(block, allocator)
	}
	return cloned
}

buffer_desc_json_destroy :: proc(self: ^Buffer_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	variants_json_destroy(&self.variants, allocator)
	if block, ok := &self.block.?; ok {
		block_desc_json_destroy(block, allocator)
	}
	self^ = {}
}

buffer_desc_json_equal :: proc(a, b: ^Buffer_Desc_Json) -> bool {
	return(
		a.name == b.name &&
		a.kind == b.kind &&
		a.slot == b.slot &&
		a.stages == b.stages &&
		a.variants == b.variants &&
		maybe_equal(&a.block, &b.block, block_desc_json_equal) &&
		a.storage_stride == b.storage_stride \
	)
}

// derive(Json)
Attribute_Format_Json :: enum {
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

// derive(Json)
Attribute_Desc_Json :: struct {
	name:     string, // Owned.
	format:   Attribute_Format_Json,
	variants: Variants_Json `json:",optional"`, // Owned.
}

attribute_desc_json_clone :: proc(self: ^Attribute_Desc_Json, allocator := context.allocator) -> Attribute_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.variants = variants_json_clone(&self.variants, allocator)
	return cloned
}

attribute_desc_json_destroy :: proc(self: ^Attribute_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	variants_json_destroy(&self.variants, allocator)
	self^ = {}
}

attribute_desc_json_equal :: proc(a, b: ^Attribute_Desc_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Texture_Read_Json :: enum {
	Filtered,
	Unfiltered,
	Texels,
	Depth_Compare,
}

// derive(Json)
Texture_Desc_Json :: struct {
	name:     string `json:",optional"`, // Owned.
	read:     Texture_Read_Json `json:",optional"`,
	stages:   Shader_Stages_Json `default:".Fragment"`,
	variants: Variants_Json `json:",optional"`, // Owned.
}

texture_desc_json_clone :: proc(self: ^Texture_Desc_Json, allocator := context.allocator) -> Texture_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.variants = variants_json_clone(&self.variants, allocator)
	return cloned
}

texture_desc_json_destroy :: proc(self: ^Texture_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	variants_json_destroy(&self.variants, allocator)
	self^ = {}
}

texture_desc_json_equal :: proc(a, b: ^Texture_Desc_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Glsl_Precision_Json :: enum {
	Low,
	Medium,
	High,
}

// derive(Json)
Wgsl_Source_Json :: struct {
	vertex:   string, // Owned.
	fragment: string, // Owned.
	prelude:  string `json:",optional"`, // Owned.
}

wgsl_source_json_clone :: proc(self: ^Wgsl_Source_Json, allocator := context.allocator) -> Wgsl_Source_Json {
	cloned := self^
	cloned.vertex = strings.clone(self.vertex, allocator)
	cloned.fragment = strings.clone(self.fragment, allocator)
	cloned.prelude = strings.clone(self.prelude, allocator)
	return cloned
}

wgsl_source_json_destroy :: proc(self: ^Wgsl_Source_Json, allocator := context.allocator) {
	delete(self.vertex, allocator)
	delete(self.fragment, allocator)
	delete(self.prelude, allocator)
	self^ = {}
}

wgsl_source_json_equal :: proc(a, b: ^Wgsl_Source_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Msl_Source_Json :: struct {
	vertex_main_function:   string, // Owned.
	fragment_main_function: string, // Owned.
	source:                 string, // Owned.
	fast_math:              bool `json:",optional"`,
}

msl_source_json_clone :: proc(self: ^Msl_Source_Json, allocator := context.allocator) -> Msl_Source_Json {
	cloned := self^
	cloned.vertex_main_function = strings.clone(self.vertex_main_function, allocator)
	cloned.fragment_main_function = strings.clone(self.fragment_main_function, allocator)
	cloned.source = strings.clone(self.source, allocator)
	return cloned
}

msl_source_json_destroy :: proc(self: ^Msl_Source_Json, allocator := context.allocator) {
	delete(self.vertex_main_function, allocator)
	delete(self.fragment_main_function, allocator)
	delete(self.source, allocator)
	self^ = {}
}

msl_source_json_equal :: proc(a, b: ^Msl_Source_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Hlsl_Source_Json :: struct {
	shared:   string `json:",optional"`, // Owned.
	vertex:   string, // Owned.
	fragment: string, // Owned.
}

hlsl_source_json_clone :: proc(self: ^Hlsl_Source_Json, allocator := context.allocator) -> Hlsl_Source_Json {
	cloned := self^
	cloned.shared = strings.clone(self.shared, allocator)
	cloned.vertex = strings.clone(self.vertex, allocator)
	cloned.fragment = strings.clone(self.fragment, allocator)
	return cloned
}

hlsl_source_json_destroy :: proc(self: ^Hlsl_Source_Json, allocator := context.allocator) {
	delete(self.shared, allocator)
	delete(self.vertex, allocator)
	delete(self.fragment, allocator)
	self^ = {}
}

hlsl_source_json_equal :: proc(a, b: ^Hlsl_Source_Json) -> bool {
	return a^ == b^
}

// derive(Json)
Glsl_Es_Member_Precision_Json :: struct {
	block_name:   string, // Owned.
	precision:    Glsl_Precision_Json,
	member_names: [dynamic]string `json:",optional"`, // Owned.
}

glsl_es_member_precision_json_clone :: proc(
	self: ^Glsl_Es_Member_Precision_Json,
	allocator := context.allocator,
) -> Glsl_Es_Member_Precision_Json {
	cloned := self^
	cloned.block_name = strings.clone(self.block_name, allocator)
	cloned.member_names = dynamic_clone(&self.member_names, string_clone, allocator)
	return cloned
}

glsl_es_member_precision_json_destroy :: proc(self: ^Glsl_Es_Member_Precision_Json, allocator := context.allocator) {
	delete(self.block_name, allocator)
	dynamic_destroy(&self.member_names, string_destroy, allocator)
	self^ = {}
}

glsl_es_member_precision_json_equal :: proc(a, b: ^Glsl_Es_Member_Precision_Json) -> bool {
	return(
		a.block_name == b.block_name &&
		a.precision == b.precision &&
		slice.equal(a.member_names[:], b.member_names[:]) \
	)
}

// derive(Json)
Glsl_Es_Attribute_Precision_Json :: struct {
	precision:       Glsl_Precision_Json,
	attribute_names: [dynamic]string `json:",optional"`, // Owned.
}

glsl_es_attribute_precision_json_clone :: proc(
	self: ^Glsl_Es_Attribute_Precision_Json,
	allocator := context.allocator,
) -> Glsl_Es_Attribute_Precision_Json {
	cloned := self^
	cloned.attribute_names = dynamic_clone(&self.attribute_names, string_clone, allocator)
	return cloned
}

glsl_es_attribute_precision_json_destroy :: proc(
	self: ^Glsl_Es_Attribute_Precision_Json,
	allocator := context.allocator,
) {
	dynamic_destroy(&self.attribute_names, string_destroy, allocator)
	self^ = {}
}

glsl_es_attribute_precision_json_equal :: proc(a, b: ^Glsl_Es_Attribute_Precision_Json) -> bool {
	return a.precision == b.precision && slice.equal(a.attribute_names[:], b.attribute_names[:])
}

// derive(Json)
Glsl_Es_Source_Json :: struct {
	vertex:               string, // Owned.
	fragment:             string, // Owned.
	member_precisions:    [dynamic]Glsl_Es_Member_Precision_Json `json:",optional"`, // Owned.
	attribute_precisions: [dynamic]Glsl_Es_Attribute_Precision_Json `json:",optional"`, // Owned.
	highp_samplers:       [dynamic]string `json:",optional"`, // Owned.
}

glsl_es_source_json_clone :: proc(self: ^Glsl_Es_Source_Json, allocator := context.allocator) -> Glsl_Es_Source_Json {
	cloned := self^
	cloned.vertex = strings.clone(self.vertex, allocator)
	cloned.fragment = strings.clone(self.fragment, allocator)
	cloned.member_precisions = dynamic_clone(&self.member_precisions, glsl_es_member_precision_json_clone, allocator)
	cloned.attribute_precisions = dynamic_clone(
		&self.attribute_precisions,
		glsl_es_attribute_precision_json_clone,
		allocator,
	)
	cloned.highp_samplers = dynamic_clone(&self.highp_samplers, string_clone, allocator)
	return cloned
}

glsl_es_source_json_destroy :: proc(self: ^Glsl_Es_Source_Json, allocator := context.allocator) {
	delete(self.vertex, allocator)
	delete(self.fragment, allocator)
	dynamic_destroy(&self.member_precisions, glsl_es_member_precision_json_destroy, allocator)
	dynamic_destroy(&self.attribute_precisions, glsl_es_attribute_precision_json_destroy, allocator)
	dynamic_destroy(&self.highp_samplers, string_destroy, allocator)
	self^ = {}
}

glsl_es_source_json_equal :: proc(a, b: ^Glsl_Es_Source_Json) -> bool {
	return(
		a.vertex == b.vertex &&
		a.fragment == b.fragment &&
		dynamic_equal(&a.member_precisions, &b.member_precisions, glsl_es_member_precision_json_equal) &&
		dynamic_equal(&a.attribute_precisions, &b.attribute_precisions, glsl_es_attribute_precision_json_equal) &&
		slice.equal(a.highp_samplers[:], b.highp_samplers[:]) \
	)
}

// Descriptor for `Host_Op.Program_Create`. The sources of each shader language
// are data here, kept whichever backend is built.
// derive(Json)
Program_Desc_Json :: struct {
	name:                string, // Owned.
	buffers:             [dynamic]Buffer_Desc_Json `json:",optional"`, // Owned.
	paint_params:        Maybe(Shader_Stages_Json) `json:",optional"`,
	projection:          Projection_Mode_Json `json:",optional"`,
	clip_layer_depth:    bool `json:",optional"`,
	attributes:          [dynamic]Attribute_Desc_Json `json:",optional"`, // Owned.
	instance_attributes: [dynamic]Attribute_Desc_Json `json:",optional"`, // Owned.
	textures:            [dynamic]Texture_Desc_Json `json:",optional"`, // Owned.
	properties:          [dynamic]string `json:",optional"`, // Owned.
	wgsl:                Maybe(Wgsl_Source_Json) `json:",optional"`, // Owned.
	msl:                 Maybe(Msl_Source_Json) `json:",optional"`, // Owned.
	hlsl:                Maybe(Hlsl_Source_Json) `json:",optional"`, // Owned.
	spirv:               Maybe([dynamic]u8) `json:",optional,with=base64"`, // Owned.
	glsl_es:             Maybe(Glsl_Es_Source_Json) `json:",optional"`, // Owned.
}

program_desc_json_clone :: proc(self: ^Program_Desc_Json, allocator := context.allocator) -> Program_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.buffers = dynamic_clone(&self.buffers, buffer_desc_json_clone, allocator)
	cloned.attributes = dynamic_clone(&self.attributes, attribute_desc_json_clone, allocator)
	cloned.instance_attributes = dynamic_clone(&self.instance_attributes, attribute_desc_json_clone, allocator)
	cloned.textures = dynamic_clone(&self.textures, texture_desc_json_clone, allocator)
	cloned.properties = dynamic_clone(&self.properties, string_clone, allocator)
	if wgsl, ok := &self.wgsl.?; ok {
		cloned.wgsl = wgsl_source_json_clone(wgsl, allocator)
	}
	if msl, ok := &self.msl.?; ok {
		cloned.msl = msl_source_json_clone(msl, allocator)
	}
	if hlsl, ok := &self.hlsl.?; ok {
		cloned.hlsl = hlsl_source_json_clone(hlsl, allocator)
	}
	if spirv, ok := self.spirv.?; ok {
		cloned.spirv = slice.clone_to_dynamic(spirv[:], allocator)
	}
	if glsl_es, ok := &self.glsl_es.?; ok {
		cloned.glsl_es = glsl_es_source_json_clone(glsl_es, allocator)
	}
	return cloned
}

program_desc_json_destroy :: proc(self: ^Program_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	dynamic_destroy(&self.buffers, buffer_desc_json_destroy, allocator)
	dynamic_destroy(&self.attributes, attribute_desc_json_destroy, allocator)
	dynamic_destroy(&self.instance_attributes, attribute_desc_json_destroy, allocator)
	dynamic_destroy(&self.textures, texture_desc_json_destroy, allocator)
	dynamic_destroy(&self.properties, string_destroy, allocator)
	if wgsl, ok := &self.wgsl.?; ok {
		wgsl_source_json_destroy(wgsl, allocator)
	}
	if msl, ok := &self.msl.?; ok {
		msl_source_json_destroy(msl, allocator)
	}
	if hlsl, ok := &self.hlsl.?; ok {
		hlsl_source_json_destroy(hlsl, allocator)
	}
	if spirv, ok := self.spirv.?; ok {
		delete(spirv)
	}
	if glsl_es, ok := &self.glsl_es.?; ok {
		glsl_es_source_json_destroy(glsl_es, allocator)
	}
	self^ = {}
}

program_desc_json_equal :: proc(a, b: ^Program_Desc_Json) -> bool {
	return(
		a.name == b.name &&
		dynamic_equal(&a.buffers, &b.buffers, buffer_desc_json_equal) &&
		a.paint_params == b.paint_params &&
		a.projection == b.projection &&
		a.clip_layer_depth == b.clip_layer_depth &&
		dynamic_equal(&a.attributes, &b.attributes, attribute_desc_json_equal) &&
		dynamic_equal(&a.instance_attributes, &b.instance_attributes, attribute_desc_json_equal) &&
		dynamic_equal(&a.textures, &b.textures, texture_desc_json_equal) &&
		slice.equal(a.properties[:], b.properties[:]) &&
		a.wgsl == b.wgsl &&
		a.msl == b.msl &&
		a.hlsl == b.hlsl &&
		maybe_equal(&a.spirv, &b.spirv, bytes_equal) &&
		maybe_equal(&a.glsl_es, &b.glsl_es, glsl_es_source_json_equal) \
	)
}

// Expression function registration (`Host_Op.Register_Expression`)

// derive(Json)
Expr_Capability_Json :: enum {
	Camera,
	Host,
	Tile,
	Feature,
}

// derive(Json)
Expr_Type_Json :: union #no_nil {
	Expr_Type_Json_Null,
	Expr_Type_Json_Boolean,
	Expr_Type_Json_Number,
	Expr_Type_Json_String,
	Expr_Type_Json_Color,
	Expr_Type_Json_Object,
	Expr_Type_Json_Value,
	Expr_Type_Json_Array,
}
Expr_Type_Json_Null :: struct {}
Expr_Type_Json_Boolean :: struct {}
Expr_Type_Json_Number :: struct {}
Expr_Type_Json_String :: struct {}
Expr_Type_Json_Color :: struct {}
Expr_Type_Json_Object :: struct {}
Expr_Type_Json_Value :: struct {}
Expr_Type_Json_Array :: struct {
	item: ^Expr_Type_Json, // Owned.
	len:  Maybe(u32) `json:",optional"`,
}

expr_type_json_clone :: proc(self: ^Expr_Type_Json, allocator := context.allocator) -> Expr_Type_Json {
	#partial switch v in self {
	case Expr_Type_Json_Array:
		return Expr_Type_Json_Array{item = new_clone(expr_type_json_clone(v.item, allocator), allocator), len = v.len}
	}
	return self^
}

// Nil is allowed.
expr_type_json_destroy :: proc(self: ^Expr_Type_Json, allocator := context.allocator) {
	if self == nil {
		return
	}
	#partial switch v in self {
	case Expr_Type_Json_Array:
		expr_type_json_destroy(v.item, allocator)
		free(v.item, allocator)
	}
	self^ = {}
}

expr_type_json_equal :: proc(a, b: ^Expr_Type_Json) -> bool {
	if x, ok := a.(Expr_Type_Json_Array); ok {
		y := b.(Expr_Type_Json_Array) or_return
		return expr_type_json_equal(x.item, y.item) && x.len == y.len
	}
	return a^ == b^
}

// derive(Json)
Expr_Params_Json :: union #no_nil {
	[dynamic]Expr_Type_Json, // json:"fixed"
	Expr_Params_Json_Varargs,
}
Expr_Params_Json_Varargs :: distinct Expr_Type_Json

expr_params_json_clone :: proc(self: ^Expr_Params_Json, allocator := context.allocator) -> Expr_Params_Json {
	switch &v in self {
	case [dynamic]Expr_Type_Json:
		return dynamic_clone(&v, expr_type_json_clone, allocator)
	case Expr_Params_Json_Varargs:
		return Expr_Params_Json_Varargs(expr_type_json_clone((^Expr_Type_Json)(&v), allocator))
	}
	return {}
}

expr_params_json_destroy :: proc(self: ^Expr_Params_Json, allocator := context.allocator) {
	switch &v in self {
	case [dynamic]Expr_Type_Json:
		dynamic_destroy(&v, expr_type_json_destroy, allocator)
	case Expr_Params_Json_Varargs:
		expr_type_json_destroy((^Expr_Type_Json)(&v), allocator)
	}
	self^ = {}
}

expr_params_json_equal :: proc(a, b: ^Expr_Params_Json) -> bool {
	switch &x in a {
	case [dynamic]Expr_Type_Json:
		y := (&b.([dynamic]Expr_Type_Json)) or_return
		return dynamic_equal(&x, y, expr_type_json_equal)
	case Expr_Params_Json_Varargs:
		y := (&b.(Expr_Params_Json_Varargs)) or_return
		return expr_type_json_equal((^Expr_Type_Json)(&x), (^Expr_Type_Json)(y))
	}
	return false
}

// derive(Json)
Expr_Overload_Desc_Json :: struct {
	params:       Expr_Params_Json, // Owned.
	result:       Expr_Type_Json, // Owned.
	capabilities: [dynamic]Expr_Capability_Json `json:",optional"`, // Owned.
}

expr_overload_desc_json_clone :: proc(
	self: ^Expr_Overload_Desc_Json,
	allocator := context.allocator,
) -> Expr_Overload_Desc_Json {
	cloned := self^
	cloned.params = expr_params_json_clone(&self.params, allocator)
	cloned.result = expr_type_json_clone(&self.result, allocator)
	cloned.capabilities = slice.clone_to_dynamic(self.capabilities[:], allocator)
	return cloned
}

expr_overload_desc_json_destroy :: proc(self: ^Expr_Overload_Desc_Json, allocator := context.allocator) {
	expr_params_json_destroy(&self.params, allocator)
	expr_type_json_destroy(&self.result, allocator)
	delete(self.capabilities)
	self^ = {}
}

expr_overload_desc_json_equal :: proc(a, b: ^Expr_Overload_Desc_Json) -> bool {
	return(
		expr_params_json_equal(&a.params, &b.params) &&
		expr_type_json_equal(&a.result, &b.result) &&
		slice.equal(a.capabilities[:], b.capabilities[:]) \
	)
}

// Descriptor for `Host_Op.Register_Expression`.
// derive(Json)
Expr_Function_Desc_Json :: struct {
	name:      string, // Owned.
	overloads: [dynamic]Expr_Overload_Desc_Json, // Owned.
}

expr_function_desc_json_clone :: proc(
	self: ^Expr_Function_Desc_Json,
	allocator := context.allocator,
) -> Expr_Function_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	cloned.overloads = dynamic_clone(&self.overloads, expr_overload_desc_json_clone, allocator)
	return cloned
}

expr_function_desc_json_destroy :: proc(self: ^Expr_Function_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	dynamic_destroy(&self.overloads, expr_overload_desc_json_destroy, allocator)
	self^ = {}
}

expr_function_desc_json_equal :: proc(a, b: ^Expr_Function_Desc_Json) -> bool {
	return a.name == b.name && dynamic_equal(&a.overloads, &b.overloads, expr_overload_desc_json_equal)
}

// Projection registration (`Host_Op.Register_Projection`)

// derive(Json)
Crs_Point_Json :: struct {
	x: f64,
	y: f64,
}

// derive(Json)
Crs_Bounds_Json :: struct {
	min: Crs_Point_Json,
	max: Crs_Point_Json,
}

// derive(Json)
Tile_Matrix_Set_Json :: struct {
	origin:          Crs_Point_Json,
	extent_at_zoom0: f64,
}

@(require_results)
tile_matrix_set_json_full_bounds :: proc(self: Tile_Matrix_Set_Json) -> Crs_Bounds_Json {
	return {
		min = {x = self.origin.x, y = self.origin.y - self.extent_at_zoom0},
		max = {x = self.origin.x + self.extent_at_zoom0, y = self.origin.y},
	}
}

// The default is `.Spherical` with `MEAN_EARTH_RADIUS_M`, not the zero value.
// derive(Json)
Distance_Metric_Json :: union #no_nil {
	Distance_Metric_Json_Spherical,
	Distance_Metric_Json_Planar,
}
Distance_Metric_Json_Spherical :: struct {
	radius_m: f64 `default:"MEAN_EARTH_RADIUS_M"`,
}
Distance_Metric_Json_Planar :: struct {}

// Descriptor for `Host_Op.Register_Projection`.
// derive(Json)
Projection_Desc_Json :: struct {
	name:            string, // Owned.
	tile_matrix_set: Tile_Matrix_Set_Json,
	// When nil, defaults to `tile_matrix_set_json_full_bounds(tile_matrix_set)`.
	valid_bounds:    Maybe(Crs_Bounds_Json) `json:",optional"`,
	latitude_range:  [2]f64,
	meters_per_unit: f64 `default:"1"`,
	wraps:           bool `json:",optional"`,
	distance_metric: Distance_Metric_Json `default:"Distance_Metric_Json_Spherical{radius_m = MEAN_EARTH_RADIUS_M}"`,
}

projection_desc_json_clone :: proc(
	self: ^Projection_Desc_Json,
	allocator := context.allocator,
) -> Projection_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

projection_desc_json_destroy :: proc(self: ^Projection_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

projection_desc_json_equal :: proc(a, b: ^Projection_Desc_Json) -> bool {
	return a^ == b^
}

// Style extension member registration

// derive(Json)
Member_Place_Json :: enum {
	Root,
	Layer,
}

// Descriptor for `Host_Op.Register_Member`.
// derive(Json)
Member_Desc_Json :: struct {
	name:  string, // Owned.
	place: Member_Place_Json,
}

member_desc_json_clone :: proc(self: ^Member_Desc_Json, allocator := context.allocator) -> Member_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

member_desc_json_destroy :: proc(self: ^Member_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

member_desc_json_equal :: proc(a, b: ^Member_Desc_Json) -> bool {
	return a^ == b^
}

// Descriptor for `Host_Op.Register_Feature_Transform`.
// derive(Json)
Feature_Transform_Desc_Json :: struct {
	name: string, // Owned.
}

feature_transform_desc_json_clone :: proc(
	self: ^Feature_Transform_Desc_Json,
	allocator := context.allocator,
) -> Feature_Transform_Desc_Json {
	cloned := self^
	cloned.name = strings.clone(self.name, allocator)
	return cloned
}

feature_transform_desc_json_destroy :: proc(self: ^Feature_Transform_Desc_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

feature_transform_desc_json_equal :: proc(a, b: ^Feature_Transform_Desc_Json) -> bool {
	return a^ == b^
}

// Request of `Guest_Op.Sprite_Prepare`. Free it with `sprite_request_json_destroy`.
// derive(Json)
Sprite_Request_Json :: struct {
	name:    string, // Owned.
	// The asset's options, as JSON.
	options: string, // Owned.
	density: f32,
	// Whether the payload is the asset's file.
	file:    bool,
}

sprite_request_json_destroy :: proc(self: ^Sprite_Request_Json, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.options, allocator)
	self^ = {}
}

// Reply of `Guest_Op.Sprite_Prepare`, and request of `Guest_Op.Sprite_Create_Instance`.
// derive(Json)
Sprite_Info_Json :: struct {
	width:       u32,
	height:      u32,
	pixel_ratio: f32,
	sdf:         bool,
	// Whether the payload is a recipe that an instance draws from, not pixels.
	render:      bool,
}

// Writes what crosses as JSON.
@(private)
descriptor_to_json :: proc {
	layer_desc_json_to_json,
	program_desc_json_to_json,
	expr_function_desc_json_to_json,
	projection_desc_json_to_json,
	member_desc_json_to_json,
	feature_transform_desc_json_to_json,
	crs_bounds_json_to_json,
	sprite_request_json_to_json,
	sprite_info_json_to_json,
}

// Reads a `T`, one of the types that cross as JSON.
@(private)
descriptor_from_json :: proc(
	$T: typeid,
	source: serde_json.Source,
	allocator: runtime.Allocator,
) -> (
	result: T,
	err: serde_json.Error,
) {
	when T == Layer_Desc_Json {
		return layer_desc_json_from_json(source, allocator)
	} else when T == Program_Desc_Json {
		return program_desc_json_from_json(source, allocator)
	} else when T == Expr_Function_Desc_Json {
		return expr_function_desc_json_from_json(source, allocator)
	} else when T == Projection_Desc_Json {
		return projection_desc_json_from_json(source, allocator)
	} else when T == Member_Desc_Json {
		return member_desc_json_from_json(source, allocator)
	} else when T == Feature_Transform_Desc_Json {
		return feature_transform_desc_json_from_json(source, allocator)
	} else when T == Sprite_Request_Json {
		return sprite_request_json_from_json(source, allocator)
	} else when T == Sprite_Info_Json {
		return sprite_info_json_from_json(source, allocator)
	}
}

// `==` of two `Maybe`s whose values it can't compare.
@(private = "file")
maybe_equal :: proc(a, b: ^Maybe($T), equal: proc(a, b: ^T) -> bool) -> bool {
	x, x_ok := &a.?
	y, y_ok := &b.?
	return x_ok == y_ok && (!x_ok || equal(x, y))
}

@(private = "file")
bytes_equal :: proc(a, b: ^[dynamic]u8) -> bool {
	return slice.equal(a[:], b[:])
}

// Bytes in JSON are strict standard base64 with padding.

@(private)
base64_to_json :: proc(bytes_: ^[dynamic]u8, s: ^serde_json.Serializer) {
	serde_json.serializer_str(s, base64.encode(bytes_[:], allocator = context.temp_allocator))
}

// Text that `opt_base64_decode` refuses is an error with its message. Returns
// memory from `allocator`.
@(private)
base64_from_json :: proc(
	source: serde_json.Source,
	allocator := context.allocator,
) -> (
	bytes_: [dynamic]u8,
	err: serde_json.Error,
) {
	text := serde_json.read_string(source, context.temp_allocator) or_return
	decoded, decode_err := opt_base64_decode(text, allocator)
	if message, failed := decode_err.?; failed {
		return nil, serde_json.error_custom(message)
	}
	return decoded, nil
}

// The bytes of padded base64 `input`, from `allocator`, or a static message: a
// length that isn't a multiple of 4, a character outside the alphabet, padding
// before the last four characters, or padding bits that aren't zero. Not
// `base64.decode`, whose errors don't say these.
@(private)
opt_base64_decode :: proc(input: string, allocator := context.allocator) -> (out: [dynamic]u8, err: Maybe(string)) {
	if len(input) % 4 != 0 {
		return nil, "invalid base64 length"
	}
	out = make([dynamic]u8, 0, (len(input) / 4) * 3, allocator)
	if err = opt_base64_decode_chunks(input, &out); err != nil {
		delete(out)
		return nil, err
	}
	return out, nil
}

// Appends the bytes of `input`, whose length is a multiple of 4, to `out`.
@(private = "file")
opt_base64_decode_chunks :: proc(input: string, out: ^[dynamic]u8) -> (err: Maybe(string)) {
	for start := 0; start < len(input); start += 4 {
		chunk := input[start:start + 4]
		is_last := start + 4 == len(input)
		v0 := opt_base64_decode_char(chunk[0]) or_return
		v1 := opt_base64_decode_char(chunk[1]) or_return
		switch {
		case chunk[2] == '=' && chunk[3] == '=' && is_last:
			if v1 & 0x0f != 0 {
				return "non-zero base64 padding bits"
			}
			append(out, (v0 << 2) | (v1 >> 4))
		case chunk[3] == '=' && is_last:
			v2 := opt_base64_decode_char(chunk[2]) or_return
			if v2 & 0x03 != 0 {
				return "non-zero base64 padding bits"
			}
			append(out, (v0 << 2) | (v1 >> 4))
			append(out, (v1 << 4) | (v2 >> 2))
		case:
			v2 := opt_base64_decode_char(chunk[2]) or_return
			v3 := opt_base64_decode_char(chunk[3]) or_return
			append(out, (v0 << 2) | (v1 >> 4))
			append(out, (v1 << 4) | (v2 >> 2))
			append(out, (v2 << 6) | v3)
		}
	}
	return nil
}

@(private = "file")
opt_base64_decode_char :: proc(byte_: u8) -> (value: u8, err: Maybe(string)) {
	switch byte_ {
	case 'A' ..= 'Z':
		return byte_ - 'A', nil
	case 'a' ..= 'z':
		return byte_ - 'a' + 26, nil
	case '0' ..= '9':
		return byte_ - '0' + 52, nil
	case '+':
		return 62, nil
	case '/':
		return 63, nil
	}
	return 0, "invalid base64 character"
}
