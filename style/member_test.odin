#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Extension members: a style keeps them, writes them back out and lets the
// set calls change them; a registered member gives its value a type and
// refuses what doesn't parse; one the registry lacks is kept as it is.

// Free it with `theme_destroy`.
Theme :: struct {
	name: string, // Owned (the context allocator).
}

theme_destroy :: proc(theme: ^Theme) {
	delete(theme.name)
	theme^ = {}
}

theme_equal :: proc(a, b: ^Theme) -> bool {
	return a.name == b.name
}

// Free it with `group_destroy`.
Group :: struct {
	name: string, // Owned (the context allocator).
}

group_destroy :: proc(group: ^Group) {
	delete(group.name)
	group^ = {}
}

group_equal :: proc(a, b: ^Group) -> bool {
	return a.name == b.name
}

// Not written after start.
theme_member := member_root(
	Theme,
	"test:theme",
	proc(value: ^Convertible, _: ^Functions) -> (parsed: Theme, err: Maybe(Convertible_Error)) {
		name, ok := convertible_to_string(value)
		if !ok {
			return {}, convertible_error_make("expected a theme's name", context.temp_allocator)
		}
		return Theme{name}, nil
	},
	theme_destroy,
)

// Not written after start.
group_member := member_layer(
	Group,
	"test:group",
	proc(value: ^Convertible, _: ^Functions) -> (parsed: Group, err: Maybe(Convertible_Error)) {
		name, ok := convertible_to_string(value)
		if !ok {
			return {}, convertible_error_make("expected a group's name", context.temp_allocator)
		}
		return Group{name}, nil
	},
	group_destroy,
)

// The built-ins and the test members. A strong reference; release it with
// `support.arc_release`.
registry :: proc() -> ^Style_Registry {
	builtins := style_registry_with_builtins()
	defer support.arc_release(builtins)
	layer_types := make([dynamic]^Erased_Style_Layer_Type, context.temp_allocator)
	layer_types_iter := style_registry_layer_types(builtins)
	for layer_type in style_registry_layer_types_next(&layer_types_iter) {
		append(&layer_types, layer_type)
	}
	source_types := make([dynamic]^Erased_Style_Source_Type, context.temp_allocator)
	source_types_iter := style_registry_source_types(builtins)
	for source_type in style_registry_source_types_next(&source_types_iter) {
		append(&source_types, source_type)
	}
	// The package-level members have no refcount.
	theme: ^Erased_Member = &theme_member.erased_member
	group: ^Erased_Member = &group_member.erased_member
	members := [2]^Erased_Member{theme, group}
	return support.arc_create(
		style_registry_make(
			support.arc_clone(builtins.parser.functions),
			layer_types[:],
			source_types[:],
			members[:],
			{},
		),
		style_registry_destroy,
	)
}

STYLE :: `{"version":8,"test:theme":"night","other:root":{"a":[1,2.5]},"sources":{},"layers":[
    {"id":"paper","type":"background","test:group":"base","other:layer":true,"test:theme":"day"}]}`

// Fails the test `t` when there is none.
style :: proc(t: ^testing.T) -> Style {
	registry := registry()
	defer support.arc_release(registry)
	style, err := style_from_json(registry, STYLE)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return style
}

// The member's JSON text, in temp memory. Fails the test `t` when there is
// none.
layer_member :: proc(t: ^testing.T, style: ^Style, name: string) -> Maybe(string) {
	json, err := style_layer_property_json(style, "paper", name, allocator = context.temp_allocator)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return json
}

// The member's JSON text, in temp memory. Fails the test `t` when there is
// none.
root_member :: proc(t: ^testing.T, style: ^Style, name: string) -> Maybe(string) {
	json, err := style_root_property_json(style, name, allocator = context.temp_allocator)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return json
}

