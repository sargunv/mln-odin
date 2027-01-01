#+test
#+private file
package mln_style

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// An empty style. Free it with `style_destroy`.
stub_style :: proc() -> Style {
	return style_make(style_registry_with_builtins())
}

// Makes `e`, which must succeed. Takes ownership of `e`.
edit :: proc(t: ^testing.T, style: ^Style, e: Edit, loc := #caller_location) {
	err := style_apply(style, e)
	testing.expectf(t, err == nil, "the edit failed: %s", error_text(err), loc = loc)
}

// Sets the global state value `name`. Takes ownership of `value`.
set_state :: proc(t: ^testing.T, style: ^Style, name: string, value: Feature_Value, loc := #caller_location) {
	edit(t, style, Edit_Set_Global_State{name = strings.clone(name), value = value}, loc)
}

// Sets the property `name` of the layer `layer` to `value`. Takes ownership
// of `value`.
tests_set_layer_property :: proc(style: ^Style, layer: string, name: string, value: serde_json.Value) -> Error {
	return style_apply(
		style,
		Edit_Set_Layer_Property{layer = strings.clone(layer), name = strings.clone(name), value = value},
	)
}

// `err`'s `Display` text, or "" for nil. Temp memory.
error_text :: proc(err: Error) -> string {
	if err == nil {
		return ""
	}
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

// A document's root members set the style's name, camera and transition;
// each document replaces the last whole, and a member of the wrong type
// takes its default.
@(test)
style__tests__root_members_set_the_name_camera_and_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, "{}")
	defaults := style.default_camera
	testing.expect_value(
		t,
		defaults,
		Style_Camera{center = Lat_Lng{}, center_altitude = 0.0, zoom = 0.0, bearing = 0.0, pitch = 0.0, roll = 0.0},
	)
	{
		transition := style.transition
		testing.expect_value(t, transition.duration, Maybe(time.Duration)(300 * time.Millisecond))
		testing.expect_value(t, transition.delay, Maybe(time.Duration)(nil))
	}

	center, center_err := lat_lng_make(20.0, 10.0)
	testing.expect(t, center_err == nil)
	with_center := defaults
	with_center.center = center
	with_altitude := defaults
	with_altitude.center_altitude = 999.0
	with_bearing := defaults
	with_bearing.bearing = 24.0
	with_zoom := defaults
	with_zoom.zoom = 13.3
	with_pitch := defaults
	with_pitch.pitch = 60.0
	with_roll := defaults
	with_roll.roll = 99.0
	Case :: struct {
		json:     string,
		expected: Style_Camera,
	}
	cases := [?]Case {
		{`{"center": [10, 20]}`, with_center},
		{`{"centerAltitude": 999}`, with_altitude},
		{`{"bearing": 24}`, with_bearing},
		{`{"zoom": 13.3}`, with_zoom},
		{`{"pitch": 60}`, with_pitch},
		{`{"roll": 99}`, with_roll},
		{`{"name": 23, "center": {}, "bearing": "north", "zoom": null, "pitch": "wide"}`, defaults},
	}
	for c in cases {
		style_load_json(&style, `{"name": "Test"}`)
		testing.expect_value(t, style_name(&style), "Test")
		style_load_json(&style, c.json)
		testing.expectf(t, style_name(&style) == "", "%s", c.json)
		testing.expectf(
			t,
			style.default_camera == c.expected,
			"%s: %v != %v",
			c.json,
			style.default_camera,
			c.expected,
		)
	}

	style_load_json(&style, `{"transition": { "duration": 500, "delay": 50 }}`)
	transition := style.transition
	testing.expect_value(t, transition.duration, Maybe(time.Duration)(500 * time.Millisecond))
	testing.expect_value(t, transition.delay, Maybe(time.Duration)(50 * time.Millisecond))
}

// Whether the style's projection type is the constant definition `name`.
projection_is :: proc(style: ^Style, name: string) -> bool {
	kind := projection_kind(style.projection)
	defer property_value_destroy(&kind)
	expected := projection_definition_make(name)
	defer projection_definition_destroy(&expected)
	constant := property_value_as_constant(&kind)
	return constant != nil && projection_definition_equal(&expected, constant)
}

// Whether the style's projection type is undefined.
projection_is_undefined :: proc(style: ^Style) -> bool {
	kind := projection_kind(style.projection)
	defer property_value_destroy(&kind)
	return property_value_is_undefined(&kind)
}

@(test)
style__tests__the_projection_loads_and_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)

	style_load_json(&style, `{"projection": {"type": "globe"}}`)
	testing.expect(t, projection_is(&style, "globe"))

	style_load_json(&style, `{}`)
	testing.expect(t, projection_is_undefined(&style))

	projection := Projection{}
	projection_set_type(
		&projection,
		Property_Value(Projection_Definition)(projection_definition_make("vertical-perspective")),
	)
	edit(t, &style, Edit(projection))
	testing.expect(t, projection_is(&style, "vertical-perspective"))

	style_load_json(&style, `{"projection": {"type": "EPSG:3413"}}`)
	testing.expect_value(t, projection_plain_name(style.projection) or_else "", "EPSG:3413")
	testing.expect(t, projection_is(&style, "EPSG:3413"))

	// A name that is neither built in nor a registered projection's keeps the
	// default, with a warning.
	style_load_json(&style, `{"projection": {"type": "orthographic"}}`)
	testing.expect(t, projection_is_undefined(&style))
	_, named := projection_plain_name(style.projection)
	testing.expect(t, !named)
}

// A 16 by 16 image `id` of pixel ratio 2: a strong reference. Release it with
// `support.arc_release`.
make_image :: proc(id: string) -> ^Style_Image {
	image, err := style_image_make(
		strings.clone(id),
		bitmap_image_make(Premultiplied, {16, 16}),
		2.0,
		false,
		make(Image_Stretches),
		make(Image_Stretches),
		nil,
		nil,
		nil,
	)
	if err != nil {
		panic("the image must be valid")
	}
	return support.arc_create(image, style_image_destroy)
}

// Images come and go by ID; removing one the style lacks changes nothing.
@(test)
style__tests__images_are_added_and_removed_by_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	for id in ([]string{"one", "two", "three"}) {
		edit(t, &style, Edit(make_image(id)))
	}
	{
		before := style_clone(&style)
		defer style_destroy(&before)
		edit(t, &style, Edit_Remove_Image(strings.clone("one")))
		testing.expect(t, slice.equal(parts_that_differ(&before, &style), []string{"images"}))
	}
	edit(t, &style, Edit_Remove_Image(strings.clone("two")))
	before := style_clone(&style)
	defer style_destroy(&before)
	edit(t, &style, Edit_Remove_Image(strings.clone("two")))
	testing.expect(t, style_is_same_version(&before, &style))
	testing.expect(t, style_image(&style, "three") != nil)
	testing.expect(t, style_image(&style, "one") == nil && style_image(&style, "two") == nil)
	testing.expect_value(t, len(style.images.image_list), 1)
}

