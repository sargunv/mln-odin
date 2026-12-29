#+test
#+private file
package mln_style

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Sets the property `name` of `layer` from style JSON.
set :: proc(t: ^testing.T, layer: ^Layer, name: string, json_: string) {
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	if error, failed := layer_set_property(layer, name, &convertible, nil).?; failed {
		testing.expectf(t, false, "%s: %v", name, error)
		convertible_error_destroy(&error)
	}
}

// A change gives the layer new style data, which is what a style's version
// compares, and a change to the value the layer has keeps its style data.
@(test)
layer__tests__only_a_change_replaces_the_style_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := new_layer("line", "line", "source")
	defer layer_destroy(&layer)
	filter_json := parse_json(`["==", "foo", "bar"]`)
	defer serde_json.value_destroy(&filter_json)
	filter_convertible := convertible_from_t(&filter_json)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	filter, converted := convert_filter(&filter_convertible, functions, &error)
	if !converted {
		testing.fail_now(t, error.message)
	}
	defer filter_destroy(&filter)
	changes := [7]struct {
		name:   string,
		change: proc(t: ^testing.T, layer: ^Layer, filter: ^Filter),
	} {
		{"filter", proc(_: ^testing.T, layer: ^Layer, filter: ^Filter) {layer_set_filter(layer, filter)}},
		{"visibility", proc(_: ^testing.T, layer: ^Layer, _: ^Filter) {layer_set_visibility(layer, .None)}},
		{
			"a paint property",
			proc(t: ^testing.T, layer: ^Layer, _: ^Filter) {set(t, layer, "line-color", `"#ff0000"`)},
		},
		{"a layout property", proc(t: ^testing.T, layer: ^Layer, _: ^Filter) {set(t, layer, "line-cap", `"round"`)}},
		{"a transition", proc(t: ^testing.T, layer: ^Layer, _: ^Filter) {
				set(t, layer, "line-color-transition", `{"duration": 300}`)
			}},
		{"source layer", proc(_: ^testing.T, layer: ^Layer, _: ^Filter) {layer_set_source_layer(layer, "roads")}},
		{"source", proc(_: ^testing.T, layer: ^Layer, _: ^Filter) {layer_set_source_id(layer, "other-source")}},
	}
	for c in changes {
		before := erased_layer_style_retain(layer.style)
		c.change(t, &layer, &filter)
		testing.expectf(t, before != layer.style, "a new %s", c.name)
		erased_layer_style_release(before)
		changed := erased_layer_style_retain(layer.style)
		c.change(t, &layer, &filter)
		testing.expectf(t, changed == layer.style, "the same %s", c.name)
		erased_layer_style_release(changed)
	}
}

// A line's floor width, a property the style can't set, follows its
// `line-width`.
@(test)
layer__tests__the_floor_width_follows_the_line_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := new_layer("line", "line", "source")
	defer layer_destroy(&layer)
	set(t, &layer, "line-width", "3")
	transitioning := paint_set_untransitioned(&style_of(Line, &layer).paint)
	defer line_paint_properties_destroy(&transitioning)
	expected: Property_Value(f32) = 3.0
	testing.expect(t, property_value_equal(&expected, &transitioning.line_floor_width.value))
}

// Only a symbol layer's filter may read the camera: its placement evaluates
// that part as the camera moves.
@(test)
layer__tests__only_a_symbol_layer_filter_reads_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	filter := parse_json(`[">", ["pitch"], 30]`)
	defer serde_json.value_destroy(&filter)
	cases := [?]struct {
		kind:         string,
		reads_camera: bool,
	}{{"symbol", true}, {"circle", false}, {"fill", false}, {"line", false}}
	for c in cases {
		layer := new_layer(c.kind, "layer", "source")
		defer layer_destroy(&layer)
		convertible := convertible_from_t(&filter)
		error := layer_set_property(&layer, "filter", &convertible, nil)
		testing.expectf(t, (error == nil) == c.reads_camera, "%s: %v", c.kind, error)
		if e, failed := error.?; failed {
			convertible_error_destroy(&e)
		}
	}
}

