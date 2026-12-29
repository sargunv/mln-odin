#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Groups `layers` by their layout keys without feature transforms. Free the
// result with `group_map_destroy`.
group_layers :: proc(layers: []^Erased_Evaluated_Layer) -> Group_Map {
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	return group_layers_with_transforms(layers, &transforms)
}

// A filter of its own, which shares no expression with another. Free it with
// `mln_style.filter_destroy`.
filter :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Filter {
	value, json_err := serde_json.from_str(json_)
	defer serde_json.value_destroy(&value)
	testing.expectf(t, json_err == nil, "%s: %v", json_, json_err, loc = loc)
	convertible := mln_style.convertible_from_t(&value)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	error: mln_style.Convertible_Error
	defer mln_style.convertible_error_destroy(&error)
	converted, ok := mln_style.convert_filter(&convertible, functions, &error)
	testing.expectf(t, ok, "filter %s: %s", json_, error.message, loc = loc)
	return converted
}

// A layer `id` of the layer type `type`, of `source_layer` in "source", without
// a filter where `filter_` is nil. A new strong reference; release it with
// `erased_evaluated_layer_release`.
layer :: proc(
	t: ^testing.T,
	type: ^Layer_Type($L, $S, $I, $T),
	id: string,
	source_layer: string,
	filter_: ^mln_style.Filter,
	loc := #caller_location,
) -> ^Erased_Evaluated_Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	style_layer, err := mln_style.layer_make(registry_.style, type.style.INFO.name, id, "source")
	defer mln_style.layer_destroy(&style_layer)
	testing.expectf(t, err == nil, "the layer %s", id, loc = loc)
	mln_style.layer_set_source_layer(&style_layer, source_layer)
	if filter_ != nil {
		mln_style.layer_set_filter(&style_layer, filter_)
	}
	recovered := mln_style.layer_style_recover(S, style_layer.style)
	testing.expectf(t, recovered != nil, "the layer %s is of another type", id, loc = loc)
	return &evaluated_layer_create(recovered, layer_type_entry(type)).erased_evaluated_layer
}

circle :: proc(
	t: ^testing.T,
	id: string,
	source_layer: string,
	filter_: ^mln_style.Filter,
	loc := #caller_location,
) -> ^Erased_Evaluated_Layer {
	return layer(t, &test_circle_features_type, id, source_layer, filter_, loc)
}

// The ids of each group's layers, in temp memory; the ids are borrowed from the
// layers.
ids :: proc(groups: ^Group_Map) -> [][]string {
	result := make([][]string, len(groups), context.temp_allocator)
	for &group, g in groups {
		names := make([]string, len(group.layers), context.temp_allocator)
		for l, i in group.layers {
			names[i] = mln_style.erased_layer_style_base(erased_evaluated_layer_style(l)).id
		}
		result[g] = names
	}
	return result
}

// The grouping by comparing each key with every group's, in order.
grouped_by_comparison :: proc(layers: []^Erased_Evaluated_Layer) -> [][]string {
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	groups := make(Group_Map)
	defer group_map_destroy(&groups)
	next_layer: for l in layers {
		style_ := erased_evaluated_layer_shared_style(l)
		defer mln_style.erased_layer_style_release(style_)
		key := create_group_key(style_, &transforms)
		for &group in groups {
			if layout_group_key_equal(&key, &group.key) {
				append(&group.layers, erased_evaluated_layer_retain(l))
				layout_group_key_destroy(&key)
				continue next_layer
			}
		}
		append(
			&groups,
			Group_Map_Group {
				key = key,
				layers = slice.clone_to_dynamic([]^Erased_Evaluated_Layer{erased_evaluated_layer_retain(l)}),
			},
		)
	}
	return ids(&groups)
}

// The ids of the layers of each group of `layers`.
grouped_ids :: proc(layers: []^Erased_Evaluated_Layer) -> [][]string {
	groups := group_layers(layers)
	defer group_map_destroy(&groups)
	return ids(&groups)
}

release_layers :: proc(layers: []^Erased_Evaluated_Layer) {
	for l in layers {
		erased_evaluated_layer_release(l)
	}
}

// Expects the same groups of the same ids.
expect_groups :: proc(t: ^testing.T, groups, expected: [][]string, loc := #caller_location) {
	equal := len(groups) == len(expected)
	for i in 0 ..< min(len(groups), len(expected)) {
		equal = equal && slice.equal(groups[i], expected[i])
	}
	testing.expectf(t, equal, "%v != %v", groups, expected, loc = loc)
}

