#+test
#+private file
package mln_plugins_clip

// The `port__*` tests also cover the package's other files: golden tests
// (testdata/README.md), and tests of the transform's plan, of `register` and of
// the clones.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// Returns memory from `context.allocator`; free with `delete`.
rect :: proc(x0, y0, x1, y1: i16) -> [dynamic][2]i16 {
	// CW in y-down (positive signed area).
	return slice.clone_to_dynamic([][2]i16{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}, {x0, y0}})
}

// Returns memory from `context.allocator`; free with `delete`.
hole_rect :: proc(x0, y0, x1, y1: i16) -> [dynamic][2]i16 {
	// CCW in y-down (negative signed area).
	return slice.clone_to_dynamic([][2]i16{{x0, y0}, {x0, y1}, {x1, y1}, {x1, y0}, {x0, y0}})
}

polygon_area_2x :: proc(rings: [][dynamic][2]i16) -> i64 {
	sum: i64
	for r in rings {
		sum += signed_area_2x(r[:])
	}
	return sum
}

@(test)
geometry__tests__exclude_removes_covered_building_and_preserves_neighbors_in_multipolygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	building_a := rect(100, 100, 300, 300)
	defer delete(building_a)
	building_b := rect(500, 100, 700, 300)
	defer delete(building_b)
	clip := rect(50, 50, 350, 350)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)

	outcome := clip_mask_clip_polygons(&mask, {building_a, building_b}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !testing.expectf(t, ok, "expected Replaced, got %v", outcome) {
		return
	}
	expected := [][dynamic][2]i16{building_b}
	if testing.expect_value(t, len(rings), len(expected)) {
		for ring, i in rings {
			testing.expect(t, slice.equal(ring[:], expected[i][:]))
		}
	}
}

@(test)
geometry__tests__exclude_partially_cuts_polygon_with_exact_remaining_area :: proc(t: ^testing.T) {
	testkit.begin(t)
	building := rect(0, 0, 200, 100) // area = 20_000 (2x = 40_000)
	defer delete(building)
	clip := rect(100, 0, 250, 100) // cuts right half: remaining area = 10_000 (2x = 20_000)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)

	outcome := clip_mask_clip_polygons(&mask, {building}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !testing.expectf(t, ok, "expected Replaced, got %v", outcome) {
		return
	}
	if !testing.expect_value(t, len(rings), 1) {
		return
	}
	testing.expect_value(t, polygon_area_2x(rings[:]), 20_000)
	ring := rings[0][:]
	first, last: Maybe([2]i16)
	if len(ring) > 0 {
		first = ring[0]
		last = ring[len(ring) - 1]
	}
	testing.expectf(t, first == last, "%v != %v: output ring must be closed", first, last)
}

@(test)
geometry__tests__exclude_punches_hole_when_clip_is_strictly_inside_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := rect(0, 0, 400, 400) // area = 160_000
	defer delete(outer)
	clip := rect(100, 100, 200, 200) // area = 10_000
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)

	outcome := clip_mask_clip_polygons(&mask, {outer}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !testing.expectf(t, ok, "expected Replaced, got %v", outcome) {
		return
	}
	if !testing.expectf(t, len(rings) == 2, "%v != 2: expected outer ring + 1 hole", len(rings)) {
		return
	}
	testing.expect(t, signed_area_2x(rings[0][:]) > 0, "outer ring must be CW (positive area)")
	testing.expect(t, signed_area_2x(rings[1][:]) < 0, "hole ring must be CCW (negative area)")
	testing.expect_value(t, polygon_area_2x(rings[:]), 300_000) // 2 * (160_000 - 10_000)
}

@(test)
geometry__tests__exclude_with_overlapping_clip_polygons_unions_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	building := rect(0, 0, 300, 100) // area = 30_000
	defer delete(building)
	clip_a := rect(0, 0, 150, 100)
	defer delete(clip_a)
	clip_b := rect(100, 0, 200, 100) // overlaps clip_a on [100, 150]
	defer delete(clip_b)
	mask := clip_mask_from_rings({clip_a, clip_b})
	defer clip_mask_destroy(&mask)

	outcome := clip_mask_clip_polygons(&mask, {building}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !testing.expectf(t, ok, "expected Replaced, got %v", outcome) {
		return
	}
	// Union of clip_a and clip_b is [0, 200] x [0, 100], leaving [200, 300] x [0, 100] (area = 10_000).
	testing.expect_value(t, polygon_area_2x(rings[:]), 20_000)
}

