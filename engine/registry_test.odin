#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// Fails the test if a registration did.
expect_registered :: proc(t: ^testing.T, err: mln_style.Register_Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, fmt.tprintf("refused: %v", err), loc)
	}
}

// Fails the test unless a registration failed with `want`.
expect_refused :: proc(t: ^testing.T, got, want: mln_style.Register_Error, loc := #caller_location) {
	testing.expectf(t, mln_style.register_error_equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// The projection `name`, which must be registered. Borrowed: valid while
// `registry` lives.
expect_projection :: proc(
	t: ^testing.T,
	registry: ^Registry,
	name, message: string,
	loc := #caller_location,
) -> ^mln_style.Map_Projection {
	projection := mln_style.style_registry_projection(registry.style, name)
	if projection == nil {
		testing.fail_now(t, message, loc)
	}
	return projection
}

@(test)
registry__tests__shared_target_names_are_reserved_even_without_experimental_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	testing.expect(t, registry_builder_add_member(&builder, &mln_style.targets) != nil)
	testing.expect(t, registry_builder_add_member(&builder, &mln_style.destination) != nil)
}

@(test)
registry__tests__a_layer_type_registers_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	circles := &test_circle_features_type
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_layer_type(&builder, circles))
	expect_refused(t, registry_builder_add_layer_type(&builder, circles), mln_style.Register_Error_Duplicate("circle"))
}

// Free it with `mln_style.crs_destroy`, unless `registry_builder_add_projection`
// takes it.
named_crs :: proc(name: string) -> mln_style.Crs {
	crs := mln_style.crs_identity()
	delete(crs.name, crs.name_allocator)
	crs.name = strings.clone(name, crs.name_allocator)
	return crs
}

@(test)
registry__tests__a_projection_registers_under_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_projection(&builder, named_crs("test:crs")))
	expect_registered(t, registry_builder_add_projection(&builder, named_crs("org.maplibre.mlnrs.plugin.planar")))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	projection := expect_projection(t, registry, "test:crs", "registered")
	testing.expect_value(t, mln_style.map_projection_name(projection), "test:crs")
	projection = expect_projection(t, registry, "org.maplibre.mlnrs.plugin.planar", "registered")
	testing.expect_value(t, mln_style.map_projection_name(projection), "org.maplibre.mlnrs.plugin.planar")
	testing.expect(t, mln_style.style_registry_projection(registry.style, "test:other") == nil)
}

@(test)
registry__tests__a_projection_name_registers_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_projection(&builder, named_crs("test:crs")))
	expect_refused(
		t,
		registry_builder_add_projection(&builder, named_crs("test:crs")),
		mln_style.Register_Error_Duplicate("test:crs"),
	)
}

@(test)
registry__tests__a_projection_name_needs_a_colon_or_dot :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	names := [?]string{"", "mercator", "globe", "vertical-perspective", "identity", "equal-earth"}
	for name in names {
		expect_refused(
			t,
			registry_builder_add_projection(&builder, named_crs(name)),
			mln_style.Register_Error_Projection_Name(name),
		)
	}
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	for name in names {
		testing.expectf(t, mln_style.style_registry_projection(registry.style, name) == nil, "%q", name)
	}
}

