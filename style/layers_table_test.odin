#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
layers__table_test__each_table_has_the_spec_s_properties_in_its_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	spec_tables := SPEC_TABLES
	for entry in spec_tables {
		owner, table, spec := entry.owner, entry.table(), entry.properties
		properties := make([dynamic]Property_Info, context.temp_allocator)
		it := property_table_iter(table)
		for info in property_table_iter_next(&it) {
			append(&properties, info^)
		}
		testing.expectf(t, slice.equal(properties[:], spec), "%s", owner)
	}
}

@(test)
layers__table_test__each_table_finds_each_property_by_name_in_its_slot :: proc(t: ^testing.T) {
	testkit.begin(t)
	spec_tables := SPEC_TABLES
	for entry in spec_tables {
		owner, table, spec := entry.owner, entry.table(), entry.properties
		for info, slot in spec {
			found, ok := property_table_find(table, info.name, nil)
			testing.expectf(t, ok && found == slot, "%s: %s", owner, info.name)
		}
	}
}

@(test)
layers__table_test__a_slot_returns_the_field_of_its_set_and_a_slot_past_the_last_returns_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		fill_paint: Fill_Paint_Properties(.Transitionable)
		_, _, ok := paint_set_field(&fill_paint, 0)
		testing.expect(t, ok)
		paint_len := set_table_len(&fill_paint_properties_table)
		_, _, ok_past := paint_set_field(&fill_paint, paint_len)
		testing.expect(t, !ok_past)
	}

	{
		fill_layout: Fill_Layout_Properties(.Unevaluated)
		_, ok := layout_set_field(&fill_layout, 0)
		testing.expect(t, ok)
		layout_len := set_table_len(&fill_layout_properties_table)
		_, ok_past := layout_set_field(&fill_layout, layout_len)
		testing.expect(t, !ok_past)
	}

	{
		none: No_Properties
		_, _, paint_ok := paint_set_field(&none, 0)
		testing.expect(t, !paint_ok)
		_, layout_ok := layout_set_field(&none, 0)
		testing.expect(t, !layout_ok)
	}
}

// What a section overrides is read from the value that a cross-fade ends at,
// and that is the color which stands where no section overrides it.
@(test)
port__layers__symbol_layer__a_cross_faded_value_counts_as_what_it_fades_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	info := Property_Info {
		name  = "text-field",
		scope = .Layout,
	}
	formatted :: proc(t: ^testing.T, functions: ^Functions, info: ^Property_Info, json_: string) -> Formatted {
		json := parse_json(json_)
		defer serde_json.value_destroy(&json)
		value := convertible_from_t(&json)
		converted, err := property_value_convert(Property_Value(Formatted), &value, info, functions)
		testing.expect(t, err == nil, json_)
		formatted, constant := converted.(Formatted)
		testing.expect(t, constant, json_)
		return formatted
	}
	for overriding, i in ([2]string{`["format", "a", {}]`, `["format", "a", {"text-color": "red"}]`}) {
		value := Evaluated(Formatted)(
		Faded(Formatted) {
			from = formatted(t, functions, &info, `["format", "a", {"text-color": "red"}]` if i == 0 else `"a"`),
			to = formatted(t, functions, &info, overriding),
		},
		)
		defer evaluated_destroy(&value)
		overrides := symbol_layer_paint_property_overrides_has_overrides(evaluated_as_formatted_value(&value))
		testing.expect_value(t, overrides, i == 1)
	}

	fade := Evaluated(Color)(Faded(Color){from = COLOR_RED, to = COLOR_BLUE})
	faded := format_section_override(&fade, "text-color")
	blue := Evaluated(Color)(COLOR_BLUE)
	constant := format_section_override(&blue, "text-color")
	testing.expect(t, expr_equal(&faded, &constant))
}