@(test)
geometry__tests__exclude_leaves_disjoint_polygon_unchanged :: proc(t: ^testing.T) {
	testkit.begin(t)
	building := rect(500, 500, 700, 700)
	defer delete(building)
	clip := rect(0, 0, 200, 200)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)
	outcome := clip_mask_clip_polygons(&mask, {building}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	expected := Clip_Outcome(Clip_Outcome_Unchanged{})
	testing.expectf(t, clip_outcome_equal(&outcome, &expected), "%v != %v", outcome, expected)
}

@(test)
geometry__tests__exclude_drops_completely_covered_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	building := rect(100, 100, 200, 200)
	defer delete(building)
	clip := rect(50, 50, 250, 250)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)
	outcome := clip_mask_clip_polygons(&mask, {building}, .Exclude)
	defer clip_outcome_destroy(&outcome)
	expected := Clip_Outcome(Clip_Outcome_Dropped{})
	testing.expectf(t, clip_outcome_equal(&outcome, &expected), "%v != %v", outcome, expected)
}

@(test)
geometry__tests__include_keeps_only_intersection_and_drops_outside :: proc(t: ^testing.T) {
	testkit.begin(t)
	building_inside := rect(50, 50, 250, 150)
	defer delete(building_inside)
	building_outside := rect(500, 500, 600, 600)
	defer delete(building_outside)
	clip := rect(100, 0, 200, 200)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)

	outcome := clip_mask_clip_polygons(&mask, {building_inside, building_outside}, .Include)
	defer clip_outcome_destroy(&outcome)
	rings, ok := outcome.([dynamic][dynamic][2]i16)
	if !testing.expectf(t, ok, "expected Replaced, got %v", outcome) {
		return
	}
	// Intersection is [100, 200] x [50, 150] -> area 10_000 (2x = 20_000).
	testing.expect_value(t, polygon_area_2x(rings[:]), 20_000)
}

@(test)
geometry__tests__clip_points_respects_holes_and_modes :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := rect(0, 0, 400, 400)
	defer delete(outer)
	hole := hole_rect(100, 100, 300, 300)
	defer delete(hole)
	mask := clip_mask_from_rings({outer, hole})
	defer clip_mask_destroy(&mask)
	pts_ring := slice.clone_to_dynamic(
	[][2]i16 {
		{50, 50}, // inside ring (clipped)
		{200, 200}, // inside hole (not in clip mask)
		{500, 500}, // outside
	},
	)
	defer delete(pts_ring)
	pts := [][dynamic][2]i16{pts_ring}

	excluded := clip_mask_clip_points(&mask, pts, .Exclude)
	defer clip_outcome_destroy(&excluded)
	expected_excluded_rings := make([dynamic][dynamic][2]i16)
	append(&expected_excluded_rings, slice.clone_to_dynamic([][2]i16{{200, 200}, {500, 500}}))
	expected_excluded := Clip_Outcome(expected_excluded_rings)
	defer clip_outcome_destroy(&expected_excluded)
	testing.expectf(t, clip_outcome_equal(&excluded, &expected_excluded), "%v != %v", excluded, expected_excluded)

	included := clip_mask_clip_points(&mask, pts, .Include)
	defer clip_outcome_destroy(&included)
	expected_included_rings := make([dynamic][dynamic][2]i16)
	append(&expected_included_rings, slice.clone_to_dynamic([][2]i16{{50, 50}}))
	expected_included := Clip_Outcome(expected_included_rings)
	defer clip_outcome_destroy(&expected_included)
	testing.expectf(t, clip_outcome_equal(&included, &expected_included), "%v != %v", included, expected_included)
}