// The ids of `list`'s layers in order, which must be where its places say.
// Borrows the ids; the slice is from `context.temp_allocator`.
list_ids :: proc(t: ^testing.T, list: ^Layer_List, loc := #caller_location) -> []string {
	ids := make([dynamic]string, context.temp_allocator)
	it := layer_list_iter(list)
	for layer in layer_list_iter_next(&it) {
		id := layer_id(layer)
		index, found := layer_list_index_of(list, id)
		testing.expectf(t, found && index == len(ids), "%s is at %d, not %d", id, index, len(ids), loc = loc)
		append(&ids, id)
	}
	return ids[:]
}

// Each edit of a list keeps its places, changes no list that shares them, and
// frees what it takes out.
@(test)
port__layer__list__edits_keep_the_places_and_leave_a_clone_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	list: Layer_List
	defer layer_list_destroy(&list)
	testing.expect(t, layer_list_is_empty(&list) && layer_list_first(&list) == nil)
	_, none := layer_list_remove(&list, "a")
	testing.expect(t, !none && !layer_list_move_before(&list, "a", nil))
	layer_list_extend(&list, {new_layer("line", "a", "s"), new_layer("fill", "b", "s"), new_layer("line", "c", "s")})
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"a", "b", "c"}))

	before := layer_list_clone(&list)
	defer layer_list_destroy(&before)
	testing.expect(t, layer_list_places_ptr_eq(&before, &list))
	layer_list_replace(&list, 1, new_layer("circle", "b", "s"))
	testing.expect(t, layer_list_places_ptr_eq(&before, &list))
	testing.expect_value(t, layer_info(layer_list_get(&list, "b")).name, "circle")
	testing.expect_value(t, layer_info(layer_list_get(&before, "b")).name, "fill")

	_, inserted := layer_list_insert_before(&list, new_layer("line", "d", "s"), "b")
	testing.expect(t, inserted && !layer_list_places_ptr_eq(&before, &list))
	_, inserted = layer_list_insert_before(&list, new_layer("line", "e", "s"), "none")
	testing.expect(t, inserted)
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"a", "d", "b", "c", "e"}))
	rejected, taken := layer_list_insert_before(&list, new_layer("line", "d", "other"), nil)
	defer layer_destroy(&rejected)
	testing.expect(t, !taken && layer_source_id(&rejected) == "other")

	testing.expect(t, layer_list_move_before(&list, "a", "c"))
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"d", "b", "a", "c", "e"}))
	testing.expect(t, layer_list_move_before(&list, "e", "d"))
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"e", "d", "b", "a", "c"}))
	testing.expect(t, layer_list_move_before(&list, "d", "d"))
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"e", "b", "a", "c", "d"}))
	removed, found := layer_list_remove(&list, "b")
	defer layer_destroy(&removed)
	testing.expect(t, found && layer_id(&removed) == "b" && layer_list_get(&list, "b") == nil)
	testing.expect(t, slice.equal(list_ids(t, &list), []string{"e", "a", "c", "d"}))
	testing.expect(t, slice.equal(list_ids(t, &before), []string{"a", "b", "c"}))

	b := strings.builder_make(context.temp_allocator)
	layer_list_debug_format(&b, &before)
	testing.expect_value(
		t,
		strings.to_string(b),
		`[Layer { id: "a", type: "line", .. }, Layer { id: "b", type: "fill", .. }, Layer { id: "c", type: "line", .. }]`,
	)
}

// An edit copies the places of a list that another shares, but not the ids: as
// many allocations for many layers as for few.
@(test)
port__layer__list__an_edit_shares_the_ids_of_the_layers_it_keeps :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The allocations of moving a layer of a shared list of `count` layers.
	allocations :: proc(t: ^testing.T, count: int) -> i64 {
		tracking: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracking, context.allocator)
		defer mem.tracking_allocator_destroy(&tracking)
		context.allocator = mem.tracking_allocator(&tracking)
		layers := make([dynamic]Layer)
		defer delete(layers)
		for i in 0 ..< count {
			append(&layers, new_layer("line", fmt.tprintf("layer-%d", i), "s"))
		}
		list: Layer_List
		defer layer_list_destroy(&list)
		layer_list_extend(&list, layers[:])
		shared := layer_list_clone(&list)
		defer layer_list_destroy(&shared)
		before := tracking.total_allocation_count
		testing.expect(t, layer_list_move_before(&list, "layer-0", nil))
		made := tracking.total_allocation_count - before
		index, found := layer_list_index_of(&list, "layer-0")
		testing.expect(t, found && index == count - 1)
		index, found = layer_list_index_of(&shared, "layer-0")
		testing.expect(t, found && index == 0)
		return made
	}
	testing.expect_value(t, allocations(t, 200), allocations(t, 4))
}

