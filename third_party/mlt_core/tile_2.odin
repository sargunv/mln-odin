package mln_third_party_mlt_core

import "base:intrinsics"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"

import "mln:support"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// The rows of the owned tile model: `Tile_Layer`, `Tile_Feature`, their
// builders, `Prop_Value` and `Prop_Value_Ref`, and the name and kind checks
// every layer runs. (`Extent`, `Column_Role` and `Prop_Kind` are tile.odin's.)

// Row-oriented working form for the optimizer.
//
// The `property_names` array is parallel to every `Tile_Feature.properties`
// array in this layer.
//
// Owns its name, column names and features; free it with `tile_layer_destroy`.
Tile_Layer :: struct {
	name:           string, // Owned.
	extent:         Extent,
	// Column names, parallel to `Tile_Feature.properties`. Owned, each.
	property_names: [dynamic]string,
	// Column types, parallel to `Tile_Feature.properties`.
	property_kinds: [dynamic]Prop_Kind,
	features:       [dynamic]Tile_Feature, // Owned.
	allocator:      mem.Allocator,
}

// A single map feature in row form.
//
// Owns its geometry and the strings of its properties, all from `allocator`;
// free it with `tile_feature_destroy`.
Tile_Feature :: struct {
	id:         Maybe(u64),
	// Geometry as a `geo_types` form. Owned.
	geometry:   geo_types.Geometry(i32),
	// One value per property column, in the same order as
	// `Tile_Layer.property_names`. Owned.
	properties: [dynamic]Prop_Value,
	allocator:  mem.Allocator,
}

Property_Key :: distinct int

// Copies `name`. Returns memory from `allocator`; free it with
// `tile_layer_destroy`.
tile_layer_make :: proc(
	name: string,
	extent: u32,
	allocator := context.allocator,
) -> (
	layer: Tile_Layer,
	err: Mlt_Error,
) {
	return tile_layer_with_capacity(name, extent, 0, allocator)
}

// Copies `name`. Returns memory from `allocator`; free it with
// `tile_layer_destroy`.
tile_layer_with_capacity :: proc(
	name: string,
	extent: u32,
	features: int,
	allocator := context.allocator,
) -> (
	layer: Tile_Layer,
	err: Mlt_Error,
) {
	validate_layer_name(name) or_return
	extent_value := extent_make(extent) or_return
	return {
			name = strings.clone(name, allocator),
			extent = extent_value,
			property_names = make([dynamic]string, allocator),
			property_kinds = make([dynamic]Prop_Kind, allocator),
			features = make([dynamic]Tile_Feature, 0, features, allocator),
			allocator = allocator,
		},
		nil
}

// Copies `name`; takes ownership of `property_names` (each name from
// `allocator`) and `features`, which it frees when it fails. Returns memory
// from `allocator`; free it with `tile_layer_destroy`.
@(private)
tile_layer_from_parts :: proc(
	name: string,
	extent: u32,
	property_names: [dynamic]string,
	features: [dynamic]Tile_Feature,
	allocator := context.allocator,
) -> (
	layer: Tile_Layer,
	err: Mlt_Error,
) {
	property_names := property_names
	features := features
	defer if err != nil {
		for n in property_names {
			delete(n, allocator)
		}
		delete(property_names)
		support.destroy_list(&features, tile_feature_destroy)
	}
	validate_layer_name(name) or_return
	extent_value := extent_make(extent) or_return
	validate_unique_names(property_names[:], .Property) or_return
	property_kinds := infer_kinds(property_names[:], features[:], allocator) or_return
	return {
			name = strings.clone(name, allocator),
			extent = extent_value,
			property_names = property_names,
			property_kinds = property_kinds,
			features = features,
			allocator = allocator,
		},
		nil
}

// Reject a column name any column of this layer already holds.
@(private = "file")
tile_layer_reject_name_in_use :: proc(self: ^Tile_Layer, name: string, role: Column_Role) -> Mlt_Error {
	taken := make([]Reject_Taken_Name_Taken, len(self.property_names), context.temp_allocator)
	for n, i in self.property_names {
		taken[i] = {n, .Property}
	}
	return reject_taken_name(name, role, taken)
}