@(test)
member__tests__a_style_keeps_its_members_and_writes_them_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	style := style(t)
	defer style_destroy(&style)
	night := Theme{"night"}
	theme := members_get(style.members, &theme_member)
	testing.expect(t, theme != nil && theme_equal(theme, &night))
	paper := style_layer(&style, "paper")
	if paper == nil {
		testing.fail_now(t, "no layer paper")
	}
	base := Group{"base"}
	group := members_get(layer_members(paper), &group_member)
	testing.expect(t, group != nil && group_equal(group, &base))

	// Those the registry lacks at their place stay as they are.
	testing.expect_value(t, root_member(t, &style, "other:root"), Maybe(string)(`{"a":[1,2.5]}`))
	testing.expect_value(t, layer_member(t, &style, "other:layer"), Maybe(string)("true"))
	testing.expect_value(t, layer_member(t, &style, "test:theme"), Maybe(string)(`"day"`))
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			"no extension registered the style member member=other:root place=the style's root",
		),
		1,
	)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			"no extension registered the style member member=other:layer place=a layer",
		),
		1,
	)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			"no extension registered the style member member=test:theme place=a layer",
		),
		1,
	)

	// A layer's JSON holds its members, and adds back as the same layer.
	json, has_json := style_layer_json(&style, "paper", allocator = context.temp_allocator)
	if !has_json {
		testing.fail_now(t, "no layer paper")
	}
	registry := registry()
	defer support.arc_release(registry)
	copy, err := style_from_json(registry, `{"version":8,"sources":{},"layers":[]}`)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	defer style_destroy(&copy)
	if err = style_add_layer_json(&copy, json, nil); err != nil {
		testing.fail_now(t, err.message)
	}
	copy_paper := style_layer(&copy, "paper")
	if copy_paper == nil {
		testing.fail_now(t, "no layer paper")
	}
	testing.expect(t, members_equal(layer_members(paper), layer_members(copy_paper)))
	copy_group := members_get(layer_members(copy_paper), &group_member)
	testing.expect(t, copy_group != nil && group_equal(copy_group, &base))
}

@(test)
member__tests__a_registered_member_refuses_what_it_doesnt_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	json := `{"version":8,"test:theme":1,"sources":{},"layers":[{"id":"paper","type":"background","test:group":2}]}`
	registry := registry()
	defer support.arc_release(registry)
	style, err := style_from_json(registry, json)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	defer style_destroy(&style)
	testing.expect_value(t, root_member(t, &style, "test:theme"), nil)
	testing.expect_value(t, layer_member(t, &style, "test:group"), nil)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			`Style member is invalid error=member "test:theme": expected a theme's name`,
		),
		1,
	)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			`Layer property is invalid error=layer 'paper': member "test:group": expected a group's name`,
		),
		1,
	)

	error := style_set_root_property_json(&style, "test:theme", "1")
	if error == nil {
		testing.fail_now(t, "expected an error")
	}
	testing.expectf(t, error.kind == .Invalid_Argument, "%s", error.message)
	error = style_set_layer_property_json(&style, "paper", "test:group", "[]")
	if error == nil {
		testing.fail_now(t, "expected an error")
	}
	testing.expectf(t, error.kind == .Invalid_Argument, "%s", error.message)
	error = style_add_layer_json(&style, `{"id":"ink","type":"background","test:group":false}`, nil)
	if error == nil {
		testing.fail_now(t, "expected an error")
	}
	testing.expectf(t, error.kind == .Invalid_Argument, "%s", error.message)
}

@(test)
member__tests__the_set_calls_edit_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	style := style(t)
	defer style_destroy(&style)

	if err := style_set_layer_property_json(&style, "paper", "test:group", `"top"`); err != nil {
		testing.fail_now(t, err.message)
	}
	top := Group{"top"}
	paper := style_layer(&style, "paper")
	if paper == nil {
		testing.fail_now(t, "no layer paper")
	}
	group := members_get(layer_members(paper), &group_member)
	testing.expect(t, group != nil && group_equal(group, &top))
	if err := style_set_layer_property_json(&style, "paper", "other:layer", `{"b":null}`); err != nil {
		testing.fail_now(t, err.message)
	}
	testing.expect_value(t, layer_member(t, &style, "other:layer"), Maybe(string)(`{"b":null}`))
	if err := style_set_layer_property_json(&style, "paper", "test:group", "null"); err != nil {
		testing.fail_now(t, err.message)
	}
	testing.expect_value(t, layer_member(t, &style, "test:group"), nil)

	if err := style_set_root_property_json(&style, "test:theme", `"day"`); err != nil {
		testing.fail_now(t, err.message)
	}
	day := Theme{"day"}
	theme := members_get(style.members, &theme_member)
	testing.expect(t, theme != nil && theme_equal(theme, &day))
	if err := style_set_root_property_json(&style, "other:root", "null"); err != nil {
		testing.fail_now(t, err.message)
	}
	testing.expect_value(t, root_member(t, &style, "other:root"), nil)
	if err := style_set_root_property_json(&style, "new:root", "[1]"); err != nil {
		testing.fail_now(t, err.message)
	}
	testing.expect_value(t, root_member(t, &style, "new:root"), Maybe(string)("[1]"))

	// Setting a member to the value it has changes nothing.
	before := style_clone(&style)
	defer style_destroy(&before)
	if err := style_set_root_property_json(&style, "test:theme", `"day"`); err != nil {
		testing.fail_now(t, err.message)
	}
	if err := style_set_layer_property_json(&style, "paper", "other:layer", `{"b":null}`); err != nil {
		testing.fail_now(t, err.message)
	}
	testing.expect(t, style_is_same_version(&before, &style))
}

