#+test
#+private file

package mln_third_party_mlt_core

import "core:testing"

import "mln:support/testkit"

@(test)
port__encoder__geometry__streams__tests__test_build_morton_dict :: proc(t: ^testing.T) {
	testkit.begin(t)
	meta := Morton {
		bits  = 4,
		shift = 0,
	}
	// vertices: [x0,y0, x1,y1, x2,y2, x3,y3] - repeat (1,2) to test dedup
	vertices := [?]i32{1, 2, 3, 4, 1, 2, 0, 0}
	dict, offsets, err := build_morton_dict(vertices[:], meta, context.allocator)
	defer delete(dict)
	defer delete(offsets)
	testing.expect_value(t, err, nil)

	sorted := true
	for i in 1 ..< len(dict) {
		if !(dict[i - 1] < dict[i]) {
			sorted = false
		}
	}
	testing.expect(t, sorted, "dict not sorted/unique")
	testing.expect_value(t, len(offsets), 4) // offsets length == number of vertex pairs
	if len(offsets) == 4 {
		testing.expect_value(t, offsets[0], offsets[2]) // duplicate (1,2) should share index
	}
	in_range := true
	for o in offsets {
		if !(int(o) < len(dict)) {
			in_range = false
		}
	}
	testing.expect(t, in_range)
}

@(test)
port__encoder__geometry__streams__tests__test_encode_root_length_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Single Polygon geometry (no Multi)
	types := [?]Geometry_Type{.Polygon}
	offsets := [?]u32{0, 1} // One polygon

	lengths := encode_root_length_stream(types[:], offsets[:], .Polygon)
	// Polygon == buffer_id, so no length encoded
	testing.expect_value(t, len(lengths), 0)
	delete(lengths)

	// MultiPolygon needs length encoded
	types2 := [?]Geometry_Type{.Multi_Polygon}
	offsets2 := [?]u32{0, 2} // MultiPolygon with 2 polygons

	lengths = encode_root_length_stream(types2[:], offsets2[:], .Polygon)
	defer delete(lengths)
	testing.expect(t, len(lengths) == 1 && lengths[0] == 2)
}
