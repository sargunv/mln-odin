package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"

// The registrations that a runtime, its renderers and its tile workers
// share: the expression functions, the layer types, the source types, the
// extension members, feature transforms, projections and sprite types.
//
// An app fills a `Registry_Builder` by explicit calls, `mln_builtins`'s
// `register_builtins` first, and builds the `Registry` once. Tile workers
// in other wasm instances make the same calls, since they run the app's own
// module.

// Makes a renderer's participant of a placing layer type.
//
// `string` is the name of a runtime-defined layer type, which it owns. Free it
// with `placement_factory_destroy`, or use it up with
// `placement_factory_create_placement`.
@(private)
Placement_Factory :: union #no_nil {
	Placement_Factory_Static,
	string,
}

// A placing layer type's typed table, and a proc that knows its type.
@(private)
Placement_Factory_Static :: struct {
	// The `^Placement_Type(..)` that `create` casts it back to. Borrowed: a
	// typed table lives as long as the process.
	placement_type: rawptr,
	// `participant` of `placement_type`: a new participant from `allocator`.
	create:         proc(placement_type: rawptr, allocator: runtime.Allocator) -> ^Erased_Placement,
}

// Returns memory from `allocator`; free it with `placement_factory_destroy`.
@(private, require_results)
placement_factory_clone :: proc(self: ^Placement_Factory, allocator := context.allocator) -> Placement_Factory {
	if name, ok := self.(string); ok {
		return strings.clone(name, allocator)
	}
	return self^
}

// Frees the name of a runtime-defined type, which came from `allocator`.
@(private)
placement_factory_destroy :: proc(self: ^Placement_Factory, allocator := context.allocator) {
	if name, ok := self.(string); ok {
		delete(name, allocator)
	}
	self^ = {}
}

// The participant: an owned box from `allocator`. Takes ownership of `self`,
// which must come from `allocator` too.
@(private, require_results)
placement_factory_create_placement :: proc(
	self: Placement_Factory,
	allocator := context.allocator,
) -> ^Erased_Placement {
	switch factory in self {
	case Placement_Factory_Static:
		return factory.create(factory.placement_type, allocator)
	case string:
		// `dynamic_placement_make` copies the name.
		defer delete(factory, allocator)
		return &new_clone(dynamic_placement_make(factory, allocator), allocator).erased_placement
	}
	return nil
}

// Copies `name` into temp memory, as the caller may free what it borrows it
// from.
@(private = "file")
duplicate :: proc(name: string) -> mln_style.Register_Error {
	return mln_style.Register_Error_Duplicate(strings.clone(name, context.temp_allocator))
}

// The error of a registration that was refused, with its text; nil for nil.
@(private = "file")
already_exists :: proc(err: mln_style.Register_Error) -> mln_plugin.Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return mln_plugin.error_already_exists(strings.to_string(b))
}

// What a `Registry` is built from.
//
// A value: make it with `registry_builder_make`, and free it with
// `registry_builder_destroy`, or use it up with `registry_builder_build`. It is
// a `mln_plugin.Plugin_Registrar`: pass `&builder.plugin_registrar` to a
// plugin's `register`.
Registry_Builder :: struct {
	plugin_registrar:   mln_plugin.Plugin_Registrar,
	experimental_style: bool,
	functions:          mln_style.Functions, // Owned.
	// Owned keys; Strong values.
	layer_types:        mln_style.Sorted_Map(string, ^Erased_Layer_Type),
	// Owned keys and values.
	placing_types:      mln_style.Sorted_Map(string, Placement_Factory),
	// Owned keys; Strong values.
	source_types:       mln_style.Sorted_Map(string, ^Erased_Source_Type),
	members:            [dynamic]^mln_style.Erased_Member, // Owned; each Strong.
	feature_transforms: [dynamic]^Feature_Transformer, // Owned; each Strong.
	// Owned keys and values.
	projections:        mln_style.Sorted_Map(string, mln_style.Map_Projection),
	// Owned keys; Strong values.
	sprite_types:       mln_style.Sorted_Map(string, ^Sprite_Provider),
	allocator:          runtime.Allocator,
}

