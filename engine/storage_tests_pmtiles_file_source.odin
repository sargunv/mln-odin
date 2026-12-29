#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The `pmtiles://file://` URL of the fixture `file_name`. In temp memory.
fixture_url :: proc(file_name: string) -> string {
	return fmt.tprintf("%s%s%s/%s", PMTILES_PROTOCOL, FILE_PROTOCOL, fixture("storage/pmtiles"), file_name)
}

// The caller releases it.
//
// The thread that answers a request holds the loader below the source for a
// moment after it answered, so the loader, and with it that thread's own pool,
// may end on that thread, after the test: a test that asks for a resource
// allocates from `support.process_allocator()`, the resource too, whose order
// that thread shares.
pmtiles_file_source :: proc() -> ^PM_Tiles_File_Source {
	options := RESOURCE_OPTIONS_DEFAULT
	pool_ := storage_tests_pool()
	defer pool_destroy(&pool_)
	loader := loader_create(&options, &pool_)
	return pm_tiles_file_source_create(&loader.file_source, storage_tests_pool())
}

// Free it with `resource_destroy`.
tile :: proc(file_name: string, z: u8) -> Resource {
	return resource_tile(fixture_url(file_name), 1.0, 0, 0, z, tile_addressing_from_scheme(.Xyz), .Image, .All)
}

@(test)
storage__tests__pmtiles_file_source__it_loads_pmtiles_urls :: proc(t: ^testing.T) {
	testkit.begin(t)
	fs := pmtiles_file_source()
	defer support.arc_release(fs)
	style := resource_style("pmtiles:///test", context.temp_allocator)
	testing.expect(t, file_source_can_request(&fs.file_source, &style))
	for url in ([]string{"pmtile://test", "pmtiles:", ""}) {
		resource := resource_style(url, context.temp_allocator)
		testing.expectf(t, !file_source_can_request(&fs.file_source, &resource), "%s", url)
	}
}

@(test)
storage__tests__pmtiles_file_source__an_archive_answers_with_its_tilejson :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	fs := pmtiles_file_source()
	defer support.arc_release(fs)
	resource := resource_make(.Unknown, fixture_url("geography-class-png.pmtiles"))
	defer resource_destroy(&resource)
	res := answer(&fs.file_source, &resource)
	defer response_destroy(&res)
	testing.expect(t, response_error_ref(&res) == nil)
	data := response_data(&res)
	if !testing.expect(t, data != nil, "data") {
		return
	}
	tilejson, err := serde_json.from_slice(data.bytes[:], context.temp_allocator)
	testing.expect(t, err == nil, "JSON")
	tile_url, is_str := serde_json.value_as_str(
		serde_json.value_index_array(serde_json.value_index(tilejson, "tiles"), 0),
	)
	testing.expect(t, is_str, "tile URL")
	testing.expect(t, strings.has_suffix(tile_url, "geography-class-png.pmtiles"))
	scheme, _ := serde_json.value_as_str(serde_json.value_index(tilejson, "scheme"))
	testing.expect_value(t, scheme, "xyz")
	min_zoom, has_min := serde_json.value_as_i64(serde_json.value_index(tilejson, "minzoom"))
	max_zoom, has_max := serde_json.value_as_i64(serde_json.value_index(tilejson, "maxzoom"))
	testing.expect(t, has_min && has_max)
	testing.expect_value(t, [2]i64{min_zoom, max_zoom}, [2]i64{0, 1})
	bounds, bounds_err := serde_json.from_str("[-180.0, -85.0511, 180.0, 85.0511]", context.temp_allocator)
	testing.expect(t, bounds_err == nil)
	testing.expect(t, serde_json.value_equal(serde_json.value_index(tilejson, "bounds"), bounds))
	attribution, _ := serde_json.value_as_str(serde_json.value_index(tilejson, "attribution"))
	testing.expect_value(t, attribution, "TileMill")
}

// A tile's data, or past the archive's tiles, an answer that the tileset
// doesn't have the tile. Tiles stored uncompressed in an archive whose
// header says gzip pass through.
@(test)
storage__tests__pmtiles_file_source__a_tile_answers_with_its_data_or_as_not_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Case :: struct {
		file_name: string,
		z:         u8,
		has_data:  bool,
	}
	fs := pmtiles_file_source()
	defer support.arc_release(fs)
	cases := []Case {
		{"geography-class-png.pmtiles", 0, true},
		{"geography-class-png.pmtiles", 4, false},
		{"uncompressed-tiles.pmtiles", 0, true},
	}
	for c_ in cases {
		resource := tile(c_.file_name, c_.z)
		defer resource_destroy(&resource)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		testing.expectf(t, response_error_ref(&res) == nil, "%s %d", c_.file_name, c_.z)
		testing.expectf(
			t,
			(response_data(&res) != nil) == c_.has_data && response_is_absent_tile(&res) == !c_.has_data,
			"%s %d",
			c_.file_name,
			c_.z,
		)
	}
}

// An archive that can't be read, or whose gzip data is corrupt, answers
// with an error.
@(test)
storage__tests__pmtiles_file_source__an_archive_it_cannot_read_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Case :: struct {
		resource: Resource,
		reason:   Reason,
		message:  string,
	}
	cases := []Case {
		{resource_make(.Unknown, fixture_url("does_not_exist")), .Not_Found, "Cannot find file"},
		{tile("corrupt-gzip-tile.pmtiles", 0), .Other, "Error decompressing PMTiles tile:"},
		{
			resource_make(.Unknown, fixture_url("corrupt-gzip-metadata.pmtiles")),
			.Other,
			"Error decompressing PMTiles metadata:",
		},
	}
	fs := pmtiles_file_source()
	defer support.arc_release(fs)
	for &c_ in cases {
		defer resource_destroy(&c_.resource)
		res := answer(&fs.file_source, &c_.resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if !testing.expectf(t, error != nil, "%s: %v", c_.resource.url, res) {
			continue
		}
		testing.expectf(t, error.reason == c_.reason, "%s: %v", c_.resource.url, error.reason)
		testing.expectf(t, strings.contains(error.message, c_.message), "%s", error.message)
	}
}
