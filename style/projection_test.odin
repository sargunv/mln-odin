#+test
#+private file
package mln_style

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The projection `json` converts to, or the conversion's error (in temp
// memory). Free the projection with `projection_destroy`.
convert :: proc(json_: string) -> (projection: Projection, err: Maybe(string)) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&value)
	ok: bool
	if projection, ok = convert_projection(&convertible, functions, &error); !ok {
		return projection, strings.clone(error.message, context.temp_allocator)
	}
	return projection, nil
}

// Free it with `projection_definition_destroy`.
definition :: proc(name: string) -> Projection_Definition {
	return projection_definition_make(name)
}

// Free it with `projection_definition_destroy`.
between :: proc(from: string, to: string, transition: f64) -> Projection_Definition {
	return projection_definition_between(from, to, transition)
}

@(test)
projection__tests__a_projection_evaluates_by_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	interpolated := `{"type": ["interpolate", ["linear"], ["zoom"], 10, "vertical-perspective", 12, "mercator"]}`
	Case :: struct {
		json:     string,
		zoom:     f64,
		expected: Projection_Definition,
	}
	cases := [?]Case {
		{"{}", 3.0, definition("mercator")},
		// A registered projection evaluates to its own name.
		{`{"type": "EPSG:3413"}`, 3.0, definition("EPSG:3413")},
		{`{"type": "org.maplibre.mlnrs.plugin.planar"}`, 3.0, definition("org.maplibre.mlnrs.plugin.planar")},
		{`{"type": "identity"}`, 3.0, definition("identity")},
		// The globe preset is vertical-perspective until zoom 11, mercator from
		// zoom 12, and blends in between.
		{`{"type": "globe"}`, 11.0, definition("vertical-perspective")},
		{`{"type": "globe"}`, 11.5, between("vertical-perspective", "mercator", 0.5)},
		{`{"type": "globe"}`, 12.0, definition("mercator")},
		{
			`{"type": ["vertical-perspective", "mercator", 0.25]}`,
			3.0,
			between("vertical-perspective", "mercator", 0.25),
		},
		{interpolated, 9.0, definition("vertical-perspective")},
		{interpolated, 11.0, between("vertical-perspective", "mercator", 0.5)},
		{interpolated, 13.0, definition("mercator")},
	}
	defer for &c in cases {
		projection_definition_destroy(&c.expected)
	}
	for &c in cases {
		projection, err := convert(c.json)
		if err != nil {
			testing.fail_now(t, err.?)
		}
		evaluated := projection_evaluate(&projection, c.zoom)
		testing.expectf(t, projection_definition_equal(&c.expected, &evaluated), "%s at %v", c.json, c.zoom)
		projection_definition_destroy(&evaluated)
		projection_destroy(&projection)
	}
}

// Stops part way to the globe blend by their shares of it: a reversed stop
// counts its complement, and the globe preset its share at the zoom.
@(test)
projection__tests__transitions_blend_by_their_share_of_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	stops :: proc(from: string, to: string) -> string {
		return strings.concatenate(
			{`{"type": ["interpolate", ["linear"], ["zoom"], 0, ["literal", `, from, `], 10, ["literal", `, to, `]]}`},
			context.temp_allocator,
		)
	}
	quarter := `["mercator", "vertical-perspective", 0.25]`
	reversed := `["vertical-perspective", "mercator", 0.25]`
	to_globe := `{"type": ["interpolate", ["linear"], ["zoom"], 0, "mercator", 20, "globe"]}`
	Case :: struct {
		json:  string,
		zoom:  f64,
		share: f64,
	}
	cases := [?]Case {
		{stops(quarter, quarter), 0.0, 0.25},
		{stops(quarter, quarter), 5.0, 0.25},
		{stops(reversed, quarter), 0.0, 0.75},
		{stops(reversed, quarter), 2.5, 0.625},
		{stops(reversed, quarter), 10.0, 0.25},
		{to_globe, 5.0, 0.25},
		{to_globe, 11.5, 0.575 * 0.5},
		{to_globe, 15.0, 0.0},
	}
	for c in cases {
		projection, err := convert(c.json)
		if err != nil {
			testing.fail_now(t, err.?)
		}
		evaluated := projection_evaluate(&projection, c.zoom)
		transition := projection_definition_transition_state(&evaluated)
		testkit.expect_abs_diff_eq(t, c.share, transition, epsilon = 1e-6)
		projection_definition_destroy(&evaluated)
		projection_destroy(&projection)
	}
}