@(test)
member__tests__a_change_to_a_layers_members_restyles_it_without_a_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := `{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
        "layers":[{"id":"dots","type":"circle","source":"points","test:group":"base"}]}`
	registry := registry()
	defer support.arc_release(registry)
	before, err := style_from_json(registry, json)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	defer style_destroy(&before)
	after := style_clone(&before)
	defer style_destroy(&after)
	if err = style_set_layer_property_json(&after, "dots", "test:group", `"top"`); err != nil {
		testing.fail_now(t, err.message)
	}
	changes := layer_changes_between(before.layers, after.layers)
	defer layer_changes_destroy(&changes)
	index, has_index := style_layer_index(&after, "dots")
	if !has_index {
		testing.fail_now(t, "no layer dots")
	}
	testing.expect_value(t, layer_changes_change_at(&changes, index) or_else .Added, Layer_Change.Restyled)
}

// Nothing else checks that the name of each package-level member is
// `<namespace>:<name>`.
@(test)
port__member__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_extension_member(theme_member.name))
	testing.expect(t, is_extension_member(group_member.name))
	testing.expect(t, is_extension_member(targets.name))
	testing.expect(t, is_extension_member(destination.name))
}

// Counts the drops of a parsed value: `drops` outlives it.
Counted :: struct {
	drops: ^int, // Borrowed: valid until the test ends.
}

// A `Member_Value` whose JSON is `json_` and whose parsed value counts its
// drops into `drops`.
counted_value :: proc(json_: Feature_Value, drops: ^int, dependencies: Dependencies) -> Member_Value {
	parsed := support.erased_make(Counted{drops}, proc(value: ^Counted) {value.drops^ += 1})
	return {json = json_, parsed = Member_Value_Parsed{support.arc_erased_create(parsed), dependencies}}
}

// The members stay in name order, a clone shares each parsed value, and each is
// destroyed once, whether it is replaced, unset or goes with the members.
@(test)
port__member__members_share_and_drop_their_parsed_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second, third: int
	members: Members
	testing.expect(t, members_is_empty(&members))
	members_set(&members, "test:none", nil)
	members_set(&members, "test:b", counted_value(u64(1), &first, {.Zoom}))
	members_set(&members, "test:c", Member_Value{json = strings.clone("text")})
	members_set(&members, "test:a", counted_value(f64(2.5), &second, {.Camera}))
	testing.expect_value(t, members_dependencies(&members), Dependencies{.Zoom, .Camera})

	b := strings.builder_make(context.temp_allocator)
	members_debug_format(&b, &members)
	testing.expect_value(
		t,
		strings.to_string(b),
		`{"test:a": Double(2.5), "test:b": Uint(1), "test:c": String("text")}`,
	)

	counted := members_get_by_name(&members, Counted, "test:b")
	testing.expect(t, counted != nil && counted.drops == &first)
	testing.expect(t, members_get_by_name(&members, Theme, "test:b") == nil)
	testing.expect(t, members_get_by_name(&members, Counted, "test:c") == nil)
	testing.expect(t, members_json(&members, "test:c") != nil)
	testing.expect(t, members_json(&members, "test:d") == nil)

	copy := members_clone(&members)
	testing.expect(t, members_equal(&members, &copy))
	testing.expect(t, members_parsed(&members, "test:a") == members_parsed(&copy, "test:a"))
	members_set(&members, "test:b", counted_value(u64(3), &third, {}))
	testing.expect_value(t, members_dependencies(&members), Dependencies{.Camera})
	testing.expect(t, !members_equal(&members, &copy))
	testing.expect_value(t, first, 0)

	object := value_object_make()
	defer sorted_map_destroy(&object)
	sorted_map_insert(&object, strings.clone("test:c"), Feature_Value(true))
	members_serialize(&members, &object)
	testing.expect_value(t, sorted_map_len(&object), 3)
	text, _ := sorted_map_get(&object, "test:c")
	expected := Feature_Value("text")
	testing.expect(t, feature_value_equal(text, &expected))

	members_destroy(&copy)
	testing.expect_value(t, first, 1)
	members_set(&members, "test:a", nil)
	testing.expect_value(t, second, 1)
	testing.expect_value(t, third, 0)
	members_destroy(&members)
	members_destroy(&members)
	testing.expect_value(t, [3]int{first, second, third}, [3]int{1, 1, 1})
}