@(test)
registry__tests__a_projection_validates_grid_bounds_units_and_metric :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each mutates a valid projection into one that is refused.
	Mutate_Crs :: proc(crs: ^mln_style.Crs)
	Case :: struct {
		label:  string,
		mutate: Mutate_Crs,
	}
	cases := [18]Case {
		// The tile matrix set.
		{label = "zero extent", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0, 0}, 0}
			}},
		{label = "negative extent", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0, 0}, -1}
			}},
		{label = "nan extent", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0, 0}, math.nan_f64()}
			}},
		{label = "inf extent", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0, 0}, math.INF_F64}
			}},
		{label = "nan origin x", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{math.nan_f64(), 0}, 1}
			}},
		{label = "inf origin y", mutate = proc(crs: ^mln_style.Crs) {
				crs.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0, math.NEG_INF_F64}, 1}
			}},
		{label = "empty lat range", mutate = proc(crs: ^mln_style.Crs) {
				crs.latitude_range = {10, 10}
			}},
		{label = "inverted lat range", mutate = proc(crs: ^mln_style.Crs) {
				crs.latitude_range = {20, -10}
			}},
		{label = "south below -90", mutate = proc(crs: ^mln_style.Crs) {
				crs.latitude_range = {-95, 90}
			}},
		{label = "north above 90", mutate = proc(crs: ^mln_style.Crs) {
				crs.latitude_range = {-90, 91}
			}},
		{label = "nan lat range", mutate = proc(crs: ^mln_style.Crs) {
				crs.latitude_range = {math.nan_f64(), 90}
			}},
		{label = "zero meters_per_unit", mutate = proc(crs: ^mln_style.Crs) {
				crs.meters_per_unit = 0
			}},
		{label = "negative meters_per_unit", mutate = proc(crs: ^mln_style.Crs) {
				crs.meters_per_unit = -1
			}},
		{label = "nan meters_per_unit", mutate = proc(crs: ^mln_style.Crs) {
				crs.meters_per_unit = math.nan_f64()
			}},
		{label = "inf meters_per_unit", mutate = proc(crs: ^mln_style.Crs) {
				crs.meters_per_unit = math.INF_F64
			}},
		{label = "zero spherical radius", mutate = proc(crs: ^mln_style.Crs) {
				crs.distance_metric = mln_style.Distance_Metric_Spherical{0}
			}},
		{label = "valid_bounds outside grid", mutate = proc(crs: ^mln_style.Crs) {
				crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-100, -90}, mln_style.Crs_Point{90, 90}}
			}},
		{label = "wrapping valid_bounds narrower than grid", mutate = proc(crs: ^mln_style.Crs) {
				crs.wraps = true
				crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-45, -90}, mln_style.Crs_Point{45, 90}}
			}},
	}
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	for case_ in cases {
		crs := named_crs("test:crs")
		case_.mutate(&crs)
		err := registry_builder_add_projection(&builder, crs)
		_, is_invalid := err.(mln_style.Register_Error_Invalid_Projection)
		testing.expectf(t, is_invalid, "%s", case_.label)
	}
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	testing.expect(t, mln_style.style_registry_projection(registry.style, "test:crs") == nil)
}

@(test)
registry__tests__the_builtin_projections_are_mercator_vertical_perspective_and_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, register_builtin_projections(&builder))
	expect_refused(t, register_builtin_projections(&builder), mln_style.Register_Error_Duplicate("mercator"))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	// `map_projection_world` lends the mapping, valid while `registry` lives.
	mercator := mln_style.map_projection_world(expect_projection(t, registry, "mercator", "mercator"))
	testing.expect(t, mln_style.world_mapping_equal(mercator, mln_style.mercator))
	testing.expect(
		t,
		mln_style.map_projection_is_spherical(
			expect_projection(t, registry, "vertical-perspective", "vertical-perspective"),
		),
	)
	identity := mln_style.map_projection_world(expect_projection(t, registry, "identity", "identity"))
	testing.expect_value(
		t,
		mln_style.world_mapping_tile_matrix_set(&identity),
		mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90, 90}, 180},
	)
	// Its coordinates are lng/lat unchanged, from -90 to 90 across the
	// world square and from 90 to -90 down it.
	world: [2][2]f64
	mln_style.world_mapping_world_from_lat_lngs(
		&identity,
		{mln_style.Crs_Lat_Lng{45, 45}, mln_style.Crs_Lat_Lng{-90, -90}},
		world[:],
	)
	testing.expect_value(t, world, [2][2]f64{{0.75, 0.25}, {0, 1}})
	coords := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
	mln_style.world_mapping_lat_lngs_from_world(&identity, {{0.75, 0.25}}, coords[:])
	testing.expect_value(t, coords, [1]mln_style.Crs_Lat_Lng{mln_style.Crs_Lat_Lng{45, 45}})
	empty := registry_builder_build(registry_builder_make())
	defer support.arc_release(empty)
	testing.expect(t, mln_style.style_registry_projection(empty.style, "identity") == nil)
}

// What the registry owns, forwards and prints.

// A transform that does nothing, named "test:counted".
Counted_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
	drops:               ^int, // Borrowed: valid for the test.
}

counted_transform_vtable := Feature_Transformer_VTable {
	name = proc(self: ^Feature_Transformer) -> string {return "test:counted"},
	plan = proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner) {},
	transform = proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
		return nil
	},
}

// A strong reference, whose last release counts in `drops`.
counted_transform_create :: proc(drops: ^int) -> ^Feature_Transformer {
	self := support.arc_create(Counted_Transform{drops = drops}, proc(self: ^Counted_Transform) {
		self.drops^ += 1
	})
	self.feature_transformer = {
		owner  = &self.arc,
		vtable = &counted_transform_vtable,
	}
	return &self.feature_transformer
}

