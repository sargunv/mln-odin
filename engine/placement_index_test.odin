#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Free it with `indexed_subfeature_destroy`.
feature :: proc() -> Indexed_Subfeature {
	return Indexed_Subfeature {
		index = 0,
		source_layer_name = support.shared_string_create(""),
		bucket_leader_id = support.shared_string_create(""),
		sort_index = 0,
		bucket_instance_id = 0,
		collision_group_id = 0,
		overlap_mode = .Never,
		stands_at = nil,
	}
}

collision_index :: proc() -> Collision_Index {
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	return collision_index_make(&state.view, .Static)
}

insert :: proc(index: ^Collision_Index, overlap: Overlap, group: Collision_Group) {
	projected := []Maybe(Shape){Shape(Grid_Aabb{min = {100, 100}, max = {200, 200}})}
	feature_ := feature()
	defer indexed_subfeature_destroy(&feature_)
	item := Item {
		feature          = &feature_,
		record           = 1,
		overlap          = overlap,
		ignore_placement = false,
		stands_at        = nil,
	}
	collision_index_insert(index, projected, &item, group)
}

collides :: proc(index: ^Collision_Index, overlap: Overlap, group: Collision_Group) -> bool {
	projected: Shape = Grid_Aabb {
		min = {150, 150},
		max = {250, 250},
	}
	return collision_index_collides(index, &projected, overlap, group)
}

ALL :: COLLISION_GROUP_ALL

@(test)
placement__index__tests__modes_collide_with_a_never_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := collision_index()
	defer collision_index_destroy(&index)
	insert(&index, .Never, ALL)
	testing.expect(t, collides(&index, .Never, ALL))
	testing.expect(t, !collides(&index, .Always, ALL))
	testing.expect(t, collides(&index, .Cooperative, ALL))
}

@(test)
placement__index__tests__only_never_collides_with_an_overlapping_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	for placed in ([]Overlap{.Always, .Cooperative}) {
		index := collision_index()
		defer collision_index_destroy(&index)
		insert(&index, placed, ALL)
		testing.expectf(t, collides(&index, .Never, ALL), "never over %v", placed)
		testing.expectf(t, !collides(&index, .Always, ALL), "always over %v", placed)
		testing.expectf(t, !collides(&index, .Cooperative, ALL), "cooperative over %v", placed)
	}
}

// A layer of `groups`: its source and the groups it sets, nil for none.
Groups_Layer :: struct {
	source: string,
	groups: Maybe([]string),
}

// The groups of layers on `source` that set `named`, top to bottom,
// and which of them collide. Free the list with `delete` and the collisions
// with `collisions_destroy`.
groups :: proc(cross_source_collisions: bool, layers: []Groups_Layer) -> ([dynamic]Collision_Group, Collisions) {
	groups := collision_groups_make(cross_source_collisions)
	defer collision_groups_destroy(&groups)
	layer_groups := make([dynamic]Collision_Group)
	for layer in layers {
		append(&layer_groups, collision_groups_get(&groups, layer.source, layer.groups))
	}
	collisions := collisions_default()
	collision_groups_collisions(&groups, &collisions)
	return layer_groups, collisions
}

// Whether a shape of `later` collides with one of `earlier` placed
// before it, both placed with `overlap`, as `collisions` says.
group_collides :: proc(collisions: ^Collisions, overlap: Overlap, earlier, later: Collision_Group) -> bool {
	index := collision_index()
	defer collision_index_destroy(&index)
	collision_index_set_collisions(&index, collisions)
	insert(&index, .Never, earlier)
	return collides(&index, overlap, later)
}

@(test)
placement__index__tests__layers_collide_where_they_share_a_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers, collisions := groups(
		true,
		{{"a", []string{"pins"}}, {"a", []string{"labels"}}, {"a", []string{"labels", "pins"}}, {"a", []string{}}},
	)
	defer delete(layers)
	defer collisions_destroy(&collisions)
	if !testing.expect(t, len(layers) == 4, "four layers") {
		return
	}
	pins, labels, both, none := layers[0], layers[1], layers[2], layers[3]
	for overlap in ([]Overlap{.Never, .Cooperative}) {
		testing.expectf(t, group_collides(&collisions, overlap, pins, pins), "%v", overlap)
		testing.expectf(t, !group_collides(&collisions, overlap, pins, labels), "%v", overlap)
		testing.expectf(
			t,
			group_collides(&collisions, overlap, pins, both) &&
			group_collides(&collisions, overlap, both, pins) &&
			group_collides(&collisions, overlap, labels, both),
			"%v",
			overlap,
		)
		testing.expectf(
			t,
			!group_collides(&collisions, overlap, none, none) &&
			!group_collides(&collisions, overlap, both, none) &&
			!group_collides(&collisions, overlap, none, both),
			"%v",
			overlap,
		)
	}
}