// Only a projection that never shows a globe keeps the flat, unsubdivided
// geometry.
@(test)
projection__tests__only_a_flat_projection_skips_subdivision :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:     string,
		expected: Subdivision_Granularity_Setting,
	}
	cases := [?]Case {
		{"{}", SUBDIVISION_GRANULARITY_SETTING_NONE},
		{`{"type": "mercator"}`, SUBDIVISION_GRANULARITY_SETTING_NONE},
		{`{"type": "org.maplibre.mlnrs.plugin.planar"}`, SUBDIVISION_GRANULARITY_SETTING_NONE},
		{`{"type": "globe"}`, SUBDIVISION_GRANULARITY_SETTING_GLOBE},
		{`{"type": "vertical-perspective"}`, SUBDIVISION_GRANULARITY_SETTING_GLOBE},
		{`{"type": ["mercator", "vertical-perspective", 0]}`, SUBDIVISION_GRANULARITY_SETTING_GLOBE},
		{
			`{"type": ["interpolate", ["linear"], ["zoom"], 10, "vertical-perspective", 12, "mercator"]}`,
			SUBDIVISION_GRANULARITY_SETTING_GLOBE,
		},
	}
	for c in cases {
		projection, err := convert(c.json)
		if err != nil {
			testing.fail_now(t, err.?)
		}
		testing.expectf(t, c.expected == projection_subdivision_granularity(&projection), "%s", c.json)
		projection_destroy(&projection)
	}
}

@(test)
projection__tests__an_invalid_projection_is_refused_with_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:  string,
		error: string,
	}
	cases := [?]Case {
		{"3", "projection must be an object"},
		{`{"type": 3}`, "value must be a string or an array of [from, to, transition]"},
		// Bare names without a colon or dot (other than built-in `identity`)
		// are kept for built-in projections.
		{
			`{"type": "equal-earth"}`,
			"projection type must be mercator, vertical-perspective, globe, identity or a registered name with a colon or dot",
		},
		{
			`{"type": ["mercator", "EPSG:3413", 0.5]}`,
			`the registered projection "EPSG:3413" works only as a plain name, not in a transition`,
		},
		// An expression takes built-in projections only.
		{
			`{"type": ["step", ["zoom"], "EPSG:25832", 10, "vertical-perspective"]}`,
			`[2]: Could not parse projectionDefinition from value '"EPSG:25832"'`,
		},
	}
	for c in cases {
		projection, err := convert(c.json)
		projection_destroy(&projection)
		testing.expectf(t, err == Maybe(string)(c.error), "%s: %v", c.json, err)
	}
}

// A registered projection is stored as a constant definition, reads back as
// `type`, and gives way to another projection that replaces it.
@(test)
projection__tests__a_registered_projection_is_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection, err := convert(`{"type": "EPSG:3413"}`)
	if err != nil {
		testing.fail_now(t, err.?)
	}
	defer projection_destroy(&projection)
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "EPSG:3413")
	{
		expected := definition("EPSG:3413")
		defer projection_definition_destroy(&expected)
		kind := projection_kind(&projection)
		defer property_value_destroy(&kind)
		constant := property_value_as_constant(&kind)
		testing.expect(t, constant != nil && projection_definition_equal(&expected, constant))
	}
	{
		property := projection_property(&projection, "type")
		defer style_property_destroy(&property)
		testing.expect_value(t, property.kind, Kind.Constant)
		expected := Feature_Value("EPSG:3413")
		testing.expect(t, feature_value_equal(&expected, &property.value))
	}

	// An unknown bare name or oversized/NUL name is rejected, changing nothing.
	too_long := strings.concatenate(
		{"test:", strings.repeat("a", 123, context.temp_allocator)},
		context.temp_allocator,
	)
	for name in ([]string{"orthographic", "", "test:bad\x00name", too_long}) {
		kind: Maybe(Error_Kind)
		if error := projection_set_name(&projection, name); error != nil {
			kind = error.kind
		}
		testing.expectf(t, kind == Maybe(Error_Kind)(.Invalid_Argument), "%q", name)
	}
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "EPSG:3413")
	if error := projection_set_name(&projection, "identity"); error != nil {
		testing.fail_now(t, error.message)
	}
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "identity")
	if error := projection_set_name(&projection, "org.maplibre.mlnrs.plugin.planar"); error != nil {
		testing.fail_now(t, error.message)
	}
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "org.maplibre.mlnrs.plugin.planar")
	if error := projection_set_name(&projection, "globe"); error != nil {
		testing.fail_now(t, error.message)
	}
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "globe")

	projection_set_type(&projection, Property_Value(Projection_Definition)(definition("globe")))
	testing.expect_value(t, projection_plain_name(&projection) or_else "", "globe")
	{
		property := projection_property(&projection, "type")
		defer style_property_destroy(&property)
		expected := Feature_Value("globe")
		testing.expect(t, feature_value_equal(&expected, &property.value))
	}

	// Built-in `identity` and dot-namespaced registered projections convert from their name.
	identity, identity_err := convert(`{"type": "identity"}`)
	if identity_err != nil {
		testing.fail_now(t, identity_err.?)
	}
	defer projection_destroy(&identity)
	testing.expect_value(t, projection_plain_name(&identity) or_else "", "identity")
	planar, planar_err := convert(`{"type": "org.maplibre.mlnrs.plugin.planar"}`)
	if planar_err != nil {
		testing.fail_now(t, planar_err.?)
	}
	defer projection_destroy(&planar)
	testing.expect_value(t, projection_plain_name(&planar) or_else "", "org.maplibre.mlnrs.plugin.planar")
}