// Layers group by their keys in the order of their groups' first
// layers, as comparing each key with every group's does.
@(test)
layer__group_by_layout__tests__groups_as_comparison_does_in_first_appearance_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	motorway := filter(t, `["==", ["get", "class"], "motorway"]`)
	defer mln_style.filter_destroy(&motorway)
	primary := filter(t, `["==", ["get", "class"], "primary"]`)
	defer mln_style.filter_destroy(&primary)
	// An equal filter that isn't shared.
	not_shared := filter(t, `["==", ["get", "class"], "motorway"]`)
	defer mln_style.filter_destroy(&not_shared)
	layers := [?]^Erased_Evaluated_Layer {
		circle(t, "a", "roads", &motorway),
		circle(t, "b", "roads", &primary),
		circle(t, "c", "roads", &motorway),
		circle(t, "d", "roads", nil),
		circle(t, "e", "water", &motorway),
		layer(t, &test_fill_features_type, "f", "roads", &motorway),
		circle(t, "g", "roads", &primary),
		circle(t, "h", "roads", nil),
		circle(t, "i", "roads", &not_shared),
	}
	defer release_layers(layers[:])
	groups := grouped_ids(layers[:])
	expect_groups(t, groups, {{"a", "c", "i"}, {"b", "g"}, {"d", "h"}, {"e"}, {"f"}})
	expect_groups(t, groups, grouped_by_comparison(layers[:]))
}

// Equal filters group whether or not they share their expressions, both
// where the layout ignores the filter and where it doesn't.
@(test)
layer__group_by_layout__tests__groups_equal_filters_that_are_not_shared :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(
		t: ^testing.T,
		new_layer: proc(t: ^testing.T, id, json_: string) -> ^Erased_Evaluated_Layer,
		loc := #caller_location,
	) {
		layers := [?]^Erased_Evaluated_Layer {
			new_layer(t, "a", `["==", ["get", "rank"], 0]`),
			new_layer(t, "b", `["==", ["get", "rank"], 1]`),
			new_layer(t, "c", `["==", ["get", "rank"], -0.0]`),
			// A `let` compares its bindings too.
			new_layer(t, "d", `["let", "x", 1, ["==", ["get", "rank"], 2]]`),
			new_layer(t, "e", `["let", "x", 2, ["==", ["get", "rank"], 2]]`),
			new_layer(t, "f", `["==", ["get", "rank"], 2]`),
			new_layer(t, "g", `["==", ["get", "rank"], 1]`),
		}
		defer release_layers(layers[:])
		groups := grouped_ids(layers[:])
		expect_groups(t, groups, {{"a", "c"}, {"b", "g"}, {"d"}, {"e"}, {"f"}}, loc)
		expect_groups(t, groups, grouped_by_comparison(layers[:]), loc)
	}
	check(t, proc(t: ^testing.T, id, json_: string) -> ^Erased_Evaluated_Layer {
		own := filter(t, json_)
		defer mln_style.filter_destroy(&own)
		return layer(t, &test_raster_type, id, "", &own)
	})
	check(t, proc(t: ^testing.T, id, json_: string) -> ^Erased_Evaluated_Layer {
		own := filter(t, json_)
		defer mln_style.filter_destroy(&own)
		return circle(t, id, "roads", &own)
	})
}

// Filters that differ only in a final literal, as a style that splits
// a source's features among many layers has.
@(test)
layer__group_by_layout__tests__groups_many_filters_as_comparison_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	filters: [50]mln_style.Filter
	for &f, i in filters {
		f = filter(t, fmt.tprintf(`["==", ["%%", ["number", ["id"]], 50], %d]`, i))
	}
	defer for &f in filters {
		mln_style.filter_destroy(&f)
	}
	layers: [200]^Erased_Evaluated_Layer
	for &l, i in layers {
		l = circle(t, fmt.tprintf("layer-%d", i), "points", &filters[i % 50])
	}
	defer release_layers(layers[:])
	groups := grouped_ids(layers[:])
	testing.expect_value(t, len(groups), 50)
	expect_groups(t, groups, grouped_by_comparison(layers[:]))
	// Each group's key hashes apart from the others.
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	hashes := make(map[u64]struct{})
	defer delete(hashes)
	for l in layers {
		style_ := erased_evaluated_layer_shared_style(l)
		defer mln_style.erased_layer_style_release(style_)
		key := create_group_key(style_, &transforms)
		defer layout_group_key_destroy(&key)
		hashes[key.hash] = {}
	}
	testing.expect_value(t, len(hashes), 50)
}