@(test)
placement__index__tests__layers_that_set_no_groups_share_one_or_one_per_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	unset := []Groups_Layer{{"a", nil}, {"b", nil}, {"a", nil}}
	{
		layers, collisions := groups(true, unset)
		defer delete(layers)
		defer collisions_destroy(&collisions)
		testing.expect(
			t,
			group_collides(&collisions, .Never, layers[0], layers[1]) &&
			group_collides(&collisions, .Never, layers[0], layers[2]),
		)
	}

	layers, collisions := groups(false, unset)
	defer delete(layers)
	defer collisions_destroy(&collisions)
	testing.expect(t, group_collides(&collisions, .Never, layers[0], layers[2]))
	testing.expect(t, !group_collides(&collisions, .Never, layers[0], layers[1]))
}

// A layer's names are other groups than the one of the layers that
// set none, whatever it is named after, except `"default"`.
@(test)
placement__index__tests__a_named_group_is_not_the_group_of_layers_that_set_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers, collisions := groups(false, {{"a", nil}, {"b", []string{"a"}}, {"a", []string{"a"}}})
	defer delete(layers)
	defer collisions_destroy(&collisions)
	testing.expect(t, !group_collides(&collisions, .Never, layers[0], layers[1]))
	testing.expect(t, group_collides(&collisions, .Never, layers[1], layers[2]), "named groups cross sources")
}

@(test)
placement__index__tests__default_group_name_matches_omitting_the_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		layers, collisions := groups(
			true,
			{
				{"a", nil},
				{"a", []string{"default"}},
				{"b", []string{"default"}},
				{"a", []string{"default", "pins"}},
				{"b", []string{"pins"}},
				{"a", []string{"labels"}},
				{"a", []string{}},
			},
		)
		defer delete(layers)
		defer collisions_destroy(&collisions)
		if !testing.expect(t, len(layers) == 7, "seven layers") {
			return
		}
		unset_a, default_a, default_b, both := layers[0], layers[1], layers[2], layers[3]
		pins_b, labels_a, none := layers[4], layers[5], layers[6]
		testing.expect_value(t, unset_a, default_a)
		testing.expect_value(t, unset_a, default_b)
		testing.expect(t, group_collides(&collisions, .Never, unset_a, default_b))
		testing.expect(
			t,
			group_collides(&collisions, .Never, both, unset_a) && group_collides(&collisions, .Never, both, pins_b),
		)
		testing.expect(
			t,
			!group_collides(&collisions, .Never, both, labels_a) &&
			!group_collides(&collisions, .Never, both, none) &&
			!group_collides(&collisions, .Never, none, none),
		)
	}

	// Without cross-source collisions, `"default"` stays scoped to its source while named groups cross sources.
	layers, collisions := groups(
		false,
		{
			{"a", nil},
			{"a", []string{"default"}},
			{"b", nil},
			{"b", []string{"default"}},
			{"a", []string{"default", "pins"}},
			{"b", []string{"pins"}},
		},
	)
	defer delete(layers)
	defer collisions_destroy(&collisions)
	if !testing.expect(t, len(layers) == 6, "six layers") {
		return
	}
	unset_a, default_a, unset_b := layers[0], layers[1], layers[2]
	default_b, both_a, pins_b := layers[3], layers[4], layers[5]
	testing.expect_value(t, unset_a, default_a)
	testing.expect_value(t, unset_b, default_b)
	testing.expect(
		t,
		group_collides(&collisions, .Never, unset_a, default_a) &&
		group_collides(&collisions, .Never, unset_b, default_b),
	)
	testing.expect(
		t,
		!group_collides(&collisions, .Never, default_a, default_b) &&
		!group_collides(&collisions, .Never, unset_a, default_b),
	)
	testing.expect(
		t,
		group_collides(&collisions, .Never, both_a, unset_a) && group_collides(&collisions, .Never, both_a, pins_b),
	)
	testing.expect(
		t,
		!group_collides(&collisions, .Never, both_a, unset_b) &&
		!group_collides(&collisions, .Never, both_a, default_b),
	)
}

