package mln_style

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"

// The sky's properties.
//
// derive_gen writes the set's stages, its table, `sky_properties_clone` and
// `sky_properties_destroy`.
// derive(PropertySet(paint))
Sky_Properties :: struct($S: Stage = .Transitionable) {
	sky_color:             intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"color_rgba(136.0 / 255.0, 198.0 / 255.0, 252.0 / 255.0, 1.0)"`,
	horizon_color:         intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	fog_color:             intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"interpolated=true" default:"COLOR_WHITE"`,
	fog_ground_blend:      intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.5"`,
	horizon_fog_blend:     intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
	sky_horizon_blend:     intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
	atmosphere_blend:      intrinsics.type_field_type(Of(f32), STAGE[S]) `property:"interpolated=true" default:"0.8"`,
	// Experimental: physical Rayleigh atmosphere visibility along the planet's
	// limb and outer shell (`NO_NUMBER` inherits `atmosphere_blend`).
	atmosphere_rim_blend:  intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"name=org.maplibre.mlnrs:atmosphere-rim-blend,interpolated=true" default:"NO_NUMBER"`,
	// Experimental: soft atmospheric halo glow color around the globe's limb.
	atmosphere_halo_color: intrinsics.type_field_type(
		Of(Color),
		STAGE[S],
	) `property:"name=org.maplibre.mlnrs:atmosphere-halo-color,interpolated=true" default:"color_rgba(0.0, 0.0, 0.0, 0.0)"`,
	// Experimental: extent of the soft outer halo in planet radii.
	atmosphere_halo_size:  intrinsics.type_field_type(
		Of(f32),
		STAGE[S],
	) `property:"name=org.maplibre.mlnrs:atmosphere-halo-size,interpolated=true" default:"0.08"`,
}

// Resolves the physical Rayleigh rim visibility in `[0, 1]`, falling back to
// `atmosphere_blend` when `atmosphere_rim_blend` is unset.
@(require_results)
sky_properties_resolved_atmosphere_rim_blend :: proc(self: ^Sky_Properties(.Possibly_Evaluated)) -> f32 {
	value := evaluated_uniform(&self.atmosphere_rim_blend)
	if value <= NO_NUMBER {
		value = evaluated_uniform(&self.atmosphere_blend)
	}
	return support.clamp_nan(value, 0.0, 1.0)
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

// Whether `name`, or the property that it is the transition of, is an
// experimental property of the sky, which
// `style_registry_enable_experimental_style` allows.
@(private = "file", require_results)
is_experimental_sky_property :: proc(name: string) -> bool {
	switch strings.trim_suffix(name, "-transition") {
	case "org.maplibre.mlnrs:atmosphere-rim-blend",
	     "org.maplibre.mlnrs:atmosphere-halo-color",
	     "org.maplibre.mlnrs:atmosphere-halo-size":
		return true
	}
	return false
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
	return convert_sky_with(value, functions, true, false, error, allocator)
}

// `convert_sky`, enforcing `experimental_style`. When `skip_experimental` is
// true (style document load), disabled experimental properties warn and are
// skipped rather than failing the whole sky object.
@(private)
convert_sky_with :: proc(
	value: ^Convertible,
	functions: ^Functions,
	experimental_style: bool,
	skip_experimental: bool,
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
		if !experimental_style && is_experimental_sky_property(name) {
			message := fmt.tprintf("sky: enable experimental style features to use '%s'", name)
			if skip_experimental {
				support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "Style sky property is invalid", {"error", message})
				continue
			}
			convertible_error_set(error, message)
			sky_properties_destroy(&sky.properties, allocator)
			return {}, false
		}
		if conversion_error, failed := sky_set_property(&sky, name, &member, functions, allocator).?; failed {
			convertible_error_set(error, conversion_error.message)
			sky_properties_destroy(&sky.properties, allocator)
			return {}, false
		}
	}

	return sky, true
}
