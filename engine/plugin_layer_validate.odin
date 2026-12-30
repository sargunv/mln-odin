package mln_engine

// Layer descriptor schema validation and `Dynamic_Layer_Type` construction.
//
// Every `mln_plugin.Error` lives in temp memory.

import "base:runtime"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// Schema validation & layer type builder

// Shorter than its name in `mln_plugin`, for the many messages of this file and
// of plugin_program.odin.
@(private, require_results)
invalid_argument :: proc(format: string, args: ..any) -> mln_plugin.Error {
	return mln_plugin.error_invalid_argumentf(format, ..args)
}

// A tree that owns its strings and boxes, all from the one allocator that
// `validated_default_destroy` takes.
@(private)
Validated_Default :: union #no_nil {
	f32,
	bool,
	mln_style.Color,
	[2]f32,
	mln_style.Lat_Lng,
	mln_style.Rotation,
	string, // Owned.
	Validated_Default_Enum,
	^Validated_Default, // The default of a map's entries. Owned.
}

@(private)
Validated_Default_Enum :: struct {
	variants: [dynamic]string, // Owned.
	default:  u32,
}

// Frees what `self` owns, which came from `allocator`.
@(private)
validated_default_destroy :: proc(self: ^Validated_Default, allocator := context.allocator) {
	switch &v in self {
	case f32, bool, mln_style.Color, [2]f32, mln_style.Lat_Lng, mln_style.Rotation:
	case string:
		delete(v, allocator)
	case Validated_Default_Enum:
		for variant in v.variants {
			delete(variant, allocator)
		}
		delete(v.variants)
	case ^Validated_Default:
		validated_default_destroy(v, allocator)
		free(v, allocator)
	}
	self^ = {}
}

@(private, require_results)
validated_default_supports_paint_binder :: proc(self: ^Validated_Default) -> bool {
	switch inner in self {
	case f32, mln_style.Color, [2]f32, mln_style.Rotation, Validated_Default_Enum, bool:
		return true
	case string, mln_style.Lat_Lng:
		return false
	case ^Validated_Default:
		return validated_default_supports_paint_binder(inner)
	}
	return false
}

// Takes ownership of `self`, whose memory, from `allocator`, becomes the
// result's; free that with `mln_style.dynamic_default_destroy`.
@(private = "file", require_results)
validated_default_into_dynamic_default :: proc(
	self: Validated_Default,
	allocator := context.allocator,
) -> mln_style.Dynamic_Default {
	switch v in self {
	case f32:
		return v
	case bool:
		return v
	case mln_style.Color:
		return v
	case [2]f32:
		return v
	case mln_style.Lat_Lng:
		return v
	case mln_style.Rotation:
		return v
	case string:
		return v
	case Validated_Default_Enum:
		return mln_style.Dynamic_Default_Enum{variants = v.variants, default = v.default}
	case ^Validated_Default:
		default := new_clone(validated_default_into_dynamic_default(v^, allocator), allocator)
		free(v, allocator)
		return default
	}
	return {}
}

// Returns memory from `allocator`; free it with `validated_default_destroy`.
@(private = "file")
validate_scalar_default :: proc(
	prop_name: string,
	default: mln_plugin.Property_Default,
	allocator := context.allocator,
) -> (
	value: Validated_Default,
	err: mln_plugin.Error,
) {
	switch v in default {
	case mln_plugin.Property_Default_Float:
		if !support.is_finite(f32(v)) {
			return {}, invalid_argument("property '%s' default float must be finite", prop_name)
		}
		return f32(v), nil
	case bool:
		return v, nil
	case mln_plugin.Color:
		if !support.is_finite([4]f32{v.r, v.g, v.b, v.a}) {
			return {}, invalid_argument("property '%s' default color components must be finite", prop_name)
		}
		if !(v.a >= 0.0 && v.a <= 1.0) {
			alpha := strings.builder_make(context.temp_allocator)
			support.write_rust_display_f32(&alpha, v.a)
			err = invalid_argument(
				"property '%s' default color alpha %s must be in 0.0..=1.0",
				prop_name,
				strings.to_string(alpha),
			)
			return
		}
		return to_color(v), nil
	case [2]f32:
		if !support.is_finite(v) {
			return {}, invalid_argument("property '%s' default vec2 must be finite", prop_name)
		}
		return v, nil
	case mln_plugin.Lat_Lng:
		lat_lng := to_lat_lng(v) or_return
		return lat_lng, nil
	case mln_plugin.Property_Default_Rotation_Degrees:
		if !support.is_finite(f32(v)) {
			return {}, invalid_argument("property '%s' default rotation_degrees must be finite", prop_name)
		}
		return mln_style.rotation_make(f64(v)), nil
	case string:
		return strings.clone(v, allocator), nil
	case mln_plugin.Property_Default_Enum:
		if len(v.variants) == 0 {
			return {}, invalid_argument("enum property '%s' must declare at least one variant", prop_name)
		}
		if int(v.default_index) >= len(v.variants) {
			err = invalid_argument(
				"enum property '%s' default index %d is out of range for %d variants",
				prop_name,
				v.default_index,
				len(v.variants),
			)
			return
		}
		seen := make(map[string]struct{}, context.temp_allocator)
		owned := make([dynamic]string, 0, len(v.variants), allocator)
		defer if err != nil {
			for variant in owned {
				delete(variant, allocator)
			}
			delete(owned)
		}
		for variant in v.variants {
			if variant in seen {
				return {}, invalid_argument("enum property '%s' has duplicate variant '%s'", prop_name, variant)
			}
			seen[variant] = {}
			append(&owned, strings.clone(variant, allocator))
		}
		return Validated_Default_Enum{variants = owned, default = v.default_index}, nil
	case mln_plugin.Property_Default_Resource:
		return {}, invalid_argument("property '%s': resource values are not supported inside map properties", prop_name)
	case ^mln_plugin.Property_Default:
		return {}, invalid_argument("property '%s': nested map properties are not supported", prop_name)
	}
	return
}