// More groups than a word of the index's rows holds.
@(test)
placement__index__tests__many_groups_collide_only_with_themselves :: proc(t: ^testing.T) {
	testkit.begin(t)
	names: [130][1]string
	named: [130]Groups_Layer
	for i in 0 ..< len(names) {
		names[i] = {fmt.tprintf("%d", i)}
		named[i] = {"a", names[i][:]}
	}
	layers, collisions := groups(true, named[:])
	defer delete(layers)
	defer collisions_destroy(&collisions)
	for pair in ([][2]int{{0, 0}, {0, 64}, {64, 64}, {64, 129}, {129, 129}, {129, 0}}) {
		earlier, later := pair[0], pair[1]
		testing.expectf(
			t,
			group_collides(&collisions, .Never, layers[earlier], layers[later]) == (earlier == later),
			"%d then %d",
			earlier,
			later,
		)
	}
}

// Frees what `collision_index_query_rendered` found.
rendered_destroy :: proc(found: ^map[u32][dynamic]Indexed_Subfeature) {
	for _, &features in found {
		support.destroy_list(&features, indexed_subfeature_destroy)
	}
	delete(found^)
	found^ = nil
}

// The indexes of the features found of `record`, in temp memory; not `ok` when
// it has none.
indexes_of :: proc(found: map[u32][dynamic]Indexed_Subfeature, record: u32) -> (indexes: []int, ok: bool) {
	features := found[record] or_return
	indexes = make([]int, len(features), context.temp_allocator)
	for feature_, i in features {
		indexes[i] = feature_.index
	}
	return indexes, true
}

@(test)
placement__index__tests__multi_shape_insert_shares_one_feature_entry_and_queries_both_grids :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := collision_index()
	defer collision_index_destroy(&index)
	f1 := feature()
	defer indexed_subfeature_destroy(&f1)
	f1.index = 7
	shapes := []Maybe(Shape) {
		Shape(Shape_Circle{center = {150, 150}, radius = 10}),
		nil,
		Shape(Shape_Circle{center = {180, 150}, radius = 10}),
	}
	collision_index_insert(
		&index,
		shapes,
		&Item{feature = &f1, record = 1, overlap = .Never, ignore_placement = false, stands_at = nil},
		ALL,
	)
	testing.expect_value(t, len(index.features), 1)

	f2 := feature()
	defer indexed_subfeature_destroy(&f2)
	f2.index = 9
	ignored := []Maybe(Shape){Shape(Grid_Aabb{min = {145, 145}, max = {155, 155}})}
	collision_index_insert(
		&index,
		ignored,
		&Item{feature = &f2, record = 2, overlap = .Never, ignore_placement = true, stands_at = nil},
		ALL,
	)
	testing.expect_value(t, len(index.features), 2)

	pad := f64(index.viewport_padding)
	query := []Screen_Coordinate {
		{140 - pad, 140 - pad},
		{190 - pad, 140 - pad},
		{190 - pad, 160 - pad},
		{140 - pad, 160 - pad},
	}
	found := collision_index_query_rendered(&index, query, proc(_: ^Indexed_Subfeature) -> bool {return true})
	defer rendered_destroy(&found)
	first, has_first := indexes_of(found, 1)
	testing.expect(t, has_first && slice.equal(first, []int{7}))
	second, has_second := indexes_of(found, 2)
	testing.expect(t, has_second && slice.equal(second, []int{9}))
}

// A query returns the feature with what it was inserted with, not what the
// lent feature had.
@(test)
port__placement__index__an_inserted_feature_keeps_its_placement :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := collision_index()
	defer collision_index_destroy(&index)
	feature_ := feature()
	defer indexed_subfeature_destroy(&feature_)
	feature_.index = 5
	feature_.sort_index = 6
	feature_.stands_at = Indexed_Subfeature_Stands_At{{8, 9}, 10}
	shapes := []Maybe(Shape){nil, Shape(Grid_Aabb{min = {100, 100}, max = {200, 200}})}
	item := Item {
		feature   = &feature_,
		record    = 3,
		overlap   = .Cooperative,
		stands_at = Item_Stands_At{{1, 2}, 3},
	}
	collision_index_insert(&index, shapes, &item, Collision_Group(4))
	item.record = 7
	item.overlap = .Always
	item.stands_at = nil
	item.ignore_placement = true
	collision_index_insert(&index, shapes, &item, ALL)

	query := []Screen_Coordinate{{0, 0}, {200, 0}, {200, 200}, {0, 200}}
	found := collision_index_query_rendered(&index, query, proc(_: ^Indexed_Subfeature) -> bool {return true})
	defer rendered_destroy(&found)
	if !testing.expect(t, len(found) == 2 && len(found[3]) == 1 && len(found[7]) == 1) {
		return
	}
	placed := found[3][0]
	testing.expect_value(t, placed.index, 5)
	testing.expect_value(t, placed.sort_index, 6)
	testing.expect_value(t, placed.collision_group_id, 4)
	testing.expect_value(t, placed.overlap_mode, Overlap.Cooperative)
	testing.expect_value(t, placed.stands_at, Indexed_Subfeature_Stands_At{{1, 2}, 3})
	ignored := found[7][0]
	testing.expect_value(t, ignored.collision_group_id, 0)
	testing.expect_value(t, ignored.overlap_mode, Overlap.Always)
	testing.expect_value(t, ignored.stands_at, nil)
	// Later shapes don't collide with the ignored one.
	testing.expect(t, !collides(&index, .Cooperative, ALL))
	testing.expect(t, collides(&index, .Never, ALL))
}