// "is-supported-script" of a literal folds, so a layout property that
// branches on it is a constant the layer takes.
@(test)
style__tests__is_supported_script_of_a_literal_folds_in_a_layout_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(
		&style,
		`{"version":8,"sources":{"s":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
        "layers":[{"id":"symbol","type":"symbol","source":"s",
        "layout":{"text-field":["case",["is-supported-script","မြန်မာ"],"local","fallback"]}}]}`,
	)
	testing.expect(t, style_layer(&style, "symbol") != nil)
}

@(test)
style__tests__transition_edits_change_the_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[]}`)
	transition := Property_Transition {
		duration = 123 * time.Millisecond,
		delay    = 45 * time.Millisecond,
	}
	host := HOST_TRANSITION_SETTINGS_DEFAULT
	host.placement_transitions = false

	{
		before := style_clone(&style)
		defer style_destroy(&before)
		edit(t, &style, Edit(transition))
		testing.expect_value(t, style.transition, transition)
		testing.expect(t, slice.equal(parts_that_differ(&before, &style), []string{"transition"}))
	}

	{
		before := style_clone(&style)
		defer style_destroy(&before)
		edit(t, &style, Edit(host))
		testing.expect_value(t, style.host_transition_settings, host)
		testing.expect_value(t, style.transition, transition)
		testing.expect(t, slice.equal(parts_that_differ(&before, &style), []string{"transition"}))
	}

	before := style_clone(&style)
	defer style_destroy(&before)
	edit(t, &style, Edit(host))
	testing.expect(t, style_is_same_version(&before, &style))
}

@(test)
style__tests__a_layer_edit_that_changes_nothing_keeps_the_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"}]}`)

	before := support.arc_clone(style.layers)
	defer support.arc_release(before)
	bg := style_layer(&style, "bg")
	if !testing.expect(t, bg != nil) {
		return
	}
	same := layer_clone(bg)
	edit(t, &style, Edit(same))
	testing.expect(t, before == style.layers)

	err := tests_set_layer_property(&style, "bg", "background-color", serde_json.value_from_str("white"))
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect(t, before != style.layers)

	err = tests_set_layer_property(&style, "absent", "background-color", serde_json.value_from_str("white"))
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Not_Found)
	}
}

// The ids of `layers`, bottom first. Temp memory.
ids :: proc(layers: ^Layer_List) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	it := layer_list_iter(layers)
	for layer in layer_list_iter_next(&it) {
		append(&out, strings.clone(layer_id(layer), context.temp_allocator))
	}
	return out[:]
}

@(test)
style__tests__layer_changes_leave_earlier_versions_unchanged :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(
		&style,
		`{"version":8,"sources":{},"layers":[{"id":"a","type":"background"},{"id":"b","type":"background"}]}`,
	)
	loaded := style_clone(&style)
	defer style_destroy(&loaded)
	testing.expect(t, slice.equal(ids(loaded.layers), []string{"a", "b"}))

	edit(t, &style, Edit_Add_Layer{layer = new_layer("line", "c", "source"), before = strings.clone("b")})
	err := style_apply(&style, Edit_Add_Layer{layer = new_layer("line", "a", "source"), before = strings.clone("b")})
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Already_Exists)
		testing.expect_value(t, err.message, "Layer a already exists")
	}
	added := style_clone(&style)
	defer style_destroy(&added)
	testing.expect(t, slice.equal(ids(added.layers), []string{"a", "c", "b"}))
	testing.expect(t, slice.equal(parts_that_differ(&loaded, &added), []string{"layers"}))

	edit(t, &style, Edit_Remove_Layer(strings.clone("a")))
	testing.expect(t, slice.equal(ids(style.layers), []string{"c", "b"}))
	testing.expect(t, slice.equal(ids(loaded.layers), []string{"a", "b"}))
	testing.expect(t, slice.equal(ids(added.layers), []string{"a", "c", "b"}))
	err = style_apply(&style, Edit_Remove_Layer(strings.clone("a")))
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Not_Found)
	}
}

// The value `key` holds, which must be present.
state_at :: proc(state: ^Shared_Global_State_Map, key: string) -> ^Feature_Value {
	value, ok := sorted_map_get(&state.global_state_map, key)
	if !ok {
		fmt.panicf("no global state value %s", key)
	}
	return value
}

// Whether `value` equals `expected`. Takes ownership of `expected`.
value_is :: proc(value: ^Feature_Value, expected: Feature_Value) -> bool {
	expected := expected
	defer feature_value_destroy(&expected)
	return feature_value_equal(value, &expected)
}

@(test)
style__tests__global_state_starts_at_the_defaults_and_null_resets_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)

	// Defaults from the root "state" property are used as the initial global state.
	style_load_json(
		&style,
		`{
        "version": 8,
        "state": {
            "showLabels": {"default": true},
            "categories": {"default": ["restaurant", "hotel"]},
            "noDefault": {}
        },
        "sources": {},
        "layers": []
    }`,
	)

	{
		state := style.global_state
		testing.expect_value(t, sorted_map_len(&state.global_state_map), 2)
		testing.expect(t, value_is(state_at(state, "showLabels"), Feature_Value(true)))
		categories := make([dynamic]Feature_Value)
		append(&categories, Feature_Value(strings.clone("restaurant")), Feature_Value(strings.clone("hotel")))
		testing.expect(t, value_is(state_at(state, "categories"), Feature_Value(categories)))
		testing.expect(t, !sorted_map_contains_key(&state.global_state_map, "noDefault"))
	}

	// Setting a property updates the state.
	set_state(t, &style, "showLabels", Feature_Value(false))
	testing.expect(t, value_is(state_at(style.global_state, "showLabels"), Feature_Value(false)))

	// Properties that are not defined in the style can also be set.
	set_state(t, &style, "custom", Feature_Value(f64(42.0)))
	testing.expect(t, value_is(state_at(style.global_state, "custom"), Feature_Value(f64(42.0))))

	// A null value resets the property to its default.
	set_state(t, &style, "showLabels", Feature_Value_Null{})
	testing.expect(t, value_is(state_at(style.global_state, "showLabels"), Feature_Value(true)))

	// A null value on a property without default resets to null.
	set_state(t, &style, "custom", Feature_Value_Null{})
	testing.expect(t, value_is(state_at(style.global_state, "custom"), Feature_Value_Null{}))

	// Loading a new style resets the global state.
	style_load_json(&style, `{"version": 8, "sources": {}, "layers": []}`)
	testing.expect(t, sorted_map_is_empty(&style.global_state.global_state_map))

	// Setting an absent property to null creates a null-valued entry, though
	// both evaluate to null in expressions.
	before_null := support.arc_clone(style.global_state)
	defer support.arc_release(before_null)
	set_state(t, &style, "neverSet", Feature_Value_Null{})
	testing.expect(t, before_null != style.global_state)
	{
		state := style.global_state
		testing.expect_value(t, sorted_map_len(&state.global_state_map), 1)
		testing.expect(t, value_is(state_at(state, "neverSet"), Feature_Value_Null{}))
	}

	// Repeating the same null assignment remains a no-op.
	after_null := support.arc_clone(style.global_state)
	defer support.arc_release(after_null)
	set_state(t, &style, "neverSet", Feature_Value_Null{})
	testing.expect(t, after_null == style.global_state)
}

