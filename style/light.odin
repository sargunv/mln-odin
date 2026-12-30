package mln_style

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"

// The light's properties.
//
// derive_gen writes the set's stages, its table, `light_properties_clone` and
// `light_properties_destroy`.
// derive(PropertySet(paint))
Light_Properties :: struct($S: Stage = .Transitionable) {
	anchor:              intrinsics.type_field_type(
		Of(Light_Anchor_Type),
		STAGE[S],
	) `property:"interpolated=false" default:".Viewport"`,
	position:            intrinsics.type_field_type(
		Of(Position),
		STAGE[S],
	) `property:"interpolated=true" default:"position_make({1.15, 210.0, 30.0})"`,
	color:               intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	intensity:           intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.5"`,
	shadow_intensity:    intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.0"`,
	// `COLOR_NONE` inherits the directional light's `color`.
	ambient_color:       intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_NONE"`,
	// `NO_NUMBER` gives the ambient light an intensity of `1 - intensity`.
	ambient_intensity:   intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"interpolated=true" default:"NO_NUMBER"`,
	// Default lighting mix for draped ground layers (`0` = unlit, `1` = fully lit).
	ground_lighting_mix: intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"name=org.maplibre.mlnrs:ground-lighting-mix,interpolated=true" default:"0.0"`,
}

// The ambient override for this frame, with either missing component
// derived from the evaluated directional light. Without an override,
// surfaces keep their own implicit ambient shading (`ok` false).
@(require_results)
light_properties_ambient :: proc(
	self: ^Light_Properties(.Possibly_Evaluated),
) -> (
	color: Color,
	intensity: f32,
	ok: bool,
) {
	color = evaluated_uniform(&self.ambient_color)
	intensity = evaluated_uniform(&self.ambient_intensity)
	if color == COLOR_NONE && intensity == NO_NUMBER {
		return {}, 0, false
	}
	if color == COLOR_NONE {
		color = evaluated_uniform(&self.color)
	}
	if intensity == NO_NUMBER {
		intensity = 1.0 - evaluated_uniform(&self.intensity)
	}
	return color, intensity, true
}

// Resolves a draped ground layer's lighting mix in `[0, 1]`, falling back to
// `ground_lighting_mix` when `layer_mix` is unset (`NO_NUMBER`).
@(require_results)
light_properties_resolved_ground_lighting_mix :: proc(
	self: ^Light_Properties(.Possibly_Evaluated),
	layer_mix: f32,
) -> f32 {
	raw := layer_mix
	if layer_mix <= NO_NUMBER {
		raw = evaluated_uniform(&self.ground_lighting_mix)
	}
	return support.clamp_nan(raw, 0.0, 1.0)
}

// The style's light.
//
// Free it with `light_properties_destroy(&light.properties)`; copy it with
// `light_properties_clone`. `arc` is zero when it is held by value.
Light :: struct {
	using arc:  support.Arc,
	properties: Light_Properties(.Transitionable), // Owned.
}

// Frees what the properties own, which came from `allocator`. For `support.arc_create`.
light_destroy :: proc(self: ^Light, allocator := context.allocator) {
	light_properties_destroy(&self.properties, allocator)
}

// The storage of `light_table`.
@(private = "file")
light_table_static: struct {
	once:  sync.Once,
	table: Property_Table,
}

// The paint set's table joined with the empty layout table of `No_Properties`.
// impl(Properties)
light_table :: proc($T: typeid) -> ^Property_Table where T == Light {
	storage := &light_table_static
	sync.once_do(
		&storage.once,
		proc() {
			table, err := property_table_joined(&light_properties_table, &no_properties_table)
			// The tables are constants, so only a mistake in the code makes the
			// join fail.
			assert(err == nil)
			light_table_static.table = table
		},
	)
	return &storage.table
}

// impl(Properties)
light_paint :: proc(self: ^Light) -> ^Light_Properties(.Transitionable) {
	return &self.properties
}

// nil: the light has no layout properties.
// impl(Properties)
light_layout :: proc(self: ^Light) -> ^No_Properties {
	return nil
}

