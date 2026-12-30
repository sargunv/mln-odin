#+test
#+private file
package mln_style

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A layer's id, owned by temp memory, and how it changed.
Named_Change :: struct {
	id:     string,
	change: Layer_Change,
}

// One strong reference to a list of clones of `layers`. The list's address is
// its identity. Release it with `support.arc_release`.
list :: proc(layers: []^Layer) -> ^Layer_List {
	list: Layer_List
	clones := make([dynamic]Layer, 0, len(layers), context.temp_allocator)
	for layer in layers {
		append(&clones, layer_clone(layer))
	}
	layer_list_extend(&list, clones[:])
	return support.arc_create(list, layer_list_destroy)
}

// The changes from `old` to `new_`, named by id and sorted, and whether the
// order changed; the ids live in temp memory.
changes :: proc(
	t: ^testing.T,
	old: []^Layer,
	new_: []^Layer,
	loc := #caller_location,
) -> (
	named: [dynamic]Named_Change,
	order_changed: bool,
) {
	old_list := list(old)
	defer support.arc_release(old_list)
	new_list := list(new_)
	defer support.arc_release(new_list)
	changes := layer_changes_between(old_list, new_list)
	defer layer_changes_destroy(&changes)
	// Verify `change_at` agrees with `changed()`.
	for i in 0 ..< layer_list_len(new_list) {
		expected: Maybe(Layer_Change)
		for c in layer_changes_changed(&changes) {
			if c.index == i {
				expected = c.change
				break
			}
		}
		got, changed := layer_changes_change_at(&changes, i)
		testing.expectf(
			t,
			expected == (Maybe(Layer_Change)(got) if changed else nil),
			"%v != %v, %v: change_at(%d)",
			expected,
			got,
			changed,
			i,
			loc = loc,
		)
	}
	// Verify `old_indices` matches `order_changed` and maps kept layers back to the same id.
	if changes.order_changed {
		testing.expect_value(t, len(layer_changes_old_indices(&changes)), layer_list_len(new_list), loc = loc)
		for kept, new_idx in layer_changes_old_indices(&changes) {
			change, changed := layer_changes_change_at(&changes, new_idx)
			if old_idx, ok := kept.?; ok {
				testing.expect_value(
					t,
					layer_id(&old_list.layers[:][old_idx]),
					layer_id(&new_list.layers[:][new_idx]),
					loc = loc,
				)
				testing.expect(t, !changed || layer_change_restyles(change), loc = loc)
			} else {
				testing.expect(t, changed && layer_change_adds(change), loc = loc)
			}
		}
	} else {
		testing.expect_value(t, len(layer_changes_old_indices(&changes)), 0, loc = loc)
	}
	named = make([dynamic]Named_Change, context.temp_allocator)
	for c in layer_changes_changed(&changes) {
		id := strings.clone(layer_id(&new_list.layers[:][c.index]), context.temp_allocator)
		append(&named, Named_Change{id, c.change})
	}
	for idx in layer_changes_removed(&changes) {
		id := strings.clone(layer_id(&old_list.layers[:][idx]), context.temp_allocator)
		append(&named, Named_Change{id, .Removed})
	}
	slice.sort_by(named[:], proc(a, b: Named_Change) -> bool {return a.id < b.id})
	return named, changes.order_changed
}

// `layer` with its property `name` set to `json`. Takes ownership of
// `layer`.
changed :: proc(t: ^testing.T, layer: Layer, name: string, json_: string, loc := #caller_location) -> Layer {
	layer := layer
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	_, failed := layer_set_property(&layer, name, &convertible, nil).?
	testing.expectf(t, !failed, "%s", name, loc = loc)
	return layer
}