@(test)
geometry__tests__clip_lines_splits_segment_crossing_clip_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	clip := rect(100, 0, 200, 200)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)
	line_ring := slice.clone_to_dynamic([][2]i16{{0, 100}, {300, 100}})
	defer delete(line_ring)
	line := [][dynamic][2]i16{line_ring}

	excluded_outcome := clip_mask_clip_lines(&mask, line, .Exclude)
	defer clip_outcome_destroy(&excluded_outcome)
	excluded, excluded_ok := excluded_outcome.([dynamic][dynamic][2]i16)
	if !testing.expect(t, excluded_ok, "expected Replaced for excluded line") {
		return
	}
	if !testing.expectf(
		t,
		len(excluded) == 2,
		"%v != 2: line should split into two pieces outside the clip box",
		len(excluded),
	) {
		return
	}
	total_len: i32
	for seg in excluded {
		total_len += i32(abs(seg[1].x - seg[0].x))
	}
	testing.expect_value(t, total_len, 200)

	included_outcome := clip_mask_clip_lines(&mask, line, .Include)
	defer clip_outcome_destroy(&included_outcome)
	included, included_ok := included_outcome.([dynamic][dynamic][2]i16)
	if !testing.expect(t, included_ok, "expected Replaced for included line") {
		return
	}
	if !testing.expect_value(t, len(included), 1) {
		return
	}
	inc_len := i32(abs(included[0][1].x - included[0][0].x))
	testing.expect_value(t, inc_len, 100)
}

// Reading the goldens

// At most this many mismatches are reported per test.
MAX_REPORTED :: 10

// The rows of `testdata/<name>`, each split at its tabs, in temp memory. Fails
// the test, and returns none, when it can't be read or a row has not `fields`
// fields.
golden_rows :: proc(t: ^testing.T, name: string, fields: int) -> [][]string {
	path := testkit.package_file(fmt.tprintf("testdata/%s", name))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	for line in strings.split(string(data), "\n", context.temp_allocator) {
		if line == "" || line[0] == '#' {
			continue
		}
		row := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(row) == fields, "%s: a row with %v fields", path, len(row)) {
			return nil
		}
		append(&rows, row)
	}
	testing.expect(t, len(rows) > 0, "no rows")
	return rows[:]
}

// A cursor over the integers of one field.
Integers :: struct {
	items: []string,
	next:  int,
}

integers_of :: proc(field: string) -> Integers {
	return {items = strings.split(field, " ", context.temp_allocator)}
}

next_int :: proc(it: ^Integers) -> int {
	value, ok := strconv.parse_int(it.items[it.next], 10)
	assert(ok, "a golden field is not an integer")
	it.next += 1
	return value
}

next_ring :: proc(it: ^Integers, count: int) -> [dynamic][2]i16 {
	ring := make([dynamic][2]i16, 0, count, context.temp_allocator)
	for _ in 0 ..< count {
		x := i16(next_int(it))
		y := i16(next_int(it))
		append(&ring, [2]i16{x, y})
	}
	return ring
}

next_rings :: proc(it: ^Integers) -> [][dynamic][2]i16 {
	rings := make([][dynamic][2]i16, next_int(it), context.temp_allocator)
	for &ring in rings {
		ring = next_ring(it, next_int(it))
	}
	return rings
}

write_rings :: proc(b: ^strings.Builder, rings: [][][2]i16) {
	fmt.sbprintf(b, "%d", len(rings))
	for ring in rings {
		fmt.sbprintf(b, " %d", len(ring))
		for point in ring {
			fmt.sbprintf(b, " %d %d", point.x, point.y)
		}
	}
}

// The outcome as the golden writes it, in temp memory.
outcome_text :: proc(outcome: ^Clip_Outcome) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch rings in outcome {
	case Clip_Outcome_Unchanged:
		strings.write_string(&b, "U")
	case Clip_Outcome_Dropped:
		strings.write_string(&b, "D")
	case [dynamic][dynamic][2]i16:
		slices := make([dynamic][][2]i16, context.temp_allocator)
		for ring in rings {
			append(&slices, ring[:])
		}
		write_rings(&b, slices[:])
	}
	return strings.to_string(b)
}

