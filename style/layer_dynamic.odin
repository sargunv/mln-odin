package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// Runtime-defined style layer types, properties, and values.
//
// Built-in layer types implement `Style_Layer_Type_Type` at compile time. A
// dynamic layer type (`Dynamic_Style_Layer_Type`) implements
// `Erased_Style_Layer_Type` directly from a validated runtime property schema
// (`Dynamic_Layer_Desc`), reusing `Property_Value`, `Transitionable_Value`,
// `Transitioning_Value`, and `Evaluated` through `Dynamic_Value(S)`, so that
// transitions, global state and the wire work as for a static layer type.
//
// Most procs of a `Dynamic_Value` or a `Dynamic_Map_Value` are a type switch
// whose cases call one parametric proc on the variant's value.

// Maximum number of properties (paint + layout) in a dynamic layer type.
MAX_DYNAMIC_PROPERTIES :: 256

// Maximum number of data-driven paint properties (`u64` `constants_mask`).
MAX_DYNAMIC_DATA_DRIVEN_PAINT :: 64

// A dynamic property's type and default value.
//
// A tree owns its strings and its map's inner default, all from one allocator:
// free it with `dynamic_default_destroy`.
Dynamic_Default :: union #no_nil {
	f32,
	bool,
	Color,
	[2]f32,
	Lat_Lng,
	Rotation,
	string, // Owned.
	Dynamic_Default_Enum,
	// Keyed map from string names to values of a scalar `Dynamic_Default`
	// (default: empty map; the inner default sets the value type and
	// per-entry fallback). Nested maps are rejected by
	// `dynamic_style_layer_type_create`. Owned.
	^Dynamic_Default,
}

// The variants of an enum property, and the index of its default.
Dynamic_Default_Enum :: struct {
	variants: [dynamic]string, // Owned, and so are the strings.
	default:  u32,
}

// Returns memory from `allocator`; free it with `dynamic_default_destroy`.
@(require_results)
dynamic_default_clone :: proc(d: ^Dynamic_Default, allocator := context.allocator) -> Dynamic_Default {
	switch &v in d {
	case f32, bool, Color, [2]f32, Lat_Lng, Rotation:
		return d^
	case string:
		return strings.clone(v, allocator)
	case Dynamic_Default_Enum:
		variants := make([dynamic]string, 0, len(v.variants), allocator)
		for variant in v.variants {
			append(&variants, strings.clone(variant, allocator))
		}
		return Dynamic_Default_Enum{variants = variants, default = v.default}
	case ^Dynamic_Default:
		inner := new(Dynamic_Default, allocator)
		inner^ = dynamic_default_clone(v, allocator)
		return inner
	}
	return {}
}

// Frees the strings and the inner default, which came from `allocator`.
dynamic_default_destroy :: proc(d: ^Dynamic_Default, allocator := context.allocator) {
	switch &v in d {
	case f32, bool, Color, [2]f32, Lat_Lng, Rotation:
	case string:
		delete(v, allocator)
	case Dynamic_Default_Enum:
		for variant in v.variants {
			delete(variant, allocator)
		}
		delete(v.variants)
	case ^Dynamic_Default:
		dynamic_default_destroy(v, allocator)
		free(v, allocator)
	}
	d^ = {}
}

// Whether both are the same variant with equal values.
@(require_results)
dynamic_default_equal :: proc(a, b: ^Dynamic_Default) -> bool {
	switch &x in a {
	case f32:
		y, ok := b.(f32)
		return ok && x == y
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case Color:
		y, ok := b.(Color)
		return ok && x == y
	case [2]f32:
		y, ok := b.([2]f32)
		return ok && x == y
	case Lat_Lng:
		y, ok := b.(Lat_Lng)
		return ok && x == y
	case Rotation:
		y, ok := b.(Rotation)
		return ok && x == y
	case string:
		y, ok := b.(string)
		return ok && x == y
	case Dynamic_Default_Enum:
		y, ok := &b.(Dynamic_Default_Enum)
		return ok && slice.equal(x.variants[:], y.variants[:]) && x.default == y.default
	case ^Dynamic_Default:
		y, ok := b.(^Dynamic_Default)
		return ok && dynamic_default_equal(x, y)
	}
	return false
}

// Whether values of this type interpolate between stops/transitions.
@(require_results)
dynamic_default_is_interpolated :: proc(d: ^Dynamic_Default) -> bool {
	switch v in d {
	case f32:
		return value_converter_interpolated(f32)
	case bool:
		return value_converter_interpolated(bool)
	case Color:
		return value_converter_interpolated(Color)
	case [2]f32:
		return value_converter_interpolated([2]f32)
	case Lat_Lng:
		return value_converter_interpolated(Lat_Lng)
	case Rotation:
		return value_converter_interpolated(Rotation)
	case string, Dynamic_Default_Enum:
		return value_converter_interpolated(string)
	case ^Dynamic_Default:
		return dynamic_default_is_interpolated(v)
	}
	return false
}

// Whether a paint property of this type can be bound as a vertex attribute
// in dynamic paint binders (`Float`, `Color`, `Vec2`, `Rotation`, `Enum`,
// `Bool`, or a `Map` of any of those).
@(require_results)
dynamic_default_supports_paint_binder :: proc(d: ^Dynamic_Default) -> bool {
	switch v in d {
	case f32, Color, [2]f32, Rotation, Dynamic_Default_Enum, bool:
		return true
	case string, Lat_Lng:
		return false
	case ^Dynamic_Default:
		return dynamic_default_supports_paint_binder(v)
	}
	return false
}

// Whether a paint property of this type transitions by default.
@(require_results)
dynamic_default_default_transitions :: proc(d: ^Dynamic_Default) -> bool {
	switch v in d {
	case f32, Color, [2]f32, Lat_Lng, Rotation:
		return true
	case bool, string, Dynamic_Default_Enum:
		return false
	case ^Dynamic_Default:
		return dynamic_default_default_transitions(v)
	}
	return false
}

// A map without entries at stage `S`. Returns memory from `allocator`.
@(private = "file")
@(require_results)
map_of_default :: proc(
	$T: typeid,
	$S: Stage,
	allocator := context.allocator,
) -> intrinsics.type_field_type(Map_Of(T), STAGE[S]) {
	when S == .Transitioning {
		return transitioning_map_default(T, allocator)
	} else when S == .Possibly_Evaluated {
		return evaluated_map_default(T, allocator)
	} else {
		return {}
	}
}

// An undefined `Dynamic_Map_Value` at stage `S` matching this default's
// (inner) type. Returns memory from `allocator`; free it with
// `dynamic_map_value_destroy`.
@(private = "file")
@(require_results)
dynamic_default_undefined_map :: proc(
	d: ^Dynamic_Default,
	$S: Stage,
	allocator := context.allocator,
) -> Dynamic_Map_Value(S) {
	switch v in d {
	case f32:
		return Dynamic_Map_Value_Float(S){map_of_default(f32, S, allocator)}
	case bool:
		return Dynamic_Map_Value_Bool(S){map_of_default(bool, S, allocator)}
	case Color:
		return Dynamic_Map_Value_Color(S){map_of_default(Color, S, allocator)}
	case [2]f32:
		return Dynamic_Map_Value_Vec2(S){map_of_default([2]f32, S, allocator)}
	case Lat_Lng:
		return Dynamic_Map_Value_Lat_Lng(S){map_of_default(Lat_Lng, S, allocator)}
	case Rotation:
		return Dynamic_Map_Value_Rotation(S){map_of_default(Rotation, S, allocator)}
	case string:
		return Dynamic_Map_Value_String(S){map_of_default(string, S, allocator)}
	case Dynamic_Default_Enum:
		return Dynamic_Map_Value_Enum(S){map_of_default(string, S, allocator)}
	case ^Dynamic_Default:
		return dynamic_default_undefined_map(v, S, allocator)
	}
	return {}
}

// An undefined `Dynamic_Value` at stage `S` matching this default's type.
// Returns memory from `allocator`; free it with `dynamic_value_destroy`.
@(private = "file")
@(require_results)
dynamic_default_undefined :: proc(d: ^Dynamic_Default, $S: Stage, allocator := context.allocator) -> Dynamic_Value(S) {
	// The zero value is undefined at every stage; only a map needs its
	// allocator.
	switch v in d {
	case f32:
		return Dynamic_Value_Float(S){}
	case bool:
		return Dynamic_Value_Bool(S){}
	case Color:
		return Dynamic_Value_Color(S){}
	case [2]f32:
		return Dynamic_Value_Vec2(S){}
	case Lat_Lng:
		return Dynamic_Value_Lat_Lng(S){}
	case Rotation:
		return Dynamic_Value_Rotation(S){}
	case string:
		return Dynamic_Value_String(S){}
	case Dynamic_Default_Enum:
		return Dynamic_Value_Enum(S){}
	case ^Dynamic_Default:
		return Dynamic_Value_Map(S){dynamic_default_undefined_map(v, S, allocator)}
	}
	return {}
}

// An undefined `Dynamic_Property_Value` matching this default's type.
// Returns memory from `allocator`; free it with `dynamic_value_destroy`.
@(require_results)
dynamic_default_undefined_value :: proc(
	d: ^Dynamic_Default,
	allocator := context.allocator,
) -> Dynamic_Property_Value {
	return dynamic_default_undefined(d, .Unevaluated, allocator)
}

// An undefined `Dynamic_Transitionable` matching this default's type.
// Returns memory from `allocator`; free it with `dynamic_value_destroy`.
@(require_results)
dynamic_default_undefined_transitionable :: proc(
	d: ^Dynamic_Default,
	allocator := context.allocator,
) -> Dynamic_Transitionable {
	return dynamic_default_undefined(d, .Transitionable, allocator)
}

// The name of the default variant of `e`, or `""` for an index out of its
// range. Borrows `e`.
@(private = "file")
@(require_results)
default_variant :: proc(e: ^Dynamic_Default_Enum) -> string {
	index := int(e.default)
	return e.variants[index] if index < len(e.variants) else ""
}

// Whether `s` is a variant of `e`.
@(private = "file")
@(require_results)
has_variant :: proc(e: ^Dynamic_Default_Enum, s: string) -> bool {
	return slice.contains(e.variants[:], s)
}

// A default constant `Dynamic_Evaluated` matching this default's value.
// Returns memory from `allocator`; free it with `dynamic_value_destroy`.
@(require_results)
dynamic_default_default_evaluated :: proc(d: ^Dynamic_Default, allocator := context.allocator) -> Dynamic_Evaluated {
	switch &v in d {
	case f32:
		return Dynamic_Value_Float(.Possibly_Evaluated){v}
	case bool:
		return Dynamic_Value_Bool(.Possibly_Evaluated){v}
	case Color:
		return Dynamic_Value_Color(.Possibly_Evaluated){v}
	case [2]f32:
		return Dynamic_Value_Vec2(.Possibly_Evaluated){v}
	case Lat_Lng:
		return Dynamic_Value_Lat_Lng(.Possibly_Evaluated){v}
	case Rotation:
		return Dynamic_Value_Rotation(.Possibly_Evaluated){v}
	case string:
		return Dynamic_Value_String(.Possibly_Evaluated){strings.clone(v, allocator)}
	case Dynamic_Default_Enum:
		return Dynamic_Value_Enum(.Possibly_Evaluated){strings.clone(default_variant(&v), allocator)}
	case ^Dynamic_Default:
		return Dynamic_Value_Map(.Possibly_Evaluated){dynamic_default_undefined_map(v, .Possibly_Evaluated, allocator)}
	}
	return {}
}

// Whether `value` is a map of this (inner) default's type.
@(private = "file")
@(require_results)
dynamic_default_matches_map :: proc(d: ^Dynamic_Default, value: ^Dynamic_Map_Value($S)) -> bool {
	switch _ in d {
	case f32:
		_, ok := value.(Dynamic_Map_Value_Float(S))
		return ok
	case bool:
		_, ok := value.(Dynamic_Map_Value_Bool(S))
		return ok
	case Color:
		_, ok := value.(Dynamic_Map_Value_Color(S))
		return ok
	case [2]f32:
		_, ok := value.(Dynamic_Map_Value_Vec2(S))
		return ok
	case Lat_Lng:
		_, ok := value.(Dynamic_Map_Value_Lat_Lng(S))
		return ok
	case Rotation:
		_, ok := value.(Dynamic_Map_Value_Rotation(S))
		return ok
	case string:
		_, ok := value.(Dynamic_Map_Value_String(S))
		return ok
	case Dynamic_Default_Enum:
		_, ok := value.(Dynamic_Map_Value_Enum(S))
		return ok
	case ^Dynamic_Default:
		return false
	}
	return false
}

// Whether `value` is of this default's type.
@(private = "file")
@(require_results)
dynamic_default_matches :: proc(d: ^Dynamic_Default, value: ^Dynamic_Value($S)) -> bool {
	switch v in d {
	case f32:
		_, ok := value.(Dynamic_Value_Float(S))
		return ok
	case bool:
		_, ok := value.(Dynamic_Value_Bool(S))
		return ok
	case Color:
		_, ok := value.(Dynamic_Value_Color(S))
		return ok
	case [2]f32:
		_, ok := value.(Dynamic_Value_Vec2(S))
		return ok
	case Lat_Lng:
		_, ok := value.(Dynamic_Value_Lat_Lng(S))
		return ok
	case Rotation:
		_, ok := value.(Dynamic_Value_Rotation(S))
		return ok
	case string:
		_, ok := value.(Dynamic_Value_String(S))
		return ok
	case Dynamic_Default_Enum:
		_, ok := value.(Dynamic_Value_Enum(S))
		return ok
	case ^Dynamic_Default:
		m, ok := &value.(Dynamic_Value_Map(S))
		return ok && dynamic_default_matches_map(v, &m.map_value)
	}
	return false
}

// A stage of a dynamic layer that reads the file a resource property's URL
// names (`Dynamic_Property_Desc.resource`).
Resource_Use_Flag :: enum {
	// Drawing reads the file: a tile lays out without waiting for it, and its
	// features draw once it has loaded.
	Draw,
	// The tile's layout reads the file, so the tile waits for it, as for its
	// glyphs and images.
	Layout,
}

// The stages of a dynamic layer that read a resource property's file.
Resource_Use :: distinct bit_set[Resource_Use_Flag;u32]

RESOURCE_USE_ALL :: Resource_Use{.Draw, .Layout}

// The set with these bits, or not ok when a bit names no stage.
@(require_results)
resource_use_from_bits :: proc(bits_: u32) -> (r: Resource_Use, ok: bool) {
	if bits_ &~ transmute(u32)RESOURCE_USE_ALL != 0 {
		return
	}
	return transmute(Resource_Use)bits_, true
}

// How a dynamic layer uses the file named by a resource property.
Resource_Spec :: struct {
	usage: Resource_Use,
	// Plugin-defined format tag passed to `decode_resource` and included in
	// the resource cache key.
	kind:  u32,
}

// Description of one property on a `Dynamic_Style_Layer_Type`.
//
// Owns its name and default, from one allocator: free it with
// `dynamic_property_desc_destroy`.
Dynamic_Property_Desc :: struct {
	// Style-spec property name (kebab-case). Owned.
	name:           string,
	scope:          Property_Scope,
	// Whether the property accepts feature-dependent expressions.
	data_driven:    bool,
	default:        Dynamic_Default, // Owned.
	// Shader vertex attribute name for dynamic paint binders; valid on `Paint`
	// + `data_driven` + (`Float` | `Color` | `Vec2` | `Rotation` | `Enum` |
	// `Bool`). Borrowed: a constant, or memory that outlives every copy of the
	// description.
	attribute:      Maybe(string),
	// Whether any change to this paint property requires tile relayout.
	paint_lays_out: bool,
	// Set when the property's value is the URL of a file the layer loads: a
	// `String` layout property of a geometry layer whose empty value names
	// no file.
	resource:       Maybe(Resource_Spec),
	// Whether this paint property interpolates across style transitions.
	transitions:    bool,
}

// Returns memory from `allocator`; free it with
// `dynamic_property_desc_destroy`.
@(require_results)
dynamic_property_desc_clone :: proc(
	d: ^Dynamic_Property_Desc,
	allocator := context.allocator,
) -> Dynamic_Property_Desc {
	clone := d^
	clone.name = strings.clone(d.name, allocator)
	clone.default = dynamic_default_clone(&d.default, allocator)
	return clone
}

// Frees the name and the default, which came from `allocator`.
dynamic_property_desc_destroy :: proc(d: ^Dynamic_Property_Desc, allocator := context.allocator) {
	delete(d.name, allocator)
	dynamic_default_destroy(&d.default, allocator)
	d^ = {}
}

@(require_results)
dynamic_property_desc_equal :: proc(a, b: ^Dynamic_Property_Desc) -> bool {
	return(
		a.name == b.name &&
		a.scope == b.scope &&
		a.data_driven == b.data_driven &&
		dynamic_default_equal(&a.default, &b.default) &&
		a.attribute == b.attribute &&
		a.paint_lays_out == b.paint_lays_out &&
		a.resource == b.resource &&
		a.transitions == b.transitions \
	)
}

// The flags and scope that `property_value_convert` reads.
@(private = "file")
@(require_results)
dynamic_property_desc_property_info :: proc(d: ^Dynamic_Property_Desc) -> Property_Info {
	// `property_value_convert` reads only the flags and scope of
	// `Property_Info`, never `name`.
	info := Property_Info {
		scope = d.scope,
	}
	if d.data_driven {
		info = property_info_data_driven(info)
	}
	if dynamic_default_is_interpolated(&d.default) {
		info = property_info_interpolated(info)
	}
	return info
}