// An index that reuses another's grids is one that `collision_index_make`
// makes, whatever the other was of.
@(test)
port__placement__index__a_reused_index_is_as_a_new_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {300, 40})
	view := &state.view

	previous := collision_index()
	insert(&previous, .Never, ALL)
	previous.collisions.stride = 1
	append(&previous.collisions.bits, 0)
	index := collision_index_reusing(view, .Tile, previous)
	defer collision_index_destroy(&index)
	fresh := collision_index_make(view, .Tile)
	defer collision_index_destroy(&fresh)

	testing.expect_value(t, view_size(&index.view), {300, 40})
	testing.expect_value(t, index.size, [2]f64{300, 40})
	testing.expect_value(t, index.viewport_padding, 1024)
	testing.expect_value(t, index.screen_right_boundary, 1324)
	testing.expect_value(t, index.screen_bottom_boundary, 1064)
	testing.expect_value(t, index.grid_right_boundary, 2348)
	testing.expect_value(t, index.grid_bottom_boundary, 2088)
	testing.expect(t, collisions_equal(&index.collisions, &fresh.collisions))
	testing.expect(t, grid_is_empty(&index.collision_grid) && grid_is_empty(&index.ignored_grid))
	testing.expect_value(t, index.collision_grid.size, fresh.collision_grid.size)
	testing.expect_value(t, index.collision_grid.columns, fresh.collision_grid.columns)
	testing.expect_value(t, index.collision_grid.rows, fresh.collision_grid.rows)
	testing.expect_value(t, index.collision_grid.scale, fresh.collision_grid.scale)
	testing.expect_value(t, index.ignored_grid.size, fresh.ignored_grid.size)
	insert(&index, .Never, ALL)
	testing.expect(t, collides(&index, .Never, ALL))
}

@(test)
port__placement__index__bounds_at_the_edges_of_the_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The viewport is 512 pixels wide and high, padded by 100.
	index := collision_index()
	defer collision_index_destroy(&index)
	Case :: struct {
		bounds:            Grid_Aabb,
		offscreen, inside: bool,
	}
	cases := [?]Case {
		{{{0, 200}, {100, 300}}, false, true},
		{{{0, 200}, {99, 300}}, true, true},
		{{{611, 200}, {700, 300}}, false, true},
		{{{612, 200}, {700, 300}}, true, true},
		{{{200, 0}, {300, 100}}, false, true},
		{{{200, 0}, {300, 99}}, true, true},
		{{{200, 611}, {300, 700}}, false, true},
		{{{200, 612}, {300, 700}}, true, true},
		{{{-10, 200}, {0, 300}}, true, true},
		{{{-10, 200}, {-1, 300}}, true, false},
		{{{711, 200}, {800, 300}}, true, true},
		{{{712, 200}, {800, 300}}, true, false},
		{{{200, -10}, {300, 0}}, true, true},
		{{{200, -10}, {300, -1}}, true, false},
		{{{200, 711}, {300, 800}}, true, true},
		{{{200, 712}, {300, 800}}, true, false},
	}
	for c_ in cases {
		bounds := c_.bounds
		testing.expectf(t, collision_index_is_offscreen(&index, &bounds) == c_.offscreen, "%v offscreen", bounds)
		testing.expectf(t, collision_index_is_inside_grid(&index, &bounds) == c_.inside, "%v in the grid", bounds)
	}
}