@(private)
Validated_Property :: struct {
	name:           string, // Owned.
	scope:          mln_style.Property_Scope,
	data_driven:    bool,
	paint_lays_out: bool,
	transitions:    bool,
	attribute:      Maybe(string), // Owned.
	default:        Validated_Default, // Owned.
	resource:       Maybe(mln_style.Resource_Spec),
}

// Frees what `self` owns, which came from `allocator`.
@(private)
validated_property_destroy :: proc(self: ^Validated_Property, allocator := context.allocator) {
	delete(self.name, allocator)
	if attribute, ok := self.attribute.?; ok {
		delete(attribute, allocator)
	}
	validated_default_destroy(&self.default, allocator)
	self^ = {}
}

// A validated `mln_plugin.Layer_Desc` ready to build a `Dynamic_Layer_Type`.
// `validated_layer_desc_build` uses it up; else free it with
// `validated_layer_desc_destroy`.
Validated_Layer_Desc :: struct {
	name:                      string, // Owned.
	source_kind:               mln_style.Source_Kind,
	picks_tiles:               bool,
	data_only:                 bool,
	tile_order:                Tile_Order,
	terrain:                   On_Terrain,
	is_volume:                 bool,
	reports_content_elevation: bool,
	reads_style_images:        bool,
	participates_in_placement: bool,
	properties:                [dynamic]Validated_Property, // Owned.
	allocator:                 runtime.Allocator, // that of everything it owns
}

validated_layer_desc_destroy :: proc(self: ^Validated_Layer_Desc) {
	delete(self.name, self.allocator)
	support.destroy_list(&self.properties, validated_property_destroy, self.allocator)
	self^ = {}
}

// Builds a `Dynamic_Layer_Type` from the validated descriptor, wired to
// the handler returned by `make_handler`.
//
// Takes ownership of `self` on every path. `make_handler` runs once, or not at
// all where the build fails: it is lent the type's name, which a handler that
// keeps it copies, and returns a strong reference, which the type takes over.
// The type is from `allocator`, which must be thread-safe; free it with
// `support.arc_release`.
validated_layer_desc_build :: proc(
	self: Validated_Layer_Desc,
	make_handler: proc(name: string, data: $D) -> ^Dynamic_Layer_Handler,
	data: D,
	allocator := context.allocator,
) -> (
	layer_type: ^Dynamic_Layer_Type,
	err: mln_plugin.Error,
) {
	self := self
	defer validated_layer_desc_destroy(&self)
	config := validated_layer_desc_take_config(&self, allocator) or_return
	return dynamic_layer_type_create(config, make_handler(self.name, data), allocator), nil
}