@(test)
port__geometry__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	NAMES :: [6]string {
		"points excluded",
		"lines excluded",
		"polygons excluded",
		"points included",
		"lines included",
		"polygons included",
	}
	reported := 0
	for row, i in golden_rows(t, "geometry.txt", 9) {
		clip_field, subject_field := integers_of(row[0]), integers_of(row[1])
		clip, subject := next_rings(&clip_field), next_rings(&subject_field)
		mask := clip_mask_from_rings(clip)
		defer clip_mask_destroy(&mask)

		bbox_text := "-"
		if bbox, ok := mask.union_bbox.?; ok {
			bbox_text = fmt.tprintf("%d %d %d %d", bbox[0], bbox[1], bbox[2], bbox[3])
		}
		if bbox_text != row[2] && reported < MAX_REPORTED {
			reported += 1
			testing.expectf(t, false, "row %v, bbox: %s != %s", i, bbox_text, row[2])
		}

		outcomes := [6]Clip_Outcome {
			clip_mask_clip_points(&mask, subject, .Exclude),
			clip_mask_clip_lines(&mask, subject, .Exclude),
			clip_mask_clip_polygons(&mask, subject, .Exclude),
			clip_mask_clip_points(&mask, subject, .Include),
			clip_mask_clip_lines(&mask, subject, .Include),
			clip_mask_clip_polygons(&mask, subject, .Include),
		}
		names := NAMES
		for &outcome, j in outcomes {
			defer clip_outcome_destroy(&outcome)
			text := outcome_text(&outcome)
			if text != row[3 + j] && reported < MAX_REPORTED {
				reported += 1
				testing.expectf(t, false, "row %v, %s: %s != %s", i, names[j], text, row[3 + j])
			}
		}
	}
}

@(test)
port__geometry__clones_and_equality_of_outcomes :: proc(t: ^testing.T) {
	testkit.begin(t)
	building := rect(0, 0, 200, 100)
	defer delete(building)
	clip := rect(50, 25, 100, 50)
	defer delete(clip)
	mask := clip_mask_from_rings({clip})
	defer clip_mask_destroy(&mask)
	replaced := clip_mask_clip_polygons(&mask, {building}, .Exclude)
	defer clip_outcome_destroy(&replaced)
	unchanged := Clip_Outcome(Clip_Outcome_Unchanged{})
	dropped := Clip_Outcome(Clip_Outcome_Dropped{})

	clone := clip_outcome_clone(&replaced)
	defer clip_outcome_destroy(&clone)
	testing.expect(t, clip_outcome_equal(&clone, &replaced))
	testing.expect(t, !clip_outcome_equal(&clone, &unchanged))
	testing.expect(t, !clip_outcome_equal(&unchanged, &clone))
	testing.expect(t, !clip_outcome_equal(&dropped, &clone))
	testing.expect(t, !clip_outcome_equal(&dropped, &unchanged))
	unchanged_clone, dropped_clone := clip_outcome_clone(&unchanged), clip_outcome_clone(&dropped)
	testing.expect(t, clip_outcome_equal(&unchanged_clone, &unchanged))
	testing.expect(t, clip_outcome_equal(&dropped_clone, &dropped))

	rings, ok := &clone.([dynamic][dynamic][2]i16)
	if !testing.expect(t, ok) {
		return
	}
	rings[1][2].y += 1
	testing.expect(t, !clip_outcome_equal(&clone, &replaced), "the clone's last ring differs")
	hole := pop(rings)
	delete(hole)
	testing.expect(t, !clip_outcome_equal(&clone, &replaced), "the clone has fewer rings")

	clip_outcome_destroy(&clone)
	testing.expect(t, clip_outcome_equal(&clone, &unchanged))
	clip_outcome_destroy(&clone)
}

// The members