// Checks the changes from `old` to `new_`; a failure names the case.
expect_changes :: proc(
	t: ^testing.T,
	expected: []Named_Change,
	expected_order_changed: bool,
	named: [dynamic]Named_Change,
	order_changed: bool,
	name: string,
	loc := #caller_location,
) {
	testing.expectf(
		t,
		slice.equal(expected, named[:]) && expected_order_changed == order_changed,
		"(%v, %v) != (%v, %v): %s",
		expected,
		expected_order_changed,
		named,
		order_changed,
		name,
		loc = loc,
	)
}

// Layers differ by id, type and style. The order changes when layers move,
// come or go, and a list that only moves its layers changes nothing else.
@(test)
style__diff__tests__layer_changes_name_each_layer_and_how_it_changed :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := new_layer("line", "a", "s")
	defer layer_destroy(&a)
	b := new_layer("line", "b", "s")
	defer layer_destroy(&b)
	a_again := new_layer("line", "a", "s")
	defer layer_destroy(&a_again)
	a_fill := new_layer("fill", "a", "s")
	defer layer_destroy(&a_fill)
	a_round := changed(t, layer_clone(&a), "line-cap", `"round"`)
	defer layer_destroy(&a_round)
	a_red := changed(t, layer_clone(&a), "line-color", `"#ff0000"`)
	defer layer_destroy(&a_red)
	// Buckets write data-driven values anew without a layout.
	a_wider := changed(t, layer_clone(&a), "line-width", `["get", "width"]`)
	defer layer_destroy(&a_wider)
	Case :: struct {
		name:          string,
		old:           []^Layer,
		new:           []^Layer,
		expected:      []Named_Change,
		order_changed: bool,
	}
	cases := [?]Case {
		{"nothing", {}, {}, {}, false},
		{"the same layers", {&a, &b}, {&a, &b}, {}, false},
		{"an added layer", {&a}, {&a, &b}, {{"b", .Added}}, true},
		{"a removed layer", {&a, &b}, {&a}, {{"b", .Removed}}, true},
		{"a moved layer", {&a, &b}, {&b, &a}, {}, true},
		// An equal layer made apart is restyled, as nothing compares styles.
		{"an equal layer", {&a}, {&a_again}, {{"a", .Restyled}}, false},
		{"a layer of another type", {&a, &b}, {&a_fill, &b}, {{"a", .Replaced}}, true},
		{"a restyled layer", {&a}, {&a_red}, {{"a", .Restyled}}, false},
		{"a data-driven value", {&a}, {&a_wider}, {{"a", .Restyled}}, false},
		{"a relaid layer", {&a}, {&a_round}, {{"a", .Relaid}}, false},
		{"a moved layer that changed", {&a, &b}, {&b, &a_round}, {{"a", .Relaid}}, true},
		{"insert at front with matching suffix", {&b}, {&a, &b}, {{"a", .Added}}, true},
		{"remove at front with matching suffix", {&a, &b}, {&b}, {{"a", .Removed}}, true},
		{"replaced layer in suffix after front insert", {&a}, {&b, &a_fill}, {{"a", .Replaced}, {"b", .Added}}, true},
	}
	for c in cases {
		named, order_changed := changes(t, c.old, c.new)
		expect_changes(t, c.expected, c.order_changed, named, order_changed, c.name)
	}
	testing.expect(t, layer_change_relayouts(.Relaid) && !layer_change_relayouts(.Restyled))
}

// Filters parsed apart are equal when their expressions are, so a layer
// that keeps an equal filter is only restyled.
@(test)
style__diff__tests__an_equal_filter_parsed_again_is_no_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	filtered :: proc(t: ^testing.T) -> Layer {
		return changed(t, new_layer("line", "l", "s"), "filter", `["==", ["get", "class"], "road"]`)
	}
	old := filtered(t)
	defer layer_destroy(&old)
	new_ := changed(t, filtered(t), "line-color", `"#ff0000"`)
	defer layer_destroy(&new_)
	named, order_changed := changes(t, {&old}, {&new_})
	expect_changes(t, {{"l", .Restyled}}, false, named, order_changed, "")
	refiltered := changed(t, layer_clone(&old), "filter", `["==", ["get", "class"], "road"]`)
	defer layer_destroy(&refiltered)
	testing.expectf(t, old.style == refiltered.style, "setting an equal filter changes nothing")
}