// Setting a number equal to the one the state holds, of another arithmetic
// type, changes nothing.
@(test)
style__tests__an_equal_number_is_no_global_state_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, `{"version": 8, "state": {"minSpeed": {"default": 50}}, "sources": {}, "layers": []}`)
	before := support.arc_clone(style.global_state)
	defer support.arc_release(before)
	set_state(t, &style, "minSpeed", Feature_Value(f64(50.0)))
	testing.expect(t, before == style.global_state)
	set_state(t, &style, "minSpeed", Feature_Value(f64(51.0)))
	testing.expect(t, before != style.global_state)
}

// The visibility of the layer `id`, or nil when the style lacks it.
visibility_of :: proc(style: ^Style, id: string) -> Maybe(Visibility_Type) {
	layer := style_layer(style, id)
	if layer == nil {
		return nil
	}
	return layer_visibility(layer)
}

@(test)
style__tests__a_visibility_expression_follows_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger

	style := stub_style()
	defer style_destroy(&style)

	style_load_json(
		&style,
		`{
        "version": 8,
        "state": {"showBackground": {"default": true}},
        "sources": {},
        "layers": [{
            "id": "background",
            "type": "background",
            "layout": {
                "visibility": ["case", ["to-boolean", ["global-state", "showBackground"]], "visible", "none"]
            }
        }]
    }`,
	)

	testing.expect(t, style_layer(&style, "background") != nil)
	// Parsing the layer happens before it has access to the style's global
	// state, but a valid expression must not emit a spurious warning.
	testing.expectf(t, log_capture_is_empty(&log), "%v", log_capture_messages(&log, context.temp_allocator))
	// The default from the root "state" property applies.
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.Visible))

	set_state(t, &style, "showBackground", Feature_Value(false))
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.None))

	set_state(t, &style, "showBackground", Feature_Value_Null{})
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.Visible))

	// Setting a constant visibility replaces the expression: further state
	// changes no longer apply.
	edit(t, &style, Edit_Set_Layer_Visibility{layer = strings.clone("background"), visibility = .None})
	set_state(t, &style, "showBackground", Feature_Value(true))
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.None))
}

@(test)
style__tests__a_visibility_expression_set_later_reads_the_current_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger

	style := stub_style()
	defer style_destroy(&style)

	style_load_json(
		&style,
		`{
        "version": 8,
        "state": {"showBackground": {"default": false}},
        "sources": {},
        "layers": [{"id": "background", "type": "background"}]
    }`,
	)

	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.Visible))

	// A visibility expression set after the style has loaded must be
	// evaluated against the current global state right away.
	{
		json := parse_json(`["case", ["to-boolean", ["global-state", "showBackground"]], "visible", "none"]`)
		err := tests_set_layer_property(&style, "background", "visibility", json)
		testing.expectf(t, err == nil, "%s", error_text(err))
		testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.None))
	}

	// Runtime global state (not only style defaults) applies as well.
	set_state(t, &style, "showBackground", Feature_Value(true))
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.Visible))

	json := parse_json(`["case", ["to-boolean", ["global-state", "showBackground"]], "none", "visible"]`)
	err := tests_set_layer_property(&style, "background", "visibility", json)
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.None))
	testing.expectf(t, log_capture_is_empty(&log), "%v", log_capture_messages(&log, context.temp_allocator))
}

@(test)
style__tests__an_added_layer_reads_the_current_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, `{"version": 8, "sources": {}, "layers": []}`)
	set_state(t, &style, "showLayer", Feature_Value(false))

	layer := new_layer("line", "line", "source")
	json := parse_json(`["case", ["to-boolean", ["global-state", "showLayer"]], "visible", "none"]`)
	defer serde_json.value_destroy(&json)
	value := convertible_from_t(&json)
	testing.expect(t, layer_set_property(&layer, "visibility", &value, nil) == nil)
	testing.expect_value(t, layer_visibility(&layer), Visibility_Type.Visible)

	edit(t, &style, Edit_Add_Layer{layer = layer, before = nil})
	testing.expect_value(t, visibility_of(&style, "line"), Maybe(Visibility_Type)(.None))
}

@(test)
style__tests__a_visibility_expression_reads_only_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)

	style_load_json(
		&style,
		`{
        "version": 8,
        "sources": {},
        "layers": [{"id": "background", "type": "background"}]
    }`,
	)

	// Visibility expressions may only depend on the global state.
	json := parse_json(`["case", [">", ["zoom"], 10], "visible", "none"]`)
	err := tests_set_layer_property(&style, "background", "visibility", json)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Invalid_Argument)
	}
	testing.expect_value(t, visibility_of(&style, "background"), Maybe(Visibility_Type)(.Visible))
}

@(test)
style__tests__the_sky_loads_and_is_replaced_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)

	testing.expect(t, style.sky == nil)

	style_load_json(&style, `{"sky":{}}`)
	if sky := style.sky; testing.expect(t, sky != nil, "sky") {
		testing.expect(t, property_value_is_undefined(&sky.properties.sky_color.value))
	}

	style_load_json(&style, `{"sky":{"sky-color":"blue","atmosphere-blend":0.4}}`)
	if sky := style.sky; testing.expect(t, sky != nil, "sky") {
		sky_color := property_value_as_constant(&sky.properties.sky_color.value)
		testing.expect(t, sky_color != nil && sky_color^ == COLOR_BLUE)
		atmosphere_blend := property_value_as_constant(&sky.properties.atmosphere_blend.value)
		if testing.expect(t, atmosphere_blend != nil) {
			testkit.expect_ulps_eq(t, f32(0.4), atmosphere_blend^)
		}
	}

	replacement := Sky{}
	{
		red := serde_json.value_from_str("red")
		defer serde_json.value_destroy(&red)
		value := convertible_from_t(&red)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		testing.expect(t, sky_set_property(&replacement, "fog-color", &value, functions) == nil)
	}
	edit(t, &style, Edit_Set_Sky{sky = replacement})
	if sky := style.sky; testing.expect(t, sky != nil, "sky") {
		testing.expect(t, property_value_is_undefined(&sky.properties.sky_color.value))
		testing.expect(t, property_value_is_undefined(&sky.properties.atmosphere_blend.value))
		fog_color := property_value_as_constant(&sky.properties.fog_color.value)
		testing.expect(t, fog_color != nil && fog_color^ == COLOR_RED)
	}

	edit(t, &style, Edit_Set_Sky{sky = nil})
	testing.expect(t, style.sky == nil)

	style_load_json(&style, `{"sky":{"sky-color":"white"}}`)
	testing.expect(t, style.sky != nil)
	style_load_json(&style, `{}`)
	testing.expect(t, style.sky == nil)

	style_load_json(&style, `{"sky":[]}`)
	testing.expect(t, style.sky == nil)
}

TERRAIN_STYLE :: `{"version":8,"sources":{
    "dem":{"type":"raster-dem","tiles":["https://example.com/{z}/{x}/{y}.png"]},
    "points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`

