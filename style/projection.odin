package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// The geometric surface a `Map_Projection` maps geographic coordinates onto.
//
// Free it with `projection_surface_destroy`.
Projection_Surface :: union #no_nil {
	// A planar projection mapping longitude and latitude onto the `[0, 1] ×
	// [0, 1]` world square (`mercator`, `identity`, and custom CRS plugins).
	World_Mapping,
	// The 3D sphere (`vertical-perspective`).
	Projection_Surface_Spherical,
}

// The 3D sphere (`vertical-perspective`).
Projection_Surface_Spherical :: struct {}

// A copy that shares a registered projection's mapping.
@(require_results)
projection_surface_clone :: proc(self: ^Projection_Surface) -> Projection_Surface {
	switch &world in self {
	case World_Mapping:
		return world_mapping_clone(&world)
	case Projection_Surface_Spherical:
		return Projection_Surface_Spherical{}
	}
	return {}
}

// Releases a registered projection's mapping and leaves Mercator's.
projection_surface_destroy :: proc(self: ^Projection_Surface) {
	switch &world in self {
	case World_Mapping:
		world_mapping_destroy(&world)
	case Projection_Surface_Spherical:
	}
	self^ = {}
}

// Both the sphere, or equal mappings.
@(require_results)
projection_surface_equal :: proc(a, b: ^Projection_Surface) -> bool {
	switch world in a {
	case World_Mapping:
		other := b.(World_Mapping) or_return
		return world_mapping_equal(world, other)
	case Projection_Surface_Spherical:
		_, ok := b.(Projection_Surface_Spherical)
		return ok
	}
	return false
}

// A map projection registered in a `Style_Registry`: one of the style spec's
// built-in projections (`mercator`, `vertical-perspective`, `identity`) or a
// custom planar CRS plugin.
//
// Free it with `map_projection_destroy`.
Map_Projection :: struct {
	name:    Projection_Name, // Owned.
	surface: Projection_Surface, // Owned.
}

// Returns memory from `allocator`; free it with `map_projection_destroy`.
@(require_results)
map_projection_clone :: proc(self: ^Map_Projection, allocator := context.allocator) -> Map_Projection {
	return {name = projection_name_clone(&self.name), surface = projection_surface_clone(&self.surface)}
}

// Writes `MapProjection { name: "<name>", surface: .. }`.
map_projection_debug_format :: proc(b: ^strings.Builder, self: ^Map_Projection) {
	strings.write_string(b, "MapProjection { name: ")
	projection_name_debug_format(b, &self.name)
	strings.write_string(b, ", surface: ")
	switch &world in self.surface {
	case World_Mapping:
		strings.write_string(b, "Planar(")
		world_mapping_debug_format(b, &world)
		strings.write_byte(b, ')')
	case Projection_Surface_Spherical:
		strings.write_string(b, "Spherical")
	}
	strings.write_string(b, " }")
}

map_projection_destroy :: proc(self: ^Map_Projection) {
	projection_name_destroy(&self.name)
	projection_surface_destroy(&self.surface)
}

@(require_results)
map_projection_equal :: proc(a, b: ^Map_Projection) -> bool {
	return projection_name_equal(&a.name, &b.name) && projection_surface_equal(&a.surface, &b.surface)
}

// Built-in Web Mercator projection (`"mercator"`).
@(require_results)
map_projection_mercator :: proc() -> Map_Projection { 	// lint: static-getter (its surface can't be a constant)
	return {name = PROJECTION_NAME_MERCATOR, surface = World_Mapping{}}
}

// Built-in spherical vertical perspective projection
// (`"vertical-perspective"`).
@(require_results)
map_projection_vertical_perspective :: proc() -> Map_Projection { 	// lint: static-getter (its surface can't be a constant)
	return {name = PROJECTION_NAME_VERTICAL_PERSPECTIVE, surface = Projection_Surface_Spherical{}}
}

// Built-in identity planar projection (`"identity"`). Returns memory from
// `allocator`; free it with `map_projection_destroy`.
@(require_results)
map_projection_identity :: proc(allocator := context.allocator) -> Map_Projection {
	crs := support.arc_create(crs_identity(allocator), crs_destroy, allocator)
	return map_projection_from_crs(crs, allocator)
}

// A planar projection backed by a registered `Crs`. Takes ownership of a
// strong reference to `crs`. Returns memory from `allocator`; free it with
// `map_projection_destroy`.
@(require_results)
map_projection_from_crs :: proc(crs: ^Crs, allocator := context.allocator) -> Map_Projection {
	name := projection_name_from_string(crs.name, allocator)
	return {name = name, surface = world_mapping_make(crs, allocator)}
}

// A planar projection wrapping a `World_Mapping`. Takes ownership of
// `world`. Returns memory from `allocator`; free it with
// `map_projection_destroy`.
@(require_results)
map_projection_planar :: proc(world: World_Mapping, allocator := context.allocator) -> Map_Projection {
	world := world
	name := projection_name_from_string(world_mapping_name(&world), allocator)
	return {name = name, surface = world}
}