// Copies `name`.
tile_layer_add_property :: proc(
	self: ^Tile_Layer,
	name: string,
	kind: Prop_Kind,
) -> (
	key: Property_Key,
	err: Mlt_Error,
) {
	tile_layer_reject_name_in_use(self, name, .Property) or_return
	for &feature in self.features {
		append(&feature.properties, prop_value_null(kind))
	}
	append(&self.property_names, strings.clone(name, self.allocator))
	append(&self.property_kinds, kind)
	return Property_Key(len(self.property_names) - 1), nil
}

// Takes ownership of `feature`, which it frees when it fails.
tile_layer_push_feature :: proc(self: ^Tile_Layer, feature: Tile_Feature) -> Mlt_Error {
	feature := feature
	if err := validate_kinds(self.property_kinds[:], &feature); err != nil {
		tile_feature_destroy(&feature)
		return err
	}
	append(&self.features, feature)
	return nil
}

// Copies `name`. Returns memory from `allocator`; free it with
// `tile_layer_builder_destroy` or take the layer with
// `tile_layer_builder_finish`.
tile_layer_builder :: proc(
	name: string,
	extent: u32,
	allocator := context.allocator,
) -> (
	builder: Tile_Layer_Builder,
	err: Mlt_Error,
) {
	return {layer = tile_layer_make(name, extent, allocator) or_return}, nil
}

// A builder for a layer with the name and extent of this one, and no columns or features.
//
// Returns memory from `allocator`; free it with `tile_layer_builder_destroy`
// or take the layer with `tile_layer_builder_finish`.
@(require_results)
tile_layer_builder_like :: proc(self: ^Tile_Layer, allocator := context.allocator) -> Tile_Layer_Builder {
	return {
		layer = {
			name = strings.clone(self.name, allocator),
			extent = self.extent,
			property_names = make([dynamic]string, allocator),
			property_kinds = make([dynamic]Prop_Kind, allocator),
			features = make([dynamic]Tile_Feature, allocator),
			allocator = allocator,
		},
	}
}

tile_layer_destroy :: proc(self: ^Tile_Layer) {
	delete(self.name, self.allocator)
	for n in self.property_names {
		delete(n, self.allocator)
	}
	delete(self.property_names)
	delete(self.property_kinds)
	support.destroy_list(&self.features, tile_feature_destroy)
	self^ = {}
}

// A deep copy. Returns memory from `allocator`; free it with
// `tile_layer_destroy`.
tile_layer_clone :: proc(self: ^Tile_Layer, allocator := context.allocator) -> Tile_Layer {
	names := make([dynamic]string, 0, len(self.property_names), allocator)
	for n in self.property_names {
		append(&names, strings.clone(n, allocator))
	}
	features := make([dynamic]Tile_Feature, 0, len(self.features), allocator)
	for &f in self.features {
		append(&features, tile_feature_clone(&f, allocator))
	}
	return {
		name = strings.clone(self.name, allocator),
		extent = self.extent,
		property_names = names,
		property_kinds = slice.clone_to_dynamic(self.property_kinds[:], allocator),
		features = features,
		allocator = allocator,
	}
}

tile_layer_equal :: proc(a, b: ^Tile_Layer) -> bool {
	if a.name != b.name ||
	   a.extent != b.extent ||
	   !slice.equal(a.property_names[:], b.property_names[:]) ||
	   !slice.equal(a.property_kinds[:], b.property_kinds[:]) ||
	   len(a.features) != len(b.features) {
		return false
	}
	for &f, i in a.features {
		if !tile_feature_equal(&f, &b.features[i]) {
			return false
		}
	}
	return true
}

// Takes ownership of `geometry`, which must come from `allocator`. Free the
// feature with `tile_feature_destroy`.
@(require_results)
tile_feature_make :: proc(geometry: geo_types.Geometry(i32), allocator := context.allocator) -> Tile_Feature {
	return {geometry = geometry, properties = make([dynamic]Prop_Value, allocator), allocator = allocator}
}

// Takes ownership of `geometry`, which must come from `allocator`. Free the
// feature with `tile_feature_destroy`.
@(require_results)
tile_feature_with_id :: proc(
	geometry: geo_types.Geometry(i32),
	id: u64,
	allocator := context.allocator,
) -> Tile_Feature {
	return {id = id, geometry = geometry, properties = make([dynamic]Prop_Value, allocator), allocator = allocator}
}