// `TERRAIN_STYLE` with the root `terrain` set to the JSON `terrain`. Temp
// memory.
terrain_style :: proc(terrain: string) -> string {
	replacement := strings.concatenate({`"layers":[],"terrain":`, terrain}, context.temp_allocator)
	out, _ := strings.replace_all(TERRAIN_STYLE, `"layers":[]`, replacement, context.temp_allocator)
	return out
}

// A terrain's source and exaggeration.
Terrain_Of :: struct {
	source:       string,
	exaggeration: f32,
}

// The style's terrain's source and exaggeration, or nil without a terrain.
// Borrowed: valid while the style lives unchanged.
terrain_of :: proc(style: ^Style) -> Maybe(Terrain_Of) {
	terrain := style.terrain
	if terrain == nil {
		return nil
	}
	return Terrain_Of{terrain.source, terrain.exaggeration}
}

// A terrain of the source `source` and `exaggeration`.
terrain_with :: proc(source: string, exaggeration: f32) -> Terrain {
	terrain := terrain_make(source)
	terrain.exaggeration = exaggeration
	return terrain
}

@(test)
style__tests__the_terrain_is_parsed_set_replaced_and_cleared :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, TERRAIN_STYLE)
	testing.expect(t, style.terrain == nil)

	style_load_json(&style, terrain_style(`{"source":"dem","exaggeration":3}`))
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"dem", 3.0}))
	style_load_json(&style, terrain_style(`{"source":"dem"}`))
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"dem", 1.0}))
	style_load_json(&style, TERRAIN_STYLE)

	edit(t, &style, Edit_Set_Terrain{terrain = terrain_make("dem")})
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"dem", 1.0}))
	edit(t, &style, Edit_Set_Terrain{terrain = terrain_with("dem", 0.0)})
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"dem", 0.0}))
	edit(t, &style, Edit_Set_Terrain{terrain = nil})
	testing.expect(t, style.terrain == nil)
}

@(test)
style__tests__an_edit_that_sets_the_terrain_it_has_changes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, TERRAIN_STYLE)
	edit(t, &style, Edit_Set_Terrain{terrain = terrain_make("dem")})

	{
		before := style_clone(&style)
		defer style_destroy(&before)
		edit(t, &style, Edit_Set_Terrain{terrain = terrain_make("dem")})
		testing.expect(t, style_is_same_version(&before, &style))

		edit(t, &style, Edit_Set_Terrain{terrain = terrain_with("dem", 2.0)})
		testing.expect(t, !style_is_same_version(&before, &style))
		testing.expect(t, slice.equal(parts_that_differ(&before, &style), []string{"terrain"}))
	}

	edit(t, &style, Edit_Set_Terrain{terrain = nil})
	before := style_clone(&style)
	defer style_destroy(&before)
	edit(t, &style, Edit_Set_Terrain{terrain = nil})
	testing.expect(t, style_is_same_version(&before, &style))
}

@(test)
style__tests__a_terrain_needs_a_raster_dem_source_if_the_style_has_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, TERRAIN_STYLE)

	before := style_clone(&style)
	defer style_destroy(&before)
	err := style_apply(&style, Edit_Set_Terrain{terrain = terrain_make("points")})
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Invalid_Argument)
	}
	testing.expect(t, style_is_same_version(&before, &style))

	// A source the style lacks is accepted: the terrain waits for it.
	edit(t, &style, Edit_Set_Terrain{terrain = terrain_make("absent")})
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"absent", 1.0}))
}

@(test)
style__tests__a_terrains_exaggeration_is_finite_and_at_least_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, TERRAIN_STYLE)

	for exaggeration in ([]f32{-1.0, math.nan_f32(), math.inf_f32(1)}) {
		terrain := terrain_with("dem", exaggeration)
		err := style_apply(&style, Edit_Set_Terrain{terrain = terrain})
		if testing.expectf(t, err != nil, "%v", exaggeration) {
			testing.expectf(t, err.kind == .Invalid_Argument, "%v", exaggeration)
		}
	}
	testing.expect(t, style.terrain == nil)

	// A number too large for an f32.
	style_load_json(&style, terrain_style(`{"source":"dem","exaggeration":1e40}`))
	testing.expect(t, style.terrain == nil)
}

// Whether a message `log` recorded contains `text`.
logged :: proc(log_: ^Log_Capture, text: string) -> bool {
	for message in log_capture_messages(log_, context.temp_allocator) {
		if strings.contains(message.msg, text) {
			return true
		}
	}
	return false
}

@(test)
style__tests__a_parsed_terrain_that_doesnt_fit_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)

	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	style_load_json(&style, terrain_style(`{"source":"points"}`))
	testing.expect(t, style.terrain == nil)
	testing.expect(t, logged(&log, "not a raster-dem source"))

	for terrain in ([]string{`{"source":"absent"}`, `{"source":"dem","exaggeration":2}`}) {
		style_load_json(&style, terrain_style(terrain))
		testing.expectf(t, style.terrain != nil, "%s", terrain)
	}
	Case :: struct {
		terrain: string,
		message: string,
	}
	cases := [?]Case {
		{"{}", "terrain must have a source"},
		{`{"source":1}`, "terrain source must be a string"},
		{`{"source":"dem","exaggeration":"high"}`, "terrain exaggeration must be a number"},
		{`{"source":"dem","exaggeration":-1}`, "terrain exaggeration must be at least 0"},
		{"[]", "terrain must be an object"},
		{"null", "terrain must be an object"},
	}
	for c in cases {
		style_load_json(&style, terrain_style(c.terrain))
		testing.expectf(t, style.terrain == nil, "%s", c.terrain)
		testing.expectf(t, logged(&log, c.message), "%s", c.terrain)
	}
}

// Only a layer keeps a source from being removed: the terrain stays, and
// shows nothing until a source with its id is back.
@(test)
style__tests__removing_the_terrains_source_keeps_the_terrain :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, TERRAIN_STYLE)
	edit(t, &style, Edit_Set_Terrain{terrain = terrain_make("dem")})

	edit(t, &style, Edit_Remove_Source(strings.clone("dem")))
	testing.expect_value(t, terrain_of(&style), Maybe(Terrain_Of)(Terrain_Of{"dem", 1.0}))
}

// A vector source `id` of a contour tileset. Free it with `source_destroy`.
tests_vector_source :: proc(id: string) -> Source {
	return tileset_vector_source(id, strings.clone("mptiler://tiles/contours"), Partial_Tileset{})
}