@(test)
port__members__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers_member: Clip_Layers_Member
	mode_member: Clip_Mode_Member
	// Neither member compiles an expression.
	cx: ^mln_plugin.Expr_Compile_Cx
	for row in golden_rows(t, "members.txt", 3) {
		value: support.Erased
		err: mln_plugin.Error
		if row[0] == "clip-layers" {
			value, err = clip_layers_member_type.parse(&layers_member, row[1], cx, context.allocator)
		} else {
			value, err = clip_mode_member_type.parse(&mode_member, row[1], cx, context.allocator)
		}
		defer support.erased_destroy(&value)
		b := strings.builder_make(context.temp_allocator)
		if err != nil {
			strings.write_string(&b, "err ")
			mln_plugin.error_format(&b, err)
			testing.expect(t, value.ptr == nil, "a value beside an error")
		} else if layers, is_layers := support.erased_get(value, Clip_Layers); is_layers {
			strings.write_string(&b, "layers ")
			strings.write_string(&b, strings.join(layers.ids[:], "|", context.temp_allocator))
		} else if mode, is_mode := support.erased_get(value, Clip_Mode); is_mode {
			names := clip_mode_debug_names
			strings.write_string(&b, "mode ")
			strings.write_string(&b, names[mode^])
		}
		testing.expectf(
			t,
			strings.to_string(b) == row[2],
			"%s %s: %s != %s",
			row[0],
			row[1],
			strings.to_string(b),
			row[2],
		)
	}
}

@(test)
port__members__clones_and_equality_of_clip_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := Clip_Layers{make([dynamic]string)}
	append(&layers.ids, strings.clone("a"), strings.clone("b"))
	defer clip_layers_destroy(&layers)
	clone := clip_layers_clone(&layers)
	defer clip_layers_destroy(&clone)
	testing.expect(t, clip_layers_equal(&clone, &layers))
	testing.expect(t, raw_data(clone.ids[0]) != raw_data(layers.ids[0]), "the clone owns its strings")
	slice.reverse(clone.ids[:])
	testing.expect(t, !clip_layers_equal(&clone, &layers), "the order counts")
	clip_layers_destroy(&clone)
	testing.expect(t, !clip_layers_equal(&clone, &layers))
	clip_layers_destroy(&clone)
}

// The transform

Test_Feature :: struct {
	feature_type: mln_plugin.Feature_Type,
	bounds:       Maybe([4]i16),
	rings:        []Maybe([dynamic][2]i16),
}

next_features :: proc(it: ^Integers) -> []Test_Feature {
	features := make([]Test_Feature, next_int(it), context.temp_allocator)
	for &feature in features {
		feature.feature_type = mln_plugin.Feature_Type(next_int(it))
		if next_int(it) == 1 {
			bounds: [4]i16
			for &bound in bounds {
				bound = i16(next_int(it))
			}
			feature.bounds = bounds
		}
		feature.rings = make([]Maybe([dynamic][2]i16), next_int(it), context.temp_allocator)
		for &ring in feature.rings {
			if count := next_int(it); count >= 0 {
				ring = next_ring(it, count)
			}
		}
	}
	return features
}

// A tile's features, and the index whose load fails (-1: none).
Test_Cx :: struct {
	feature_transform_cx_backend: mln_plugin.Feature_Transform_Cx,
	config:                       []u8,
	aux, features:                []Test_Feature,
	fail_aux, fail_feature:       int,
	loaded_aux, loaded:           int,
}

@(rodata)
test_cx_vtable := mln_plugin.Feature_Transform_Cx_VTable {
	config = proc(backend: ^mln_plugin.Feature_Transform_Cx) -> []u8 {
		return test_cx_of(backend).config
	},
	feature_count = proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
		return len(test_cx_of(backend).features)
	},
	load_feature = proc(
		backend: ^mln_plugin.Feature_Transform_Cx,
		index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Transform_Feature_Info,
		err: mln_plugin.Error,
	) {
		self := test_cx_of(backend)
		self.loaded = index
		return load_test_feature(self.features, index, self.fail_feature, "feature", allocator)
	},
	feature_ring = proc(backend: ^mln_plugin.Feature_Transform_Cx, ring_index: int) -> (ring: [][2]i16, ok: bool) {
		self := test_cx_of(backend)
		points := self.features[self.loaded].rings[ring_index].? or_return
		return points[:], true
	},
	aux_feature_count = proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
		return len(test_cx_of(backend).aux)
	},
	load_aux_feature = proc(
		backend: ^mln_plugin.Feature_Transform_Cx,
		index: int,
		allocator: runtime.Allocator,
	) -> (
		info: mln_plugin.Transform_Feature_Info,
		err: mln_plugin.Error,
	) {
		self := test_cx_of(backend)
		self.loaded_aux = index
		return load_test_feature(self.aux, index, self.fail_aux, "aux feature", allocator)
	},
	aux_feature_ring = proc(backend: ^mln_plugin.Feature_Transform_Cx, ring_index: int) -> (ring: [][2]i16, ok: bool) {
		self := test_cx_of(backend)
		points := self.aux[self.loaded_aux].rings[ring_index].? or_return
		return points[:], true
	},
}