// Each part of a layer's group key tells it apart from another's, and both zeros of
// a zoom, and equal filters that aren't shared, hash and compare alike.
@(test)
port__layer__group_by_layout__a_key_differs_by_each_of_its_parts :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := [?]^mln_style.Erased_Style_Layer_Type {
		mln_style.style_entry(&mln_style.circle_style_layer_type),
		mln_style.style_entry(&mln_style.line_style_layer_type),
	}
	style_registry := mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {})
	defer mln_style.style_registry_destroy(&style_registry)
	Case :: struct {
		kind, source, source_layer, filter: string,
		min_zoom:                           f64,
		same:                               bool,
	}
	motorway := `["==", ["get", "class"], "motorway"]`
	cases := [?]Case {
		{"circle", "source", "roads", motorway, 0, true},
		{"circle", "source", "roads", motorway, -0.0, true},
		{"circle", "source", "roads", motorway, 1, false},
		{"circle", "source", "roads", "", 0, false},
		{"circle", "source", "roads", `["==", ["get", "class"], "primary"]`, 0, false},
		{"circle", "source", "water", motorway, 0, false},
		{"circle", "other", "roads", motorway, 0, false},
		{"line", "source", "roads", motorway, 0, false},
	}
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	key_of :: proc(
		t: ^testing.T,
		style_registry: ^mln_style.Style_Registry,
		c_: Case,
		transforms: ^Source_Transforms,
	) -> Layout_Group_Key {
		style_layer, err := mln_style.layer_make(style_registry, c_.kind, "id", c_.source)
		defer mln_style.layer_destroy(&style_layer)
		testing.expect(t, err == nil, c_.kind)
		mln_style.layer_set_source_layer(&style_layer, c_.source_layer)
		mln_style.layer_set_min_zoom(&style_layer, c_.min_zoom)
		if c_.filter != "" {
			own := filter(t, c_.filter)
			defer mln_style.filter_destroy(&own)
			mln_style.layer_set_filter(&style_layer, &own)
		}
		return create_group_key(style_layer.style, transforms)
	}
	first := key_of(t, &style_registry, cases[0], &transforms)
	defer layout_group_key_destroy(&first)
	for c_, i in cases {
		key := key_of(t, &style_registry, c_, &transforms)
		defer layout_group_key_destroy(&key)
		testing.expectf(t, layout_group_key_equal(&key, &first) == c_.same, "case %d", i)
		testing.expectf(t, layout_group_key_equal(&first, &key) == c_.same, "case %d", i)
		testing.expectf(t, (key.hash == first.hash) == c_.same, "the hash of case %d", i)
	}
}

// A transformer that does nothing, for its name.
Named_Transform :: struct {
	using arc:           support.Arc,
	feature_transformer: Feature_Transformer,
}

@(rodata)
named_transform_vtable := Feature_Transformer_VTable {
	name = proc(self: ^Feature_Transformer) -> string {return "test.named"},
	plan = proc(self: ^Feature_Transformer, style: ^mln_style.Style, plan: ^Transform_Planner) {},
	transform = proc(self: ^Feature_Transformer, cx: ^Transform_Context, out: ^Transform_Edits) -> mln_style.Error {
		return nil
	},
}