@(test)
port__registry__a_refused_feature_transform_is_released :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := 0, 0
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_arc_feature_transform(&builder, counted_transform_create(&first)))
	expect_refused(
		t,
		registry_builder_add_arc_feature_transform(&builder, counted_transform_create(&second)),
		mln_style.Register_Error_Duplicate("test:counted"),
	)
	testing.expect_value(t, [2]int{first, second}, [2]int{0, 1})
	testing.expect(t, registry_builder_has_feature_transform(&builder, "test:counted"))

	registry := registry_builder_build(builder)
	builder = {}
	held := registry_feature_transform(registry, "test:counted")
	testing.expect(t, held != nil && registry_feature_transform(registry, "test:other") == nil)
	support.arc_release(registry)
	testing.expect_value(t, first, 0)
	feature_transformer_release(held)
	testing.expect_value(t, first, 1)

	// A builder that is destroyed releases what it holds.
	third := 0
	builder = registry_builder_make()
	expect_registered(t, registry_builder_add_arc_feature_transform(&builder, counted_transform_create(&third)))
	registry_builder_destroy(&builder)
	testing.expect_value(t, third, 1)
}

// A transform that counts its calls, and fails.
Forwarded :: struct {
	feature_transformer: Feature_Transformer,
	plans:               int,
	transforms:          int,
}

forwarded_vtable := Feature_Transformer_VTable {
	name = proc(self: ^Feature_Transformer) -> string {return "test:counted"},
	plan = proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner) {
		container_of(self, Forwarded, "feature_transformer").plans += 1
	},
	transform = proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
		container_of(self, Forwarded, "feature_transformer").transforms += 1
		return mln_style.error_failed("forwarded")
	},
}

@(test)
port__registry__a_static_feature_transform_forwards_and_registers_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	forwarded := Forwarded {
		feature_transformer = {vtable = &forwarded_vtable},
	}
	transform := &forwarded.feature_transformer
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_feature_transform(&builder, transform))
	expect_refused(
		t,
		registry_builder_add_feature_transform(&builder, transform),
		mln_style.Register_Error_Duplicate("test:counted"),
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	transforms := registry.feature_transforms[:]
	testing.expect_value(t, len(transforms), 1)
	feature_transformer_plan(transforms[0], nil, nil)
	err := feature_transformer_transform(transforms[0], nil, nil)
	testing.expect(t, err != nil && err.message == "forwarded")
	testing.expect_value(t, [2]int{forwarded.plans, forwarded.transforms}, [2]int{1, 1})
}

// A dynamic layer type of the frame named `name`, which `places` or not, whose
// handler counts its destroy in `drops`.
dynamic_type_of :: proc(t: ^testing.T, name: string, places: bool, drops: ^int) -> ^Dynamic_Layer_Type {
	Handler :: struct {
		using arc:             support.Arc,
		dynamic_layer_handler: Dynamic_Layer_Handler,
		drops:                 ^int, // Borrowed: valid for the test.
	}
	handler := support.arc_create(Handler{drops = drops}, proc(self: ^Handler) {self.drops^ += 1})
	handler.dynamic_layer_handler.owner = &handler.arc
	style_type, err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc{info = mln_style.Layer_Type_Info{name = name, source = .None, from_json = true}},
	)
	testing.expectf(t, err == nil, "a style type: %v", err)
	config := Dynamic_Layer_Config {
		style = style_type,
	}
	config.participates_in_placement = places
	return dynamic_layer_type_create(config, &handler.dynamic_layer_handler)
}