test_cx_of :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> ^Test_Cx {
	return container_of(backend, Test_Cx, "feature_transform_cx_backend")
}

// Every feature has a string id, so that a transform that does not free an
// info leaks.
load_test_feature :: proc(
	features: []Test_Feature,
	index, fail: int,
	what: string,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	if index == fail {
		return {}, mln_plugin.error_invalid_state(fmt.tprintf("%s %d", what, index))
	}
	feature := &features[index]
	info = {
		feature_index = index,
		feature_type  = feature.feature_type,
		ring_count    = len(feature.rings),
		id            = mln_plugin.Feature_Id(strings.clone("id", allocator)),
		bounds        = feature.bounds,
	}
	return info, nil
}

// Writes the edits a transform makes, and fails the one of feature `fail`.
Test_Edits :: struct {
	feature_transform_builder_backend: mln_plugin.Feature_Transform_Builder,
	text:                              strings.Builder,
	fail:                              int,
}

@(rodata)
test_edits_vtable := mln_plugin.Feature_Transform_Builder_VTable {
	drop_feature = proc(backend: ^mln_plugin.Feature_Transform_Builder, index: int) -> mln_plugin.Error {
		self := container_of(backend, Test_Edits, "feature_transform_builder_backend")
		if index == self.fail {
			return mln_plugin.error_invalid_state(fmt.tprintf("edit %d", index))
		}
		fmt.sbprintf(&self.text, "D %d;", index)
		return nil
	},
	replace_geometry = proc(
		backend: ^mln_plugin.Feature_Transform_Builder,
		index: int,
		feature_type: mln_plugin.Feature_Type,
		rings: [][][2]i16,
	) -> mln_plugin.Error {
		self := container_of(backend, Test_Edits, "feature_transform_builder_backend")
		if index == self.fail {
			return mln_plugin.error_invalid_state(fmt.tprintf("edit %d", index))
		}
		fmt.sbprintf(&self.text, "R %d %d ", index, int(feature_type))
		write_rings(&self.text, rings)
		strings.write_byte(&self.text, ';')
		return nil
	},
}

@(test)
port__transform__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	reported := 0
	for row, i in golden_rows(t, "transform.txt", 5) {
		config_field, aux_field := integers_of(row[0]), integers_of(row[1])
		features_field, fail_field := integers_of(row[2]), integers_of(row[3])
		config := make([]u8, next_int(&config_field), context.temp_allocator)
		for &byte_ in config {
			byte_ = u8(next_int(&config_field))
		}
		backend := Test_Cx {
			feature_transform_cx_backend = {&test_cx_vtable},
			config                       = config,
			aux                          = next_features(&aux_field),
			features                     = next_features(&features_field),
			fail_aux                     = next_int(&fail_field),
			fail_feature                 = next_int(&fail_field),
		}
		edits := Test_Edits {
			feature_transform_builder_backend = {&test_edits_vtable},
			text                              = strings.builder_make(context.temp_allocator),
			fail                              = next_int(&fail_field),
		}
		cx := &backend.feature_transform_cx_backend
		out := &edits.feature_transform_builder_backend
		clip_transform: Clip_Transform
		if err := clip_transform_type.transform(&clip_transform, cx, out); err != nil {
			strings.write_string(&edits.text, "err ")
			mln_plugin.error_format(&edits.text, err)
		} else {
			strings.write_string(&edits.text, "ok")
		}
		if text := strings.to_string(edits.text); text != row[4] && reported < MAX_REPORTED {
			reported += 1
			testing.expectf(t, false, "row %v: %s != %s", i, text, row[4])
		}
	}
}