// Destroys the registrations in the order of their fields.
registry_builder_destroy :: proc(self: ^Registry_Builder) {
	mln_style.functions_destroy(&self.functions)
	mln_style.sorted_map_destroy(&self.layer_types)
	mln_style.sorted_map_destroy(&self.placing_types)
	mln_style.sorted_map_destroy(&self.source_types)
	for member in self.members {
		mln_style.erased_member_release(member)
	}
	delete(self.members)
	for transform in self.feature_transforms {
		feature_transformer_release(transform)
	}
	delete(self.feature_transforms)
	mln_style.sorted_map_destroy(&self.projections)
	mln_style.sorted_map_destroy(&self.sprite_types)
	self^ = {}
}

// Prints `RegistryBuilder { functions: [..], experimental_style: ..,
// layer_types: [..], placing_types: [..], source_types: [..], members: [..],
// feature_transforms: [..], sprite_types: [..], projections: [..] }`, each list
// the names.
registry_builder_debug_format :: proc(b: ^strings.Builder, self: ^Registry_Builder) {
	write_names :: proc(b: ^strings.Builder, field: string, names: []string) {
		strings.write_string(b, field)
		strings.write_string(b, ": [")
		for name, i in names {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_str(b, name)
		}
		strings.write_byte(b, ']')
	}
	function_names := make([dynamic]string, 0, len(self.functions.defs), context.temp_allocator)
	functions := mln_style.functions_names(&self.functions)
	for name in mln_style.functions_names_next(&functions) {
		append(&function_names, name)
	}
	member_names := make([dynamic]string, 0, len(self.members), context.temp_allocator)
	for member in self.members {
		append(&member_names, mln_style.erased_member_name(member))
	}
	transform_names := make([dynamic]string, 0, len(self.feature_transforms), context.temp_allocator)
	for transform in self.feature_transforms {
		append(&transform_names, feature_transformer_name(transform))
	}
	strings.write_string(b, "RegistryBuilder { ")
	write_names(b, "functions", function_names[:])
	strings.write_string(b, ", experimental_style: ")
	strings.write_string(b, "true" if self.experimental_style else "false")
	write_names(b, ", layer_types", mln_style.sorted_map_keys(&self.layer_types))
	write_names(b, ", placing_types", mln_style.sorted_map_keys(&self.placing_types))
	write_names(b, ", source_types", mln_style.sorted_map_keys(&self.source_types))
	write_names(b, ", members", member_names[:])
	write_names(b, ", feature_transforms", transform_names[:])
	write_names(b, ", sprite_types", mln_style.sorted_map_keys(&self.sprite_types))
	write_names(b, ", projections", mln_style.sorted_map_keys(&self.projections))
	strings.write_string(b, " }")
}

// A builder without registrations. Returns memory from `allocator`; free it
// with `registry_builder_destroy`. The registry it builds comes from
// `allocator` too, and crosses threads: so must `allocator`.
@(require_results)
registry_builder_make :: proc(allocator := context.allocator) -> Registry_Builder {
	// The destroy procs of the maps, which run with `context.allocator` set to
	// the maps' allocator.
	destroy_name :: proc(name: ^string) {delete(name^)}
	destroy_layer_type :: proc(layer_type: ^^Erased_Layer_Type) {erased_layer_type_release(layer_type^)}
	destroy_placement_factory :: proc(factory: ^Placement_Factory) {placement_factory_destroy(factory)}
	destroy_source_type :: proc(source_type: ^^Erased_Source_Type) {erased_source_type_release(source_type^)}
	destroy_sprite_type :: proc(provider: ^^Sprite_Provider) {support.arc_release(provider^.owner)}

	return {
		plugin_registrar = {vtable = &registry_builder_plugin_registrar_vtable},
		functions = mln_style.functions_make(allocator),
		layer_types = mln_style.sorted_map_make(
			string,
			^Erased_Layer_Type,
			destroy_name,
			destroy_layer_type,
			allocator = allocator,
		),
		placing_types = mln_style.sorted_map_make(
			string,
			Placement_Factory,
			destroy_name,
			destroy_placement_factory,
			allocator = allocator,
		),
		source_types = mln_style.sorted_map_make(
			string,
			^Erased_Source_Type,
			destroy_name,
			destroy_source_type,
			allocator = allocator,
		),
		members = make([dynamic]^mln_style.Erased_Member, allocator),
		feature_transforms = make([dynamic]^Feature_Transformer, allocator),
		projections = mln_style.sorted_map_make(
			string,
			mln_style.Map_Projection,
			destroy_name,
			mln_style.map_projection_destroy,
			allocator = allocator,
		),
		sprite_types = mln_style.sorted_map_make(
			string,
			^Sprite_Provider,
			destroy_name,
			destroy_sprite_type,
			allocator = allocator,
		),
		allocator = allocator,
	}
}