// Which groups collide, as sets of names give it: none where all do.
@(test)
port__placement__index__collisions_are_compared_and_copied_by_their_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	groups := collision_groups_make(true)
	defer collision_groups_destroy(&groups)
	collisions := collisions_default()
	defer collisions_destroy(&collisions)
	all := collisions_default()
	defer collisions_destroy(&all)

	pins := collision_groups_get(&groups, "a", []string{"pins", "labels", "pins"})
	// The order of the names, and a name set twice, don't matter.
	testing.expect_value(t, collision_groups_get(&groups, "b", []string{"labels", "pins"}), pins)
	collision_groups_collisions(&groups, &collisions)
	testing.expect(t, collisions_equal(&collisions, &all))

	testing.expect_value(t, collision_groups_get(&groups, "a", nil), Collision_Group(1))
	collision_groups_collisions(&groups, &collisions)
	testing.expect(t, !collisions_equal(&collisions, &all))
	testing.expect_value(t, collisions.stride, 1)
	testing.expect(t, slice.equal(collisions.bits[:], []u64{0b01, 0b10}))
	copy_ := collisions_clone(&collisions)
	defer collisions_destroy(&copy_)
	testing.expect(t, collisions_equal(&copy_, &collisions))
	copy_.bits[1] = 0b11
	testing.expect(t, !collisions_equal(&copy_, &collisions))
	testing.expect_value(t, collisions.bits[1], 0b10)
}

// A group's bit is any of the 64 of its word.
@(test)
port__placement__index__each_bit_of_a_row_is_another_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := collision_index()
	defer collision_index_destroy(&index)
	index.collisions.stride = 1
	for i in uint(0) ..< 64 {
		append(&index.collisions.bits, 1 << i)
	}
	insert(&index, .Never, Collision_Group(33))
	for i in u16(0) ..< 64 {
		testing.expect_value(t, collides(&index, .Never, Collision_Group(i)), i == 33)
	}
	// A group that isn't the placement's collides with all.
	testing.expect(t, collides(&index, .Never, Collision_Group(64)))
}

// `shows` is asked only of the features whose boxes the query touches, not of
// all in its bounding box, and once of a feature it takes.
@(test)
port__placement__index__a_query_asks_only_of_what_it_touches :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := collision_index()
	defer collision_index_destroy(&index)
	feature_ := feature()
	defer indexed_subfeature_destroy(&feature_)
	item := Item {
		feature = &feature_,
		record  = 1,
	}
	// In grid pixels, 100 more than the query's.
	near := []Maybe(Shape) {
		Shape(Grid_Aabb{min = {110, 110}, max = {120, 120}}),
		Shape(Grid_Aabb{min = {130, 110}, max = {140, 120}}),
	}
	collision_index_insert(&index, near, &item, ALL)
	feature_.index = 1
	far := []Maybe(Shape){Shape(Grid_Aabb{min = {180, 180}, max = {190, 190}})}
	collision_index_insert(&index, far, &item, ALL)

	asked := 0
	found := collision_index_query_rendered(
		&index,
		[]Screen_Coordinate{{0, 0}, {100, 0}, {0, 100}},
		proc(feature: ^Indexed_Subfeature, asked: ^int) -> bool {
			asked^ += 1
			return feature.index == 0
		},
		&asked,
	)
	defer rendered_destroy(&found)
	testing.expect_value(t, asked, 1)
	testing.expect_value(t, len(found[1]), 1)
}

// Each id is another, and none is 0, the id of no instance.
@(test)
port__placement__index__bucket_instance_ids_differ :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := next_bucket_instance_id(), next_bucket_instance_id()
	testing.expect(t, first != 0 && second != 0 && first != second)
}

