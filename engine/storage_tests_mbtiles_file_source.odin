#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:os"
import "core:strings"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"
// feature: sqlite-cache
@(require) import serde_json "mln:third_party/serde_json"

// The URLs, resources and JSON that the helpers make live in temp memory; the
// file sources and their answers are from `context.allocator`, so that a test
// sees their leaks.
//
// `tile`, and what it calls, is outside the `when` below, where Odin rejects a
// file's declaration of a name that another file declares for the package.

// The `mbtiles://` URL of the fixture `file_name`.
fixture_url :: proc(file_name: string) -> string {
	return strings.concatenate({MBTILES_PROTOCOL, fixture("storage/mbtiles"), "/", file_name}, context.temp_allocator)
}

tile :: proc(file_name: string, z: u8) -> Resource {
	url := fixture_url(strings.concatenate({file_name, "?file={z}/{x}/{y}.png"}, context.temp_allocator))
	return resource_tile(url, 1.0, 0, 0, z, tile_addressing_from_scheme(.Xyz), .Image, .All, context.temp_allocator)
}

when HAS_CACHE_DATABASE {
	// The caller releases it.
	mbtiles_file_source :: proc() -> ^MB_Tiles_File_Source {
		return mb_tiles_file_source_create(storage_tests_pool())
	}

	tilejson :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) -> serde_json.Value {
		error := response_error_ref(res)
		testing.expectf(t, error == nil, "%v", res^, loc = loc)
		data := response_data(res)
		if !testing.expect(t, data != nil, "data", loc = loc) {
			return nil
		}
		value, err := serde_json.from_slice(data.bytes[:], context.temp_allocator)
		testing.expect(t, err == nil, "JSON", loc = loc)
		return value
	}

	// A database at a fresh path, made by `sql`. The caller destroys the path.
	database :: proc(t: ^testing.T, sql: string, loc := #caller_location) -> (path: Temp_Path, url: string) {
		path = temp_path("fixture.mbtiles")
		db, err := rusqlite.connection_open(path.path)
		defer rusqlite.connection_destroy(&db)
		if err == nil {
			err = rusqlite.connection_execute_batch(&db, sql)
		}
		testing.expectf(t, err == nil, "create the database: %v", err, loc = loc)
		url = strings.concatenate({MBTILES_PROTOCOL, path.path}, context.temp_allocator)
		return path, url
	}

	// The value that the JSON `text` holds.
	json_ :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
		value, err := serde_json.from_str(text, context.temp_allocator)
		testing.expect(t, err == nil, text, loc = loc)
		return value
	}

	@(test)
	storage__tests__mbtiles_file_source__it_loads_mbtiles_urls :: proc(t: ^testing.T) {
		testkit.begin(t)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		style := resource_style("mbtiles:///test", context.temp_allocator)
		testing.expect(t, file_source_can_request(&fs.file_source, &style))
		for url in ([]string{"mbtile://test", "mbtiles:", ""}) {
			resource := resource_style(url, context.temp_allocator)
			testing.expectf(t, !file_source_can_request(&fs.file_source, &resource), "%s", url)
		}
	}

	@(test)
	storage__tests__mbtiles_file_source__an_archive_it_cannot_read_is_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			url:     string,
			reason:  Reason,
			message: string,
		}
		no_metadata_path, no_metadata := database(t, "CREATE TABLE tiles (zoom_level INTEGER);")
		defer temp_path_destroy(&no_metadata_path)
		not_a_database := strings.concatenate(
			{MBTILES_PROTOCOL, fixture("storage/pmtiles/geography-class-png.pmtiles")},
			context.temp_allocator,
		)
		cases := []Case {
			{"mbtiles://not_absolute", .Other, "absolute"},
			{"mbtiles://", .Other, "absolute"},
			{fixture_url("does_not_exist"), .Not_Found, "path not found"},
			{not_a_database, .Other, ""},
			{no_metadata, .Other, ""},
		}
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		for c in cases {
			resource := resource_make(.Unknown, c.url, context.temp_allocator)
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			error := response_error_ref(&res)
			if !testing.expectf(t, error != nil, "%s: %v", c.url, res) {
				continue
			}
			testing.expectf(t, c.reason == error.reason, "%s: %v", c.url, error.reason)
			testing.expectf(t, strings.contains(error.message, c.message), "%s: %s", c.url, error.message)
			testing.expectf(t, response_data(&res) == nil, "%s", c.url)
		}
		resource := tile("does_not_exist", 0)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if testing.expect(t, error != nil, "an error") {
			testing.expect_value(t, error.reason, Reason.Other)
		}
	}

	@(test)
	storage__tests__mbtiles_file_source__an_archive_answers_with_its_tilejson :: proc(t: ^testing.T) {
		testkit.begin(t)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		resource := resource_make(.Unknown, fixture_url("geography-class-png.mbtiles"), context.temp_allocator)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		json := tilejson(t, &res)
		tiles, is_str := serde_json.value_as_str(
			serde_json.value_index_array(serde_json.value_index(json, "tiles"), 0),
		)
		testing.expect(t, is_str, "tile URL")
		testing.expect(t, strings.has_suffix(tiles, "geography-class-png.mbtiles?file={x}/{y}/{z}.png"), tiles)
		scheme, _ := serde_json.value_as_str(serde_json.value_index(json, "scheme"))
		testing.expect_value(t, scheme, "xyz")
		min_zoom, has_min := serde_json.value_as_i64(serde_json.value_index(json, "minzoom"))
		max_zoom, has_max := serde_json.value_as_i64(serde_json.value_index(json, "maxzoom"))
		testing.expect(t, has_min && has_max)
		testing.expect_value(t, [2]i64{min_zoom, max_zoom}, [2]i64{0, 1})
		bounds := json_(t, "[-180.0, -85.0511, 180.0, 85.0511]")
		testing.expect(t, serde_json.value_equal(bounds, serde_json.value_index(json, "bounds")))
		center := json_(t, "[0.0, 20.0, 0]")
		testing.expect(t, serde_json.value_equal(center, serde_json.value_index(json, "center")))
		attribution, _ := serde_json.value_as_str(serde_json.value_index(json, "attribution"))
		testing.expect_value(t, attribution, "TileMill")
	}

	// Metadata zooms that don't parse give way to the tiles' zoom range, and
	// bounds that don't parse are left out.
	@(test)
	storage__tests__mbtiles_file_source__bad_metadata_gives_way_to_the_tiles :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, url := database(
			t,
			"CREATE TABLE metadata (name TEXT, value TEXT); INSERT INTO metadata VALUES ('minzoom', 'zero'), " +
			"('maxzoom', '7'), ('bounds', '1,2,3'); CREATE TABLE tiles (zoom_level INTEGER, tile_column " +
			"INTEGER, tile_row INTEGER, tile_data BLOB); INSERT INTO tiles VALUES (2, 0, 0, x''), (5, 0, 0, x'');",
		)
		defer temp_path_destroy(&path)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		resource := resource_make(.Unknown, url, context.temp_allocator)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		json := tilejson(t, &res)
		min_zoom, has_min := serde_json.value_as_i64(serde_json.value_index(json, "minzoom"))
		max_zoom, has_max := serde_json.value_as_i64(serde_json.value_index(json, "maxzoom"))
		testing.expect(t, has_min && has_max)
		testing.expect_value(t, [2]i64{min_zoom, max_zoom}, [2]i64{2, 7})
		_, has_bounds := serde_json.value_get(json, "bounds")
		testing.expect(t, !has_bounds)
	}

	// A tile's data; a tile that the archive leaves out, such as one past its
	// zooms, is one the tileset doesn't have.
	@(test)
	storage__tests__mbtiles_file_source__a_tile_answers_with_its_data_or_as_not_found :: proc(t: ^testing.T) {
		testkit.begin(t)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		{
			resource := tile("geography-class-png.mbtiles", 0)
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			testing.expect(t, response_data(&res) != nil)
		}
		{
			resource := tile("geography-class-png.mbtiles", 4)
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			testing.expectf(t, response_is_absent_tile(&res), "%v", res)
		}
	}

	// A tile whose row has no data is in the tileset, with nothing in it.
	@(test)
	storage__tests__mbtiles_file_source__a_tile_without_data_is_empty :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, url := database(
			t,
			"CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB); INSERT " +
			"INTO tiles VALUES (0, 0, 0, NULL);",
		)
		defer temp_path_destroy(&path)
		resource := resource_tile(
			strings.concatenate({url, "?file={z}/{x}/{y}.png"}, context.temp_allocator),
			1.0,
			0,
			0,
			0,
			tile_addressing_from_scheme(.Xyz),
			.Image,
			.All,
			context.temp_allocator,
		)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		testing.expectf(t, response_is_no_content(&res), "%v", res)
	}

	// A tile never expires, so a map that has it doesn't request it again.
	@(test)
	storage__tests__mbtiles_file_source__a_tile_never_expires :: proc(t: ^testing.T) {
		testkit.begin(t)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		resource := tile("geography-class-png.mbtiles", 0)
		loaded := answer(&fs.file_source, &resource)
		defer response_destroy(&loaded)
		testing.expect(t, response_data(&loaded) != nil)
		testing.expect_value(t, loaded.caching, Caching{})

		resource.prior = prior_from_response(&loaded, context.temp_allocator)
		again := answer(&fs.file_source, &resource)
		defer response_destroy(&again)
		testing.expect(t, response_is_not_modified(&again))
		testing.expect_value(t, again.caching, Caching{})
	}

	@(test)
	storage__tests__mbtiles_file_source__a_tile_requested_with_its_etag_is_not_modified :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			prior:        string,
			not_modified: bool,
		}
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		resource := tile("geography-class-png.mbtiles", 0)
		first := answer(&fs.file_source, &resource)
		defer response_destroy(&first)
		etag, ok := first.etag.?
		if !testing.expect(t, ok, "an etag") {
			return
		}

		for c in ([]Case{{etag, true}, {"another etag", false}}) {
			resource.prior = Prior {
				etag      = strings.clone(c.prior, context.temp_allocator),
				allocator = context.temp_allocator,
			}
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			testing.expect(t, response_error_ref(&res) == nil)
			testing.expect_value(t, response_is_not_modified(&res), c.not_modified)
			testing.expect_value(t, response_data(&res) != nil, !c.not_modified)
		}
	}

	// The TileJSON of archives whose metadata has values of every kind, numbers
	// that don't parse and members that collide is the oracle's
	// (testdata/engine-storage-07/README.md).
	@(test)
	port__storage__mbtiles_file_source__tilejsons_match_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		golden, read := testkit.read_package_file(t, "testdata/engine-storage-07/tilejson.tsv")
		if !read {
			return
		}
		defer delete(golden)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		archives := 0
		rest := string(golden)
		for line in support.lines_next(&rest) {
			columns := strings.split(line, "\t", context.temp_allocator)
			if !testing.expect_value(t, len(columns), 5) {
				return
			}
			name, metadata, tiles, state, expected := columns[0], columns[1], columns[2], columns[3], columns[4]
			sql := strings.builder_make(context.temp_allocator)
			strings.write_string(&sql, "CREATE TABLE metadata (name, value); CREATE TABLE tiles (zoom_level);")
			if metadata != "" {
				fmt.sbprintf(&sql, "INSERT INTO metadata VALUES %s;", metadata)
			}
			if tiles != "" {
				fmt.sbprintf(&sql, "INSERT INTO tiles VALUES %s;", tiles)
			}
			path, url := database(t, strings.to_string(sql))
			defer temp_path_destroy(&path)
			resource := resource_make(.Unknown, url, context.temp_allocator)
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			got := ""
			if data := response_data(&res); data != nil {
				testing.expectf(t, state == "ok", "%s: a TileJSON", name)
				got, _ = strings.replace(string(data.bytes[:]), url, "mbtiles:///archive", 1, context.temp_allocator)
			} else if error := response_error_ref(&res); error != nil {
				testing.expectf(t, state == "err", "%s: an error", name)
				got = error.message
			}
			testing.expectf(t, got == expected, "%s: %s, not %s", name, got, expected)
			archives += 1
		}
		testing.expect_value(t, archives, 35)
	}

	// A tile is the one of its row counted from the bottom, whole and
	// decompressed, never expires and has its URL as its etag; data that
	// doesn't decompress and data that isn't bytes are errors.
	@(test)
	port__storage__mbtiles_file_source__a_tile_is_its_flipped_rows_data :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, url := database(
			t,
			"CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data); INSERT INTO " +
			"tiles VALUES (2, 1, 3, 'top'), (2, 1, 0, x'00ff'), (2, 3, 1, 'x and y'), (1, 1, 1, 'z'), (2, 0, 0, " +
			// `printf mln | gzip -n`.
			"x'1f8b0800000000000003cbcdc9030095e90cdc03000000'), (2, 0, 1, x'1f8b0800ff'), (2, 0, 2, 7), (2, 0, 3, x'');",
		)
		defer temp_path_destroy(&path)
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		Case :: struct {
			x, y:     u32,
			z:        u8,
			expected: string, // The data.
			fails:    bool,
		}
		cases := []Case {
			{1, 0, 2, "top", false},
			{1, 3, 2, "\x00\xff", false},
			{3, 2, 2, "x and y", false},
			{1, 0, 1, "z", false},
			{0, 3, 2, "mln", false},
			{0, 0, 2, "", false},
			{0, 2, 2, "", true},
			{0, 1, 2, "", true},
		}
		tile_url := strings.concatenate({url, "?file={x}/{y}/{z}.pbf"}, context.temp_allocator)
		for c in cases {
			resource := resource_tile(
				tile_url,
				1.0,
				c.x,
				c.y,
				c.z,
				tile_addressing_from_scheme(.Xyz),
				.Mvt,
				.All,
				context.temp_allocator,
			)
			res := answer(&fs.file_source, &resource)
			defer response_destroy(&res)
			if c.fails {
				error := response_error_ref(&res)
				if testing.expectf(t, error != nil, "%v: %v", c, res) {
					testing.expect_value(t, error.reason, Reason.Other)
				}
				if c.y == 1 && error != nil {
					testing.expect_value(t, error.message, "Invalid type")
				}
				continue
			}
			data := response_data(&res)
			if !testing.expectf(t, data != nil, "%v: %v", c, res) {
				continue
			}
			testing.expectf(t, string(data.bytes[:]) == c.expected, "%v: %q", c, string(data.bytes[:]))
			testing.expect_value(t, res.caching, Caching{})
			testing.expect_value(t, res.etag, Maybe(string)(resource.url))
		}

		// A matching etag answers without the archive.
		resource := resource_tile(
			"mbtiles:///no such archive",
			1.0,
			1,
			0,
			2,
			tile_addressing_from_scheme(.Xyz),
			.Mvt,
			.All,
			context.temp_allocator,
		)
		resource.prior = Prior {
			etag      = strings.clone(resource.url, context.temp_allocator),
			allocator = context.temp_allocator,
		}
		unmodified := answer(&fs.file_source, &resource)
		defer response_destroy(&unmodified)
		testing.expect(t, response_is_not_modified(&unmodified))
		testing.expect_value(t, unmodified.caching, Caching{})
		testing.expect_value(t, unmodified.etag, Maybe(string)(resource.url))
	}

	// An archive stays open between the requests for its tiles: a link that
	// leads elsewhere since the first one is not followed again.
	@(test)
	port__storage__mbtiles_file_source__an_open_archive_is_kept :: proc(t: ^testing.T) {
		testkit.begin(t)
		SQL :: "CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data); INSERT INTO tiles VALUES (0, 0, 0, "
		first, _ := database(t, SQL + "'first');")
		defer temp_path_destroy(&first)
		second, _ := database(t, SQL + "'second');")
		defer temp_path_destroy(&second)
		link := temp_path_sibling(&first, "link.mbtiles")
		resource := resource_tile(
			strings.concatenate({MBTILES_PROTOCOL, link}, context.temp_allocator),
			1.0,
			0,
			0,
			0,
			tile_addressing_from_scheme(.Xyz),
			.Mvt,
			.All,
			context.temp_allocator,
		)
		expect_tile :: proc(t: ^testing.T, resource: ^Resource, fs: ^MB_Tiles_File_Source, expected: string) {
			res := answer(&fs.file_source, resource)
			defer response_destroy(&res)
			data := response_data(&res)
			testing.expectf(t, data != nil && string(data.bytes[:]) == expected, "%v, not %s", res, expected)
		}
		fs := mbtiles_file_source()
		defer support.arc_release(fs)
		testing.expect(t, testkit.symlink(first.path, link) == nil)
		expect_tile(t, &resource, fs, "first")
		testing.expect(t, os.remove(link) == nil)
		testing.expect(t, testkit.symlink(second.path, link) == nil)
		expect_tile(t, &resource, fs, "first")
		other := mbtiles_file_source()
		defer support.arc_release(other)
		expect_tile(t, &resource, other, "second")
	}
}