@(test)
style__tests__sources_keep_the_order_they_were_added_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	for id in ([]string{"c", "b", "a"}) {
		edit(t, &style, Edit_Add_Source(tests_vector_source(id)))
	}
	testing.expect(t, slice.equal(ids_of(style.sources), []string{"c", "b", "a"}))
	err := style_apply(&style, Edit_Add_Source(tests_vector_source("b")))
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Already_Exists)
	}

	// A changed source keeps its place.
	before := style_clone(&style)
	defer style_destroy(&before)
	b := style_source(&style, "b")
	if !testing.expect(t, b != nil) {
		return
	}
	common := b.common
	common.volatile = true
	edit(t, &style, Edit_Set_Source_Common{id = strings.clone("b"), common = common})
	testing.expect(t, slice.equal(ids_of(style.sources), []string{"c", "b", "a"}))
	if b = style_source(&style, "b"); testing.expect(t, b != nil) {
		testing.expect(t, b.common.volatile)
	}
	testing.expect(t, slice.equal(parts_that_differ(&before, &style), []string{"sources"}))
	// The same members change nothing.
	{
		after := style_clone(&style)
		defer style_destroy(&after)
		edit(t, &style, Edit_Set_Source_Common{id = strings.clone("b"), common = common})
		testing.expect(t, style_is_same_version(&after, &style))
	}

	edit(t, &style, Edit_Remove_Source(strings.clone("b")))
	testing.expect(t, slice.equal(ids_of(style.sources), []string{"c", "a"}))
	testing.expect(t, slice.equal(ids_of(before.sources), []string{"c", "b", "a"}))
	err = style_apply(&style, Edit_Remove_Source(strings.clone("b")))
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Error_Kind.Not_Found)
	}
}

// A style with the raster DEM source `dem`, the GeoJSON source `points`,
// and the circle layer `dots` on `points`.
DOTS_STYLE :: `{"version":8,"sources":{
    "dem":{"type":"raster-dem","tiles":["https://example.com/{z}/{x}/{y}.png"]},
    "points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
    "layers":[{"id":"dots","type":"circle","source":"points"}]}`

// Makes `e`, which must fail as incompatible with a source and change
// nothing. Takes ownership of `e`.
assert_incompatible :: proc(t: ^testing.T, style: ^Style, e: Edit, loc := #caller_location) {
	before := style_clone(style)
	defer style_destroy(&before)
	err := style_apply(style, e)
	if !testing.expect(t, err != nil, loc = loc) {
		return
	}
	text := error_text(err)
	testing.expectf(t, err.kind == .Invalid_Argument, "%s", text, loc = loc)
	testing.expectf(t, strings.contains(text, "not compatible"), "%s", text, loc = loc)
	testing.expect(t, style_is_same_version(&before, style), loc = loc)
}

@(test)
style__tests__an_added_or_replaced_layer_needs_a_source_it_can_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, DOTS_STYLE)
	assert_incompatible(t, &style, Edit_Add_Layer{layer = new_layer("circle", "more", "dem"), before = nil})
	edit(t, &style, Edit_Add_Layer{layer = new_layer("hillshade", "more", "dem"), before = nil})
	assert_incompatible(t, &style, Edit(new_layer("circle", "dots", "dem")))
	edit(t, &style, Edit(new_layer("hillshade", "dots", "dem")))
}

// The edit that sets the `source` of `dots` to `id`.
source_edit :: proc(id: string) -> Edit {
	return Edit_Set_Layer_Property {
		layer = strings.clone("dots"),
		name = strings.clone("source"),
		value = serde_json.value_from_str(id),
	}
}

@(test)
style__tests__a_layers_source_property_needs_a_source_it_can_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, DOTS_STYLE)
	assert_incompatible(t, &style, source_edit("dem"))
	edit(t, &style, source_edit("absent"))
}

// A raster source `s` of 256-pixel tiles.
raster :: proc() -> Source {
	return raster_source("s", nil, Partial_Tileset{}, 256)
}

@(test)
style__tests__an_added_source_needs_to_feed_the_layers_that_name_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, DOTS_STYLE)
	edit(t, &style, Edit_Add_Layer{layer = new_layer("fill", "waiting", "s"), before = nil})
	assert_incompatible(t, &style, Edit_Add_Source(raster()))
	edit(t, &style, Edit_Remove_Layer(strings.clone("waiting")))
	edit(t, &style, Edit_Add_Source(raster()))
}

// Makes `e` and checks that it changed only `parts`.
edit_case :: proc(t: ^testing.T, style: ^Style, e: Edit, parts: []string, loc := #caller_location) {
	before := style_clone(style)
	defer style_destroy(&before)
	edit(t, style, e, loc)
	testing.expect(t, slice.equal(parts, parts_that_differ(&before, style)), loc = loc)
}

@(test)
style__tests__an_edit_replaces_only_the_part_it_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(&style, `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"}]}`)
	edit_case(t, &style, Edit_Set_Layer_Zoom_Range{layer = strings.clone("bg"), min = 1.0, max = 2.0}, {"layers"})
	edit_case(t, &style, Edit_Add_Source(tests_vector_source("s")), {"sources"})
	edit_case(t, &style, Edit(make_image("i")), {"images"})
	edit_case(t, &style, Edit(Light{}), {"light"})
	edit_case(t, &style, Edit_Set_Sky{sky = Sky{}}, {"sky"})
	edit_case(t, &style, Edit_Set_Terrain{terrain = terrain_make("absent")}, {"terrain"})
	edit_case(t, &style, Edit(Projection{}), {"projection"})
	edit_case(t, &style, Edit(Property_Transition{duration = 1 * time.Millisecond}), {"transition"})
	edit_case(
		t,
		&style,
		Edit_Set_Global_State{name = strings.clone("k"), value = Feature_Value(true)},
		{"global state"},
	)
	edit_case(t, &style, Edit(Global_State_Map(value_object_make())), {"global state", "global state defaults"})
	other, err := style_from_json(style.registry, `{"version":8,"name":"other","sources":{},"layers":[]}`)
	defer style_destroy(&other)
	testing.expect(t, err == nil)
	testing.expect(t, !style_is_same_version(&style, &other))
	same := style_clone(&style)
	defer style_destroy(&same)
	testing.expect(t, style_is_same_version(&style, &same))
}

// The parts of `a` and `b` whose pointers differ, and the transition if it
// differs. Temp memory.
parts_that_differ :: proc(a, b: ^Style) -> []string {
	Part :: struct {
		part: string,
		same: bool,
	}
	parts := [?]Part {
		{"layers", a.layers == b.layers},
		{"sources", a.sources == b.sources},
		{"images", a.images == b.images},
		{"light", a.light == b.light},
		{"sky", a.sky == b.sky},
		{"terrain", a.terrain == b.terrain},
		{"projection", a.projection == b.projection},
		{"transition", a.transition == b.transition && a.host_transition_settings == b.host_transition_settings},
		{"global state", a.global_state == b.global_state},
		{"global state defaults", a.global_state_defaults == b.global_state_defaults},
	}
	out := make([dynamic]string, context.temp_allocator)
	for p in parts {
		if !p.same {
			append(&out, p.part)
		}
	}
	return out[:]
}

// The ids of `sources`, in order. Temp memory.
ids_of :: proc(sources: ^Source_List) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	it := source_list_iter(sources)
	for source in source_list_iter_next(&it) {
		append(&out, strings.clone(source_id(source), context.temp_allocator))
	}
	return out[:]
}

// The edit that gives the source `id`, as `source`'s instance found it in its
// first load, `description`. Takes ownership of `description` (a strong
// reference).
describe :: proc(id: string, source: ^Source, description: ^support.Arc_Erased) -> Edit {
	return Edit_Set_Source_Description {
		id = strings.clone(id),
		instance = source.instance,
		load = 0,
		description = description,
	}
}