// Destroys every property with the array's allocator, and frees the array.
@(private = "file")
property_descs_destroy :: proc(properties: ^[dynamic]Dynamic_Property_Desc) {
	support.destroy_all(properties[:], dynamic_property_desc_destroy, properties.allocator)
	delete(properties^)
	properties^ = {}
}

// Schema of a runtime-defined style layer type.
//
// Owns its properties, from the array's allocator: free it with
// `dynamic_layer_desc_destroy`.
Dynamic_Layer_Desc :: struct {
	// Its name is Borrowed: a constant, or memory that outlives the description
	// and its copies. `dynamic_style_layer_type_create` copies it.
	info:                      Layer_Type_Info,
	properties:                [dynamic]Dynamic_Property_Desc, // Owned.
	// Whether tile buckets for this layer report content elevation for
	// high-pitch tile cover and LOD horizons.
	reports_content_elevation: bool,
}

// Returns memory from `allocator`; free it with `dynamic_layer_desc_destroy`.
@(require_results)
dynamic_layer_desc_clone :: proc(d: ^Dynamic_Layer_Desc, allocator := context.allocator) -> Dynamic_Layer_Desc {
	properties := make([dynamic]Dynamic_Property_Desc, 0, len(d.properties), allocator)
	for &property in d.properties {
		append(&properties, dynamic_property_desc_clone(&property, allocator))
	}
	return Dynamic_Layer_Desc {
		info = d.info,
		properties = properties,
		reports_content_elevation = d.reports_content_elevation,
	}
}

// Destroys the properties with the array's allocator, not the info's name,
// which is borrowed.
dynamic_layer_desc_destroy :: proc(d: ^Dynamic_Layer_Desc) {
	property_descs_destroy(&d.properties)
	d^ = {}
}

// Why a `Dynamic_Layer_Desc` failed validation; nil is success.
//
// An error, and its strings, live in temp memory; a keeper copies it with
// `dynamic_layer_error_clone` and frees the copy with
// `dynamic_layer_error_destroy`. The comment of each variant's type is what
// `dynamic_layer_error_format` writes.
Dynamic_Layer_Error :: union {
	Dynamic_Layer_Error_Empty_Layer_Name,
	Dynamic_Layer_Error_Too_Many_Properties,
	Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties,
	Dynamic_Layer_Error_Empty_Property_Name,
	Dynamic_Layer_Error_Duplicate_Property_Name,
	Dynamic_Layer_Error_Transition_Name_Collision,
	Dynamic_Layer_Error_Empty_Enum_Variants,
	Dynamic_Layer_Error_Duplicate_Enum_Variant,
	Dynamic_Layer_Error_Invalid_Enum_Default,
	Dynamic_Layer_Error_Invalid_Attribute,
	Dynamic_Layer_Error_Duplicate_Attribute_Name,
	Dynamic_Layer_Error_Invalid_Resource,
	Dynamic_Layer_Error_Invalid_Layout_Property,
	Dynamic_Layer_Error_Invalid_Map_Property,
}

// "dynamic layer type name must not be empty"
Dynamic_Layer_Error_Empty_Layer_Name :: struct {}
// "dynamic layer type has {0} properties, exceeding the limit of
// {MAX_DYNAMIC_PROPERTIES}"
Dynamic_Layer_Error_Too_Many_Properties :: distinct int
// "dynamic layer type has {0} data-driven paint properties, exceeding the
// limit of {MAX_DYNAMIC_DATA_DRIVEN_PAINT}"
Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties :: distinct int
// "dynamic property name must not be empty"
Dynamic_Layer_Error_Empty_Property_Name :: struct {}
// "duplicate dynamic property name '{0}'"
Dynamic_Layer_Error_Duplicate_Property_Name :: distinct string
// "property '{0}' collides with a paint property transition name"
Dynamic_Layer_Error_Transition_Name_Collision :: distinct string
// "enum property '{0}' must declare at least one variant"
Dynamic_Layer_Error_Empty_Enum_Variants :: distinct string
// "enum property '{property}' has duplicate variant '{variant}'"
Dynamic_Layer_Error_Duplicate_Enum_Variant :: struct {
	property: string,
	variant:  string,
}
// "enum property '{property}' default {default} is out of range for {count}
// variants"
Dynamic_Layer_Error_Invalid_Enum_Default :: struct {
	property: string,
	default:  u32,
	count:    int,
}
// "invalid attribute on property '{property}': {reason}"
Dynamic_Layer_Error_Invalid_Attribute :: struct {
	property: string,
	reason:   string, // a constant
}
// "duplicate paint attribute name '{0}'"
Dynamic_Layer_Error_Duplicate_Attribute_Name :: distinct string
// "invalid resource property '{property}': {reason}"
Dynamic_Layer_Error_Invalid_Resource :: struct {
	property: string,
	reason:   string, // a constant
}
// "invalid layout property '{property}': {reason}"
Dynamic_Layer_Error_Invalid_Layout_Property :: struct {
	property: string,
	reason:   string, // a constant
}
// "invalid map property '{property}': {reason}"
Dynamic_Layer_Error_Invalid_Map_Property :: struct {
	property: string,
	reason:   string, // a constant
}

// A copy of `e` whose strings come from `allocator`; free it with
// `dynamic_layer_error_destroy`.
@(require_results)
dynamic_layer_error_clone :: proc(e: Dynamic_Layer_Error, allocator := context.allocator) -> Dynamic_Layer_Error {
	switch v in e {
	case Dynamic_Layer_Error_Empty_Layer_Name,
	     Dynamic_Layer_Error_Too_Many_Properties,
	     Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties,
	     Dynamic_Layer_Error_Empty_Property_Name:
		return e
	case Dynamic_Layer_Error_Duplicate_Property_Name:
		return Dynamic_Layer_Error_Duplicate_Property_Name(strings.clone(string(v), allocator))
	case Dynamic_Layer_Error_Transition_Name_Collision:
		return Dynamic_Layer_Error_Transition_Name_Collision(strings.clone(string(v), allocator))
	case Dynamic_Layer_Error_Empty_Enum_Variants:
		return Dynamic_Layer_Error_Empty_Enum_Variants(strings.clone(string(v), allocator))
	case Dynamic_Layer_Error_Duplicate_Enum_Variant:
		return Dynamic_Layer_Error_Duplicate_Enum_Variant {
			property = strings.clone(v.property, allocator),
			variant = strings.clone(v.variant, allocator),
		}
	case Dynamic_Layer_Error_Invalid_Enum_Default:
		return Dynamic_Layer_Error_Invalid_Enum_Default {
			property = strings.clone(v.property, allocator),
			default = v.default,
			count = v.count,
		}
	case Dynamic_Layer_Error_Invalid_Attribute:
		return Dynamic_Layer_Error_Invalid_Attribute {
			property = strings.clone(v.property, allocator),
			reason = v.reason,
		}
	case Dynamic_Layer_Error_Duplicate_Attribute_Name:
		return Dynamic_Layer_Error_Duplicate_Attribute_Name(strings.clone(string(v), allocator))
	case Dynamic_Layer_Error_Invalid_Resource:
		return Dynamic_Layer_Error_Invalid_Resource{property = strings.clone(v.property, allocator), reason = v.reason}
	case Dynamic_Layer_Error_Invalid_Layout_Property:
		return Dynamic_Layer_Error_Invalid_Layout_Property {
			property = strings.clone(v.property, allocator),
			reason = v.reason,
		}
	case Dynamic_Layer_Error_Invalid_Map_Property:
		return Dynamic_Layer_Error_Invalid_Map_Property {
			property = strings.clone(v.property, allocator),
			reason = v.reason,
		}
	}
	return {}
}

// Frees the strings of a copy that `dynamic_layer_error_clone` made from
// `allocator` (the reasons are constants).
dynamic_layer_error_destroy :: proc(e: ^Dynamic_Layer_Error, allocator := context.allocator) {
	switch v in e {
	case Dynamic_Layer_Error_Empty_Layer_Name,
	     Dynamic_Layer_Error_Too_Many_Properties,
	     Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties,
	     Dynamic_Layer_Error_Empty_Property_Name:
	case Dynamic_Layer_Error_Duplicate_Property_Name:
		delete(string(v), allocator)
	case Dynamic_Layer_Error_Transition_Name_Collision:
		delete(string(v), allocator)
	case Dynamic_Layer_Error_Empty_Enum_Variants:
		delete(string(v), allocator)
	case Dynamic_Layer_Error_Duplicate_Enum_Variant:
		delete(v.property, allocator)
		delete(v.variant, allocator)
	case Dynamic_Layer_Error_Invalid_Enum_Default:
		delete(v.property, allocator)
	case Dynamic_Layer_Error_Invalid_Attribute:
		delete(v.property, allocator)
	case Dynamic_Layer_Error_Duplicate_Attribute_Name:
		delete(string(v), allocator)
	case Dynamic_Layer_Error_Invalid_Resource:
		delete(v.property, allocator)
	case Dynamic_Layer_Error_Invalid_Layout_Property:
		delete(v.property, allocator)
	case Dynamic_Layer_Error_Invalid_Map_Property:
		delete(v.property, allocator)
	}
	e^ = nil
}

@(require_results)
dynamic_layer_error_equal :: proc(a, b: Dynamic_Layer_Error) -> bool {
	return a == b
}

// Writes the variant's message, as each variant's comment gives it.
dynamic_layer_error_format :: proc(b: ^strings.Builder, err: Dynamic_Layer_Error) {
	switch e in err {
	case Dynamic_Layer_Error_Empty_Layer_Name:
		strings.write_string(b, "dynamic layer type name must not be empty")
	case Dynamic_Layer_Error_Too_Many_Properties:
		fmt.sbprintf(
			b,
			"dynamic layer type has %d properties, exceeding the limit of %d",
			int(e),
			MAX_DYNAMIC_PROPERTIES,
		)
	case Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties:
		fmt.sbprintf(
			b,
			"dynamic layer type has %d data-driven paint properties, exceeding the limit of %d",
			int(e),
			MAX_DYNAMIC_DATA_DRIVEN_PAINT,
		)
	case Dynamic_Layer_Error_Empty_Property_Name:
		strings.write_string(b, "dynamic property name must not be empty")
	case Dynamic_Layer_Error_Duplicate_Property_Name:
		fmt.sbprintf(b, "duplicate dynamic property name '%s'", string(e))
	case Dynamic_Layer_Error_Transition_Name_Collision:
		fmt.sbprintf(b, "property '%s' collides with a paint property transition name", string(e))
	case Dynamic_Layer_Error_Empty_Enum_Variants:
		fmt.sbprintf(b, "enum property '%s' must declare at least one variant", string(e))
	case Dynamic_Layer_Error_Duplicate_Enum_Variant:
		fmt.sbprintf(b, "enum property '%s' has duplicate variant '%s'", e.property, e.variant)
	case Dynamic_Layer_Error_Invalid_Enum_Default:
		fmt.sbprintf(
			b,
			"enum property '%s' default %d is out of range for %d variants",
			e.property,
			e.default,
			e.count,
		)
	case Dynamic_Layer_Error_Invalid_Attribute:
		fmt.sbprintf(b, "invalid attribute on property '%s': %s", e.property, e.reason)
	case Dynamic_Layer_Error_Duplicate_Attribute_Name:
		fmt.sbprintf(b, "duplicate paint attribute name '%s'", string(e))
	case Dynamic_Layer_Error_Invalid_Resource:
		fmt.sbprintf(b, "invalid resource property '%s': %s", e.property, e.reason)
	case Dynamic_Layer_Error_Invalid_Layout_Property:
		fmt.sbprintf(b, "invalid layout property '%s': %s", e.property, e.reason)
	case Dynamic_Layer_Error_Invalid_Map_Property:
		fmt.sbprintf(b, "invalid map property '%s': %s", e.property, e.reason)
	}
}

// The paint property whose transition `name` names. Borrows `name`.
@(private = "file")
@(require_results)
strip_transition :: proc(name: string) -> (base: string, ok: bool) {
	SUFFIX :: "-transition"
	if !strings.has_suffix(name, SUFFIX) {
		return
	}
	return name[:len(name) - len(SUFFIX)], true
}

// Validates `desc`. The error lives in temp memory.
@(require_results)
validate_dynamic_layer_desc :: proc(desc: ^Dynamic_Layer_Desc) -> Dynamic_Layer_Error {
	if desc.info.name == "" {
		return Dynamic_Layer_Error_Empty_Layer_Name{}
	}
	if len(desc.properties) > MAX_DYNAMIC_PROPERTIES {
		return Dynamic_Layer_Error_Too_Many_Properties(len(desc.properties))
	}

	names := sorted_set_make(string, nil, allocator = context.temp_allocator)
	paint_names := sorted_set_make(string, nil, allocator = context.temp_allocator)
	attributes := sorted_set_make(string, nil, allocator = context.temp_allocator)
	data_driven_paint := 0

	for &prop in desc.properties {
		prop_name := prop.name
		if prop_name == "" {
			return Dynamic_Layer_Error_Empty_Property_Name{}
		}
		if !sorted_set_insert(&names, prop_name) {
			return Dynamic_Layer_Error_Duplicate_Property_Name(strings.clone(prop_name, context.temp_allocator))
		}
		if prop.scope == .Paint {
			sorted_set_insert(&paint_names, prop_name)
			if prop.data_driven {
				data_driven_paint += 1
			}
		}
		if e, ok := &prop.default.(Dynamic_Default_Enum); ok {
			validate_enum(prop_name, e.variants[:], e.default) or_return
		}
		if inner, is_map := prop.default.(^Dynamic_Default); is_map {
			if _, nested := inner.(^Dynamic_Default); nested {
				return Dynamic_Layer_Error_Invalid_Map_Property {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "nested map properties are not supported",
				}
			}
			if prop.scope != .Paint {
				return Dynamic_Layer_Error_Invalid_Map_Property {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "map properties are only supported in paint",
				}
			}
			if prop.paint_lays_out {
				return Dynamic_Layer_Error_Invalid_Map_Property {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "map properties cannot set paint_lays_out",
				}
			}
			if e, ok := &inner.(Dynamic_Default_Enum); ok {
				validate_enum(prop_name, e.variants[:], e.default) or_return
			}
		}
		if prop.scope == .Layout {
			if prop.transitions {
				return Dynamic_Layer_Error_Invalid_Layout_Property {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "layout properties do not support transitions",
				}
			}
			if prop.paint_lays_out {
				return Dynamic_Layer_Error_Invalid_Layout_Property {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "layout properties cannot set paint_lays_out",
				}
			}
		}
		if prop.resource != nil {
			validate_resource(desc, &prop) or_return
		}
		if attr, ok := prop.attribute.?; ok {
			if attr == "" {
				return Dynamic_Layer_Error_Invalid_Attribute {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "attribute name must not be empty",
				}
			}
			if prop.scope != .Paint {
				return Dynamic_Layer_Error_Invalid_Attribute {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "attributes are only supported on paint properties",
				}
			}
			if !prop.data_driven {
				return Dynamic_Layer_Error_Invalid_Attribute {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "attributes require a data-driven paint property",
				}
			}
			if !dynamic_default_supports_paint_binder(&prop.default) {
				return Dynamic_Layer_Error_Invalid_Attribute {
					property = strings.clone(prop_name, context.temp_allocator),
					reason = "attributes are not supported on String or LatLng paint properties",
				}
			}
			if !sorted_set_insert(&attributes, attr) {
				return Dynamic_Layer_Error_Duplicate_Attribute_Name(strings.clone(attr, context.temp_allocator))
			}
		}
	}

	if data_driven_paint > MAX_DYNAMIC_DATA_DRIVEN_PAINT {
		return Dynamic_Layer_Error_Too_Many_Data_Driven_Paint_Properties(data_driven_paint)
	}

	// Reject any property named `<paint>-transition` where `<paint>` is also
	// a paint property of this layer type.
	for &prop in desc.properties {
		if base, ok := strip_transition(prop.name); ok && sorted_set_contains(&paint_names, base) {
			return Dynamic_Layer_Error_Transition_Name_Collision(strings.clone(prop.name, context.temp_allocator))
		}
	}

	return nil
}

// Validates the variants and default index of the enum property
// `prop_name`. The error lives in temp memory.
@(private = "file")
@(require_results)
validate_enum :: proc(prop_name: string, variants: []string, default: u32) -> Dynamic_Layer_Error {
	if len(variants) == 0 {
		return Dynamic_Layer_Error_Empty_Enum_Variants(strings.clone(prop_name, context.temp_allocator))
	}
	if int(default) >= len(variants) {
		return Dynamic_Layer_Error_Invalid_Enum_Default {
			property = strings.clone(prop_name, context.temp_allocator),
			default = default,
			count = len(variants),
		}
	}
	seen_variants := sorted_set_make(string, nil, allocator = context.temp_allocator)
	for variant in variants {
		if !sorted_set_insert(&seen_variants, variant) {
			return Dynamic_Layer_Error_Duplicate_Enum_Variant {
				property = strings.clone(prop_name, context.temp_allocator),
				variant = strings.clone(variant, context.temp_allocator),
			}
		}
	}
	return nil
}