// The registry's own contracts, without the built-in types: the first of two
// members or projections of one name counts, the other is dropped, a
// registered member's value parses or is refused, and the registry gives
// itself to a reader.
@(test)
port__member__a_registry_keeps_the_first_of_each_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	other := member_root(
		f64,
		theme_member.name,
		proc(_: ^Convertible, _: ^Functions) -> (parsed: f64, err: Maybe(Convertible_Error)) {
			return
		},
	)
	identity := map_projection_identity()
	repeated := map_projection_clone(&identity)
	world := map_projection_world(&identity)
	registry := style_registry_make(
		nil,
		{},
		{},
		{&theme_member.erased_member, &other.erased_member, &group_member.erased_member},
		{identity, map_projection_mercator(), repeated},
	)
	defer style_registry_destroy(&registry)

	b := strings.builder_make(context.temp_allocator)
	style_registry_debug_format(&b, &registry)
	testing.expect_value(
		t,
		strings.to_string(b),
		`StyleRegistry { layer_types: [], source_types: [], root_members: ["test:theme"], layer_members: ["test:group"], projections: ["identity", "mercator"], sprite_types: [], .. }`,
	)
	registered := style_registry_projection(&registry, "identity")
	testing.expect(t, registered != nil && world_mapping_equal(map_projection_world(registered), world))
	testing.expect(t, style_registry_projection(&registry, "test:none") == nil)
	testing.expect(t, style_registry_member(&registry, .Root, "test:theme") == &theme_member.erased_member)
	testing.expect(t, style_registry_member(&registry, .Layer, "test:theme") == nil)

	night: Feature_Value = "night"
	convertible := convertible_from_t(&night)
	value, err := style_registry_member_value(&registry, .Root, "test:theme", &convertible)
	testing.expect(t, err == nil)
	members: Members
	defer members_destroy(&members)
	members_set(&members, "test:theme", value)
	theme := members_get(&members, &theme_member)
	testing.expect(t, theme != nil && theme.name == "night")

	value, err = style_registry_member_value(&registry, .Layer, "test:theme", &convertible)
	testing.expect(t, err == nil)
	members_set(&members, "test:theme", value)
	testing.expect(t, members_get(&members, &theme_member) == nil && members_json(&members, "test:theme") != nil)
	testing.expect_value(
		t,
		log_capture_count(
			&log,
			.Warn,
			"mln_style::parse_style",
			"no extension registered the style member member=test:theme place=a layer",
		),
		1,
	)

	null: Feature_Value
	convertible = convertible_from_t(&null)
	value, err = style_registry_member_value(&registry, .Root, "test:theme", &convertible)
	testing.expect(t, value == nil && err == nil)
	number: Feature_Value = u64(1)
	convertible = convertible_from_t(&number)
	value, err = style_registry_member_value(&registry, .Root, "test:theme", &convertible)
	error, refused := err.?
	testing.expect(t, value == nil && refused)
	testing.expect_value(t, error.message, `member "test:theme": expected a theme's name`)
	value, err = style_registry_member_value(&registry, .Root, targets.name, &convertible)
	error, refused = err.?
	testing.expect(t, value == nil && refused)
	testing.expect_value(t, error.message, `member "org.maplibre.mlnrs:targets" requires experimental style features`)

	parser := support.arc_clone(registry.parser)
	defer support.arc_release(parser)
	style_registry_enable_experimental_style(&registry)
	testing.expect(t, registry.parser.experimental_style && !parser.experimental_style)
	testing.expect(t, style_registry_member(&registry, .Root, targets.name) == &targets.erased_member)

	parts := style_registry_parts(&registry)
	reader := mln_wire.Reader {
		context_ = parts[:],
	}
	found, _ := mln_wire.context_part(reader.context_, Style_Registry)
	testing.expect(t, found == &registry)
}