// The placing layer types, and they alone, make a participant; a refused type
// is released.
@(test)
port__registry__placing_layer_types_make_their_participants :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A layer type of the background's style half that places, and a participant,
	// without hooks.
	@(static) layer_type: Layer_Type(struct {}, mln_style.Background, No_Tiles, struct {})
	layer_type.style, layer_type.PLACES = &mln_style.background_style_layer_type, true
	@(static) placing: Placement_Type(int, struct {}, mln_style.Background, No_Tiles, struct {})
	placing.layer = &layer_type
	placing.default = proc(allocator: runtime.Allocator) -> int {return 7}
	drops := 0
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_dynamic_layer_type(&builder, dynamic_type_of(t, "test:a", true, &drops)))
	expect_registered(
		t,
		registry_builder_add_dynamic_layer_type(&builder, dynamic_type_of(t, "test:b", false, &drops)),
	)
	expect_registered(t, registry_builder_add_placing_layer_type(&builder, &placing))
	background := mln_style.Register_Error_Duplicate("background")
	expect_refused(t, registry_builder_add_placing_layer_type(&builder, &placing), background)
	testing.expect_value(t, drops, 0)
	expect_refused(
		t,
		registry_builder_add_dynamic_layer_type(&builder, dynamic_type_of(t, "test:b", true, &drops)),
		mln_style.Register_Error_Duplicate("test:b"),
	)
	testing.expect_value(t, drops, 1)
	for name in ([?]string{"test:a", "test:b", "background"}) {
		testing.expect(t, registry_builder_has_layer_type(&builder, name), name)
	}
	testing.expect(t, !registry_builder_has_layer_type(&builder, "test:c"))
	testing.expect(t, !registry_builder_has_source_type(&builder, "test:a"))
	testing.expect(t, !registry_builder_has_projection(&builder, "test:a"))
	testing.expect(t, !registry_builder_has_function(&builder, "test:a"))

	registry := registry_builder_build(builder)
	builder = {}
	statics, dynamics := 0, 0
	for &placing in mln_style.sorted_map_values(&registry.placing_types) {
		factory := placement_factory_clone(&placing)
		name, is_dynamic := factory.(string)
		if is_dynamic {
			dynamics += 1
			testing.expect_value(t, name, "test:a")
		} else {
			statics += 1
		}
		participant_ := placement_factory_create_placement(factory)
		if !is_dynamic {
			made, ok := erased_placement_as_any(participant_).(int)
			testing.expect(t, ok && made == 7)
		}
		erased_placement_destroy(participant_)
	}
	testing.expect_value(t, [2]int{statics, dynamics}, [2]int{1, 1})
	support.arc_release(registry)
	testing.expect_value(t, drops, 3)
}

// A plugin of a layer type that is registered already is refused, and
// destroyed.
@(test)
port__registry__a_layer_plugin_of_a_taken_name_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	Plugin :: struct {
		drops: ^int, // Borrowed: valid for the test.
	}
	Instance :: struct {}
	instance_type: mln_plugin.Layer_Instance_Type(Instance, Instance)
	table := mln_plugin.Layer_Plugin_Type(Plugin, Instance, Instance) {
		instance_type = &instance_type,
		desc = proc(plugin: ^Plugin) -> mln_plugin.Layer_Desc {return {name = "circle", input = .Frame}},
		destroy = proc(plugin: ^Plugin) {plugin.drops^ += 1},
	}
	drops := 0
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_layer_type(&builder, &test_circle_features_type))
	err := registry_builder_add_layer_plugin(&builder, Plugin{&drops}, &table)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.status, mln_plugin.Status.Already_Exists)
		testing.expect_value(t, err.message, "layer type 'circle' is already registered")
	}
	testing.expect_value(t, drops, 1)
}

@(test)
port__registry__a_source_type_registers_once_and_gives_its_attribution :: proc(t: ^testing.T) {
	testkit.begin(t)
	@(static) attributed: Source_Type_Type(mln_style.Image_Source_Type, int)
	attributed.attribution = proc(
		source: ^mln_style.Source_Data(mln_style.Image_Source_Type),
		allocator: runtime.Allocator,
	) -> (
		text: string,
		ok: bool,
	) {
		return strings.clone("whose", allocator), true
	}
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_source_type(&builder, &attributed))
	expect_refused(
		t,
		registry_builder_add_source_type(&builder, &attributed),
		mln_style.Register_Error_Duplicate("image"),
	)
	testing.expect(t, registry_builder_has_source_type(&builder, "image"))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	source := mln_style.image_source("s", {})
	defer mln_style.source_destroy(&source)
	attribution, ok := registry_source_attribution(registry, &source)
	defer delete(attribution)
	testing.expect(t, ok && attribution == "whose")
	empty := registry_builder_build(registry_builder_make())
	defer support.arc_release(empty)
	_, ok = registry_source_attribution(empty, &source)
	testing.expect(t, !ok)
}

@(test)
port__registry__a_member_registers_once_for_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse :: proc(
		value: ^mln_style.Convertible,
		functions: ^mln_style.Functions,
	) -> (
		parsed: f64,
		err: Maybe(mln_style.Convertible_Error),
	) {
		return
	}
	root := mln_style.member_root(f64, "test:member", parse)
	layer := mln_style.member_layer(f64, "test:member", parse)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_registered(t, registry_builder_add_member(&builder, &root))
	expect_registered(t, registry_builder_add_member(&builder, &layer))
	expect_refused(
		t,
		registry_builder_add_member(&builder, &root),
		mln_style.Register_Error_Duplicate("root member test:member"),
	)
	expect_refused(
		t,
		registry_builder_add_member(&builder, &layer),
		mln_style.Register_Error_Duplicate("layer member test:member"),
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	testing.expect(t, mln_style.style_registry_member(registry.style, .Root, "test:member") == &root.erased_member)
	testing.expect(t, mln_style.style_registry_member(registry.style, .Layer, "test:member") == &layer.erased_member)
}