// Validates the resource property `prop` of `desc`. The error lives in temp
// memory.
@(private = "file")
@(require_results)
validate_resource :: proc(desc: ^Dynamic_Layer_Desc, prop: ^Dynamic_Property_Desc) -> Dynamic_Layer_Error {
	spec, ok := prop.resource.?
	if !ok {
		return nil
	}
	paint := prop.scope == .Paint
	_, is_string := prop.default.(string)
	reason: string
	if spec.usage == {} {
		reason = "resource properties must name at least one stage"
	} else if !is_string {
		reason = "resource properties hold a URL string"
	} else if paint && spec.usage != {.Draw} {
		reason = "only drawing reads a paint resource property"
	} else if paint && prop.data_driven {
		reason = "paint resource properties name one file for the layer"
	} else if !paint && desc.info.source != .Geometry {
		reason = "layout resource properties need a geometry layer"
	} else if prop.attribute != nil || prop.paint_lays_out {
		reason = "resource properties take no attribute and don't lay out paint"
	} else if prop.transitions {
		reason = "resource properties do not support transitions"
	} else {
		return nil
	}
	return Dynamic_Layer_Error_Invalid_Resource {
		property = strings.clone(prop.name, context.temp_allocator),
		reason = reason,
	}
}

// A validated, reference-counted runtime-defined style layer type: share one
// with `support.arc_clone`, and release it with `support.arc_release`. Crosses
// threads.
Dynamic_Style_Layer_Type :: struct {
	using arc:                 support.Arc,
	// The type's interface. Its owner is this block's header, so both share one
	// count.
	erased_style_layer_type:   Erased_Style_Layer_Type,
	// Its name is Owned: the copy `dynamic_style_layer_type_create` makes
	// of the description's.
	info:                      Layer_Type_Info,
	paint_properties:          [dynamic]Dynamic_Property_Desc, // Owned.
	layout_properties:         [dynamic]Dynamic_Property_Desc, // Owned.
	// `(scope, scope_slot)` sorted by the property's name.
	by_name:                   [dynamic]Dynamic_Style_Layer_Type_By_Name, // Owned.
	reports_content_elevation: bool,
}

// Where a property is: its index in its scope's list.
@(private = "file")
Dynamic_Style_Layer_Type_By_Name :: struct {
	scope: Property_Scope,
	slot:  int,
}

// Frees the info's name, the properties and `by_name`.
@(private)
dynamic_style_layer_type_destroy :: proc(inner: ^Dynamic_Style_Layer_Type) {
	if inner.arc.allocator.procedure != nil {
		// The copy `dynamic_style_layer_type_create` made.
		delete(inner.info.name, inner.arc.allocator)
	}
	property_descs_destroy(&inner.paint_properties)
	property_descs_destroy(&inner.layout_properties)
	delete(inner.by_name)
}

// The name of the property in `slot` of `scope`. Borrows `inner`.
@(private = "file")
@(require_results)
dynamic_style_layer_type_property_name :: proc(
	inner: ^Dynamic_Style_Layer_Type,
	scope: Property_Scope,
	slot: int,
) -> string {
	switch scope {
	case .Paint:
		return inner.paint_properties[slot].name
	case .Layout:
		return inner.layout_properties[slot].name
	}
	return ""
}

// Validates `desc` and constructs a `Dynamic_Style_Layer_Type`. Takes
// ownership of `desc` and copies its borrowed info name. Returns memory from
// `allocator` (one strong reference); release it with
// `support.arc_release`. The error lives in temp memory.
@(require_results)
dynamic_style_layer_type_create :: proc(
	desc: Dynamic_Layer_Desc,
	allocator := context.allocator,
) -> (
	t: ^Dynamic_Style_Layer_Type,
	err: Dynamic_Layer_Error,
) {
	desc := desc
	if err = validate_dynamic_layer_desc(&desc); err != nil {
		dynamic_layer_desc_destroy(&desc)
		return
	}

	// The properties move, so their arrays keep the description's allocator.
	properties_allocator := desc.properties.allocator if desc.properties.allocator.procedure != nil else allocator
	inner := support.arc_create(
		Dynamic_Style_Layer_Type {
			info = desc.info,
			paint_properties = make([dynamic]Dynamic_Property_Desc, properties_allocator),
			layout_properties = make([dynamic]Dynamic_Property_Desc, properties_allocator),
			by_name = make([dynamic]Dynamic_Style_Layer_Type_By_Name, 0, len(desc.properties), allocator),
			reports_content_elevation = desc.reports_content_elevation,
		},
		dynamic_style_layer_type_destroy,
		allocator,
	)
	inner.info.name = strings.clone(desc.info.name, allocator)
	inner.erased_style_layer_type = {
		owner  = &inner.arc,
		vtable = &dynamic_style_layer_type_vtable,
	}

	for prop in desc.properties {
		switch prop.scope {
		case .Paint:
			slot := len(inner.paint_properties)
			append(&inner.paint_properties, prop)
			append(&inner.by_name, Dynamic_Style_Layer_Type_By_Name{.Paint, slot})
		case .Layout:
			slot := len(inner.layout_properties)
			append(&inner.layout_properties, prop)
			append(&inner.by_name, Dynamic_Style_Layer_Type_By_Name{.Layout, slot})
		}
	}
	delete(desc.properties)
	sort_by(
		inner.by_name[:],
		proc(a, b: ^Dynamic_Style_Layer_Type_By_Name, inner: ^Dynamic_Style_Layer_Type) -> slice.Ordering {
			return slice.cmp(
				dynamic_style_layer_type_property_name(inner, a.scope, a.slot),
				dynamic_style_layer_type_property_name(inner, b.scope, b.slot),
			)
		},
		inner,
	)

	return inner, nil
}

// Whether the layout of the type's tiles reads files
// (`Resource_Use_Flag.Layout`).
@(require_results)
dynamic_style_layer_type_lays_out_resources :: proc(t: ^Dynamic_Style_Layer_Type) -> bool {
	for &prop in t.layout_properties {
		if spec, ok := prop.resource.?; ok && .Layout in spec.usage {
			return true
		}
	}
	return false
}

// The paint property in `slot`, or nil. Borrows `t`.
@(require_results)
dynamic_style_layer_type_paint_property :: proc(t: ^Dynamic_Style_Layer_Type, slot: int) -> ^Dynamic_Property_Desc {
	if slot < 0 || slot >= len(t.paint_properties) {
		return nil
	}
	return &t.paint_properties[slot]
}

// The layout property in `slot`, or nil. Borrows `t`.
@(require_results)
dynamic_style_layer_type_layout_property :: proc(t: ^Dynamic_Style_Layer_Type, slot: int) -> ^Dynamic_Property_Desc {
	if slot < 0 || slot >= len(t.layout_properties) {
		return nil
	}
	return &t.layout_properties[slot]
}

// Looks up a property by style-spec name, returning its scope and 0-based
// index within that scope.
@(require_results)
dynamic_style_layer_type_find_property :: proc(
	t: ^Dynamic_Style_Layer_Type,
	name: string,
) -> (
	scope: Property_Scope,
	slot: int,
	ok: bool,
) {
	Key :: struct {
		inner: ^Dynamic_Style_Layer_Type,
		name:  string,
	}
	idx := support.binary_search_by(
		t.by_name[:],
		Key{t, name},
		proc(item: Dynamic_Style_Layer_Type_By_Name, key: Key) -> slice.Ordering {
			return slice.cmp(dynamic_style_layer_type_property_name(key.inner, item.scope, item.slot), key.name)
		},
	) or_return
	found := t.by_name[idx]
	return found.scope, found.slot, true
}

// The property that `name` names, or whose `<name>-transition` it names
// (`is_transition`).
@(private)
@(require_results)
dynamic_style_layer_type_resolve :: proc(
	t: ^Dynamic_Style_Layer_Type,
	name: string,
) -> (
	scope: Property_Scope,
	slot: int,
	is_transition: bool,
	ok: bool,
) {
	if scope, slot, ok = dynamic_style_layer_type_find_property(t, name); ok {
		return scope, slot, false, true
	}
	base := strip_transition(name) or_return
	scope, slot = dynamic_style_layer_type_find_property(t, base) or_return
	if scope != .Paint {
		return {}, 0, false, false
	}
	return scope, slot, true, true
}

// Every paint property undefined. Returns memory from `allocator`; free each
// value with `dynamic_value_destroy`, then the array.
@(require_results)
dynamic_style_layer_type_default_paint :: proc(
	t: ^Dynamic_Style_Layer_Type,
	allocator := context.allocator,
) -> [dynamic]Dynamic_Transitionable {
	values := make([dynamic]Dynamic_Transitionable, 0, len(t.paint_properties), allocator)
	for &prop in t.paint_properties {
		append(&values, dynamic_default_undefined_transitionable(&prop.default, allocator))
	}
	return values
}

// Every layout property undefined. Returns memory from `allocator`; free
// each value with `dynamic_value_destroy`, then the array.
@(require_results)
dynamic_style_layer_type_default_layout :: proc(
	t: ^Dynamic_Style_Layer_Type,
	allocator := context.allocator,
) -> [dynamic]Dynamic_Property_Value {
	values := make([dynamic]Dynamic_Property_Value, 0, len(t.layout_properties), allocator)
	for &prop in t.layout_properties {
		append(&values, dynamic_default_undefined_value(&prop.default, allocator))
	}
	return values
}

// Every paint property's default, evaluated. Returns memory from
// `allocator`; free it with `dynamic_evaluated_paint_destroy`.
@(require_results)
dynamic_style_layer_type_default_evaluated_paint :: proc(
	t: ^Dynamic_Style_Layer_Type,
	allocator := context.allocator,
) -> Dynamic_Evaluated_Paint {
	values := make([dynamic]Dynamic_Evaluated, 0, len(t.paint_properties), allocator)
	for &prop in t.paint_properties {
		append(&values, dynamic_default_default_evaluated(&prop.default, allocator))
	}
	return Dynamic_Evaluated_Paint{values = values}
}

// Where a plugin resource URL comes from.
// derive(Debug, Wire)
Url_Origin :: enum u8 {
	// Written in the style, so it may name a local file.
	Style,
	// Can come from tile feature data, so it can't name a local file.
	Tile_Data,
}

// One dynamic keyed map property's value at stage `S`, parameterized by its
// scalar value type.
//
// A value tree from one allocator: free it with `dynamic_map_value_destroy`.
// derive(Wire)
Dynamic_Map_Value :: union($S: Stage) #no_nil {
	Dynamic_Map_Value_Float(S),
	Dynamic_Map_Value_Bool(S),
	Dynamic_Map_Value_Color(S),
	Dynamic_Map_Value_Vec2(S),
	Dynamic_Map_Value_Lat_Lng(S),
	Dynamic_Map_Value_Rotation(S),
	Dynamic_Map_Value_String(S),
	Dynamic_Map_Value_Enum(S),
}

Dynamic_Map_Value_Float :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(f32), STAGE[S]),
}
Dynamic_Map_Value_Bool :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(bool), STAGE[S]),
}
Dynamic_Map_Value_Color :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(Color), STAGE[S]),
}
Dynamic_Map_Value_Vec2 :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of([2]f32), STAGE[S]),
}
Dynamic_Map_Value_Lat_Lng :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(Lat_Lng), STAGE[S]),
}
Dynamic_Map_Value_Rotation :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(Rotation), STAGE[S]),
}
Dynamic_Map_Value_String :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(string), STAGE[S]),
}
Dynamic_Map_Value_Enum :: struct($S: Stage) {
	property_map: intrinsics.type_field_type(Map_Of(string), STAGE[S]),
}

// One dynamic property's value at stage `S`.
//
// A value tree from one allocator: free it with `dynamic_value_destroy`.
// derive(Wire)
Dynamic_Value :: union($S: Stage) #no_nil {
	Dynamic_Value_Float(S),
	Dynamic_Value_Bool(S),
	Dynamic_Value_Color(S),
	Dynamic_Value_Vec2(S),
	Dynamic_Value_Lat_Lng(S),
	Dynamic_Value_Rotation(S),
	Dynamic_Value_String(S),
	Dynamic_Value_Enum(S),
	Dynamic_Value_Map(S),
}

Dynamic_Value_Float :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(f32), STAGE[S]),
}
Dynamic_Value_Bool :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(bool), STAGE[S]),
}
Dynamic_Value_Color :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(Color), STAGE[S]),
}
Dynamic_Value_Vec2 :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of([2]f32), STAGE[S]),
}
Dynamic_Value_Lat_Lng :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(Lat_Lng), STAGE[S]),
}
Dynamic_Value_Rotation :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(Rotation), STAGE[S]),
}
Dynamic_Value_String :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(string), STAGE[S]),
}
Dynamic_Value_Enum :: struct($S: Stage) {
	style_value: intrinsics.type_field_type(Of(string), STAGE[S]),
}
Dynamic_Value_Map :: struct($S: Stage) {
	map_value: Dynamic_Map_Value(S),
}

// One dynamic property's style value (undefined, constant, or expression).
Dynamic_Property_Value :: Dynamic_Value(.Unevaluated)

// One dynamic paint property's value and transition options.
Dynamic_Transitionable :: Dynamic_Value(.Transitionable)

// One dynamic paint property in transition.
Dynamic_Transitioning :: Dynamic_Value(.Transitioning)

// One dynamic paint property evaluated for a frame.
Dynamic_Evaluated :: Dynamic_Value(.Possibly_Evaluated)

// What the type switches below call at more than one stage: one name for the
// same operation on each stage's type of value. The destroys free what came
// from `context.allocator`.

@(private = "file")
value_clone :: proc {
	property_value_clone,
	transitionable_value_clone,
	transitioning_value_clone,
	evaluated_clone,
}

@(private = "file")
value_destroy :: proc {
	property_value_destroy,
	transitionable_value_destroy,
	transitioning_value_destroy,
	evaluated_destroy,
}

@(private = "file")
value_equal :: proc {
	property_value_equal,
	transitionable_value_equal,
	evaluated_equal,
}

@(private = "file")
map_clone :: proc {
	property_map_value_clone,
	transitionable_map_clone,
	transitioning_map_clone,
	evaluated_map_clone,
}

@(private = "file")
map_destroy :: proc {
	property_map_value_destroy,
	transitionable_map_destroy,
	transitioning_map_destroy,
	evaluated_map_destroy,
}

@(private = "file")
map_equal :: proc {
	property_map_value_equal,
	transitionable_map_equal,
	evaluated_map_equal,
}

@(private = "file")
value_debug_format :: proc {
	property_value_debug_format,
	transitionable_value_debug_format,
	transitioning_value_debug_format,
	evaluated_debug_format,
}

@(private = "file")
map_debug_format :: proc {
	property_map_value_debug_format,
	transitionable_map_debug_format,
	transitioning_map_debug_format,
	evaluated_map_debug_format,
}

// The map as the style sets it: a `.Unevaluated` value, or a
// `.Transitionable` one's value. Borrows `m`.
@(private = "file")
map_as_set :: proc {
	property_map_value_as_set,
	transitionable_map_as_set,
}

@(private = "file")
@(require_results)
property_map_value_as_set :: #force_inline proc(m: ^Property_Map_Value($T)) -> ^Property_Map_Value(T) {
	return m
}

@(private = "file")
@(require_results)
transitionable_map_as_set :: #force_inline proc(m: ^Transitionable_Map($T)) -> ^Property_Map_Value(T) {
	return &m.value
}

@(private = "file")
map_dependencies :: proc {
	property_map_value_dependencies,
	transitionable_map_dependencies,
	transitioning_map_dependencies,
	evaluated_map_dependencies,
}

@(private = "file")
@(require_results)
transitionable_map_dependencies :: proc(m: ^Transitionable_Map($T)) -> Dependencies {
	return property_map_value_dependencies(&m.value)
}

@(private = "file")
map_collect_global_state_refs :: proc {
	property_map_value_collect_global_state_refs,
	transitionable_map_collect_global_state_refs,
	evaluated_map_collect_global_state_refs,
}

@(private = "file")
transitionable_map_collect_global_state_refs :: proc(m: ^Transitionable_Map($T), refs: ^Sorted_Set(string)) {
	property_map_value_collect_global_state_refs(&m.value, refs)
}

@(private = "file")
map_collect_host_function_refs :: proc {
	property_map_value_collect_host_function_refs,
	transitionable_map_collect_host_function_refs,
	evaluated_map_collect_host_function_refs,
}

@(private = "file")
transitionable_map_collect_host_function_refs :: proc(m: ^Transitionable_Map($T), refs: ^Sorted_Set(string)) {
	property_map_value_collect_host_function_refs(&m.value, refs)
}

// Frees the value `target` has, which came from `allocator`, and puts
// `value` there. Takes ownership of `value`.
@(private = "file")
replace_value :: proc(target: ^$T, value: T, allocator: runtime.Allocator) {
	when intrinsics.type_is_specialization_of(T, Property_Map_Value) {
		property_map_value_destroy(target, allocator)
	} else {
		property_value_destroy(target, allocator)
	}
	target^ = value
}

// Adds a copy, from `refs`'s allocator, of each of `names` that `refs` lacks.
// `names` may be nil.
@(private = "file")
extend_cloned :: proc(refs, names: ^Sorted_Set(string)) {
	if names == nil {
		return
	}
	allocator := refs.allocator if refs.allocator.procedure != nil else context.allocator
	for name in sorted_set_iter(names) {
		if !sorted_set_contains(refs, name) {
			sorted_set_insert(refs, strings.clone(name, allocator))
		}
	}
}