STYLE :: `{"version":8,
    "sources":{"c":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}},
               "a":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},
    "layers":[{"id":"bg","type":"background"},{"id":"dots","type":"circle","source":"a"}]}`

// An error fails the test.
style :: proc(t: ^testing.T, loc := #caller_location) -> Style {
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	style, err := style_from_json(registry, STYLE)
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
	return style
}

vector :: proc(id: string) -> Source {
	return tileset_vector_source(id, strings.clone("mbtiles://tiles"), Partial_Tileset{})
}

// A strong reference to a 2x2 image `id`; release it with
// `support.arc_release`. An error fails the test.
image :: proc(t: ^testing.T, id: string, loc := #caller_location) -> ^Style_Image {
	pixels := bitmap_image_make(Premultiplied, {2, 2})
	image, err := style_image_make(
		strings.clone(id),
		pixels,
		1.0,
		false,
		make(Image_Stretches),
		make(Image_Stretches),
		nil,
		nil,
		nil,
	)
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
	return support.arc_create(image, style_image_destroy)
}

// The keys of `map_`, borrowed from it.
keys :: proc(map_: ^Sorted_Map(string, $V)) -> []string {
	return sorted_map_keys(map_)
}

// The layer changes of `diff`, named by id and sorted; the ids live in temp
// memory.
layer_changes :: proc(
	t: ^testing.T,
	old: ^Style,
	new_: ^Style,
	diff: ^Style_Diff,
	loc := #caller_location,
) -> []Named_Change {
	named := make([dynamic]Named_Change, context.temp_allocator)
	for c in layer_changes_changed(&diff.layers) {
		id := strings.clone(layer_id(&new_.layers.layers[:][c.index]), context.temp_allocator)
		append(&named, Named_Change{id, c.change})
	}
	for idx in layer_changes_removed(&diff.layers) {
		if old == nil {
			testing.fail_now(t, "removed layers require an old style", loc)
		}
		id := strings.clone(layer_id(&old.layers.layers[:][idx]), context.temp_allocator)
		append(&named, Named_Change{id, .Removed})
	}
	slice.sort_by(named[:], proc(a, b: Named_Change) -> bool {return a.id < b.id})
	return named[:]
}

// An error fails the test, with its message.
expect_ok :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

@(test)
style__diff__tests__a_renderer_with_nothing_gets_everything_added :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style(t)
	defer style_destroy(&style)
	expect_ok(t, style_apply(&style, image(t, "i")))
	diff := style_diff_between(nil, &style)
	defer style_diff_destroy(&diff)
	testing.expect(
		t,
		slice.equal([]Named_Change{{"bg", .Added}, {"dots", .Added}}, layer_changes(t, nil, &style, &diff)),
	)
	testing.expect(t, diff.layers.order_changed)
	testing.expect(t, slice.equal([]string{"a", "c"}, keys(&diff.sources.added)))
	testing.expect(t, slice.equal([]string{"i"}, keys(&diff.images.added)))
	testing.expect(t, sorted_map_is_empty(&diff.sources.removed) && sorted_map_is_empty(&diff.images.removed))

	{
		style_copy := style_clone(&style)
		defer style_destroy(&style_copy)
		same := style_diff_between(&style, &style_copy)
		defer style_diff_destroy(&same)
		testing.expect(
			t,
			layer_changes_is_empty(&same.layers) &&
			item_changes_is_empty(&same.sources) &&
			item_changes_is_empty(&same.images),
		)
	}
}