// The names of the features it holds, and the orders of the query data it
// keeps, are references of the index's own: it releases each once, whether it
// is replaced, reused or destroyed.
@(test)
port__placement__index__releases_the_references_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	Retain :: struct {
		order: ^support.Shared_Slice(int),
		calls: int,
	}
	retain :: proc(index: ^Collision_Index, record: u32, env: ^Retain) {
		if !collision_index_retains(index, record) {
			env.calls += 1
			collision_index_retain(
				index,
				record,
				{bucket_instance_id = 1, feature_sort_order = support.arc_clone(env.order)},
			)
		}
	}

	feature_ := feature()
	defer indexed_subfeature_destroy(&feature_)
	first := support.shared_slice_create([]int{1, 0})
	defer support.arc_release(first)
	second := support.shared_slice_create([]int{0, 1})
	defer support.arc_release(second)

	index := collision_index()
	defer collision_index_destroy(&index)
	item := Item {
		feature = &feature_,
		record  = 1,
	}
	shapes := []Maybe(Shape) {
		Shape(Shape_Circle{center = {150, 150}, radius = 10}),
		Shape(Shape_Circle{center = {180, 150}, radius = 10}),
	}
	collision_index_insert(&index, []Maybe(Shape){nil, nil}, &item, ALL)
	testing.expect_value(t, support.arc_strong_count(feature_.source_layer_name), 1)
	collision_index_insert(&index, shapes, &item, ALL)
	testing.expect_value(t, support.arc_strong_count(feature_.source_layer_name), 2)
	testing.expect_value(t, support.arc_strong_count(feature_.bucket_leader_id), 2)

	// The first data retained for a record stays.
	env := Retain {
		order = first,
	}
	retain(&index, 1, &env)
	retain(&index, 1, &env)
	testing.expect_value(t, env.calls, 1)
	testing.expect_value(t, support.arc_strong_count(first), 2)
	data, err := collision_index_query_data(&index, 1)
	testing.expect(t, err == nil && data != nil && data.feature_sort_order == first)
	_, err = collision_index_query_data(&index, 7)
	testing.expect_value(t, err.? or_else "", "no query data of the bucket instance 7")

	collision_index_set_query_order(&index, 7, second)
	testing.expect_value(t, support.arc_strong_count(second), 1)
	collision_index_set_query_order(&index, 1, second)
	testing.expect_value(t, support.arc_strong_count(first), 1)
	testing.expect_value(t, support.arc_strong_count(second), 2)

	view := view_clone(&index.view)
	defer view_destroy(&view)
	previous := index
	index = {}
	index = collision_index_reusing(&view, .Static, previous)
	testing.expect_value(t, len(index.features), 0)
	testing.expect_value(t, support.arc_strong_count(feature_.source_layer_name), 1)
	testing.expect_value(t, support.arc_strong_count(second), 1)

	collision_index_insert(&index, shapes, &item, ALL)
	retain(&index, 1, &env)
	collision_index_set_query_order(&index, 1, nil)
	testing.expect_value(t, support.arc_strong_count(first), 1)
	retain(&index, 2, &env)
	testing.expect_value(t, support.arc_strong_count(first), 2)
	collision_index_destroy(&index)
	testing.expect_value(t, support.arc_strong_count(feature_.source_layer_name), 1)
	testing.expect_value(t, support.arc_strong_count(feature_.bucket_leader_id), 1)
	testing.expect_value(t, support.arc_strong_count(first), 1)
	collision_index_destroy(&index)
}

// The replay oracle's traces (testdata/replay/collision_index.md): each call
// that the oracle's placement made on an index, with its result.
@(test)
port__placement__index__replay_collision_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/replay/collision_index.jsonl")
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	line_number := 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		if err := serde_json.document_parse(&doc, line); err != nil {
			testing.expectf(t, false, "line %d is not JSON", line_number)
			return
		}
		// The first difference ends the test.
		if !replay_trace(t, doc.root, line_number) {
			return
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, 480)
}

// Replays the trace of one line on a new index.
replay_trace :: proc(t: ^testing.T, trace: serde_json.Value, line_number: int) -> bool {
	at := fmt.tprintf("line %d (%s)", line_number, replay_string(replay_member(trace, "test")))
	input := replay_member(trace, "in")
	made := replay_member(input, "index")
	map_mode: Map_Mode
	switch mode := replay_string(replay_member(made, "map_mode")); mode {
	case "Continuous":
		map_mode = .Continuous
	case "Static":
		map_mode = .Static
	case "Tile":
		map_mode = .Tile
	case:
		return testing.expectf(t, false, "%s: map mode %s", at, mode)
	}
	view := replay_view(replay_member(made, "view"))
	defer view_destroy(&view)
	index := collision_index_reusing(&view, map_mode, nil)
	defer collision_index_destroy(&index)

	padding := f32(replay_number(replay_member(made, "viewport_padding")))
	found_padding := index.viewport_padding
	testing.expectf(t, found_padding == padding, "%s: padding %v, not %v", at, found_padding, padding) or_return
	size := replay_pair(replay_member(made, "size"))
	testing.expectf(t, index.size == size, "%s: size %v, not %v", at, index.size, size) or_return

	ops := replay_array(replay_member(input, "ops"))
	results := replay_array(replay_member(trace, "out"))
	testing.expectf(t, len(ops) == len(results), "%s: %d ops, %d results", at, len(ops), len(results)) or_return
	for op, i in ops {
		replay_op(t, &index, op, results[i], fmt.tprintf("%s, op %d", at, i)) or_return
	}
	return true
}

