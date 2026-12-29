#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Reads JSON into temp memory.
json_ :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	testing.expectf(t, err == nil, "%v in %s", err, text, loc = loc)
	return value
}

@(test)
storage__archive_tilejson__tests__keeps_the_archives_members_and_drops_mistyped_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	metadata, is_object := json_(
		t,
		`{
			"name": "metadata",
			"attribution": "© OpenStreetMap",
			"description": 7,
			"minzoom": "0",
			"tiles": ["https://elsewhere/{z}/{x}/{y}"],
			"vector_layers": [{ "id": "water", "fields": {} }],
			"type": "baselayer"
		}`,
	).(serde_json.Object)
	if !testing.expect(t, is_object) {
		return
	}
	members := []serde_json.Member {
		{"tiles", json_(t, `["pmtiles://a"]`)},
		{"minzoom", json_(t, `2`)},
		{"name", json_(t, `"archive"`)},
	}
	tilejson := json_(t, archive_tilejson(members, metadata[:], context.temp_allocator))
	expected := json_(
		t,
		`{
			"tilejson": "3.0.0",
			"scheme": "xyz",
			"tiles": ["pmtiles://a"],
			"minzoom": 2,
			"name": "archive",
			"attribution": "© OpenStreetMap",
			"vector_layers": [{ "id": "water", "fields": {} }],
			"type": "baselayer"
		}`,
	)
	testing.expectf(t, serde_json.value_equal(expected, tilejson), "%v", tilejson)
}

// The text keeps the order and the first of the metadata's members of a name,
// but the last of the archive's; of the metadata it drops what only the tiles
// determine and what has the wrong type.
@(test)
port__storage__archive_tilejson__writes_the_members_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	members := []serde_json.Member{{"maxzoom", u64(1)}, {"format", "pbf"}, {"maxzoom", u64(14)}}
	metadata := []serde_json.Member {
		{"bounds", "0,0,1,1"},
		{"center", "0,0"},
		{"maxzoom", "9"},
		{"tilejson", "2.0.0"},
		{"scheme", "tms"},
		{"attribution", nil},
		{"legend", u64(1)},
		{"version", 1.5},
		{"description", "first"},
		{"description", "second"},
		{"vector_layers", "[]"},
		{"ratio", 0.5},
		{"format", "png"},
	}
	testing.expect_value(
		t,
		archive_tilejson(members, metadata, context.temp_allocator),
		`{"tilejson":"3.0.0","scheme":"xyz","maxzoom":14,"format":"pbf","description":"first","ratio":0.5}`,
	)
	strings_ := []serde_json.Member{{"legend", "a"}, {"version", "1"}, {"name", "n"}}
	testing.expect_value(
		t,
		archive_tilejson({}, strings_, context.temp_allocator),
		`{"tilejson":"3.0.0","scheme":"xyz","legend":"a","version":"1","name":"n"}`,
	)
}