// Enables experimental extensions to the MapLibre Style Spec for every
// map using this registry. Off by default. Their syntax and behavior
// may change or disappear without notice. Plugins register independently.
registry_builder_enable_experimental_style :: proc(self: ^Registry_Builder) {
	self.experimental_style = true
}

// Adds the layer type `layer_type`, both its halves, under its style half's
// name. Fails for a name that an earlier type took.
//
// `layer_type` is any `Layer_Type(..)`, and must live as long as the process.
// Its input must be of the kind of source that its style half names, which an
// assertion checks. The error lives in temp memory.
registry_builder_add_layer_type :: proc(
	self: ^Registry_Builder,
	layer_type: ^$L/Layer_Type,
) -> (
	err: mln_style.Register_Error,
) {
	// Only a table that is written wrong fails this.
	assert(
		layer_type.style.INFO.source == input_find_kind(intrinsics.type_polymorphic_record_parameter_value(L, 2)),
		"a layer type draws from the kind of source its style half names",
	)
	name := layer_type.style.INFO.name
	if mln_style.sorted_map_contains_key(&self.layer_types, name) {
		return duplicate(name)
	}
	mln_style.sorted_map_insert(
		&self.layer_types,
		strings.clone(name, self.allocator),
		layer_type_entry(layer_type, self.allocator),
	)
	return nil
}

// Adds the layer type of `placement_type`, a placement participant, both its
// halves, whose layers place with it (`Placement_Type`). Fails for a name
// that an earlier type took.
//
// `placement_type` is any `Placement_Type(..)`, which names the table of its
// layer type; both must live as long as the process. The layer type must say
// that it places (`PLACES`), which an assertion checks. The error lives in temp
// memory.
registry_builder_add_placing_layer_type :: proc(
	self: ^Registry_Builder,
	placement_type: ^$P/Placement_Type,
) -> (
	err: mln_style.Register_Error,
) {
	// Only a table that is written wrong fails this.
	assert(placement_type.layer.PLACES, "a placing layer type says that it places")
	registry_builder_add_layer_type(self, placement_type.layer) or_return
	mln_style.sorted_map_insert(
		&self.placing_types,
		strings.clone(placement_type.layer.style.INFO.name, self.allocator),
		Placement_Factory_Static {
			placement_type = placement_type,
			create = proc(placement_type: rawptr, allocator: runtime.Allocator) -> ^Erased_Placement {
				return participant((^P)(placement_type), allocator)
			},
		},
	)
	return nil
}

// Whether a layer type named `name` has already been registered.
@(require_results)
registry_builder_has_layer_type :: proc(self: ^Registry_Builder, name: string) -> bool {
	return mln_style.sorted_map_contains_key(&self.layer_types, name)
}

// Whether a source type named `name` has already been registered.
@(require_results)
registry_builder_has_source_type :: proc(self: ^Registry_Builder, name: string) -> bool {
	return mln_style.sorted_map_contains_key(&self.source_types, name)
}

// Whether an expression function named `name` has already been registered.
@(require_results)
registry_builder_has_function :: proc(self: ^Registry_Builder, name: string) -> bool {
	return mln_style.functions_contains(&self.functions, name)
}

// Whether a projection named `name` has already been registered.
@(require_results)
registry_builder_has_projection :: proc(self: ^Registry_Builder, name: string) -> bool {
	return mln_style.sorted_map_contains_key(&self.projections, name)
}

// Whether a sprite type named `name` has already been registered.
@(require_results)
registry_builder_has_sprite_type :: proc(self: ^Registry_Builder, name: string) -> bool {
	return mln_style.sorted_map_contains_key(&self.sprite_types, name)
}

// Adds a sprite provider under its name. Fails for an invalid name or one that an
// earlier provider took. Takes ownership of one strong reference to `provider` on
// every path. The error lives in temp memory.
registry_builder_add_sprite_provider :: proc(
	self: ^Registry_Builder,
	provider: ^Sprite_Provider,
) -> (
	err: mln_plugin.Error,
) {
	err = validate_sprite_type(provider.name)
	if err == nil && registry_builder_has_sprite_type(self, provider.name) {
		err = mln_plugin.error_already_existsf("sprite type '%s' is already registered", provider.name)
	}
	if err != nil {
		support.arc_release(provider.owner)
		return err
	}
	mln_style.sorted_map_insert(&self.sprite_types, strings.clone(provider.name, self.allocator), provider)
	return nil
}