@(test)
style__diff__tests__sources_go_in_id_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style(t)
	defer style_destroy(&style)
	expect_ok(t, style_apply(&style, Edit_Add_Source(vector("b"))))
	sources := sources_by_id(style.sources)
	defer {
		support.destroy_all(sources[:], source_destroy)
		delete(sources, context.allocator)
	}
	sorted := make([dynamic]string, context.temp_allocator)
	for &source in sources {
		append(&sorted, strings.clone(source_id(&source), context.temp_allocator))
	}
	testing.expectf(t, slice.equal([]string{"a", "b", "c"}, sorted[:]), "%v", sorted)
}

@(test)
style__diff__tests__sources_differ_by_id_record_and_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	old := style(t)
	defer style_destroy(&old)
	new_ := style_clone(&old)
	defer style_destroy(&new_)
	geojson_a := geojson_source("a", geo_json_options_default_options())
	sources := [3]Source{vector("c"), geojson_a, vector("d")}
	for &source in sources {
		_ = style_apply(&new_, Edit_Remove_Source(strings.clone(source_id(&source))))
		expect_ok(t, style_apply(&new_, Edit_Add_Source(source)))
	}
	diff := style_diff_between(&old, &new_)
	defer style_diff_destroy(&diff)
	testing.expect(t, slice.equal([]string{"c", "d"}, keys(&diff.sources.added)))
	testing.expect(t, slice.equal([]string{"c"}, keys(&diff.sources.removed)))
	testing.expect(t, slice.equal([]string{"a"}, keys(&diff.sources.changed)))
}

@(test)
style__diff__tests__images_differ_by_id_and_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	old := style(t)
	defer style_destroy(&old)
	for id in ([?]string{"kept", "changed", "removed"}) {
		expect_ok(t, style_apply(&old, image(t, id)))
	}
	new_ := style_clone(&old)
	defer style_destroy(&new_)
	expect_ok(t, style_apply(&new_, image(t, "changed")))
	expect_ok(t, style_apply(&new_, Edit_Remove_Image(strings.clone("removed"))))
	expect_ok(t, style_apply(&new_, image(t, "added")))
	diff := style_diff_between(&old, &new_)
	defer style_diff_destroy(&diff)
	testing.expect(t, slice.equal([]string{"added"}, keys(&diff.images.added)))
	testing.expect(t, slice.equal([]string{"removed"}, keys(&diff.images.removed)))
	testing.expect(t, slice.equal([]string{"changed"}, keys(&diff.images.changed)))
}

// A global state key that a layer's visibility reads relays the layer out.
@(test)
style__diff__tests__global_state_that_a_visibility_reads_relays_its_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	stateful := style(t)
	defer style_destroy(&stateful)
	visibility: serde_json.Value = parse_json(`["case", ["to-boolean", ["global-state", "show"]], "visible", "none"]`)
	expect_ok(
		t,
		style_apply(
			&stateful,
			Edit_Set_Layer_Property {
				layer = strings.clone("dots"),
				name = strings.clone("visibility"),
				value = visibility,
			},
		),
	)
	shown := style_clone(&stateful)
	defer style_destroy(&shown)
	expect_ok(t, style_apply(&shown, Edit_Set_Global_State{name = strings.clone("show"), value = true}))
	diff := style_diff_between(&stateful, &shown)
	defer style_diff_destroy(&diff)
	testing.expect(t, slice.equal([]Named_Change{{"dots", .Relaid}}, layer_changes(t, &stateful, &shown, &diff)))
}

// What each change means for the renderer.
@(test)
port__style__diff__each_change_says_what_to_redo :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		change:                             Layer_Change,
		relayouts, removes, adds, restyles: bool,
	}
	cases := [?]Case {
		{.Added, true, false, true, false},
		{.Removed, false, true, false, false},
		{.Replaced, true, true, true, false},
		{.Restyled, false, false, false, true},
		{.Relaid, true, false, false, true},
	}
	for c in cases {
		testing.expectf(t, layer_change_relayouts(c.change) == c.relayouts, "%v relayouts", c.change)
		testing.expectf(t, layer_change_removes(c.change) == c.removes, "%v removes", c.change)
		testing.expectf(t, layer_change_adds(c.change) == c.adds, "%v adds", c.change)
		testing.expectf(t, layer_change_restyles(c.change) == c.restyles, "%v restyles", c.change)
	}
}