// Takes ownership of `value` (its string from the feature's allocator),
// which it frees when it fails.
tile_feature_set_property :: proc(self: ^Tile_Feature, key: Property_Key, value: Prop_Value) -> Mlt_Error {
	value := value
	index := int(key)
	if index < 0 || index >= len(self.properties) {
		prop_value_destroy(&value, self.allocator)
		return Mlt_Error_Unknown_Property{index = index, count = len(self.properties)}
	}
	prop := &self.properties[index]
	expected := prop_kind_from_prop_value(prop)
	actual := prop_kind_from_prop_value(&value)
	if actual != expected {
		prop_value_destroy(&value, self.allocator)
		return Mlt_Error_Property_Kind_Mismatch{index = index, expected = expected, actual = actual}
	}
	prop_value_destroy(prop, self.allocator)
	prop^ = value
	return nil
}

tile_feature_destroy :: proc(self: ^Tile_Feature) {
	geo_types.geometry_destroy(&self.geometry)
	support.destroy_list(&self.properties, prop_value_destroy, self.allocator)
	self^ = {}
}

// A deep copy. Returns memory from `allocator`; free it with
// `tile_feature_destroy`.
tile_feature_clone :: proc(self: ^Tile_Feature, allocator := context.allocator) -> Tile_Feature {
	properties := make([dynamic]Prop_Value, 0, len(self.properties), allocator)
	for &p in self.properties {
		append(&properties, prop_value_clone(&p, allocator))
	}
	return {
		id = self.id,
		geometry = geo_types.geometry_clone(&self.geometry, allocator),
		properties = properties,
		allocator = allocator,
	}
}

tile_feature_equal :: proc(a, b: ^Tile_Feature) -> bool {
	if a.id != b.id || !geo_types.geometry_equal(&a.geometry, &b.geometry) {
		return false
	}
	if len(a.properties) != len(b.properties) {
		return false
	}
	for &p, i in a.properties {
		if !prop_value_equal(&p, &b.properties[i]) {
			return false
		}
	}
	return true
}

// Owns its layer; free it with `tile_layer_builder_destroy`, or take the
// layer with `tile_layer_builder_finish`.
Tile_Layer_Builder :: struct {
	layer: Tile_Layer, // Owned.
}

// Copies `name`.
tile_layer_builder_add_property :: proc(
	self: ^Tile_Layer_Builder,
	name: string,
	kind: Prop_Kind,
) -> (
	key: Property_Key,
	err: Mlt_Error,
) {
	return tile_layer_add_property(&self.layer, name, kind)
}

// Takes ownership of `geometry`, which must come from the layer's
// allocator. The builder borrows `self` until it is finished or destroyed.
@(require_results)
tile_layer_builder_feature :: proc(
	self: ^Tile_Layer_Builder,
	geometry: geo_types.Geometry(i32),
) -> Tile_Feature_Builder {
	properties := make([dynamic]Prop_Value, 0, len(self.layer.property_kinds), self.layer.allocator)
	for kind in self.layer.property_kinds {
		append(&properties, prop_value_null(kind))
	}
	return {
		layer = self,
		feature = Tile_Feature{geometry = geometry, properties = properties, allocator = self.layer.allocator},
	}
}

// Declare every property column of `layer`, in its order.
//
// Returns memory from `allocator`; free it with `delete`.
tile_layer_builder_add_properties_like :: proc(
	self: ^Tile_Layer_Builder,
	layer: ^Tile_Layer,
	allocator := context.allocator,
) -> (
	keys: [dynamic]Property_Key,
	err: Mlt_Error,
) {
	keys = make([dynamic]Property_Key, allocator)
	for name, i in layer.property_names {
		key: Property_Key
		key, err = tile_layer_builder_add_property(self, name, layer.property_kinds[i])
		if err != nil {
			delete(keys)
			return nil, err
		}
		append(&keys, key)
	}
	return keys, nil
}

// A feature with the geometry and id of `feature`, and no values yet.
@(require_results)
tile_layer_builder_feature_like :: proc(self: ^Tile_Layer_Builder, feature: ^Tile_Feature) -> Tile_Feature_Builder {
	row := tile_layer_builder_feature(self, geo_types.geometry_clone(&feature.geometry, self.layer.allocator))
	row.feature.id = feature.id
	return row
}

// Takes ownership of `feature`, which it frees when it fails.
tile_layer_builder_push_feature :: proc(self: ^Tile_Layer_Builder, feature: Tile_Feature) -> Mlt_Error {
	return tile_layer_push_feature(&self.layer, feature)
}

