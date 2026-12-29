#+test
#+private file
package mln_builtins

import "core:strings"
import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A polygon of polylabel's fixtures (testdata/polylabel), in temp memory. A
// fixture that doesn't parse ends the test.
fixture :: proc(t: ^testing.T, name: string) -> [][dynamic][2]f64 {
	text, ok := testkit.read_crate_file(
		t,
		"crates/core/builtins",
		strings.concatenate({"testdata/polylabel/", name}, context.temp_allocator),
		context.temp_allocator,
	)
	if !ok {
		testing.fail_now(t)
	}
	rings, err := serde_json.from_str(string(text), context.temp_allocator)
	if err != nil {
		testing.fail_now(t, "the fixture is no JSON")
	}
	polygon := make([dynamic][dynamic][2]f64, context.temp_allocator)
	for ring_ in rings.(serde_json.Array) {
		ring := make([dynamic][2]f64, context.temp_allocator)
		for point in ring_.(serde_json.Array) {
			pair := point.(serde_json.Array)
			if len(pair) != 2 {
				testing.fail_now(t, "a point of the fixture is no pair")
			}
			x, x_ok := serde_json.value_as_f64(pair[0])
			y, y_ok := serde_json.value_as_f64(pair[1])
			if !x_ok || !y_ok {
				testing.fail_now(t, "a point of the fixture is no pair of numbers")
			}
			append(&ring, [2]f64{x, y})
		}
		append(&polygon, ring)
	}
	return polygon[:]
}

// The polygon of one ring of `points`, in temp memory.
ring :: proc(points: [][2]f64) -> [][dynamic][2]f64 {
	exterior := make([dynamic][2]f64, 0, len(points), context.temp_allocator)
	append(&exterior, ..points)
	polygon := make([][dynamic][2]f64, 1, context.temp_allocator)
	polygon[0] = exterior
	return polygon
}

@(test)
layers__symbol__polylabel__tests__polylabel_finds_the_pole_of_inaccessibility_to_its_precision :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		testkit.maybe(polylabel(fixture(t, "water1.json"), 1.0)),
		[2]f64{3_865.850_097_656_25, 2_124.878_417_968_75},
	)
	testing.expect_value(
		t,
		testkit.maybe(polylabel(fixture(t, "water1.json"), 50.0)),
		[2]f64{3_854.296_875, 2_123.828_125},
	)
	testing.expect_value(t, testkit.maybe(polylabel(fixture(t, "water2.json"), 1.0)), [2]f64{3263.5, 3263.5})
	// Degenerate polygons, without an inside, still have a pole.
	testing.expect_value(
		t,
		testkit.maybe(polylabel(ring({{0.0, 0.0}, {1.0, 0.0}, {2.0, 0.0}, {0.0, 0.0}}), 1.0)),
		[2]f64{0.0, 0.0},
	)
	testing.expect_value(
		t,
		testkit.maybe(polylabel(ring({{0.0, 0.0}, {1.0, 0.0}, {1.0, 1.0}, {1.0, 0.0}, {0.0, 0.0}}), 1.0)),
		[2]f64{0.0, 0.0},
	)
}