// Registers an `mln_plugin.Sprite_Plugin_Type` directly in-process (for native
// and Wasm builds without crossing the C Plugin ABI). Takes ownership of
// `plugin` on every path; the error lives in temp memory.
registry_builder_add_sprite_plugin :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Sprite_Plugin_Type(P, $I),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_sprite_plugin(&self.plugin_registrar, plugin, table)
}

// Adds a runtime-defined layer type under its style half's name. Fails
// for a name that an earlier type took. Takes ownership of `layer_type` on
// every path. The error lives in temp memory.
registry_builder_add_dynamic_layer_type :: proc(
	self: ^Registry_Builder,
	layer_type: ^Dynamic_Layer_Type,
) -> (
	err: mln_style.Register_Error,
) {
	layer_type := layer_type
	name := layer_type.config.style.info.name
	if mln_style.sorted_map_contains_key(&self.layer_types, name) {
		defer support.arc_release(layer_type)
		return duplicate(name)
	}
	participates_in_placement := layer_type.config.participates_in_placement
	// The map takes over the reference: the type's `Erased_Layer_Type` counts
	// on the same block, which also keeps `name`.
	mln_style.sorted_map_insert(&self.layer_types, strings.clone(name, self.allocator), &layer_type.erased_layer_type)
	if participates_in_placement {
		mln_style.sorted_map_insert(
			&self.placing_types,
			strings.clone(name, self.allocator),
			Placement_Factory(strings.clone(name, self.allocator)),
		)
	}
	return nil
}

// Registers a `mln_plugin.Layer_Plugin_Type` directly in-process (for native
// and Wasm builds without crossing the C Plugin ABI). Takes ownership of
// `plugin` on every path; the error lives in temp memory.
registry_builder_add_layer_plugin :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Layer_Plugin_Type(P, $I, $R),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_layer_plugin(&self.plugin_registrar, plugin, table)
}

// Registers an `mln_plugin.Expression_Plugin_Type` directly in-process (for
// native and Wasm builds without crossing the C Plugin ABI). Takes ownership
// of `plugin` on every path; the error lives in temp memory.
registry_builder_add_expression_plugin :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Expression_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_expression_plugin(&self.plugin_registrar, plugin, table)
}

// Registers an `mln_plugin.Projection_Plugin_Type` directly in-process (for
// native and Wasm builds without crossing the C Plugin ABI). Takes ownership
// of `plugin` on every path; the error lives in temp memory.
registry_builder_add_projection_plugin :: proc(
	self: ^Registry_Builder,
	plugin: $P,
	table: ^mln_plugin.Projection_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_projection_plugin(&self.plugin_registrar, plugin, table)
}

// Adds a type-erased source type under its style half's name. Fails for
// a name that an earlier type took. Takes ownership of one strong reference
// to `source_type` on every path. The error lives in temp memory.
@(private)
registry_builder_add_erased_source_type :: proc(
	self: ^Registry_Builder,
	source_type: ^Erased_Source_Type,
) -> (
	err: mln_style.Register_Error,
) {
	style := erased_source_type_style(source_type, self.allocator)
	defer mln_style.erased_style_source_type_release(style)
	name := mln_style.erased_style_source_type_info(style).name
	if mln_style.sorted_map_contains_key(&self.source_types, name) {
		defer erased_source_type_release(source_type)
		return duplicate(name)
	}
	mln_style.sorted_map_insert(&self.source_types, strings.clone(name, self.allocator), source_type)
	return nil
}

// Adds the source type `source_type`, both its halves. Fails for a name that
// an earlier type took.
//
// `source_type` is any `Source_Type_Type(..)`, and must live as long as the
// process. The error lives in temp memory.
registry_builder_add_source_type :: proc(
	self: ^Registry_Builder,
	source_type: ^$T/Source_Type_Type,
) -> (
	err: mln_style.Register_Error,
) {
	return registry_builder_add_erased_source_type(self, erased_entry(source_type, self.allocator))
}

// Whether an extension member with `place` and `name` has already been registered.
@(require_results)
registry_builder_has_member :: proc(self: ^Registry_Builder, place: mln_style.Place, name: string) -> bool {
	if mln_style.targets_member(place, name) != nil {
		return true
	}
	for added in self.members {
		if mln_style.erased_member_place(added) == place && mln_style.erased_member_name(added) == name {
			return true
		}
	}
	return false
}