@(test)
port__registry__debug_text_lists_the_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	registry_builder_enable_experimental_style(&builder)
	expect_registered(t, registry_builder_add_layer_type(&builder, &test_circle_features_type))
	expect_registered(t, registry_builder_add_arc_feature_transform(&builder, counted_transform_create(&drops)))
	expect_registered(t, register_builtin_projections(&builder))
	b := strings.builder_make(context.temp_allocator)
	registry_builder_debug_format(&b, &builder)
	testing.expect_value(
		t,
		strings.to_string(b),
		`RegistryBuilder { functions: [], experimental_style: true, layer_types: ["circle"], placing_types: [], source_types: [], members: [], feature_transforms: ["test:counted"], sprite_types: [], projections: ["identity", "mercator", "vertical-perspective"] }`,
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	testing.expect(t, registry.style.parser.experimental_style)
	strings.builder_reset(&b)
	registry_debug_format(&b, registry)
	testing.expect_value(
		t,
		strings.to_string(b),
		`Registry { style: StyleRegistry { layer_types: ["circle"], source_types: [], root_members: [], layer_members: [], projections: ["identity", "mercator", "vertical-perspective"], sprite_types: [], .. }, .. }`,
	)
	layer_type := registry_layer_type(registry, "circle")
	defer erased_layer_type_release(layer_type)
	testing.expect(t, layer_type != nil && registry_layer_type(registry, "line") == nil)
}

@(test)
port__registry__a_reader_finds_the_registry_and_its_parts :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := registry_builder_build(registry_builder_make())
	defer support.arc_release(registry)
	parts := registry_parts(registry)
	r := mln_wire.Reader {
		context_ = parts[:],
	}
	itself, _ := mln_wire.context_part(r.context_, Registry)
	testing.expect(t, itself == registry)
	style, _ := mln_wire.context_part(r.context_, mln_style.Style_Registry)
	testing.expect(t, style == registry.style)
	functions, _ := mln_wire.context_part(r.context_, mln_style.Functions)
	testing.expect(t, functions == registry_functions(registry))
}

@(test)
port__registry__a_dynamic_placement_factory_owns_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	factory := Placement_Factory(strings.clone("test:layer"))
	copy_ := placement_factory_clone(&factory)
	placement_factory_destroy(&factory)
	placement_factory_destroy(&factory)
	name, dynamic_ := copy_.(string)
	testing.expect(t, dynamic_)
	testing.expect_value(t, name, "test:layer")
	placement_factory_destroy(&copy_)
}

// A plugin that counts its destroys.
Counted_Plugin :: struct {
	destroyed: ^int,
}

@(rodata)
counted_member_type := mln_plugin.Style_Member_Type(Counted_Plugin) {
	name = "test:weight",
	place = proc(member: ^Counted_Plugin) -> mln_plugin.Member_Place {return {}},
	destroy = proc(member: ^Counted_Plugin) {member.destroyed^ += 1},
}

@(rodata)
counted_transform_type := mln_plugin.Feature_Transform_Type(Counted_Plugin) {
	name = "test:weigh",
	destroy = proc(transform: ^Counted_Plugin) {transform.destroyed^ += 1},
}

// A builder takes a member and a transform of a plugin directly, without a registrar: one of each name, and destroys those
// that it refuses at once and the others with itself.
@(test)
port__registry__a_builder_takes_plugin_members_and_transforms_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second: int
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	testing.expect(
		t,
		registry_builder_add_member_plugin(&builder, Counted_Plugin{&first}, &counted_member_type) == nil,
	)
	err := registry_builder_add_member_plugin(&builder, Counted_Plugin{&second}, &counted_member_type)
	testing.expect(t, err != nil && err.status == .Already_Exists)
	testing.expect_value(t, [2]int{first, second}, [2]int{0, 1})

	add_transform :: proc(builder: ^Registry_Builder, destroyed: ^int) -> mln_plugin.Error {
		return registry_builder_add_feature_transform_plugin(
			builder,
			Counted_Plugin{destroyed},
			&counted_transform_type,
		)
	}
	testing.expect(t, add_transform(&builder, &first) == nil)
	testing.expect(t, registry_builder_has_feature_transform(&builder, "test:weigh"))
	err = add_transform(&builder, &second)
	testing.expect(t, err != nil && err.status == .Already_Exists)
	testing.expect_value(t, [2]int{first, second}, [2]int{0, 2})

	registry_builder_destroy(&builder)
	testing.expect_value(t, [2]int{first, second}, [2]int{2, 2})
}