@(test)
projection__tests__set_property_takes_only_the_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection: Projection
	defer projection_destroy(&projection)
	globe: serde_json.Value = "globe"
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&globe)
	testing.expect(t, projection_set_property(&projection, "type", &convertible, functions) == nil)
	{
		expected := definition("globe")
		defer projection_definition_destroy(&expected)
		kind := projection_kind(&projection)
		defer property_value_destroy(&kind)
		constant := property_value_as_constant(&kind)
		testing.expect(t, constant != nil && projection_definition_equal(&expected, constant))
	}
	testing.expect(t, projection_set_property(&projection, "bogus", &convertible, functions) != nil)
}

// A sphere blends with Mercator and nothing else, and a planar projection keeps
// its mapping, shared by its clones.
@(test)
port__projection__a_map_projection_shares_its_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	web_mercator := map_projection_mercator()
	sphere := map_projection_vertical_perspective()
	identity := map_projection_identity()
	defer map_projection_destroy(&identity)
	other_identity := map_projection_identity()
	defer map_projection_destroy(&other_identity)

	testing.expect_value(t, map_projection_name(&web_mercator), "mercator")
	testing.expect_value(t, map_projection_name(&sphere), "vertical-perspective")
	testing.expect_value(t, map_projection_name(&identity), "identity")
	testing.expect(t, map_projection_is_spherical(&sphere) && !map_projection_is_spherical(&web_mercator))
	testing.expect(t, world_mapping_equal(map_projection_world(&sphere), mercator))

	copy := map_projection_clone(&identity)
	defer map_projection_destroy(&copy)
	testing.expect(t, map_projection_equal(&identity, &copy))
	testing.expect(t, !map_projection_equal(&identity, &other_identity))
	world := map_projection_world(&identity)
	planar := map_projection_planar(world_mapping_clone(&world))
	defer map_projection_destroy(&planar)
	testing.expect(t, map_projection_equal(&identity, &planar))

	testing.expect(t, map_projection_can_blend_with(&web_mercator, &sphere))
	testing.expect(t, map_projection_can_blend_with(&sphere, &web_mercator))
	testing.expect(t, map_projection_can_blend_with(&identity, &copy))
	testing.expect(t, !map_projection_can_blend_with(&identity, &other_identity))
	testing.expect(t, !map_projection_can_blend_with(&identity, &sphere))
	testing.expect(t, !map_projection_can_blend_with(&web_mercator, &identity))
}

// An `f32` as the golden writes it. Returns temp memory.
number_text :: proc(n: f32) -> serde_json.Value {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f32(&b, n)
	return strings.to_string(b)
}

// The numbers as the golden writes them. Returns temp memory.
number_texts :: proc(numbers: ..f32) -> serde_json.Value {
	texts := make(serde_json.Array, context.temp_allocator)
	for n in numbers {
		append(&texts, number_text(n))
	}
	return texts
}