// Adds the extension member `member`, which gives the style's members of its
// place and name a type. Fails for a place and name that an earlier member
// took. Borrows `member`, which must live as long as the process. The error
// lives in temp memory.
registry_builder_add_member :: proc(
	self: ^Registry_Builder,
	member: ^mln_style.Member($T),
) -> (
	err: mln_style.Register_Error,
) {
	// A package-level member has no owner to count.
	return registry_builder_add_erased_member(self, &member.erased_member)
}

// Adds a dynamically constructed extension member. Fails for a place and
// name that an earlier member took. Takes ownership of one strong reference
// to `member` on every path. The error lives in temp memory.
registry_builder_add_erased_member :: proc(
	self: ^Registry_Builder,
	member: ^mln_style.Erased_Member,
) -> (
	err: mln_style.Register_Error,
) {
	name := mln_style.erased_member_name(member)
	if registry_builder_has_member(self, mln_style.erased_member_place(member), name) {
		defer mln_style.erased_member_release(member)
		place := "root" if mln_style.erased_member_place(member) == .Root else "layer"
		return mln_style.Register_Error_Duplicate(fmt.tprintf("%s member %s", place, name))
	}
	append(&self.members, member)
	return nil
}

// Registers an `mln_plugin.Style_Member_Type` directly in-process. Takes
// ownership of `member` on every path; the error lives in temp memory.
registry_builder_add_member_plugin :: proc(
	self: ^Registry_Builder,
	member: $M,
	table: ^mln_plugin.Style_Member_Type(M),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_member_plugin(&self.plugin_registrar, member, table)
}

// Whether a feature transform named `name` has already been registered.
@(require_results)
registry_builder_has_feature_transform :: proc(self: ^Registry_Builder, name: string) -> bool {
	for transform in self.feature_transforms {
		if feature_transformer_name(transform) == name {
			return true
		}
	}
	return false
}

// Adds a `Feature_Transformer` under its name. Fails for a name that an earlier
// transform took. Borrows `transform`, which must live as long as the process.
// The error lives in temp memory.
registry_builder_add_feature_transform :: proc(
	self: ^Registry_Builder,
	transform: ^Feature_Transformer,
) -> (
	err: mln_style.Register_Error,
) {
	static_ := support.arc_create(Static_Feature_Transformer{transformer = transform}, self.allocator)
	static_.feature_transformer = {
		owner  = &static_.arc,
		vtable = &static_feature_transformer_vtable,
	}
	return registry_builder_add_arc_feature_transform(self, &static_.feature_transformer)
}

// Adds a dynamically constructed `Feature_Transformer`. Fails for a name
// that an earlier transform took. Takes ownership of one strong reference to
// `transform` on every path. The error lives in temp memory.
registry_builder_add_arc_feature_transform :: proc(
	self: ^Registry_Builder,
	transform: ^Feature_Transformer,
) -> (
	err: mln_style.Register_Error,
) {
	name := feature_transformer_name(transform)
	if registry_builder_has_feature_transform(self, name) {
		defer feature_transformer_release(transform)
		return duplicate(name)
	}
	append(&self.feature_transforms, transform)
	return nil
}

// Registers an `mln_plugin.Feature_Transform_Type` directly in-process. Takes
// ownership of `transform` on every path; the error lives in temp memory.
registry_builder_add_feature_transform_plugin :: proc(
	self: ^Registry_Builder,
	transform: $T,
	table: ^mln_plugin.Feature_Transform_Type(T),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_feature_transform_plugin(&self.plugin_registrar, transform, table)
}

// Adds the projection `crs`, which a style's `projection.type` names.
// Fails for an invalid name (must contain a colon or dot and be at most
// 127 bytes), a name that an earlier projection took, or invalid CRS
// parameters (tile matrix set, `valid_bounds`, `latitude_range`,
// `meters_per_unit`, `wraps`, or `distance_metric`). Takes ownership of `crs`
// on every path. The error lives in temp memory.
registry_builder_add_projection :: proc(
	self: ^Registry_Builder,
	crs: mln_style.Crs,
) -> (
	err: mln_style.Register_Error,
) {
	crs := crs
	err = mln_style.crs_validate(&crs)
	if err != nil {
		mln_style.crs_destroy(&crs)
		return err
	}
	shared := support.arc_create(crs, mln_style.crs_destroy, self.allocator)
	return registry_builder_insert_projection(self, mln_style.map_projection_from_crs(shared, self.allocator))
}