// Sets a property (or `<name>-transition`) from a style JSON value, whose
// expressions parse against `functions`; the value comes from `allocator`.
// The error's text lives in temp memory.
light_set_property :: proc(
	self: ^Light,
	name: string,
	value: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	owner := In_Place(Light){self}
	set_err := set_property(Light, &owner, name, nil, value, functions, allocator)
	defer set_property_error_destroy(&set_err)
	switch error in set_err {
	case Set_Property_Error_Invalid:
		return convertible_error_make(error.message, context.temp_allocator)
	case Set_Property_Error_Unknown:
		return convertible_error_make("light doesn't support this property", context.temp_allocator)
	}
	return nil
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
light_property :: proc(self: ^Light, name: string, allocator := context.allocator) -> Style_Property {
	return property(self, name, allocator)
}

// The experimental property of the light, which
// `style_registry_enable_experimental_style` allows.
@(private = "file")
EXPERIMENTAL_GROUND_LIGHTING_MIX :: "org.maplibre.mlnrs:ground-lighting-mix"

// The experimental value of the light's `anchor`, allowed by the same.
@(private = "file")
EXPERIMENTAL_LIGHT_ANCHOR_PLANET :: "org.maplibre.mlnrs:planet"

@(private = "file")
is_experimental_light_property :: proc(name: string) -> bool {
	return strings.trim_suffix(name, "-transition") == EXPERIMENTAL_GROUND_LIGHTING_MIX
}

// Whether `value` is the string `needle` or holds it, however deep.
@(private = "file", require_results)
contains_string :: proc(value: ^Convertible, needle: string) -> bool {
	if text, is_string := convertible_to_string(value, context.temp_allocator); is_string && text == needle {
		return true
	}
	if convertible_is_array(value) {
		for i in 0 ..< convertible_array_length(value) {
			member := convertible_array_member(value, i)
			if contains_string(&member, needle) {
				return true
			}
		}
	}
	if convertible_is_object(value) {
		members := convertible_members(value)
		for _, member in convertible_members_next(&members) {
			if contains_string(member, needle) {
				return true
			}
		}
	}
	return false
}

// Converts the style's `light`, whose expressions parse against
// `functions`. `ok` false, with `error` set, for a value that is no light.
// Returns memory from `allocator`; free it with
// `light_properties_destroy(&light.properties)`.
convert_light :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	light: Light,
	ok: bool,
) {
	return convert_light_with(value, functions, true, false, error, allocator)
}

// `convert_light`, enforcing `experimental_style`. When `skip_experimental` is
// true (style document load), disabled experimental properties warn and are
// skipped rather than failing the whole light object.
@(private)
convert_light_with :: proc(
	value: ^Convertible,
	functions: ^Functions,
	experimental_style: bool,
	skip_experimental: bool,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	light: Light,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "light must be an object")
		return
	}

	it := names(Light, context.temp_allocator)
	for name in names_next(&it) {
		member := convertible_object_member(value, name) or_continue
		if !experimental_style && is_experimental_light_property(name) {
			message := fmt.tprintf("light: enable experimental style features to use '%s'", name)
			if skip_experimental {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style light property is invalid", {"error", message})
				continue
			}
			convertible_error_set(error, message)
			light_properties_destroy(&light.properties, allocator)
			return {}, false
		}
		if !experimental_style && name == "anchor" && contains_string(&member, EXPERIMENTAL_LIGHT_ANCHOR_PLANET) {
			message: string =
				"light: enable experimental style features to use anchor '" + EXPERIMENTAL_LIGHT_ANCHOR_PLANET + "'"
			if skip_experimental {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style light property is invalid", {"error", message})
				continue
			}
			convertible_error_set(error, message)
			light_properties_destroy(&light.properties, allocator)
			return {}, false
		}
		if conversion_error, failed := light_set_property(&light, name, &member, functions, allocator).?; failed {
			convertible_error_set(error, conversion_error.message)
			light_properties_destroy(&light.properties, allocator)
			return {}, false
		}
	}

	return light, true
}