// Applies `op` to `index` and compares its result.
replay_op :: proc(t: ^testing.T, index: ^Collision_Index, op, result: serde_json.Value, at: string) -> bool {
	switch name := replay_string(replay_member(op, "op")); name {
	case "set_collisions":
		collisions := collisions_default()
		defer collisions_destroy(&collisions)
		collisions.stride = replay_int(replay_member(op, "stride"))
		for word in replay_array(replay_member(op, "bits")) {
			bits, ok := strconv.parse_u64_of_base(replay_string(word), 16)
			testing.expectf(t, ok, "%s: bits %v", at, word) or_return
			append(&collisions.bits, bits)
		}
		collision_index_set_collisions(index, &collisions)

	case "collides":
		shape := replay_shape(replay_member(op, "shape"))
		overlap := replay_overlap(t, op, at) or_return
		found := collision_index_collides(index, &shape, overlap, replay_group(op))
		expected, ok := serde_json.value_as_bool(result)
		testing.expectf(t, ok && found == expected, "%s: collides is %v, not %v", at, found, result) or_return

	case "insert":
		shapes := make([dynamic]Maybe(Shape), context.temp_allocator)
		for shape in replay_array(replay_member(op, "shapes")) {
			if serde_json.value_is_null(shape) {
				append(&shapes, nil)
			} else {
				append(&shapes, replay_shape(shape))
			}
		}
		feature_ := feature()
		defer indexed_subfeature_destroy(&feature_)
		feature_.index = replay_int(replay_member(op, "feature"))
		ignore_placement, _ := serde_json.value_as_bool(replay_member(op, "ignore_placement"))
		item := Item {
			feature          = &feature_,
			record           = replay_record(replay_member(op, "record")),
			overlap          = replay_overlap(t, op, at) or_return,
			ignore_placement = ignore_placement,
			stands_at        = nil,
		}
		collision_index_insert(index, shapes[:], &item, replay_group(op))

	case "query_rendered":
		return replay_query_rendered(t, index, op, result, at)

	case:
		return testing.expectf(t, false, "%s: unknown op %s", at, name)
	}
	return true
}

replay_query_rendered :: proc(
	t: ^testing.T,
	index: ^Collision_Index,
	op, result: serde_json.Value,
	at: string,
) -> bool {
	geometry := make([dynamic]Screen_Coordinate, context.temp_allocator)
	for point in replay_array(replay_member(op, "geometry")) {
		xy := replay_pair(point)
		append(&geometry, xy)
	}
	// The recorded calls of the `shows` filter, which answer this run's in
	// order.
	Shows :: struct {
		t:     ^testing.T,
		calls: []serde_json.Value,
		next:  int,
		at:    string,
		ok:    bool,
	}
	shows := Shows {
		t     = t,
		calls = replay_array(replay_member(op, "shows")),
		at    = at,
		ok    = true,
	}
	found := collision_index_query_rendered(
		index,
		geometry[:],
		proc(feature: ^Indexed_Subfeature, shows: ^Shows) -> bool {
			i := shows.next
			shows.next += 1
			if i >= len(shows.calls) {
				shows.ok = false
				return testing.expectf(shows.t, false, "%s: more calls of shows than %d", shows.at, i)
			}
			call := replay_array(shows.calls[i])
			record, feature_index := replay_record(call[0]), replay_int(call[1])
			shows.ok &= testing.expectf(
				shows.t,
				feature.bucket_instance_id == record && feature.index == feature_index,
				"%s: call %d of shows is of feature %d of %d, not feature %d of %d",
				shows.at,
				i,
				feature.index,
				feature.bucket_instance_id,
				feature_index,
				record,
			)
			shown, _ := serde_json.value_as_bool(call[2])
			return shown
		},
		&shows,
	)
	defer rendered_destroy(&found)
	testing.expectf(
		t,
		shows.next == len(shows.calls),
		"%s: %d calls of shows, not %d",
		at,
		shows.next,
		len(shows.calls),
	) or_return
	records := replay_array(result)
	testing.expectf(t, len(found) == len(records), "%s: %d records, not %d", at, len(found), len(records)) or_return
	for record in records {
		pair := replay_array(record)
		expected := make([dynamic]int, context.temp_allocator)
		for feature_index in replay_array(pair[1]) {
			append(&expected, replay_int(feature_index))
		}
		indexes, _ := indexes_of(found, replay_record(pair[0]))
		testing.expectf(
			t,
			slice.equal(indexes, expected[:]),
			"%s: record %d has %v, not %v",
			at,
			replay_record(pair[0]),
			indexes,
			expected,
		) or_return
	}
	return shows.ok
}

