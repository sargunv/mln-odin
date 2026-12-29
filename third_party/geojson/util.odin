package mln_third_party_geojson

import "base:runtime"

import serde_json "mln:third_party/serde_json"

// Makes empty foreign members nil. They came from `allocator`.
@(private)
normalize_foreign_members :: proc(fm: ^Maybe(Json_Object), allocator: runtime.Allocator) {
	if some_fm, ok := &fm.?; ok && len(some_fm) == 0 {
		serde_json.object_destroy(some_fm, allocator)
		fm^ = nil
	}
}