// Members compare by name and JSON, each of them, and a clone keeps what each
// depends on.
@(test)
port__member__members_equal_by_name_and_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	one, same, renamed, more: Members
	defer members_destroy(&one)
	defer members_destroy(&same)
	defer members_destroy(&renamed)
	defer members_destroy(&more)
	members_set(&one, "test:a", counted_value(u64(1), &drops, {.Zoom}))
	members_set(&same, "test:a", Member_Value{json = u64(1)})
	members_set(&renamed, "test:b", Member_Value{json = u64(1)})
	members_set(&more, "test:a", Member_Value{json = u64(1)})
	members_set(&more, "test:b", Member_Value{json = u64(1)})
	testing.expect(t, members_equal(&one, &same) && members_equal(&same, &one))
	testing.expect(t, !members_equal(&one, &renamed))
	testing.expect(t, !members_equal(&one, &more) && !members_equal(&more, &one))
	testing.expect(t, !members_is_empty(&one))
	copy := members_clone(&one)
	defer members_destroy(&copy)
	testing.expect_value(t, members_dependencies(&copy), Dependencies{.Zoom})
	// A member without `parse_with_dependencies` has none.
	night: Feature_Value = "night"
	convertible := convertible_from_t(&night)
	parsed, dependencies, err := erased_member_parse_with_dependencies(&theme_member.erased_member, &convertible, nil)
	defer support.arc_release(parsed)
	testing.expect(t, err == nil && dependencies == {})

	for name in ([]string{"a:b", "a:b:c", "ab::"}) {
		testing.expect(t, is_extension_member(name), name)
	}
	for name in ([]string{"", ":", "a", "a:", ":a", "ab", "::"}) {
		testing.expect(t, !is_extension_member(name), name)
	}
}

// A layer type that only says what it is.
Named_Layer_Type :: struct {
	erased_style_layer_type: Erased_Style_Layer_Type,
	info:                    Layer_Type_Info,
}

named_layer_type_vtable := Erased_Style_Layer_Type_VTable {
	info = proc(self: ^Erased_Style_Layer_Type) -> Layer_Type_Info {
		return container_of(self, Named_Layer_Type, "erased_style_layer_type").info
	},
	name = proc(self: ^Erased_Style_Layer_Type) -> string {
		return container_of(self, Named_Layer_Type, "erased_style_layer_type").info.name
	},
}

named_layer_type :: proc(name: string, source: Source_Kind, from_json: bool) -> Named_Layer_Type {
	return {{vtable = &named_layer_type_vtable}, {name, source, from_json}}
}