// The view of a trace. In every trace of the corpus it has no padding and one
// of the built-in projections, without a transition.
replay_view :: proc(v: serde_json.Value) -> View {
	params := view_params_make()
	size := replay_pair(replay_member(v, "size"))
	params.size = {support.saturating_cast(u32, size.x), support.saturating_cast(u32, size.y)}
	if replay_string(replay_member(replay_member(v, "projection"), "to")) == "vertical-perspective" {
		view_projection_destroy(&params.projection)
		params.projection = view_projection_single(mln_style.map_projection_vertical_perspective())
	}
	pose := replay_member(v, "pose")
	focus := replay_pair(replay_member(pose, "focus"))
	center_point := replay_pair(replay_member(pose, "center_point"))
	params.pose = {
		focus           = Focus{focus.x, focus.y},
		center_point    = center_point,
		center_altitude = replay_number(replay_member(pose, "center_altitude")),
		scale           = replay_number(replay_member(pose, "scale")),
		bearing         = replay_number(replay_member(pose, "bearing")),
		pitch           = replay_number(replay_member(pose, "pitch")),
		roll            = replay_number(replay_member(pose, "roll")),
		fov             = replay_number(replay_member(pose, "fov")),
	}
	if elevation := replay_member(v, "terrain_min_elevation"); !serde_json.value_is_null(elevation) {
		params.terrain_min_elevation = replay_number(elevation)
	}
	params.min_content_elevation = replay_number(replay_member(v, "min_content_elevation"))
	return view_make(params)
}

replay_shape :: proc(v: serde_json.Value) -> Shape {
	if circle, ok := serde_json.value_get(v, "circle"); ok {
		c := replay_array(circle)
		return Shape_Circle {
			center = {f32(replay_number(c[0])), f32(replay_number(c[1]))},
			radius = f32(replay_number(c[2])),
		}
	}
	b := replay_array(replay_member(v, "box"))
	return Grid_Aabb {
		min = {f32(replay_number(b[0])), f32(replay_number(b[1]))},
		max = {f32(replay_number(b[2])), f32(replay_number(b[3]))},
	}
}

replay_overlap :: proc(t: ^testing.T, op: serde_json.Value, at: string) -> (overlap: Overlap, ok: bool) {
	switch name := replay_string(replay_member(op, "overlap")); name {
	case "Never":
		return .Never, true
	case "Always":
		return .Always, true
	case "Cooperative":
		return .Cooperative, true
	case:
		return .Never, testing.expectf(t, false, "%s: overlap %s", at, name)
	}
}

replay_group :: proc(op: serde_json.Value) -> Collision_Group {
	return Collision_Group(replay_int(replay_member(op, "group")))
}

// The traces number their records from 0, which no record is.
replay_record :: proc(v: serde_json.Value) -> u32 {
	return u32(replay_int(v)) + 1
}

// The member `key` of `v`, or null.
replay_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
	member, _ := serde_json.value_get(v, key)
	return member
}

replay_array :: proc(v: serde_json.Value) -> []serde_json.Value {
	array, _ := v.(serde_json.Array)
	return array[:]
}

replay_string :: proc(v: serde_json.Value) -> string {
	text, _ := serde_json.value_as_str(v)
	return text
}

replay_int :: proc(v: serde_json.Value) -> int {
	i, _ := serde_json.value_as_i64(v)
	return int(i)
}

// A float of the corpus: a number, or the name of one that JSON lacks.
replay_number :: proc(v: serde_json.Value) -> f64 {
	switch replay_string(v) {
	case "NaN":
		return math.nan_f64()
	case "inf":
		return math.inf_f64(1)
	case "-inf":
		return math.inf_f64(-1)
	}
	number, _ := serde_json.value_as_f64(v)
	return number
}

replay_pair :: proc(v: serde_json.Value) -> [2]f64 {
	pair := replay_array(v)
	return {replay_number(pair[0]), replay_number(pair[1])}
}

// Returns memory from `allocator`; free it with `collisions_destroy`.
@(require_results)
collisions_clone :: proc(self: ^Collisions, allocator := context.allocator) -> Collisions {
	return Collisions{stride = self.stride, bits = slice.clone_to_dynamic(self.bits[:], allocator)}
}
