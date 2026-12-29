#+test
#+private file
package mln_tools_render_test

import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A row of the test's table. Its JSON is in temp memory.
Case :: struct {
	sources:  serde_json.Value,
	layers:   serde_json.Value,
	expected: Maybe(string),
}

@(test)
overlays__tests__tile_source_prefers_vector_then_detail_then_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	object :: proc(members: ..serde_json.Member) -> serde_json.Value {
		return serde_json.json_object(..members, allocator = context.temp_allocator)
	}
	array :: proc(elements: ..serde_json.Value) -> serde_json.Value {
		return serde_json.json_array(..elements, allocator = context.temp_allocator)
	}
	style :: proc(sources, layers: serde_json.Value) -> serde_json.Value {
		return object({"sources", sources}, {"layers", layers})
	}
	raster :: proc(max_: f64) -> serde_json.Value {
		return object({"type", "raster"}, {"maxzoom", max_})
	}
	vector :: proc(max_: f64) -> serde_json.Value {
		return object({"type", "vector"}, {"maxzoom", max_})
	}
	layer :: proc(source: string) -> serde_json.Value {
		return object({"id", source}, {"type", "fill"}, {"source", source})
	}
	hidden :: proc(source: string) -> serde_json.Value {
		return object({"id", source}, {"type", "fill"}, {"source", source}, {"layout", object({"visibility", "none"})})
	}
	cases := [?]Case {
		{object({"r", raster(19.0)}, {"v", vector(14.0)}), array(layer("r"), layer("v")), "v"},
		{object({"a", raster(10.0)}, {"b", raster(12.0)}), array(layer("a"), layer("b")), "b"},
		{object({"a", vector(14.0)}, {"b", vector(14.0)}), array(layer("b"), layer("a")), "b"},
		{object({"a", vector(14.0)}, {"b", raster(19.0)}), array(hidden("a"), layer("b")), "b"},
		{object({"a", vector(14.0)}), array(object({"id", "bg"}, {"type", "background"})), nil},
	}
	for c in cases {
		style_ := style(c.sources, c.layers)
		source := tile_source(&style_, context.temp_allocator)
		testing.expect_value(t, source, c.expected)
	}
}