// The parts of a layer that other tests reach only through a style: a
// visibility expression, extension members, `layer_clone_ref` and
// `layer_bind_registry`, on style data that another reference holds.
@(test)
port__layer__shared_style_data_is_copied_by_each_edit :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := new_layer("line", "line", "source")
	defer layer_destroy(&layer)
	original := layer_clone(&layer)
	defer layer_destroy(&original)

	set(t, &layer, "visibility", `["global-state", "shown"]`)
	testing.expect(t, layer.style != original.style)
	expression := layer_visibility_expression(&layer)
	defer feature_value_destroy(&expression)
	// Parsing asserts that a value of any type is the string it wants.
	expected := parse_json(`["string", ["global-state", "shown"]]`)
	defer serde_json.value_destroy(&expected)
	json := value_to_json(&expression)
	defer serde_json.value_destroy(&json)
	testing.expect(t, serde_json.value_equal(json, expected))
	state: Global_State_Map = value_object_make()
	defer sorted_map_destroy(&state)
	sorted_map_insert(&state, strings.clone("shown"), feature_value_from_string("none"))
	layer_reevaluate_visibility(&layer, &state)
	testing.expect_value(t, layer_visibility(&layer), Visibility_Type.None)
	testing.expect_value(t, layer_visibility(&original), Visibility_Type.Visible)
	invalid := parse_json(`["get", "shown"]`)
	defer serde_json.value_destroy(&invalid)
	convertible := convertible_from_t(&invalid)
	refused, failed := layer_set_property(&layer, "visibility", &convertible, nil).?
	testing.expect(t, failed)
	testing.expect_value(t, refused.message, `visibility expressions may only use the "global-state" expression`)

	layer_set_member(&layer, "test:note", Member_Value{json = feature_value_from_string("one")})
	held := layer.style
	layer_set_member(&layer, "test:note", Member_Value{json = feature_value_from_string("one")})
	testing.expect(t, layer.style == held)
	member := members_json(layer_members(&layer), "test:note")
	testing.expect(t, member != nil && member.(string) == "one")
	testing.expect(t, members_is_empty(layer_members(&original)))

	set(t, &layer, "line-color", `["get", "color"]`)
	set(t, &layer, "line-cap", `"round"`)
	copy_ := layer_clone_ref(&layer, "copy")
	defer layer_destroy(&copy_)
	testing.expect_value(t, layer_id(&copy_), "copy")
	testing.expect_value(t, layer_id(&layer), "line")
	color := layer_property(&copy_, "line-color")
	defer style_property_destroy(&color)
	testing.expect_value(t, color.kind, Kind.Undefined)
	cap_ := layer_property(&copy_, "line-cap")
	defer style_property_destroy(&cap_)
	testing.expect_value(t, cap_.kind, Kind.Constant)
	testing.expect(t, !members_is_empty(layer_members(&copy_)))

	experimental := style_registry_experimental_builtins()
	defer support.arc_release(experimental)
	testing.expect(t, layer_bind_registry(&copy_, experimental) == nil)
	plain := style_registry_with_builtins()
	defer support.arc_release(plain)
	err := layer_bind_registry(&copy_, plain)
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, err.message, "layer 'copy' was built with experimental style features enabled")
	}

	b := strings.builder_make(context.temp_allocator)
	erased_layer_style_debug_format(&b, layer.style)
	testing.expect_value(t, strings.to_string(b), `LayerStyle { id: "line", type: "line", .. }`)
	strings.builder_reset(&b)
	layer_style_debug_format(&b, style_of(Line, &original))
	testing.expect(
		t,
		strings.has_prefix(
			strings.to_string(b),
			`LayerStyle { type: "line", base: LayerBase { visibility_expression: None, id: "line", source: "source", source_layer: "", filter: `,
		),
	)
}