// The projection's registered name (`"mercator"`, `"vertical-perspective"`,
// `"identity"`, `"EPSG:3413"`, etc.). Borrowed: valid while `self` lives.
@(require_results)
map_projection_name :: proc(self: ^Map_Projection) -> string {
	return projection_name_as_str(&self.name)
}

// Whether this projection draws onto the 3D sphere.
@(require_results)
map_projection_is_spherical :: proc(self: ^Map_Projection) -> bool {
	_, ok := self.surface.(Projection_Surface_Spherical)
	return ok
}

// Whether this projection can blend smoothly with `other` (identical, or a
// blend between spherical vertical perspective and Web Mercator).
@(require_results)
map_projection_can_blend_with :: proc(self: ^Map_Projection, other: ^Map_Projection) -> bool {
	is_mercator :: proc(surface: ^Projection_Surface) -> bool {
		world := surface.(World_Mapping) or_return
		return world_mapping_equal(world, mercator)
	}
	return(
		map_projection_equal(self, other) ||
		(map_projection_is_spherical(self) && is_mercator(&other.surface)) ||
		(map_projection_is_spherical(other) && is_mercator(&self.surface)) \
	)
}

// How longitude and latitude map to the world square: this projection's
// planar mapping, or Web Mercator's for a spherical projection. Borrowed (a
// copy that holds no reference of its own): valid while `self` lives; a
// keeper clones it with `world_mapping_clone`.
@(require_results)
map_projection_world :: proc(self: ^Map_Projection) -> World_Mapping {
	return self.surface.(World_Mapping) or_else mercator
}

// The style's root `projection` object.
//
// Its `type` is a projection name, the `globe` preset, or a transition or
// zoom expression between `mercator`, `vertical-perspective`, and `globe`.
// `identity` and custom namespaced projections (`EPSG:3413`,
// `org.maplibre.mlnrs.plugin.planar`, ...) are accepted as plain constant
// names only, never inside transitions or expressions.
//
// `type` is undefined in the zero value. Free it with `projection_destroy`.
// `arc` is zero when it is held by value.
Projection :: struct {
	using arc: support.Arc,
	kind:      Property_Value(Projection_Definition), // Owned.
}

// Returns memory from `allocator`; free it with `projection_destroy`.
@(require_results)
projection_clone :: proc(self: ^Projection, allocator := context.allocator) -> Projection {
	return {kind = property_value_clone(&self.kind, allocator)}
}

// The allocator of what `kind` owns: that of the projection's block when it
// lives behind an `Arc`, else the context allocator.
@(private = "file")
projection_allocator :: proc(self: ^Projection) -> runtime.Allocator {
	return self.arc.allocator if self.arc.allocator.procedure != nil else context.allocator
}