// The style holds a source's description as its loader gives it, whatever
// its type, unless the source has moved on to another load since.
@(test)
style__tests__a_description_reaches_the_load_it_belongs_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	source := tileset_vector_source("tiles", strings.clone("url"), Partial_Tileset{})
	defer source_destroy(&source)
	edit(t, &style, Edit_Add_Source(source_clone(&source)))
	edit(t, &style, describe("tiles", &source, support.arc_erased_create(support.erased_make(u32(7)))))
	tiles := style_source(&style, "tiles")
	if !testing.expect(t, tiles != nil) {
		return
	}
	data := source_data_recover(Vector_Source_Type, tiles)
	if !testing.expect(t, data != nil) {
		return
	}
	seven := source_data_description(data, u32)
	testing.expect(t, seven != nil && seven^ == 7)
	testing.expect(t, source_data_description(data, Tileset) == nil, "a description of another type")

	geojson := geojson_source("geojson", geo_json_options_default_options())
	defer source_destroy(&geojson)
	edit(t, &style, Edit_Add_Source(source_clone(&geojson)))
	edit(t, &style, geo_json_source_type_set_url("geojson", "url"))
	before := style_clone(&style)
	defer style_destroy(&before)
	edit(t, &style, describe("geojson", &geojson, support.arc_erased_create(support.erased_make(u32(0)))))
	testing.expect(t, style_is_same_version(&before, &style))
}

// The ownership of what a style and its edits hold.

// Everything a style and its edits make comes from the style's allocator,
// whatever `context.allocator` is when it is edited, copied or dropped.
@(test)
port__style__parts_come_from_the_styles_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	own, other: mem.Tracking_Allocator
	mem.tracking_allocator_init(&own, context.allocator)
	defer mem.tracking_allocator_destroy(&own)
	mem.tracking_allocator_init(&other, context.allocator)
	defer mem.tracking_allocator_destroy(&other)

	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	context.allocator = mem.tracking_allocator(&other)
	style, err := style_from_json(
		registry,
		`{"version":8,"name":"n","state":{"show":{"default":"yes"}},"sprite":[{"id":"a","url":"u"}],"glyphs":"g",
        "font-faces":{"Face":["not a file",{"url":"face.ttf","unicode-range":["U+0-FF","U+XY-FF"]}],"Url":"url.ttf"},
        "light":{"anchor":"map","color":"red"},"sky":{"sky-color":"blue"},"terrain":{"source":"dem"},
        "projection":{"type":["step",["zoom"],["case",["==",["global-state","show"],"yes"],"globe","mercator"],9,"mercator"]},
        "org.example:member":{"a":[1,"b"]},
        "sources":{"dem":{"type":"raster-dem","tiles":["t"]},"points":{"type":"geojson","data":"url"},"bad":{}},
        "layers":[{"id":"bg","type":"background","layout":{"visibility":["case",["==",["global-state","show"],"yes"],"visible","none"]}},
        {"id":"dots","type":"circle","source":"points","paint":{"circle-color":["get","c"]}},
        {"id":"more","ref":"dots"},{"id":"wrong","type":"circle","source":"dem"},{"id":"loop","ref":"loop"}]}`,
		mem.tracking_allocator(&own),
	)
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect(t, slice.equal(ids(style.layers), []string{"bg", "dots", "more"}))
	testing.expect_value(t, len(style.font_faces.font_faces), 2)

	loaded := style_clone(&style)
	apply :: proc(t: ^testing.T, style: ^Style, make_edit: proc() -> Edit, loc := #caller_location) {
		// The edit's memory comes from the style's allocator; the call runs
		// with another one.
		e: Edit
		{
			context.allocator = style.allocator
			e = make_edit()
		}
		edit(t, style, e, loc)
	}
	apply(t, &style, proc() -> Edit {
		return Edit_Set_Global_State{name = strings.clone("show"), value = Feature_Value(strings.clone("no"))}
	})
	testing.expect_value(t, visibility_of(&style, "bg"), Maybe(Visibility_Type)(.None))
	apply(t, &style, proc() -> Edit {
		return Edit_Set_Layer_Property {
			layer = strings.clone("dots"),
			name = strings.clone("org.example:m"),
			value = serde_json.value_from_str("v"),
		}
	})
	apply(t, &style, proc() -> Edit {
		return Edit_Set_Layer_Property {
			layer = strings.clone("dots"),
			name = strings.clone("filter"),
			value = parse_json(`["==", ["get", "a"], "b"]`),
		}
	})
	apply(t, &style, proc() -> Edit {return Edit_Move_Layer{id = strings.clone("bg"), before = nil}})
	apply(t, &style, proc() -> Edit {return Edit_Add_Layer{layer = new_layer("fill", "f", "s"), before = nil}})
	apply(t, &style, proc() -> Edit {return Edit_Remove_Layer(strings.clone("more"))})
	apply(t, &style, proc() -> Edit {return Edit(make_image("i"))})
	apply(t, &style, proc() -> Edit {
		images := make([dynamic]^Style_Image)
		append(&images, make_image("j"), make_image("i"), make_image("h"))
		return Edit(images)
	})
	apply(t, &style, proc() -> Edit {return Edit_Remove_Image(strings.clone("h"))})
	apply(t, &style, proc() -> Edit {return Edit_Add_Source(tests_vector_source("s"))})
	apply(t, &style, proc() -> Edit {return geo_json_source_type_set_url("points", "other")})
	apply(t, &style, proc() -> Edit {return Edit_Remove_Source(strings.clone("dem"))})
	apply(t, &style, proc() -> Edit {
		return Edit_Set_Member{name = strings.clone("org.example:n"), value = parse_json(`{"x":["y"]}`)}
	})
	apply(t, &style, proc() -> Edit {return Edit_Set_Terrain{terrain = nil}})
	apply(t, &style, proc() -> Edit {return Edit_Set_Sky{sky = Sky{}}})
	apply(t, &style, proc() -> Edit {return Edit(Light{})})
	apply(t, &style, proc() -> Edit {
		defaults := value_object_make()
		sorted_map_insert(&defaults, strings.clone("show"), Feature_Value(strings.clone("yes")))
		return Edit(Global_State_Map(defaults))
	})
	testing.expect_value(t, visibility_of(&style, "bg"), Maybe(Visibility_Type)(.Visible))
	testing.expect(t, slice.equal(ids(style.layers), []string{"dots", "bg", "f"}))
	testing.expect(t, slice.equal(ids(loaded.layers), []string{"bg", "dots", "more"}))
	style_destroy(&style)
	testing.expect_value(t, visibility_of(&loaded, "bg"), Maybe(Visibility_Type)(.Visible))
	style_destroy(&loaded)
	style_destroy(&loaded)

	testing.expect_value(t, len(own.allocation_map), 0)
	testing.expect_value(t, len(own.bad_free_array), 0)
	testing.expect_value(t, len(other.allocation_map), 0)
	testing.expect_value(t, len(other.bad_free_array), 0)
	for _, leak in own.allocation_map {
		testing.expectf(t, false, "leaked %d bytes of %v", leak.size, leak.location)
	}
	for _, leak in other.allocation_map {
		testing.expectf(t, false, "leaked %d bytes of %v from the other allocator", leak.size, leak.location)
	}
}