// Takes ownership of `projection` on every path. The error lives in temp
// memory.
@(private = "file")
registry_builder_insert_projection :: proc(
	self: ^Registry_Builder,
	projection: mln_style.Map_Projection,
) -> (
	err: mln_style.Register_Error,
) {
	projection := projection
	name := mln_style.map_projection_name(&projection)
	if mln_style.sorted_map_contains_key(&self.projections, name) {
		defer mln_style.map_projection_destroy(&projection)
		return duplicate(name)
	}
	mln_style.sorted_map_insert(&self.projections, strings.clone(name, self.allocator), projection)
	return nil
}

// The registry of what `self` holds: a strong reference from the builder's
// allocator (release it with `support.arc_release`). Takes ownership of
// `self`: the caller zeroes its builder.
@(require_results)
registry_builder_build :: proc(self: Registry_Builder) -> ^Registry {
	projections := mln_style.sorted_map_into_entries(self.projections)
	defer delete(projections.values)
	defer delete(projections.keys)
	for name in projections.keys {
		delete(name, self.allocator)
	}
	return registry_create(
		self.experimental_style,
		support.arc_create(self.functions, mln_style.functions_destroy, self.allocator),
		self.layer_types,
		self.placing_types,
		self.source_types,
		self.members,
		self.feature_transforms,
		projections.values[:],
		self.sprite_types,
		self.allocator,
	)
}

// Counts references to a transform that lives as long as the process: the
// interface whose `owner` is this block, and which forwards to `transformer`.
@(private = "file")
Static_Feature_Transformer :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	transformer:         ^Feature_Transformer, // Borrowed: valid as long as the process.
}

// The wrapped transformer.
@(private = "file")
static_feature_transformer_target :: proc(transformer: ^Feature_Transformer) -> ^Feature_Transformer {
	return container_of(transformer, Static_Feature_Transformer, "feature_transformer").transformer
}

@(private = "file")
static_feature_transformer_name :: proc(transformer: ^Feature_Transformer) -> string {
	return feature_transformer_name(static_feature_transformer_target(transformer))
}

@(private = "file")
static_feature_transformer_plan :: proc(
	transformer: ^Feature_Transformer,
	style: ^mln_style.Style,
	plan: ^Transform_Planner,
) {
	feature_transformer_plan(static_feature_transformer_target(transformer), style, plan)
}

@(private = "file")
static_feature_transformer_transform :: proc(
	transformer: ^Feature_Transformer,
	cx: ^Transform_Context,
	out: ^Transform_Edits,
) -> mln_style.Error {
	return feature_transformer_transform(static_feature_transformer_target(transformer), cx, out)
}

@(private = "file", rodata)
static_feature_transformer_vtable := Feature_Transformer_VTable {
	name      = static_feature_transformer_name,
	plan      = static_feature_transformer_plan,
	transform = static_feature_transformer_transform,
}

@(private = "file", rodata)
registry_builder_plugin_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_sprite_plugin            = registry_builder_plugin_registrar_add_sprite_plugin,
	add_layer_plugin             = registry_builder_plugin_registrar_add_layer_plugin,
	add_expression_plugin        = registry_builder_plugin_registrar_add_expression_plugin,
	add_projection_plugin        = registry_builder_plugin_registrar_add_projection_plugin,
	add_member_plugin            = registry_builder_plugin_registrar_add_member_plugin,
	add_feature_transform_plugin = registry_builder_plugin_registrar_add_feature_transform_plugin,
}

// `registry_builder_add_sprite_plugin` of the plugin that the SDK erased. Takes
// ownership of it on every path.
@(private = "file")
registry_builder_plugin_registrar_add_sprite_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	return registry_builder_add_sprite_provider(self, plugin_sprite_provider_make(plugin, table, self.allocator))
}

// `registry_builder_add_layer_plugin` of the plugin that the SDK erased. Takes
// ownership of `plugin` on every path.
@(private = "file")
registry_builder_plugin_registrar_add_layer_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	plugin := plugin
	desc_name := table.desc((^struct{})(plugin.ptr)).name
	if mln_style.sorted_map_contains_key(&self.layer_types, desc_name) {
		defer support.erased_destroy(&plugin)
		return mln_plugin.error_already_existsf("layer type '%s' is already registered", desc_name)
	}
	layer_type := build_layer_plugin(plugin, table, self.allocator) or_return
	return already_exists(registry_builder_add_dynamic_layer_type(self, layer_type))
}