// One layer of a style, with its `clip-layers` and `clip-mode` members (unset
// when zero).
Test_Layer :: struct {
	id:         Maybe(string),
	layer_type: Maybe(string),
	hidden:     bool,
	targets:    any,
	mode:       any,
}

Test_Style :: struct {
	style_view_backend: mln_plugin.Style_View,
	layers:             []Test_Layer,
}

@(rodata)
test_style_vtable := mln_plugin.Style_View_VTable {
	layer_count = proc(backend: ^mln_plugin.Style_View) -> int {
		return len(test_style_of(backend).layers)
	},
	layer_id = proc(backend: ^mln_plugin.Style_View, index: int) -> (id: string, ok: bool) {
		return test_style_of(backend).layers[index].id.?
	},
	layer_type = proc(backend: ^mln_plugin.Style_View, index: int) -> (layer_type: string, ok: bool) {
		return test_style_of(backend).layers[index].layer_type.?
	},
	layer_visible = proc(backend: ^mln_plugin.Style_View, index: int) -> bool {
		return !test_style_of(backend).layers[index].hidden
	},
	layer_member_any = proc(backend: ^mln_plugin.Style_View, index: int, name: string) -> any {
		value: any
		switch name {
		case CLIP_LAYERS_MEMBER:
			value = test_style_of(backend).layers[index].targets
		case CLIP_MODE_MEMBER:
			value = test_style_of(backend).layers[index].mode
		}
		return value
	},
}

test_style_of :: proc(backend: ^mln_plugin.Style_View) -> ^Test_Style {
	return container_of(backend, Test_Style, "style_view_backend")
}

// Writes the attachments a plan makes and refuses the ones to `refused`.
Test_Plan :: struct {
	transform_plan_backend: mln_plugin.Transform_Plan,
	text:                   strings.Builder,
}

@(rodata)
test_plan_vtable := mln_plugin.Transform_Plan_VTable {
	attach = proc(
		backend: ^mln_plugin.Transform_Plan,
		target_layer: string,
		aux: mln_plugin.Transform_Aux,
		config: []u8,
		empty_aux: mln_plugin.Empty_Aux,
	) -> mln_plugin.Error {
		self := container_of(backend, Test_Plan, "transform_plan_backend")
		fmt.sbprintf(&self.text, "%s<-%s %v %v;", target_layer, aux.(string) or_else "?", config, empty_aux)
		if target_layer == "refused" {
			return mln_plugin.error_invalid_argument("refused")
		}
		return nil
	},
}

@(test)
port__transform__plan_attaches_each_visible_clip_layer_to_its_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	one := Clip_Layers{slice.clone_to_dynamic([]string{"refused", "roads"}, context.temp_allocator)}
	two := Clip_Layers{slice.clone_to_dynamic([]string{"roads", "missing"}, context.temp_allocator)}
	exclude, include := Clip_Mode.Exclude, Clip_Mode.Include
	not_a_mode := "include"
	layers := []Test_Layer {
		{id = "roads", layer_type = "line", targets = one},
		{id = "default", layer_type = LAYER_TYPE, targets = one},
		{id = "include", layer_type = LAYER_TYPE, targets = two, mode = include},
		{id = "hidden", layer_type = LAYER_TYPE, hidden = true, targets = one},
		{layer_type = LAYER_TYPE, targets = one},
		{id = "typeless", targets = one},
		{id = "targetless", layer_type = LAYER_TYPE, mode = include},
		{id = "mistyped", layer_type = LAYER_TYPE, targets = not_a_mode},
		{id = "exclude", layer_type = LAYER_TYPE, targets = two, mode = exclude},
		{id = "mistyped-mode", layer_type = LAYER_TYPE, targets = one, mode = not_a_mode},
	}
	backend := Test_Style{{&test_style_vtable}, layers}
	recorded := Test_Plan{{&test_plan_vtable}, strings.builder_make(context.temp_allocator)}
	style := &backend.style_view_backend
	plan := &recorded.transform_plan_backend
	clip_transform: Clip_Transform
	clip_transform_type.plan(&clip_transform, style, plan)
	testing.expect_value(
		t,
		strings.to_string(recorded.text),
		"refused<-default [0] Pass_Through;roads<-default [0] Pass_Through;" +
		"roads<-include [1] Run;missing<-include [1] Run;" +
		"roads<-exclude [0] Pass_Through;missing<-exclude [0] Pass_Through;" +
		"refused<-mistyped-mode [0] Pass_Through;roads<-mistyped-mode [0] Pass_Through;",
	)
}