// Moves the layer out and leaves the builder empty. Free the layer with
// `tile_layer_destroy`.
@(require_results)
tile_layer_builder_finish :: proc(self: ^Tile_Layer_Builder) -> Tile_Layer {
	layer := self.layer
	self.layer = {}
	return layer
}

tile_layer_builder_destroy :: proc(self: ^Tile_Layer_Builder) {
	tile_layer_destroy(&self.layer)
}

// Owns its feature until `tile_feature_builder_finish` pushes it; free an
// unfinished one with `tile_feature_builder_destroy`.
Tile_Feature_Builder :: struct {
	layer:   ^Tile_Layer_Builder, // Borrowed: valid until the builder is finished or destroyed.
	feature: Tile_Feature, // Owned.
}

tile_feature_builder_id :: proc(self: ^Tile_Feature_Builder, id: Maybe(u64)) -> ^Tile_Feature_Builder {
	self.feature.id = id
	return self
}

// Takes ownership of `value` (its string from the layer's allocator).
tile_feature_builder_property :: proc(
	self: ^Tile_Feature_Builder,
	key: Property_Key,
	value: Prop_Value,
) -> (
	builder: ^Tile_Feature_Builder,
	err: Mlt_Error,
) {
	tile_feature_set_property(&self.feature, key, value) or_return
	return self, nil
}

// Pushes the feature to the layer, which takes it (or frees it when it fails),
// and leaves the builder empty.
tile_feature_builder_finish :: proc(self: ^Tile_Feature_Builder) -> Mlt_Error {
	feature := self.feature
	self.feature = {}
	return tile_layer_builder_push_feature(self.layer, feature)
}

// Frees the feature of an unfinished builder.
tile_feature_builder_destroy :: proc(self: ^Tile_Feature_Builder) {
	tile_feature_destroy(&self.feature)
}

// A single typed value for one property of one feature.
//
// Mirrors the scalar variants of `Parsed_Property` at the per-feature
// level. `Shared_Dict` items are flattened: each sub-field becomes its own
// `Prop_Value_Str` entry in `Tile_Feature.properties`, with the
// corresponding entry in `Tile_Layer.property_names` set to
// `"prefix:suffix"`.
//
// `nil` in a variant is a null of that kind. A `Str` value owns its string; free
// it with `prop_value_destroy`.
Prop_Value :: union #no_nil {
	Prop_Value_Bool,
	Prop_Value_I8,
	Prop_Value_U8,
	Prop_Value_I32,
	Prop_Value_U32,
	Prop_Value_I64,
	Prop_Value_U64,
	Prop_Value_F32,
	Prop_Value_F64,
	Prop_Value_Str,
}

Prop_Value_Bool :: distinct Maybe(bool)
Prop_Value_I8 :: distinct Maybe(i8)
Prop_Value_U8 :: distinct Maybe(u8)
Prop_Value_I32 :: distinct Maybe(i32)
Prop_Value_U32 :: distinct Maybe(u32)
Prop_Value_I64 :: distinct Maybe(i64)
Prop_Value_U64 :: distinct Maybe(u64)
Prop_Value_F32 :: distinct Maybe(f32)
Prop_Value_F64 :: distinct Maybe(f64)
Prop_Value_Str :: distinct Maybe(string) // Owned.

// Frees a `Str` value's string, which came from `allocator`, and leaves the
// value a null of its kind.
prop_value_destroy :: proc(self: ^Prop_Value, allocator := context.allocator) {
	if v, ok := self.(Prop_Value_Str); ok {
		delete(v.? or_else "", allocator)
		self^ = Prop_Value_Str{}
	}
}

// Returns memory from `allocator`; free it with `prop_value_destroy`.
@(require_results)
prop_value_clone :: proc(self: ^Prop_Value, allocator := context.allocator) -> Prop_Value {
	text, _ := self.(Prop_Value_Str)
	if s, ok := text.?; ok {
		return Prop_Value_Str(strings.clone(s, allocator))
	}
	return self^
}

// The same variant with equal values (a NaN equals nothing).
@(require_results)
prop_value_equal :: proc(a, b: ^Prop_Value) -> bool {
	// Odin's union `==` takes a value to equal itself when both operands have
	// one address, so a NaN would; copies have two.
	x, y := a^, b^
	return x == y
}

