#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
property__table__tests__a_joined_table_has_the_paint_properties_then_the_layout_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info {
		Property_Info{name = "fill-color", scope = .Paint},
		Property_Info{name = "fill-opacity", scope = .Paint},
	}
	layout_properties := []Property_Info{Property_Info{name = "fill-sort-key", scope = .Layout}}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0, 1},
	}
	layout := Set_Table {
		properties = layout_properties,
		by_name    = []u8{0},
	}
	table, err := property_table_joined(&paint, &layout)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}

	infos := make([dynamic]Property_Info, context.temp_allocator)
	it := property_table_iter(&table)
	for info in property_table_iter_next(&it) {
		append(&infos, info^)
	}
	expected := []Property_Info {
		Property_Info{name = "fill-color", scope = .Paint},
		Property_Info{name = "fill-opacity", scope = .Paint},
		Property_Info{name = "fill-sort-key", scope = .Layout},
	}
	testing.expectf(t, slice.equal(infos[:], expected), "%v", infos[:])
}

@(test)
property__table__tests__a_joined_table_finds_a_layout_property_in_its_slot_after_the_paint_ones :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	paint_properties := []Property_Info {
		Property_Info{name = "fill-color", scope = .Paint},
		Property_Info{name = "fill-opacity", scope = .Paint},
	}
	layout_properties := []Property_Info{Property_Info{name = "fill-sort-key", scope = .Layout}}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0, 1},
	}
	layout := Set_Table {
		properties = layout_properties,
		by_name    = []u8{0},
	}
	table, err := property_table_joined(&paint, &layout)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}

	slot, found := property_table_find(&table, "fill-sort-key", nil)
	testing.expect(t, found && slot == 2)
}

@(test)
property__table__tests__a_lookup_with_a_scope_searches_only_that_scope :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info{Property_Info{name = "fill-color", scope = .Paint}}
	layout_properties := []Property_Info{Property_Info{name = "fill-sort-key", scope = .Layout}}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0},
	}
	layout := Set_Table {
		properties = layout_properties,
		by_name    = []u8{0},
	}
	table, err := property_table_joined(&paint, &layout)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}

	slot, found := property_table_find(&table, "fill-color", Property_Scope.Paint)
	testing.expect(t, found && slot == 0)
	_, found = property_table_find(&table, "fill-color", Property_Scope.Layout)
	testing.expect(t, !found)
	slot, found = property_table_find(&table, "fill-sort-key", Property_Scope.Layout)
	testing.expect(t, found && slot == 1)
	_, found = property_table_find(&table, "fill-sort-key", Property_Scope.Paint)
	testing.expect(t, !found)
	transition: bool
	slot, transition, found = property_table_resolve(&table, "fill-color-transition", Property_Scope.Paint)
	testing.expect(t, found && slot == 0 && transition)
	_, _, found = property_table_resolve(&table, "fill-color-transition", Property_Scope.Layout)
	testing.expect(t, !found)
	slot, transition, found = property_table_resolve(&table, "fill-color-transition", nil)
	testing.expect(t, found && slot == 0 && transition)
}

@(test)
property__table__tests__a_set_table_finds_a_property_through_its_slots_sorted_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info {
		Property_Info{name = "fill-opacity", scope = .Paint},
		Property_Info{name = "fill-color", scope = .Paint},
	}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{1, 0},
	}
	empty := SET_TABLE_EMPTY
	table, err := property_table_joined(&paint, &empty)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}

	slot, found := property_table_find(&table, "fill-color", nil)
	testing.expect(t, found && slot == 1)
}

@(test)
property__table__tests__a_name_a_table_lacks_is_not_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info {
		Property_Info{name = "line-color", scope = .Paint},
		Property_Info{name = "line-width", scope = .Paint},
	}
	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0, 1},
	}
	empty := SET_TABLE_EMPTY
	table, err := property_table_joined(&paint, &empty)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}

	for name in ([]string{"fill-color", "line-opacity", "text-color"}) {
		_, found := property_table_find(&table, name, nil)
		testing.expectf(t, !found, "%s", name)
	}
}

@(test)
property__table__tests__the_empty_set_table_has_no_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := SET_TABLE_EMPTY
	testing.expect_value(t, set_table_len(&empty), 0)
	testing.expect(t, set_table_is_empty(&empty))
}

@(test)
port__property__table__tests__joining_a_paint_and_a_layout_property_of_the_same_name_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info{Property_Info{name = "fill-color", scope = .Paint}}
	layout_properties := []Property_Info{Property_Info{name = "fill-color", scope = .Layout}}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0},
	}
	layout := Set_Table {
		properties = layout_properties,
		by_name    = []u8{0},
	}
	_, err := property_table_joined(&paint, &layout)
	message, failed := err.?
	testing.expect(t, failed)
	testing.expect_value(t, message, "a paint and a layout property have the same name")
}

@(test)
port__property__table__tests__joining_a_layout_property_named_as_a_paint_transition_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint_properties := []Property_Info{Property_Info{name = "fill-color", scope = .Paint}}
	layout_properties := []Property_Info{Property_Info{name = "fill-color-transition", scope = .Layout}}

	paint := Set_Table {
		properties = paint_properties,
		by_name    = []u8{0},
	}
	layout := Set_Table {
		properties = layout_properties,
		by_name    = []u8{0},
	}
	_, err := property_table_joined(&paint, &layout)
	message, failed := err.?
	testing.expect(t, failed)
	testing.expect_value(t, message, "a layout property collides with a paint property's transition")
}

// The properties of a light, set one after the other and read back by name,
// against the oracle's (the `light` rows of testdata/style-property-01).
@(test)
port__property__table__sets_and_reads_a_lights_properties_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-property-01/properties.jsonl")
	text, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	light := Light{}
	defer light_properties_destroy(&light.properties)
	kinds := [Kind]string {
		.Undefined  = "Undefined",
		.Constant   = "Constant",
		.Expression = "Expression",
		.Transition = "Transition",
	}
	rows := 0
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		if serde_json.value_index(row, "kind").(string) != "light" {
			continue
		}
		rows += 1
		name := serde_json.value_index(row, "name").(string)
		document := serde_json.value_index(row, "document")
		convertible := convertible_from_t(&document)
		message := ""
		if err, failed := light_set_property(&light, name, &convertible, functions).?; failed {
			message = err.message
		}
		testing.expectf(
			t,
			message == (serde_json.value_index(row, "error").(string) or_else ""),
			"%s: %q",
			line,
			message,
		)
		for want in serde_json.value_index(row, "properties").(serde_json.Array) {
			want := want.(serde_json.Array)
			read := light_property(&light, want[0].(string))
			defer style_property_destroy(&read)
			json := value_to_json(&read.value, context.temp_allocator)
			got := fmt.tprintf("%s %s", kinds[read.kind], serde_json.to_string(json, context.temp_allocator))
			wanted := fmt.tprintf("%s %s", want[1].(string), serde_json.to_string(want[2], context.temp_allocator))
			testing.expectf(t, got == wanted, "%s: %v is %s, want %s", line, want[0], got, wanted)
		}
	}
	testing.expect_value(t, rows, 17)
}