// A sprite's images each replace the image with its id and keep the list
// sorted by id; of two of one id that the style lacks, both go in, as given.
@(test)
port__style__added_images_replace_by_id_and_stay_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	for id in ([]string{"d", "b"}) {
		edit(t, &style, Edit(make_image(id)))
	}
	kept, replaced := style_image(&style, "d"), support.arc_clone(style_image(&style, "b"))
	defer support.arc_release(replaced)
	added := make_image("b")
	images := make([dynamic]^Style_Image)
	append(&images, make_image("e"), added, make_image("c"), make_image("a"))
	edit(t, &style, Edit(images))
	names := make([dynamic]string, context.temp_allocator)
	for image in style.images.image_list {
		append(&names, image.id)
	}
	testing.expect(t, slice.equal(names[:], []string{"a", "b", "c", "d", "e"}))
	testing.expect(t, style_image(&style, "b") == added && style_image(&style, "d") == kept)
	testing.expect_value(t, support.arc_strong_count(replaced), 1)

	again := make_image("b")
	edit(t, &style, Edit(again))
	testing.expect(t, style_image(&style, "b") == again)
	testing.expect_value(t, len(style.images.image_list), 5)
}

// A root member set to the value it has, or unset when it isn't set, keeps
// the members; so does a layer moved below itself keep the layers.
@(test)
port__style__a_member_or_a_place_that_doesnt_change_keeps_the_part :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	style_load_json(
		&style,
		`{"version":8,"org.example:m":{"a":1},"sources":{},"layers":[{"id":"a","type":"background"},{"id":"b","type":"background"}]}`,
	)
	member :: proc(name: string, value: string) -> Edit {
		return Edit_Set_Member{name = strings.clone(name), value = parse_json(value)}
	}
	edit_case(t, &style, member("org.example:m", `{"a":1}`), {})
	edit_case(t, &style, member("org.example:absent", `null`), {})
	{
		before := style_clone(&style)
		defer style_destroy(&before)
		edit(t, &style, member("org.example:m", `{"a":2}`))
		testing.expect(t, before.members != style.members)
		testing.expect(t, !style_is_same_version(&before, &style))
		edit(t, &style, member("org.example:m", `null`))
		testing.expect(t, members_is_empty(style.members))
		testing.expect(t, !members_is_empty(before.members))
	}

	before := style_clone(&style)
	defer style_destroy(&before)
	edit(t, &style, Edit_Move_Layer{id = strings.clone("a"), before = strings.clone("a")})
	testing.expect(t, style_is_same_version(&before, &style))
	edit(t, &style, Edit_Move_Layer{id = strings.clone("b"), before = strings.clone("a")})
	testing.expect(t, slice.equal(ids(style.layers), []string{"b", "a"}))
	index, ok := style_layer_index(&style, "a")
	testing.expect(t, ok && index == 1)
	err := style_apply(&style, Edit_Move_Layer{id = strings.clone("c"), before = nil})
	testing.expect_value(t, error_text(err), `layer "c" does not exist`)
}

// A style's debug text, and what a style load error says.
@(test)
port__style__styles_and_load_errors_print_as_rust_prints_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := stub_style()
	defer style_destroy(&style)
	b := strings.builder_make(context.temp_allocator)
	style_debug_format(&b, &style)
	testing.expect_value(t, strings.to_string(b), `Style { name: "", layers: [], sources: [], .. }`)

	strings.builder_reset(&b)
	style_load_json(&style, `{"version":8,"name":"\"é\"","sources":{"s":{"type":"vector","url":"u"}},"layers":[]}`)
	style_debug_format(&b, &style)
	testing.expect_value(t, strings.to_string(b), `Style { name: "\"é\"", layers: [], sources: ["s"], .. }`)

	parse: Style_Load_Error = Style_Load_Error_Parse("text")
	kept := style_load_error_clone(parse)
	testing.expect(t, style_load_error_equal(kept, parse))
	testing.expect(t, !style_load_error_equal(kept, Style_Load_Error_Load("text")))
	testing.expect(t, !style_load_error_equal(kept, nil))
	testing.expect_value(t, style_load_error_message(kept), "text")
	strings.builder_reset(&b)
	style_load_error_format(&b, kept)
	testing.expect_value(t, strings.to_string(b), "text")
	style_load_error_destroy(&kept)
	style_load_error_destroy(&kept)
	testing.expect(t, kept == nil && style_load_error_clone(nil) == nil)
}

// The golden of testdata/style-style-01, whose README says how it was written.

// The output of a golden run, which its subscriber writes events into too.
Golden :: struct {
	out: strings.Builder, // Temp memory.
}

// Writes a log event as the oracle's subscriber prints it.
golden_event :: proc(data: rawptr, event: ^support.Event) {
	b := &(^Golden)(data).out
	level: string
	switch event.level {
	case .Trace:
		level = "TRACE"
	case .Debug:
		level = "DEBUG"
	case .Info:
		level = "INFO"
	case .Warn:
		level = "WARN"
	case .Error:
		level = "ERROR"
	}
	fmt.sbprintf(b, "  log %s %s %s", level, event.target, event.message)
	for field in event.fields {
		fmt.sbprintf(b, " %s=%v", field.name, field.value)
	}
	strings.write_byte(b, '\n')
}

golden_error :: proc(b: ^strings.Builder, err: Error) {
	names := error_kind_debug_names
	fmt.sbprintf(b, "  err %s %s\n", names[err.kind], err.message)
}

// `text` in quotes, escaped. Temp memory.
quoted :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_str(&b, text)
	return strings.to_string(b)
}

golden_faces :: proc(b: ^strings.Builder, faces: ^Font_Faces) {
	for face in faces {
		fmt.sbprintf(b, "  face %s %s [", quoted(face.name), quoted(face.url))
		for range, i in face.ranges {
			fmt.sbprintf(b, "%s(%d, %d)", ", " if i > 0 else "", range.start, range.end)
		}
		strings.write_string(b, "]\n")
	}
}

golden_layers :: proc(b: ^strings.Builder, style: ^Style) {
	strings.write_string(b, "  layers ")
	it := style_layers(style)
	first := true
	for layer in style_layers_next(&it) {
		visibility := style_enum_name(layer_visibility(layer))
		fmt.sbprintf(b, "%s%s@%s/%s", "" if first else " ", layer_id(layer), layer_source_id(layer), visibility)
		first = false
	}
	strings.write_byte(b, '\n')
}

golden_state :: proc(b: ^strings.Builder, style: ^Style) {
	write :: proc(b: ^strings.Builder, label: string, state: ^Global_State_Map) {
		fmt.sbprintf(b, "  %s ", label)
		it := sorted_map_iter(state)
		for name, value in sorted_map_iter_next(&it) {
			fmt.sbprintf(b, "%s%s:", " " if it.index > 1 else "", name)
			feature_value_debug_format(b, value)
		}
		strings.write_byte(b, '\n')
	}
	write(b, "state", &style.global_state.global_state_map)
	write(b, "defaults", &style.global_state_defaults.global_state_map)
}

