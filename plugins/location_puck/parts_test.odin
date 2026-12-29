#+test
#+private file
package mln_plugins_location_puck

import "core:slice"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support/testkit"

// A part's shape, and whether a query hits it.
Shapes_Result :: struct {
	shape: Shape,
	hit:   bool,
}

// Free the result with `delete`.
@(require_results)
shapes :: proc(paint: ^Paint_Values) -> []Shapes_Result {
	part_list := parts_from_values(paint, Image_Inputs{})
	defer delete(part_list, context.allocator)
	result := make([dynamic]Shapes_Result, 0, len(part_list))
	for part in part_list {
		append(&result, Shapes_Result{part.shape, part.hit})
	}
	return result[:]
}

expect_shapes :: proc(t: ^testing.T, paint: ^Paint_Values, expected: []Shapes_Result, loc := #caller_location) {
	actual := shapes(paint)
	defer delete(actual, context.allocator)
	testing.expectf(t, slice.equal(expected, actual), "expected %v, got %v", expected, actual, loc = loc)
}

expect_last_shape :: proc(t: ^testing.T, paint: ^Paint_Values, expected: Shapes_Result, loc := #caller_location) {
	actual := shapes(paint)
	defer delete(actual, context.allocator)
	if !testing.expect(t, len(actual) > 0, loc = loc) {
		return
	}
	testing.expect_value(t, actual[len(actual) - 1], expected, loc = loc)
}

@(test)
parts__tests__the_parts_draw_from_the_bottom_up_and_only_with_a_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	paint := Paint_Values {
		radius         = 8.0,
		color          = mln_plugin.COLOR_BLACK,
		bearing_radius = 18.0,
		bearing_color  = mln_plugin.COLOR_WHITE,
	}
	expect_shapes(t, &paint, {{.Disc, true}})

	paint.bearing_visible = true
	paint.accuracy_radius = 10.0
	paint.accuracy_color = mln_plugin.COLOR_BLACK
	expect_shapes(t, &paint, {{.Disc, false}, {.Arrow, true}, {.Disc, true}})

	// A sector shows with a width, and a shadow with a radius.
	paint.bearing_accuracy_radius = 30.0
	paint.bearing_accuracy_color = mln_plugin.COLOR_BLACK
	paint.shadow_radius = 4.0
	paint.shadow_color = mln_plugin.COLOR_BLACK
	{
		actual := shapes(&paint)
		defer delete(actual, context.allocator)
		testing.expect_value(t, len(actual), 4)
	}
	paint.bearing_accuracy = 20.0
	{
		expected := [?]Shape{.Disc, .Sector, .Shadow, .Arrow, .Disc}
		actual := shapes(&paint)
		defer delete(actual, context.allocator)
		if testing.expect_value(t, len(actual), len(expected)) {
			for shape, i in expected {
				testing.expect_value(t, actual[i].shape, shape)
			}
		}
	}

	// A transparent puck shows only with a border that has a width.
	paint.color = mln_plugin.COLOR_TRANSPARENT
	paint.border_color = mln_plugin.COLOR_BLACK
	paint.border_width = 0.0
	expect_last_shape(t, &paint, {.Arrow, true})
	paint.border_width = 2.0
	expect_last_shape(t, &paint, {.Disc, true})

	paint.radius = 0.0
	expect_last_shape(t, &paint, {.Arrow, true})
}
