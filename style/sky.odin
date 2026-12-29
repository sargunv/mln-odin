package mln_style

import "base:intrinsics"
import "core:sync"
import "mln:support"

// The sky's properties.
//
// derive_gen writes the set's stages, its table, `sky_properties_clone` and
// `sky_properties_destroy`.
// derive(PropertySet(paint))
Sky_Properties :: struct($S: Stage = .Transitionable) {
	sky_color:         intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"color_rgba(136.0 / 255.0, 198.0 / 255.0, 252.0 / 255.0, 1.0)"`,
	horizon_color:     intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	fog_color:         intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	fog_ground_blend:  intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.5"`,
	horizon_fog_blend: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
	sky_horizon_blend: intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
	atmosphere_blend:  intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
}

// The style's sky.
//
// Free one held by value with `sky_destroy`. A style version's is shared by
// refcount; `arc` is zero when it is held by value.
Sky :: struct {
	using arc:  support.Arc,
	properties: Sky_Properties(.Transitionable), // Owned.
}

// Frees what the properties own, which came from `allocator`. For `support.arc_create`.
sky_destroy :: proc(self: ^Sky, allocator := context.allocator) {
	sky_properties_destroy(&self.properties, allocator)
}

// The storage of `sky_table`.
@(private = "file")
sky_table_static: struct {
	once:  sync.Once,
	table: Property_Table,
}

// The paint set's table joined with the empty layout table of `No_Properties`.
// impl(Properties)
sky_table :: proc($T: typeid) -> ^Property_Table where T == Sky {
	storage := &sky_table_static
	sync.once_do(
		&storage.once,
		proc() {
			table, err := property_table_joined(&sky_properties_table, &no_properties_table)
			// derive_gen checks the tables, which are constant.
			assert(err == nil)
			sky_table_static.table = table
		},
	)
	return &storage.table
}

// impl(Properties)
sky_paint :: proc(self: ^Sky) -> ^Sky_Properties(.Transitionable) {
	return &self.properties
}

// The sky has no layout properties, so nil.
// impl(Properties)
sky_layout :: proc(self: ^Sky) -> ^No_Properties {
	return nil
}

// Sets a property (or `<name>-transition`) from a style JSON value, whose
// expressions parse against `functions`; the value comes from `allocator`.
// The error's text lives in temp memory.
sky_set_property :: proc(
	self: ^Sky,
	name: string,
	value: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	owner := In_Place(Sky){self}
	set_err := set_property(Sky, &owner, name, nil, value, functions, allocator)
	defer set_property_error_destroy(&set_err)
	switch error in set_err {
	case Set_Property_Error_Invalid:
		return convertible_error_make(error.message, context.temp_allocator)
	case Set_Property_Error_Unknown:
		return convertible_error_make("sky doesn't support this property", context.temp_allocator)
	}
	return nil
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
sky_property :: proc(self: ^Sky, name: string, allocator := context.allocator) -> Style_Property {
	return property(self, name, allocator)
}

// Converts the style's `sky`, whose expressions parse against `functions`.
// `ok` false, with `error` set, for a value that is no sky. Returns memory
// from `allocator`; free it with
// `sky_properties_destroy(&sky.properties)`.
convert_sky :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	sky: Sky,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "sky must be an object")
		return
	}

	it := names(Sky, context.temp_allocator)
	for name in names_next(&it) {
		member := convertible_object_member(value, name) or_continue
		if conversion_error, failed := sky_set_property(&sky, name, &member, functions, allocator).?; failed {
			convertible_error_set(error, conversion_error.message)
			sky_properties_destroy(&sky.properties, allocator)
			return {}, false
		}
	}

	return sky, true
}