// The golden's object of a projection. Returns temp memory.
projection_json :: proc(projection: ^Projection) -> serde_json.Value {
	name: serde_json.Value
	if plain, ok := projection_plain_name(projection); ok {
		name = plain
	}
	evaluated := make(serde_json.Array, context.temp_allocator)
	for zoom in ([?]f64{0, 4, 6, 11, 11.25, 12, 20}) {
		definition := projection_evaluate(projection, zoom)
		defer projection_definition_destroy(&definition)
		serialized := projection_definition_serialize(&definition, context.temp_allocator)
		append(&evaluated, value_to_json(&serialized, context.temp_allocator))
	}
	flat := projection_subdivision_granularity(projection) == SUBDIVISION_GRANULARITY_SETTING_NONE
	return serde_json.json_object(
		{"name", name},
		{"flat", flat},
		{"evaluated", evaluated},
		allocator = context.temp_allocator,
	)
}

// The golden's object of a light. Returns temp memory.
light_json :: proc(light: ^Light) -> serde_json.Value {
	temp := context.temp_allocator
	transitioning := light_properties_untransitioned(&light.properties)
	defer light_properties_destroy(&transitioning)
	parameters := property_evaluation_parameters_make(5)
	defer property_evaluation_parameters_destroy(&parameters)
	p := light_properties_evaluate(&transitioning, &parameters)
	defer light_properties_destroy(&p)
	anchor := evaluated_uniform(&p.anchor)
	position := position_spherical(evaluated_uniform(&p.position))
	color, ambient_color := evaluated_uniform(&p.color), evaluated_uniform(&p.ambient_color)
	ambient: serde_json.Value
	if c, intensity, ok := light_properties_ambient(&p); ok {
		ambient = serde_json.json_array(number_texts(c.r, c.g, c.b, c.a), number_text(intensity), allocator = temp)
	}
	return serde_json.json_object(
		{"anchor", style_enum_name(anchor)},
		{"position", number_texts(position.x, position.y, position.z)},
		{
			"colors",
			serde_json.json_array(
				number_texts(color.r, color.g, color.b, color.a),
				number_texts(ambient_color.r, ambient_color.g, ambient_color.b, ambient_color.a),
				allocator = temp,
			),
		},
		{
			"numbers",
			number_texts(
				evaluated_uniform(&p.intensity),
				evaluated_uniform(&p.shadow_intensity),
				evaluated_uniform(&p.ambient_intensity),
			),
		},
		{"ambient", ambient},
		allocator = temp,
	)
}

// The golden's object of a sky. Returns temp memory.
sky_json :: proc(sky: ^Sky) -> serde_json.Value {
	temp := context.temp_allocator
	transitioning := sky_properties_untransitioned(&sky.properties)
	defer sky_properties_destroy(&transitioning)
	parameters := property_evaluation_parameters_make(5)
	defer property_evaluation_parameters_destroy(&parameters)
	p := sky_properties_evaluate(&transitioning, &parameters)
	defer sky_properties_destroy(&p)
	colors := make(serde_json.Array, temp)
	for evaluated in ([]^Evaluated(Color){&p.sky_color, &p.horizon_color, &p.fog_color}) {
		c := evaluated_uniform(evaluated)
		append(&colors, number_texts(c.r, c.g, c.b, c.a))
	}
	return serde_json.json_object(
		{"colors", colors},
		{
			"numbers",
			number_texts(
				evaluated_uniform(&p.fog_ground_blend),
				evaluated_uniform(&p.horizon_fog_blend),
				evaluated_uniform(&p.sky_horizon_blend),
				evaluated_uniform(&p.atmosphere_blend),
			),
		},
		allocator = temp,
	)
}

// What a style's roots convert and evaluate to, against the golden (see its
// README).
@(test)
port__projection__style_roots_convert_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-root-04/roots.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		rows += 1
		given := serde_json.value_index(row, "given")
		convertible := convertible_from_t(&given)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		json: serde_json.Value
		ok: bool
		switch root, _ := serde_json.value_index(row, "root").(string); root {
		case "projection":
			projection: Projection
			if projection, ok = convert_projection(&convertible, functions, &error); ok {
				json = projection_json(&projection)
			}
			projection_destroy(&projection)
		case "light":
			light: Light
			if light, ok = convert_light(&convertible, functions, &error); ok {
				json = light_json(&light)
			}
			light_properties_destroy(&light.properties)
		case "sky":
			sky: Sky
			if sky, ok = convert_sky(&convertible, functions, &error); ok {
				json = sky_json(&sky)
			}
			sky_properties_destroy(&sky.properties)
		case "terrain":
			terrain: Terrain
			if terrain, ok = convert_terrain(&convertible, &error); ok {
				json = serde_json.json_array(
					strings.clone(terrain.source, context.temp_allocator),
					number_text(terrain.exaggeration),
					allocator = context.temp_allocator,
				)
			}
			terrain_destroy(&terrain)
		}
		converted := serde_json.value_index(row, "converted")
		if message, failed := serde_json.value_index(converted, "error").(string); failed {
			testing.expectf(t, !ok && error.message == message, "%s: %q", line, error.message)
			continue
		}
		got := serde_json.to_string(json, context.temp_allocator)
		expected := serde_json.to_string(serde_json.value_index(converted, "value"), context.temp_allocator)
		testing.expectf(t, ok && got == expected, "%s: %s (%q)", line, got, error.message)
	}
	testing.expect_value(t, rows, 55)
}

