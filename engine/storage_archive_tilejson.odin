package mln_engine

import serde_json "mln:third_party/serde_json"

// The TileJSON that the MBTiles and PMTiles file sources answer a source
// request with.

// The TileJSON of an archive: `members`, which the archive's tiles determine, then each member of
// `metadata` that no earlier one names. Metadata members of the wrong type are dropped, and so are
// those that only the tiles determine, such as `tiles` and the zoom range, whose metadata values
// may be stale or written as strings.
//
// Borrows `members` and `metadata`. Returns memory from `allocator`.
@(private, require_results)
archive_tilejson :: proc(members, metadata: []serde_json.Member, allocator := context.allocator) -> string {
	// The object and its members are borrowed or in temp memory: nothing of it
	// is destroyed. `positions` finds a name's member, as the metadata can have
	// any number of them.
	tilejson := make(serde_json.Object, 0, len(members) + len(metadata) + 2, context.temp_allocator)
	positions := make(map[string]int, context.temp_allocator)
	append(&tilejson, serde_json.Member{"tilejson", "3.0.0"})
	positions["tilejson"] = 0
	append(&tilejson, serde_json.Member{"scheme", "xyz"})
	positions["scheme"] = 1
	for member in members {
		if position, ok := positions[member.key]; ok {
			tilejson[position].value = member.value
			continue
		}
		positions[member.key] = len(tilejson)
		append(&tilejson, member)
	}
	for member in metadata {
		if member.key in positions {
			continue
		}
		switch member.key {
		case "tilejson", "tiles", "scheme", "minzoom", "maxzoom", "bounds", "center":
			continue
		case "attribution", "description", "legend", "name", "version":
			if !serde_json.value_is_string(member.value) {
				continue
			}
		case "vector_layers":
			if !serde_json.value_is_array(member.value) {
				continue
			}
		}
		positions[member.key] = len(tilejson)
		append(&tilejson, member)
	}
	return serde_json.to_string(tilejson, allocator)
}