// A deep copy of `v`. Returns memory from `allocator`; free it with
// `dynamic_map_value_destroy`.
@(require_results)
dynamic_map_value_clone :: proc(v: ^Dynamic_Map_Value($S), allocator := context.allocator) -> Dynamic_Map_Value(S) {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		return Dynamic_Map_Value_Float(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Bool(S):
		return Dynamic_Map_Value_Bool(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Color(S):
		return Dynamic_Map_Value_Color(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Vec2(S):
		return Dynamic_Map_Value_Vec2(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Lat_Lng(S):
		return Dynamic_Map_Value_Lat_Lng(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Rotation(S):
		return Dynamic_Map_Value_Rotation(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_String(S):
		return Dynamic_Map_Value_String(S){map_clone(&x.property_map, allocator)}
	case Dynamic_Map_Value_Enum(S):
		return Dynamic_Map_Value_Enum(S){map_clone(&x.property_map, allocator)}
	}
	return {}
}

// Frees what the variant's value owns, which came from `allocator`.
dynamic_map_value_destroy :: proc(v: ^Dynamic_Map_Value($S), allocator := context.allocator) {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Bool(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Color(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Vec2(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Lat_Lng(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Rotation(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_String(S):
		map_destroy(&x.property_map, allocator)
	case Dynamic_Map_Value_Enum(S):
		map_destroy(&x.property_map, allocator)
	}
	v^ = {}
}

// Whether both are the same variant with equal values.
@(require_results)
dynamic_map_value_equal :: proc(a, b: ^Dynamic_Map_Value($S)) -> bool {
	switch &x in a {
	case Dynamic_Map_Value_Float(S):
		if y, ok := &b.(Dynamic_Map_Value_Float(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Bool(S):
		if y, ok := &b.(Dynamic_Map_Value_Bool(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Color(S):
		if y, ok := &b.(Dynamic_Map_Value_Color(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Vec2(S):
		if y, ok := &b.(Dynamic_Map_Value_Vec2(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Lat_Lng(S):
		if y, ok := &b.(Dynamic_Map_Value_Lat_Lng(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Rotation(S):
		if y, ok := &b.(Dynamic_Map_Value_Rotation(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_String(S):
		if y, ok := &b.(Dynamic_Map_Value_String(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Enum(S):
		if y, ok := &b.(Dynamic_Map_Value_Enum(S)); ok {
			return map_equal(&x.property_map, &y.property_map)
		}
	}
	return false
}

// A deep copy of `v`. Returns memory from `allocator`; free it with
// `dynamic_value_destroy`.
@(require_results)
dynamic_value_clone :: proc(v: ^Dynamic_Value($S), allocator := context.allocator) -> Dynamic_Value(S) {
	switch &x in v {
	case Dynamic_Value_Float(S):
		return Dynamic_Value_Float(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Bool(S):
		return Dynamic_Value_Bool(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Color(S):
		return Dynamic_Value_Color(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Vec2(S):
		return Dynamic_Value_Vec2(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Lat_Lng(S):
		return Dynamic_Value_Lat_Lng(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Rotation(S):
		return Dynamic_Value_Rotation(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_String(S):
		return Dynamic_Value_String(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Enum(S):
		return Dynamic_Value_Enum(S){value_clone(&x.style_value, allocator)}
	case Dynamic_Value_Map(S):
		return Dynamic_Value_Map(S){dynamic_map_value_clone(&x.map_value, allocator)}
	}
	return {}
}

// Frees what the variant's value owns, which came from `allocator`.
dynamic_value_destroy :: proc(v: ^Dynamic_Value($S), allocator := context.allocator) {
	switch &x in v {
	case Dynamic_Value_Float(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Bool(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Color(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Vec2(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Lat_Lng(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Rotation(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_String(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Enum(S):
		value_destroy(&x.style_value, allocator)
	case Dynamic_Value_Map(S):
		dynamic_map_value_destroy(&x.map_value, allocator)
	}
	v^ = {}
}

// Writes the variant's name around its map, as `dynamic_value_debug_format`
// does around a value.
@(private = "file")
write_map_value_debug :: proc(b: ^strings.Builder, v: ^Dynamic_Map_Value($S)) {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		strings.write_string(b, "Float(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Bool(S):
		strings.write_string(b, "Bool(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Color(S):
		strings.write_string(b, "Color(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Vec2(S):
		strings.write_string(b, "Vec2(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Lat_Lng(S):
		strings.write_string(b, "LatLng(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Rotation(S):
		strings.write_string(b, "Rotation(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_String(S):
		strings.write_string(b, "String(")
		map_debug_format(b, &x.property_map)
	case Dynamic_Map_Value_Enum(S):
		strings.write_string(b, "Enum(")
		map_debug_format(b, &x.property_map)
	}
	strings.write_byte(b, ')')
}

// Writes the variant's name around its value: `Float(..)`, `Bool(..)` and so
// on.
dynamic_value_debug_format :: proc(b: ^strings.Builder, v: ^Dynamic_Value($S)) {
	switch &x in v {
	case Dynamic_Value_Float(S):
		strings.write_string(b, "Float(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Bool(S):
		strings.write_string(b, "Bool(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Color(S):
		strings.write_string(b, "Color(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Vec2(S):
		strings.write_string(b, "Vec2(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Lat_Lng(S):
		strings.write_string(b, "LatLng(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Rotation(S):
		strings.write_string(b, "Rotation(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_String(S):
		strings.write_string(b, "String(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Enum(S):
		strings.write_string(b, "Enum(")
		value_debug_format(b, &x.style_value)
	case Dynamic_Value_Map(S):
		strings.write_string(b, "Map(")
		write_map_value_debug(b, &x.map_value)
	}
	strings.write_byte(b, ')')
}

// Whether both are of the same kind with equal values.
@(require_results)
dynamic_value_equal :: proc(a, b: ^Dynamic_Value($S)) -> bool {
	switch &x in a {
	case Dynamic_Value_Float(S):
		if y, ok := &b.(Dynamic_Value_Float(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Bool(S):
		if y, ok := &b.(Dynamic_Value_Bool(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Color(S):
		if y, ok := &b.(Dynamic_Value_Color(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Vec2(S):
		if y, ok := &b.(Dynamic_Value_Vec2(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Lat_Lng(S):
		if y, ok := &b.(Dynamic_Value_Lat_Lng(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Rotation(S):
		if y, ok := &b.(Dynamic_Value_Rotation(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_String(S):
		if y, ok := &b.(Dynamic_Value_String(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Enum(S):
		if y, ok := &b.(Dynamic_Value_Enum(S)); ok {
			return value_equal(&x.style_value, &y.style_value)
		}
	case Dynamic_Value_Map(S):
		if y, ok := &b.(Dynamic_Value_Map(S)); ok {
			return dynamic_map_value_equal(&x.map_value, &y.map_value)
		}
	}
	return false
}

// Converts a style JSON value for the map property `prop_name`, whose
// entries hold `inner`'s type. Returns memory from `allocator`; free it with
// `dynamic_map_value_destroy`. The error lives in temp memory.
@(private = "file")
@(require_results)
dynamic_map_value_convert :: proc(
	prop_name: string,
	inner: ^Dynamic_Default,
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	result: Dynamic_Map_Value(.Unevaluated),
	err: Maybe(Convertible_Error),
) {
	switch &d in inner {
	case f32:
		result = Dynamic_Map_Value_Float(.Unevaluated) {
			property_map_value_convert(f32, value, info, functions, allocator) or_return,
		}
	case bool:
		result = Dynamic_Map_Value_Bool(.Unevaluated) {
			property_map_value_convert(bool, value, info, functions, allocator) or_return,
		}
	case Color:
		result = Dynamic_Map_Value_Color(.Unevaluated) {
			property_map_value_convert(Color, value, info, functions, allocator) or_return,
		}
	case [2]f32:
		result = Dynamic_Map_Value_Vec2(.Unevaluated) {
			property_map_value_convert([2]f32, value, info, functions, allocator) or_return,
		}
	case Lat_Lng:
		result = Dynamic_Map_Value_Lat_Lng(.Unevaluated) {
			property_map_value_convert(Lat_Lng, value, info, functions, allocator) or_return,
		}
	case Rotation:
		result = Dynamic_Map_Value_Rotation(.Unevaluated) {
			property_map_value_convert(Rotation, value, info, functions, allocator) or_return,
		}
	case string:
		result = Dynamic_Map_Value_String(.Unevaluated) {
			property_map_value_convert(string, value, info, functions, allocator) or_return,
		}
	case Dynamic_Default_Enum:
		converted := property_map_value_convert(string, value, info, functions, allocator) or_return
		if entries := property_map_value_entries(&converted); entries != nil {
			it := sorted_map_iter(entries)
			for key, entry in sorted_map_iter_next(&it) {
				if s, ok := entry.(string); ok && !has_variant(&d, s) {
					error := convertible_error_makef(
						"invalid value '%s' for enum map property '%s' key '%s'",
						s,
						prop_name,
						key,
					)
					property_map_value_destroy(&converted)
					return {}, error
				}
			}
		}
		result = Dynamic_Map_Value_Enum(.Unevaluated){converted}
	case ^Dynamic_Default:
		err = convertible_error_make("nested map properties are not supported", context.temp_allocator)
	}
	return
}

// The property as the style sets it: of the value (`.Unevaluated`) or of the
// transitionable value's value (`.Transitionable`). Returns memory from
// `allocator`; free it with `style_property_destroy`.
@(require_results)
dynamic_map_value_style_property :: proc(
	v: ^Dynamic_Map_Value($S),
	allocator := context.allocator,
) -> Style_Property where S == .Unevaluated ||
	S == .Transitionable {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Bool(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Color(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Vec2(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Lat_Lng(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Rotation(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_String(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	case Dynamic_Map_Value_Enum(S):
		return property_map_value_style_property(map_as_set(&x.property_map), allocator)
	}
	return {}
}

@(require_results)
dynamic_map_value_is_undefined :: proc(v: ^Dynamic_Map_Value(.Unevaluated)) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Bool(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Color(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Vec2(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Lat_Lng(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Rotation(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_String(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	case Dynamic_Map_Value_Enum(.Unevaluated):
		return property_map_value_is_undefined(&x.property_map)
	}
	return false
}

@(require_results)
dynamic_map_value_is_data_driven :: proc(v: ^Dynamic_Map_Value(.Unevaluated)) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Bool(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Color(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Vec2(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Lat_Lng(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Rotation(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_String(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	case Dynamic_Map_Value_Enum(.Unevaluated):
		return property_map_value_is_data_driven(&x.property_map)
	}
	return false
}

// Whether `a` and `b` differ in a data-driven entry (of the value, or of
// the transitionable value's value); true for different kinds.
@(require_results)
dynamic_map_value_has_data_driven_property_difference :: proc(
	a, b: ^Dynamic_Map_Value($S),
) -> bool where S == .Unevaluated ||
	S == .Transitionable {
	switch &x in a {
	case Dynamic_Map_Value_Float(S):
		if y, ok := &b.(Dynamic_Map_Value_Float(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Bool(S):
		if y, ok := &b.(Dynamic_Map_Value_Bool(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Color(S):
		if y, ok := &b.(Dynamic_Map_Value_Color(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Vec2(S):
		if y, ok := &b.(Dynamic_Map_Value_Vec2(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Lat_Lng(S):
		if y, ok := &b.(Dynamic_Map_Value_Lat_Lng(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Rotation(S):
		if y, ok := &b.(Dynamic_Map_Value_Rotation(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_String(S):
		if y, ok := &b.(Dynamic_Map_Value_String(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	case Dynamic_Map_Value_Enum(S):
		if y, ok := &b.(Dynamic_Map_Value_Enum(S)); ok {
			return property_map_value_has_data_driven_property_difference(
				map_as_set(&x.property_map),
				map_as_set(&y.property_map),
			)
		}
	}
	return true
}

// The dependencies of every entry, at any stage.
@(require_results)
dynamic_map_value_dependencies :: proc(v: ^Dynamic_Map_Value($S)) -> Dependencies {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Bool(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Color(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Vec2(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Lat_Lng(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Rotation(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_String(S):
		return map_dependencies(&x.property_map)
	case Dynamic_Map_Value_Enum(S):
		return map_dependencies(&x.property_map)
	}
	return {}
}

// Adds the global-state keys every entry reads to `refs`. Takes the
// `.Unevaluated`, `.Transitionable` and `.Possibly_Evaluated` stages.
dynamic_map_value_collect_global_state_refs :: proc(
	v: ^Dynamic_Map_Value($S),
	refs: ^Sorted_Set(string),
) where S == .Unevaluated ||
	S == .Transitionable ||
	S == .Possibly_Evaluated {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Bool(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Color(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Vec2(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Lat_Lng(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Rotation(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_String(S):
		map_collect_global_state_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Enum(S):
		map_collect_global_state_refs(&x.property_map, refs)
	}
}

// Adds the host-function names every entry calls to `refs`. Takes the
// `.Unevaluated`, `.Transitionable` and `.Possibly_Evaluated` stages.
dynamic_map_value_collect_host_function_refs :: proc(
	v: ^Dynamic_Map_Value($S),
	refs: ^Sorted_Set(string),
) where S == .Unevaluated ||
	S == .Transitionable ||
	S == .Possibly_Evaluated {
	switch &x in v {
	case Dynamic_Map_Value_Float(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Bool(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Color(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Vec2(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Lat_Lng(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Rotation(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_String(S):
		map_collect_host_function_refs(&x.property_map, refs)
	case Dynamic_Map_Value_Enum(S):
		map_collect_host_function_refs(&x.property_map, refs)
	}
}

// The transition options. Borrows `v`.
@(private = "file")
@(require_results)
dynamic_map_value_options :: proc(v: ^Dynamic_Map_Value(.Transitionable)) -> ^Property_Transition {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Bool(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Color(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Vec2(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Rotation(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_String(.Transitionable):
		return &x.property_map.options
	case Dynamic_Map_Value_Enum(.Transitionable):
		return &x.property_map.options
	}
	return nil
}

@(private = "file")
dynamic_map_value_set_options :: proc(v: ^Dynamic_Map_Value(.Transitionable), options: Property_Transition) {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Bool(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Color(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Vec2(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Rotation(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_String(.Transitionable):
		x.property_map.options = options
	case Dynamic_Map_Value_Enum(.Transitionable):
		x.property_map.options = options
	}
}

// Whether the transitionable value's value equals `value`; false for
// different kinds.
@(private = "file")
@(require_results)
dynamic_map_value_value_eq :: proc(
	v: ^Dynamic_Map_Value(.Transitionable),
	value: ^Dynamic_Map_Value(.Unevaluated),
) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Float(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Bool(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Bool(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Color(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Color(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Vec2(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Vec2(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Lat_Lng(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Rotation(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Rotation(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_String(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_String(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	case Dynamic_Map_Value_Enum(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Enum(.Unevaluated)); ok {
			return property_map_value_equal(&x.property_map.value, &y.property_map)
		}
	}
	return false
}

// Replaces the transitionable value's value with `value` when the kinds
// match. Takes ownership of `value`.
@(private = "file")
dynamic_map_value_set_value :: proc(
	v: ^Dynamic_Map_Value(.Transitionable),
	value: Dynamic_Map_Value(.Unevaluated),
	allocator: runtime.Allocator,
) {
	value := value
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Float(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Bool(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Bool(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Color(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Color(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Vec2(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Vec2(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Lat_Lng(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Rotation(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Rotation(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_String(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_String(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	case Dynamic_Map_Value_Enum(.Transitionable):
		if y, ok := &value.(Dynamic_Map_Value_Enum(.Unevaluated)); ok {
			replace_value(&x.property_map.value, y.property_map, allocator)
			return
		}
	}
	dynamic_map_value_destroy(&value, allocator)
}

// Whether the transitionable values' values differ; true for different
// kinds.
@(private = "file")
@(require_results)
dynamic_map_value_value_differs :: proc(a, b: ^Dynamic_Map_Value(.Transitionable)) -> bool {
	switch &x in a {
	case Dynamic_Map_Value_Float(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Float(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Bool(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Bool(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Color(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Color(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Vec2(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Vec2(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Lat_Lng(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Rotation(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Rotation(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_String(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_String(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	case Dynamic_Map_Value_Enum(.Transitionable):
		if y, ok := &b.(Dynamic_Map_Value_Enum(.Transitionable)); ok {
			return !property_map_value_equal(&x.property_map.value, &y.property_map.value)
		}
	}
	return true
}

// The map without a transition. Returns memory from `allocator`; free it
// with `dynamic_map_value_destroy`.
@(private = "file")
@(require_results)
dynamic_map_value_untransitioned :: proc(
	v: ^Dynamic_Map_Value(.Transitionable),
	allocator := context.allocator,
) -> Dynamic_Map_Value(.Transitioning) {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		return Dynamic_Map_Value_Float(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Bool(.Transitionable):
		return Dynamic_Map_Value_Bool(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Color(.Transitionable):
		return Dynamic_Map_Value_Color(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Vec2(.Transitionable):
		return Dynamic_Map_Value_Vec2(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		return Dynamic_Map_Value_Lat_Lng(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Rotation(.Transitionable):
		return Dynamic_Map_Value_Rotation(.Transitioning) {
			transitionable_map_untransitioned(&x.property_map, allocator),
		}
	case Dynamic_Map_Value_String(.Transitionable):
		return Dynamic_Map_Value_String(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	case Dynamic_Map_Value_Enum(.Transitionable):
		return Dynamic_Map_Value_Enum(.Transitioning){transitionable_map_untransitioned(&x.property_map, allocator)}
	}
	return {}
}

// The map in transition from `prior`; untransitioned for different kinds.
// Takes ownership of `prior`. Returns memory from `allocator`; free it with
// `dynamic_map_value_destroy`.
@(private = "file")
@(require_results)
dynamic_map_value_transition :: proc(
	v: ^Dynamic_Map_Value(.Transitionable),
	parameters: ^Transition_Parameters,
	prior: Dynamic_Map_Value(.Transitioning),
	allocator := context.allocator,
) -> Dynamic_Map_Value(.Transitioning) {
	prior := prior
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Float(.Transitioning)); ok {
			return Dynamic_Map_Value_Float(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Bool(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Bool(.Transitioning)); ok {
			return Dynamic_Map_Value_Bool(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Color(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Color(.Transitioning)); ok {
			return Dynamic_Map_Value_Color(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Vec2(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Vec2(.Transitioning)); ok {
			return Dynamic_Map_Value_Vec2(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Lat_Lng(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Lat_Lng(.Transitioning)); ok {
			return Dynamic_Map_Value_Lat_Lng(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Rotation(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Rotation(.Transitioning)); ok {
			return Dynamic_Map_Value_Rotation(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_String(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_String(.Transitioning)); ok {
			return Dynamic_Map_Value_String(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	case Dynamic_Map_Value_Enum(.Transitionable):
		if y, ok := &prior.(Dynamic_Map_Value_Enum(.Transitioning)); ok {
			return Dynamic_Map_Value_Enum(.Transitioning) {
				transitionable_map_transition(&x.property_map, parameters, y.property_map, allocator),
			}
		}
	}
	dynamic_map_value_destroy(&prior, allocator)
	return dynamic_map_value_untransitioned(v, allocator)
}

@(private = "file")
@(require_results)
dynamic_map_value_has_transition :: proc(v: ^Dynamic_Map_Value(.Transitioning)) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Bool(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Color(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Vec2(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Lat_Lng(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Rotation(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_String(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	case Dynamic_Map_Value_Enum(.Transitioning):
		return transitioning_map_has_transition(&x.property_map)
	}
	return false
}

// Evaluates every entry, each falling back to `inner`'s default; an
// enum entry that evaluates to no variant takes the default variant. The
// undefined map of `inner`'s type when the kinds differ. Returns memory from
// `allocator`; free it with `dynamic_map_value_destroy`.
@(private = "file")
@(require_results)
dynamic_map_value_evaluate_with_previous :: proc(
	v: ^Dynamic_Map_Value(.Transitioning),
	inner: ^Dynamic_Default,
	parameters: ^Property_Evaluation_Parameters,
	previous: ^Dynamic_Map_Value(.Possibly_Evaluated),
	allocator := context.allocator,
) -> Dynamic_Map_Value(.Possibly_Evaluated) {
	switch &u in v {
	case Dynamic_Map_Value_Float(.Transitioning):
		d, d_ok := &inner.(f32)
		p, p_ok := &previous.(Dynamic_Map_Value_Float(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Float(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Bool(.Transitioning):
		d, d_ok := &inner.(bool)
		p, p_ok := &previous.(Dynamic_Map_Value_Bool(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Bool(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Color(.Transitioning):
		d, d_ok := &inner.(Color)
		p, p_ok := &previous.(Dynamic_Map_Value_Color(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Color(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					d^ == COLOR_NONE,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Vec2(.Transitioning):
		d, d_ok := &inner.([2]f32)
		p, p_ok := &previous.(Dynamic_Map_Value_Vec2(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Vec2(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Lat_Lng(.Transitioning):
		d, d_ok := &inner.(Lat_Lng)
		p, p_ok := &previous.(Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Rotation(.Transitioning):
		d, d_ok := &inner.(Rotation)
		p, p_ok := &previous.(Dynamic_Map_Value_Rotation(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_Rotation(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_String(.Transitioning):
		d, d_ok := &inner.(string)
		p, p_ok := &previous.(Dynamic_Map_Value_String(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Map_Value_String(.Possibly_Evaluated) {
				transitioning_map_evaluate_with_previous(
					&u.property_map,
					.Plain,
					parameters,
					d,
					false,
					&p.property_map,
					allocator,
				),
			}
		}
	case Dynamic_Map_Value_Enum(.Transitioning):
		d, d_ok := &inner.(Dynamic_Default_Enum)
		p, p_ok := &previous.(Dynamic_Map_Value_Enum(.Possibly_Evaluated))
		if d_ok && p_ok {
			def := default_variant(d)
			eval := transitioning_map_evaluate_with_previous(
				&u.property_map,
				.Plain,
				parameters,
				&def,
				false,
				&p.property_map,
				allocator,
			)
			for &entry in sorted_map_values(&eval.entries) {
				if s, ok := &entry.(string); ok && !has_variant(d, s^) {
					delete(s^, allocator)
					s^ = strings.clone(def, allocator)
				}
			}
			return Dynamic_Map_Value_Enum(.Possibly_Evaluated){eval}
		}
	}
	return dynamic_default_undefined_map(inner, .Possibly_Evaluated, allocator)
}

@(require_results)
dynamic_map_value_is_constant :: proc(v: ^Dynamic_Map_Value(.Possibly_Evaluated)) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Bool(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Color(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Vec2(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Rotation(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_String(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	case Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		return evaluated_map_is_constant(&x.property_map)
	}
	return false
}

@(require_results)
dynamic_map_value_is_key_constant :: proc(v: ^Dynamic_Map_Value(.Possibly_Evaluated), key: string) -> bool {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Bool(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Color(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Vec2(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Rotation(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_String(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	case Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		return evaluated_map_is_key_constant(&x.property_map, key)
	}
	return false
}

@(require_results)
dynamic_map_value_non_constant_keys_eq :: proc(a, b: ^Dynamic_Map_Value(.Possibly_Evaluated)) -> bool {
	switch &x in a {
	case Dynamic_Map_Value_Float(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Float(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Bool(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Bool(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Color(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Color(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Vec2(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Vec2(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Rotation(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Rotation(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_String(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_String(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	case Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		if y, ok := &b.(Dynamic_Map_Value_Enum(.Possibly_Evaluated)); ok {
			return evaluated_map_non_constant_keys_eq(&x.property_map, &y.property_map)
		}
	}
	return false
}

// The keys in order. Returns memory from `allocator` (the array and the
// strings); free each, then the array.
@(require_results)
dynamic_map_value_keys :: proc(
	v: ^Dynamic_Map_Value(.Possibly_Evaluated),
	allocator := context.allocator,
) -> [dynamic]string {
	switch &x in v {
	case Dynamic_Map_Value_Float(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Bool(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Color(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Vec2(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Lat_Lng(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Rotation(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_String(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	case Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		return evaluated_map_keys(&x.property_map, allocator)
	}
	return nil
}

// The constant of the entry `key` of a `Float` map; false: none.
@(require_results)
dynamic_map_value_constant_float :: proc(
	v: ^Dynamic_Map_Value(.Possibly_Evaluated),
	key: string,
) -> (
	value: f32,
	ok: bool,
) {
	if m, is_float := &v.(Dynamic_Map_Value_Float(.Possibly_Evaluated)); is_float {
		return evaluated_map_constant(&m.property_map, key)
	}
	return {}, false
}

// The constant of the entry `key` of a `Color` map, unless it is
// `COLOR_NONE`; false: none.
@(require_results)
dynamic_map_value_constant_color :: proc(
	v: ^Dynamic_Map_Value(.Possibly_Evaluated),
	key: string,
) -> (
	color: Color,
	ok: bool,
) {
	if m, is_color := &v.(Dynamic_Map_Value_Color(.Possibly_Evaluated)); is_color {
		constant := evaluated_map_constant(&m.property_map, key) or_return
		return constant, constant != COLOR_NONE
	}
	return {}, false
}

// The constant of the entry `key` of a `String` or `Enum` map; false:
// none. Borrows `v`.
@(require_results)
dynamic_map_value_constant_str :: proc(
	v: ^Dynamic_Map_Value(.Possibly_Evaluated),
	key: string,
) -> (
	text: string,
	ok: bool,
) {
	m: ^Evaluated_Map(string)
	#partial switch &x in v {
	case Dynamic_Map_Value_String(.Possibly_Evaluated):
		m = &x.property_map
	case Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		m = &x.property_map
	case:
		return {}, false
	}
	value := evaluated_map_get(m, key)
	if value == nil {
		return {}, false
	}
	return value.(string)
}

// Converts a style JSON value for `desc`. Returns memory from `allocator`;
// free it with `dynamic_value_destroy`. The error lives in temp memory.
@(require_results)
dynamic_property_value_convert :: proc(
	desc: ^Dynamic_Property_Desc,
	value: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	result: Dynamic_Property_Value,
	err: Maybe(Convertible_Error),
) {
	info := dynamic_property_desc_property_info(desc)
	converted: Dynamic_Property_Value
	switch &d in desc.default {
	case f32:
		converted = Dynamic_Value_Float(.Unevaluated) {
			property_value_convert(Property_Value(f32), value, &info, functions, allocator) or_return,
		}
	case bool:
		converted = Dynamic_Value_Bool(.Unevaluated) {
			property_value_convert(Property_Value(bool), value, &info, functions, allocator) or_return,
		}
	case Color:
		converted = Dynamic_Value_Color(.Unevaluated) {
			property_value_convert(Property_Value(Color), value, &info, functions, allocator) or_return,
		}
	case [2]f32:
		converted = Dynamic_Value_Vec2(.Unevaluated) {
			property_value_convert(Property_Value([2]f32), value, &info, functions, allocator) or_return,
		}
	case Lat_Lng:
		converted = Dynamic_Value_Lat_Lng(.Unevaluated) {
			property_value_convert(Property_Value(Lat_Lng), value, &info, functions, allocator) or_return,
		}
	case Rotation:
		converted = Dynamic_Value_Rotation(.Unevaluated) {
			property_value_convert(Property_Value(Rotation), value, &info, functions, allocator) or_return,
		}
	case string:
		converted = Dynamic_Value_String(.Unevaluated) {
			property_value_convert(Property_Value(string), value, &info, functions, allocator) or_return,
		}
	case Dynamic_Default_Enum:
		string_value := property_value_convert(Property_Value(string), value, &info, functions, allocator) or_return
		if s, ok := string_value.(string); ok && !has_variant(&d, s) {
			error := convertible_error_makef("invalid value '%s' for enum property '%s'", s, desc.name)
			property_value_destroy(&string_value, allocator)
			return {}, error
		}
		converted = Dynamic_Value_Enum(.Unevaluated){string_value}
	case ^Dynamic_Default:
		converted = Dynamic_Value_Map(.Unevaluated) {
			dynamic_map_value_convert(desc.name, d, value, &info, functions, allocator) or_return,
		}
	}
	if desc.paint_lays_out && .Camera in dynamic_property_value_dependencies(&converted) {
		dynamic_value_destroy(&converted, allocator)
		return {}, convertible_error_make("camera expressions are only supported in non-data-driven paint properties", context.temp_allocator)
	}
	if desc.resource != nil && .Camera in dynamic_property_value_dependencies(&converted) {
		// A URL that followed the camera would load files as it moves.
		dynamic_value_destroy(&converted, allocator)
		return {}, convertible_error_make("a resource property's URL can't depend on the camera", context.temp_allocator)
	}
	return converted, nil
}

// Frees the outputs of `property_expression_possible_outputs`, the strings and
// the slice, which came from `context.allocator`.
@(private = "file")
possible_outputs_destroy :: proc(outputs: []Maybe(string)) {
	for output in outputs {
		if url, ok := output.?; ok {
			delete(url, context.allocator)
		}
	}
	delete(outputs, context.allocator)
}

// Where a string resource property's evaluated URL can come from.
//
// A style expression that branches on feature properties (such as `match`
// or `case`) is still `.Style` when every possible output is a
// style-authored literal.
@(require_results)
dynamic_property_value_url_origin :: proc(v: ^Dynamic_Property_Value) -> Url_Origin {
	value, ok := &v.(Dynamic_Value_String(.Unevaluated))
	if !ok {
		return .Style
	}
	expression := property_value_as_expression(&value.style_value)
	if expression == nil {
		return .Style
	}
	if expression.base.is_feature_constant {
		return .Style
	}
	outputs := property_expression_possible_outputs(expression)
	defer possible_outputs_destroy(outputs)
	for output in outputs {
		if output == nil {
			return .Tile_Data
		}
	}
	return .Style
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
dynamic_property_value_style_property :: proc(
	v: ^Dynamic_Property_Value,
	allocator := context.allocator,
) -> Style_Property {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Bool(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Color(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Vec2(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Rotation(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_String(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Enum(.Unevaluated):
		return property_value_style_property(&x.style_value, allocator)
	case Dynamic_Value_Map(.Unevaluated):
		return dynamic_map_value_style_property(&x.map_value, allocator)
	}
	return {}
}

@(require_results)
dynamic_property_value_is_undefined :: proc(v: ^Dynamic_Property_Value) -> bool {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Bool(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Color(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Vec2(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Rotation(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_String(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Enum(.Unevaluated):
		return property_value_is_undefined(&x.style_value)
	case Dynamic_Value_Map(.Unevaluated):
		return dynamic_map_value_is_undefined(&x.map_value)
	}
	return false
}

@(require_results)
dynamic_property_value_is_data_driven :: proc(v: ^Dynamic_Property_Value) -> bool {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Bool(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Color(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Vec2(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Rotation(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_String(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Enum(.Unevaluated):
		return property_value_is_data_driven(&x.style_value)
	case Dynamic_Value_Map(.Unevaluated):
		return dynamic_map_value_is_data_driven(&x.map_value)
	}
	return false
}

@(require_results)
dynamic_property_value_has_data_driven_property_difference :: proc(a, b: ^Dynamic_Property_Value) -> bool {
	a_map, a_is_map := &a.(Dynamic_Value_Map(.Unevaluated))
	b_map, b_is_map := &b.(Dynamic_Value_Map(.Unevaluated))
	if a_is_map && b_is_map {
		return dynamic_map_value_has_data_driven_property_difference(&a_map.map_value, &b_map.map_value)
	}
	return(
		(dynamic_property_value_is_data_driven(a) || dynamic_property_value_is_data_driven(b)) &&
		!dynamic_value_equal(a, b) \
	)
}

@(require_results)
dynamic_property_value_dependencies :: proc(v: ^Dynamic_Property_Value) -> Dependencies {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Bool(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Color(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Vec2(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Rotation(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_String(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Enum(.Unevaluated):
		return property_value_dependencies(&x.style_value)
	case Dynamic_Value_Map(.Unevaluated):
		return dynamic_map_value_dependencies(&x.map_value)
	}
	return {}
}

dynamic_property_value_collect_global_state_refs :: proc(v: ^Dynamic_Property_Value, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Bool(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Color(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Vec2(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Rotation(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_String(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Enum(.Unevaluated):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value))
	case Dynamic_Value_Map(.Unevaluated):
		dynamic_map_value_collect_global_state_refs(&x.map_value, refs)
	}
}

dynamic_property_value_collect_host_function_refs :: proc(v: ^Dynamic_Property_Value, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Bool(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Color(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Vec2(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Lat_Lng(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Rotation(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_String(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Enum(.Unevaluated):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value))
	case Dynamic_Value_Map(.Unevaluated):
		dynamic_map_value_collect_host_function_refs(&x.map_value, refs)
	}
}

// The value as the style sets it, or its `<name>-transition` options when
// `transition`. Returns memory from `allocator`; free it with
// `style_property_destroy`.
@(require_results)
dynamic_transitionable_style_property :: proc(
	v: ^Dynamic_Transitionable,
	transition: bool,
	allocator := context.allocator,
) -> Style_Property {
	if transition {
		return make_transition_style_property(dynamic_transitionable_options(v), allocator)
	}
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Bool(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Color(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Vec2(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Lat_Lng(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Rotation(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_String(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Enum(.Transitionable):
		return property_value_style_property(&x.style_value.value, allocator)
	case Dynamic_Value_Map(.Transitionable):
		return dynamic_map_value_style_property(&x.map_value, allocator)
	}
	return {}
}

// The transition options. Borrows `v`.
@(private)
@(require_results)
dynamic_transitionable_options :: proc(v: ^Dynamic_Transitionable) -> ^Property_Transition {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Bool(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Color(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Vec2(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Lat_Lng(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Rotation(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_String(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Enum(.Transitionable):
		return &x.style_value.options
	case Dynamic_Value_Map(.Transitionable):
		return dynamic_map_value_options(&x.map_value)
	}
	return nil
}

@(private = "file")
dynamic_transitionable_set_options :: proc(v: ^Dynamic_Transitionable, options: Property_Transition) {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Bool(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Color(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Vec2(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Lat_Lng(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Rotation(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_String(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Enum(.Transitionable):
		x.style_value.options = options
	case Dynamic_Value_Map(.Transitionable):
		dynamic_map_value_set_options(&x.map_value, options)
	}
}

// Whether the value equals `value`; false for different kinds.
@(private = "file")
@(require_results)
dynamic_transitionable_value_eq :: proc(v: ^Dynamic_Transitionable, value: ^Dynamic_Property_Value) -> bool {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Float(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Bool(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Bool(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Color(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Color(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Vec2(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Vec2(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Lat_Lng(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Rotation(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Rotation(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_String(.Transitionable):
		if y, ok := &value.(Dynamic_Value_String(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Enum(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Enum(.Unevaluated)); ok {
			return property_value_equal(&x.style_value.value, &y.style_value)
		}
	case Dynamic_Value_Map(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Map(.Unevaluated)); ok {
			return dynamic_map_value_value_eq(&x.map_value, &y.map_value)
		}
	}
	return false
}

// Replaces the value with `value` when the kinds match. Takes ownership of
// `value`.
@(private = "file")
dynamic_transitionable_set_value :: proc(
	v: ^Dynamic_Transitionable,
	value: Dynamic_Property_Value,
	allocator := context.allocator,
) {
	value := value
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Float(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Bool(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Bool(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Color(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Color(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Vec2(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Vec2(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Lat_Lng(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Rotation(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Rotation(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_String(.Transitionable):
		if y, ok := &value.(Dynamic_Value_String(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Enum(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Enum(.Unevaluated)); ok {
			replace_value(&x.style_value.value, y.style_value, allocator)
			return
		}
	case Dynamic_Value_Map(.Transitionable):
		if y, ok := &value.(Dynamic_Value_Map(.Unevaluated)); ok {
			dynamic_map_value_set_value(&x.map_value, y.map_value, allocator)
			return
		}
	}
	dynamic_value_destroy(&value, allocator)
}

@(require_results)
dynamic_transitionable_has_data_driven_property_difference :: proc(a, b: ^Dynamic_Transitionable) -> bool {
	switch &x in a {
	case Dynamic_Value_Float(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Float(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Bool(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Bool(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Color(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Color(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Vec2(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Vec2(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Lat_Lng(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Rotation(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Rotation(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_String(.Transitionable):
		if y, ok := &b.(Dynamic_Value_String(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Enum(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Enum(.Transitionable)); ok {
			return property_value_has_data_driven_property_difference(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Map(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Map(.Transitionable)); ok {
			return dynamic_map_value_has_data_driven_property_difference(&x.map_value, &y.map_value)
		}
	}
	return true
}

@(require_results)
dynamic_transitionable_value_differs :: proc(a, b: ^Dynamic_Transitionable) -> bool {
	switch &x in a {
	case Dynamic_Value_Float(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Float(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Bool(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Bool(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Color(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Color(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Vec2(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Vec2(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Lat_Lng(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Rotation(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Rotation(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_String(.Transitionable):
		if y, ok := &b.(Dynamic_Value_String(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Enum(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Enum(.Transitionable)); ok {
			return !property_value_equal(&x.style_value.value, &y.style_value.value)
		}
	case Dynamic_Value_Map(.Transitionable):
		if y, ok := &b.(Dynamic_Value_Map(.Transitionable)); ok {
			return dynamic_map_value_value_differs(&x.map_value, &y.map_value)
		}
	}
	return true
}

@(require_results)
dynamic_transitionable_dependencies :: proc(v: ^Dynamic_Transitionable) -> Dependencies {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Bool(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Color(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Vec2(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Lat_Lng(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Rotation(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_String(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Enum(.Transitionable):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Map(.Transitionable):
		return dynamic_map_value_dependencies(&x.map_value)
	}
	return {}
}

dynamic_transitionable_collect_global_state_refs :: proc(v: ^Dynamic_Transitionable, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Bool(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Color(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Vec2(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Lat_Lng(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Rotation(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_String(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Enum(.Transitionable):
		extend_cloned(refs, property_value_global_state_refs(&x.style_value.value))
	case Dynamic_Value_Map(.Transitionable):
		dynamic_map_value_collect_global_state_refs(&x.map_value, refs)
	}
}

dynamic_transitionable_collect_host_function_refs :: proc(v: ^Dynamic_Transitionable, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Bool(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Color(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Vec2(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Lat_Lng(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Rotation(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_String(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Enum(.Transitionable):
		extend_cloned(refs, property_value_host_function_refs(&x.style_value.value))
	case Dynamic_Value_Map(.Transitionable):
		dynamic_map_value_collect_host_function_refs(&x.map_value, refs)
	}
}

// The value without a transition. Returns memory from `allocator`; free it
// with `dynamic_value_destroy`.
@(require_results)
dynamic_transitionable_untransitioned :: proc(
	v: ^Dynamic_Transitionable,
	allocator := context.allocator,
) -> Dynamic_Transitioning {
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		return Dynamic_Value_Float(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Bool(.Transitionable):
		return Dynamic_Value_Bool(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Color(.Transitionable):
		return Dynamic_Value_Color(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Vec2(.Transitionable):
		return Dynamic_Value_Vec2(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		return Dynamic_Value_Lat_Lng(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Rotation(.Transitionable):
		return Dynamic_Value_Rotation(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_String(.Transitionable):
		return Dynamic_Value_String(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Enum(.Transitionable):
		return Dynamic_Value_Enum(.Transitioning){{value = property_value_clone(&x.style_value.value, allocator)}}
	case Dynamic_Value_Map(.Transitionable):
		return Dynamic_Value_Map(.Transitioning){dynamic_map_value_untransitioned(&x.map_value, allocator)}
	}
	return {}
}

// The value in transition from `prior`; untransitioned for different kinds.
// Takes ownership of `prior`. Returns memory from `allocator`; free it with
// `dynamic_value_destroy`.
@(require_results)
dynamic_transitionable_transitioned :: proc(
	v: ^Dynamic_Transitionable,
	parameters: ^Transition_Parameters,
	prior: Dynamic_Transitioning,
	allocator := context.allocator,
) -> Dynamic_Transitioning {
	prior := prior
	switch &x in v {
	case Dynamic_Value_Float(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Float(.Transitioning)); ok {
			return Dynamic_Value_Float(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Bool(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Bool(.Transitioning)); ok {
			return Dynamic_Value_Bool(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Color(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Color(.Transitioning)); ok {
			return Dynamic_Value_Color(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Vec2(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Vec2(.Transitioning)); ok {
			return Dynamic_Value_Vec2(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Lat_Lng(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Lat_Lng(.Transitioning)); ok {
			return Dynamic_Value_Lat_Lng(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Rotation(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Rotation(.Transitioning)); ok {
			return Dynamic_Value_Rotation(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_String(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_String(.Transitioning)); ok {
			return Dynamic_Value_String(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Enum(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Enum(.Transitioning)); ok {
			return Dynamic_Value_Enum(.Transitioning) {
				transitionable_value_transition(&x.style_value, parameters, y.style_value, allocator),
			}
		}
	case Dynamic_Value_Map(.Transitionable):
		if y, ok := &prior.(Dynamic_Value_Map(.Transitioning)); ok {
			return Dynamic_Value_Map(.Transitioning) {
				dynamic_map_value_transition(&x.map_value, parameters, y.map_value, allocator),
			}
		}
	}
	dynamic_value_destroy(&prior, allocator)
	return dynamic_transitionable_untransitioned(v, allocator)
}

@(require_results)
dynamic_transitioning_has_transition :: proc(v: ^Dynamic_Transitioning) -> bool {
	switch &x in v {
	case Dynamic_Value_Float(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Bool(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Color(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Vec2(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Rotation(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_String(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Enum(.Transitioning):
		return transitioning_value_has_transition(&x.style_value)
	case Dynamic_Value_Map(.Transitioning):
		return dynamic_map_value_has_transition(&x.map_value)
	}
	return false
}

@(require_results)
dynamic_transitioning_dependencies :: proc(v: ^Dynamic_Transitioning) -> Dependencies {
	switch &x in v {
	case Dynamic_Value_Float(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Bool(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Color(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Vec2(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Lat_Lng(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Rotation(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_String(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Enum(.Transitioning):
		return property_value_dependencies(&x.style_value.value)
	case Dynamic_Value_Map(.Transitioning):
		return dynamic_map_value_dependencies(&x.map_value)
	}
	return {}
}

// Evaluates the value, falling back to `default`'s value; an enum that
// evaluates to no variant takes the default variant. `default`'s
// evaluated default when the kinds differ. Returns memory from `allocator`;
// free it with `dynamic_value_destroy`.
@(require_results)
dynamic_transitioning_evaluate_with_previous :: proc(
	v: ^Dynamic_Transitioning,
	default: ^Dynamic_Default,
	parameters: ^Property_Evaluation_Parameters,
	previous: ^Dynamic_Evaluated,
	allocator := context.allocator,
) -> Dynamic_Evaluated {
	switch &u in v {
	case Dynamic_Value_Float(.Transitioning):
		d, d_ok := &default.(f32)
		p, p_ok := &previous.(Dynamic_Value_Float(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Float(.Possibly_Evaluated) {
				evaluated_settled(
					transitioning_value_evaluate_with_previous(
						&u.style_value,
						.Plain,
						parameters,
						d^,
						&p.style_value,
						allocator,
					),
					allocator,
				),
			}
		}
	case Dynamic_Value_Bool(.Transitioning):
		d, d_ok := &default.(bool)
		p, p_ok := &previous.(Dynamic_Value_Bool(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Bool(.Possibly_Evaluated) {
				transitioning_value_evaluate_with_previous(
					&u.style_value,
					.Plain,
					parameters,
					d^,
					&p.style_value,
					allocator,
				),
			}
		}
	case Dynamic_Value_Color(.Transitioning):
		d, d_ok := &default.(Color)
		p, p_ok := &previous.(Dynamic_Value_Color(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Color(.Possibly_Evaluated) {
				evaluated_settled(
					transitioning_value_evaluate_with_previous(
						&u.style_value,
						.Plain,
						parameters,
						d^,
						&p.style_value,
						allocator,
					),
					allocator,
				),
			}
		}
	case Dynamic_Value_Vec2(.Transitioning):
		d, d_ok := &default.([2]f32)
		p, p_ok := &previous.(Dynamic_Value_Vec2(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Vec2(.Possibly_Evaluated) {
				transitioning_value_evaluate_with_previous(
					&u.style_value,
					.Plain,
					parameters,
					d^,
					&p.style_value,
					allocator,
				),
			}
		}
	case Dynamic_Value_Lat_Lng(.Transitioning):
		d, d_ok := &default.(Lat_Lng)
		p, p_ok := &previous.(Dynamic_Value_Lat_Lng(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Lat_Lng(.Possibly_Evaluated) {
				transitioning_value_evaluate_with_previous(
					&u.style_value,
					.Plain,
					parameters,
					d^,
					&p.style_value,
					allocator,
				),
			}
		}
	case Dynamic_Value_Rotation(.Transitioning):
		d, d_ok := &default.(Rotation)
		p, p_ok := &previous.(Dynamic_Value_Rotation(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Rotation(.Possibly_Evaluated) {
				transitioning_value_evaluate_with_previous(
					&u.style_value,
					.Plain,
					parameters,
					d^,
					&p.style_value,
					allocator,
				),
			}
		}
	case Dynamic_Value_String(.Transitioning):
		d, d_ok := &default.(string)
		p, p_ok := &previous.(Dynamic_Value_String(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_String(.Possibly_Evaluated) {
				transitioning_value_evaluate_with_previous(
					&u.style_value,
					.Plain,
					parameters,
					strings.clone(d^, allocator),
					&p.style_value,
					allocator,
				),
			}
		}
	case Dynamic_Value_Enum(.Transitioning):
		d, d_ok := &default.(Dynamic_Default_Enum)
		p, p_ok := &previous.(Dynamic_Value_Enum(.Possibly_Evaluated))
		if d_ok && p_ok {
			def := default_variant(d)
			eval := transitioning_value_evaluate_with_previous(
				&u.style_value,
				.Plain,
				parameters,
				strings.clone(def, allocator),
				&p.style_value,
				allocator,
			)
			if s, ok := &eval.(string); ok && !has_variant(d, s^) {
				delete(s^, allocator)
				s^ = strings.clone(def, allocator)
			}
			return Dynamic_Value_Enum(.Possibly_Evaluated){eval}
		}
	case Dynamic_Value_Map(.Transitioning):
		inner, d_ok := default.(^Dynamic_Default)
		p, p_ok := &previous.(Dynamic_Value_Map(.Possibly_Evaluated))
		if d_ok && p_ok {
			return Dynamic_Value_Map(.Possibly_Evaluated) {
				dynamic_map_value_evaluate_with_previous(&u.map_value, inner, parameters, &p.map_value, allocator),
			}
		}
	}
	return dynamic_default_default_evaluated(default, allocator)
}

@(require_results)
dynamic_evaluated_is_constant :: proc(v: ^Dynamic_Evaluated) -> bool {
	switch &x in v {
	case Dynamic_Value_Float(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Bool(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Color(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Vec2(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Rotation(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_String(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Enum(.Possibly_Evaluated):
		return evaluated_is_constant(&x.style_value)
	case Dynamic_Value_Map(.Possibly_Evaluated):
		return dynamic_map_value_is_constant(&x.map_value)
	}
	return false
}

@(require_results)
dynamic_evaluated_dependencies :: proc(v: ^Dynamic_Evaluated) -> Dependencies {
	switch &x in v {
	case Dynamic_Value_Float(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Bool(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Color(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Vec2(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Lat_Lng(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Rotation(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_String(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Enum(.Possibly_Evaluated):
		return evaluated_dependencies(&x.style_value)
	case Dynamic_Value_Map(.Possibly_Evaluated):
		return dynamic_map_value_dependencies(&x.map_value)
	}
	return {}
}

dynamic_evaluated_collect_global_state_refs :: proc(v: ^Dynamic_Evaluated, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Bool(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Color(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Vec2(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Lat_Lng(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Rotation(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_String(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Enum(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_global_state_refs(&x.style_value))
	case Dynamic_Value_Map(.Possibly_Evaluated):
		dynamic_map_value_collect_global_state_refs(&x.map_value, refs)
	}
}

dynamic_evaluated_collect_host_function_refs :: proc(v: ^Dynamic_Evaluated, refs: ^Sorted_Set(string)) {
	switch &x in v {
	case Dynamic_Value_Float(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Bool(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Color(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Vec2(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Lat_Lng(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Rotation(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_String(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Enum(.Possibly_Evaluated):
		extend_cloned(refs, evaluated_host_function_refs(&x.style_value))
	case Dynamic_Value_Map(.Possibly_Evaluated):
		dynamic_map_value_collect_host_function_refs(&x.map_value, refs)
	}
}

// The map of a `Map` value; nil otherwise. Borrows `v`.
@(require_results)
dynamic_evaluated_as_map :: proc(v: ^Dynamic_Evaluated) -> ^Dynamic_Map_Value(.Possibly_Evaluated) {
	x, ok := &v.(Dynamic_Value_Map(.Possibly_Evaluated))
	return &x.map_value if ok else nil
}

// Whether the entry `key` is constant, or the value is no map.
@(require_results)
dynamic_evaluated_map_is_constant :: proc(v: ^Dynamic_Evaluated, key: string) -> bool {
	m := dynamic_evaluated_as_map(v)
	return m == nil || dynamic_map_value_is_key_constant(m, key)
}

// The values of `Float`, `Bool`, `Color`, `Vec2`, `Lat_Lng` and `Rotation`
// properties: `as_*` borrows the variant's evaluated value (nil for another
// variant), `uniform_*` is its uniform value, `evaluate_*` evaluates it in
// `context_`.

@(require_results)
dynamic_value_as_float :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(f32) {
	x, ok := &v.(Dynamic_Value_Float(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_float :: proc(v: ^Dynamic_Evaluated) -> (value: f32, ok: bool) {
	if x := dynamic_value_as_float(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_float :: proc(v: ^Dynamic_Evaluated, context_: ^Evaluation_Context) -> (value: f32, ok: bool) {
	if x := dynamic_value_as_float(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

@(require_results)
dynamic_value_as_bool :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(bool) {
	x, ok := &v.(Dynamic_Value_Bool(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_bool :: proc(v: ^Dynamic_Evaluated) -> (value: bool, ok: bool) {
	if x := dynamic_value_as_bool(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_bool :: proc(v: ^Dynamic_Evaluated, context_: ^Evaluation_Context) -> (value: bool, ok: bool) {
	if x := dynamic_value_as_bool(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

@(require_results)
dynamic_value_as_color :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(Color) {
	x, ok := &v.(Dynamic_Value_Color(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_color :: proc(v: ^Dynamic_Evaluated) -> (color: Color, ok: bool) {
	if x := dynamic_value_as_color(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_color :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
) -> (
	color: Color,
	ok: bool,
) {
	if x := dynamic_value_as_color(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

@(require_results)
dynamic_value_as_vec2 :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated([2]f32) {
	x, ok := &v.(Dynamic_Value_Vec2(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_vec2 :: proc(v: ^Dynamic_Evaluated) -> (value: [2]f32, ok: bool) {
	if x := dynamic_value_as_vec2(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_vec2 :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
) -> (
	value: [2]f32,
	ok: bool,
) {
	if x := dynamic_value_as_vec2(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

@(require_results)
dynamic_value_as_lat_lng :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(Lat_Lng) {
	x, ok := &v.(Dynamic_Value_Lat_Lng(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_lat_lng :: proc(v: ^Dynamic_Evaluated) -> (value: Lat_Lng, ok: bool) {
	if x := dynamic_value_as_lat_lng(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_lat_lng :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
) -> (
	value: Lat_Lng,
	ok: bool,
) {
	if x := dynamic_value_as_lat_lng(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

@(require_results)
dynamic_value_as_rotation :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(Rotation) {
	x, ok := &v.(Dynamic_Value_Rotation(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

@(require_results)
dynamic_value_uniform_rotation :: proc(v: ^Dynamic_Evaluated) -> (value: Rotation, ok: bool) {
	if x := dynamic_value_as_rotation(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_value_evaluate_rotation :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
) -> (
	value: Rotation,
	ok: bool,
) {
	if x := dynamic_value_as_rotation(v); x != nil {
		return evaluated_evaluate(x, context_), true
	}
	return {}, false
}

// The evaluated value of a `String` value; nil otherwise. Borrows `v`.
@(require_results)
dynamic_evaluated_as_string :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(string) {
	x, ok := &v.(Dynamic_Value_String(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

// The evaluated value of an `Enum` value; nil otherwise. Borrows `v`.
@(require_results)
dynamic_evaluated_as_enum :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(string) {
	x, ok := &v.(Dynamic_Value_Enum(.Possibly_Evaluated))
	return &x.style_value if ok else nil
}

// The evaluated value of a `String` or `Enum` value; nil otherwise. Borrows
// `v`.
@(private = "file")
@(require_results)
string_or_enum :: proc(v: ^Dynamic_Evaluated) -> ^Evaluated(string) {
	x := dynamic_evaluated_as_string(v)
	return x if x != nil else dynamic_evaluated_as_enum(v)
}

// The index of `s` in `variants`, or `default`.
@(private = "file")
@(require_results)
variant_index :: proc(variants: []string, s: string, default: u32) -> u32 {
	idx, found := slice.linear_search(variants, s)
	return u32(idx) if found else default
}

// The uniform value of a `String` or `Enum` value; false for any other.
// Borrows `v`.
@(require_results)
dynamic_evaluated_uniform_str :: proc(v: ^Dynamic_Evaluated) -> (text: string, ok: bool) {
	if x := string_or_enum(v); x != nil {
		return evaluated_uniform(x), true
	}
	return {}, false
}

@(require_results)
dynamic_evaluated_constant_float :: proc(v: ^Dynamic_Evaluated) -> (value: f32, ok: bool) {
	if x := dynamic_value_as_float(v); x != nil {
		return evaluated_constant(x)
	}
	return {}, false
}

@(require_results)
dynamic_evaluated_constant_color :: proc(v: ^Dynamic_Evaluated) -> (color: Color, ok: bool) {
	if x := dynamic_value_as_color(v); x != nil {
		return evaluated_constant(x)
	}
	return {}, false
}

@(require_results)
dynamic_evaluated_constant_or_float :: proc(v: ^Dynamic_Evaluated, default: f32) -> f32 {
	return dynamic_evaluated_constant_float(v) or_else default
}

@(require_results)
dynamic_evaluated_constant_or_color :: proc(v: ^Dynamic_Evaluated, default: Color) -> Color {
	return dynamic_evaluated_constant_color(v) or_else default
}

// Resolves a uniform enum value against `variants`, falling back to
// `default` when not found; false if this value is not `Enum`.
@(require_results)
dynamic_evaluated_enum_index :: proc(
	v: ^Dynamic_Evaluated,
	variants: []string,
	default: u32,
) -> (
	index: u32,
	ok: bool,
) {
	x := dynamic_evaluated_as_enum(v)
	if x == nil {
		return {}, false
	}
	return variant_index(variants, evaluated_uniform(x), default), true
}

// Evaluates a string property against a feature context (for `hit()`).
// Returns memory from `allocator`.
@(require_results)
dynamic_evaluated_evaluate_string :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	text: string,
	ok: bool,
) {
	if x := string_or_enum(v); x != nil {
		return evaluated_evaluate(x, context_, allocator), true
	}
	return {}, false
}

// Evaluates an enum property against a feature context, returning the
// variant index (or `default` if the evaluated string is not in
// `variants`).
@(require_results)
dynamic_evaluated_evaluate_enum_index :: proc(
	v: ^Dynamic_Evaluated,
	context_: ^Evaluation_Context,
	variants: []string,
	default: u32,
) -> (
	index: u32,
	ok: bool,
) {
	x := dynamic_evaluated_as_enum(v)
	if x == nil {
		return {}, false
	}
	s := evaluated_evaluate(x, context_)
	defer delete(s)
	return variant_index(variants, s, default), true
}

// Returns memory from `allocator`; free it with `values_destroy`.
@(private = "file")
@(require_results)
values_clone :: proc(values: []Dynamic_Value($S), allocator := context.allocator) -> [dynamic]Dynamic_Value(S) {
	clone := make([dynamic]Dynamic_Value(S), 0, len(values), allocator)
	for &value in values {
		append(&clone, dynamic_value_clone(&value, allocator))
	}
	return clone
}

// Destroys every value with the array's allocator, and frees the array.
@(private = "file")
values_destroy :: proc(values: ^[dynamic]Dynamic_Value($S)) {
	for &value in values {
		dynamic_value_destroy(&value, values.allocator)
	}
	delete(values^)
	values^ = {}
}

@(private = "file")
@(require_results)
values_equal :: proc(a, b: []Dynamic_Value($S)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &value, i in a {
		dynamic_value_equal(&value, &b[i]) or_return
	}
	return true
}

// Writes a list, which `values_read` reads. `mln_wire.wire_write` can't: it
// doesn't know this package's types.
@(private = "file")
values_write :: proc(values: []Dynamic_Value($S), w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(values)))
	for &value in values {
		dynamic_value_write(&value, w)
	}
}

// Reads what `values_write` wrote, into memory from `context.allocator`; free
// it with `values_destroy`.
@(private = "file")
values_read :: proc($S: Stage, r: ^mln_wire.Reader) -> (values: [dynamic]Dynamic_Value(S), ok: bool) {
	len_ := mln_wire.reader_length_of(r, Dynamic_Value(S)) or_return
	values = make([dynamic]Dynamic_Value(S), 0, len_)
	defer if !ok {
		values_destroy(&values)
	}
	for _ in 0 ..< len_ {
		append(&values, dynamic_value_read(Dynamic_Value(S), r) or_return)
	}
	return values, true
}

// The transitioning paint values of a `Dynamic_Layer_Style`, indexed by
// 0-based paint slot.
//
// Free it with `dynamic_transitioning_paint_destroy`.
Dynamic_Transitioning_Paint :: struct {
	values: [dynamic]Dynamic_Transitioning, // Owned.
}

// Returns memory from `allocator`; free it with
// `dynamic_transitioning_paint_destroy`.
@(require_results)
dynamic_transitioning_paint_clone :: proc(
	p: ^Dynamic_Transitioning_Paint,
	allocator := context.allocator,
) -> Dynamic_Transitioning_Paint {
	return Dynamic_Transitioning_Paint{values = values_clone(p.values[:], allocator)}
}

dynamic_transitioning_paint_destroy :: proc(p: ^Dynamic_Transitioning_Paint) {
	values_destroy(&p.values)
}

@(require_results)
dynamic_transitioning_paint_has_transition :: proc(p: ^Dynamic_Transitioning_Paint) -> bool {
	for &value in p.values {
		if dynamic_transitioning_has_transition(&value) {
			return true
		}
	}
	return false
}

@(require_results)
dynamic_transitioning_paint_dependencies :: proc(p: ^Dynamic_Transitioning_Paint) -> Dependencies {
	deps: Dependencies
	for &value in p.values {
		deps |= dynamic_transitioning_dependencies(&value)
	}
	return deps
}

// Evaluates every paint value of `layer_type`, each against the value in
// its slot of `previous` (or its default's evaluated value). Returns memory
// from `allocator`; free it with `dynamic_evaluated_paint_destroy`.
@(require_results)
dynamic_transitioning_paint_evaluate_with_previous :: proc(
	p: ^Dynamic_Transitioning_Paint,
	layer_type: ^Dynamic_Style_Layer_Type,
	parameters: ^Property_Evaluation_Parameters,
	previous: ^Dynamic_Evaluated_Paint,
	allocator := context.allocator,
) -> Dynamic_Evaluated_Paint {
	properties := layer_type.paint_properties[:]
	len_ := min(len(p.values), len(properties))
	values := make([dynamic]Dynamic_Evaluated, 0, len_, allocator)
	for slot in 0 ..< len_ {
		uneval, default := &p.values[slot], &properties[slot].default
		if slot < len(previous.values) {
			append(
				&values,
				dynamic_transitioning_evaluate_with_previous(
					uneval,
					default,
					parameters,
					&previous.values[slot],
					allocator,
				),
			)
		} else {
			fallback := dynamic_default_default_evaluated(default, allocator)
			defer dynamic_value_destroy(&fallback, allocator)
			append(
				&values,
				dynamic_transitioning_evaluate_with_previous(uneval, default, parameters, &fallback, allocator),
			)
		}
	}
	return Dynamic_Evaluated_Paint{values = values}
}

// The evaluated paint values of a `Dynamic_Layer_Style` for one frame,
// indexed by 0-based paint slot.
//
// Free it with `dynamic_evaluated_paint_destroy`.
// derive(Wire)
Dynamic_Evaluated_Paint :: struct {
	values: [dynamic]Dynamic_Evaluated, // Owned.
}

dynamic_evaluated_paint_destroy :: proc(p: ^Dynamic_Evaluated_Paint) {
	values_destroy(&p.values)
}

@(require_results)
dynamic_evaluated_paint_equal :: proc(a, b: ^Dynamic_Evaluated_Paint) -> bool {
	return values_equal(a.values[:], b.values[:])
}

// The value in `slot`, or nil. Borrows `p`.
@(require_results)
dynamic_evaluated_paint_get :: proc(p: ^Dynamic_Evaluated_Paint, slot: int) -> ^Dynamic_Evaluated {
	return &p.values[slot] if slot >= 0 && slot < len(p.values) else nil
}

// Bit `i` is set when the `i`-th data-driven paint property is constant.
@(require_results)
dynamic_evaluated_paint_constants_mask :: proc(
	p: ^Dynamic_Evaluated_Paint,
	layer_type: ^Dynamic_Style_Layer_Type,
) -> u64 {
	mask: u64
	dd_index: u32
	properties := layer_type.paint_properties[:]
	for slot in 0 ..< min(len(properties), len(p.values)) {
		if properties[slot].data_driven {
			if dynamic_evaluated_is_constant(&p.values[slot]) {
				mask |= u64(1) << dd_index
			}
			dd_index += 1
		}
	}
	return mask
}

// Whether `p` and `other` agree on constant vs. per-feature evaluation for
// every paint property, including per-key constancy inside map properties.
@(require_results)
dynamic_evaluated_paint_has_same_constants :: proc(
	p: ^Dynamic_Evaluated_Paint,
	layer_type: ^Dynamic_Style_Layer_Type,
	other: ^Dynamic_Evaluated_Paint,
) -> bool {
	if dynamic_evaluated_paint_constants_mask(p, layer_type) !=
		   dynamic_evaluated_paint_constants_mask(other, layer_type) ||
	   len(p.values) != len(other.values) {
		return false
	}
	for &a, i in p.values {
		ma, mb := dynamic_evaluated_as_map(&a), dynamic_evaluated_as_map(&other.values[i])
		if ma != nil && mb != nil && !dynamic_map_value_non_constant_keys_eq(ma, mb) {
			return false
		}
	}
	return true
}

@(require_results)
dynamic_evaluated_paint_dependencies :: proc(p: ^Dynamic_Evaluated_Paint) -> Dependencies {
	deps: Dependencies
	for &value in p.values {
		deps |= dynamic_evaluated_dependencies(&value)
	}
	return deps
}

dynamic_evaluated_paint_collect_global_state_refs :: proc(p: ^Dynamic_Evaluated_Paint, refs: ^Sorted_Set(string)) {
	for &value in p.values {
		dynamic_evaluated_collect_global_state_refs(&value, refs)
	}
}

dynamic_evaluated_paint_collect_host_function_refs :: proc(p: ^Dynamic_Evaluated_Paint, refs: ^Sorted_Set(string)) {
	for &value in p.values {
		dynamic_evaluated_collect_host_function_refs(&value, refs)
	}
}

// The style data of a layer whose type is a `Dynamic_Style_Layer_Type`.
//
// Always shared: `arc` counts the references to it and to its interface
// `&s.erased_layer_style`. Crosses threads.
Dynamic_Layer_Style :: struct {
	using arc:          support.Arc,
	erased_layer_style: Erased_Layer_Style,
	using base:         Layer_Base, // Owned.
	// Layout properties in 0-based declaration order.
	layout:             [dynamic]Dynamic_Property_Value, // Owned.
	// Paint properties in 0-based declaration order.
	paint:              [dynamic]Dynamic_Transitionable, // Owned.
	layer_type:         ^Dynamic_Style_Layer_Type, // Strong.
}

// A block from `allocator` with one strong reference that holds `value` (whose
// header and interface are overwritten). Takes ownership of `value`, whose
// memory must come from `allocator`.
@(private = "file")
@(require_results)
dynamic_layer_style_box :: proc(value: Dynamic_Layer_Style, allocator := context.allocator) -> ^Dynamic_Layer_Style {
	s := support.arc_create(value, dynamic_layer_style_destroy, allocator)
	s.erased_layer_style = {
		owner  = &s.arc,
		vtable = &dynamic_layer_style_vtable,
	}
	return s
}

// A new block holding a deep copy of `s`'s data and another strong reference to
// its type. Returns memory from `allocator` (one strong reference); release it
// with `support.arc_release`.
@(require_results)
dynamic_layer_style_clone :: proc(s: ^Dynamic_Layer_Style, allocator := context.allocator) -> ^Dynamic_Layer_Style {
	return dynamic_layer_style_box(
		Dynamic_Layer_Style {
			base = layer_base_clone(&s.base, allocator),
			layout = values_clone(s.layout[:], allocator),
			paint = values_clone(s.paint[:], allocator),
			layer_type = support.arc_clone(s.layer_type),
		},
		allocator,
	)
}

// Destroys the base, the layout and the paint, and releases the type.
dynamic_layer_style_destroy :: proc(s: ^Dynamic_Layer_Style) {
	allocator := s.arc.allocator if s.arc.allocator.procedure != nil else context.allocator
	layer_base_destroy(&s.base, allocator)
	values_destroy(&s.layout)
	values_destroy(&s.paint)
	support.arc_release(s.layer_type)
}

// Writes `[.., ..]`.
@(private = "file")
write_values_debug :: proc(b: ^strings.Builder, values: []Dynamic_Value($S)) {
	strings.write_byte(b, '[')
	for &value, i in values {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		dynamic_value_debug_format(b, &value)
	}
	strings.write_byte(b, ']')
}

// Writes `DynamicLayerStyle { type: .., base: .., layout: .., paint: .. }`.
dynamic_layer_style_debug_format :: proc(b: ^strings.Builder, s: ^Dynamic_Layer_Style) {
	strings.write_string(b, "DynamicLayerStyle { type: ")
	support.write_rust_debug_str(b, s.layer_type.info.name)
	strings.write_string(b, ", base: ")
	layer_base_debug_format(b, &s.base)
	strings.write_string(b, ", layout: ")
	write_values_debug(b, s.layout[:])
	strings.write_string(b, ", paint: ")
	write_values_debug(b, s.paint[:])
	strings.write_string(b, " }")
}

// A layer of `layer_type` named `layer_id` of the source `source_id`, with
// every property undefined. Takes ownership of `layer_type`, `layer_id` and
// `source_id`. Returns memory from `allocator` (one strong reference);
// release it with `support.arc_release`.
@(require_results)
dynamic_layer_style_create :: proc(
	layer_type: ^Dynamic_Style_Layer_Type,
	layer_id: string,
	source_id: string,
	allocator := context.allocator,
) -> ^Dynamic_Layer_Style {
	return dynamic_layer_style_box(
		Dynamic_Layer_Style {
			base = layer_base_make(layer_id, source_id, allocator),
			layout = dynamic_style_layer_type_default_layout(layer_type, allocator),
			paint = dynamic_style_layer_type_default_paint(layer_type, allocator),
			layer_type = layer_type,
		},
		allocator,
	)
}

// The `Dynamic_Layer_Style` whose interface `s` is.
@(private = "file")
@(require_results)
dynamic_layer_style_self :: proc(s: ^Erased_Layer_Style) -> ^Dynamic_Layer_Style {
	return container_of(s, Dynamic_Layer_Style, "erased_layer_style")
}

// The dynamic layer style behind `style` (another strong reference; release
// it with `support.arc_release`), or nil when `style` is another type's.
@(require_results)
dynamic_layer_style_recover :: proc(style: ^Erased_Layer_Style) -> ^Dynamic_Layer_Style {
	return support.arc_clone(dynamic_layer_style_recover_ref(style))
}

// The dynamic layer style behind `style`, borrowed, or nil when `style` is
// another type's.
@(require_results)
dynamic_layer_style_recover_ref :: proc(style: ^Erased_Layer_Style) -> ^Dynamic_Layer_Style {
	if style == nil || style.vtable != &dynamic_layer_style_vtable {
		return nil
	}
	return dynamic_layer_style_self(style)
}

// Every paint value without a transition. Returns memory from `allocator`;
// free it with `dynamic_transitioning_paint_destroy`.
@(require_results)
dynamic_layer_style_untransitioned_paint :: proc(
	s: ^Dynamic_Layer_Style,
	allocator := context.allocator,
) -> Dynamic_Transitioning_Paint {
	values := make([dynamic]Dynamic_Transitioning, 0, len(s.paint), allocator)
	for &prop in s.paint {
		append(&values, dynamic_transitionable_untransitioned(&prop, allocator))
	}
	return Dynamic_Transitioning_Paint{values = values}
}

// Every paint value in transition from the value in its slot of `prior`
// when its property transitions, else untransitioned. Takes ownership of
// `prior`. Returns memory from `allocator`; free it with
// `dynamic_transitioning_paint_destroy`.
@(require_results)
dynamic_layer_style_transitioned_paint :: proc(
	s: ^Dynamic_Layer_Style,
	parameters: ^Transition_Parameters,
	prior: Dynamic_Transitioning_Paint,
	allocator := context.allocator,
) -> Dynamic_Transitioning_Paint {
	prior := prior
	defer dynamic_transitioning_paint_destroy(&prior)
	properties := s.layer_type.paint_properties[:]
	len_ := min(len(s.paint), len(properties))
	values := make([dynamic]Dynamic_Transitioning, 0, len_, allocator)
	for slot in 0 ..< len_ {
		prop := &s.paint[slot]
		if slot < len(prior.values) && properties[slot].transitions {
			p := prior.values[slot]
			prior.values[slot] = {}
			append(&values, dynamic_transitionable_transitioned(prop, parameters, p, allocator))
		} else {
			append(&values, dynamic_transitionable_untransitioned(prop, allocator))
		}
	}
	return Dynamic_Transitioning_Paint{values = values}
}

@(private = "file", rodata)
dynamic_layer_style_vtable := Erased_Layer_Style_VTable {
	base                              = dynamic_layer_style_base,
	info                              = dynamic_layer_style_info,
	type_name                         = dynamic_layer_style_type_name,
	layout_difference                 = dynamic_layer_style_layout_difference,
	layout_dependencies               = dynamic_layer_style_layout_dependencies,
	collect_layout_global_state_refs  = dynamic_layer_style_collect_layout_global_state_refs,
	collect_layout_host_function_refs = dynamic_layer_style_collect_layout_host_function_refs,
	populate_font_stack               = dynamic_layer_style_populate_font_stack,
	populate_resource_urls            = dynamic_layer_style_populate_resource_urls,
	content_elevation                 = dynamic_layer_style_content_elevation,
	reports_bucket_elevation          = dynamic_layer_style_reports_bucket_elevation,
	layer_type                        = dynamic_layer_style_layer_type,
	property                          = dynamic_layer_style_property,
	serialize_properties              = dynamic_layer_style_serialize_properties,
	copy_without_paint                = dynamic_layer_style_copy_without_paint,
	write                             = dynamic_layer_style_write,
}

@(private = "file")
dynamic_layer_style_base :: proc(s: ^Erased_Layer_Style) -> ^Layer_Base {
	return &dynamic_layer_style_self(s).base
}

@(private = "file")
dynamic_layer_style_info :: proc(s: ^Erased_Layer_Style) -> Layer_Type_Info {
	return dynamic_layer_style_self(s).layer_type.info
}

@(private = "file")
dynamic_layer_style_type_name :: proc(s: ^Erased_Layer_Style) -> string {
	return dynamic_layer_style_self(s).layer_type.info.name
}

@(private = "file")
dynamic_layer_style_layout_difference :: proc(s: ^Erased_Layer_Style, other: ^Erased_Layer_Style) -> bool {
	self := dynamic_layer_style_self(s)
	other := dynamic_layer_style_recover_ref(other)
	if other == nil || self.layer_type != other.layer_type {
		return true
	}
	if self.layer_type.info.source != .Geometry {
		return false
	}
	if self.base.source != other.base.source ||
	   self.base.source_layer != other.base.source_layer ||
	   !filter_equal(&self.base.filter, &other.base.filter) ||
	   self.base.visibility != other.base.visibility {
		return true
	}
	if !values_equal(self.layout[:], other.layout[:]) {
		return true
	}
	for &desc, slot in self.layer_type.paint_properties[:] {
		if slot >= len(self.paint) || slot >= len(other.paint) {
			return true
		}
		a, b := &self.paint[slot], &other.paint[slot]
		if (desc.data_driven && dynamic_transitionable_has_data_driven_property_difference(a, b)) ||
		   (desc.paint_lays_out && dynamic_transitionable_value_differs(a, b)) {
			return true
		}
	}
	return false
}

@(private = "file")
dynamic_layer_style_layout_dependencies :: proc(s: ^Erased_Layer_Style) -> Dependencies {
	self := dynamic_layer_style_self(s)
	deps := layer_base_filter_dependencies(&self.base)
	for &value in self.layout {
		deps |= dynamic_property_value_dependencies(&value)
	}
	properties := self.layer_type.paint_properties[:]
	for slot in 0 ..< min(len(properties), len(self.paint)) {
		if properties[slot].paint_lays_out {
			deps |= dynamic_transitionable_dependencies(&self.paint[slot])
		}
	}
	return deps
}

@(private = "file")
dynamic_layer_style_collect_layout_global_state_refs :: proc(s: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
	self := dynamic_layer_style_self(s)
	layer_base_collect_filter_global_state_refs(&self.base, refs)
	for &value in self.layout {
		dynamic_property_value_collect_global_state_refs(&value, refs)
	}
	properties := self.layer_type.paint_properties[:]
	for slot in 0 ..< min(len(properties), len(self.paint)) {
		if properties[slot].paint_lays_out {
			dynamic_transitionable_collect_global_state_refs(&self.paint[slot], refs)
		}
	}
}

@(private = "file")
dynamic_layer_style_collect_layout_host_function_refs :: proc(s: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
	self := dynamic_layer_style_self(s)
	layer_base_collect_filter_host_function_refs(&self.base, refs)
	for &value in self.layout {
		dynamic_property_value_collect_host_function_refs(&value, refs)
	}
	properties := self.layer_type.paint_properties[:]
	for slot in 0 ..< min(len(properties), len(self.paint)) {
		if properties[slot].paint_lays_out {
			dynamic_transitionable_collect_host_function_refs(&self.paint[slot], refs)
		}
	}
}

@(private = "file")
dynamic_layer_style_populate_font_stack :: proc(s: ^Erased_Layer_Style, out: ^Sorted_Set(Layer_Font_Stack)) {

}

// Adds to `out` the URLs that the property `desc` names by its `value`, if it
// is a resource property: copies from `out`'s allocator.
@(private = "file")
insert_resource_urls :: proc(desc: ^Dynamic_Property_Desc, value: ^Property_Value(string), out: ^Sorted_Set(string)) {
	insert :: proc(out: ^Sorted_Set(string), url: string) {
		if url != "" && !sorted_set_contains(out, url) {
			allocator := out.allocator if out.allocator.procedure != nil else context.allocator
			sorted_set_insert(out, strings.clone(url, allocator))
		}
	}
	default, is_string := desc.default.(string)
	if desc.resource == nil || !is_string {
		return
	}
	switch &v in value {
	case Property_Value_Undefined:
		insert(out, default)
	case string:
		insert(out, v)
	case Property_Expression(string):
		outputs := property_expression_possible_outputs(&v)
		defer possible_outputs_destroy(outputs)
		for output in outputs {
			insert(out, output.? or_else "")
		}
		insert(out, default)
	}
}

@(private = "file")
dynamic_layer_style_populate_resource_urls :: proc(s: ^Erased_Layer_Style, out: ^Sorted_Set(string)) {
	self := dynamic_layer_style_self(s)
	paint_properties := self.layer_type.paint_properties[:]
	for slot in 0 ..< min(len(paint_properties), len(self.paint)) {
		if value, ok := &self.paint[slot].(Dynamic_Value_String(.Transitionable)); ok {
			insert_resource_urls(&paint_properties[slot], &value.style_value.value, out)
		}
	}
	layout_properties := self.layer_type.layout_properties[:]
	for slot in 0 ..< min(len(layout_properties), len(self.layout)) {
		if value, ok := &self.layout[slot].(Dynamic_Value_String(.Unevaluated)); ok {
			insert_resource_urls(&layout_properties[slot], &value.style_value, out)
		}
	}
}

@(private = "file")
dynamic_layer_style_content_elevation :: proc(s: ^Erased_Layer_Style) -> ^Property_Value(f32) {
	return nil
}

@(private = "file")
dynamic_layer_style_reports_bucket_elevation :: proc(s: ^Erased_Layer_Style) -> bool {
	return dynamic_layer_style_self(s).layer_type.reports_content_elevation
}

@(private = "file")
dynamic_layer_style_layer_type :: proc(
	s: ^Erased_Layer_Style,
	allocator := context.allocator,
) -> ^Erased_Style_Layer_Type {
	return erased_style_layer_type_retain(&dynamic_layer_style_self(s).layer_type.erased_style_layer_type)
}

@(private = "file")
dynamic_layer_style_property :: proc(
	s: ^Erased_Layer_Style,
	name: string,
	allocator := context.allocator,
) -> Style_Property {
	self := dynamic_layer_style_self(s)
	scope, slot, transition, ok := dynamic_style_layer_type_resolve(self.layer_type, name)
	if !ok {
		return {}
	}
	switch scope {
	case .Paint:
		if slot < len(self.paint) {
			return dynamic_transitionable_style_property(&self.paint[slot], transition, allocator)
		}
	case .Layout:
		if slot < len(self.layout) {
			return dynamic_property_value_style_property(&self.layout[slot], allocator)
		}
	}
	return {}
}

@(private = "file")
dynamic_layer_style_serialize_properties :: proc(s: ^Erased_Layer_Style, out: ^Value_Object) {
	self := dynamic_layer_style_self(s)
	allocator := out.allocator if out.allocator.procedure != nil else context.allocator
	push :: proc(
		defined: ^[dynamic]Defined_Properties_Result,
		name: string,
		transition: bool,
		scope: Property_Scope,
		value: Style_Property,
	) {
		value := value
		if value.kind == .Undefined {
			style_property_destroy(&value)
			return
		}
		name_ :=
			fmt.aprintf("%s-transition", name, allocator = defined.allocator) if transition else strings.clone(name, defined.allocator)
		append(defined, Defined_Properties_Result{name = name_, scope = scope, property = value})
	}
	defined := make([dynamic]Defined_Properties_Result, allocator)
	paint_properties := self.layer_type.paint_properties[:]
	// The paint values, then their transitions.
	for transition in ([2]bool{false, true}) {
		for slot in 0 ..< min(len(paint_properties), len(self.paint)) {
			value := dynamic_transitionable_style_property(&self.paint[slot], transition, allocator)
			push(&defined, paint_properties[slot].name, transition, .Paint, value)
		}
	}
	layout_properties := self.layer_type.layout_properties[:]
	for slot in 0 ..< min(len(layout_properties), len(self.layout)) {
		value := dynamic_property_value_style_property(&self.layout[slot], allocator)
		push(&defined, layout_properties[slot].name, false, .Layout, value)
	}
	insert_properties(defined[:], out)
}

@(private = "file")
dynamic_layer_style_copy_without_paint :: proc(
	s: ^Erased_Layer_Style,
	id: string,
	allocator := context.allocator,
) -> ^Erased_Layer_Style {
	clone := dynamic_layer_style_clone(dynamic_layer_style_self(s), allocator)
	delete(clone.base.id, allocator)
	clone.base.id = strings.clone(id, allocator)
	values_destroy(&clone.paint)
	clone.paint = dynamic_style_layer_type_default_paint(clone.layer_type, allocator)
	return &clone.erased_layer_style
}

@(private = "file")
dynamic_layer_style_write :: proc(s: ^Erased_Layer_Style, w: ^mln_wire.Writer) {
	self := dynamic_layer_style_self(s)
	layer_base_write(&self.base, w)
	values_write(self.layout[:], w)
	values_write(self.paint[:], w)
}

// The dynamic layer style behind `style`, unshared first: when another
// reference holds it, `style` is replaced by a strong reference to a copy
// (and its old reference released). nil when `style` is another type's.
@(private = "file")
@(require_results)
make_dynamic_unique :: proc(style: ^^Erased_Layer_Style) -> ^Dynamic_Layer_Style {
	if !support.arc_is_unique(style^.owner) {
		current := dynamic_layer_style_recover_ref(style^)
		if current == nil {
			return nil
		}
		// The copy's memory comes from the allocator of the block it replaces.
		clone := dynamic_layer_style_clone(current, current.arc.allocator)
		erased_layer_style_release(style^)
		style^ = &clone.erased_layer_style
	}
	return dynamic_layer_style_recover_ref(style^)
}

@(private = "file", rodata)
dynamic_style_layer_type_vtable := Erased_Style_Layer_Type_VTable {
	info             = dynamic_style_layer_type_erased_style_layer_type_info,
	name             = dynamic_style_layer_type_erased_style_layer_type_name,
	create           = dynamic_style_layer_type_erased_style_layer_type_create,
	set_property     = dynamic_style_layer_type_set_property,
	make_base_unique = dynamic_style_layer_type_make_base_unique,
	read_style       = dynamic_style_layer_type_read_style,
}

// The `Dynamic_Style_Layer_Type` whose interface `t` is. Borrowed: valid
// while `t` lives.
@(private = "file")
@(require_results)
dynamic_style_layer_type_self :: proc(t: ^Erased_Style_Layer_Type) -> ^Dynamic_Style_Layer_Type {
	return container_of(t, Dynamic_Style_Layer_Type, "erased_style_layer_type")
}

@(private = "file")
dynamic_style_layer_type_erased_style_layer_type_info :: proc(t: ^Erased_Style_Layer_Type) -> Layer_Type_Info {
	return dynamic_style_layer_type_self(t).info
}

@(private = "file")
dynamic_style_layer_type_erased_style_layer_type_name :: proc(t: ^Erased_Style_Layer_Type) -> string {
	return dynamic_style_layer_type_self(t).info.name
}

@(private = "file")
dynamic_style_layer_type_erased_style_layer_type_create :: proc(
	t: ^Erased_Style_Layer_Type,
	id: string,
	source: string,
	allocator := context.allocator,
) -> ^Erased_Layer_Style {
	self := dynamic_style_layer_type_self(t)
	style := dynamic_layer_style_create(
		support.arc_clone(self),
		strings.clone(id, allocator),
		strings.clone(source, allocator),
		allocator,
	)
	return &style.erased_layer_style
}

@(private = "file")
dynamic_style_layer_type_set_property :: proc(
	t: ^Erased_Style_Layer_Type,
	style: ^^Erased_Layer_Style,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
) -> Set_Property_Error {
	self := dynamic_style_layer_type_self(t)
	current := dynamic_layer_style_recover_ref(style^)
	if current == nil || current.layer_type != self {
		return Set_Property_Error_Unknown{}
	}
	prop_scope, slot, transition, resolved := dynamic_style_layer_type_resolve(self, name)
	if !resolved {
		return Set_Property_Error_Unknown{}
	}
	if expected, ok := scope.?; ok && expected != prop_scope {
		return Set_Property_Error_Unknown{}
	}
	// The new value is the style data's, so it comes from its block's
	// allocator, as the one it replaces does.
	allocator := style^.owner.allocator

	switch prop_scope {
	case .Paint:
		desc := dynamic_style_layer_type_paint_property(self, slot)
		if desc == nil || slot >= len(current.paint) {
			return Set_Property_Error_Unknown{}
		}
		cur := &current.paint[slot]
		if transition {
			error: Convertible_Error
			defer convertible_error_destroy(&error)
			options, ok := property_transition_convert(Property_Transition, value, &error)
			if !ok {
				return Set_Property_Error_Invalid(convertible_error_clone(error, context.temp_allocator))
			}
			if dynamic_transitionable_options(cur)^ != options {
				if style_mut := make_dynamic_unique(style); style_mut != nil && slot < len(style_mut.paint) {
					dynamic_transitionable_set_options(&style_mut.paint[slot], options)
				}
			}
		} else {
			converted, err := dynamic_property_value_convert(desc, value, functions, allocator)
			if e, failed := err.?; failed {
				return Set_Property_Error_Invalid(e)
			}
			if !dynamic_transitionable_value_eq(cur, &converted) {
				if style_mut := make_dynamic_unique(style); style_mut != nil && slot < len(style_mut.paint) {
					dynamic_transitionable_set_value(&style_mut.paint[slot], converted, allocator)
					return nil
				}
			}
			dynamic_value_destroy(&converted, allocator)
		}
	case .Layout:
		desc := dynamic_style_layer_type_layout_property(self, slot)
		if desc == nil || slot >= len(current.layout) {
			return Set_Property_Error_Unknown{}
		}
		cur := &current.layout[slot]
		converted, err := dynamic_property_value_convert(desc, value, functions, allocator)
		if e, failed := err.?; failed {
			return Set_Property_Error_Invalid(e)
		}
		if !dynamic_value_equal(cur, &converted) {
			if style_mut := make_dynamic_unique(style); style_mut != nil && slot < len(style_mut.layout) {
				slot_mut := &style_mut.layout[slot]
				dynamic_value_destroy(slot_mut, allocator)
				slot_mut^ = converted
				return nil
			}
		}
		dynamic_value_destroy(&converted, allocator)
	}
	return nil
}

@(private = "file")
dynamic_style_layer_type_make_base_unique :: proc(
	t: ^Erased_Style_Layer_Type,
	style: ^^Erased_Layer_Style,
) -> ^Layer_Base {
	self := dynamic_style_layer_type_self(t)
	if style_mut := make_dynamic_unique(style); style_mut != nil && style_mut.layer_type == self {
		return &style_mut.base
	}
	return nil
}

// Whether each of `values` is of the type of the property in its slot of
// `properties`, which has as many.
@(private = "file")
@(require_results)
all_match :: proc(properties: []Dynamic_Property_Desc, values: []Dynamic_Value($S)) -> bool {
	for &desc, i in properties {
		dynamic_default_matches(&desc.default, &values[i]) or_return
	}
	return true
}

@(private = "file")
dynamic_style_layer_type_read_style :: proc(
	t: ^Erased_Style_Layer_Type,
	r: ^mln_wire.Reader,
) -> (
	style: ^Erased_Layer_Style,
	ok: bool,
) {
	self := dynamic_style_layer_type_self(t)
	base := layer_base_read(Layer_Base, r) or_return
	defer if !ok {
		layer_base_destroy(&base)
	}
	layout := values_read(.Unevaluated, r) or_return
	defer if !ok {
		values_destroy(&layout)
	}
	paint := values_read(.Transitionable, r) or_return
	defer if !ok {
		values_destroy(&paint)
	}
	if len(layout) != len(self.layout_properties) || len(paint) != len(self.paint_properties) {
		mln_wire.reader_fail(r, "dynamic layer style property count mismatch")
		return
	}
	if !all_match(self.layout_properties[:], layout[:]) || !all_match(self.paint_properties[:], paint[:]) {
		mln_wire.reader_fail(r, "dynamic layer style property type mismatch")
		return
	}
	decoded := dynamic_layer_style_box(
		Dynamic_Layer_Style{base = base, layout = layout, paint = paint, layer_type = support.arc_clone(self)},
	)
	return &decoded.erased_layer_style, true
}