// The parts of the roots' derives and lookups that no JSON shows: a
// projection's global state, and a terrain's equality.
@(test)
port__projection__global_state_and_equality :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection, err := convert(`{"type": ["case", ["==", ["global-state", "a"], 1], "globe", "mercator"]}`)
	if err != nil {
		testing.fail_now(t, err.?)
	}
	defer projection_destroy(&projection)
	testing.expect(t, projection_reads_global_state(&projection, nil))
	testing.expect(t, projection_reads_global_state(&projection, "a"))
	testing.expect(t, !projection_reads_global_state(&projection, "b"))
	plain: Projection
	defer projection_destroy(&plain)
	testing.expect(t, !projection_reads_global_state(&plain, nil))
	testing.expect(t, !projection_equal(&plain, &projection))

	state := sorted_map_make(string, Feature_Value, value_object_destroy_key, value_object_destroy_value)
	sorted_map_insert(&state, strings.clone("a"), Feature_Value(u64(1)))
	shared := support.arc_create(Shared_Global_State_Map{global_state_map = state}, shared_global_state_map_destroy)
	defer support.arc_release(shared)
	projection_capture_global_state(&projection, shared)
	evaluated := projection_evaluate(&projection, 0)
	defer projection_definition_destroy(&evaluated)
	testing.expect_value(t, projection_name_as_str(&evaluated.from), "vertical-perspective")

	a, b, c := terrain_make("a"), terrain_make("b"), terrain_make("a")
	defer terrain_destroy(&a)
	defer terrain_destroy(&b)
	defer terrain_destroy(&c)
	testing.expect(t, terrain_equal(&a, &c) && !terrain_equal(&a, &b))
	c.exaggeration = 2
	testing.expect(t, !terrain_equal(&a, &c))
}

// The debug text of a `Map_Projection` and of its `World_Mapping`.
@(test)
port__projection__a_map_projection_prints_as_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	IDENTITY :: `WorldMapping(Crs(CrsMapping { crs: Crs { name: "identity", tile_matrix_set: TileMatrixSet { origin: CrsPoint { x: -90.0, y: 90.0 }, extent_at_zoom0: 180.0 }, valid_bounds: CrsBounds { min: CrsPoint { x: -90.0, y: -90.0 }, max: CrsPoint { x: 90.0, y: 90.0 } }, latitude_range: [-90.0, 90.0], meters_per_unit: 1.0, wraps: false, distance_metric: Planar, .. }, valid_world_box: WorldBox { min: Point { x: 0.0, y: 0.0 }, max: Point { x: 1.0, y: 1.0 } } }))`
	mercator := map_projection_mercator()
	sphere := map_projection_vertical_perspective()
	identity := map_projection_identity()
	defer map_projection_destroy(&identity)
	Case :: struct {
		projection:  ^Map_Projection,
		text, world: string,
	}
	cases := [?]Case {
		{
			&mercator,
			`MapProjection { name: "mercator", surface: Planar(WorldMapping(Mercator)) }`,
			"WorldMapping(Mercator)",
		},
		{&sphere, `MapProjection { name: "vertical-perspective", surface: Spherical }`, "WorldMapping(Mercator)"},
		{&identity, `MapProjection { name: "identity", surface: Planar(` + IDENTITY + `) }`, IDENTITY},
	}
	b := strings.builder_make(context.temp_allocator)
	for c in cases {
		strings.builder_reset(&b)
		map_projection_debug_format(&b, c.projection)
		testing.expect_value(t, strings.to_string(b), c.text)
		strings.builder_reset(&b)
		world := map_projection_world(c.projection) // Borrowed.
		world_mapping_debug_format(&b, &world)
		testing.expect_value(t, strings.to_string(b), c.world)
	}
}
