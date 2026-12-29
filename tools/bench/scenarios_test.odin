#+test
#+private file
package mln_tools_bench

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
scenarios__tests__names_are_unique_paths_under_their_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := make(map[string]struct{})
	defer delete(names)
	it: All_Iter
	for scenario in all_next(&it) {
		name := scenario.name
		testing.expectf(t, name not_in names, "%s twice", name)
		names[name] = {}
		segments := strings.split(name, "/")
		defer delete(segments)
		testing.expectf(t, len(segments) >= 3, "%s: kind/subject/case", name)
		text := serde_json.write_document(&scenario.kind, kind_to_json)
		defer delete(text)
		kind, err := serde_json.from_str(text)
		defer serde_json.value_destroy(&kind)
		testing.expect(t, err == nil)
		testing.expectf(t, serde_json.value_equal(segments[0], kind), "%s: its kind first", name)
		for segment in segments {
			testing.expectf(t, segment != "" && is_name(segment), "%s: segments of a-z, 0-9 and -", name)
		}
		testing.expectf(t, strings.has_suffix(scenario.question, "?"), "%s: its question", name)
	}
}

// Whether `segment` has only a-z, 0-9 and -.
is_name :: proc(segment: string) -> bool {
	for c in segment {
		switch c {
		case 'a' ..= 'z', '0' ..= '9', '-':
		case:
			return false
		}
	}
	return true
}

@(test)
scenarios__tests__filters_match_parts_of_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	micro := select({"micro/"})
	defer delete(micro, context.allocator)
	for scenario in micro {
		testing.expect(t, strings.has_prefix(scenario.name, "micro/"))
	}
	every := select(nil)
	defer delete(every, context.allocator)
	count := 0
	it: All_Iter
	for _ in all_next(&it) {
		count += 1
	}
	testing.expect_value(t, len(every), count)
}

// What `mln-bench list` prints for these filters, as the oracle does: the
// scenarios whose names contain any of them, once each, in the order of the
// tables.
@(test)
port__scenarios__any_of_the_filters_selects :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := []string {
		"micro/draw/circle/globe",
		"micro/draw/circle/globe-map",
		"micro/draw/heatmap/globe",
		"macro/load/globe",
		"macro/frame/globe",
		"macro/frame/buildings-globe",
		"macro/query/point",
		"macro/query/view",
	}
	selected := select({"query/", "globe", "point"})
	defer delete(selected, context.allocator)
	names := make([dynamic]string, context.temp_allocator)
	for scenario in selected {
		append(&names, scenario.name)
		testing.expect_value(t, find(scenario.name), scenario)
	}
	testing.expectf(t, slice.equal(names[:], expected), "%v", names)
	nothing := select({"nothing"})
	defer delete(nothing, context.allocator)
	testing.expect_value(t, len(nothing), 0)
	// A whole name, not a part of one.
	testing.expect(t, find("macro/frame/buildings-") == nil)
}