// The first layer type of a name counts, the types come in name order, a
// layer says why its JSON doesn't make it, and a projection without a plain
// name has Mercator's world.
@(test)
port__member__a_registry_finds_types_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := named_layer_type("test:b", .Geometry, true)
	second := named_layer_type("test:b", .None, true)
	other := named_layer_type("test:a", .None, false)
	registry := style_registry_make(
		nil,
		{&first.erased_style_layer_type, &second.erased_style_layer_type, &other.erased_style_layer_type},
		{
			style_source_entry(Video_Source_Type),
			style_source_entry(Image_Source_Type),
			style_source_entry(Vector_Source_Type),
		},
		{},
		{map_projection_identity()},
	)
	defer style_registry_destroy(&registry)
	testing.expect(t, style_registry_layer_type(&registry, "test:b") == &first.erased_style_layer_type)
	layer_types := style_registry_layer_types(&registry)
	for expected in ([]^Named_Layer_Type{&other, &first}) {
		layer_type, ok := style_registry_layer_types_next(&layer_types)
		testing.expect(t, ok && layer_type == &expected.erased_style_layer_type)
	}
	_, more := style_registry_layer_types_next(&layer_types)
	testing.expect(t, !more)
	source_types := style_registry_source_types(&registry)
	for expected in ([]string{"image", "vector", "video"}) {
		source_type, ok := style_registry_source_types_next(&source_types)
		defer erased_style_source_type_release(source_type)
		if testing.expect(t, ok, expected) {
			info := erased_style_source_type_info(source_type)
			testing.expect_value(t, info.name, expected)
		}
	}
	_, more = style_registry_source_types_next(&source_types)
	testing.expect(t, !more)

	Case :: struct {
		kind, json, error: string,
	}
	for c in ([]Case{{"test:c", "{}", "Unsupported layer type! Null factory for type: test:c"}, {"test:a", "{}", "layer type 'test:a' can't be created from style JSON"}, {"test:b", "{}", "Error parsing layer id of type: test:b"}, {"test:b", `{"source": 1}`, "Error parsing layer id of type: test:b"}}) {
		json := parse_json(c.json)
		defer serde_json.value_destroy(&json)
		convertible := convertible_from_t(&json)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		_, ok := style_registry_create_layer(&registry, c.kind, "id", &convertible, &error)
		testing.expect(t, !ok)
		testing.expect_value(t, error.message, c.error)
	}

	projection: Projection
	defer projection_destroy(&projection)
	world := style_registry_world(&registry, &projection)
	defer world_mapping_destroy(&world)
	testing.expect(t, world_mapping_equal(world, mercator))
	testing.expect(t, projection_set_name(&projection, "identity") == nil)
	identity := style_registry_world(&registry, &projection)
	defer world_mapping_destroy(&identity)
	registered := style_registry_projection(&registry, "identity")
	testing.expect(t, world_mapping_equal(identity, map_projection_world(registered)))
	testing.expect(t, projection_set_name(&projection, "test:none") == nil)
	missing := style_registry_world(&registry, &projection)
	defer world_mapping_destroy(&missing)
	testing.expect(t, world_mapping_equal(missing, mercator))

	style_registry_enable_experimental_style(&registry)
	copy := layer_parser_clone(registry.parser)
	defer support.arc_release(copy)
	testing.expect(t, copy.experimental_style)
}

// What a member that reports its dependencies parses to keeps them.
@(test)
port__member__a_member_value_keeps_its_dependencies :: proc(t: ^testing.T) {
	testkit.begin(t)
	@(static) vtable := Erased_Member_VTable {
		name = proc(_: ^Erased_Member) -> string {return "test:zoomed"},
		place = proc(_: ^Erased_Member) -> Place {return .Layer},
		parse_with_dependencies = proc(
			_: ^Erased_Member,
			_: ^Convertible,
			_: ^Functions,
		) -> (
			parsed: ^support.Arc_Erased,
			dependencies: Dependencies,
			err: Maybe(Convertible_Error),
		) {
			return support.arc_erased_create(support.erased_make(f64(1), nil)), {.Zoom}, nil
		},
	}
	zoomed := Erased_Member {
		vtable = &vtable,
	}
	registry := style_registry_make(nil, {}, {}, {&zoomed}, {})
	defer style_registry_destroy(&registry)
	json: Feature_Value = u64(1)
	convertible := convertible_from_t(&json)
	value, err := style_registry_member_value(&registry, .Layer, "test:zoomed", &convertible)
	testing.expect(t, err == nil)
	members: Members
	defer members_destroy(&members)
	members_set(&members, "test:zoomed", value)
	testing.expect_value(t, members_dependencies(&members), Dependencies{.Zoom})
	parsed := members_get_by_name(&members, f64, "test:zoomed")
	testing.expect(t, parsed != nil && parsed^ == 1)
}

@(test)
port__member__a_member_tells_its_name_and_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, theme_member.name, "test:theme")
	testing.expect_value(t, theme_member.place, Place.Root)
	testing.expect_value(t, group_member.place, Place.Layer)
}