// The ids and the variants of each id of testdata/style-style-02/diffs.txt.
DIFF_IDS :: 7
DIFF_VARIANTS :: 4
// Its cases.
DIFF_CASES :: 400

// What the cases take their layers, sources and images from: each id in
// each variant, one object each, so an item both styles of a case hold is
// the same shared value.
Diff_Pool :: struct {
	layers:  [DIFF_IDS * DIFF_VARIANTS]Layer,
	sources: [DIFF_IDS * DIFF_VARIANTS]Source,
	images:  [DIFF_IDS * DIFF_VARIANTS]^Style_Image,
}

// What `style_diff_between` finds between pairs of styles, against what mln-rs
// finds (testdata/style-style-02/README.md).
@(test)
port__style__diff__finds_what_rust_finds :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-style-02/diffs.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	pool: Diff_Pool
	for &layer, i in pool.layers {
		id := diff_id(i)
		switch i % DIFF_VARIANTS {
		case 0:
			layer = changed(t, new_layer("line", id, "s"), "line-color", `"#f00"`)
			pool.sources[i] = geojson_source(id, geo_json_options_default_options())
		case 1:
			layer = changed(t, new_layer("line", id, "s"), "line-color", `"#0f0"`)
			pool.sources[i] = geojson_source(id, geo_json_options_default_options())
		case 2:
			layer = changed(t, new_layer("line", id, "s"), "line-width", `["get", "w"]`)
			pool.sources[i] = vector(id)
		case 3:
			layer = new_layer("fill", id, "s")
			pool.sources[i] = raster_dem_source(id, strings.clone("mbtiles://tiles"), Partial_Tileset{}, 512)
		}
		pool.images[i] = image(t, id)
	}
	defer for i in 0 ..< len(pool.layers) {
		layer_destroy(&pool.layers[i])
		source_destroy(&pool.sources[i])
		support.arc_release(pool.images[i])
	}

	cases := 0
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		expected, ok := strings.split_lines_iterator(&rest)
		if !testing.expect(t, ok && strings.has_prefix(expected, "= "), line) {
			return
		}
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		styles := strings.split(line, "\t", context.temp_allocator)
		old := diff_style(t, registry, &pool, styles[0] if styles[0] != "none" else "||")
		defer style_destroy(&old)
		new_ := diff_style(t, registry, &pool, styles[1])
		defer style_destroy(&new_)
		diff := style_diff_between(&old if styles[0] != "none" else nil, &new_)
		defer style_diff_destroy(&diff)
		b := strings.builder_make(context.temp_allocator)
		write_layer_changes(&b, &diff.layers, layer_list_len(new_.layers))
		strings.write_string(&b, "\tsources")
		write_item_changes(&b, &diff.sources, pool.sources[:], source_ptr_eq)
		strings.write_string(&b, "\timages")
		write_item_changes(&b, &diff.images, pool.images[:], proc(a, b: ^^Style_Image) -> bool {return a^ == b^})
		if !testing.expectf(
			t,
			strings.to_string(b) == expected[2:],
			"%s\n  finds %s\n  not   %s",
			line,
			strings.to_string(b),
			expected[2:],
		) {
			return
		}
		// A copy holds the same changes.
		copy_ := layer_changes_clone(&diff.layers)
		defer layer_changes_destroy(&copy_)
		copied := strings.builder_make(context.temp_allocator)
		write_layer_changes(&copied, &copy_, layer_list_len(new_.layers))
		testing.expect(t, strings.has_prefix(strings.to_string(b), strings.to_string(copied)), line)
		cases += 1
	}
	testing.expect_value(t, cases, DIFF_CASES)
	// Only the pool holds its items now: no diff dropped more than it took.
	for i in 0 ..< len(pool.layers) {
		testing.expect_value(t, support.arc_strong_count(pool.layers[i].style.owner), 1)
		testing.expect_value(t, support.arc_strong_count(pool.sources[i].id), 1)
		testing.expect_value(t, support.arc_strong_count(pool.sources[i].data.owner), 1)
		testing.expect_value(t, support.arc_strong_count(pool.images[i]), 1)
	}
}