// A borrowed, non-null per-feature property value.
//
// Nullability is lifted to `Column_Ref`: only non-null values appear in
// `feature_ref_iter_properties`.
Prop_Value_Ref :: union #no_nil {
	bool,
	i8,
	u8,
	i32,
	u32,
	i64,
	u64,
	f32,
	f64,
	string, // Borrowed: valid until the value it was read from is freed.
}

@(require_results)
prop_kind_from_prop_value :: proc(prop: ^Prop_Value) -> Prop_Kind {
	switch _ in prop {
	case Prop_Value_Bool:
		return .Bool
	case Prop_Value_I8:
		return .I8
	case Prop_Value_U8:
		return .U8
	case Prop_Value_I32:
		return .I32
	case Prop_Value_U32:
		return .U32
	case Prop_Value_I64:
		return .I64
	case Prop_Value_U64:
		return .U64
	case Prop_Value_F32:
		return .F32
	case Prop_Value_F64:
		return .F64
	case Prop_Value_Str:
		return .Str
	}
	return .Bool
}

// The null value of `kind`.
@(require_results)
prop_value_null :: proc(kind: Prop_Kind) -> Prop_Value {
	switch kind {
	case .Bool:
		return Prop_Value_Bool(nil)
	case .I8:
		return Prop_Value_I8(nil)
	case .U8:
		return Prop_Value_U8(nil)
	case .I32:
		return Prop_Value_I32(nil)
	case .U32:
		return Prop_Value_U32(nil)
	case .I64:
		return Prop_Value_I64(nil)
	case .U64:
		return Prop_Value_U64(nil)
	case .F32:
		return Prop_Value_F32(nil)
	case .F64:
		return Prop_Value_F64(nil)
	case .Str:
		return Prop_Value_Str(nil)
	}
	return Prop_Value_Bool(nil)
}

// The value, borrowed; `ok` is false for a null.
@(require_results)
prop_value_ref :: #force_inline proc(self: ^Prop_Value) -> (value: Prop_Value_Ref, ok: bool) {
	switch v in self {
	case Prop_Value_Bool:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_I8:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_U8:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_I32:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_U32:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_I64:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_U64:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_F32:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_F64:
		return Prop_Value_Ref(v.? or_return), true
	case Prop_Value_Str:
		return Prop_Value_Ref(v.? or_return), true
	}
	return
}

// The `Prop_Kind` of this value.
@(require_results)
prop_value_ref_kind :: #force_inline proc(self: Prop_Value_Ref) -> Prop_Kind {
	switch _ in self {
	case bool:
		return .Bool
	case i8:
		return .I8
	case u8:
		return .U8
	case i32:
		return .I32
	case u32:
		return .U32
	case i64:
		return .I64
	case u64:
		return .U64
	case f32:
		return .F32
	case f64:
		return .F64
	case string:
		return .Str
	}
	return .Bool
}

// The value, owned (a string copied into `allocator`; free it with
// `prop_value_destroy`).
@(require_results)
prop_value_from_prop_value_ref :: proc(value: Prop_Value_Ref, allocator := context.allocator) -> Prop_Value {
	switch v in value {
	case bool:
		return Prop_Value_Bool(v)
	case i8:
		return Prop_Value_I8(v)
	case u8:
		return Prop_Value_U8(v)
	case i32:
		return Prop_Value_I32(v)
	case u32:
		return Prop_Value_U32(v)
	case i64:
		return Prop_Value_I64(v)
	case u64:
		return Prop_Value_U64(v)
	case f32:
		return Prop_Value_F32(v)
	case f64:
		return Prop_Value_F64(v)
	case string:
		return Prop_Value_Str(strings.clone(v, allocator))
	}
	return Prop_Value_Bool(nil)
}

@(private = "file")
prop_value_ref_as_int :: proc(self: Prop_Value_Ref) -> Maybe(i128) {
	switch v in self {
	case i8:
		return i128(v)
	case u8:
		return i128(v)
	case i32:
		return i128(v)
	case u32:
		return i128(v)
	case i64:
		return i128(v)
	case u64:
		return i128(v)
	case bool, f32, f64, string:
		return nil
	}
	return nil
}

// The integer as a `T`; nil when there is none or it does not fit.
@(private = "file")
int_try_into :: proc($T: typeid, int_: Maybe(i128)) -> Maybe(T) where intrinsics.type_is_integer(T) {
	if v, ok := int_.?; ok && i128(min(T)) <= v && v <= i128(max(T)) {
		return T(v)
	}
	return nil
}

