package mln_style

import "base:intrinsics"
import "core:sync"
import "mln:support"

// The light's properties.
//
// derive_gen writes the set's stages, its table, `light_properties_clone` and
// `light_properties_destroy`.
// derive(PropertySet(paint))
Light_Properties :: struct($S: Stage = .Transitionable) {
	anchor:            intrinsics.type_field_type(
		Of(Light_Anchor_Type),
		STAGE[S],
	) `property:"interpolated=false" default:".Viewport"`,
	position:          intrinsics.type_field_type(
		Of(Position),
		STAGE[S],
	) `property:"interpolated=true" default:"position_make({1.15, 210.0, 30.0})"`,
	color:             intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	intensity:         intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.5"`,
	shadow_intensity:  intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.0"`,
	// `COLOR_NONE` inherits the directional light's `color`.
	ambient_color:     intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_NONE"`,
	// `NO_NUMBER` gives the ambient light an intensity of `1 - intensity`.
	ambient_intensity: intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"interpolated=true" default:"NO_NUMBER"`,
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
	if !convertible_is_object(value) {
		convertible_error_set(error, "light must be an object")
		return
	}

	it := names(Light, context.temp_allocator)
	for name in names_next(&it) {
		member := convertible_object_member(value, name) or_continue
		if conversion_error, failed := light_set_property(&light, name, &member, functions, allocator).?; failed {
			convertible_error_set(error, conversion_error.message)
			light_properties_destroy(&light.properties, allocator)
			return {}, false
		}
	}

	return light, true
}