// `registry_builder_add_expression_plugin` of the plugin that the SDK erased.
// Takes ownership of it on every path.
@(private = "file")
registry_builder_plugin_registrar_add_expression_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	return register_expression_plugin(&self.functions, plugin, table)
}

// `registry_builder_add_projection_plugin` of the plugin that the SDK erased.
// Takes ownership of it on every path.
@(private = "file")
registry_builder_plugin_registrar_add_projection_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Projection_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	return register_projection_plugin(self, plugin, table)
}

// `registry_builder_add_member_plugin` of the plugin that the SDK erased. Takes
// ownership of it on every path.
@(private = "file")
registry_builder_plugin_registrar_add_member_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	member: support.Erased,
	table: ^mln_plugin.Style_Member_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	erased := build_member_plugin(member, table, self.allocator) or_return
	return already_exists(registry_builder_add_erased_member(self, erased))
}

// `registry_builder_add_feature_transform_plugin` of the plugin that the SDK
// erased. Takes ownership of it on every path.
@(private = "file")
registry_builder_plugin_registrar_add_feature_transform_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	transform: support.Erased,
	table: ^mln_plugin.Feature_Transform_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Registry_Builder, "plugin_registrar")
	adapted := build_feature_transform_plugin(transform, table, self.allocator) or_return
	return already_exists(registry_builder_add_arc_feature_transform(self, adapted))
}

// Adds the style specification's built-in projections: `mercator`,
// `vertical-perspective`, and `identity`. Fails when an earlier call added
// them. The error lives in temp memory.
register_builtin_projections :: proc(builder: ^Registry_Builder) -> (err: mln_style.Register_Error) {
	registry_builder_insert_projection(builder, mln_style.map_projection_mercator()) or_return
	registry_builder_insert_projection(builder, mln_style.map_projection_vertical_perspective()) or_return
	return registry_builder_insert_projection(builder, mln_style.map_projection_identity(builder.allocator))
}

// The expression functions, layer types, source types and extension
// members that a style parses against, its renderer draws and its tile
// workers lay out, and the projections that the style's `projection.type`
// names, built by a `Registry_Builder`. It doesn't change once built.
//
// A map and the renderer and tile workers that draw it must be given
// registries filled by the same calls: they identify functions, layer
// types and source types by name.
//
// Counted by reference: share it with `support.arc_clone`, release it with
// `support.arc_release`. In a reader's context (`registry_parts`), the values
// that the worker codec reads resolve the registrations they name against it.
// Crosses threads.
Registry :: struct {
	using arc:          support.Arc,
	style:              ^mln_style.Style_Registry, // Strong.
	// Owned keys; Strong values.
	layer_types:        mln_style.Sorted_Map(string, ^Erased_Layer_Type),
	// Owned keys and values.
	placing_types:      mln_style.Sorted_Map(string, Placement_Factory),
	// Owned keys; Strong values.
	source_types:       mln_style.Sorted_Map(string, ^Erased_Source_Type),
	feature_transforms: [dynamic]^Feature_Transformer, // Owned; each Strong.
	// Owned keys; Strong values.
	sprite_types:       mln_style.Sorted_Map(string, ^Sprite_Provider),
}

registry_destroy :: proc(self: ^Registry) {
	support.arc_release(self.style)
	mln_style.sorted_map_destroy(&self.layer_types)
	mln_style.sorted_map_destroy(&self.placing_types)
	mln_style.sorted_map_destroy(&self.source_types)
	for transform in self.feature_transforms {
		feature_transformer_release(transform)
	}
	delete(self.feature_transforms)
	mln_style.sorted_map_destroy(&self.sprite_types)
}

// Prints `Registry { style: .., .. }`.
registry_debug_format :: proc(b: ^strings.Builder, self: ^Registry) {
	strings.write_string(b, "Registry { style: ")
	mln_style.style_registry_debug_format(b, self.style)
	strings.write_string(b, ", .. }")
}