// The config of the type that `self` describes, whose properties move into it.
// Its style type is from `allocator`, for `dynamic_layer_type_create`, which
// takes it over.
@(private = "file", require_results)
validated_layer_desc_take_config :: proc(
	self: ^Validated_Layer_Desc,
	allocator: runtime.Allocator,
) -> (
	config: Dynamic_Layer_Config,
	err: mln_plugin.Error,
) {
	dyn_properties := make([dynamic]mln_style.Dynamic_Property_Desc, 0, len(self.properties), self.allocator)
	for &p in self.properties {
		attribute: Maybe(string)
		if name, ok := p.attribute.?; ok {
			attribute = intern_str(name)
		}
		append(
			&dyn_properties,
			mln_style.Dynamic_Property_Desc {
				name = p.name,
				scope = p.scope,
				data_driven = p.data_driven,
				default = validated_default_into_dynamic_default(p.default, self.allocator),
				attribute = attribute,
				paint_lays_out = p.paint_lays_out,
				resource = p.resource,
				transitions = p.transitions,
			},
		)
		// The name and the default moved.
		p.name = ""
		p.default = {}
	}

	style_desc := mln_style.Dynamic_Layer_Desc {
		// The type copies the name.
		info = {name = self.name, source = self.source_kind, from_json = true},
		properties = dyn_properties,
		reports_content_elevation = self.reports_content_elevation,
	}
	if self.allocator != allocator {
		// The type keeps the properties, whose memory must then be its own.
		copied := mln_style.dynamic_layer_desc_clone(&style_desc, allocator)
		mln_style.dynamic_layer_desc_destroy(&style_desc)
		style_desc = copied
	}
	style_type, style_err := mln_style.dynamic_style_layer_type_create(style_desc, allocator)
	if style_err != nil {
		message := strings.builder_make(context.temp_allocator)
		mln_style.dynamic_layer_error_format(&message, style_err)
		return {}, mln_plugin.error_invalid_argument(strings.to_string(message))
	}

	return {
			style = style_type,
			tile_order = self.tile_order,
			terrain = self.terrain,
			volume = self.is_volume,
			picks_tiles = self.picks_tiles,
			data_only = self.data_only,
			reads_style_images = self.reads_style_images,
			participates_in_placement = self.participates_in_placement,
		},
		nil
}