// `self` as a value of column kind `kind`.
//
// A matching kind is kept, an integer goes to another integer kind when it is in range,
// a float or integer goes to `F64`, rounded, and anything goes to `Str` as its text.
// Every other conversion, and an out-of-range integer, gives the null of `kind`.
//
// A string result comes from `allocator`; free it with `prop_value_destroy`. A
// float's text is `write_display_float`'s.
@(require_results)
prop_value_ref_coerce :: proc(self: Prop_Value_Ref, kind: Prop_Kind, allocator := context.allocator) -> Prop_Value {
	if prop_value_ref_kind(self) == kind {
		return prop_value_from_prop_value_ref(self, allocator)
	}
	int_ := prop_value_ref_as_int(self)
	switch kind {
	case .I8:
		return Prop_Value_I8(int_try_into(i8, int_))
	case .U8:
		return Prop_Value_U8(int_try_into(u8, int_))
	case .I32:
		return Prop_Value_I32(int_try_into(i32, int_))
	case .U32:
		return Prop_Value_U32(int_try_into(u32, int_))
	case .I64:
		return Prop_Value_I64(int_try_into(i64, int_))
	case .U64:
		return Prop_Value_U64(int_try_into(u64, int_))
	case .F64:
		if v, ok := self.(f32); ok {
			return Prop_Value_F64(f64(v))
		}
		if i, ok := int_.?; ok {
			return Prop_Value_F64(f64(i))
		}
		return Prop_Value_F64(nil)
	case .Str:
		b := strings.builder_make(allocator)
		switch v in self {
		case bool:
			strings.write_string(&b, "true" if v else "false")
		case i8:
			strings.write_i64(&b, i64(v))
		case u8:
			strings.write_u64(&b, u64(v))
		case i32:
			strings.write_i64(&b, i64(v))
		case u32:
			strings.write_u64(&b, u64(v))
		case i64:
			strings.write_i64(&b, v)
		case u64:
			strings.write_u64(&b, v)
		case f32:
			write_display_float(&b, v)
		case f64:
			write_display_float(&b, v)
		case string:
			strings.write_string(&b, v)
		}
		return Prop_Value_Str(strings.to_string(b))
	case .Bool, .F32:
		return prop_value_null(kind)
	}
	return prop_value_null(kind)
}

// How many of a ring's coordinates MLT stores, which is all of them but a closing one.
@(require_results)
stored_ring_len :: proc(ring: ^geo_types.Line_String(i32)) -> int {
	return stored_len(ring.coords[:])
}

// Where each vertex a feature stores came from in its source.
//
// Owns its order; free it with `vertex_moves_destroy`.
@(private)
Vertex_Moves :: union #no_nil {
	// Every vertex kept its place.
	Vertex_Moves_Kept,
	// Entry `i` is the source position of the vertex stored at `i`. Owned.
	[dynamic]int,
}

@(private)
Vertex_Moves_Kept :: struct {}

@(private)
vertex_moves_destroy :: proc(self: ^Vertex_Moves) {
	if order, ok := self.([dynamic]int); ok {
		delete(order)
	}
	self^ = Vertex_Moves_Kept{}
}

// Returns memory from `allocator`; free it with `vertex_moves_destroy`.
@(private)
vertex_moves_clone :: proc(self: ^Vertex_Moves, allocator := context.allocator) -> Vertex_Moves {
	switch v in self {
	case Vertex_Moves_Kept:
		return Vertex_Moves_Kept{}
	case [dynamic]int:
		return slice.clone_to_dynamic(v[:], allocator)
	}
	return Vertex_Moves_Kept{}
}

@(private)
vertex_moves_equal :: proc(a, b: ^Vertex_Moves) -> bool {
	switch x in a {
	case Vertex_Moves_Kept:
		_, ok := b.(Vertex_Moves_Kept)
		return ok
	case [dynamic]int:
		y, ok := b.([dynamic]int)
		return ok && slice.equal(x[:], y[:])
	}
	return false
}

// `stored_ring_len` of a ring given as its coordinates.
@(private)
stored_len :: proc(coords: [][2]i32) -> int {
	if len(coords) > 1 && coords[len(coords) - 1] == coords[0] {
		return len(coords) - 1
	}
	return len(coords)
}