// Takes ownership of `functions` (one strong reference), of the maps, of
// `members` and `feature_transforms` (the arrays, and a strong reference for
// each item) and of the items of `projections`, whose array stays the caller's.
// Returns a strong reference from `allocator`; release it with
// `support.arc_release`.
@(private = "file", require_results)
registry_create :: proc(
	experimental_style: bool,
	functions: ^mln_style.Functions,
	layer_types: mln_style.Sorted_Map(string, ^Erased_Layer_Type),
	placing_types: mln_style.Sorted_Map(string, Placement_Factory),
	source_types: mln_style.Sorted_Map(string, ^Erased_Source_Type),
	members: [dynamic]^mln_style.Erased_Member,
	feature_transforms: [dynamic]^Feature_Transformer,
	projections: []mln_style.Map_Projection,
	sprite_types: mln_style.Sorted_Map(string, ^Sprite_Provider),
	allocator := context.allocator,
) -> ^Registry {
	layer_types, source_types, sprite_types := layer_types, source_types, sprite_types
	style_halves := make(
		[dynamic]^mln_style.Erased_Style_Layer_Type,
		0,
		mln_style.sorted_map_len(&layer_types),
		context.temp_allocator,
	)
	for layer_type in mln_style.sorted_map_values(&layer_types) {
		append(&style_halves, layer_type.vtable.style(layer_type, allocator))
	}
	style_source_halves := make(
		[dynamic]^mln_style.Erased_Style_Source_Type,
		0,
		mln_style.sorted_map_len(&source_types),
		context.temp_allocator,
	)
	for source_type in mln_style.sorted_map_values(&source_types) {
		append(&style_source_halves, erased_source_type_style(source_type, allocator))
	}
	style := mln_style.style_registry_make(
		functions,
		style_halves[:],
		style_source_halves[:],
		members[:],
		projections,
		allocator,
	)
	// The style registry took over the members, not their array.
	delete(members)
	if experimental_style {
		mln_style.style_registry_enable_experimental_style(&style)
	}
	for name in mln_style.sorted_map_keys(&sprite_types) {
		mln_style.style_registry_add_sprite_type(&style, name)
	}
	return support.arc_create(
		Registry {
			style = support.arc_create(style, mln_style.style_registry_destroy, allocator),
			layer_types = layer_types,
			placing_types = placing_types,
			source_types = source_types,
			feature_transforms = feature_transforms,
			sprite_types = sprite_types,
		},
		registry_destroy,
		allocator,
	)
}

// The expression functions. Borrowed: valid while `self` lives; a keeper
// retains it.
@(require_results)
registry_functions :: proc(self: ^Registry) -> ^mln_style.Functions {
	return self.style.parser.functions
}

// The layer type `name`: a new strong reference (release it with
// `erased_layer_type_release`), or nil.
@(require_results)
registry_layer_type :: proc(self: ^Registry, name: string) -> ^Erased_Layer_Type {
	layer_type, ok := mln_style.sorted_map_get(&self.layer_types, name)
	return erased_layer_type_retain(layer_type^) if ok else nil
}

// The feature transform registered under `name`, if any (nil otherwise): a
// new strong reference; release it with `feature_transformer_release`.
@(private, require_results)
registry_feature_transform :: proc(self: ^Registry, name: string) -> ^Feature_Transformer {
	for transform in self.feature_transforms {
		if feature_transformer_name(transform) == name {
			return feature_transformer_retain(transform)
		}
	}
	return nil
}

// The source type `name`, or nil. Borrowed: valid while `self` lives.
@(private, require_results)
registry_source_type :: proc(self: ^Registry, name: string) -> ^Erased_Source_Type {
	source_type, ok := mln_style.sorted_map_get(&self.source_types, name)
	return source_type^ if ok else nil
}

// The provider of the sprite type `name`, or nil. Borrowed: valid while `self`
// lives.
@(require_results)
registry_sprite_type :: proc(self: ^Registry, name: string) -> ^Sprite_Provider {
	provider, ok := mln_style.sorted_map_get(&self.sprite_types, name)
	return provider^ if ok else nil
}

// The attribution of `source`, as its type gives it; not ok without one,
// or for a type the registry lacks. Returns memory from `allocator`; free it with `delete`.
@(require_results)
registry_source_attribution :: proc(
	self: ^Registry,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> (
	text: string,
	ok: bool,
) {
	source_type := registry_source_type(self, mln_style.source_info(source).name)
	if source_type == nil {
		return {}, false
	}
	return erased_source_type_attribution(source_type, source, allocator)
}

// The parts of a `mln_wire.Context` that the values the worker codec reads
// resolve the registrations they name against: the registry itself, for
// layers' evaluated values, and its style registry's parts, for layers' style
// data and compound expressions. Borrowed from `self`.
@(require_results)
registry_parts :: proc(self: ^Registry) -> [3]any {
	return {self^, self.style^, registry_functions(self)^}
}