// The id of the pool's item `index`, a constant.
diff_id :: proc(index: int) -> string {
	ids := "abcdefg"
	return ids[index / DIFF_VARIANTS:][:1]
}

// The style with the layers, sources and images that `parts` names, such as
// `a0 b2|c1|a0`: an id's letter and its variant.
diff_style :: proc(t: ^testing.T, registry: ^Style_Registry, pool: ^Diff_Pool, parts: string) -> Style {
	style := style_make(support.arc_clone(registry))
	for part, kind in strings.split(parts, "|", context.temp_allocator) {
		for item in strings.fields(part, context.temp_allocator) {
			i := int(item[0] - 'a') * DIFF_VARIANTS + int(item[1] - '0')
			switch kind {
			case 0:
				expect_ok(t, style_apply(&style, Edit_Add_Layer{layer = layer_clone(&pool.layers[i])}))
			case 1:
				expect_ok(t, style_apply(&style, Edit_Add_Source(source_clone(&pool.sources[i]))))
			case 2:
				expect_ok(t, style_apply(&style, support.arc_clone(pool.images[i])))
			}
		}
	}
	return style
}

write_layer_changes :: proc(b: ^strings.Builder, layers: ^Layer_Changes, new_len: int) {
	strings.write_string(b, "changed[")
	for change, i in layer_changes_changed(layers) {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		strings.write_int(b, change.index)
		strings.write_byte(b, ':')
		strings.write_string(b, layer_change_debug_names[change.change])
	}
	strings.write_string(b, "] at[")
	for i in 0 ..= new_len {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		change, ok := layer_changes_change_at(layers, i)
		strings.write_string(b, layer_change_debug_names[change] if ok else "-")
	}
	strings.write_string(b, "] removed[")
	for index, i in layer_changes_removed(layers) {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		strings.write_int(b, index)
	}
	strings.write_string(b, "] kept[")
	for kept, i in layer_changes_old_indices(layers) {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		if index, ok := kept.?; ok {
			strings.write_int(b, index)
		} else {
			strings.write_byte(b, '-')
		}
	}
	strings.write_string(b, "] true" if layers.order_changed else "] false")
	strings.write_string(b, " true" if layer_changes_is_empty(layers) else " false")
}

// `same` tells which of the `pool` an item is.
write_item_changes :: proc(b: ^strings.Builder, changes: ^Item_Changes($V), pool: []V, same: proc(a, b: ^V) -> bool) {
	write_items :: proc(b: ^strings.Builder, map_: ^Sorted_Map(string, V), pool: []V, same: proc(a, b: ^V) -> bool) {
		it := sorted_map_iter(map_)
		first := true
		for id, item in sorted_map_iter_next(&it) {
			if !first {
				strings.write_byte(b, ' ')
			}
			first = false
			strings.write_string(b, id)
			strings.write_byte(b, ':')
			for &pooled, i in pool {
				if same(&pooled, item) {
					strings.write_string(b, diff_id(i))
					strings.write_int(b, i % DIFF_VARIANTS)
				}
			}
		}
	}
	strings.write_string(b, "+[")
	write_items(b, &changes.added, pool, same)
	strings.write_string(b, "] -[")
	write_items(b, &changes.removed, pool, same)
	strings.write_string(b, "] ~[")
	write_items(b, &changes.changed, pool, same)
	strings.write_string(b, "] true" if item_changes_is_empty(changes) else "] false")
}