// `register`

// Writes what a plugin registers and fails its registration `fail` (from 0;
// -1: none).
Test_Registrar :: struct {
	plugin_registrar: mln_plugin.Plugin_Registrar,
	text:             strings.Builder,
	count, fail:      int,
}

@(rodata)
test_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_layer_plugin = proc(
		registrar: ^mln_plugin.Plugin_Registrar,
		plugin: support.Erased,
		table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	) -> (
		err: mln_plugin.Error,
	) {
		plugin := plugin
		defer support.erased_destroy(&plugin)
		desc := table.desc((^struct{})(plugin.ptr))
		return test_registrar_add(registrar, "layer", desc.name, desc.input)
	},
	add_member_plugin = proc(
		registrar: ^mln_plugin.Plugin_Registrar,
		member: support.Erased,
		table: ^mln_plugin.Style_Member_Type(struct {}),
	) -> (
		err: mln_plugin.Error,
	) {
		member := member
		defer support.erased_destroy(&member)
		self := (^struct{})(member.ptr)
		return test_registrar_add(registrar, "member", table.name, table.place(self))
	},
	add_feature_transform_plugin = proc(
		registrar: ^mln_plugin.Plugin_Registrar,
		transform: support.Erased,
		table: ^mln_plugin.Feature_Transform_Type(struct {}),
	) -> (
		err: mln_plugin.Error,
	) {
		transform := transform
		defer support.erased_destroy(&transform)
		return test_registrar_add(registrar, "transform", table.name, nil)
	},
}

test_registrar_add :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	kind, name: string,
	detail: any,
) -> mln_plugin.Error {
	self := container_of(registrar, Test_Registrar, "plugin_registrar")
	if self.count == self.fail {
		return mln_plugin.error_invalid_state(fmt.tprintf("%s %s", kind, name))
	}
	self.count += 1
	fmt.sbprintf(&self.text, "%s %s %v;", kind, name, detail)
	return nil
}

@(test)
port__lib__register_adds_the_members_the_layer_and_the_transform_and_stops_at_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	added := [4]string {
		"member org.maplibre.mlnrs.plugin:clip-layers Layer;",
		"member org.maplibre.mlnrs.plugin:clip-mode Layer;",
		"layer org.maplibre.mlnrs.plugin.clip Geometry_Data;",
		"transform org.maplibre.mlnrs.plugin.clip <nil>;",
	}
	for fail in -1 ..< len(added) {
		registrar := Test_Registrar {
			plugin_registrar = {&test_registrar_vtable},
			text             = strings.builder_make(context.temp_allocator),
			fail             = fail,
		}
		err := register(&registrar.plugin_registrar)
		testing.expect_value(t, err != nil, fail >= 0)
		expected := added[:] if fail < 0 else added[:fail]
		testing.expect_value(
			t,
			strings.to_string(registrar.text),
			strings.concatenate(expected, context.temp_allocator),
		)
	}
}

// Whether `a` and `b` are the same outcome, a replaced one's rings and their
// points included.
clip_outcome_equal :: proc(a, b: ^Clip_Outcome) -> bool {
	equal: bool
	switch a_rings in a {
	case Clip_Outcome_Unchanged:
		_, equal = b.(Clip_Outcome_Unchanged)
	case Clip_Outcome_Dropped:
		_, equal = b.(Clip_Outcome_Dropped)
	case [dynamic][dynamic][2]i16:
		b_rings, ok := b.([dynamic][dynamic][2]i16)
		equal = ok && rings_equal(a_rings[:], b_rings[:])
	}
	return equal
}