// Frees `kind`, which came from the allocator of the projection's block when it
// is shared, else from the context allocator. Leaves the zero value but for
// `arc`.
projection_destroy :: proc(self: ^Projection) {
	property_value_destroy(&self.kind, projection_allocator(self))
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
projection_equal :: proc(a, b: ^Projection) -> bool {
	return property_value_equal(&a.kind, &b.kind)
}

when ODIN_TEST {
	// Sets the property `name` (only `type`) from its style JSON `value`,
	// whose expressions parse against `functions`; the error's text lives in
	// temp memory. The value comes from `allocator`.
	@(private)
	projection_set_property :: proc(
		self: ^Projection,
		name: string,
		value: ^Convertible,
		functions: ^Functions,
		allocator := context.allocator,
	) -> Maybe(Convertible_Error) {
		if name != "type" {
			return convertible_error_make("projection doesn't support this property", context.temp_allocator)
		}
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		if !projection_set_type_json(self, value, functions, &error, allocator) {
			return convertible_error_clone(error, context.temp_allocator)
		}
		return nil
	}
}

// The property `name` (only `type`; undefined for any other). Returns memory
// from `allocator`; free it with `style_property_destroy`.
@(private, require_results)
projection_property :: proc(self: ^Projection, name: string, allocator := context.allocator) -> Style_Property {
	if name != "type" {
		return {}
	}
	return make_style_property(&self.kind, allocator)
}

// The `type` property value: undefined (defaults to `mercator`), a constant
// `Projection_Definition`, or an expression. Returns memory from
// `allocator`; free it with `property_value_destroy`.
@(require_results)
projection_kind :: proc(self: ^Projection, allocator := context.allocator) -> Property_Value(Projection_Definition) {
	return property_value_clone(&self.kind, allocator)
}

// Sets `type` to a constant projection definition or an expression. Takes
// ownership of `kind`.
projection_set_type :: proc(self: ^Projection, kind: Property_Value(Projection_Definition)) {
	property_value_destroy(&self.kind, projection_allocator(self))
	self.kind = kind
}

// If `type` is a plain single projection name (`from == to`, `transition ==
// 1.0`), returns that name; false when unset, a transition, or an expression.
// Borrowed: valid while `self` lives unchanged.
@(require_results)
projection_plain_name :: proc(self: ^Projection) -> (name: string, ok: bool) {
	def := property_value_as_constant(&self.kind)
	if def == nil || !projection_name_equal(&def.from, &def.to) || def.transition != 1.0 {
		return {}, false
	}
	return projection_name_as_str(&def.from), true
}

// Sets `type` to a single projection name (built-in, `globe` preset, or
// namespaced plugin name). Fails with `Error_Kind.Invalid_Argument` for an
// invalid name, changing nothing. Copies `name` into `allocator`.
projection_set_name :: proc(self: ^Projection, name: string, allocator := context.allocator) -> (err: Error) {
	if !is_valid_projection_name(name) {
		return error_invalid_argumentf(
			"\"%s\" is not a valid projection name: use mercator, vertical-perspective, globe, identity, or a namespaced name with a colon or dot",
			name,
		)
	}
	// `name` may be the text of the type that this replaces.
	projection_set_type(self, projection_definition_make(name, allocator))
	return nil
}

// Whether the type reads the global state property `name`, or any global
// state property when `name` is nil.
@(private, require_results)
projection_reads_global_state :: proc(self: ^Projection, name: Maybe(string)) -> bool {
	refs := property_value_global_state_refs(&self.kind)
	if refs == nil {
		return false
	}
	key, ok := name.?
	return !ok || sorted_set_contains(refs, key)
}

// Makes `projection_evaluate` read `global-state` from `global_state`, which
// the type's expression retains.
@(private)
projection_capture_global_state :: proc(self: ^Projection, global_state: ^Shared_Global_State_Map) {
	if expression := property_value_as_expression(&self.kind); expression != nil {
		property_expression_base_capture_global_state(&expression.base, support.arc_clone(global_state))
	}
}

// How finely tiles are subdivided while this projection shows any of the
// sphere: the globe granularity for a projection that can draw the sphere
// at some zoom, none for any constant planar projection.
@(require_results)
projection_subdivision_granularity :: proc(self: ^Projection) -> Subdivision_Granularity_Setting {
	globe := Projection_Name(PROJECTION_NAME_GLOBE)
	vertical_perspective := Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE)
	def := property_value_as_constant(&self.kind)
	if style_value_is_undefined(&self.kind) ||
	   (def != nil &&
			   projection_name_equal(&def.from, &def.to) &&
			   !projection_name_equal(&def.from, &globe) &&
			   !projection_name_equal(&def.from, &vertical_perspective)) {
		return SUBDIVISION_GRANULARITY_SETTING_NONE
	}
	return SUBDIVISION_GRANULARITY_SETTING_GLOBE
}

// The definition at `zoom` and the style's global state, with the `globe`
// preset resolved; `mercator` when the style does not set one. Returns
// memory from `allocator`; free it with `projection_definition_destroy`.
@(require_results)
projection_evaluate :: proc(self: ^Projection, zoom: f64, allocator := context.allocator) -> Projection_Definition {
	definition: Projection_Definition
	switch &kind in self.kind {
	case Property_Value_Undefined:
		definition = projection_definition_default()
	case Projection_Definition:
		definition = projection_definition_clone(&kind)
	case Property_Expression(Projection_Definition):
		cx := Evaluation_Context {
			zoom = zoom,
		}
		definition = property_expression_evaluate(&kind, &cx, projection_definition_default(), allocator)
	}
	defer projection_definition_destroy(&definition)
	return projection_definition_at_zoom(&definition, zoom)
}

// Sets `type` from its style JSON `value`, whose expressions parse against
// `functions`. `ok` false, with `error` set, for a value that is no
// projection. The value comes from `allocator`.
@(private = "file")
projection_set_type_json :: proc(
	self: ^Projection,
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	ok: bool,
) {
	if name, is_string := convertible_to_string(value, context.temp_allocator);
	   is_string && !is_interpolable_projection_name(name) && is_plain_only_projection_name(name) {
		projection_set_type(self, projection_definition_make(name, allocator))
		return true
	}
	kind := convert_property_value(
		Projection_Definition,
		value,
		error,
		{interpolated = true},
		functions,
		allocator,
	) or_return
	if elevation, failed := check_elevation(style_value_dependencies(&kind), false).?; failed {
		convertible_error_destroy(error)
		error^ = elevation
		property_value_destroy(&kind, allocator)
		return false
	}
	projection_set_type(self, kind)
	return true
}

// Converts the style's `projection`, whose expressions parse against
// `functions`. `ok` false, with `error` set, for a value that is no
// projection. Returns memory from `allocator`; free it with
// `projection_destroy`.
convert_projection :: proc(
	value: ^Convertible,
	functions: ^Functions,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	projection: Projection,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "projection must be an object")
		return
	}

	if kind, has_type := convertible_object_member(value, "type");
	   has_type && !projection_set_type_json(&projection, &kind, functions, error, allocator) {
		// A refused type leaves the projection undefined, which owns nothing.
		return {}, false
	}
	return projection, true
}