// Validates `desc`, and copies what it keeps of it. Returns memory from
// `allocator`; free it with `validated_layer_desc_destroy`.
validate_layer_desc :: proc(
	desc: ^mln_plugin.Layer_Desc,
	allocator := context.allocator,
) -> (
	validated: Validated_Layer_Desc,
	err: mln_plugin.Error,
) {
	if desc.name == "" {
		return {}, mln_plugin.error_invalid_argument("layer.name must not be empty")
	}

	out := Validated_Layer_Desc {
		is_volume                 = desc.is_volume,
		reports_content_elevation = desc.reports_content_elevation,
		reads_style_images        = desc.reads_style_images,
		participates_in_placement = desc.participates_in_placement,
		allocator                 = allocator,
	}
	defer if err != nil {
		validated_layer_desc_destroy(&out)
	}
	switch desc.input {
	case .Frame:
		out.source_kind = .None
	case .Viewport_Tiles:
		out.source_kind = .None
		out.picks_tiles = true
	case .Geometry_Tiles:
		out.source_kind = .Geometry
	case .Geometry_Data:
		out.source_kind = .Geometry
		out.data_only = true
	case .Raster_Tiles:
		out.source_kind = .Raster
	case .Raster_Dem_Tiles:
		out.source_kind = .Raster_Dem
	case .Source_Tiles:
		out.source_kind = .Any
	}
	switch desc.tile_order {
	case .By_Id:
		out.tile_order = .By_Id
	case .By_Y:
		out.tile_order = .By_Y
	}
	switch desc.terrain_mode {
	case .Flat:
		out.terrain = On_Terrain_Flat{}
	case .Stands:
		out.terrain = Render_Layer_Ground_Depth.None
	case .Stands_Hiding_Behind_Ground:
		out.terrain = Render_Layer_Ground_Depth.Occlusion
	case .Drapes:
		out.terrain = On_Terrain_Drapes{}
	}

	if len(desc.properties) > mln_style.MAX_DYNAMIC_PROPERTIES {
		err = invalid_argument(
			"layer '%s' declares %d properties, exceeding maximum (%d)",
			desc.name,
			len(desc.properties),
			mln_style.MAX_DYNAMIC_PROPERTIES,
		)
		return
	}

	out.properties = make([dynamic]Validated_Property, 0, len(desc.properties), allocator)
	names := make(map[string]struct{}, context.temp_allocator)
	paint_names := make(map[string]struct{}, context.temp_allocator)
	attributes := make(map[string]struct{}, context.temp_allocator)
	data_driven_paint := 0

	for p in desc.properties {
		if p.name == "" {
			return {}, invalid_argument("layer '%s' has a property with an empty name", desc.name)
		}
		if p.name in names {
			return {}, invalid_argument("layer '%s' has duplicate property '%s'", desc.name, p.name)
		}
		names[p.name] = {}
		property := Validated_Property {
			data_driven    = p.data_driven,
			paint_lays_out = p.paint_lays_out,
			transitions    = p.transitions,
		}
		defer if err != nil {
			validated_property_destroy(&property, allocator)
		}
		switch p.scope {
		case .Paint:
			property.scope = .Paint
		case .Layout:
			property.scope = .Layout
		}
		if property.scope == .Paint {
			paint_names[p.name] = {}
			if p.data_driven {
				data_driven_paint += 1
			}
		}

		#partial switch v in p.default {
		case mln_plugin.Property_Default_Resource:
			usage_bits := transmute(u32)v.usage
			usage, known := mln_style.resource_use_from_bits(usage_bits)
			if !known {
				return {}, invalid_argument("property '%s': unknown resource usage bits 0x%x", p.name, usage_bits)
			}
			if usage == {} {
				return {}, invalid_argument("property '%s': resource usage must not be empty", p.name)
			}
			property.resource = mln_style.Resource_Spec {
				usage = usage,
				kind  = v.kind,
			}
			property.default = strings.clone(v.default_url, allocator)
		case ^mln_plugin.Property_Default:
			if property.scope != .Paint {
				return {}, invalid_argument("property '%s': map properties are only supported in paint", p.name)
			}
			if p.paint_lays_out {
				return {}, invalid_argument("property '%s': map properties cannot set paint_lays_out", p.name)
			}
			inner := validate_scalar_default(p.name, v^, allocator) or_return
			property.default = new_clone(inner, allocator)
		case:
			property.default = validate_scalar_default(p.name, p.default, allocator) or_return
		}

		if property.scope == .Layout {
			if p.transitions {
				return {}, invalid_argument("property '%s': layout properties do not support transitions", p.name)
			}
			if p.paint_lays_out {
				return {}, invalid_argument("property '%s': layout properties cannot set paint_lays_out", p.name)
			}
		}

		if p.attribute_name != "" {
			attr := p.attribute_name
			if property.scope != .Paint {
				err = invalid_argument("property '%s': attribute_name is only supported on paint properties", p.name)
				return
			}
			if !p.data_driven {
				return {}, invalid_argument("property '%s': attribute_name requires data_driven", p.name)
			}
			if !validated_default_supports_paint_binder(&property.default) {
				err = invalid_argument(
					"property '%s': attribute_name is only supported on Float, Color, Vec2, RotationDegrees, Enum, and Bool paint properties",
					p.name,
				)
				return
			}
			if attr in attributes {
				return {}, invalid_argument("layer '%s' has duplicate attribute '%s'", desc.name, attr)
			}
			attributes[attr] = {}
			property.attribute = strings.clone(attr, allocator)
		}

		if spec, ok := property.resource.?; ok {
			paint := property.scope == .Paint
			if paint && spec.usage != {.Draw} {
				return {}, invalid_argument("property '%s': only drawing reads a paint resource property", p.name)
			}
			if paint && p.data_driven {
				err = invalid_argument("property '%s': paint resource properties name one file for the layer", p.name)
				return
			}
			if !paint && out.source_kind != .Geometry {
				return {}, invalid_argument("property '%s': layout resource properties need a geometry layer", p.name)
			}
			if property.attribute != nil || p.paint_lays_out {
				err = invalid_argument(
					"property '%s': resource properties take no attribute and don't lay out paint",
					p.name,
				)
				return
			}
			if p.transitions {
				return {}, invalid_argument("property '%s': resource properties do not support transitions", p.name)
			}
		}

		property.name = strings.clone(p.name, allocator)
		append(&out.properties, property)
	}

	if data_driven_paint > mln_style.MAX_DYNAMIC_DATA_DRIVEN_PAINT {
		err = invalid_argument(
			"layer '%s' has %d data-driven paint properties, exceeding maximum (%d)",
			desc.name,
			data_driven_paint,
			mln_style.MAX_DYNAMIC_DATA_DRIVEN_PAINT,
		)
		return
	}

	for prop in out.properties {
		if base, ok := support.strip_suffix(prop.name, "-transition"); ok && base in paint_names {
			err = invalid_argument("property '%s' collides with paint transition property for '%s'", prop.name, base)
			return
		}
	}

	out.name = strings.clone(desc.name, allocator)
	return out, nil
}