// Of layers that lay no geometry out, the key alone tells the sources and
// visibilities apart; a chain of transforms and the greatest zoom do too, and a
// change that lays a layer out again in one direction only.
@(test)
port__layer__group_by_layout__a_key_differs_where_the_layouts_do_not :: proc(t: ^testing.T) {
	testkit.begin(t)
	types := [?]^mln_style.Erased_Style_Layer_Type {
		mln_style.style_entry(&mln_style.circle_style_layer_type),
		mln_style.style_entry(&mln_style.fill_style_layer_type),
		mln_style.style_entry(&mln_style.raster_style_layer_type),
	}
	style_registry := mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {})
	defer mln_style.style_registry_destroy(&style_registry)

	// Layers "a" and "same" have equal chains, "other" another configuration.
	transforms := source_transforms_default()
	defer source_transforms_destroy(&transforms)
	for id, i in ([3]string{"a", "same", "other"}) {
		named := support.arc_create(Named_Transform{})
		named.feature_transformer = {
			owner  = &named.arc,
			vtable = &named_transform_vtable,
		}
		chain := slice.clone_to_dynamic(
			[]Attached_Transform {
				{
					transformer = &named.feature_transformer,
					config = support.shared_slice_create([]u8{1 if i < 2 else 2}),
					empty_aux = .Run,
				},
			},
		)
		mln_style.sorted_map_insert(
			&transforms.by_layer,
			strings.clone(id),
			support.shared_slice_from_dynamic(chain, attached_transform_destroy),
		)
	}

	key_of :: proc(
		t: ^testing.T,
		style_registry: ^mln_style.Style_Registry,
		json_: string,
		transforms: ^Source_Transforms,
	) -> Layout_Group_Key {
		value, json_err := serde_json.from_str(json_)
		defer serde_json.value_destroy(&value)
		convertible := mln_style.convertible_from_t(&value)
		error: mln_style.Convertible_Error
		defer mln_style.convertible_error_destroy(&error)
		style_layer, ok := mln_style.convert_layer(style_registry, &convertible, &error)
		defer mln_style.layer_destroy(&style_layer)
		testing.expectf(t, json_err == nil && ok, "%s: %s", json_, error.message)
		return create_group_key(style_layer.style, transforms)
	}
	Case :: struct {
		a, b:      string,
		same:      bool,
		// Whether the hashes tell the keys apart, as they do all but the styles'
		// own values.
		same_hash: bool,
	}
	cases := [?]Case {
		{
			`{"id": "x", "type": "raster", "source": "s"}`,
			`{"id": "y", "type": "raster", "source": "s", "paint": {"raster-opacity": 0.5}}`,
			true,
			true,
		},
		{
			`{"id": "x", "type": "raster", "source": "s"}`,
			`{"id": "y", "type": "raster", "source": "other"}`,
			false,
			false,
		},
		{
			`{"id": "x", "type": "raster", "source": "s"}`,
			`{"id": "y", "type": "raster", "source": "s", "layout": {"visibility": "none"}}`,
			false,
			false,
		},
		{
			`{"id": "x", "type": "raster", "source": "s"}`,
			`{"id": "y", "type": "raster", "source": "s", "maxzoom": 12}`,
			false,
			false,
		},
		{
			`{"id": "x", "type": "raster", "source": "s", "source-layer": "roads"}`,
			`{"id": "y", "type": "raster", "source": "s", "source-layer": "water"}`,
			false,
			false,
		},
		{
			`{"id": "a", "type": "raster", "source": "s"}`,
			`{"id": "same", "type": "raster", "source": "s"}`,
			true,
			true,
		},
		{
			`{"id": "a", "type": "raster", "source": "s"}`,
			`{"id": "other", "type": "raster", "source": "s"}`,
			false,
			false,
		},
		{`{"id": "a", "type": "raster", "source": "s"}`, `{"id": "x", "type": "raster", "source": "s"}`, false, false},
		// Rounding a fill's corners lays it out again; ending it doesn't.
		{
			`{"id": "x", "type": "fill", "source": "s"}`,
			`{"id": "y", "type": "fill", "source": "s", "paint": {"fill-rounded-corner-distance": 4}}`,
			false,
			true,
		},
	}
	for c, i in cases {
		first := key_of(t, &style_registry, c.a, &transforms)
		defer layout_group_key_destroy(&first)
		second := key_of(t, &style_registry, c.b, &transforms)
		defer layout_group_key_destroy(&second)
		testing.expectf(t, layout_group_key_equal(&first, &second) == c.same, "case %d", i)
		testing.expectf(t, layout_group_key_equal(&second, &first) == c.same, "case %d, turned", i)
		testing.expectf(t, (first.hash == second.hash) == c.same_hash, "the hash of case %d", i)
	}
}

@(test)
port__layer__group_by_layout__a_map_takes_its_entries_without_growing :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, map_slots(0), 0)
	for count in 1 ..= 100 {
		made := make(map[int]int, map_slots(count))
		defer delete(made)
		slots := cap(made)
		for key in 0 ..< count {
			made[key] = key
		}
		testing.expectf(t, cap(made) == slots, "%d entries: %d slots, then %d", count, slots, cap(made))
	}
}