@(private)
validate_layer_name :: proc(name: string) -> Mlt_Error {
	if len(name) == 0 {
		return Mlt_Error_Missing_Layer_Name{}
	}
	return nil
}

// A column name in use.
@(private)
Reject_Taken_Name_Taken :: struct {
	name: string, // Borrowed: valid until the call returns.
	role: Column_Role,
}

// Reject a column name one of `taken` already holds, naming the kind of column that holds it.
//
// A layer has one namespace of column names, so this is the only rule every named column obeys.
// The error's name is copied into temp memory.
@(private)
reject_taken_name :: proc(name: string, role: Column_Role, taken: []Reject_Taken_Name_Taken) -> Mlt_Error {
	for t in taken {
		if t.name == name {
			return Mlt_Error_Duplicate_Column_Name {
				name = strings.clone(name, context.temp_allocator),
				role = role,
				taken_by = t.role,
			}
		}
	}
	return nil
}

// Reject a name repeated within one list of column names.
@(private = "file")
validate_unique_names :: proc(names: []string, role: Column_Role) -> Mlt_Error {
	// A linear scan, as column counts are small.
	// Empty names are allowed; real MVT tiles contain them.
	taken := make([]Reject_Taken_Name_Taken, len(names), context.temp_allocator)
	for name, i in names {
		reject_taken_name(name, role, taken[:i]) or_return
		taken[i] = {name, role}
	}
	return nil
}

// A feature holding a different number of values than the layer has columns.
@(private = "file")
prop_value_count_mismatch :: proc(expected: int, actual: int) -> Mlt_Error {
	return Mlt_Error_Property_Length_Mismatch{expected = expected, actual = actual}
}

// A value of a different kind than its column.
@(private = "file")
prop_value_kind_mismatch :: proc(index: int, expected: Prop_Kind, actual: Prop_Kind) -> Mlt_Error {
	return Mlt_Error_Property_Kind_Mismatch{index = index, expected = expected, actual = actual}
}

// The kind of each column, taken from the features that carry values for it.
//
// A column no feature carries a value for is `Prop_Kind.Str`. Returns memory
// from `allocator`; free it with `delete`.
@(private = "file")
infer_kinds :: proc(
	names: []string,
	features: []Tile_Feature,
	allocator := context.allocator,
) -> (
	result: [dynamic]Prop_Kind,
	err: Mlt_Error,
) {
	kinds := make([]Maybe(Prop_Kind), len(names), context.temp_allocator)
	for &feature in features {
		values := feature.properties[:]
		if len(values) != len(names) {
			return nil, prop_value_count_mismatch(len(names), len(values))
		}
		for &value, index in values {
			actual := prop_kind_from_prop_value(&value)
			if expected, ok := kinds[index].?; ok {
				if expected != actual {
					return nil, prop_value_kind_mismatch(index, expected, actual)
				}
			} else {
				kinds[index] = actual
			}
		}
	}
	result = make([dynamic]Prop_Kind, 0, len(kinds), allocator)
	for kind in kinds {
		append(&result, kind.? or_else .Str)
	}
	return result, nil
}

// Check a feature's values for one kind of column: one per column, of the column's kind.
@(private = "file")
validate_kinds :: proc(kinds: []Prop_Kind, feature: ^Tile_Feature) -> Mlt_Error {
	values := feature.properties[:]
	if len(values) != len(kinds) {
		return prop_value_count_mismatch(len(kinds), len(values))
	}
	for &value, index in values {
		expected := kinds[index]
		actual := prop_kind_from_prop_value(&value)
		if actual != expected {
			return prop_value_kind_mismatch(index, expected, actual)
		}
	}
	return nil
}

// Writes `NaN`, `inf` and `-inf` by name, and a finite value as its shortest
// round-trip digits with at least one fraction digit in decimal notation (`0.0`,
// `-0.0`, `16777216.0`), else as `1e-7` or `3.4028235e+38`.
@(private = "file")
write_display_float :: proc(b: ^strings.Builder, x: $F) where F == f64 || F == f32 {
	switch {
	case x != x:
		strings.write_string(b, "NaN")
	case math.is_inf(x):
		strings.write_string(b, "inf" if x > 0 else "-inf")
	case:
		when F == f64 {
			serde_json.write_f64(b, x)
		} else {
			serde_json.write_f32(b, x)
		}
	}
}