// The parts of a style that a document sets.
golden_style :: proc(b: ^strings.Builder, style: ^Style) {
	fmt.sbprintf(b, "  name %s glyphs %s\n", quoted(style_name(style)), quoted(style_glyph_url(style)))
	camera := style.default_camera
	center := camera.center.? or_else {math.nan_f64(), math.nan_f64()}
	strings.write_string(b, "  camera")
	for value in ([?]Maybe(f64){center.lat, center.lon, camera.center_altitude, camera.zoom, camera.bearing, camera.pitch, camera.roll}) {
		fmt.sbprintf(b, " %016x", transmute(u64)(value.? or_else math.nan_f64()))
	}
	strings.write_string(b, "\n  transition")
	transition := style.transition
	for duration in ([?]Maybe(time.Duration){transition.duration, transition.delay}) {
		if d, ok := duration.?; ok {
			fmt.sbprintf(b, " Some(%d)", time.duration_nanoseconds(d))
		} else {
			strings.write_string(b, " None")
		}
	}
	strings.write_byte(b, '\n')
	for sprite in style_sprites(style) {
		fmt.sbprintf(b, "  sprite %s %s\n", quoted(sprite.id), quoted(sprite.source.(string) or_else ""))
	}
	if faces := style.font_faces; faces != nil {
		golden_faces(b, &faces.font_faces)
	} else {
		strings.write_string(b, "  faces none\n")
	}
	golden_layers(b, style)
	strings.write_string(b, "  debug ")
	style_debug_format(b, style)
	fmt.sbprintf(b, "\n  sky %v terrain ", style.sky != nil)
	if terrain := style.terrain; terrain != nil {
		fmt.sbprintf(b, "Some((%s, %d))\n", quoted(terrain.source), transmute(u32)terrain.exaggeration)
	} else {
		strings.write_string(b, "None\n")
	}
	if name, ok := projection_plain_name(style.projection); ok {
		fmt.sbprintf(b, "  projection Some(%s)\n", quoted(name))
	} else {
		strings.write_string(b, "  projection None\n")
	}
	golden_state(b, style)
}

// Which parts an edit replaced, and whether it is the same version.
golden_changed :: proc(b: ^strings.Builder, before, after: ^Style) {
	Part :: struct {
		name: string,
		same: bool,
	}
	parts := [?]Part {
		{"layers", before.layers == after.layers},
		{"sources", before.sources == after.sources},
		{"images", before.images == after.images},
		{"projection", before.projection == after.projection},
		{"members", before.members == after.members},
		{"state", before.global_state == after.global_state},
	}
	changed := make([dynamic]string, context.temp_allocator)
	for part in parts {
		if !part.same {
			append(&changed, part.name)
		}
	}
	names := strings.join(changed[:], ",", context.temp_allocator)
	fmt.sbprintf(b, "  changed %s same %v\n", names, style_is_same_version(before, after))
}

// The edit that `args`, the fields of an `E` line, name. Free it with
// `edit_destroy`.
golden_edit :: proc(t: ^testing.T, registry: ^Style_Registry, args: []string) -> Edit {
	optional :: proc(text: string) -> Maybe(string) {
		if text == "" {
			return nil
		}
		return strings.clone(text)
	}
	switch args[0] {
	case "prop":
		return Edit_Set_Layer_Property {
			layer = strings.clone(args[1]),
			name = strings.clone(args[2]),
			value = parse_json(args[3]),
		}
	case "member":
		return Edit_Set_Member{name = strings.clone(args[1]), value = parse_json(args[2])}
	case "state":
		json := parse_json(args[2])
		defer serde_json.value_destroy(&json)
		value := convertible_from_t(&json)
		return Edit_Set_Global_State{name = strings.clone(args[1]), value = convertible_clone_value(&value)}
	case "move":
		return Edit_Move_Layer{id = strings.clone(args[1]), before = optional(args[2])}
	case "remove":
		return Edit_Remove_Layer(strings.clone(args[1]))
	case "remove_source":
		return Edit_Remove_Source(strings.clone(args[1]))
	case "remove_image":
		return Edit_Remove_Image(strings.clone(args[1]))
	case "terrain":
		exaggeration, _ := strconv.parse_f32(args[2])
		return Edit_Set_Terrain{terrain = terrain_with(args[1], exaggeration)}
	case "add":
		layer, err := layer_make(registry, args[1], args[2], args[3])
		testing.expect(t, err == nil, args[1])
		return Edit_Add_Layer{layer = layer, before = optional(args[4])}
	}
	testing.fail(t)
	return {}
}

// Loads and edits styles as testdata/style-style-01/script.txt says, and prints
// what golden.txt has: the events, errors and parts.
@(test)
port__style__golden_documents_and_edits :: proc(t: ^testing.T) {
	testkit.begin(t)
	read :: proc(t: ^testing.T, name: string) -> string {
		path := testkit.package_file(strings.concatenate({"testdata/style-style-01/", name}, context.temp_allocator))
		data, err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, err == nil, "%s: %v", path, err)
		return string(data)
	}
	script, golden := read(t, "script.txt"), read(t, "golden.txt")

	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	style := style_make(support.arc_clone(registry))
	defer style_destroy(&style)
	run := Golden{strings.builder_make(context.temp_allocator)}
	b := &run.out
	{
		subscriber := support.Subscriber {
			data        = &run,
			event       = golden_event,
			text_logger = context.logger,
		}
		context.logger = support.subscriber_logger(&subscriber)
		for line, i in strings.split_lines(strings.trim_suffix(script, "\n"), context.temp_allocator) {
			fmt.sbprintf(b, "# %d\n", i + 1)
			step := line[2:]
			switch line[0] {
			case 'D':
				loaded, err := style_from_json(registry, step)
				if err != nil {
					golden_error(b, err)
					continue
				}
				golden_style(b, &loaded)
				style_destroy(&style)
				style = loaded
			case 'F':
				faces, err := parse_fallback_font_faces(step)
				if err != nil {
					golden_error(b, err)
				}
				golden_faces(b, &faces)
				support.destroy_list(&faces, font_face_destroy)
			case 'E':
				e := golden_edit(t, registry, strings.split(step, "\t", context.temp_allocator))
				before := style_clone(&style)
				defer style_destroy(&before)
				if err := style_apply(&style, e); err != nil {
					golden_error(b, err)
				} else {
					strings.write_string(b, "  ok\n")
				}
				golden_changed(b, &before, &style)
				golden_layers(b, &style)
				golden_state(b, &style)
			}
		}
	}

	expected := strings.split_lines(golden, context.temp_allocator)
	actual := strings.split_lines(strings.to_string(run.out), context.temp_allocator)
	testing.expect_value(t, len(actual), len(expected))
	step: string
	for i in 0 ..< min(len(actual), len(expected)) {
		if strings.has_prefix(expected[i], "# ") {
			step = expected[i]
		}
		if !testing.expectf(t, actual[i] == expected[i], "step %s: %q, not Rust's %q", step, actual[i], expected[i]) {
			break
		}
	}
}
